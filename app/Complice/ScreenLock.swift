import LocalAuthentication
import SwiftUI

/// Signal's Screen Lock: with it on, Complice asks for Face ID (or the passcode) when it opens, and
/// again when it comes back after `lockAfter` seconds away. Nothing of the conversation is drawn
/// behind it, so no message is marked seen while locked.
struct LockScreen: View {
    let unlock: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    /// Asked once each time the app comes forward; after a cancel, the button asks again.
    @State private var asked = false

    var body: some View {
        VStack(spacing: 16) {
            Image("ph.shield-check-fill").resizable().frame(width: 56, height: 56)
            Text("Complice Is Locked").font(.title3.weight(.semibold))
            Button { Task { await authenticate() } } label: { Text("Unlock").frame(minWidth: 160) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .foregroundStyle(Color(.systemBackground))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .task(id: scenePhase) {
            switch scenePhase {
            case .active where !asked:
                asked = true
                await authenticate()
            case .background:
                asked = false
            default:
                break
            }
        }
    }

    private func authenticate() async {
        let context = LAContext()
        var error: NSError?
        // No passcode on this phone: there's nothing to unlock with, so a lock would shut them out.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return unlock() }
        // No animation: the conversation shows the moment Face ID says yes.
        if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Complice")) == true { unlock() }
    }
}

/// Covers the app while it isn't in front, so the app switcher never shows the conversation.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color(.systemBackground)
            Image("ph.shield-check-fill").resizable().frame(width: 56, height: 56).foregroundStyle(.secondary)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Whether this phone has Face ID, Touch ID or a passcode to lock with.
var canScreenLock: Bool {
    var error: NSError?
    return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
}
