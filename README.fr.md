# Where The GBs?

Application macOS locale et en lecture seule pour comprendre l’occupation du disque et son évolution entre deux analyses manuelles. Aucun accès réseau, aucune télémétrie, aucune IA intégrée. Licence [MIT](LICENSE).

L’interface est disponible en français et en anglais et suit la langue de macOS. Pour en choisir une autre : **Réglages Système → Général → Langue et région → Applications**.

![Vue Espace occupé](docs/screenshots/fr/occupied-light.png)

*English version: [README.md](README.md).*

## Installer

1. Télécharger `WhereTheGBs.zip` depuis la [dernière version](https://github.com/Axxxxpirine/Where-The-GBs/releases/latest) (signée Developer ID et notarisée par Apple).
2. Décompresser l’archive et placer **Where The GBs?** dans le dossier Applications.
3. L’ouvrir, l’ajouter dans **Réglages Système > Confidentialité et sécurité > Accès complet au disque**, puis la relancer.

macOS 14 ou ultérieur, Mac Apple Silicon ou Intel.

## Construire l’application depuis les sources

```sh
./scripts/build-app.sh
```

Le résultat se trouve dans `dist/Where The GBs.app`. Le script compile en mode Release, crée un bundle macOS et applique une signature locale ad hoc avec le runtime renforcé (*hardened runtime*) : l’application détient l’accès complet au disque et doit donc refuser les bibliothèques injectées. Il ne lance pas l’application. Après une nouvelle compilation, macOS peut demander d’ajouter à nouveau le bundle à l’accès complet au disque.

Au premier lancement, ajoute cette application dans **Réglages Système > Confidentialité et sécurité > Accès complet au disque**, puis relance-la. Cette permission est nécessaire pour que le résultat ne masque pas les dossiers protégés.

## Travailler dans Xcode

1. Ouvrir `Package.swift` dans Xcode.
2. Sélectionner le schéma **WhereTheGBs** et **My Mac**.
3. Lancer l’application.
4. Pour une analyse réellement complète, utiliser le bundle construit ci-dessus et lui accorder l’accès complet au disque.

Le bouton **Analyser le disque** (⌘R) parcourt le volume de données interne. L’historique SQLite est conservé dans `~/Library/Application Support/Where The GBs/history.sqlite`, lisible par ton seul compte. Chaque chemin n’y est stocké qu’une fois, quel que soit le nombre de relevés. Le journal SQLite est vidé après chaque analyse et la suppression d’un relevé rend immédiatement l’espace au disque. Un historique créé par une version antérieure est converti automatiquement au premier lancement ; ne pas rouvrir ensuite une ancienne version de l’application.

Un relevé effectué sans accès complet au disque reste signalé comme incomplet. L’application guide alors vers les réglages macOS et empêche une nouvelle analyse tant que l’autorisation n’est pas active.
Les relevés partiels et les relevés réalisés avec accès complet ne sont jamais comparés entre eux.
L’état de l’autorisation est estimé en vérifiant l’accès à des dossiers utilisateur réellement protégés (Messages, Mail, Safari, Cookies…) ; la base interne de confidentialité de macOS n’est pas utilisée comme indicateur. Il est réévalué à chaque retour dans l’application. Si aucun de ces dossiers n’existe, l’analyse n’est pas bloquée.
Les quelques zones que macOS garde inaccessibles même avec cette autorisation sont signalées comme protégées et n’empêchent pas le relevé de servir de référence.

Le scanner utilise un parcours physique du système de fichiers, sur un fil d’exécution dédié : il ne suit ni les liens symboliques ni les volumes montés à l’intérieur du disque. Toutes les tailles restent comptées dans leurs dossiers. Pour garder l’analyse et l’historique rapides, seuls les fichiers et dossiers d’au moins 8 Mo (8 000 000 octets) sont enregistrés individuellement ; les autres apparaissent sous « Petits éléments regroupés » dans leur dossier direct. Une analyse annulée est entièrement abandonnée et n’occupe pas d’espace dans l’historique.

Précision des tailles :

- Un fichier possédant plusieurs liens physiques n’est compté qu’une fois.
- Une copie APFS (clone, par exemple « Dupliquer » dans le Finder) partage ses blocs avec l’original. Chaque fichier reste compté en entier, mais l’espace partagé est indiqué dans les détails et dans Évolution : un nouveau clone de 10 Go peut apparaître sans que l’espace libre ne baisse.
- Les fichiers cloud non téléchargés ne sont jamais téléchargés par l’analyse ; un dossier cloud non téléchargé est signalé comme non parcouru.
- Les dossiers personnels protégés (Mail, Messages, Safari, Cookies, Contacts, historique d’appels, Notes, HomeKit, Suggestions) sont mesurés, mais leur contenu n’est pas détaillé dans l’historique, pour ne pas exposer ces noms de fichiers aux autres applications du compte.

Les règles de mesure portent un numéro de version. Un relevé produit par une version précédente du moteur reste consultable, mais il n’est pas comparé aux nouveaux relevés : la première analyse avec le nouveau moteur devient la nouvelle référence.

Le menu **Clouds** contrôle les fournisseurs présents dans `~/Library/CloudStorage`. L’analyse cloud est désactivée par défaut. Elle peut être activée globalement, puis chaque fournisseur — Google Drive, OneDrive, Synology Drive ou autre — peut être coché séparément. Les fournisseurs exclus restent signalés dans le relevé, avec une taille inconnue, sans que leur arborescence soit parcourue.

Le premier relevé fiable devient le point de référence. Il permet d’explorer l’état actuel. Après une période de travail ou une baisse inattendue de l’espace libre, relancer l’analyse avec la même sélection de clouds alimente l’onglet **Évolution**. Les relevés ayant des sélections cloud différentes ne sont pas proposés ensemble, afin d’éviter de fausses variations.

## Exporter en JSON

Le menu **Exporter** propose le relevé sélectionné avec sa référence compatible, ou tout l’historique. Le raccourci **⇧⌘E** exporte le relevé et sa référence. Choisir un emplacement : le fichier `.json` peut ensuite être analysé dans un autre outil.

L’export contient tous les éléments enregistrés des relevés choisis, même ceux qui ne sont pas affichés à l’écran : chemins, tailles en octets, dates, erreurs de lecture, clouds et règles de mesure. Il inclut des notes d’interprétation pour éviter de compter deux fois les dossiers et leurs enfants, ou de confondre un élément non mesuré avec un élément vide. Les valeurs brutes de chaque relevé permettent de calculer les évolutions.

Les noms et chemins sont conservés ; le contenu des fichiers n’est pas exporté. Aucun envoi automatique n’est effectué. Le JSON est écrit en arrière-plan, avec des permissions limitées au compte utilisateur. Un export interrompu ne remplace pas un fichier existant par un fichier partiel.

## Utiliser depuis un agent IA (MCP)

L’application contient un serveur [Model Context Protocol](https://modelcontextprotocol.io) local. Un agent IA peut lancer un relevé, attendre sa fin, le comparer avec la référence et explorer les dossiers qui ont grossi, sans ouvrir la fenêtre.

Pour Claude Code :

```sh
claude mcp add --scope user where-the-gbs -- "/Applications/Where The GBs.app/Contents/MacOS/WhereTheGBs" --mcp
```

Pour Codex, dans `~/.codex/config.toml` :

```toml
[mcp_servers.where-the-gbs]
command = "/Applications/Where The GBs.app/Contents/MacOS/WhereTheGBs"
args = ["--mcp"]
```

Outils :

- `list_snapshots` : relevés terminés et espace libre actuel.
- `start_scan` : lance un relevé en arrière-plan, sans fenêtre. Il répond tout de suite ; un relevé prend quelques minutes.
- `scan_status` : progression, puis le nouveau relevé, la cause d’un échec ou un relevé interrompu.
- `cancel_scan` : arrête le relevé en cours, quel que soit celui qui l’a lancé.
- `compare_snapshots` : les plus grosses variations, par défaut entre le dernier relevé et le plus récent relevé compatible.
- `list_folder` : un dossier trié par taille, avec ses variations. Accepte `~/…`, `/Users/…` ou le chemin complet sur le volume.

Fonctionnement et limites :

- Le serveur communique uniquement par stdio et lit l’historique en lecture seule. Il ne supprime rien, n’exporte rien et ne change aucun réglage.
- Les relevés sont faits par l’application elle-même, lancée par macOS (`open`) : ils utilisent son accès complet au disque et sa sélection de clouds. Les outils IA n’ont jamais besoin de l’accès complet au disque.
- Un seul relevé à la fois : ouvrir l’application pendant un relevé en arrière-plan affiche sa progression et permet de l’annuler.
- L’application n’embarque aucune IA, mais ce que renvoie le serveur (chemins et tailles) part chez le fournisseur de l’agent auquel on le relie.

## Développement

```sh
swift build
swift test
./scripts/notarize.sh   # version distribuable : binaire universel, signature Developer ID, notarisation
```

Les vérifications en ligne de commande ne lancent pas la fenêtre de l’application.

Les textes du code sont en anglais ; la traduction française est dans `Support/Localizable.xcstrings`. Après une modification de texte, `./scripts/update-strings.sh` ajoute les nouvelles chaînes au catalogue et liste celles qui n’ont pas encore de traduction.

## Interface et vérification visuelle

Les trois vues partagent une présentation native macOS, en apparence claire ou sombre :

- **Espace occupé** : racine ouverte au chargement, sélection native à la souris ou au clavier, repères de taille, panneau de détails masquable avec ⌥⌘I.
- **Évolution** : relevé de référence (toujours antérieur) et relevé observé, tailles avant/après, état apparu/disparu/modifié, filtres des hausses et des baisses. Les variations des dossiers comprennent celles de leurs enfants ; les lignes ne s’additionnent pas. « Apparu » et « Disparu » signifient qu’un élément n’est enregistré que dans l’un des deux relevés : il peut être nouveau ou supprimé, ou simplement sous le seuil de 8 Mo dans l’autre relevé, d’où la mention « < 8 Mo ». Dans l’arbre d’Espace occupé, les éléments disparus d’un dossier apparaissent à la suite de ses éléments actuels.
- **Historique** : sélection d’un relevé, contexte de l’analyse, confirmation datée avant sa suppression.

Les unités suivent la langue et la région (Ko, Mo, Go, To en français). Un cloud exclu est marqué « Non mesuré ».

```sh
./scripts/render-ui-previews.sh
```

Ce script compile un petit outil de rendu et produit les captures de `docs/screenshots/` (anglais) et `docs/screenshots/fr/` (français) avec des données entièrement synthétiques. Il utilise une base et des préférences temporaires, ne lance aucune analyse et ne montre ni n’active aucune fenêtre. Ces rendus vérifient la disposition, mais ne remplacent pas un essai interactif dans l’application.

Pour la validation manuelle : ouvrir le bundle local, déplier un dossier, déplacer la sélection avec les flèches, masquer/réafficher les détails, puis essayer les filtres d’Évolution sur deux relevés existants. Réduire la fenêtre et essayer les deux apparences macOS. Aucun nouveau scan n’est nécessaire pour vérifier ces parcours.
