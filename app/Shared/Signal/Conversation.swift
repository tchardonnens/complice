import Foundation

/// The conversation on this phone, in its own file beside the encryption state: messages both ways,
/// what waits to be sent, and receipts. Every field is optional, so the file decodes from what an
/// older build kept inside the encryption state file (see `SecureChannel.conversation`).
struct Conversation: Codable, Equatable {
    /// Both directions, oldest first.
    var messages: [ChatMessage]?
    /// Receipts for the partner not sent yet; they go with the next send.
    var unsentReceipts: [Receipt]?
    /// Ids of every message received lately, so one sent again isn't shown again after it vanished.
    var received: [String]?
    /// My photos the partner's receipt says they opened, with when it arrived.
    var openedByPartner: [String: Date]?
    /// A receipt has arrived: the partner's app sends them, so mine wait for theirs.
    var partnerSendsReceipts: Bool?
    /// My messages written with no way to send them (offline, partner not nearby), oldest first.
    /// Not encrypted yet: they go through the ratchet when they leave, in order.
    var outbox: [ChatMessage]?
    /// Messages the partner announced are on their way (their outbox), not arrived yet.
    var expecting: [String]?
    /// When the last of those announced or arrived, so a catch-up that stalls doesn't block for ever.
    var expectingSince: Date?
    /// Receipts for messages of mine that aren't in `messages` yet: their phone can confirm one before
    /// the server's answer reaches mine, or before my other device hears I sent it. By message id.
    var earlyReceipts: [String: EarlyReceipt]?
    /// My messages of which an earlier copy may have arrived, since its send timed out or it was sent
    /// again: deleting one can't promise that they never got it.
    var maybeArrived: [String]?

    struct EarlyReceipt: Codable, Equatable {
        var deliveredAt: Date
        var seenAt: Date? = nil
    }

    /// Keeps the newest 2,000; a duplicate id (a retried delivery) is ignored.
    mutating func addMessage(_ message: ChatMessage) {
        var all = messages ?? []
        guard !all.contains(where: { $0.id == message.id }) else { return }
        var message = message
        if let early = earlyReceipts?.removeValue(forKey: message.id) {
            message.deliveredAt = message.deliveredAt ?? early.deliveredAt
            message.seenAt = message.seenAt ?? early.seenAt
        }
        all.append(message)
        all.sort { $0.at < $1.at }
        messages = Array(all.suffix(2000))
    }

    /// My message has gone: it leaves the outbox and joins the conversation, in one write, so it's
    /// never shown twice.
    mutating func sent(_ message: ChatMessage, now: Date) {
        var mine = message
        // shortcut: a partner on a build without receipts never confirms, so my copy vanishes from sending,
        // as before. Remove once both phones send receipts.
        if partnerSendsReceipts != true { mine.seenAt = now }
        outbox?.removeAll { $0.id == message.id }
        addMessage(mine)
    }

    mutating func mayHaveArrived(_ id: String) {
        guard maybeArrived?.contains(id) != true else { return }
        maybeArrived = Array(((maybeArrived ?? []) + [id]).suffix(200))
    }

    /// The conversation as shown: what's stored and what's waiting to go, in time order.
    var shown: [ChatMessage] { ((messages ?? []) + (outbox ?? [])).sorted { $0.at < $1.at } }

    /// The partner is about to send these: the conversation waits for them (see `catchingUp`).
    mutating func expect(_ ids: [String], now: Date) {
        let known = Set(received ?? [])
        expecting = ids.filter { !known.contains($0) }
        expectingSince = now
    }

    /// Announced messages still on their way, unless nothing came for 20 s (the link dropped).
    func catchingUp(now: Date) -> Int {
        guard let expecting, let since = expectingSince, now.timeIntervalSince(since) < 20 else { return 0 }
        return expecting.count
    }

    /// A message from the partner: kept and confirmed delivered. One already received (sent again
    /// because my receipt hadn't reached them) is only confirmed again, seen too if it was.
    mutating func receive(_ message: ChatMessage) {
        if received?.contains(message.id) == true {
            let shown = messages?.first { $0.id == message.id }
            queue(shown.map { $0.seenAt == nil ? .delivered : .seen } ?? .seen, [message.id]) // gone means it was seen
            return
        }
        addMessage(message)
        received = Array(((received ?? []) + [message.id]).suffix(2000))
        if expecting?.contains(message.id) == true {
            expecting?.removeAll { $0 == message.id }
            expectingSince = .now
        }
        queue(.delivered, [message.id])
    }

    mutating func queue(_ kind: ReceiptKind, _ ids: [String]) {
        unsentReceipts = (unsentReceipts ?? []) + ids.map { Receipt(kind: kind, id: $0) }
    }

    /// The partner's phone confirms what I sent. Seen implies delivered.
    mutating func apply(_ kind: ReceiptKind, _ ids: [String], now: Date) {
        partnerSendsReceipts = true
        let ids = Set(ids)
        if kind == .opened {
            var opened = openedByPartner ?? [:]
            for id in ids where opened[id] == nil { opened[id] = now }
            if opened.count > 500 { opened = Dictionary(uniqueKeysWithValues: opened.sorted { $0.value > $1.value }.prefix(500).map { ($0.key, $0.value) }) }
            openedByPartner = opened
            return
        }
        var all = messages ?? []
        for i in all.indices where ids.contains(all[i].id) {
            all[i].deliveredAt = all[i].deliveredAt ?? now
            if kind == .seen { all[i].seenAt = all[i].seenAt ?? now }
        }
        if messages != nil { messages = all }
        // Not here yet, or already vanished: kept for a while in case it's the first.
        var early = earlyReceipts ?? [:]
        for id in ids.subtracting(all.map(\.id)) {
            var receipt = early[id] ?? EarlyReceipt(deliveredAt: now)
            if kind == .seen { receipt.seenAt = receipt.seenAt ?? now }
            early[id] = receipt
        }
        if early.count > 200 { early = Dictionary(uniqueKeysWithValues: early.sorted { $0.value.deliveredAt > $1.value.deliveredAt }.prefix(200).map { ($0.key, $0.value) }) }
        if !early.isEmpty { earlyReceipts = early }
    }

    /// The partner's messages I saw on my other device: they vanish here on the same clock, and
    /// that device already told the partner.
    mutating func seenElsewhere(_ ids: [String], now: Date) {
        guard var all = messages else { return }
        let ids = Set(ids)
        for i in all.indices where ids.contains(all[i].id) && all[i].seenAt == nil { all[i].seenAt = now }
        messages = all
    }

    /// A reaction to a message, mine or theirs; nil takes it back. A message that's gone takes none.
    mutating func react(_ id: String, mine: Bool, _ emoji: String?) {
        guard var all = messages, let i = all.firstIndex(where: { $0.id == id }) else { return }
        if mine { all[i].myReaction = emoji } else { all[i].theirReaction = emoji }
        messages = all
    }

    /// A live location's newer position, or its stop. Only a live location moves; a message that's
    /// gone takes none.
    mutating func move(_ id: String, to location: Location) {
        if var all = messages, let i = all.firstIndex(where: { $0.id == id }), let now = all[i].location, now.isLive {
            all[i].location = now.updated(by: location)
            messages = all
        } else if var waiting = outbox, let i = waiting.firstIndex(where: { $0.id == id }), let now = waiting[i].location, now.isLive {
            // Mine, still waiting to go: it leaves with the newest position.
            waiting[i].location = now.updated(by: location)
            outbox = waiting
        }
    }

    /// Stamps newly shown messages (queueing their seen receipts), then deletes the ones that have vanished.
    mutating func updateMessages(seen: Set<String>, playOn: Bool, now: Date) {
        guard var all = messages else { return }
        let stamped = all.indices.filter { all[$0].seenAt == nil && seen.contains(all[$0].id) }
        for i in stamped { all[i].seenAt = now }
        if !stamped.isEmpty { queue(.seen, stamped.map { all[$0].id }) }
        all.removeAll { $0.vanished(playOn: playOn, now: now) }
        messages = all
    }

}
