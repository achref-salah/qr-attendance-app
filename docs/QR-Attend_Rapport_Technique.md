# Rapport Technique — QR-Attend
## Système Mobile de Gestion des Présences par QR Code Dynamique, Géorepérage et Synthèse IA

- **Établissement :** ISAE Gafsa · Université de Gafsa  
- **Unité d'enseignement :** Développement Mobile — Mini-projet 6  
- **Auteur :** [Achref Salah] *(projet réalisé individuellement )*  
- **Dépôt Git :** `https://github.com/achref-salah/qr-attendance-app` — Tag `v1.0.0`  
- **Cible & Stack :** Android (APK) · Flutter 3.50 / Dart 3.14 · Firebase (Spark Plan)  

---

## 1. Contexte, Objectifs et Choix d'Architecture

### 1.1 Problématique et contraintes du cahier des charges
L'appel nominal manuel en amphithéâtre ou en séance de travaux dirigés consomme un temps d'enseignement significatif et reste exposé aux fraudes par procuration (*proxy attendance*). **QR-Attend** répond à cette problématique sur une architecture **entièrement serverless** (plan gratuit *Firebase Spark*, sans serveur applicatif dédié ni Cloud Functions), tout en garantissant trois propriétés critiques :
1. **Validité spatio-temporelle :** un jeton QR expire au bout de 20 secondes côté serveur et n'est accepté que dans un rayon strictement inférieur à 100 mètres autour de l'enseignant.
2. **Confidentialité et minimisation des données :** aucune coordonnée GPS étudiante brute n'est persistée (`NFR-9`), et aucune donnée nominative (nom, email, UID, numéro d'inscription) n'est transmise au modèle d'intelligence artificielle (`AI-3`).
3. **Traçabilité et aide à la décision :** les statistiques sont calculées de manière déterministe sur les séances clôturées et enrichies par une synthèse IA purement informative (`BR-13`).

### 1.2 Architecture en couches (Feature-First & Repository Pattern)
L'application adopte une architecture modulaire orientée fonctionnalités (*Feature-First*) découpée en quatre couches strictes :

```text
+-----------------------------------------------------------------------+
|  COUCHE PRÉSENTATION (Flutter Material 3 · Light / Dark Theme)        |
|  - Auth       : LoginScreen, RegisterScreen                           |
|  - Enseignant : TeacherShellScreen (SessionsTab, GroupsTab,           |
|                 StatsTab, AiSummaryTab), LiveSessionScreen            |
|  - Étudiant   : StudentShellScreen (Check-In, StudentHistoryTab,      |
|                 Profile), ScanQrScreen                                |
|  - Navigation : GoRouter (gardes d'authentification et de rôle RBAC)  |
+-----------------------------------+-----------------------------------+
                                    | ref.watch / ref.read
+-----------------------------------v-----------------------------------+
|  COUCHE GESTION D'ÉTAT (Riverpod 3.x)                                 |
|  - StreamProvider / NotifierProvider / Provider.family                |
|  - Synchronisation temps réel Firestore & séparation UI / logique     |
+-----------------------------------+-----------------------------------+
                                    | appels typés & exceptions métier
+-----------------------------------v-----------------------------------+
|  COUCHE DONNÉES & SERVICES MÉTIER                                     |
|  - AuthRepository          - AcademicsRepository                      |
|  - SessionRepository       - StudentCheckInRepository                 |
|  - CsvExportService        - AiSummaryService                         |
+-----------------------------------+-----------------------------------+
                                    | SDKs officiels & TLS
+-----------------------------------v-----------------------------------+
|  BACKEND SERVERLESS FIREBASE (Spark Plan — qr-attend-db27b)           |
|  - Firebase Auth           (Email / Mot de passe, jetons JWT ID)      |
|  - Cloud Firestore         (Base NoSQL + Règles de sécurité serveur)  |
|  - Firebase App Check      (DebugProvider / PlayIntegrityProvider)    |
|  - Firebase AI Logic       (Gemini Developer API : gemini-3.5-flash-lite)
+-----------------------------------------------------------------------+
```

### 1.3 Justifications techniques
- **Riverpod 3.x :** l'utilisation de `StreamProvider` et `StreamProvider.family` (par exemple `sessionPresencesProvider(sessionId)` et `sessionSecretProvider(sessionId)`) permet de refléter instantanément les scans étudiants sur l'écran enseignant sans *polling* HTTP ni gestion manuelle de sockets.
- **GoRouter avec redirection réactive (`refreshListenable`) :** l'état combiné `firebaseAuthStateProvider` et `currentUserProfileProvider` empêche toute navigation vers les écrans `/teacher` ou `/student` avant chargement effectif du profil Firestore et redirige automatiquement selon le rôle (`BR-1` à `BR-3`).
- **Absence de rôle Administrateur (`C-10`) :** l'application distingue strictement deux rôles (`teacher` et `student`), le rôle enseignant étant provisionné hors inscription publique pour prévenir toute élévation de privilèges.

---

## 2. Modèle de Données (Cloud Firestore)

### 2.1 Schéma des collections et sous-collections

| Chemin Firestore | Champs principaux & Types | Rôle dans le système |
|---|---|---|
| `users/{uid}` | `name` (`string`), `role` (`'teacher' \| 'student'`), `groupId` (`string?`), `registrationNumber` (`string?`) | Profil applicatif lié à l'UID Firebase Auth. Le rôle est immuable après création. |
| `subjects/{id}` | `code` (`string` majuscules, ≤ 30 car.), `name` (`string`, ≤ 100 car.), `teacherId` (`string`), `isArchived` (`bool`) | Matières gérées par l'enseignant. Supporte l'archivage logique si déjà référencée. |
| `groups/{id}` | `name` (`string`, ≤ 100 car.), `teacherId` (`string`), `subjectIds` (`string[]`), `isArchived` (`bool`) | Groupes d'étudiants associés à une ou plusieurs matières (`BR-5`). |
| `unique_keys/{keyId}` | `teacherId`, `entityType` (`'group' \| 'subject'`), `entityId`, `field` (`'name' \| 'code'`), `normalizedValue` | Verrous d'unicité atomiques (section 2.2). |
| `sessions/{sid}` | `teacherId`, `groupId`, `subjectId`, `room`, `refLat` (`double`), `refLng` (`double`), `status` (`'open' \| 'closed'`), `openedAt`, `closedAt` | Métadonnées d'une séance d'appel. Contient la position de référence de la salle. |
| `sessions/{sid}/secret/current` | `token` (`string` 24 car.), `prevToken` (`string?`), `tokenUpdatedAt` (`timestamp`) | Sous-collection isolée stockant uniquement les jetons rotatifs de la séance. |
| `sessions/{sid}/presences/{studentId}` | `studentId`, `isManual` (`bool`), `token?`, `distance?` (`double`), `teacherId?`, `reason?` (≤ 200 car.), `createdAt` | Preuve de présence d'un étudiant. L'UID étudiant sert de clé primaire pour garantir l'unicité. |

### 2.2 Modélisation avancée : verrous d'unicité atomiques (`unique_keys`)
Cloud Firestore ne propose pas nativement de contrainte `UNIQUE` multi-documents sur des champs texte. Pour empêcher qu'un enseignant ne crée deux groupes ou deux matières portant le même nom ou le même code (même en tenant compte de la casse ou des espaces multiples), `AcademicsRepository` exécute des opérations groupées (`WriteBatch`) couplant le document cible à un document déterministe dans `unique_keys` :
- Identifiant déterministe : `{teacherId}_{entityType}_{field}_{escapedNormalizedValue}` (normalisation par `trim().lower()` et réduction d'espaces).
- Validation croisée serveur : les règles Firestore utilisent `existsAfter()` et `getAfter()` pour vérifier dans la même transaction atomique que le verrou créé pointe bien vers l'entité créée ou modifiée, et interdisent la suppression d'un groupe ou d'une matière sans libération préalable de ses verrous.

### 2.3 Politique d'archivage et intégrité historique
Lorsqu'un enseignant tente de supprimer un groupe ou une matière, `AcademicsRepository` vérifie si l'entité est utilisée (étudiants rattachés, séances existantes ou liaison groupe-matière). Si aucune dépendance n'existe, une suppression physique atomique est effectuée ; sinon, l'entité passe à `isArchived = true`. Ce mécanisme préserve l'intégrité des historiques étudiants (`UC-08`) et des statistiques passées (`UC-10`), tout en empêchant l'ouverture de nouvelles séances ou l'inscription de nouveaux étudiants sur un groupe archivé.

---

## 3. Sécurité, Règles Firestore et Mécanisme Spatio-Temporel

### 3.1 Modèle de menaces et séparation des privilèges (`firestore.rules`)
La validation côté client n'étant qu'ergonomique (facilement contournable par un client modifié), toutes les règles critiques sont imposées côté serveur dans `firestore.rules` :

1. **Verrouillage de l'inscription (`users/{uid}`) :** la règle `allow create` impose `request.auth.uid == uid`, `request.resource.data.role == 'student'`, un jeu exact de clés autorisées (`hasOnly`) et l'existence d'un groupe non archivé (`groupIsActive`). Aucun utilisateur ne peut donc s'auto-attribuer le rôle `teacher` via l'API client. La règle `allow update` bloque toute modification des champs `role`, `groupId` et `registrationNumber`.
2. **Isolation du secret de session (`NFR-2`) :** le jeton rotatif n'est pas stocké dans `sessions/{sid}` (qui doit rester lisible par les étudiants du groupe pour vérifier le statut et récupérer `refLat`/`refLng`), mais isolé dans `sessions/{sid}/secret/current`. Cette sous-collection restreint `allow read, create, update` exclusivement à `ownsSession(sid)` (l'enseignant créateur). Un étudiant effectuant une requête directe vers `sessions/{sid}` ou `secret/current` ne peut jamais lire le jeton actif.
3. **Unicité de présence (`BR-9`) :** dans `sessions/{sid}/presences/{studentId}`, l'identifiant du document doit correspondre à `request.auth.uid`. Seule l'opération `create` est autorisée, tandis que `allow update, delete: if false;` interdit toute réécriture ou suppression ultérieure. Une deuxième tentative échoue systématiquement au niveau serveur.
4. **Contrôle d'accès à l'ouverture de séance :** la création d'une séance vérifie côté serveur dans `validGroupForSession` et `validSubjectForSession` que l'enseignant possède le groupe et la matière, qu'aucun des deux n'est archivé, que la matière est bien liée au groupe (`subjectId in group.subjectIds`), et que `openedAt == request.time`.

### 3.2 Rotation du QR code et fenêtre stricte de 20 secondes (`NFR-1`, `BR-7`)
Côté enseignant (`LiveSessionScreen`), un jeton cryptographiquement aléatoire de 24 caractères (`Random.secure()`) est généré toutes les **10 secondes** et encodé sous forme JSON `{"sid": sessionId, "t": token}`. À chaque rotation, l'application conserve le jeton précédent dans `prevToken` et met à jour `tokenUpdatedAt = FieldValue.serverTimestamp()`.

Côté serveur, la fonction `tokenValid(sid, token)` de `firestore.rules` applique une double contrainte temporelle basée sur l'horloge serveur (`request.time`, insensible à la triche sur l'heure du téléphone) :

```text
  t = 0s                   t = 10s                  t = 20s                  t = 30s
  |----- T1 (token) -------|----- T2 (token) -------|----- T3 (token) -------|
                           |-- T1 (prevToken < 10s) -|  (T1 supprimé et > 20s : REFUSÉ)
```

- Si le code scanné correspond à `token`, il n'est valide que si `request.time < tokenUpdatedAt + 20s`.
- S'il correspond à `prevToken` (cas d'un scan juste à la transition des 10 secondes), il n'est valide que si `request.time < tokenUpdatedAt + 10s`.
- **Résultat :** que la rotation poursuive son cycle normal ou que le téléphone enseignant perde la connexion après `t = 0s`, aucun jeton âgé de plus de **20 secondes** ne peut être accepté par Firestore, même via une requête directe contournant l'application.

### 3.3 Contrôle de proximité GPS et compromis de sécurité (`NFR-9`)
À l'ouverture de la séance, `refLat` et `refLng` sont capturés sur l'appareil enseignant via `Geolocator` (haute précision). Lors du scan étudiant, la distance Haversine est calculée localement entre la position de l'étudiant et `(refLat, refLng)`. Si `distance >= 100 m`, le check-in est refusé localement ; sinon, seule la valeur numérique `distance` est transmise à Firestore (`0 <= distance < 100` validé par les règles). Les coordonnées GPS personnelles de l'étudiant ne sont jamais stockées.

*Limite assumée :* sur une architecture sans backend personnalisé (`C-5`), la distance est calculée par le client avant l'écriture Firestore. Ce mécanisme constitue une barrière dissuasive efficace combinée au QR rotatif de 10 s, mais reste vulnérable à une application tierce de *Mock Location* sur un terminal Android déverrouillé.

---

## 4. Fonctionnement de l'Assistant IA et Limites (`UC-09`, `AI-1`–`AI-7`)

### 4.1 Pipeline d'analyse et anonymisation Zero-PII (`AiSummaryService`)
L'assistant IA repose sur **Firebase AI Logic** (API *Gemini Developer* avec le modèle `gemini-3.5-flash-lite`, sans facturation Cloud). Son exécution respecte un pipeline strict en quatre étapes :

1. **Filtrage et agrégation locale (`AI-1`, `AI-2`) :** l'enseignant sélectionne un groupe, une matière et une période (`All`, `30d`, `7d`). L'application ne retient que les séances **clôturées**, trie la chronologie et calcule localement les compteurs de présence et les taux par séance et par étudiant.
2. **Pseudonymisation déterministe (`AI-3`, `AI-4`) :** avant tout appel réseau, les étudiants retenus sont triés par UID et associés localement à un code séquentiel `S-01`, `S-02`, ..., `S-N`. Seuls le contexte agrégé (groupe, matière, période, taux global), la chronologie des séances et la liste anonymisée (`code`, `presentCount`, `totalSessions`, `ratePercent`) sont sérialisés en JSON. **Aucun nom, email, UID ou numéro d'inscription ne quitte l'appareil.**
3. **Génération structurée contrainte (`AI-5`) :** l'appel à `FirebaseAI.googleAI().generativeModel(...)` fixe `temperature = 0.2`, `responseMimeType = 'application/json'` et impose un `responseSchema` strict :
   - `trend` contraint par `Schema.enumString(['hausse', 'stable', 'baisse'])` ;
   - `summary` (synthèse courte) ;
   - `observations` (tableau de constats chiffrés) ;
   - `atRiskStudents` (tableau d'objets `{code, reason}`) ;
   - `recommendedActions` (tableau de pistes pédagogiques).
4. **Validation et ré-hydratation locale (`AI-5`, `AI-6`) :** le JSON retourné est validé structurellement. Tout objet `atRiskStudents` contenant un code inexistant dans le dictionnaire local est ignoré, et toute mention d'un code `S-xx` non reconnu dans les textes narratifs est neutralisée en `[unverified-ref]`. Les codes valides sont ensuite remplacés localement par les noms réels des étudiants pour l'affichage enseignant et la copie dans le presse-papiers.

### 4.2 Protection par Firebase App Check
L'application initialise `FirebaseAppCheck.instance.activate(...)` au démarrage dans `main.dart` afin de protéger le quota Gemini contre les appels hors application :
- En mode *debug* (`AndroidDebugProvider`), l'appareil de développement est autorisé via un jeton de débogage enregistré dans la console Firebase.
- En mode *release* (`AndroidPlayIntegrityProvider`), l'attestation repose sur l'API Google Play Integrity.

### 4.3 Limites identifiées de la fonctionnalité IA
- **Dépendance réseau et latence (`AI-7`) :** l'inférence nécessite une connexion internet active ; en cas d'indisponibilité, `AiSummaryException` remonte une erreur explicite sans impacter la prise de présence ou les statistiques.
- **Contrainte App Check en distribution hors Play Store :** en mode `release`, *Play Integrity* rejette les APK installés manuellement (*sideloading* hors Google Play Store) lorsque l'API *Firebase AI Logic* est configurée en mode *Enforced*. L'exécution complète de la démonstration IA sur appareil physique requiert donc soit un build *debug* avec jeton autorisé, soit une distribution via le Play Store / mode *Monitoring*.
- **Sensibilité aux petits échantillons et absence d'historique persistant :** sur 1 à 3 séances seulement, la classification de tendance (`hausse`/`baisse`) et le seuil d'alerte (`< 75 %`) sont sensibles aux variations ponctuelles. La synthèse reste purement consultative (`BR-13`) et n'est ni persistée dans Firestore ni autorisée à modifier les présences.

---

## 5. Calcul des Statistiques, Export CSV et Validation Quantitative

### 5.1 Logique de calcul (`StatsTab` & `StudentHistoryTab`)
Pour éviter toute distorsion pendant qu'un cours est en cours, **seules les séances clôturées (`status == 'closed'`)** entrent dans les statistiques :
- **Taux par étudiant :** `(Nombre de présences QR ou manuelles / Nombre de séances clôturées du groupe filtré) × 100`.
- **Taux par séance :** `(Présences enregistrées / max(effectif inscrit, présences)) × 100`.
- **Taux global :** `(Somme des présences / Somme des créneaux attendus) × 100`.

Les exportations CSV (`CsvExportService`, via `path_provider` et `share_plus`) permettent d'extraire soit le bilan filtré (enseignant), soit la feuille nominative d'une séance précise, tout en neutralisant les préfixes dangereux (`=`, `+`, `-`, `@`) contre l'injection de formules tableur.

### 5.2 Vérification sur le jeu de données de référence (`T-16`)
Sur le jeu de test défini dans les spécifications (1 groupe de 5 étudiants `E01`–`E05`, 4 séances clôturées `S1`–`S4`, où `P` = QR, `M` = manuel, `A` = absent) :

| Étudiant | S1 | S2 | S3 | S4 | Présences / Total | Taux calculé |
|---|---|---|---|---|---|---|
| **E01** | P | P | P | M | 4 / 4 | **100 %** |
| **E02** | P | P | P | P | 4 / 4 | **100 %** |
| **E03** | P | A | A | A | 1 / 4 | **25 %** *(à risque < 75 %)* |
| **E04** | P | P | P | P | 4 / 4 | **100 %** |
| **E05** | P | P | P | A | 3 / 4 | **75 %** |
| **Taux séance** | **100 %** (5/5) | **80 %** (4/5) | **80 %** (4/5) | **60 %** (3/5) | **16 / 20** | **80,0 % global** |

Les formules implémentées dans `StatsTab` produisent exactement les valeurs attendues (`100 %`, `80 %`, `80 %`, `60 %`, taux global `80,0 %`) et isolent l'étudiant `E03` (3 absences consécutives, `25 %`) dans la liste prioritaire et dans les données transmises au modèle d'IA.

---

## 6. Bilan d'Acceptation, Environnement Matériel et Répartition du Travail

### 6.1 Matrice de conformité aux critères critiques (Section 8.2)
- **`NFR-1` (Jeton > 20 s refusé même en requête directe) :** vérifié par `tokenValid()` dans `firestore.rules` via `request.time`.
- **`BR-9` (Unicité par séance) :** garantie structurellement par la clé de document `presences/{studentUid}` et l'interdiction d'update/delete.
- **`NFR-2` (Lecture du jeton impossible sans scan) :** garantie par l'isolation dans `secret/current` restreinte à `ownsSession(sid)`.
- **`AI-3` (Zéro PII vers le LLM) :** vérifié dans `AiSummaryService` (seuls `S-01..S-N` et compteurs agrégés sont sérialisés).
- **`FR-16` / `FR-17` / `FR-19` :** historique étudiant temps réel, graphiques `fl_chart`, calculs exacts et export CSV fonctionnels.
- *Périmètre optionnel différé (`F8` / `UC-11`) :* le module bonus de dépôt de justificatif d'absence avec pièce jointe photo n'a pas été intégré à cette version `v1.0.0`, conformément à la priorisation du projet (`C-7` : absence de stockage Firebase Storage sur le périmètre retenu).

### 6.2 Retour d'expérience matériel et validation multi-appareils
Lors de la campagne de tests sur terminaux réels, deux contraintes matérielles ont influencé le protocole de validation :
1. Le téléphone principal utilisé côté enseignant (`itel A665L`, Android 13) présentant une panne matérielle de caméra (`Available cameras: 0`), les tests de scan caméra et de géolocalisation réelle ont été validés sur un second smartphone Android (`Samsung SM-A202F`, Android 11) ainsi que sur émulateur Android équipé d'une webcam (`Webcam0`).
2. Sur terminal Android en intérieur, le premier verrouillage GPS peut dépasser le délai de 15 s si les services de localisation Google viennent d'être activés ; l'activation de la précision Wi-Fi / réseau résout cette latence lors des séances en salle.

### 6.3 Répartition du travail et méthodologie Git
Conformément à l'accord de l'enseignant encadrant (`C-6`), le projet a été **réalisé intégralement par un seul étudiant** (**[Nom et Prénom]**) selon un workflow Git structuré par branches fonctionnelles fusionnées sans avance rapide (`--no-ff`) sur `main` jusqu'au tag **`v1.0.0`** :

1. **Initialisation & Documentation (`8d1109b` → `11c0ef9`) :** cahier des charges, spécifications SRS, cas d'utilisation, configuration Firebase et constantes métier.
2. **Authentification & Routage RBAC (`feature/auth`, merge `c5f3d14` & `bad196d`) :** Firebase Auth, inscription étudiante, `GoRouter`, thème Material 3.
3. **Gestion Académique (`feature/academics`, merge `64c1369`) :** CRUD Groupes/Matières, verrous atomiques `unique_keys`, archivage/suppression sécurisée.
4. **Séances & QR Rotatif (`feature/sessions`, merge `7d2334f`) :** capture GPS salle, QR dynamique 10 s, présence manuelle (`UC-06`), clôture (`UC-07`).
5. **Scan Étudiant (`feature/student-scan`, merge `29e5934`) :** lecture caméra (`mobile_scanner`), filtrage Haversine `< 100 m`, gestion des refus.
6. **Statistiques, Historique & Export (`feature/stats-export`, merge `5a73d65`) :** `StudentHistoryTab`, `StatsTab` (`fl_chart`), `CsvExportService` (`share_plus`).
7. **Synthèse IA & App Check (`feature/ai-summary`, merge `fd9a0ad`, tag `v1.0.0`) :** `AiSummaryService`, pseudonymisation `S-01..S-N`, `responseSchema`, `FirebaseAppCheck`.
