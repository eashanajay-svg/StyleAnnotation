import SwiftUI

@main
struct SplashScreenApp: App {
    var body: some Scene {
        WindowGroup {
            SplashHostView()
        }
    }
}

private struct SplashHostView: View {
    @State private var isSplashVisible = true

    var body: some View {
        ZStack {
            LoadedView()

            if isSplashVisible {
                StartupSplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(.easeOut(duration: 0.25)) {
                isSplashVisible = false
            }
        }
    }
}

private struct LoadedView: View {
    var body: some View {
        Text("App loaded")
            .font(.title)
    }
}

private struct StartupSplashView: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(.systemBackground)

                Image("SplashLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(
                        width: geometry.size.width / 3,
                        height: geometry.size.height / 3
                    )
                    .accessibilityLabel("Loading")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }
}
