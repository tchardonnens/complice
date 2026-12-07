import SwiftUI
import UIKit
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

/// Where the law asks apps to check age (some US states, Brazil, and others as they come; Apple
/// says so through `isEligibleForAgeFeatures`), asks iOS for the age range at each launch and keeps
/// out anyone under `Legal.minimumAge`. Elsewhere, and before iOS 26.2, nothing is asked: setup's
/// "you confirm you're 13 or older" stands. Any failure lets the person in, so a glitch in Apple's
/// service never locks a couple out of their conversation.
@MainActor
enum AgeCheck {
    /// Set by the last answer, so the app stays closed to a child between launches and opens again
    /// if a parent corrects the age.
    static let tooYoungKey = "underMinimumAge"

    static func run() async {
        #if canImport(DeclaredAgeRange)
        guard #available(iOS 26.2, *) else { return }
        do {
            guard try await AgeRangeService.shared.isEligibleForAgeFeatures, let screen = presenter() else { return }
            let response = try await AgeRangeService.shared.requestAgeRange(ageGates: Legal.minimumAge, in: screen)
            if case let .sharing(range) = response {
                // The region may use its own gates (13, 16, 18): under 13 is any range that ends below it.
                let tooYoung = range.upperBound.map { $0 < Legal.minimumAge } ?? false
                sharedDefaults.set(tooYoung, forKey: tooYoungKey)
            }
        } catch {
            // Not available, or no answer: try again next launch.
        }
        #endif
    }

    /// The screen on top, to present Apple's sheet from.
    private static func presenter() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

/// Shown instead of the app to someone under the minimum age, where iOS says so.
struct TooYoungView: View {
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image("ph.hand")
                .resizable()
                .frame(width: 64, height: 64)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Complice Is for 13 and Older")
                .font(.title.bold())
                .multilineTextAlignment(.center)
            Text("The age on this iPhone's Apple Account is under 13. If that's wrong, a parent or guardian can change it in Settings, then open Complice again.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Link("Terms of Use", destination: Legal.terms).font(.footnote)
        }
        .padding(32)
    }
}
