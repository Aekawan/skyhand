import SwiftUI

/// Picks up exactly where the system launch screen (LaunchBackground + LaunchMark, centred) leaves
/// off, then gets out of the way: a short hold, the mark lifts slightly and everything fades.
/// About half a second in total; with Reduce Motion it only fades.
struct SplashOverlay: View {
    @State private var visible = true
    @State private var lifted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if visible {
            ZStack {
                Color("LaunchBackground").ignoresSafeArea()
                Image("LaunchMark")
                    .scaleEffect(lifted && !reduceMotion ? 1.06 : 1)
                    .opacity(lifted ? 0 : 1)
            }
            .opacity(lifted ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .milliseconds(220))
                withAnimation(.easeOut(duration: 0.32)) { lifted = true }
                try? await Task.sleep(for: .milliseconds(340))
                visible = false
            }
        }
    }
}
