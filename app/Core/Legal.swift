import SwiftUI

/// Everything the law and the App Store ask Complice to show: where the privacy policy, terms and
/// help live, who may use it, and the licenses of the code it's built from. The pages live in the
/// repository, so they can change without a new build.
enum Legal {
    /// Complice is for people this age and older (TERMS.md, PRIVACY.md, the App Store age rating).
    static let minimumAge = 13

    private static let docs = "https://github.com/tchardonnens/complice/blob/main/"
    static let privacyPolicy = URL(string: docs + "PRIVACY.md")!
    static let terms = URL(string: docs + "TERMS.md")!
    static let support = URL(string: docs + "SUPPORT.md")!
    static let reportProblem = URL(string: docs + "SUPPORT.md#report-a-problem-or-abuse")!
    static let sourceCode = URL(string: "https://github.com/tchardonnens/complice")!
    static let license = URL(string: docs + "LICENSE")!
}

/// The links in Settings › About (iPhone) and Settings › About (Mac).
struct LegalLinks: View {
    var body: some View {
        Link("Privacy Policy", destination: Legal.privacyPolicy)
        Link("Terms of Use", destination: Legal.terms)
        Link("Help & Support", destination: Legal.support)
        Link("Report a Problem", destination: Legal.reportProblem)
        NavigationLink("Licenses") { LicensesView() }
    }
}

/// Complice is free software under the AGPL, which asks every copy to say so, say there is no
/// warranty, and say where the source is. The code it's built from is credited here too.
struct LicensesView: View {
    private struct Credit: Identifiable {
        var id: String { name }
        let name: String
        let note: String
        let url: String
    }

    private let credits = [
        Credit(name: "libsignal", note: "The Signal Protocol, by Signal Messenger, LLC. GNU AGPL 3.0.", url: "https://github.com/signalapp/libsignal"),
        Credit(name: "Phosphor Icons", note: "The icons, by Helena Zhang and Tobias Fried. MIT License.", url: "https://phosphoricons.com"),
        Credit(name: "GIPHY", note: "GIF and sticker search. Powered by GIPHY, under the GIPHY API Terms.", url: "https://giphy.com"),
    ]

    var body: some View {
        Form {
            Section {
                Text("Complice © 2026 Thomas Chardonnens.")
                Text("Complice is free software: you can redistribute it and change it under the terms of the GNU Affero General Public License, version 3 or later. It comes with ABSOLUTELY NO WARRANTY, to the extent permitted by law.")
                Link("Source Code", destination: Legal.sourceCode)
                Link("GNU Affero General Public License", destination: Legal.license)
            }
            Section("Built With") {
                ForEach(credits) { credit in
                    VStack(alignment: .leading, spacing: 2) {
                        Link(credit.name, destination: URL(string: credit.url)!)
                        Text(credit.note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Licenses")
    }
}
