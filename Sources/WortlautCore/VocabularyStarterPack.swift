import Foundation

/// Optionales, vollständig neutrales Wörterbuch-Starterset für typische Technik- und Büro-Hörfehler.
/// Enthält bewusst keinerlei private Firmen- oder Personennamen.
public struct VocabularyStarterPack: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let rules: [VocabRule]

    public init(id: String, title: String, subtitle: String, rules: [VocabRule]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.rules = rules
    }

    public static let techAndOffice = VocabularyStarterPack(
        id: "tech-and-office-de",
        title: "Tech & Büro",
        subtitle: "16 verbreitete Fach- und Alltagsbegriffe (GitHub, E-Mail, PDF, iCloud, WLAN …)",
        rules: [
            VocabRule(canonical: "GitHub", aliases: ["Gitap", "Githab", "Git App", "Git Hub"]),
            VocabRule(canonical: "E-Mail", aliases: ["Email", "E Mail", "Imail"]),
            VocabRule(canonical: "PDF", aliases: ["P D F", "Pe De Ef"]),
            VocabRule(canonical: "iCloud", aliases: ["I Cloud", "Ei Cloud", "iKloud"]),
            VocabRule(canonical: "WLAN", aliases: ["W Lan", "W-LAN", "Wehlan"]),
            VocabRule(canonical: "WhatsApp", aliases: ["Whats App", "Wotsäpp", "Watsapp"]),
            VocabRule(canonical: "LinkedIn", aliases: ["Linked In", "Linkt in", "Linkdin"]),
            VocabRule(canonical: "Excel", aliases: ["Exel", "Äxel", "Ekzel"]),
            VocabRule(canonical: "PowerPoint", aliases: ["Power Point", "Pauerpoint"]),
            VocabRule(canonical: "Zoom", aliases: ["Suhm"]),
            VocabRule(canonical: "Slack", aliases: ["Sleck", "Släck"]),
            VocabRule(canonical: "iPhone", aliases: ["I Phone", "Ei Phone", "Eifon"]),
            VocabRule(canonical: "macOS", aliases: ["Mac OS", "Mak OS", "MacOS"]),
            VocabRule(canonical: "AirDrop", aliases: ["Air Drop", "Ärdrop"]),
            VocabRule(canonical: "TestFlight", aliases: ["Test Flight", "Testfleit"]),
            VocabRule(canonical: "VPN", aliases: ["V P N", "Fau Pe En"]),
        ]
    )
}
