import CoreImage.CIFilterBuiltins
import SwiftUI

/// First launch on the Mac: a QR code for the iPhone's Camera, as Signal Desktop links to the
/// phone. Complice on the iPhone asks before linking, then hands this Mac what it needs, sealed to
/// the key in the code. Until then this waits, checking every two seconds.
struct LinkView: View {
    let linked: () -> Void
    @Environment(AppModel.self) private var model
    @AppStorage("server", store: sharedDefaults) private var server = defaultServer
    @State private var waiting = Linking.Waiting()
    @State private var settingUp = false
    @State private var problem: String?
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 48) {
            qr
                .scaleEffect(appeared ? 1 : 0.9)
                .opacity(appeared ? 1 : 0)
            VStack(alignment: .leading, spacing: 18) {
                Text("Use Complice on your Mac").font(.largeTitle.bold())
                step(1, "Open the Camera on your iPhone.")
                step(2, "Point it at this code, then tap the Complice link.")
                step(3, "In Complice on your iPhone, choose Link Mac.")
                Text("Your Mac gets your messages and photos from then on, with the same safety number. Messages sent before stay on your iPhone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if settingUp {
                    Label { Text("Setting up…") } icon: { ProgressView().controlSize(.small) }
                } else if let problem {
                    Text(problem).foregroundStyle(.red).font(.callout)
                    Button("Show a New Code") { restart() }
                }
            }
            .frame(maxWidth: 380, alignment: .leading)
        }
        .padding(48)
        .frame(minWidth: 760, minHeight: 460)
        .onAppear { withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) { appeared = true } }
        .task(id: waiting.offer.id) { await wait() }
    }

    private var qr: some View {
        Group {
            if let image = qrImage {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: qrSide, height: qrSide)
            }
        }
        .padding(18)
        .background(.white, in: .rect(cornerRadius: 22))
        .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
        .overlay { if settingUp { RoundedRectangle(cornerRadius: 22).fill(.regularMaterial) } }
        .accessibilityLabel("QR code to link this Mac")
    }

    /// The post-quantum key makes the code denser (about 137 squares a side instead of 41), so it's drawn larger.
    private var qrSide: CGFloat { waiting.offer.quantumKey == nil ? 240 : 300 }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(String(n))
                .font(.callout.weight(.bold))
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.18), in: .circle)
            Text(text).font(.title3)
        }
    }

    private var qrImage: NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(waiting.offer.url.absoluteString.utf8)
        // A code on a screen isn't scuffed or folded: low error correction keeps the denser
        // post-quantum code at a size the iPhone's Camera reads easily.
        filter.correctionLevel = waiting.offer.quantumKey == nil ? "M" : "L"
        guard let output = filter.outputImage, let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }

    /// Checks for the iPhone's answer until it comes, then sets this Mac up as a linked device.
    private func wait() async {
        while !Task.isCancelled {
            do {
                if let provision = try await waiting.poll(server: server) {
                    withAnimation { settingUp = true }
                    try await SecureChannel.adopt(provision, label: Host.current().localizedName ?? "Mac")
                    await model.refresh()
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { linked() }
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                settingUp = false
                problem = "Linking didn't work: \(error.localizedDescription)"
                return
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func restart() {
        problem = nil
        waiting = Linking.Waiting()
    }
}
