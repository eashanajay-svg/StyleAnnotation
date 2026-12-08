import Combine
import PDFKit
import PencilKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

private enum AnnotationMode: String, CaseIterable {
    case highlight = "Highlight"
    case handwriting = "Handwriting"
    case selection = "Select"
    case note = "Note"

    var symbol: String {
        switch self {
        case .highlight: return "highlighter"
        case .handwriting: return "pencil.tip"
        case .selection: return "lasso"
        case .note: return "note.text"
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

private struct StickyNote: Identifiable, Equatable {
    var id = UUID()
    var text = ""
    var drawing = PKDrawing()
    var handwritingEnabled = true
    var offset = CGSize.zero
    var size = CGSize(width: 210, height: 190)

    static func == (lhs: StickyNote, rhs: StickyNote) -> Bool {
        lhs.id == rhs.id
            && lhs.text == rhs.text
            && lhs.drawing.dataRepresentation() == rhs.drawing.dataRepresentation()
            && lhs.handwritingEnabled == rhs.handwritingEnabled
            && lhs.offset == rhs.offset
            && lhs.size == rhs.size
    }

    init(saved: SavedStickyNote) {
        id = saved.id
        text = saved.text
        drawing = (try? PKDrawing(data: saved.drawingData)) ?? PKDrawing()
        handwritingEnabled = saved.handwritingEnabled
        offset = CGSize(width: saved.offsetX, height: saved.offsetY)
        size = CGSize(width: saved.width, height: saved.height)
    }

    init() { }

    init(offset: CGSize) {
        self.offset = offset
    }

    var saved: SavedStickyNote {
        SavedStickyNote(
            id: id,
            text: text,
            drawingData: drawing.dataRepresentation(),
            handwritingEnabled: handwritingEnabled,
            offsetX: offset.width,
            offsetY: offset.height,
            width: size.width,
            height: size.height
        )
    }
}

private struct AnnotationSnapshot: Equatable {
    let drawing: PKDrawing
    let stickyNotes: [StickyNote]

    static func == (lhs: AnnotationSnapshot, rhs: AnnotationSnapshot) -> Bool {
        lhs.drawing.dataRepresentation() == rhs.drawing.dataRepresentation()
            && lhs.stickyNotes == rhs.stickyNotes
    }
}

private final class CanvasController: ObservableObject {
    weak var canvasView: PKCanvasView?
