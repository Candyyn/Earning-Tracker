import Foundation
import Testing
@testable import LiveTracker

@MainActor
struct ShiftDeepLinkTests {
    @Test func parsesLegacyShiftURL() throws {
        let id = UUID()
        let url = try #require(URL(string: "livetracker://shift/\(id.uuidString)"))

        let link = try #require(ShiftDeepLink(url: url))

        #expect(link.shiftID == id)
        #expect(link.referenceDate == nil)
    }

    @Test func parsesShiftURLWithReferenceDate() throws {
        let id = UUID()
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try #require(URL(
            string: "livetracker://shift/\(id.uuidString)?start=\(referenceDate.timeIntervalSince1970)"
        ))

        let link = try #require(ShiftDeepLink(url: url))

        #expect(link.shiftID == id)
        #expect(link.referenceDate == referenceDate)
    }

    @Test func rejectsUnrelatedOrMalformedURLs() throws {
        let unrelated = try #require(URL(string: "https://example.com/shift/\(UUID())"))
        let malformed = try #require(URL(string: "livetracker://shift/not-a-uuid"))

        #expect(ShiftDeepLink(url: unrelated) == nil)
        #expect(ShiftDeepLink(url: malformed) == nil)
    }
}
