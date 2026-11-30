# Piano Operativo — Milestone 1: Setup, Permessi e Scanner

Questo documento è una guida autosufficiente per l'implementazione della **Milestone 1** di **Photo-Compress-Inator** sul branch `milestone/1-setup-scanner`.

> **Vincolo di perimetro:** questo piano copre **esclusivamente** configurazione progetto, gestione permessi PhotoKit, scansione metadati senza download iCloud e interfaccia di consultazione iniziale (`NavigationSplitView` + `Table`). Tutte le funzionalità delle milestone 2–6 sono esplicitamente escluse.

---

## 1. Stato Rilevato del Repository e del Progetto Xcode

Dall'ispezione diretta del repository e di `Photo-Compress-Inator/Photo-Compress-Inator.xcodeproj/project.pbxproj`:

| Proprietà | Valore attuale rilevato | Azione richiesta in Milestone 1 |
| --- | --- | --- |
| **Percorso progetto** | `Photo-Compress-Inator/Photo-Compress-Inator.xcodeproj` | Mantenere invariato |
| **Target / Scheme / Product** | `Photo-Compress-Inator` (modulo Swift: `Photo_Compress_Inator`) | Mantenere invariato (non rinominare in `CloudMediaShrinker`) |
| **Bundle Identifier** | `tommaso.Photo-Compress-Inator` | Mantenere invariato |
| **Ambiente rilevato** | macOS 15.8.3 (`x86_64`), Xcode 26.3 (`17C529`), Swift 6.2.4, SDK macOS 26.2 | Compilare e verificare su `platform=macOS,arch=x86_64` |
| **Buildable Folders** | `objectVersion = 77` con `PBXFileSystemSynchronizedRootGroup` su `Photo-Compress-Inator/Photo-Compress-Inator` | Creare/spostare i file Swift direttamente nel filesystem sotto `Photo-Compress-Inator/Photo-Compress-Inator/` **senza** registrare `PBXFileReference`/`PBXBuildFile` manuali in `project.pbxproj` |
| **Deployment Target** | `MACOSX_DEPLOYMENT_TARGET = 15.8` (Debug e Release) | Mantenere `15.8` (confermato dall'utente) |
| **Swift Language / Concurrency** | `SWIFT_VERSION = 5.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, `SWIFT_APPROACHABLE_CONCURRENCY = YES`, `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES` | Impostare `SWIFT_VERSION = 6.0` e `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated` (Debug e Release, target-level) |
| **App Sandbox** | `ENABLE_APP_SANDBOX = YES`, `ENABLE_USER_SELECTED_FILES = readonly`, `REGISTER_APP_GROUPS = YES` | Impostare `ENABLE_APP_SANDBOX = NO` (uso personale fuori Mac App Store come da `prompt.md`), rimuovendo `ENABLE_USER_SELECTED_FILES` e `REGISTER_APP_GROUPS` |
| **Info.plist** | `GENERATE_INFOPLIST_FILE = YES` (nessun file `Info.plist` fisico) | Mantenere `GENERATE_INFOPLIST_FILE = YES` e aggiungere `INFOPLIST_KEY_NSPhotoLibraryUsageDescription` nei Build Settings (Debug e Release) per evitare conflitti di risorse del Buildable Folder |
| **Scheme condiviso** | Presente solo in `xcuserdata/` (non in `xcshareddata/xcschemes/`) | Facoltativo condividere lo scheme; `xcodebuild -scheme Photo-Compress-Inator` lo rileva comunque |
| **`.gitignore` e `AGENTS.md`** | Già configurati e committati su `main` | Leggere `AGENTS.md` prima di iniziare; nessuna modifica necessaria se già allineati |

> **Nota critica su `PBXFileSystemSynchronizedRootGroup` (Buildable Folders):**
> Qualsiasi file `.swift` presente dentro `Photo-Compress-Inator/Photo-Compress-Inator/` (e relative sottocartelle) viene compilato automaticamente. Quando sposti `Photo_Compress_InatorApp.swift` in `App/` e `ContentView.swift` in `Views/`, **elimina** i file originali nella root del target per evitare errori di ridefinizione dei simboli. Inoltre, evita di inserire un file `Info.plist` fisico dentro la cartella sincronizzata (causerebbe *"Multiple commands produce Info.plist"* senza una `PBXFileSystemSynchronizedBuildFileExceptionSet`).

---

## 2. Elenco Esatto dei File da Creare, Spostare o Modificare

### File di configurazione del progetto
1. **Modifica:** `Photo-Compress-Inator/Photo-Compress-Inator.xcodeproj/project.pbxproj`
   - Project Debug & Release: mantenere `MACOSX_DEPLOYMENT_TARGET = 15.8;` (confermato dall'utente).
   - Target Debug & Release:
     - `ENABLE_APP_SANDBOX = NO;` (rimuovere `ENABLE_USER_SELECTED_FILES` e `REGISTER_APP_GROUPS`)
     - `SWIFT_VERSION = 6.0;`
     - `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated;`
     - `INFOPLIST_KEY_NSPhotoLibraryUsageDescription = "Photo-Compress-Inator accede alla libreria Foto in sola lettura dei metadati durante la scansione, senza scaricare gli originali da iCloud.";`
     - `INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription = "Photo-Compress-Inator richiede l'autorizzazione per salvare i media ottimizzati nella libreria Foto.";`

### Sorgenti Swift (tutti sotto `Photo-Compress-Inator/Photo-Compress-Inator/`)

```text
Photo-Compress-Inator/Photo-Compress-Inator/
├── App/
│   └── Photo_Compress_InatorApp.swift         [SPOSTATO e MODIFICATO dalla root del target]
├── Models/
│   ├── MediaCategory.swift                    [NUOVO]
│   ├── ScannedAsset.swift                     [NUOVO]
│   └── LibraryAuthorizationState.swift        [NUOVO]
├── Services/
│   └── LibraryScanner.swift                   [NUOVO]
├── ViewModels/
│   └── LibraryViewModel.swift                 [NUOVO]
└── Views/
    ├── ContentView.swift                      [SPOSTATO dalla root del target e RISCRITTO]
    ├── MediaBrowserView.swift                 [NUOVO]
    └── PermissionPromptView.swift             [NUOVO]
```

**Rimozioni obbligatorie dopo lo spostamento:**
- Eliminare `Photo-Compress-Inator/Photo-Compress-Inator/Photo_Compress_InatorApp.swift` (spostato in `App/`)
- Eliminare `Photo-Compress-Inator/Photo-Compress-Inator/ContentView.swift` (spostato in `Views/`)

---

## 3. Contratti e Tipi Swift 6 (Strict Concurrency & Data-Race Safety)

### Strategia Concurrency Swift 6 (Xcode 26.3)
Il progetto abilita `SWIFT_VERSION = 6.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated` e `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`. Per evitare qualsiasi errore o warning di strict concurrency:

1. **Import espliciti in ogni file:** con `MemberImportVisibility = YES`, ogni file deve importare esplicitamente tutti i moduli che utilizza (`Foundation`, `Photos`, `SwiftUI`, `AppKit` ove necessario), senza fare affidamento su import transitivi.
2. **Nessun oggetto PhotoKit oltre i confini di isolamento:** `PHAsset`, `PHAssetResource` e `PHFetchResult` sono tipi Objective-C non `Sendable`. Vanno istanziati, letti e mappati in `ScannedAsset` **esclusivamente dentro `actor LibraryScanner`** e mai passati a `@MainActor` o alle viste SwiftUI.
3. **Modelli puramente `Sendable`:** `MediaCategory`, `CategorySummary`, `ScannedAsset`, `LibraryAuthorizationState` e `ScanBatchUpdate` sono value type immutabili (`enum` / `struct`) conformi a `Sendable`.
4. **Isolamento esplicito:**
   - `LibraryScanner` è un `actor` (esegue il lavoro sincrono PhotoKit sul pool cooperativo in background, mai sul `@MainActor`).
   - `LibraryViewModel` è `@Observable @MainActor final class`.
   - Lo streaming dei lotti usa `AsyncStream<ScanBatchUpdate>` (la cui `Continuation` è `Sendable` perché `ScanBatchUpdate: Sendable`), evitando closure `@Sendable` manuali e supportando nativamente la cancellazione cooperativa tramite `Task`.

---

### 3.1 `Models/MediaCategory.swift`

```swift
import Foundation

enum MediaCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case photos
    case livePhotos
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: "Foto"
        case .livePhotos: "Live Photo"
        case .videos: "Video"
        }
    }

    var systemImage: String {
        switch self {
        case .photos: "photo"
        case .livePhotos: "livephoto"
        case .videos: "video"
        }
    }
}

struct CategorySummary: Hashable, Sendable {
    let category: MediaCategory
    var totalCount: Int
    var excludedCount: Int
    var totalBytes: Int64
    var hasEstimatedSizes: Bool

    var eligibleCount: Int {
        max(0, totalCount - excludedCount)
    }

    static func empty(for category: MediaCategory) -> CategorySummary {
        CategorySummary(
            category: category,
            totalCount: 0,
            excludedCount: 0,
            totalBytes: 0,
            hasEstimatedSizes: false
        )
    }
}
```

---

### 3.2 `Models/ScannedAsset.swift`

```swift
import Foundation

struct ScannedAsset: Identifiable, Hashable, Sendable {
    /// Identificatore univoco `PHAsset.localIdentifier` (usato nelle milestone successive per lookup on-demand).
    let id: String
    let filename: String
    let category: MediaCategory
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    /// Durata in secondi (0 per foto statiche; > 0 per video e ove disponibile per Live Photo).
    let duration: TimeInterval
    /// Dimensione in byte (da KVC `"fileSize"` oppure fallback euristico).
    let estimatedFileSize: Int64
    /// `true` se `estimatedFileSize` è stato stimato via fallback (KVC ha restituito 0).
    let isSizeEstimated: Bool
    /// `true` se tutte le risorse principali dell'asset sono presenti localmente sul Mac.
    let isLocallyAvailable: Bool
    /// Esclusione v1: asset modificato non distruttivamente (`.adjustmentData`, `.fullSizePhoto`, `.fullSizeVideo`).
    let isEdited: Bool
    /// Esclusione v1: video Slo-Mo (`mediaType == .video && mediaSubtypes.contains(.videoHighFrameRate)`).
    let isSlowMo: Bool
    let isFavorite: Bool

    /// Indica se l'asset va saltato in v1 (progettato per evolvere in policy v2).
    var isExcludedInV1: Bool {
        isEdited || isSlowMo
    }

    /// Chiave non opzionale per `KeyPathComparator` in SwiftUI `Table`.
    var sortableCreationDate: Date {
        creationDate ?? .distantPast
    }

    /// Chiave di ordinamento deterministica per la colonna Stato:
    /// 0 = Escluso (Modificato/Slo-Mo), 1 = Solo iCloud, 2 = Locale idoneo.
    var statusSortRank: Int {
        if isExcludedInV1 { return 0 }
        return isLocallyAvailable ? 2 : 1
    }

    var resolutionLabel: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    var formattedDuration: String? {
        guard category == .videos, duration > 0 else { return nil }
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
```

> **Nota SwiftUI `Table`:** `KeyPathComparator` richiede proprietà `Comparable` non opzionali; per questo `ScannedAsset` espone `sortableCreationDate: Date` (che mappa `nil` a `.distantPast`) e `statusSortRank: Int`.

---

### 3.3 `Models/LibraryAuthorizationState.swift`

```swift
import Foundation
import Photos

enum LibraryAuthorizationState: Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    case authorized
    case limited

    init(phStatus: PHAuthorizationStatus) {
        switch phStatus {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorized: self = .authorized
        case .limited: self = .limited
        @unknown default: self = .denied
        }
    }

    var canScan: Bool {
        self == .authorized || self == .limited
    }
}
```

---

### 3.4 `Services/LibraryScanner.swift`

```swift
import Foundation
import Photos

struct ScanBatchUpdate: Sendable {
    let batch: [ScannedAsset]
    let processedCount: Int
    let totalCount: Int
}

protocol LibraryScanning: Sendable {
    func currentAuthorizationStatus() -> LibraryAuthorizationState
    func requestAuthorization() async -> LibraryAuthorizationState
    func scanLibrary(batchSize: Int) -> AsyncStream<ScanBatchUpdate>
}

actor LibraryScanner: LibraryScanning {
    nonisolated func currentAuthorizationStatus() -> LibraryAuthorizationState {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return LibraryAuthorizationState(phStatus: status)
    }

    func requestAuthorization() async -> LibraryAuthorizationState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return LibraryAuthorizationState(phStatus: status)
    }

    nonisolated func scanLibrary(batchSize: Int = 400) -> AsyncStream<ScanBatchUpdate> {
        let safeBatchSize = max(1, batchSize)
        return AsyncStream { continuation in
            let workerTask = Task.detached(priority: .userInitiated) {
                await self.performScan(batchSize: safeBatchSize, continuation: continuation)
            }
            continuation.onTermination = { _ in
                workerTask.cancel()
            }
        }
    }

    // MARK: - Scansione interna (eseguita sull'executor dell'actor, mai su @MainActor)

    private func performScan(
        batchSize: Int,
        continuation: AsyncStream<ScanBatchUpdate>.Continuation
    ) async { ... }
}
```

> **Nota su `SWIFT_APPROACHABLE_CONCURRENCY`:** poiché `performScan` è un metodo isolato su `actor LibraryScanner`, la sua esecuzione avviene sull'executor dell'actor (thread pool cooperativo in background) e **non** sul `@MainActor`. L'uso di `Task.detached(priority: .userInitiated)` dentro `scanLibrary` garantisce inoltre che nemmeno la creazione del task erediti l'isolamento del chiamante (`@MainActor`).

---

### 3.5 `ViewModels/LibraryViewModel.swift`

```swift
import Foundation
import Observation

enum ScanPhase: Equatable, Sendable {
    case idle
    case scanning(processed: Int, total: Int)
    case completed
    case cancelled
}

@Observable
@MainActor
final class LibraryViewModel {
    // MARK: - Dipendenze
    private let scanner: any LibraryScanning
    private var scanTask: Task<Void, Never>?

    // MARK: - Stato permessi e scansione
    private(set) var authorizationState: LibraryAuthorizationState
    private(set) var scanPhase: ScanPhase = .idle

    // MARK: - Stato navigazione, filtri e ordinamento
    var selectedCategory: MediaCategory? = .photos {
        didSet { rebuildDisplayedAssets() }
    }
    var hideExcludedAssets: Bool = false {
        didSet { rebuildDisplayedAssets() }
    }
    var searchText: String = "" {
        didSet { rebuildDisplayedAssets() }
    }
    var sortOrder: [KeyPathComparator<ScannedAsset>] = [
        KeyPathComparator(\ScannedAsset.estimatedFileSize, order: .reverse)
    ] {
        didSet { rebuildDisplayedAssets() }
    }
    var selectedAssetIDs: Set<ScannedAsset.ID> = []

    // MARK: - Dati indicizzati per categoria
    private var assetsByCategory: [MediaCategory: [ScannedAsset]] = [
        .photos: [],
        .livePhotos: [],
        .videos: []
    ]
    private(set) var summaries: [MediaCategory: CategorySummary] = [
        .photos: .empty(for: .photos),
        .livePhotos: .empty(for: .livePhotos),
        .videos: .empty(for: .videos)
    ]
    private(set) var displayedAssets: [ScannedAsset] = []

    // MARK: - Computed properties per UI
    var totalAssetCount: Int { ... }
    var totalEstimatedBytes: Int64 { ... }
    var isScanning: Bool { ... }
    var scanProgressFraction: Double? { ... }

    // MARK: - Init & Azioni
    init(scanner: any LibraryScanning = LibraryScanner()) { ... }

    func handleOnAppear() { ... }
    func refreshAuthorizationStatus() { ... }
    func requestAccessAndScan() async { ... }
    func startScan() { ... }
    func cancelScan() { ... }

    func summary(for category: MediaCategory) -> CategorySummary { ... }
    private func appendBatch(_ batch: [ScannedAsset]) { ... }
    private func rebuildDisplayedAssets() { ... }
}
```

**Dettagli critici di ciclo di vita su `LibraryViewModel`:**
- `startScan()` cancella prima un eventuale `scanTask` attivo, azzera `assetsByCategory`, `summaries`, `displayedAssets` e `selectedAssetIDs`, poi avvia un nuovo `Task` che itera `for await update in scanner.scanLibrary(batchSize: 400)`.
- Alla fine di ogni batch, verifica `if Task.isCancelled { break }`, aggiorna `scanPhase = .scanning(processed: update.processedCount, total: update.totalCount)`, chiama `appendBatch(update.batch)` e aggiorna `displayedAssets`.
- Al termine naturale del loop (se non cancellato), imposta `scanPhase = .completed` e `scanTask = nil`.
- `cancelScan()` invoca `scanTask?.cancel()`, imposta `scanTask = nil` e `scanPhase = .cancelled` (mantenendo visibili gli asset già raccolti finora).
- `refreshAuthorizationStatus()` rilegge `scanner.currentAuthorizationStatus()`: se l'utente ha appena concesso il permesso dalle Impostazioni di Sistema e torna sull'app, passa allo stato `.authorized`/`.limited` e avvia `startScan()` se `scanPhase == .idle`.

---

## 4. Dettagli Tecnici PhotoKit (Zero Download iCloud)

### 4.1 Richiesta Permessi e Stati UI
- Controllo iniziale: `PHPhotoLibrary.authorizationStatus(for: .readWrite)`.
- Richiesta esplicita su azione utente: `await PHPhotoLibrary.requestAuthorization(for: .readWrite)`.
- Comportamento UI per ciascuno stato:
  1. **`.notDetermined`:** mostra `PermissionPromptView` con spiegazione trasparente (*"La scansione legge solo i metadati locali e non scarica file da iCloud"*) e pulsante primario **"Consenti accesso a Foto"** che invoca `requestAccessAndScan()`.
  2. **`.denied`:** mostra `PermissionPromptView` con messaggio esplicativo, pulsante **"Apri Impostazioni di Sistema"** (`NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)`) e pulsante **"Ricontrolla permessi"** (`refreshAuthorizationStatus()`).
  3. **`.restricted`:** mostra `PermissionPromptView` informativa (accesso bloccato da policy di sistema / Tempo di utilizzo / profilo MDM) senza pulsanti non applicabili.
  4. **`.limited`:** abilita la `NavigationSplitView` e avvia la scansione sugli asset concessi, mostrando un banner discreto in cima al dettaglio (*"Accesso limitato: stai visualizzando solo gli elementi selezionati"*) con pulsante rapido per aprire Impostazioni di Sistema.
  5. **`.authorized`:** abilita la `NavigationSplitView` e avvia automaticamente la scansione al primo `onAppear`.

### 4.2 Fetch e Classificazione Mutualmente Esclusiva
Configurare `PHFetchOptions`:
- `options.includeHiddenAssets = false`
- `options.includeAllBurstAssets = false`
- `options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)`

Funzione pura interna `classify(_ asset: PHAsset) -> MediaCategory?`:
- **Video:** `asset.mediaType == .video` → `.videos`
- **Live Photo:** `asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive)` → `.livePhotos`
- **Foto:** `asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive)` → `.photos`
- Altri casi (`.unknown`, `.audio`) → `nil` (scartati)

Le tre categorie sono **rigorosamente disgiunte**: nessuna Live Photo compare sotto Foto e nessun video compare altrove.

### 4.3 Rilevamento Esclusioni v1 (Senza Download)
Per ogni `PHAsset` classificato:
1. `let resources = PHAssetResource.assetResources(for: asset)` — legge **solo** il catalogo metadati locale di Photos, zero traffico di rete.
2. `let isSlowMo = (asset.mediaType == .video && asset.mediaSubtypes.contains(.videoHighFrameRate))`
3. `let isEdited = resources.contains { $0.type == .adjustmentData || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }`

> **Modularità per v2:** incapsulare la logica in helper dedicati (`detectExclusions(asset:resources:)`) e mantenere separati i flag `isEdited` e `isSlowMo` su `ScannedAsset`, così in v2 si potrà abilitare selettivamente il supporto ai modificati senza alterare il modello di scansione.

### 4.4 Lettura Dimensione (`fileSize` via KVC + Fallback) e `locallyAvailable`
1. **Selezione risorse principali pertinenti** in base alla categoria:
   - `.photos` → `resources.filter { $0.type == .photo }`
   - `.livePhotos` → `resources.filter { $0.type == .photo || $0.type == .pairedVideo }`
   - `.videos` → `resources.filter { $0.type == .video }`
2. **Calcolo `estimatedFileSize`:**
   - Sommare `(resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0` sulle risorse principali pertinenti.
   - Se la somma è `> 0`: usare quel valore con `isSizeEstimated = false`.
   - Se la somma è `<= 0`: impostare `isSizeEstimated = true` e calcolare il fallback:
     - **Foto:** `max((Int64(asset.pixelWidth) * Int64(asset.pixelHeight)) / 4, 100_000)` (~0,25 byte/pixel, minimo 100 KB).
     - **Live Photo:** `max((Int64(asset.pixelWidth) * Int64(asset.pixelHeight)) / 4, 100_000) + 2_500_000` (stima foto + ~2,5 MB per clip `.pairedVideo`).
     - **Video:** bitrate euristico in byte/sec in base alla risoluzione:
       - `pixelCount >= 3840 * 2160` (4K): `5_500_000` byte/s
       - `pixelCount >= 1920 * 1080` (1080p): `2_000_000` byte/s
       - altrimenti: `1_000_000` byte/s
       - risultato: `max(Int64(Double(bytesPerSecond) * max(asset.duration, 1.0)), 500_000)`.
3. **Lettura `locallyAvailable`:**
   - Helper: `(resource.value(forKey: "locallyAvailable") as? NSNumber)?.boolValue ?? false` (gestisce in sicurezza `NSNumber`/ObjC bridging).
   - `isLocallyAvailable = !primaryResources.isEmpty && primaryResources.allSatisfy { Self.isResourceLocallyAvailable($0) }`.
   - In questo modo una Live Photo viene considerata locale **solo** se sia `.photo` sia `.pairedVideo` sono su disco; se manca una componente mostra il badge **iCloud**.
4. **Nome file:**
   - Preferire `primaryResources.first(where: { $0.type == .photo || $0.type == .video })?.originalFilename ?? primaryResources.first?.originalFilename` con fallback `"Asset-\(asset.localIdentifier.prefix(8))"`.

### 4.5 Aggiornamento Progressivo a Lotti e Memoria
- Iterare `PHFetchResult<PHAsset>` con un ciclo indicizzato `for index in 0..<totalCount` (non `enumerateObjects`, per poter cooperare con `async/await` e `Task.isCancelled`).
- Avvolgere la costruzione di ciascun lotto (es. `batchSize = 400`) in **`autoreleasepool { ... }`** così gli oggetti Objective-C temporanei (`PHAssetResource`, `NSNumber` da KVC) vengono rilasciati ad ogni lotto mantenendo bassa la RAM sul Mac Intel.
- Al raggiungimento di `batchSize` elementi (oppure a fine ciclo per il lotto residuo):
  - Controllare `if Task.isCancelled { break }`.
  - Emettere `continuation.yield(ScanBatchUpdate(batch: batch, processedCount: processed, totalCount: totalCount))`.
  - Svuotare il buffer (`batch.removeAll(keepingCapacity: true)`).
  - Invocare `await Task.yield()` per cedere il turno e mantenere immediata la cancellazione.
- Se `totalCount == 0`, terminare subito pulitamente (`continuation.finish()`).

### 4.6 Divieti Assoluti in Milestone 1
- **MAI** chiamare `PHAssetResourceManager.default().requestData` o `writeData`.
- **MAI** chiamare `PHImageManager` o `PHCachingImageManager` (previsti in Milestone 2).
- **MAI** chiamare `PHAssetCollection.fetchAssetCollectionsContaining` durante la scansione (previsto on-demand in Milestone 2/3).

---

## 5. Specifiche UI — Milestone 1

### 5.1 Struttura Finestra (`App/Photo_Compress_InatorApp.swift`)
- `WindowGroup` con `ContentView()`.
- Dimensione iniziale consigliata: `.defaultSize(width: 1100, height: 700)` e dimensione minima sul root view `.frame(minWidth: 840, minHeight: 520)`.

### 5.2 `Views/ContentView.swift`
- Istanzia `@State private var viewModel = LibraryViewModel()`.
- Se `!viewModel.authorizationState.canScan`: mostra `PermissionPromptView(...)`.
- Se `viewModel.authorizationState.canScan`: mostra `NavigationSplitView`:
  - **Sidebar (`List(selection: $viewModel.selectedCategory)`):**
    - Sezione **"Libreria"** con le 3 voci (`MediaCategory.allCases`):
      - Icona SF Symbol + titolo (`Foto`, `Live Photo`, `Video`)
      - Conteggio elementi formattato (es. `1.240`, con nota discreta sugli esclusi se `excludedCount > 0`)
      - Spazio totale stimato formattato con `ByteCountFormatter` (`countStyle = .file`, prefisso `~` se `hasEstimatedSizes`)
    - Footer fisso della sidebar con riepilogo complessivo (totale elementi + spazio totale stimato) e indicatore di avanzamento lineare (`ProgressView(value:total:)`) durante `isScanning`.
  - **Detail:**
    - Banner compatto in alto solo se `authorizationState == .limited` (avviso accesso limitato + link Impostazioni di Sistema).
    - `MediaBrowserView(viewModel: viewModel)` per la categoria selezionata.
- `.task` / `.onAppear` avvia `viewModel.handleOnAppear()`.
- Osservare `NSApplication.didBecomeActiveNotification` (via `.onReceive`) per chiamare `viewModel.refreshAuthorizationStatus()` quando l'utente torna dalle Impostazioni di Sistema dopo aver abilitato i permessi.

### 5.3 `Views/MediaBrowserView.swift`
- **Toolbar / Barra superiore:**
  - Titolo categoria selezionata + sottotitolo riepilogativo (es. `"1.240 elementi · 14,3 GB · 18 esclusi"`).
  - Campo ricerca per nome file (`.searchable(text: $viewModel.searchText, prompt: "Filtra per nome file")`).
  - Toggle `"Nascondi esclusi"` legato a `$viewModel.hideExcludedAssets`.
  - Pulsante `"Annulla"` (durante la scansione) oppure `"Riscansiona"` (a riposo/completato).
- **Tabella principale (`Table`):**
  - `Table(viewModel.displayedAssets, selection: $viewModel.selectedAssetIDs, sortOrder: $viewModel.sortOrder)`
  - Ordinamento di default: **Dimensione decrescente** (`KeyPathComparator(\ScannedAsset.estimatedFileSize, order: .reverse)`).
  - **Colonne (5 colonne pulite, zero miniature):**
    1. **Nome** (`value: \.filename`): nome file + eventuale stella discreta se `isFavorite`. Testo attenuato (`.secondary`) per asset esclusi.
    2. **Dimensione** (`value: \.estimatedFileSize`): formattata con `ByteCountFormatter` (`countStyle = .file`), font `.monospacedDigit()`, allineata a destra; prefisso `~` + `.help("Dimensione stimata da risoluzione/durata")` quando `isSizeEstimated == true`.
    3. **Data** (`value: \.sortableCreationDate`): data formattata (`creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "—"`).
    4. **Dettagli** (non ordinabile o ordinabile per `pixelWidth`): risoluzione (`4032 × 3024`) + durata (`0:42`) per i video.
    5. **Stato** (`value: \.statusSortRank`): badge pillole chiari e leggibili:
       - Disponibilità:
         - se `!isLocallyAvailable`: badge **iCloud** (`icloud`, tinta `.blue`)
         - se `isLocallyAvailable`: badge **Locale** (`internaldrive`, tinta `.secondary`)
       - Esclusioni v1:
         - se `isEdited`: badge **Modificato (escluso)** (`slider.horizontal.3`, tinta `.orange`)
         - se `isSlowMo`: badge **Slo-Mo (escluso)** (`slowmo`, tinta `.purple`)
- **Empty states (`ContentUnavailableView`):**
  - Durante la scansione con 0 risultati finora: `ProgressView("Scansione libreria Foto in corso…")`.
  - Nessun elemento nella categoria (o tutti nascosti da filtro/ricerca): `ContentUnavailableView` chiaro con azione per resettare i filtri se attivi.

### 5.4 Fuori Perimetro Milestone 1 (NON implementare ora)
Per evitare scope creep, l'agente implementatore **NON** deve introdurre in questa milestone:
- Miniature o `PHImageManager` / `PHCachingImageManager` (Milestone 2)
- Pannello `InspectorView` (Milestone 2)
- `AlbumResolver` o qualsiasi query su `PHAssetCollection` (Milestone 2)
- Regole di selezione automatica (`AutoSelectionRule`) o `ReviewSheetView` (Milestone 2)
- `AppSettings`, `CompressionProfile`, `CompressionJob`, `CompressionQueueViewModel` (Milestone 2–3)
- `CloudDownloadManager`, `ImageCompressor`, `VideoCompressor`, `LivePhotoCompressor`, `LibraryCommitter`, `HardwareCapabilityService` (Milestone 3–5)

---

## 6. Sequenza di Commit Atomici (Branch `milestone/1-setup-scanner`)

### Branch e sequenza commit su `milestone/1-setup-scanner`
Staccare il branch `milestone/1-setup-scanner` dal `main` pulito. Ogni commit deve essere **atomico** e lasciare la build verde (`xcodebuild` con exit code `0`):

1. `chore(project): configura Swift 6, nonisolated default, sandbox off e permessi PhotoKit`
   - Aggiorna `project.pbxproj` (`SWIFT_VERSION = 6.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`, `ENABLE_APP_SANDBOX = NO`, `INFOPLIST_KEY_NSPhotoLibraryUsageDescription`, `INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription`, mantenendo `MACOSX_DEPLOYMENT_TARGET = 15.8`).
   - Verifica `xcodebuild`.

2. `feat(models): aggiunge MediaCategory, ScannedAsset e LibraryAuthorizationState Sendable`
   - Crea `Models/MediaCategory.swift`, `Models/ScannedAsset.swift`, `Models/LibraryAuthorizationState.swift`.
   - Verifica `xcodebuild`.

3. `feat(scanner): implementa LibraryScanner actor senza download iCloud con streaming a lotti`
   - Crea `Services/LibraryScanner.swift` (autorizzazione `.readWrite`, classificazione mutualmente esclusiva, rilevamento `isEdited`/`isSlowMo`, KVC `"fileSize"` + fallback, `"locallyAvailable"`, `autoreleasepool` + lotti da 400).
   - Verifica `xcodebuild`.

4. `feat(viewmodel): implementa LibraryViewModel Observable MainActor per permessi e scansione`
   - Crea `ViewModels/LibraryViewModel.swift` (gestione stati permesso, lifecycle scansione/cancellazione, aggregazione per categoria, ordinamento e filtri).
   - Verifica `xcodebuild`.

5. `feat(ui): implementa NavigationSplitView, MediaBrowserView e PermissionPromptView`
   - Sposta `Photo_Compress_InatorApp.swift` in `App/` (rimuovendo l'originale).
   - Sposta e riscrive `ContentView.swift` in `Views/` (rimuovendo l'originale).
   - Crea `Views/PermissionPromptView.swift` e `Views/MediaBrowserView.swift`.
   - Verifica finale pulita con `xcodebuild`.

---

## 7. Comando Esatto `xcodebuild` Verificato (Intel `x86_64`)

Verificato direttamente sullo scheme reale `Photo-Compress-Inator` su questo Mac Intel (`x86_64`, macOS 15.8.3, Xcode 26.3):

```bash
xcodebuild \
  -project Photo-Compress-Inator/Photo-Compress-Inator.xcodeproj \
  -scheme Photo-Compress-Inator \
  -configuration Debug \
  -destination 'platform=macOS,arch=x86_64' \
  -derivedDataPath /tmp/photo-compress-inator-dd \
  build \
  CODE_SIGNING_ALLOWED=NO
```

**Note operative sulla build:**
- **`CODE_SIGNING_ALLOWED=NO`:** permette la verifica compilativa da CLI senza richiedere un `DEVELOPMENT_TEAM` configurato. Per l'esecuzione interattiva dell'app da Xcode (necessaria per il prompt di autorizzazione TCC di Apple Foto), compilare ed eseguire da Xcode con firma locale (*Sign to Run Locally* o proprio Apple Development team).
- **`-derivedDataPath /tmp/photo-compress-inator-dd`:** mantiene isolati gli artefatti di build temporanei fuori dal repository e dalla `DerivedData` dell'utente.
- **Nota sandbox agente:** con Xcode 26, `swiftc` invoca `sandbox-exec` internamente; se l'agente implementatore esegue `xcodebuild` dentro un ambiente sandboxed riceverà `sandbox-exec: sandbox_apply: Operation not permitted` e dovrà eseguire il comando di verifica fuori sandbox.

---

## 8. Checklist di Verifica Manuale a Fine Milestone 1

Prima di fare merge su `main`, eseguire questi test usando una **libreria Apple Foto di prova** (avviare Foto tenendo premuto `Option` → crea/seleziona libreria di test):

- [ ] **Permessi:** al primo avvio compare `PermissionPromptView`; cliccando su *Consenti accesso* compare il dialogo di sistema con la descrizione configurata; negando il permesso compare il link funzionante a *Impostazioni di Sistema → Privacy e sicurezza → Foto*.
- [ ] **Zero download iCloud:** con **Monitoraggio Attività → scheda Rete** aperto sul processo `Photo-Compress-Inator` (e `photolibraryd`), la scansione completa non scarica file originali da iCloud.
- [ ] **Classificazione esclusiva:** la somma dei conteggi di *Foto* + *Live Photo* + *Video* corrisponde al totale di immagini e video della libreria (nessuna Live Photo duplicata in Foto).
- [ ] **Ordinamento e dimensione:** ogni categoria apre ordinata per dimensione decrescente; gli asset senza `fileSize` KVC mostrano il prefisso `~` (stimato) e non restano a 0 byte.
- [ ] **Badge di stato:** asset ottimizzati su iCloud mostrano il badge **iCloud**; foto/video modificati mostrano **Modificato (escluso)**; video Slo-Mo mostrano **Slo-Mo (escluso)**; il toggle *"Nascondi esclusi"* li filtra istantaneamente.
- [ ] **Fluidità UI:** durante la scansione l'interfaccia rimane reattiva, la barra di avanzamento progredisce a lotti e il pulsante *Annulla* interrompe pulitamente il lavoro.
