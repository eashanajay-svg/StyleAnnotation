import SwiftUI

struct ContentView: View {
    var body: some View {
        ZStack {
            AppCanvasBackground()

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(.tint.opacity(0.12))
                        .frame(width: 96, height: 96)
                    Image(systemName: "pencil.tip.crop.circle.badge.plus")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(.tint)
                        .symbolRenderingMode(.hierarchical)
                }

                VStack(spacing: 6) {
                    Text("StyleAnnotation")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                    Text("Organize, annotate, and refine your documents.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(28)
            .appCard()
            .padding()
        }
    }
}

#Preview {
    ContentView()
}
