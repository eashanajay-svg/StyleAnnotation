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
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    isSelecting.toggle()
                    guard let canvas = canvas() else { return }
                    canvas.tool = isSelecting
                        ? PKLassoTool()
                        : PKInkingTool(.pencil, color: .black, width: 2.2)
                }
            } label: {
                Label(isSelecting ? "Done" : "Select", systemImage: isSelecting ? "checkmark" : "lasso")
                    .labelStyle(.iconOnly)
                    .frame(width: 40, height: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(isSelecting ? .green : .accentColor)

            if isSelecting {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Selection", systemImage: "trash")
                        .labelStyle(.iconOnly)
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .transition(.scale.combined(with: .opacity))
            }
        }
    }
}
