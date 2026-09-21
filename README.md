# Where The GBs?

Application macOS locale et en lecture seule pour comprendre l’occupation du disque et son évolution entre deux analyses manuelles.

## Construire l’application locale

```sh
./scripts/build-app.sh
```

Le résultat se trouve dans `dist/Where The GBs.app`. Le script compile en mode Release, crée un bundle macOS et applique une signature locale ad hoc. Il ne lance pas l’application. Après une nouvelle compilation, macOS peut demander d’ajouter à nouveau le bundle à l’accès complet au disque.

Au premier lancement, ajoute cette application dans **Réglages Système > Confidentialité et sécurité > Accès complet au disque**, puis relance-la. Cette permission est nécessaire pour que le résultat ne masque pas les dossiers protégés.

## Travailler dans Xcode

1. Ouvrir `Package.swift` dans Xcode.
2. Sélectionner le schéma **WhereTheGBs** et **My Mac**.
3. Lancer l’application.
4. Pour une analyse réellement complète, utiliser le bundle construit ci-dessus et lui accorder l’accès complet au disque.

Le bouton **Analyser le disque** parcourt le volume de données interne. L’historique SQLite est conservé dans `~/Library/Application Support/Where The GBs/history.sqlite`.

Un relevé effectué sans accès complet au disque reste signalé comme incomplet. L’application guide alors vers les réglages macOS et empêche une nouvelle analyse tant que l’autorisation n’est pas active.
Les relevés partiels et les relevés réalisés avec accès complet ne sont jamais comparés entre eux.
L’état de l’autorisation est estimé en vérifiant l’accès à des dossiers utilisateur réellement protégés que le scanner doit parcourir ; la base interne de confidentialité de macOS n’est pas utilisée comme indicateur.
Les quelques zones que macOS garde inaccessibles même avec cette autorisation sont signalées comme protégées et n’empêchent pas le relevé de servir de référence.

Le scanner utilise un parcours physique du système de fichiers : il ne suit ni les liens symboliques ni les volumes montés à l’intérieur du disque. Toutes les tailles restent comptées dans leurs dossiers. Pour garder l’analyse et l’historique rapides, seuls les fichiers et dossiers d’au moins 8 Mo sont enregistrés individuellement ; les autres apparaissent sous « Petits éléments regroupés » dans leur dossier direct. Une analyse annulée est entièrement abandonnée et n’occupe pas d’espace dans l’historique.

Le menu **Clouds** contrôle les fournisseurs présents dans `~/Library/CloudStorage`. L’analyse cloud est désactivée par défaut. Elle peut être activée globalement, puis chaque fournisseur — Google Drive, OneDrive, Synology Drive ou autre — peut être coché séparément. Les fournisseurs exclus restent signalés dans le relevé, avec une taille inconnue, sans que leur arborescence soit parcourue.

Le premier relevé fiable devient le point de référence. Il permet d’explorer l’état actuel. Après une période de travail ou une baisse inattendue de l’espace libre, relancer l’analyse avec la même sélection de clouds alimente l’onglet **Évolution**. Les relevés ayant des sélections cloud différentes ne sont pas proposés ensemble, afin d’éviter de fausses variations.

## Développement

```sh
swift build
swift test
```

Les vérifications en ligne de commande ne lancent pas la fenêtre de l’application.
