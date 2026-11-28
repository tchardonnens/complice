import SwiftUI
import UIKit

/// The app icons to choose from: the same two hearts in other colors (tools/make-alt-icons.js).
/// `name` is the alternate icon's asset name, nil for the main one.
private let appIcons: [(key: String, label: String, name: String?)] = [
    ("Classic", "Classic", nil),
    ("Paper", "Paper", "AppIcon-Paper"),
    ("Play", "Play Mood", "AppIcon-Play"),
    ("Sunset", "Sunset", "AppIcon-Sunset"),
    ("Midnight", "Midnight", "AppIcon-Midnight"),
    ("Ruby", "Ruby", "AppIcon-Ruby"),
]

/// Settings › App Icon: a grid of the icons; the chosen one is ringed at once, and iOS confirms the
/// change with its own short alert.
struct AppIconPicker: View {
    @State private var current = UIApplication.shared.alternateIconName
    @State private var failed: String?

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
            ForEach(appIcons, id: \.key) { icon in
                let selected = icon.name == current
                Button { choose(icon.name) } label: {
                    VStack(spacing: 6) {
                        Image("IconPreview-\(icon.key)")
                            .resizable()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Color(.separator), lineWidth: 0.5))
                            .padding(4)
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(Color.ink, lineWidth: 2.5)
                                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                                }
                            }
                        Text(icon.label)
                            .font(.caption)
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(icon.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
        .sensoryFeedback(.selection, trigger: current)
        .alert("The Icon Didn't Change", isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failed ?? "")
        }
    }

    /// Rings the new one at once; if iOS refuses, the ring goes back.
    private func choose(_ name: String?) {
        guard name != current else { return }
        let previous = current
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { current = name }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(name)
            } catch {
                withAnimation(AppModel.motion) { current = previous }
                failed = error.localizedDescription
            }
        }
    }
}
