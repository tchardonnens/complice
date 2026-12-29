import MultipeerConnectivity

/// While the server can't be reached, looks for the partner's phone nearby (Bluetooth or Wi-Fi
/// straight between the phones) and, once the user taps Connect, sends what would have gone through
/// the server directly to it. It carries the same Signal ciphertext. Both apps must be open: iOS
/// ends the link when either goes to the background.
@MainActor @Observable
final class Nearby: NSObject {
    enum State: Equatable {
        /// `listening`: open and online, findable by the partner's phone when it's the one offline.
        case off, listening, looking, found, connecting, connected
    }

    private(set) var state = State.off
    /// An envelope from the partner's phone, to decrypt like one from the server.
    @ObservationIgnored var onEnvelope: ((Envelope) -> Void)?
    /// The link is up: messages that waited can go.
    @ObservationIgnored var onConnected: (() -> Void)?

    private static let service = "complice-near"
    /// Random, so nearby phones never see a name.
    @ObservationIgnored private let me = MCPeerID(displayName: String(UUID().uuidString.prefix(8)))
    @ObservationIgnored private var session: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private var partner: MCPeerID?
    /// What both phones of the couple advertise and only they can compute (see `SecureChannel.nearbyToken`).
    @ObservationIgnored private var token: String?

    /// How long it looks before giving up, to spare the battery while offline for a long time.
    private static let lookFor: Duration = .seconds(120)
    @ObservationIgnored private var giveUp: Task<Void, Never>?

    /// While the app is open: lets the partner's phone find this one and connect, without looking itself.
    func listen() {
        guard state == .off, let token = try? SecureChannel.nearbyToken() else { return }
        self.token = token
        let session = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        let advertiser = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: ["t": token], serviceType: Self.service)
        advertiser.delegate = self
        let browser = MCNearbyServiceBrowser(peer: me, serviceType: Self.service)
        browser.delegate = self
        (self.session, self.advertiser, self.browser) = (session, advertiser, browser)
        advertiser.startAdvertisingPeer()
        state = .listening
    }

    /// Looks for the partner's phone for two minutes (again, if already looking); needs a partner
    /// whose keys this phone has. Found or connected, it keeps going.
    func look() {
        #if DEBUG
        // The Simulator has no partner phone in range: the App Store screenshots stage the link (StoreShots).
        if UserDefaults.standard.bool(forKey: "storeShotsNearby") { state = .connected; return }
        #endif
        listen()
        if state == .listening {
            browser?.startBrowsingForPeers()
            browsing = true
            state = .looking
        }
        guard state == .looking else { return }
        giveUp?.cancel()
        giveUp = Task {
            try? await Task.sleep(for: Self.lookFor)
            guard !Task.isCancelled, self.state == .looking else { return }
            self.quiet()
        }
    }

    @ObservationIgnored private var browsing = false

    /// Stops looking (back online, or two minutes without finding them) but stays findable, and
    /// keeps a link that's up: the partner's phone may still be offline.
    func quiet() {
        giveUp?.cancel()
        if browsing { browser?.stopBrowsingForPeers() }
        browsing = false
        if [.looking, .found].contains(state) { (partner, state) = (nil, .listening) }
    }

    func stop() {
        giveUp?.cancel()
        guard state != .off else { return }
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        browsing = false
        (session, advertiser, browser, partner, token) = (nil, nil, nil, nil, nil)
        state = .off
    }

    /// The banner's Connect, once the partner's phone has been seen. Their phone accepts on its own.
    func connect() {
        guard state == .found, let partner, let session, let token else { return }
        browser?.invitePeer(partner, to: session, withContext: Data(token.utf8), timeout: 20)
        state = .connecting
    }

    /// Sends one envelope to the partner's phone; false when not connected or it didn't go.
    func send(kind: UInt8, body: String) -> Bool {
        guard state == .connected, let session, let partner,
              let frame = try? JSONEncoder().encode(Frame(id: UUID().uuidString, kind: kind, body: body))
        else { return false }
        return (try? session.send(frame, toPeers: [partner], with: .reliable)) != nil
    }

    private struct Frame: Codable {
        let id: String
        let kind: UInt8
        let body: String
    }

    private func received(_ data: Data, from peer: MCPeerID) {
        guard peer == partner, let frame = try? JSONDecoder().decode(Frame.self, from: data) else { return }
        // The sender's name comes from this phone's own record of the partner, never from the frame.
        onEnvelope?(Envelope(id: "nearby-" + frame.id, from: "", at: .now, kind: frame.kind, body: frame.body))
    }
}

extension Nearby: MCNearbyServiceBrowserDelegate, MCNearbyServiceAdvertiserDelegate, MCSessionDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peer: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        let token = info?["t"]
        Task { @MainActor in
            guard token != nil, token == self.token, self.state == .looking else { return }
            self.partner = peer
            self.state = .found
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peer: MCPeerID) {
        Task { @MainActor in
            guard peer == self.partner, self.state == .found else { return }
            self.partner = nil
            self.state = .looking
            self.look() // a fresh two minutes from losing them
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peer: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            // Both tapped Connect: one of the two invitations goes through, the same one on both phones.
            let bothInvited = self.state == .connecting && peer == self.partner && self.me.displayName < peer.displayName
            guard let token = self.token, context == Data(token.utf8), let session = self.session,
                  bothInvited || [.listening, .looking, .found].contains(self.state)
            else { return invitationHandler(false, nil) }
            self.partner = peer
            self.state = .connecting
            invitationHandler(true, session)
        }
    }

    nonisolated func session(_ session: MCSession, peer: MCPeerID, didChange change: MCSessionState) {
        Task { @MainActor in
            guard peer == self.partner, self.state != .off else { return }
            switch change {
            case .connected:
                self.state = .connected
                self.onConnected?()
            // Looking: still in range as far as we know, Connect again (lostPeer says otherwise).
            case .notConnected: self.state = self.browsing ? .found : .listening
            default: break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peer: MCPeerID) {
        Task { @MainActor in self.received(data, from: peer) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
