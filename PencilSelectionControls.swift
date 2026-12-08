import PencilKit
import SwiftUI

/// Provides a toggle for PencilKit's native lasso tool.
/// The lasso can select, move, and resize strokes. PencilKit does not expose
/// the lasso's selected strokes through PKCanvasView, so deletion is delegated
/// to the host rather than attempting to read a non-public API.
struct PencilSelectionControls: View {
    @Binding var isSelecting: Bool
    let canvas: () -> PKCanvasView?
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isSelecting.toggle()
                guard let canvas = canvas() else { return }
                canvas.tool = isSelecting
                    ? PKLassoTool()
                    : PKInkingTool(.pencil, color: .black, width: 2.2)
            } label: {
                Label(isSelecting ? "Done" : "Select", systemImage: "lasso")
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
}
