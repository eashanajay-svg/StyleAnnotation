import Combine
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import Vision

private enum AnnotationMode: String, CaseIterable {
    case highlight = "Highlight"
    case handwriting = "Handwriting"
    case selection = "Select"
    case eraser = "Erase"

    var symbol: String {
        switch self {
        case .highlight: return "highlighter"
        case .handwriting: return "pencil.tip"
        case .selection: return "lasso"
        case .eraser: return "eraser"
        }
    }
}

private enum AnnotationColor: String, CaseIterable, Identifiable {
    case yellow, pink, blue, green, purple
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .yellow: return Color(red: 0.96, green: 0.72, blue: 0.08)
        case .pink: return Color(red: 0.86, green: 0.25, blue: 0.43)
        case .blue: return Color(red: 0.16, green: 0.43, blue: 0.78)
        case .green: return Color(red: 0.12, green: 0.55, blue: 0.32)
        case .purple: return Color(red: 0.48, green: 0.32, blue: 0.77)
        }
    }
}

private struct AnnotationSnapshot: Equatable {
    let drawing: PKDrawing

    static func == (lhs: AnnotationSnapshot, rhs: AnnotationSnapshot) -> Bool {
        lhs.drawing.dataRepresentation() == rhs.drawing.dataRepresentation()
    }
}

private struct DocumentContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private final class CanvasController: ObservableObject {
    weak var canvasView: PKCanvasView?
    var onDrawingBegan: (() -> Void)?
    var onDrawingEnded: (() -> Void)?
}

struct PencilAnnotationView: View {
    let file: WorkspaceFile
    let onSave: (Data) -> Void

    @State private var drawing: PKDrawing
    @State private var mode: AnnotationMode = .highlight
    @State private var selectedColor: Color = AnnotationColor.yellow.color
    @State private var isColorPickerPresented = false
    @State private var touchDrawingEnabled = false
    @State private var importError: String?
    @State private var isDeleteAllConfirmationPresented = false
    @State private var undoHistory: [AnnotationSnapshot] = []
    @State private var redoHistory: [AnnotationSnapshot] = []
    @State private var historySnapshot: AnnotationSnapshot
    @State private var drawingHistoryBaseline: AnnotationSnapshot?
    @StateObject private var canvasController = CanvasController()
    @State private var autosaveTask: Task<Void, Never>?
    @State private var canvasHeight: CGFloat = 1400

    init(file: WorkspaceFile, onSave: @escaping (Data) -> Void) {
        self.file = file
        self.onSave = onSave
        let initialDrawing = (try? PKDrawing(data: file.drawingData)) ?? PKDrawing()
        _drawing = State(initialValue: initialDrawing)
        _historySnapshot = State(initialValue: AnnotationSnapshot(drawing: initialDrawing))
    }

    private var currentSnapshot: AnnotationSnapshot {
        AnnotationSnapshot(drawing: drawing)
    }

    private var hasAnnotations: Bool {
        !drawing.strokes.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            annotationCanvas
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                AppearanceMenu()
            }
        }
        .onAppear {
            canvasController.onDrawingBegan = { beginDrawingHistoryGroup() }
            canvasController.onDrawingEnded = { finishDrawingHistoryGroup() }
        }
        .onChange(of: drawing) { _ in
            recordHistoryChange()
            scheduleAutosave()
        }
        .onDisappear { saveNow() }
        .confirmationDialog(
            "Delete all annotations?",
            isPresented: $isDeleteAllConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) {
                deleteAllAnnotations()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will remove all drawings from this file.")
        }
        .alert(
            "Unable to read document",
            isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "The selected document could not be read.")
        }
    }

    private var annotationCanvas: some View {
        ScrollView {
            ZStack(alignment: .topLeading) {
                documentContent
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(36)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: DocumentContentHeightKey.self,
                                value: geometry.size.height
                            )
                        }
                    }

                PencilCanvas(
                    drawing: $drawing,
                    mode: mode,
                    color: selectedColor,
                    touchDrawingEnabled: touchDrawingEnabled,
                    controller: canvasController
                )
                .frame(maxWidth: .infinity)
                .frame(height: canvasHeight)
            }
            .frame(maxWidth: .infinity)
            .frame(height: canvasHeight)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(canvasOverlay)
            .shadow(color: .black.opacity(0.06), radius: 16, y: 6)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .onPreferenceChange(DocumentContentHeightKey.self) { height in
                canvasHeight = max(height, 1400)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private var canvasOverlay: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(Color.primary.opacity(0.07), lineWidth: 1)
    }

    private func recordHistoryChange() {
        let snapshot = currentSnapshot
        guard snapshot != historySnapshot else { return }

        if drawingHistoryBaseline != nil {
            historySnapshot = snapshot
            return
        }

        undoHistory.append(historySnapshot)
        redoHistory.removeAll()
        historySnapshot = snapshot
    }

    private func beginDrawingHistoryGroup() {
        guard drawingHistoryBaseline == nil else { return }
        let snapshot = currentSnapshot
        historySnapshot = snapshot
        drawingHistoryBaseline = snapshot
    }

    private func finishDrawingHistoryGroup() {
        guard let baseline = drawingHistoryBaseline else { return }
        drawingHistoryBaseline = nil
        let snapshot = currentSnapshot
        historySnapshot = snapshot
        guard snapshot != baseline else { return }
        undoHistory.append(baseline)
        redoHistory.removeAll()
    }

    private func undo() {
        guard drawingHistoryBaseline == nil, let previous = undoHistory.popLast() else { return }
        redoHistory.append(currentSnapshot)
        historySnapshot = previous
        drawing = previous.drawing
        scheduleAutosave()
    }

    private func redo() {
        guard drawingHistoryBaseline == nil, let next = redoHistory.popLast() else { return }
        undoHistory.append(currentSnapshot)
        historySnapshot = next
        drawing = next.drawing
        scheduleAutosave()
    }

    private func deleteAllAnnotations() {
        guard drawingHistoryBaseline == nil, hasAnnotations else { return }
        let cleared = AnnotationSnapshot(drawing: PKDrawing())
        undoHistory.append(currentSnapshot)
        redoHistory.removeAll()
        historySnapshot = cleared
        drawing = cleared.drawing
        scheduleAutosave()
    }

    @ViewBuilder
    private var documentContent: some View {
        if file.isPDF, let document = PDFDocument(url: file.fileURL) {
            pdfContent(document)
        } else if let text = try? String(contentsOf: file.fileURL, encoding: .utf8) {
            textContent(text)
        } else {
            unreadableDocumentContent
        }
    }

    private func pdfContent(_ document: PDFDocument) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(0..<document.pageCount, id: \.self) { index in
                if let page = document.page(at: index) {
                    PDFPageContent(page: page, pageNumber: index + 1, recognizeText: recognizeText)
                }
            }
        }
    }

    private func textContent(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(file.name)
                .font(.system(size: 28, weight: .bold, design: .serif))
            Text(text)
                .font(.system(size: 18, design: .serif))
                .lineSpacing(8)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var unreadableDocumentContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "doc.text.viewfinder")
                .font(.largeTitle)
                .foregroundStyle(.tint)
            Text(file.name)
                .font(.title2.bold())
            Text("This file could not be displayed. Try removing it and adding a readable PDF or text file.")
                .foregroundStyle(.secondary)
        }
    }

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                modeButtons
                if mode == .highlight {
                    colorButtons
                }
                Button {
                    touchDrawingEnabled.toggle()
                } label: {
                    Label(
                        touchDrawingEnabled ? "Touch drawing" : "Touch scroll",
                        systemImage: touchDrawingEnabled ? "hand.draw" : "hand.tap"
                    )
                }
                .buttonStyle(.bordered)
                .accessibilityHint(
                    touchDrawingEnabled
                        ? "Touch input draws annotations; turn off to scroll with touch"
                        : "Touch input scrolls the document; turn on to draw with touch"
                )
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 1, height: 24)
                historyButtons
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private var historyButtons: some View {
        HStack(spacing: 8) {
            Button(action: undo) {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(undoHistory.isEmpty || drawingHistoryBaseline != nil)
            .accessibilityHint("Undo the most recent drawing change")

            Button(action: redo) {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(redoHistory.isEmpty || drawingHistoryBaseline != nil)
            .accessibilityHint("Redo the most recently undone change")

            Button {
                isDeleteAllConfirmationPresented = true
            } label: {
                Label("Delete All", systemImage: "trash")
            }
            .disabled(!hasAnnotations || drawingHistoryBaseline != nil)
            .tint(.red)
            .accessibilityHint("Delete all drawings in this file")
        }
        .buttonStyle(.bordered)
        .fixedSize()
    }

    private var modeButtons: some View {
        HStack(spacing: 4) {
            ForEach(AnnotationMode.allCases, id: \.self) { tool in
                modeButton(tool)
            }
        }
    }

    private func modeButton(_ tool: AnnotationMode) -> some View {
        Button {
            mode = tool
        } label: {
            modeButtonLabel(tool)
        }
        .buttonStyle(.plain)
        .accessibilityHint(tool == .selection
            ? "Use the PencilKit lasso to select, move, or resize handwriting"
            : "Switch to the \(tool.rawValue.lowercased()) annotation tool")
    }

    private func modeButtonLabel(_ tool: AnnotationMode) -> some View {
        let isSelected = mode == tool
        return Label(tool.rawValue, systemImage: tool.symbol)
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var colorButtons: some View {
        HStack(spacing: 6) {
            ForEach(AnnotationColor.allCases) { annotationColor in
                colorButton(annotationColor)
            }

            Button {
                isColorPickerPresented = true
            } label: {
                RainbowColorPickerButton()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose a custom highlight color")
            .accessibilityHint("Opens a hue and shade picker")
            .popover(isPresented: $isColorPickerPresented, arrowEdge: .bottom) {
                HighlightColorPicker(color: $selectedColor)
                    .padding(16)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private func colorButton(_ annotationColor: AnnotationColor) -> some View {
        Button {
            selectedColor = annotationColor.color
        } label: {
            colorButtonLabel(annotationColor)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(annotationColor.rawValue) highlight")
    }

    private func colorButtonLabel(_ annotationColor: AnnotationColor) -> some View {
        let isSelected = selectedColor == annotationColor.color
        let strokeOpacity = isSelected ? 0.8 : 0.15
        let strokeWidth: CGFloat = isSelected ? 2 : 1

        return Circle()
            .fill(annotationColor.color)
            .frame(width: 22, height: 22)
            .overlay {
                Circle()
                    .stroke(Color.primary.opacity(strokeOpacity), lineWidth: strokeWidth)
            }
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        autosaveTask?.cancel()
        onSave(drawing.dataRepresentation())
    }

    private func recognizeText(on page: PDFPage) throws -> String {
        let image = page.thumbnail(of: CGSize(width: 1500, height: 2000), for: .mediaBox)
        guard let cgImage = image.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: cgImage).perform([request])
        let observations = request.results ?? []
        return observations.compactMap { observation in
            observation.topCandidates(1).first?.string
        }.joined(separator: "\n")
    }
}

private struct RainbowColorPickerButton: View {
    private let rainbow = [
        Color.red, Color.yellow, Color.green, Color.cyan,
        Color.blue, Color.purple, Color.red
    ]

    var body: some View {
        Circle()
            .fill(AngularGradient(colors: rainbow, center: .center))
            .frame(width: 30, height: 30)
            .overlay {
                Circle()
                    .fill(Color(uiColor: .systemBackground))
                    .padding(4)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
            }
            .accessibilityHidden(true)
    }
}

private struct HighlightColorPicker: View {
    @Binding var color: Color
    @State private var hue: Double
    @State private var saturation: Double
    @State private var brightness: Double

    init(color: Binding<Color>) {
        _color = color
        let uiColor = UIColor(color.wrappedValue)
        var hueValue: CGFloat = 0
        var saturationValue: CGFloat = 0
        var brightnessValue: CGFloat = 0
        uiColor.getHue(
            &hueValue,
            saturation: &saturationValue,
            brightness: &brightnessValue,
            alpha: nil
        )
        _hue = State(initialValue: Double(hueValue))
        _saturation = State(initialValue: Double(saturationValue))
        _brightness = State(initialValue: Double(brightnessValue))
    }

    private let rainbow = [
        Color.red, Color.yellow, Color.green, Color.cyan,
        Color.blue, Color.purple, Color.red
    ]

    var body: some View {
        VStack(spacing: 16) {
            saturationBrightnessPicker
                .frame(width: 256, height: 256)

            hueSlider
                .frame(width: 256, height: 24)
        }
        .padding(4)
        .accessibilityElement(children: .contain)
        .onAppear(perform: synchronizeComponents)
    }

    private var saturationBrightnessPicker: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color(hue: hue, saturation: 1, brightness: 1))
                LinearGradient(
                    colors: [.white, .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                LinearGradient(
                    colors: [.clear, .black],
                    startPoint: .top,
                    endPoint: .bottom
                )
                Circle()
                    .fill(color)
                    .frame(width: 16, height: 16)
                    .overlay {
                        Circle().stroke(.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .position(
                        x: 8 + saturation * (geometry.size.width - 16),
                        y: 8 + (1 - brightness) * (geometry.size.height - 16)
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        saturation = min(
                            max((value.location.x - 8) / (geometry.size.width - 16), 0),
                            1
                        )
                        brightness = 1 - min(
                            max((value.location.y - 8) / (geometry.size.height - 16), 0),
                            1
                        )
                        updateColor()
                    }
            )
            .accessibilityLabel("Color shade")
            .accessibilityHint("Drag right for more saturation and down for darker shades")
        }
    }

    private var hueSlider: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                LinearGradient(colors: rainbow, startPoint: .leading, endPoint: .trailing)
                    .frame(height: 12)
                    .clipShape(Capsule())
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                Circle()
                    .fill(Color(hue: hue, saturation: 1, brightness: 1))
                    .frame(width: 18, height: 18)
                    .overlay {
                        Circle().stroke(.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.25), radius: 2)
                    .position(
                        x: 9 + hue * (geometry.size.width - 18),
                        y: geometry.size.height / 2
                    )
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        hue = min(
                            max((value.location.x - 9) / (geometry.size.width - 18), 0),
                            1
                        )
                        updateColor()
                    }
            )
            .accessibilityLabel("Hue")
            .accessibilityHint("Slide through the rainbow to change the color")
        }
    }

    private func updateColor() {
        color = Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    private func synchronizeComponents() {
        var hueValue: CGFloat = 0
        var saturationValue: CGFloat = 0
        var brightnessValue: CGFloat = 0
        UIColor(color).getHue(
            &hueValue,
            saturation: &saturationValue,
            brightness: &brightnessValue,
            alpha: nil
        )
        hue = Double(hueValue)
        saturation = Double(saturationValue)
        brightness = Double(brightnessValue)
    }
}

private struct PDFPageContent: View {
    let page: PDFPage
    let pageNumber: Int
    let recognizeText: (PDFPage) throws -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Page \(pageNumber)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)

            if let source = page.attributedString,
               !source.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                attributedText(source.string)
            } else {
                recognizedText
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func attributedText(_ text: String) -> some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var recognizedText: some View {
        Text((try? recognizeText(page)) ?? "")
            .font(.system(size: 18, design: .serif))
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

private struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let mode: AnnotationMode
    let color: Color
    let touchDrawingEnabled: Bool
    let controller: CanvasController?

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.delegate = context.coordinator
        canvas.drawing = drawing
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        controller?.canvasView = canvas
        updateDrawingPolicy(on: canvas)
        updateTool(on: canvas)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if canvas.drawing != drawing { canvas.drawing = drawing }
        controller?.canvasView = canvas
        updateDrawingPolicy(on: canvas)
        updateTool(on: canvas)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func updateDrawingPolicy(on canvas: PKCanvasView) {
        canvas.drawingPolicy = touchDrawingEnabled ? .anyInput : .pencilOnly
    }

    private func updateTool(on canvas: PKCanvasView) {
        switch mode {
        case .highlight:
            canvas.tool = PKInkingTool(
                .marker,
                color: UIColor(color).withAlphaComponent(0.52),
                width: 24
            )
        case .handwriting:
            canvas.tool = PKInkingTool(
                .pencil,
                color: UIColor.black.withAlphaComponent(0.88),
                width: 2.2
            )
        case .selection:
            canvas.tool = PKLassoTool()
        case .eraser:
            canvas.tool = PKEraserTool(.vector)
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilCanvas
        init(_ parent: PencilCanvas) { self.parent = parent }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            parent.controller?.onDrawingBegan?()
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            parent.controller?.onDrawingEnded?()
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.drawing = canvasView.drawing
        }
    }
}
