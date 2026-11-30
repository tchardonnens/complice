import PhotosUI
import SwiftUI

/// Stickers and GIFs to send, in a sheet over the conversation. Stickers: my own (cut out of my
/// photos, or saved from the conversation) and GIPHY's; GIFs: GIPHY's, or one from my photos.
/// GIPHY is searched by the Complice server, so GIPHY never learns who searched for what.
struct MediaPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The message being answered, if any.
    let replyTo: String?
    /// Called once something was picked, before the sheet closes.
    let onSend: () -> Void

    @AppStorage("mediaPickerTab", store: sharedDefaults) private var tab = Tab.stickers
    @State private var query = ""
    @State private var results: [GIF] = []
    @State private var state = SearchState.loading
    @State private var newSticker: PhotosPickerItem?
    @State private var photoGIF: PhotosPickerItem?

    enum Tab: String { case stickers, gifs }

    enum SearchState: Equatable {
        /// `more`: the next page is loading; `end`: there is no next page.
        case loading, ready, more, end
        /// The server can't search GIPHY: why, in words.
        case unavailable(String)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == .stickers && query.isEmpty { myStickers }
                    giphy
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(tab == .stickers ? "Search GIPHY Stickers" : "Search GIFs"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Kind", selection: $tab) {
                        Text("Stickers").tag(Tab.stickers)
                        Text("GIFs").tag(Tab.gifs)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image("ph.x").resizable().frame(width: 18, height: 18) }
                        .accessibilityLabel("Close")
                }
            }
            // A short pause after the last keystroke, so each letter isn't a search.
            .task(id: "\(tab.rawValue)|\(query)") {
                if !query.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
                guard !Task.isCancelled else { return }
                await search(from: 0)
            }
            .onChange(of: newSticker) {
                guard let item = newSticker else { return }
                newSticker = nil
                Task { if let data = try? await item.loadTransferable(type: Data.self) { await model.makeSticker(from: data) } }
            }
            .onChange(of: photoGIF) {
                guard let item = photoGIF else { return }
                photoGIF = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                    sent()
                    await model.sendGIF(data, replyTo: replyTo)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

    private var myStickers: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("My Stickers")
            if model.stickers.isEmpty && !model.makingSticker {
                // Nothing saved yet: the tile, with what it's for beside it.
                HStack(spacing: 12) {
                    makeSticker.frame(width: 80)
                    Text("Make one from a photo, or touch and hold a sticker your partner sends to keep it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    makeSticker
                    if model.makingSticker {
                        ProgressView().frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit)
                    }
                    ForEach(model.stickers) { sticker in
                        MyStickerCell(sticker: sticker) {
                            sent()
                            Task { await model.send(sticker, replyTo: replyTo) }
                        }
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
        }
    }

    private var makeSticker: some View {
        photoTile(selection: $newSticker, icon: "ph.plus").accessibilityLabel("Make a Sticker from a Photo")
    }

    /// The first cell of a grid: pick a photo to make a sticker, or to send as a GIF.
    private func photoTile(selection: Binding<PhotosPickerItem?>, icon: String) -> some View {
        PhotosPicker(selection: selection, matching: .images) {
            VStack(spacing: 4) {
                Image(icon).resizable().frame(width: 22, height: 22)
                Text("From Photos").font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .aspectRatio(1, contentMode: .fit)
    }

    @ViewBuilder private var giphy: some View {
        VStack(alignment: .leading, spacing: 8) {
            if query.isEmpty { header(tab == .stickers ? "Trending Stickers" : "Trending GIFs") }
            switch state {
            case .unavailable(let why), .failed(let why):
                Text(why).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24)
            case .loading where results.isEmpty:
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
            default:
                if results.isEmpty {
                    Text("Nothing found.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 24)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: tab == .stickers ? 4 : 3), spacing: 6) {
                    if tab == .gifs && query.isEmpty {
                        photoTile(selection: $photoGIF, icon: "ph.image")
                            .accessibilityLabel("Send a GIF from Photos")
                    }
                    ForEach(results) { gif in
                        GIFCell(gif: gif, fill: tab == .gifs) { preview in
                            sent()
                            Task { await model.send(gif, sticker: tab == .stickers, preview: preview, replyTo: replyTo) }
                        }
                        .onAppear { if gif.id == results.last?.id, state == .ready { Task { await search(from: results.count) } } }
                    }
                }
                Text("Powered by GIPHY").font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.top, 4)
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func sent() {
        onSend()
        dismiss()
    }

    // MARK: Search

    private func search(from offset: Int) async {
        let (tab, query) = (tab, query)
        state = offset == 0 ? .loading : .more
        if offset == 0 { results = [] }
        do {
            let page = try await API.searchGIFs(query, stickers: tab == .stickers, offset: offset)
            guard tab == self.tab, query == self.query else { return } // a newer search took over
            let known = Set(results.map(\.id))
            results += page.filter { !known.contains($0.id) }
            state = page.count < 30 ? .end : .ready // a short page is the last one
        } catch let error as API.Failure where error.status == 503 {
            state = .unavailable("GIF search isn't on yet: the Complice server needs a GIPHY key.")
        } catch let error as API.Failure where error.status == 404 {
            state = .unavailable("GIF search needs a newer Complice server.")
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            guard offset == 0 else { state = .ready; return }
            state = .failed("Can't reach Complice. Check your internet connection.")
        }
    }
}

/// One of my stickers: a tap sends it; its menu deletes it.
private struct MyStickerCell: View {
    @Environment(AppModel.self) private var model
    let sticker: Sticker
    let onTap: () -> Void
    @State private var data: Data?

    var body: some View {
        Button(action: onTap) {
            Group {
                if let data { AnimatedImage(data: data).scaledToFit() } else { Color.clear }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .task(id: sticker.id) { data = StickerLibrary.data(sticker) }
        .contextMenu {
            Button(role: .destructive) { model.remove(sticker) } label: { Label("Delete", image: "ph.trash") }
        }
        .accessibilityLabel("Sticker")
    }
}

/// A GIPHY result: its small preview, playing. A tap sends it, handing over the preview so the
/// bubble shows at once while the full GIF downloads.
private struct GIFCell: View {
    let gif: GIF
    /// GIFs fill their cell; stickers fit theirs, transparent.
    let fill: Bool
    let onTap: (Data?) -> Void
    @State private var data: Data?

    var body: some View {
        Button { onTap(data) } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let data {
                        if fill { AnimatedImage(data: data).scaledToFill() } else { AnimatedImage(data: data).scaledToFit() }
                    } else if fill {
                        Color(.secondarySystemBackground)
                    }
                }
                .clipShape(.rect(cornerRadius: fill ? 8 : 0, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .task(id: gif.id) { data = await GIFPreviews.load(gif.preview.url) }
        .accessibilityLabel(gif.title.isEmpty ? "GIF" : gif.title)
    }
}

/// Previews fetched through the server, kept in memory while the app runs.
@MainActor
enum GIFPreviews {
    private static let cache = NSCache<NSString, NSData>()

    static func load(_ url: String) async -> Data? {
        if let hit = cache.object(forKey: url as NSString) { return hit as Data }
        guard let data = try? await API.gifFile(url) else { return nil }
        cache.setObject(data as NSData, forKey: url as NSString)
        return data
    }
}
