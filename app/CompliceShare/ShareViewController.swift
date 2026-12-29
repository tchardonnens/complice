import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Share → Complice" from Photos (including the Face ID–locked Hidden album, which apps can't
/// read themselves): sends the photo as a view-once photo to the partner.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let provider = (extensionContext?.inputItems as? [NSExtensionItem])?
            .lazy.compactMap(\.attachments).joined()
            .first { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        let host = UIHostingController(rootView: ShareView(provider: provider) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct ShareView: View {
    let provider: NSItemProvider?
    let done: () -> Void

    @State private var jpeg: Data?
    /// What the first Send sealed: sending again sends the same photo.
    @State private var sealed: SecureChannel.SealedPhoto?
    @State private var status: String?
    @State private var sending = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let jpeg, let image = UIImage(data: jpeg) {
                    Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 12))
                } else if status == nil {
                    ProgressView()
                }
                if let status { Text(status).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                Text("Your partner can open it once.").font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxHeight: .infinity)
            .navigationTitle("View-once photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
                ToolbarItem(placement: .confirmationAction) {
                    if sending { ProgressView() } else {
                        Button("Send") { Task { await send() } }.bold().disabled(jpeg == nil)
                    }
                }
            }
        }
        .tint(.ink)
        .task { await load() }
    }

    private func load() async {
        guard let provider else { status = "There's no photo to send."; return }
        do {
            let data: Data = try await withCheckedThrowingContinuation { done in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                    if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                }
            }
            jpeg = uploadJPEG(data)
            if jpeg == nil { status = "Couldn't read that photo." }
        } catch {
            status = error.localizedDescription
        }
    }

    private func send() async {
        guard let jpeg else { return }
        sending = true
        defer { sending = false }
        do {
            let photo = try sealed ?? SecureChannel.SealedPhoto(jpeg)
            sealed = photo
            try await SecureChannel.sendPhoto(photo)
            done()
        } catch {
            status = error.localizedDescription
        }
    }
}
