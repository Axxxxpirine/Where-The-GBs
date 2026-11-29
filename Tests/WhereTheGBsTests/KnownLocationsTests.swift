import XCTest
@testable import WhereTheGBs

final class KnownLocationsTests: XCTestCase {
    func testHomeLocationsMatchOnlyInsideAHome() {
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Downloads")?.title, "Downloads")
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Downloads/video.mov")?.title, "Downloads")
        XCTAssertNil(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Documents/Projet/Downloads"))
        XCTAssertNil(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Documents/Users/x/Downloads"))
    }

    func testSharedLibraryLocationsMatchAnywhere() {
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Library/Caches")?.title, "App caches")
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Library/Caches/com.app")?.title, "App caches")
    }

    func testPrivateFoldersAreRecognized() {
        let messages = "/System/Volumes/Data/Users/alex/Library/Messages"
        XCTAssertTrue(PrivacyRules.isPrivateRoot(messages))
        XCTAssertFalse(PrivacyRules.isPrivateRoot(messages + "/Attachments"))
        XCTAssertTrue(PrivacyRules.isInsidePrivateRoot(messages + "/Attachments"))
        XCTAssertFalse(PrivacyRules.isPrivateRoot("/System/Volumes/Data/Library/Messages"))
        XCTAssertFalse(PrivacyRules.isPrivateRoot("/System/Volumes/Data/Users/alex/Documents/Library/Mail"))
        XCTAssertEqual(KnownLocations.explanation(for: messages)?.title, PrivacyRules.explanation.title)
    }
}
