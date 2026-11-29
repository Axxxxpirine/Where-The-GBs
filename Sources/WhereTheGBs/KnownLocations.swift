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
        title: "Données personnelles protégées",
        purpose: "Messages, e-mails, historique de navigation, contacts ou notes. macOS réserve ce contenu aux apps disposant de l’accès complet au disque.",
        deletionImpact: "Leur taille est mesurée, mais leur contenu n’est pas détaillé dans l’historique pour ne pas exposer ces noms de fichiers à d’autres apps. Gère ces données depuis l’app concernée.",
        confidence: "Emplacement reconnu"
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
                title: "Caches des applications",
                purpose: "Données temporaires utilisées pour accélérer les applications.",
                deletionImpact: "Les applications peuvent les recréer. Leur prochain lancement peut être plus lent et certaines données hors ligne peuvent disparaître.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            location: "Library/Developer/Xcode/DerivedData",
            scope: .home,
            explanation: LocationExplanation(
                title: "Compilations Xcode",
                purpose: "Résultats de compilation, index et fichiers intermédiaires produits par Xcode.",
                deletionImpact: "Les projets devront être recompilés et réindexés. Aucun code source n’est censé se trouver ici.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            location: "Library/Developer/CoreSimulator",
            scope: .anywhere,
            explanation: LocationExplanation(
                title: "Simulateurs Apple",
                purpose: "Appareils simulés, applications installées et données de test pour iOS et autres plateformes Apple.",
                deletionImpact: "Peut supprimer les appareils simulés et leurs données locales. Xcode pourra télécharger ou recréer certains composants.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            location: "Library/Application Support",
            scope: .anywhere,
            explanation: LocationExplanation(
                title: "Données des applications",
                purpose: "Réglages, bases de données, contenus téléchargés et autres données persistantes des applications.",
                deletionImpact: "La suppression peut entraîner une perte de réglages ou de données. Il faut identifier l’application concernée avant toute action.",
                confidence: "Catégorie reconnue, contenu variable"
            )
        ),
        Rule(
            location: "Downloads",
            scope: .home,
            explanation: LocationExplanation(
                title: "Téléchargements",
                purpose: "Fichiers téléchargés par le navigateur et d’autres applications.",
                deletionImpact: "La suppression efface les fichiers concernés. Ils ne sont récupérables que depuis une sauvegarde ou leur source d’origine.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            location: ".Trash",
            scope: .home,
            explanation: LocationExplanation(
                title: "Corbeille",
                purpose: "Fichiers supprimés mais encore récupérables tant que la corbeille n’est pas vidée.",
                deletionImpact: "Vider la corbeille rend normalement ces fichiers irrécupérables depuis le Finder.",
                confidence: "Emplacement reconnu"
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
