import Foundation

// MARK: - Note model

struct Note: Identifiable, Codable, Equatable {
    var id = UUID()
    var text = ""          // plain text (titles, previews, search)
    var data: Data?        // archived rich text
    var updated = Date()
    var appleNotesID: String?
    var syncedTextHash: String?
    var syncedContentHash: String?

    private var lines: [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { l -> String in
                // hide list markers in previews
                if let f = l.unicodeScalars.first, ["\u{2022}", "\u{2013}", "\u{2610}", "\u{2611}"].contains(String(f)) {
                    return String(l.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return l
            }
    }
    var title: String { lines.first ?? "New Note" }
    var preview: String { lines.dropFirst().first ?? "No additional text" }
}
