import Foundation

struct LocationExplanation: Sendable {
    let title: String
    let purpose: String
    let deletionImpact: String
    let confidence: String
}

enum KnownLocations {
    private struct Rule {
        let suffix: String
        let explanation: LocationExplanation
    }

    private static let rules: [Rule] = [
        Rule(
            suffix: "/Library/Caches",
            explanation: LocationExplanation(
                title: "Caches des applications",
                purpose: "Données temporaires utilisées pour accélérer les applications.",
                deletionImpact: "Les applications peuvent les recréer. Leur prochain lancement peut être plus lent et certaines données hors ligne peuvent disparaître.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            suffix: "/Library/Developer/Xcode/DerivedData",
            explanation: LocationExplanation(
                title: "Compilations Xcode",
                purpose: "Résultats de compilation, index et fichiers intermédiaires produits par Xcode.",
                deletionImpact: "Les projets devront être recompilés et réindexés. Aucun code source n’est censé se trouver ici.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            suffix: "/Library/Developer/CoreSimulator",
            explanation: LocationExplanation(
                title: "Simulateurs Apple",
                purpose: "Appareils simulés, applications installées et données de test pour iOS et autres plateformes Apple.",
                deletionImpact: "Peut supprimer les appareils simulés et leurs données locales. Xcode pourra télécharger ou recréer certains composants.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            suffix: "/Library/Application Support",
            explanation: LocationExplanation(
                title: "Données des applications",
                purpose: "Réglages, bases de données, contenus téléchargés et autres données persistantes des applications.",
                deletionImpact: "La suppression peut entraîner une perte de réglages ou de données. Il faut identifier l’application concernée avant toute action.",
                confidence: "Catégorie reconnue, contenu variable"
            )
        ),
        Rule(
            suffix: "/Downloads",
            explanation: LocationExplanation(
                title: "Téléchargements",
                purpose: "Fichiers téléchargés par le navigateur et d’autres applications.",
                deletionImpact: "La suppression efface les fichiers concernés. Ils ne sont récupérables que depuis une sauvegarde ou leur source d’origine.",
                confidence: "Emplacement reconnu"
            )
        ),
        Rule(
            suffix: "/.Trash",
            explanation: LocationExplanation(
                title: "Corbeille",
                purpose: "Fichiers supprimés mais encore récupérables tant que la corbeille n’est pas vidée.",
                deletionImpact: "Vider la corbeille rend normalement ces fichiers irrécupérables depuis le Finder.",
                confidence: "Emplacement reconnu"
            )
        )
    ]

    static func explanation(for path: String) -> LocationExplanation? {
        rules.first { path.hasSuffix($0.suffix) || path.contains($0.suffix + "/") }?.explanation
    }
}
