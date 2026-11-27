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

/// In the navigation bar while Play Mood is on.
struct PlayMoodTitle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.playOn {
            Label {
                Text("Play Mood").font(.subheadline.weight(.semibold))
            } icon: {
                Image("ph.infinity-bold").resizable().frame(width: 16, height: 16)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.play, in: .capsule)
            .transition(.scale(scale: 0.8).combined(with: .opacity))
            .accessibilityLabel("Play Mood is on")
        }
    }
}

/// Behind the conversation while Play Mood is on: the newest photo either of you sent in it,
/// dimmed so the bubbles stay readable, or, before any photo, a glow of the Play Mood color from
/// the top (also when Settings › Play Mood turns photo backgrounds off). The photo dissolves away when Play Mood ends, like the photos themselves.
struct PlayMoodBackdrop: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var photo: AppModel.Backdrop? { model.shownBackdrop }

    var body: some View {
        ZStack {
            if model.playOn {
                glow.transition(.opacity)
            }
            if let photo {
                PhotoBackdrop(image: photo.image)
                    .id(photo.id) // a new photo is a new view: the old one fades out under it
                    .transition(.asymmetric(insertion: .opacity, removal: reduceMotion ? .opacity : .vanish()))
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: model.playOn)
        .animation(AppModel.vanish, value: photo?.id)
        .accessibilityHidden(true)
    }

    private var glow: some View {
        LinearGradient(
            stops: [
                .init(color: Color.play.opacity(0.22), location: 0),
                .init(color: Color.play.opacity(0.08), location: 0.45),
                .init(color: Color.play.opacity(0.04), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        )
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
