import Foundation

struct LocationExplanation: Sendable {
    let title: String
    let purpose: String
    let deletionImpact: String
    let confidence: String
}

/// Locations relative to a home folder, whatever volume root the scan used.
enum HomePath {
    /// `…/Users/alex/Library/Mail` → `Library/Mail`. Uses the first `Users` component,
    /// so a project folder named `Users` deeper in a home is not mistaken for a home.
    static func relativePath(of path: String) -> String? {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let usersIndex = components.firstIndex(of: "Users"),
              components.count > usersIndex + 2 else { return nil }
        return components[(usersIndex + 2)...].joined(separator: "/")
    }

    static func matches(_ path: String, location: String) -> Bool {
        guard let relative = relativePath(of: path) else { return false }
        return relative == location || relative.hasPrefix(location + "/")
    }
}

/// Personal data protected by macOS. Its size is measured, but nothing below these
/// folders is stored: the history stays readable by any app of the account, while
/// these contents otherwise require full disk access.
enum PrivacyRules {
    static let privateHomeLocations = [
        "Library/Mail",
        "Library/Messages",
        "Library/Safari",
        "Library/Cookies",
        "Library/HomeKit",
        "Library/Suggestions",
        "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB",
        "Library/Group Containers/group.com.apple.notes"
    ]

    private static let lastComponents = Set(privateHomeLocations.map { ($0 as NSString).lastPathComponent })

    static func isPrivateRoot(_ path: String) -> Bool {
        // Cheap test first: this runs for every directory of a scan.
        guard lastComponents.contains((path as NSString).lastPathComponent),
              let relative = HomePath.relativePath(of: path) else { return false }
        return privateHomeLocations.contains(relative)
    }

    static func isInsidePrivateRoot(_ path: String) -> Bool {
        guard let relative = HomePath.relativePath(of: path) else { return false }
        return privateHomeLocations.contains { relative.hasPrefix($0 + "/") }
    }

    static let explanation = LocationExplanation(
        title: String(localized: "Protected personal data"),
        purpose: String(localized: "Messages, email, browsing history, contacts or notes. macOS restricts this content to apps with Full Disk Access."),
        deletionImpact: String(localized: "Their size is measured, but their contents are not itemized in the history, so these file names are not exposed to other apps. Manage this data from the app it belongs to."),
        confidence: String(localized: "Known location")
    )
}

enum KnownLocations {
    private enum Scope {
        /// Matches the location at any depth, for folders such as `Library/Caches`
        /// that exist both in the system library and in each home library.
        case anywhere
        /// Matches only relative to a home folder.
        case home
    }

    private struct Rule {
        let location: String
        let scope: Scope
        let explanation: LocationExplanation

        func matches(_ path: String) -> Bool {
            switch scope {
            case .home:
                HomePath.matches(path, location: location)
            case .anywhere:
                path.hasSuffix("/" + location) || path.contains("/" + location + "/")
            }
        }
    }

    private static let rules: [Rule] = [
        Rule(
            location: "Library/Caches",
            scope: .anywhere,
            explanation: LocationExplanation(
                title: String(localized: "App caches"),
                purpose: String(localized: "Temporary data used to speed up apps."),
                deletionImpact: String(localized: "Apps can recreate them. Their next launch may be slower and some offline data may disappear."),
                confidence: String(localized: "Known location")
            )
        ),
        Rule(
            location: "Library/Developer/Xcode/DerivedData",
            scope: .home,
            explanation: LocationExplanation(
                title: String(localized: "Xcode build data"),
                purpose: String(localized: "Build products, indexes and intermediate files produced by Xcode."),
                deletionImpact: String(localized: "Projects will have to be rebuilt and reindexed. No source code is supposed to live here."),
                confidence: String(localized: "Known location")
            )
        ),
        Rule(
            location: "Library/Developer/CoreSimulator",
            scope: .anywhere,
            explanation: LocationExplanation(
                title: String(localized: "Apple simulators"),
                purpose: String(localized: "Simulated devices, installed apps and test data for iOS and other Apple platforms."),
                deletionImpact: String(localized: "May delete the simulated devices and their local data. Xcode can download or recreate some components."),
                confidence: String(localized: "Known location")
            )
        ),
        Rule(
            location: "Library/Application Support",
            scope: .anywhere,
            explanation: LocationExplanation(
                title: String(localized: "App data"),
                purpose: String(localized: "Settings, databases, downloaded content and other persistent app data."),
                deletionImpact: String(localized: "Deleting it can lose settings or data. Identify the app it belongs to before doing anything."),
                confidence: String(localized: "Known category, variable contents")
            )
        ),
        Rule(
            location: "Downloads",
            scope: .home,
            explanation: LocationExplanation(
                title: String(localized: "Downloads"),
                purpose: String(localized: "Files downloaded by the browser and other apps."),
                deletionImpact: String(localized: "Deleting erases these files. They can only be recovered from a backup or their original source."),
                confidence: String(localized: "Known location")
            )
        ),
        Rule(
            location: ".Trash",
            scope: .home,
            explanation: LocationExplanation(
                title: String(localized: "Trash"),
                purpose: String(localized: "Deleted files that can still be recovered until the Trash is emptied."),
                deletionImpact: String(localized: "Emptying the Trash normally makes these files unrecoverable from the Finder."),
                confidence: String(localized: "Known location")
            )
        )
    ]

    static func explanation(for path: String) -> LocationExplanation? {
        if PrivacyRules.isPrivateRoot(path) || PrivacyRules.isInsidePrivateRoot(path) {
            return PrivacyRules.explanation
        }
        return rules.first { $0.matches(path) }?.explanation
    }
}
