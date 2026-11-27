import SwiftUI

/// Just above the message field while the server can't be reached, where it's seen before typing
/// something that won't go through. Retry tries again at once; it also goes by itself as soon as a
/// refresh works, which happens on its own when the phone gets back online.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playMood) private var playMood

    var body: some View {
        // Always a container, so the banner can slide in and out instead of popping.
        VStack(spacing: 0) {
            if let problem = model.connectionProblem {
                banner(problem)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(AppModel.motion, value: model.connectionProblem)
    }

    private func banner(_ problem: String) -> some View {
        HStack(spacing: 10) {
            Image("ph.wifi-slash")
                .resizable()
                .frame(width: 18, height: 18)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.orange, in: .circle)
                .accessibilityHidden(true)
            Text(problem)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { Task { await model.retry() } } label: {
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
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.orange.opacity(0.5), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }
}
