import CoreLocation
import SwiftUI

/// Where this phone is, for sharing a location, and the live location I'm sharing, if any: it sends
/// each new position to my partner as I move, also with the app in the background (the blue
/// location pill shows meanwhile), until its time is up or I stop it. It outlives the screen, so a
/// relaunch in the background picks it up again (`resume`).
@MainActor @Observable
final class LocationSharing: NSObject, CLLocationManagerDelegate {
    static let shared = LocationSharing()

    /// A live location I'm sharing: its message, and when it ends on its own.
    struct Live: Codable, Equatable {
        let id: String
        let until: Date
    }

    /// Kept across launches, so sharing goes on after iOS relaunches the app in the background.
    private(set) var live: Live? = LocationSharing.saved {
        didSet {
            if let live, let data = try? JSONEncoder().encode(live) {
                sharedDefaults.set(data, forKey: Self.key)
            } else {
                sharedDefaults.removeObject(forKey: Self.key)
            }
        }
    }

    var authorization: CLAuthorizationStatus = .notDetermined

    /// Told about each position I share (and the stop), so my bubble shows it at once.
    @ObservationIgnored var moved: (@MainActor (String, Location) -> Void)?

    private let manager = CLLocationManager()
    @ObservationIgnored private var session: CLBackgroundActivitySession?
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var ending: Task<Void, Never>?
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var lastSent: (location: CLLocation, at: Date)?

    private static let key = "liveLocation"
    private static var saved: Live? {
        sharedDefaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Live.self, from: $0) }
    }

    /// A position goes when I've moved this far since the last one…
    private static let minDistance: CLLocationDistance = 20
    /// …and at most this often; standing still, it goes again after `heartbeat`, so their phone
    /// can tell the position is still fresh.
    private static let minInterval: TimeInterval = 10
    private static let heartbeat: TimeInterval = 120

    override init() {
        super.init()
        manager.delegate = self
        authorization = manager.authorizationStatus
    }

    var allowed: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }

    /// Asks once, the first time a location is shared; answers whether Complice may use it.
    func authorize() async -> Bool {
        if authorization == .notDetermined {
            await withCheckedContinuation { continuation in
                waiting.append(continuation)
                manager.requestWhenInUseAuthorization()
            }
        }
        return allowed
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            guard status != .notDetermined else { return }
            self.waiting.forEach { $0.resume() }
            self.waiting = []
        }
    }

    /// Whether this message is the live location I'm sharing right now.
    func isSharing(_ id: String) -> Bool { live?.id == id && live.map { $0.until > .now } == true }

    // MARK: Live

    /// Starts sending my position for the live location `id`, sent from `location`, until `until`.
    /// One at a time: an earlier one stops first.
    func start(_ id: String, until: Date, from location: CLLocation) async {
        if live != nil { try? await stop() }
        live = Live(id: id, until: until)
        lastSent = (location, .now)
        run()
    }

    /// At launch: keeps sharing a live location that hasn't ended, as iOS expects of an app it
    /// relaunched in the background for one.
    func resume() {
        guard let live else { return }
        guard live.until > .now else { self.live = nil; return }
        run()
    }

    /// Stops sharing now: their phone shows it ended. If that can't reach them, it still stops
    /// here, and theirs shows it ended when its time is up.
    func stop() async throws {
        guard let live else { return }
        finish()
        guard var location = try SecureChannel.conversation.read({ c in c.shown.first { $0.id == live.id }?.location }) else { return }
        location.stoppedAt = .now
        moved?(live.id, location)
        try await SecureChannel.moveLocation(live.id, to: location)
    }

    private func run() {
        guard let live else { return }
        // Created while the app is in front (or relaunched for it): iOS then keeps the updates
        // coming in the background, with the blue pill.
        if session == nil { session = CLBackgroundActivitySession() }
        updates?.cancel()
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    guard let self, !Task.isCancelled, self.live == live, live.until > .now else { break }
                    if let location = update.location { await self.consider(location, for: live) }
                }
            } catch {
                print("live location updates stopped: \(error)")
            }
        }
        ending?.cancel()
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, live.until.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, self.live == live else { return }
            self.finish()
        }
    }

    /// Sends a position when I've moved enough, or a while has passed.
    private func consider(_ location: CLLocation, for live: Live) async {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy < 1000 else { return }
        let now = Date.now
        if let last = lastSent {
            let since = now.timeIntervalSince(last.at)
            let far = location.distance(from: last.location) >= Self.minDistance
            guard (far && since >= Self.minInterval) || since >= Self.heartbeat else { return }
        }
        // My message is gone (I deleted it before it arrived): nothing left to move.
        guard (try? SecureChannel.conversation.read({ c in c.shown.contains { $0.id == live.id } })) == true else {
            finish()
            return
        }
        lastSent = (location, now)
        let position = Location(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                                accuracy: location.horizontalAccuracy, at: location.timestamp, liveUntil: live.until)
        moved?(live.id, position)
        // One that can't go is skipped: the next carries a newer position anyway.
        do { try await SecureChannel.moveLocation(live.id, to: position) } catch { print("live location not sent: \(error)") }
    }

    private func finish() {
        updates?.cancel()
        updates = nil
        ending?.cancel()
        ending = nil
        session?.invalidate()
        session = nil
        lastSent = nil
        live = nil
    }
}
