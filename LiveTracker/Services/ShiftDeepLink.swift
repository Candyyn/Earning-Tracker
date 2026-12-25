import Foundation

/// The `livetracker://shift/<uuid>?start=<unix>` format, used both as the
/// deep link stored on calendar events and as the shift's durable identity.
nonisolated struct ShiftDeepLink: Equatable, Sendable {
    private static let scheme = "livetracker"
    private static let host = "shift"
    private static let startKey = "start"

    let shiftID: UUID
    let referenceDate: Date?

    init(shiftID: UUID, referenceDate: Date?) {
        self.shiftID = shiftID
        self.referenceDate = referenceDate
    }

    init?(url: URL?) {
        guard let url,
              url.scheme?.lowercased() == Self.scheme,
              url.host?.lowercased() == Self.host,
              let shiftID = UUID(uuidString: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        else {
            return nil
        }

        self.shiftID = shiftID
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let value = components.queryItems?.first(where: { $0.name == Self.startKey })?.value,
           let timestamp = TimeInterval(value) {
            self.referenceDate = Date(timeIntervalSince1970: timestamp)
        } else {
            self.referenceDate = nil
        }
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.path = "/\(shiftID.uuidString.lowercased())"
        if let referenceDate {
            components.queryItems = [
                URLQueryItem(name: Self.startKey, value: String(referenceDate.timeIntervalSince1970))
            ]
        }
        return components.url!
    }
}
