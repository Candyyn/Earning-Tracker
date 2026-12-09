import Foundation

/// Reads and writes the break details LiveTracker keeps in a calendar event's
/// notes, leaving any text the user wrote there untouched.
enum ShiftEventNotes {
    struct BreakMetadata: Codable, Equatable {
        let version: Int
        let breakStart: Date?
        let breakEnd: Date?
        let breakPaid: Bool
    }

    private static let startMarker = "[LiveTracker metadata]"
    private static let endMarker = "[/LiveTracker metadata]"

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Replaces the metadata block in `existing` and keeps the user's text.
    static func notes(
        preservingUserTextFrom existing: String?,
        breakStart: Date?,
        breakEnd: Date?,
        breakPaid: Bool
    ) -> String {
        let userText = removingMetadata(from: existing ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = BreakMetadata(
            version: 1,
            breakStart: breakStart,
            breakEnd: breakEnd,
            breakPaid: breakPaid
        )
        let encoded = (try? encoder.encode(metadata))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let block = "\(startMarker)\n\(encoded)\n\(endMarker)"
        return userText.isEmpty ? block : "\(userText)\n\n\(block)"
    }

    static func breakMetadata(from notes: String?) -> BreakMetadata? {
        guard let notes, let range = metadataRange(in: notes) else { return nil }
        let json = notes[range.inner].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(BreakMetadata.self, from: data)
    }

    static func removingMetadata(from notes: String) -> String {
        guard let range = metadataRange(in: notes) else { return notes }
        var result = notes
        result.removeSubrange(range.outer)
        return result
    }

    /// Locates the metadata block: `outer` includes the markers, `inner` is the JSON.
    private static func metadataRange(
        in notes: String
    ) -> (outer: Range<String.Index>, inner: Range<String.Index>)? {
        guard let startRange = notes.range(of: startMarker),
              let endRange = notes.range(
                of: endMarker,
                range: startRange.upperBound..<notes.endIndex
              ) else {
            return nil
        }
        return (
            startRange.lowerBound..<endRange.upperBound,
            startRange.upperBound..<endRange.lowerBound
        )
    }
}
