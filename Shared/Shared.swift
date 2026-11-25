import Foundation

/// Compiled into both the app and the widget. Settings live in the App Group so the widget can read them.
let sharedDefaults = UserDefaults(suiteName: "group.com.tchardonnens.complice")!

struct Poke: Codable, Equatable {
    let from: String
    let mood: String
    let note: String
    let at: Date
}

let moods: [(emoji: String, label: String)] = [
    ("❤️", "Love you"), ("🥰", "Miss you"), ("🤗", "Hug me"), ("😊", "Happy"),
    ("😴", "Tired"), ("😢", "Sad"), ("😤", "Grumpy"), ("🤒", "Sick"),
    ("🍕", "Hungry"), ("💪", "Busy"), ("🎉", "Excited"), ("🫶", "Thinking of you"),
]

func moodLabel(_ emoji: String) -> String {
    moods.first { $0.emoji == emoji }?.label ?? ""
}

enum PokesAPI {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func send(mood: String, note: String) async throws {
        var req = try request(try url())
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["from": name, "mood": mood, "note": note])
        try check(try await URLSession.shared.data(for: req))
    }

    /// The partner's latest poke, nil if they haven't poked yet.
    static func partner() async throws -> Poke? {
        var comps = URLComponents(url: try url(), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "me", value: name)]
        let (data, resp) = try await URLSession.shared.data(for: try request(comps.url!))
        try check((data, resp))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Poke?.self, from: data)
    }

    private static var name: String { sharedDefaults.string(forKey: "name") ?? "" }

    private static func url() throws -> URL {
        let server = (sharedDefaults.string(forKey: "server") ?? "").trimmingCharacters(in: .whitespaces)
        guard let base = URL(string: server), base.scheme != nil, !name.isEmpty else {
            throw Failure(errorDescription: "Set the server and your name first.")
        }
        return base.appending(path: "pokes")
    }

    /// The couple code goes in a header so it never lands in URLs or access logs.
    private static func request(_ url: URL) throws -> URLRequest {
        let code = sharedDefaults.string(forKey: "code") ?? ""
        guard code.count >= 16 else { throw Failure(errorDescription: "The couple code needs at least 16 characters.") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
        return req
    }

    private static func check(_ result: (Data, URLResponse)) throws {
        guard let http = result.1 as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw Failure(errorDescription: String(data: result.0, encoding: .utf8) ?? "Server error \(http.statusCode)")
    }
}
