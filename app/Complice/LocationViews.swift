import CoreLocation
import MapKit
import SwiftUI

/// ＋ › Location, as in WhatsApp: a map of where I am, Share Live Location (for 1 to 12 hours),
/// Send Your Current Location, a spot I moved the map to, or a place nearby or searched for.
struct LocationPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    /// The message this one answers, if any.
    let replyTo: String?
    /// Called as it sends, so the reply bar can close.
    let onSend: () -> Void
    @State private var sharing = LocationSharing.shared
    @State private var here: CLLocation?
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    /// The map's centre, once I've moved it away from where I am: that spot can be sent.
    @State private var pinned: CLLocationCoordinate2D?
    @State private var places: [MKMapItem] = []
    @State private var query = ""
    @State private var choosingLive = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    map
                        .frame(height: 280)
                        .listRowInsets(EdgeInsets())
                }
                if sharing.authorization == .denied || sharing.authorization == .restricted {
                    Section {
                        Text("Complice can't see where you are. You can still send a place you search for.")
                        Button("Allow in Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
                Section {
                    if let live = sharing.live, live.until > .now {
                        Button(role: .destructive) { stopLive() } label: {
                            row("Stop Sharing Live Location", detail: "Live until \(live.until.formatted(date: .omitted, time: .shortened))", image: "ph.broadcast")
                        }
                    } else {
                        Button { choosingLive = true } label: {
                            row("Share Live Location", detail: "Updated as you move, for up to 12 hours", image: "ph.broadcast")
                        }
                        .disabled(here == nil)
                    }
                    if let pinned {
                        Button { send(Location(latitude: pinned.latitude, longitude: pinned.longitude, at: .now)) } label: {
                            row("Send This Location", detail: "The spot under the pin", image: "ph.map-pin")
                        }
                    } else {
                        Button { sendHere() } label: {
                            row("Send Your Current Location",
                                detail: here.map { "Accurate to \(Int($0.horizontalAccuracy.rounded())) m" } ?? "Finding where you are…",
                                image: "ph.navigation-arrow")
                        }
                        .disabled(here == nil)
                    }
                }
                if !places.isEmpty {
                    Section(query.isEmpty ? "Nearby" : "Places") {
                        ForEach(places, id: \.self) { item in
                            Button { send(item) } label: { row(item.name ?? "Place", detail: address(item), image: "ph.map-pin") }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search for a place")
            .task { await follow() }
            .task(id: SearchKey(query: query, found: here != nil)) { await search() }
            .confirmationDialog("Share Live Location", isPresented: $choosingLive, titleVisibility: .visible) {
                ForEach(Location.liveHours, id: \.self) { hours in
                    Button(hours == 1 ? "For 1 Hour" : "For \(hours) Hours") { startLive(hours: hours) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(model.partnerName) sees where you are as you move, until the time is up or you stop. Like your messages, it's end-to-end encrypted.")
            }
            .navigationTitle("Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private var map: some View {
        Map(position: $camera) {
            UserAnnotation()
            ForEach(places, id: \.self) { item in
                Marker(item: item)
            }
        }
        .mapControls { MapUserLocationButton() }
        .onMapCameraChange(frequency: .continuous) { context in
            let center = context.region.center
            let away = here.map { CLLocation(latitude: center.latitude, longitude: center.longitude).distance(from: $0) > 40 } ?? false
            pinned = camera.followsUserLocation || !away ? nil : center
        }
        .overlay {
            if pinned != nil {
                Image("ph.map-pin")
                    .resizable()
                    .frame(width: 36, height: 36)
                    .foregroundStyle(.red)
                    .shadow(radius: 2)
                    .offset(y: -18) // its point on the centre
                    .allowsHitTesting(false)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(AppModel.motion, value: pinned == nil)
    }

    private func row(_ title: String, detail: String?, image: String) -> some View {
        HStack(spacing: 12) {
            Image(image).resizable().frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func address(_ item: MKMapItem) -> String? {
        item.placemark.title.flatMap { $0 == item.name ? nil : $0 }
    }

    /// Where I am, kept fresh while the picker is open.
    private func follow() async {
        guard await sharing.authorize() else { return }
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let location = update.location, location.horizontalAccuracy >= 0 { here = location }
            }
        } catch {
            print("location updates stopped: \(error)")
        }
    }

    struct SearchKey: Equatable {
        let query: String
        let found: Bool
    }

    /// Places nearby, or those matching what I typed, near me if Complice knows where I am.
    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        do {
            if text.isEmpty {
                guard let here else { places = []; return }
                let request = MKLocalPointsOfInterestRequest(center: here.coordinate, radius: 500)
                let found = try await MKLocalSearch(request: request).start()
                places = Array(found.mapItems.prefix(15))
            } else {
                try await Task.sleep(for: .seconds(0.3)) // typing on: this search is cancelled
                let request = MKLocalSearch.Request()
                request.naturalLanguageQuery = text
                request.resultTypes = [.pointOfInterest, .address]
                if let here { request.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 20_000, longitudinalMeters: 20_000) }
                let found = try await MKLocalSearch(request: request).start()
                places = Array(found.mapItems.prefix(15))
            }
        } catch is CancellationError {
        } catch {
            if !text.isEmpty { places = [] }
        }
    }

    private func sendHere() {
        guard let here else { return }
        send(Location(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude,
                      accuracy: here.horizontalAccuracy, at: here.timestamp))
    }

    private func send(_ item: MKMapItem) {
        let coordinate = item.placemark.coordinate
        send(Location(latitude: coordinate.latitude, longitude: coordinate.longitude, name: item.name, address: address(item), at: .now))
    }

    private func send(_ location: Location) {
        onSend()
        dismiss()
        Task { _ = await model.shareLocation(location, replyTo: replyTo) }
    }

    private func startLive(hours: Int) {
        guard let here else { return }
        let until = Date.now.addingTimeInterval(TimeInterval(hours) * 3600)
        let start = Location(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude,
                             accuracy: here.horizontalAccuracy, at: here.timestamp, liveUntil: until)
        onSend()
        dismiss()
        Task {
            guard let id = await model.shareLocation(start, replyTo: replyTo) else { return }
            await LocationSharing.shared.start(id, until: until, from: here)
        }
    }

    private func stopLive() {
        Task {
            do { try await sharing.stop() } catch { model.fail("Your live location may still show on \(model.partnerName)'s phone until its time is up", error) }
        }
    }
}

/// A location in the conversation: a small map with the pin, and under it what it is. A live one
/// says until when and how fresh it is; mine can be stopped from it. A tap opens the big map.
struct LocationBubble: View {
    @Environment(AppModel.self) private var model
    @Environment(\.playMood) private var playMood
    let message: ChatMessage
    let location: Location
    let mine: Bool
    let first: Bool
    let last: Bool
    @State private var open = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            Button { open = true } label: {
                VStack(alignment: .leading, spacing: 0) {
                    LocationMap(location: location, from: message.from, live: location.isSharing(at: now))
                        .frame(height: 150)
                        .allowsHitTesting(false)
                    HStack(spacing: 10) {
                        Image(location.isLive ? "ph.broadcast" : "ph.map-pin").resizable().frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(location.title(from: message.from, mine: mine, now: now))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if let detail = location.detail(now: now) {
                                Text(detail).font(.caption).opacity(0.75).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
            .buttonStyle(.plain)
            .frame(width: 250)
            .foregroundStyle(textColor)
            .background(fill)
            .clipShape(shape)
            .contentShape(shape)
        }
        .animation(AppModel.motion, value: location)
        .fullScreenCover(isPresented: $open) { LocationViewer(id: message.id).environment(model) }
    }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: !mine && !first ? 5 : 20, bottomLeadingRadius: !mine && !last ? 5 : 20,
            bottomTrailingRadius: mine && !last ? 5 : 20, topTrailingRadius: mine && !first ? 5 : 20, style: .continuous)
    }

    private var textColor: Color { mine ? (playMood ? Color.white : Color(.systemBackground)) : Color.primary }

    private var fill: Color {
        switch (mine, playMood) {
        case (true, true): .play
        case (true, false): .primary
        case (false, true): Color.play.opacity(0.14)
        case (false, false): Color(.secondarySystemBackground)
        }
    }
}

/// The big map of a location, following a live one as it moves (until I move the map myself), with
/// Open in Maps and, for my live location on this phone, Stop Sharing.
struct LocationViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let id: String
    @State private var position: MapCameraPosition = .automatic
    @State private var sharing = LocationSharing.shared

    private var message: ChatMessage? { model.messages.first { $0.id == id } }

    var body: some View {
        NavigationStack {
            Group {
                if let message, let location = message.location {
                    let mine = message.from == model.me
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Map(position: $position) {
                            UserAnnotation()
                            LocationMap.pin(location: location, from: message.from, live: location.isSharing(at: context.date))
                        }
                        .mapControls {
                            MapUserLocationButton()
                            MapCompass()
                        }
                        .safeAreaInset(edge: .bottom) {
                            card(location, message: message, mine: mine, now: context.date)
                        }
                    }
                    .onAppear { position = LocationMap.camera(location, span: 1500) }
                    .onChange(of: location) { _, moved in
                        // A live location moves: the map follows, unless I've moved it myself.
                        if !position.positionedByUser { withAnimation { position = LocationMap.camera(moved, span: 1500) } }
                    }
                } else {
                    ContentUnavailableView("This location is gone", image: "ph.map-pin")
                }
            }
            .navigationTitle(message.map { $0.from == model.me ? "Your Location" : $0.from } ?? "Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func card(_ location: Location, message: ChatMessage, mine: Bool, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(location.title(from: message.from, mine: mine, now: now)).font(.headline)
                if let detail = location.detail(now: now) {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button { openURL(location.mapsURL) } label: {
                    Label("Open in Maps", image: "ph.map-pin").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                if mine, sharing.isSharing(message.id) {
                    Button(role: .destructive) {
                        Task {
                            do { try await sharing.stop() } catch { model.fail("Your live location may still show on \(model.partnerName)'s phone until its time is up", error) }
                        }
                    } label: {
                        Label("Stop Sharing", image: "ph.x").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.regularMaterial, in: .rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}
