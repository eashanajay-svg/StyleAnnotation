import PencilKit
import SwiftUI

/// Adds PencilKit's native lasso selection controls to an annotation canvas.
/// The lasso supports selecting, dragging, and scaling handwritten strokes.
/// Keep the supplied drawing binding connected to the same PKDrawing used by
/// the canvas so the host's snapshot-based undo/redo history records transforms.
struct PencilSelectionControls: View {
    @Binding var isSelecting: Bool
    let canvas: () -> PKCanvasView?
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isSelecting.toggle()
                guard let canvas = canvas() else { return }
                canvas.tool = isSelecting ? PKLassoTool() : PKInkingTool(.pencil, color: .black, width: 2.2)
            } label: {
                Label(isSelecting ? "Done" : "Select", systemImage: " lasso")
            }
            .accessibilityHint("Select handwritten strokes to move or resize them")

            if isSelecting {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Selection", systemImage: "trash")
                }
                .accessibilityHint("Delete the currently selected handwritten strokes")
            }
        }
    }

    /// Removes the currently selected PencilKit strokes from a drawing and
    /// returns the updated drawing. Call from the host's normal annotation
    /// mutation path so its undo, redo, and autosave snapshots include deletion.
    static func deletingSelectedStrokes(from canvas: PKCanvasView) -> PKDrawing? {
        let selected = canvas.selectedStrokes
        guard !selected.isEmpty else { return nil }
        let selectedSet = Set(selected)
        let updated = PKDrawing(strokes: canvas.drawing.strokes.filter { !selectedSet.contains($0) })
        canvas.drawing = updated
        return updated
    }
}
