import XCTest
@testable import WhereTheGBs

final class KnownLocationsTests: XCTestCase {
    func testHomeLocationsMatchOnlyInsideAHome() {
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Downloads")?.title, "Téléchargements")
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Downloads/video.mov")?.title, "Téléchargements")
        XCTAssertNil(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Documents/Projet/Downloads"))
        XCTAssertNil(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Documents/Users/x/Downloads"))
    }

    func testSharedLibraryLocationsMatchAnywhere() {
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Library/Caches")?.title, "Caches des applications")
        XCTAssertEqual(KnownLocations.explanation(for: "/System/Volumes/Data/Users/alex/Library/Caches/com.app")?.title, "Caches des applications")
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
