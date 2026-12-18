import SwiftUI

// How the chat looks around Play Mood: a banner when the partner invites you, and a warmer chat
// while it's on, so it's obvious at a glance that nothing is vanishing. The newest photo becomes
// the conversation's background.

/// Above the conversation while the partner's invitation waits for an answer: Join or Decline
/// right there, without opening the Play Mood menu.
struct PlayInviteBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var inviter: String? {
        guard model.play.state == "requested", let by = model.play.by, by != model.me else { return nil }
        return by
    }

    var body: some View {
        // Always a container, so the banner can slide in and out instead of popping.
        VStack(spacing: 0) {
            if let inviter {
                banner(inviter)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(AppModel.motion, value: inviter)
    }

    private func banner(_ inviter: String) -> some View {
        HStack(spacing: 12) {
            PlayMark(size: 40, pulsing: !reduceMotion)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(inviter) invites you to Play Mood")
                    .font(.subheadline.weight(.semibold))
                Text("Nothing vanishes until one of you ends it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button { Task { await model.stopPlay() } } label: {
                Label("Decline", image: "ph.x").labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .tint(.primary)
            Button { Task { await model.startPlay() } } label: {
                Text("Join").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(.play)
        }
        .controlSize(.small)
        .padding(12)
        .background(.regularMaterial, in: .rect(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.play.opacity(0.5), lineWidth: 1)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }
}

/// The ∞ in a filled circle: Play Mood's badge.
private struct PlayMark: View {
    var size: CGFloat
    var pulsing = false

    var body: some View {
        let mark = Image("ph.infinity-bold")
            .resizable()
            .frame(width: size * 0.55, height: size * 0.55)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.play, in: .circle)
            .accessibilityHidden(true)
        if pulsing {
            mark.phaseAnimator([false, true]) { view, up in
                view.scaleEffect(up ? 1.08 : 1)
            } animation: { _ in .easeInOut(duration: 0.9) }
        } else {
            mark
        }
    }
}

/// In the middle of the navigation bar: the partner's name, as in Messages, with Play Mood under it
/// while it's on.
struct ChatTitle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if let partner = model.partnerKnown { Text(partner).font(.headline) }
            // While they write: under their name, so the conversation itself stays still. It takes
            // Play Mood's line for that moment, so the title never grows past two lines.
            if model.partnerTyping {
                HStack(spacing: 4) {
                    TypingDots()
                    Text("typing")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("is typing")
            } else if model.playOn {
                // Not a Label: the toolbar would show only its icon.
                HStack(spacing: 3) {
                    Image("ph.infinity-bold").resizable().frame(width: 12, height: 12)
                    Text("Play Mood")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.play)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(AppModel.motion, value: model.playOn)
        .animation(AppModel.motion, value: model.partnerTyping)
        .accessibilityElement(children: .combine)
    }
}

/// Three small dots that swell and brighten one after the other, Signal's rhythm (a 1.5 s cycle,
/// 0.15 s apart). Still dots with Reduce Motion.
private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.5)
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { dot in
                    let swell = reduceMotion ? 0.5 : max(0, 1 - abs(phase - (0.3 + 0.15 * Double(dot))) / 0.3)
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 4, height: 4)
                        .scaleEffect(0.75 + 0.25 * swell)
                        .opacity(0.4 + 0.6 * swell)
                }
            }
        }
    }
}

/// Behind the conversation while Play Mood is on: the newest photo either of you sent in it,
/// dimmed so the bubbles stay readable. The photo dissolves away when Play Mood ends, like the photos themselves.
struct PlayMoodBackdrop: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var photo: AppModel.Backdrop? { model.shownBackdrop }

    var body: some View {
        ZStack {
            if let photo {
                PhotoBackdrop(image: photo.image)
                    .id(photo.id) // a new photo is a new view: the old one fades out under it
                    .transition(.asymmetric(insertion: .opacity, removal: reduceMotion ? .opacity : .vanish()))
            }
        }
        .ignoresSafeArea()
        .animation(AppModel.vanish, value: photo?.id)
        .accessibilityHidden(true)
    }
}

/// A photo filling the screen behind the conversation, kept out of screenshots like any photo
/// (`CaptureProof`), under a dark veil and a touch of the Play Mood color so text reads over it.
private struct PhotoBackdrop: View {
    let image: UIImage

    var body: some View {
        ZStack {
            Color.black
            CaptureProof(image: image, fill: true)
            LinearGradient(
                stops: [
                    .init(color: Color.play.opacity(0.35), location: 0),
                    .init(color: .black.opacity(0.25), location: 0.35),
                    .init(color: .black.opacity(0.45), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }
}

private struct PlayMoodKey: EnvironmentKey {
    static let defaultValue = false
}

private struct OverPhotoKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Play Mood is on: chat bubbles take its color.
    var playMood: Bool {
        get { self[PlayMoodKey.self] }
        set { self[PlayMoodKey.self] = newValue }
    }

    /// A photo is behind the conversation: the partner's bubbles turn to frosted glass to stay readable.
    var overPhoto: Bool {
        get { self[OverPhotoKey.self] }
        set { self[OverPhotoKey.self] = newValue }
    }
}
