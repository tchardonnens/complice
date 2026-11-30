import SwiftUI

/// A view-once photo in its own window. It opens the photo (on the server too) as the window
/// appears; closing the window, or Escape, is the end of it, unless Play Mood lets it reopen.
struct PhotoWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var image: PlatformImage?
    @State private var failed = false
    @State private var zoomed = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(zoomed ? 2 : 1)
                    .onTapGesture(count: 2) { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { zoomed.toggle() } }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
            } else if failed {
                Text("This photo can't be opened any more.").foregroundStyle(.white.opacity(0.7))
            } else {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .overlay(alignment: .bottom) {
            if let photo {
                Text(photo.play == true && model.playOn
                     ? "From \(photo.from), in Play Mood: you can open it again while it's on."
                     : "From \(photo.from). Once you close this window it's gone.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.5), in: .capsule)
                    .padding(.bottom, 18)
            }
        }
        .frame(minWidth: 360, minHeight: 360)
        .onExitCommand { dismiss() }
        .task {
            guard let photo else { failed = true; return }
            let opened = await model.open(photo)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                image = opened
                failed = opened == nil
            }
        }
    }

    private var photo: PhotoInfo? { model.thread.first { $0.id == id } }
}
