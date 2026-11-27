import UIKit
import XCTest

/// CPU time of the phone's hot paths, printed as `PERF {json}` lines. Runs only with
/// COMPLICE_PERF=1 and COMPLICE_TEST_SERVER set (for the two phones' keys).
final class PerfProbe: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func be(_ name: String) {
        sharedDefaults.set(name, forKey: "name")
        SecureChannel.stateURL = dir.appending(path: "\(name).json")
    }

    /// Process CPU time (user + system), in seconds.
    private func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let t = { (v: timeval) in Double(v.tv_sec) + Double(v.tv_usec) / 1e6 }
        return t(usage.ru_utime) + t(usage.ru_stime)
    }

    private func measure(_ name: String, messages: Int, runs: Int, _ body: () async throws -> Void) async rethrows {
        try await body() // warm up
        let (c0, w0) = (cpu(), Date.now)
        for _ in 0..<runs { try await body() }
        let ms = (cpu() - c0) * 1000 / Double(runs)
        let wall = Date.now.timeIntervalSince(w0) * 1000 / Double(runs)
        let size = [SecureChannel.stateURL, SecureChannel.conversationURL].compactMap { try? Data(contentsOf: $0).count }.reduce(0, +)
        print("PERF " + String(data: try! JSONSerialization.data(withJSONObject: [
            "op": name, "messages": messages, "cpu_ms": ms, "wall_ms": wall, "state_bytes": size, "runs": runs,
        ]), encoding: .utf8)!)
    }

    func testHotPaths() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["COMPLICE_PERF"] == "1", "set COMPLICE_PERF=1")
        sharedDefaults.set(try XCTUnwrap(env["COMPLICE_TEST_SERVER"]), forKey: "server")
        sharedDefaults.set("perf-" + UUID().uuidString, forKey: "code")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()
        be("Tom"); try await SecureChannel.send(.mood(Mood(from: "Tom", mood: "🥰", note: "", at: .now)))
        be("Bella"); try await SecureChannel.receive()
        be("Tom"); try await SecureChannel.receive()

        // Everything goes over a fake radio, so only the phone's own work is timed.
        final class Radio { var air: [(UInt8, String)] = [] }
        let radio = Radio()
        SecureChannel.direct = { kind, body in radio.air.append((kind, body)); return true }
        defer { SecureChannel.direct = nil }

        for count in [0, 200, 2000] {
            for who in ["Tom", "Bella"] {
                be(who)
                try SecureChannel.conversation.change { c in
                    c.messages = (0..<count).map { ChatMessage(id: UUID().uuidString, from: "Tom", text: String(repeating: "x", count: 60), at: .now - Double(count - $0)) }
                    c.received = c.messages?.map(\.id)
                }
            }
            be("Tom")
            try await measure("state load + save (withState)", messages: count, runs: 30) { try SecureChannel.withState { _ in } }
            try await measure("status() — every refresh", messages: count, runs: 30) { _ = try SecureChannel.status() }
            try await measure("updateMessages — the 1 s tick", messages: count, runs: 30) { _ = try SecureChannel.updateMessages(seen: [], playOn: false) }
            try await measure("send a message (encrypt + store)", messages: count, runs: 20) {
                try await SecureChannel.sendMessage(ChatMessage(from: "Tom", text: "hello there", at: .now))
            }
            let sent = radio.air
            radio.air.removeAll()
            be("Bella")
            var i = 0
            try await measure("receive a message (decrypt + store + receipt)", messages: count, runs: sent.count - 1) {
                let (kind, body) = sent[i]; i += 1
                _ = try await SecureChannel.receiveDirect(Envelope(id: UUID().uuidString, from: "", at: .now, kind: kind, body: body))
            }
            radio.air.removeAll()
        }

        let photo = UIGraphicsImageRenderer(size: CGSize(width: 4032, height: 3024)).jpegData(withCompressionQuality: 0.9) { ctx in
            for i in 0..<400 {
                UIColor(hue: Double(i % 50) / 50, saturation: 0.8, brightness: 0.9, alpha: 1).setFill()
                ctx.fill(CGRect(x: Double(i * 37 % 4000), y: Double(i * 91 % 3000), width: 300, height: 200))
            }
        }
        var jpeg = Data()
        try await measure("shrink a 12 MP photo for upload", messages: 0, runs: 5) { jpeg = uploadJPEG(photo) ?? Data() }
        var sealed = Data(), key = Data()
        try await measure("encrypt a photo (AES-GCM)", messages: 0, runs: 20) { (sealed, key) = try PhotoCrypto.seal(jpeg) }
        try await measure("decrypt a photo (AES-GCM)", messages: 0, runs: 20) { _ = try PhotoCrypto.open(sealed, key: key) }
        try await measure("decode a photo for display", messages: 0, runs: 10) { _ = await UIImage(data: jpeg)?.byPreparingForDisplay() }
        print("PERF " + String(data: try JSONSerialization.data(withJSONObject: ["op": "photo sizes", "original_bytes": photo.count, "upload_bytes": jpeg.count]), encoding: .utf8)!)
    }
}
