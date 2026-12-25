import Foundation

/// Reads and writes the details LiveTracker keeps in a calendar event's notes,
/// leaving any text the user wrote there untouched.
nonisolated enum ShiftEventNotes {
    struct BreakMetadata: Codable, Equatable {
        let version: Int
        let breakStart: Date?
        let breakEnd: Date?
        let breakPaid: Bool
        /// The shift's link, for events whose URL field holds something else.
        var link: URL?

        /// Break times are stored as dates, so an event moved or copied to
        /// another time in a calendar app still points at the old ones. Moves
        /// the break along with the shift when it no longer fits inside it.
        func aligned(toShiftFrom start: Date, to end: Date, originalStart: Date?) -> Self {
            func fits(_ breakStart: Date, _ breakEnd: Date) -> Bool {
                start <= breakStart && breakEnd <= end
            }
            guard let breakStart, let breakEnd, let originalStart, !fits(breakStart, breakEnd) else {
                return self
            }
            let offset = start.timeIntervalSince(originalStart)
            let movedStart = breakStart.addingTimeInterval(offset)
            let movedEnd = breakEnd.addingTimeInterval(offset)
            guard fits(movedStart, movedEnd) else { return self }
            return Self(version: version, breakStart: movedStart, breakEnd: movedEnd, breakPaid: breakPaid, link: link)
        }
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
        breakPaid: Bool,
        link: ShiftDeepLink? = nil
    ) -> String {
        let userText = removingMetadata(from: existing ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = BreakMetadata(
            version: 1,
            breakStart: breakStart,
            breakEnd: breakEnd,
            breakPaid: breakPaid,
            link: link?.url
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

    static func link(from notes: String?) -> ShiftDeepLink? {
        ShiftDeepLink(url: breakMetadata(from: notes)?.link)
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
