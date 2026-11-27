import SwiftUI

/// Just above the message field (and at the bottom of the Mood tab) when something didn't go
/// through. Either the server can't be reached: Retry tries again at once, and the banner also goes
/// by itself as soon as a refresh works, which happens on its own when the phone gets back online.
/// Or something the user just did failed and was undone on screen: Retry does it again, and the
/// banner can be dismissed. A failed action shows first, since it's the newer news.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playMood) private var playMood

    private enum Shown: Equatable {
        case failure(AppModel.Failure)
        case connection(String)
        /// Offline, but the partner's phone is in range: offered, connecting, or connected.
        case nearby(Nearby.State)
    }

    private var shown: Shown? {
        if let failure = model.failure { return .failure(failure) }
        guard let problem = model.connectionProblem else { return nil }
        return [.found, .connecting, .connected].contains(model.nearby.state) ? .nearby(model.nearby.state) : .connection(problem)
    }

    var body: some View {
        // Always a container, so the banner can slide in and out instead of popping.
        VStack(spacing: 0) {
            switch shown {
            case .failure(let failure):
                banner(icon: "ph.warning-circle", color: .red, title: failure.what, detail: failure.why,
                       retry: failure.retry == nil ? nil : { await model.retryFailure() },
                       dismiss: { model.dismissFailure() })
                    .id(failure.id)
                    .transition(transition)
            case .connection(let problem):
                banner(icon: "ph.wifi-slash", color: .orange, title: nil, detail: problem,
                       retry: { await model.retry() }, dismiss: nil)
                    .transition(transition)
            case .nearby(let state):
                let name = model.partnerName
                banner(icon: "ph.bluetooth", color: .blue,
                       title: state == .connected ? "Connected to \(name)'s phone" : "\(name)'s phone is nearby",
                       detail: state == .connected ? "Messages go straight to it until you're back online. Photos wait for the internet."
                                                   : "No internet, but your messages can go straight to it.",
                       retry: nil, dismiss: nil,
                       action: state == .connected ? nil : ("Connect", state == .connecting, { model.nearby.connect() }))
                    .transition(transition)
            case nil:
                EmptyView()
            }
        }
        .animation(AppModel.motion, value: shown)
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    private func banner(icon: String, color: Color, title: String?, detail: String,
                        retry: (() async -> Void)?, dismiss: (() -> Void)?,
                        action: (title: String, busy: Bool, run: () -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Image(icon)
                .resizable()
                .frame(width: 18, height: 18)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let title {
                    Text(title).font(.footnote.weight(.semibold))
                }
                Text(detail)
                    .font(title == nil ? .footnote.weight(.medium) : .caption)
                    .foregroundStyle(title == nil ? .primary : .secondary)
            }
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let retry {
                Button { Task { await retry() } } label: {
                    ZStack {
                        // Both laid out, so the button keeps its width while the spinner shows.
                        Text("Retry").font(.footnote.weight(.semibold)).opacity(model.retrying ? 0 : 1)
                        if model.retrying { ProgressView().controlSize(.mini) }
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(playMood ? .play : .primary)
                .disabled(model.retrying)
                .accessibilityLabel(model.retrying ? "Retrying" : "Retry")
            }
            if let action {
                Button(action: action.run) {
                    ZStack {
                        Text(action.title).font(.footnote.weight(.semibold)).opacity(action.busy ? 0 : 1)
                        if action.busy { ProgressView().controlSize(.mini) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.blue)
                .disabled(action.busy)
                .accessibilityLabel(action.busy ? "Connecting" : action.title)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image("ph.x").resizable().frame(width: 14, height: 14).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(color.opacity(0.5), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }
}
