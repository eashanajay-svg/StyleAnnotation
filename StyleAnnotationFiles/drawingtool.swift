import Combine
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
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

private enum ReadingLayoutMode: String, CaseIterable {
    case vertical
    case horizontal

    var label: String {
        switch self {
        case .vertical: return "Vertical scroll"
        case .horizontal: return "Horizontal swipe"
        }
    }

    var symbol: String {
        switch self {
        case .vertical: return "arrow.up.and.down"
        case .horizontal: return "arrow.left.and.right"
        }
    }

    var toggled: ReadingLayoutMode {
        self == .vertical ? .horizontal : .vertical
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

private enum StrokeWeight: Int, CaseIterable, Identifiable {
    case extraLight
    case light
    case regular
    case heavy
    case extraHeavy

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .extraLight: return "Extra light"
        case .light: return "Light"
        case .regular: return "Regular"
        case .heavy: return "Heavy"
        case .extraHeavy: return "Extra heavy"
        }
    }

    var handwritingWidth: CGFloat {
        switch self {
        case .extraLight: return 1
        case .light: return 1.6
        case .regular: return 2.2
        case .heavy: return 3.5
        case .extraHeavy: return 5.5
        }
    }

    var highlightWidth: CGFloat {
        switch self {
        case .extraLight: return 12
        case .light: return 18
        case .regular: return 24
        case .heavy: return 32
        case .extraHeavy: return 42
        }
    }

    var previewWidth: CGFloat {
        CGFloat(rawValue + 1) * 1.1
    }
}

private struct WavyStroke: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.7))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.3),
            control1: CGPoint(x: rect.minX + rect.width * 0.32, y: rect.minY),
            control2: CGPoint(x: rect.minX + rect.width * 0.68, y: rect.maxY)
        )
        return path
    }
}

private struct DocumentPage: Identifiable, Sendable {
    let index: Int
    let title: String?
    let body: String
    let isPDFPage: Bool

    var id: Int { index }
}

private struct AnnotationSnapshot: Equatable {
    let pageDrawings: [Int: PKDrawing]
    let serialized: [Int: Data]

    init(pageDrawings: [Int: PKDrawing]) {
        self.pageDrawings = pageDrawings
        var encoded: [Int: Data] = [:]
        for (page, drawing) in pageDrawings where !drawing.strokes.isEmpty {
            encoded[page] = drawing.dataRepresentation()
        }
        self.serialized = encoded
    }

    static func == (lhs: AnnotationSnapshot, rhs: AnnotationSnapshot) -> Bool {
        lhs.serialized == rhs.serialized
    }
}

struct PencilAnnotationView: View {
    let file: WorkspaceFile
    let onSave: ([Int: Data]) -> Void

    @AppStorage("styleAnnotation.readingLayout") private var layoutMode: ReadingLayoutMode = .vertical
    @State private var pageDrawings: [Int: PKDrawing]
    // Explicit signal for live PencilKit canvases: Delete All must reset their
    // internal drawing state, not merely clear the parent dictionary.
    @State private var drawingResetGeneration = 0
    @State private var pages: [DocumentPage] = []
    @State private var isLoadingDocument = true
    @State private var isDocumentUnreadable = false
    @State private var currentPageIndex = 0
    @State private var verticalPageID: Int? = 0
    @State private var horizontalPageID: Int? = 0
    @State private var mode: AnnotationMode = .highlight
    @State private var selectedColor: Color = AnnotationColor.yellow.color
    @AppStorage("styleAnnotation.strokeWeight") private var selectedStrokeWeight = StrokeWeight.regular.rawValue
    @State private var isColorPickerPresented = false
    @State private var importError: String?
    @State private var isDeleteAllConfirmationPresented = false
    @State private var undoHistory: [AnnotationSnapshot] = []
    @State private var redoHistory: [AnnotationSnapshot] = []
    @State private var historySnapshot: AnnotationSnapshot
    @State private var drawingHistoryBaseline: AnnotationSnapshot?
    @State private var autosaveTask: Task<Void, Never>?

    init(file: WorkspaceFile, onSave: @escaping ([Int: Data]) -> Void) {
        self.file = file
        self.onSave = onSave

        var initialDrawings: [Int: PKDrawing] = [:]
        for (pageIndex, data) in file.resolvedPageDrawings {
            if let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty {
                initialDrawings[pageIndex] = drawing
            }
        }
        _pageDrawings = State(initialValue: initialDrawings)
        _historySnapshot = State(initialValue: AnnotationSnapshot(pageDrawings: initialDrawings))
    }

    private var currentSnapshot: AnnotationSnapshot {
        AnnotationSnapshot(pageDrawings: pageDrawings)
    }

    private var hasAnnotations: Bool {
        pageDrawings.values.contains { !$0.strokes.isEmpty }
    }

    private var selectedStrokeWeightValue: StrokeWeight {
        StrokeWeight(rawValue: selectedStrokeWeight) ?? .regular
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
        .task(id: file.id) {
            await loadDocumentPages()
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

    @ViewBuilder
    private var annotationCanvas: some View {
        if isLoadingDocument {
            ProgressView("Loading document…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isDocumentUnreadable || pages.isEmpty {
            ScrollView {
                unreadableDocumentContent
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(36)
                    .background(Color(uiColor: .systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(canvasOverlay)
                    .shadow(color: .black.opacity(0.06), radius: 16, y: 6)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
            }
        } else if layoutMode == .vertical {
            verticalDocumentView
        } else {
            horizontalDocumentView
        }
    }

    private var verticalDocumentView: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 20) {
                ForEach(pages) { page in
                    pageAnnotationCard(for: page)
                        .padding(.horizontal, 18)
                        .id(page.index)
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 16)
        }
        .scrollPosition(id: $verticalPageID)
        .onAppear {
            verticalPageID = currentPageIndex
        }
        .onChange(of: verticalPageID) { _, newValue in
            if let newValue {
                currentPageIndex = newValue
            }
        }
    }

    private var horizontalDocumentView: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(pages) { page in
                        ScrollView(.vertical) {
                            pageAnnotationCard(for: page)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 16)
                        }
                        .containerRelativeFrame(.horizontal)
                        .id(page.index)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $horizontalPageID)
            .onAppear {
                horizontalPageID = currentPageIndex
            }
            .onChange(of: horizontalPageID) { _, newValue in
                if let newValue {
                    currentPageIndex = newValue
                }
            }

            if pages.count > 1 {
                horizontalPageBar
            }
        }
    }

    private var horizontalPageBar: some View {
        HStack(spacing: 16) {
            Button {
                goToPage(currentPageIndex - 1)
            } label: {
                Label("Previous page", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .frame(width: 34, height: 30)
            }
            .buttonStyle(.bordered)
            .disabled(currentPageIndex <= 0)

            Text("Page \(currentPageIndex + 1) of \(pages.count)")
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Button {
                goToPage(currentPageIndex + 1)
            } label: {
                Label("Next page", systemImage: "chevron.right")
                    .labelStyle(.iconOnly)
                    .frame(width: 34, height: 30)
            }
            .buttonStyle(.bordered)
            .disabled(currentPageIndex >= pages.count - 1)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func goToPage(_ index: Int) {
        let clamped = min(max(index, 0), max(pages.count - 1, 0))
        currentPageIndex = clamped
        withAnimation(.easeInOut(duration: 0.25)) {
            horizontalPageID = clamped
        }
    }

    private func pageAnnotationCard(for page: DocumentPage) -> some View {
        DocumentPageCard(page: page, totalPages: pages.count)
            .frame(maxWidth: .infinity, minHeight: 560, alignment: .topLeading)
            .padding(28)
            .background(Color(uiColor: .systemBackground))
            .overlay {
                PagePencilCanvas(
                    drawing: drawingBinding(for: page.index),
                    drawingResetGeneration: drawingResetGeneration,
                    mode: mode,
                    color: selectedColor,
                    strokeWeight: selectedStrokeWeightValue,
                    onDrawingBegan: beginDrawingHistoryGroup,
                    onDrawingEnded: finishDrawingHistoryGroup
                )
                // Force SwiftUI to destroy and recreate the underlying PKCanvasView
                // after Delete All. This prevents a mounted canvas from retaining
                // internal PencilKit state across the reset.
                .id(drawingResetGeneration)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(canvasOverlay)
            .shadow(color: .black.opacity(0.06), radius: 16, y: 6)
    }

    private func drawingBinding(for pageIndex: Int) -> Binding<PKDrawing> {
        Binding(
            get: { pageDrawings[pageIndex] ?? PKDrawing() },
            set: { newDrawing in
                let existingData = pageDrawings[pageIndex]?.dataRepresentation()
                let newData = newDrawing.dataRepresentation()
                guard existingData != newData else { return }

                if newDrawing.strokes.isEmpty {
                    pageDrawings.removeValue(forKey: pageIndex)
                } else {
                    pageDrawings[pageIndex] = newDrawing
                }
                recordHistoryChange()
                scheduleAutosave()
            }
        )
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
        pageDrawings = previous.pageDrawings
        scheduleAutosave()
    }

    private func redo() {
        guard drawingHistoryBaseline == nil, let next = redoHistory.popLast() else { return }
        undoHistory.append(currentSnapshot)
        historySnapshot = next
        pageDrawings = next.pageDrawings
        scheduleAutosave()
    }

    private func deleteAllAnnotations() {
        guard drawingHistoryBaseline == nil, hasAnnotations else { return }
        let cleared = AnnotationSnapshot(pageDrawings: [:])
        undoHistory.append(currentSnapshot)
        redoHistory.removeAll()
        historySnapshot = cleared
        // Invalidate queued canvas-to-SwiftUI updates and explicitly tell every
        // mounted page canvas to replace its internal drawing with an empty one.
        drawingResetGeneration &+= 1
        pageDrawings = [:]
        scheduleAutosave()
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
                if mode == .highlight || mode == .handwriting {
                    strokeWeightButtons
                    if mode == .highlight {
                        colorButtons
                    }
                }

                Button {
                    layoutMode = layoutMode.toggled
                } label: {
                    Label(layoutMode.label, systemImage: layoutMode.symbol)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Reading layout: \(layoutMode.label)")
                .accessibilityHint("Switch between vertical scrolling and horizontal page swiping")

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

    private var strokeWeightButtons: some View {
        HStack(spacing: 2) {
            ForEach(StrokeWeight.allCases) { weight in
                Button {
                    selectedStrokeWeight = weight.rawValue
                } label: {
                    WavyStroke()
                        .stroke(
                            Color.primary,
                            style: StrokeStyle(lineWidth: weight.previewWidth, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 26, height: 22)
                        .frame(width: 36, height: 36)
                        .background(
                            selectedStrokeWeightValue == weight
                                ? Color.accentColor.opacity(0.16)
                                : Color.clear
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(weight.label) stroke thickness")
                .accessibilityAddTraits(selectedStrokeWeightValue == weight ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stroke thickness")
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
        onSave(currentSnapshot.serialized)
    }

    private func loadDocumentPages() async {
        isLoadingDocument = true
        isDocumentUnreadable = false

        let fileURL = file.fileURL
        let fileName = file.name
        let isPDF = file.isPDF

        let loadedPages: [DocumentPage]? = await Task.detached(priority: .userInitiated) {
            if isPDF, let document = PDFDocument(url: fileURL) {
                var result: [DocumentPage] = []
                for index in 0..<document.pageCount {
                    guard let page = document.page(at: index) else { continue }
                    let embedded = page.attributedString?.string ?? ""
                    let body: String
                    if !embedded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        body = embedded
                    } else {
                        body = (try? Self.recognizeText(on: page)) ?? ""
                    }
                    result.append(
                        DocumentPage(index: index, title: nil, body: body, isPDFPage: true)
                    )
                }
                return result
            } else if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
                let chunks = Self.paginatePlainText(text, maxCharactersPerPage: 1600)
                return chunks.enumerated().map { index, chunk in
                    DocumentPage(
                        index: index,
                        title: index == 0 ? fileName : nil,
                        body: chunk,
                        isPDFPage: false
                    )
                }
            }
            return nil
        }.value

        guard !Task.isCancelled else { return }

        if let loadedPages, !loadedPages.isEmpty {
            pages = loadedPages
            let clamped = min(currentPageIndex, loadedPages.count - 1)
            currentPageIndex = clamped
            verticalPageID = clamped
            horizontalPageID = clamped
        } else {
            pages = []
            isDocumentUnreadable = true
        }
        isLoadingDocument = false
    }

    private static func recognizeText(on page: PDFPage) throws -> String {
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

    private static func paginatePlainText(_ text: String, maxCharactersPerPage: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [""] }

        let paragraphs = text.components(separatedBy: "\n\n")
        var result: [String] = []
        var current = ""

        func appendChunk(_ piece: String) {
            if current.isEmpty {
                current = piece
            } else if current.count + 2 + piece.count <= maxCharactersPerPage {
                current += "\n\n" + piece
            } else {
                result.append(current)
                current = piece
            }
        }

        for paragraph in paragraphs {
            if paragraph.count <= maxCharactersPerPage {
                appendChunk(paragraph)
            } else {
                let words = paragraph.split(separator: " ", omittingEmptySubsequences: false)
                var lineChunk = ""
                for word in words {
                    if lineChunk.isEmpty {
                        lineChunk = String(word)
                    } else if lineChunk.count + 1 + word.count <= maxCharactersPerPage {
                        lineChunk += " " + word
                    } else {
                        appendChunk(lineChunk)
                        lineChunk = String(word)
                    }
                }
                if !lineChunk.isEmpty {
                    appendChunk(lineChunk)
                }
            }
        }

        if !current.isEmpty {
            result.append(current)
        }
        return result.isEmpty ? [text] : result
    }
}

private struct DocumentPageCard: View {
    let page: DocumentPage
    let totalPages: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if page.isPDFPage || totalPages > 1 {
                Text("Page \(page.index + 1) of \(totalPages)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            if let title = page.title {
                Text(title)
                    .font(.system(size: 28, weight: .bold, design: .serif))
            }

            Text(page.body)
                .font(.system(size: 18, design: .serif))
                .lineSpacing(8)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

private struct PagePencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    let drawingResetGeneration: Int
    let mode: AnnotationMode
    let color: Color
    let strokeWeight: StrokeWeight
    let onDrawingBegan: () -> Void
    let onDrawingEnded: () -> Void

    func makeUIView(context: Context) -> PalmRejectingCanvasView {
        let canvas = PalmRejectingCanvasView()
        canvas.delegate = context.coordinator

        let initialData = drawing.dataRepresentation()
        context.coordinator.isSyncingFromSwiftUI = true
        canvas.drawing = drawing
        context.coordinator.lastCanvasData = initialData
        context.coordinator.lastParentData = initialData
        context.coordinator.lastDrawingResetGeneration = drawingResetGeneration
        context.coordinator.isSyncingFromSwiftUI = false

        applyTool(to: canvas, coordinator: context.coordinator)
        return canvas
    }

    func updateUIView(_ canvas: PalmRejectingCanvasView, context: Context) {
        context.coordinator.parent = self

        let incomingData = drawing.dataRepresentation()
        let didRequestFullReset =
            context.coordinator.lastDrawingResetGeneration != drawingResetGeneration

        if didRequestFullReset {
            // Delete All is an explicit command, not an ordinary data diff.
            // Force the PKCanvasView to clear even when its cached serialized
            // state happens to compare equal to the incoming empty drawing.
            context.coordinator.invalidatePendingDrawingUpdates()
            context.coordinator.isSyncingFromSwiftUI = true
            canvas.drawing = drawing
            context.coordinator.lastCanvasData = incomingData
            context.coordinator.lastParentData = incomingData
            context.coordinator.lastDrawingResetGeneration = drawingResetGeneration
            context.coordinator.isSyncingFromSwiftUI = false
        } else if incomingData != context.coordinator.lastParentData {
            // A parent-side edit (undo, redo, or erase propagation) supersedes
            // any delegate update that has not reached the binding yet.
            context.coordinator.invalidatePendingDrawingUpdates()
            context.coordinator.lastParentData = incomingData
            if incomingData != context.coordinator.lastCanvasData {
                context.coordinator.isSyncingFromSwiftUI = true
                canvas.drawing = drawing
                context.coordinator.lastCanvasData = incomingData
                context.coordinator.isSyncingFromSwiftUI = false
            }
        }

        applyTool(to: canvas, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: PalmRejectingCanvasView, coordinator: Coordinator) {
        // A canvas being removed must not be allowed to publish a previously
        // captured drawing snapshot after Delete All has replaced its identity.
        coordinator.invalidatePendingDrawingUpdates()
        coordinator.isSyncingFromSwiftUI = true
        uiView.delegate = nil
        uiView.restoreAncestorScrollViews()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    private func applyTool(to canvas: PalmRejectingCanvasView, coordinator: Coordinator) {
        let canvasToolMatchesMode: Bool
        switch mode {
        case .highlight:
            canvasToolMatchesMode = (canvas.tool as? PKInkingTool)?.inkType == .marker
        case .handwriting:
            canvasToolMatchesMode = (canvas.tool as? PKInkingTool)?.inkType == .pencil
        case .selection:
            canvasToolMatchesMode = canvas.tool is PKLassoTool
        case .eraser:
            canvasToolMatchesMode = canvas.tool is PKEraserTool
        }

        guard coordinator.lastMode != mode
                || coordinator.lastColor != color
                || coordinator.lastStrokeWeight != strokeWeight
                || !canvasToolMatchesMode else {
            return
        }

        switch mode {
        case .highlight:
            canvas.tool = PKInkingTool(
                .marker,
                color: UIColor(color).withAlphaComponent(0.52),
                width: strokeWeight.highlightWidth
            )
        case .handwriting:
            canvas.tool = PKInkingTool(
                .pencil,
                color: UIColor.black.withAlphaComponent(0.88),
                width: strokeWeight.handwritingWidth
            )
        case .selection:
            canvas.tool = PKLassoTool()
        case .eraser:
            canvas.tool = PKEraserTool(.vector)
        }
        coordinator.lastMode = mode
        coordinator.lastColor = color
        coordinator.lastStrokeWeight = strokeWeight
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PagePencilCanvas
        var lastCanvasData: Data?
        var lastParentData: Data?
        var lastDrawingResetGeneration: Int?
        var isSyncingFromSwiftUI = false
        // Delegate callbacks can arrive in quick succession while SwiftUI is also
        // replacing drawings (notably after Delete All). Only the newest pending
        // canvas snapshot is allowed to update the parent binding.
        private var drawingUpdateGeneration: UInt64 = 0
        var lastMode: AnnotationMode?
        var lastColor: Color?
        var lastStrokeWeight: StrokeWeight?

        init(_ parent: PagePencilCanvas) {
            self.parent = parent
        }

        func invalidatePendingDrawingUpdates() {
            drawingUpdateGeneration &+= 1
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            guard !isSyncingFromSwiftUI else { return }
            parent.onDrawingBegan()
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            guard !isSyncingFromSwiftUI else { return }

            // PencilKit may deliver its final drawing-change callback immediately
            // around the end-of-tool callback. Yield once so that final snapshot
            // is committed before the history group is closed.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.parent.onDrawingEnded()
            }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isSyncingFromSwiftUI else { return }
            let updatedDrawing = canvasView.drawing
            let updatedData = updatedDrawing.dataRepresentation()
            guard updatedData != lastCanvasData else { return }

            lastCanvasData = updatedData
            drawingUpdateGeneration &+= 1
            let generation = drawingUpdateGeneration

            Task { @MainActor [weak self] in
                guard let self,
                      self.drawingUpdateGeneration == generation,
                      !self.isSyncingFromSwiftUI else {
                    return
                }

                // Do not let a delayed callback from an older canvas state
                // overwrite a newer parent-side operation such as Delete All.
                self.parent.drawing = updatedDrawing
            }
        }
    }
}

/// Coordinates temporary scroll locks across visible page canvases while Apple Pencil is actively annotating.
@MainActor
private final class ScrollViewPalmLockManager {
    static let shared = ScrollViewPalmLockManager()

    private final class WeakScrollView {
        weak var value: UIScrollView?
        init(_ value: UIScrollView) { self.value = value }
    }

    private var locksByScrollView: [ObjectIdentifier: (scrollView: WeakScrollView, holders: Set<ObjectIdentifier>)] = [:]

    func lock(_ scrollView: UIScrollView, holder: ObjectIdentifier) {
        let key = ObjectIdentifier(scrollView)
        var entry = locksByScrollView[key] ?? (WeakScrollView(scrollView), [])
        entry.holders.insert(holder)
        locksByScrollView[key] = entry
        if scrollView.panGestureRecognizer.isEnabled {
            scrollView.panGestureRecognizer.isEnabled = false
        }
        pruneDeallocated()
    }

    func releaseAll(for holder: ObjectIdentifier) {
        for key in Array(locksByScrollView.keys) {
            guard var entry = locksByScrollView[key] else { continue }
            if entry.holders.remove(holder) != nil {
                if entry.holders.isEmpty {
                    locksByScrollView.removeValue(forKey: key)
                    entry.scrollView.value?.panGestureRecognizer.isEnabled = true
                } else {
                    locksByScrollView[key] = entry
                }
            }
        }
        pruneDeallocated()
    }

    private func pruneDeallocated() {
        locksByScrollView = locksByScrollView.filter { $0.value.scrollView.value != nil }
    }
}

/// Passive recognizer restricted strictly to Apple Pencil touches so direct finger touches
/// are never intercepted, delayed, or mistaken for a palm.
private final class PencilTouchObserverRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private static let pencilTouchType = NSNumber(value: UITouch.TouchType.pencil.rawValue)
    private var activePencilTouches: Set<ObjectIdentifier> = []
    private var isPencilActive = false
    private let onPencilStateChange: (Bool) -> Void

    init(onPencilStateChange: @escaping (Bool) -> Void) {
        self.onPencilStateChange = onPencilStateChange
        super.init(target: nil, action: nil)
        allowedTouchTypes = [Self.pencilTouchType]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        for touch in touches where touch.type == .pencil {
            activePencilTouches.insert(ObjectIdentifier(touch))
        }
        syncPencilState(with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        syncPencilState(with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finishTouches(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finishTouches(touches, with: event)
    }

    override func reset() {
        super.reset()
        activePencilTouches.removeAll()
        setPencilActive(false)
    }

    private func finishTouches(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            activePencilTouches.remove(ObjectIdentifier(touch))
        }
        syncPencilState(with: event, excluding: touches)
        if activePencilTouches.isEmpty {
            state = .failed
        }
    }

    private func syncPencilState(with event: UIEvent?, excluding finishedTouches: Set<UITouch> = []) {
        if let allTouches = event?.allTouches {
            let livePencilIDs = Set(
                allTouches.compactMap { touch -> ObjectIdentifier? in
                    guard !finishedTouches.contains(touch),
                          touch.type == .pencil,
                          touch.phase == .began || touch.phase == .moved || touch.phase == .stationary else {
                        return nil
                    }
                    return ObjectIdentifier(touch)
                }
            )
            activePencilTouches.formIntersection(livePencilIDs)
        }
        setPencilActive(!activePencilTouches.isEmpty)
    }

    private func setPencilActive(_ active: Bool) {
        guard active != isPencilActive else { return }
        isPencilActive = active
        onPencilStateChange(active)
    }
}

/// Allows direct finger touches to scroll/swipe enclosing SwiftUI ScrollViews freely while
/// restricting annotations to Apple Pencil and suppressing accidental palm scrolling during strokes.
private final class PalmRejectingCanvasView: PKCanvasView {
    private static let pencilTouchType = NSNumber(value: UITouch.TouchType.pencil.rawValue)

    private let trackedScrollViews = NSHashTable<UIScrollView>.weakObjects()
    private var hasActivePencilTouch = false
    private var isDrawingGestureActive = false
    private var isScrollLocked = false
    private var isObservingResignActive = false
    private var unlockTask: Task<Void, Never>?
    private lazy var pencilObserver = PencilTouchObserverRecognizer { [weak self] isPencilActive in
        self?.handlePencilTouchStateChange(isPencilActive)
    }

    private var holderID: ObjectIdentifier { ObjectIdentifier(self) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureCanvas()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureCanvas()
    }

    private func configureCanvas() {
        backgroundColor = .clear
        isOpaque = false
        isScrollEnabled = false
        delaysContentTouches = false
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        panGestureRecognizer.isEnabled = false
        pinchGestureRecognizer?.isEnabled = false
        drawingPolicy = .pencilOnly
        drawingGestureRecognizer.addTarget(self, action: #selector(handleDrawingGesture(_:)))
        addGestureRecognizer(pencilObserver)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startObservingResignActiveIfNeeded()
            configureAncestorScrollViews()
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            stopObservingResignActive()
            restoreAncestorScrollViews()
        }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil {
            restoreAncestorScrollViews()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if panGestureRecognizer.isEnabled {
            panGestureRecognizer.isEnabled = false
        }
        if pinchGestureRecognizer?.isEnabled == true {
            pinchGestureRecognizer?.isEnabled = false
        }
        configureAncestorScrollViews()
    }

    func restoreAncestorScrollViews() {
        unlockTask?.cancel()
        unlockTask = nil
        hasActivePencilTouch = false
        isDrawingGestureActive = false
        isScrollLocked = false
        ScrollViewPalmLockManager.shared.releaseAll(for: holderID)
    }

    @objc private func handleAppWillResignActive() {
        restoreAncestorScrollViews()
    }

    @objc private func handleDrawingGesture(_ recognizer: UIGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            isDrawingGestureActive = true
        case .ended, .cancelled, .failed, .possible:
            isDrawingGestureActive = false
        @unknown default:
            isDrawingGestureActive = false
        }
        updateScrollLock()
    }

    private func handlePencilTouchStateChange(_ isPencilActive: Bool) {
        hasActivePencilTouch = isPencilActive
        updateScrollLock()
    }

    private func updateScrollLock() {
        let shouldLock = hasActivePencilTouch || isDrawingGestureActive

        if shouldLock {
            unlockTask?.cancel()
            unlockTask = nil
            setAncestorScrollingLocked(true)
        } else if isScrollLocked {
            unlockTask?.cancel()
            unlockTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled, let self else { return }
                guard !self.hasActivePencilTouch && !self.isDrawingGestureActive else { return }
                self.setAncestorScrollingLocked(false)
            }
        }
    }

    private func startObservingResignActiveIfNeeded() {
        guard !isObservingResignActive else { return }
        isObservingResignActive = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
    }

    private func stopObservingResignActive() {
        guard isObservingResignActive else { return }
        isObservingResignActive = false
        NotificationCenter.default.removeObserver(
            self,
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
    }

    private func configureAncestorScrollViews() {
        var ancestor = superview
        while let current = ancestor {
            if let scrollView = current as? UIScrollView {
                trackedScrollViews.add(scrollView)
                let currentTypes = scrollView.panGestureRecognizer.allowedTouchTypes
                if currentTypes.contains(Self.pencilTouchType) {
                    let filtered = currentTypes.filter { $0 != Self.pencilTouchType }
                    if !filtered.isEmpty {
                        scrollView.panGestureRecognizer.allowedTouchTypes = filtered
                    }
                }
                if isScrollLocked {
                    ScrollViewPalmLockManager.shared.lock(scrollView, holder: holderID)
                }
            }
            ancestor = current.superview
        }
    }

    private func setAncestorScrollingLocked(_ locked: Bool) {
        guard locked != isScrollLocked else { return }
        isScrollLocked = locked
        if locked {
            configureAncestorScrollViews()
            for scrollView in trackedScrollViews.allObjects {
                ScrollViewPalmLockManager.shared.lock(scrollView, holder: holderID)
            }
        } else {
            ScrollViewPalmLockManager.shared.releaseAll(for: holderID)
        }
    }
}
