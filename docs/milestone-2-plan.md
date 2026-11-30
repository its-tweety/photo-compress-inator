# Piano Operativo — Milestone 2: Miniature, Inspector, Album, Regole Auto e Revisione

Questo documento è una guida autosufficiente per l'implementazione della **Milestone 2** di **Photo-Compress-Inator** sul branch `milestone/2-ui-album-review` (staccato da `main`).

> **Vincolo di perimetro:** questa milestone introduce miniature fluide on-demand (`PHCachingImageManager`), il pannello `InspectorView` con risoluzione album on-demand (`AlbumResolver`), la selezione manuale persistente tra categorie, il pannello *Selezione automatica* (per tipo di media e dimensione minima in MB) e la schermata obbligatoria di revisione pre-esecuzione (`ReviewSheetView`). **Non** implementa ancora download originali da iCloud, motori di compressione o commit/eliminazione su libreria Foto (previsti nelle Milestone 3–5).

---

## 1. Stato di Partenza (Fine Milestone 1 su `main`)

Baseline verificata sul branch `main` (commit `77c366f`):
- **Target / Scheme:** `Photo-Compress-Inator` (`MACOSX_DEPLOYMENT_TARGET = 15.8`, `SWIFT_VERSION = 6.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`, `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`, `ENABLE_APP_SANDBOX = NO`, Buildable Folders `PBXFileSystemSynchronizedRootGroup`).
- **Moduli esistenti e contratti stabili:**
  - `Models/MediaCategory.swift` (`MediaCategory`, `CategorySummary`)
  - `Models/ScannedAsset.swift` (`ScannedAsset` — contiene già `id`, `filename`, `category`, `creationDate`, `pixelWidth`, `pixelHeight`, `duration`, `estimatedFileSize`, `isSizeEstimated`, `isLocallyAvailable`, `isEdited`, `isSlowMo`, `isFavorite`, `isExcludedInV1`)
  - `Models/LibraryAuthorizationState.swift`
  - `Services/LibraryScanner.swift` (`LibraryScanning`, `actor LibraryScanner` — **non va modificato**: la scansione resta 100% priva di miniature e di query sugli album)
  - `ViewModels/LibraryViewModel.swift` (`@Observable @MainActor`)
  - `Views/ContentView.swift`, `Views/MediaBrowserView.swift`, `Views/PermissionPromptView.swift`

---

## 2. Elenco Esatto dei File da Creare o Modificare

Tutti i sorgenti risiedono sotto `Photo-Compress-Inator/Photo-Compress-Inator/` (Buildable Folder: **nessuna modifica manuale a `project.pbxproj`**).

```text
Photo-Compress-Inator/Photo-Compress-Inator/
├── App/
│   ├── Photo_Compress_InatorApp.swift         [MODIFICATO: dimensioni finestra + AppSettings]
│   └── AppSettings.swift                      [NUOVO: persistenza CompressionProfile & AutoSelectionRule]
├── Models/
│   ├── MediaCategory.swift                    [INVARIATO]
│   ├── ScannedAsset.swift                     [INVARIATO]
│   ├── LibraryAuthorizationState.swift        [INVARIATO]
│   ├── ResolvedAlbum.swift                    [NUOVO]
│   ├── CompressionProfile.swift               [NUOVO]
│   ├── AutoSelectionRule.swift                [NUOVO]
│   └── ReviewSession.swift                    [NUOVO]
├── Services/
│   ├── LibraryScanner.swift                   [INVARIATO]
│   ├── ThumbnailService.swift                 [NUOVO: actor + PHCachingImageManager + cache CGImage]
│   └── AlbumResolver.swift                    [NUOVO: actor on-demand]
├── ViewModels/
│   └── LibraryViewModel.swift                 [MODIFICATO: indice O(1), spunte persistenti, Inspector, Auto-Regole, ReviewSession]
└── Views/
    ├── ContentView.swift                      [MODIFICATO: sidebar 3 categorie + Auto-Regole, .inspector, .sheet ReviewSheetView]
    ├── MediaBrowserView.swift                 [MODIFICATO: colonna spunta, miniatura on-demand, toolbar selezione + Inspector]
    ├── PermissionPromptView.swift             [INVARIATO]
    ├── AssetThumbnailView.swift               [NUOVO: componente riusabile per tabella, Inspector e ReviewSheet]
    ├── InspectorView.swift                    [NUOVO: anteprima, dettagli, stato v1, album on-demand]
    ├── AutoSelectionView.swift                [NUOVO: criteri per tipo media + MB minimi, anteprima candidati, CTA revisione]
    └── ReviewSheetView.swift                  [NUOVO: revisione obbligatoria pre-esecuzione con profilo modificabile e checkbox]
```

---

## 3. Contratti e Tipi Swift 6 (Strict Concurrency & Data-Race Safety)

### Regole Concurrency critiche per Milestone 2
1. **Import espliciti obbligatori (`MemberImportVisibility = YES`):** importare esplicitamente `Foundation`, `CoreGraphics`, `os`, `Photos`, `AppKit`, `SwiftUI`, `Observation` in ciascun file dove usati.
2. **`CGImage` invece di `NSImage` oltre i confini di actor:** in Swift 6 su macOS, `NSImage` **non** è `Sendable`, mentre `CGImage` **è `Sendable`**. `actor ThumbnailService` deve estrarre il `CGImage` internamente e restituire `CGImage?` al `@MainActor`, che lo renderizza direttamente in SwiftUI con `Image(decorative: cgImage, scale: 1.0)`.
3. **Nessun oggetto PhotoKit oltre i confini di isolamento:** `PHAsset`, `PHAssetCollection` e `PHCachingImageManager` restano confinati dentro `actor ThumbnailService` e `actor AlbumResolver`.
4. **Zero continuation leak e zero double-resume in PhotoKit:** `PHImageManager.requestImage` può invocare `resultHandler` più volte o comportarsi in modo anomalo su cancellazione; proteggere la `CheckedContinuation` con `OSAllocatedUnfairLock` (da `import os`) come dettagliato nella Sezione 4.1.

---

### 3.1 `Models/ResolvedAlbum.swift`

```swift
import Foundation

struct ResolvedAlbum: Identifiable, Hashable, Sendable {
    /// `PHAssetCollection.localIdentifier` (riutilizzato da `LibraryCommitter` in Milestone 3).
    let id: String
    let title: String
    /// `true` se `collection.canPerform(.addContent)` — album utente modificabile in cui reinserire il nuovo asset.
    let isEditable: Bool
    /// `true` se `collection.assetCollectionSubtype == .albumCloudShared`.
    let isSharedAlbum: Bool
}
```

---

### 3.2 `Models/CompressionProfile.swift`

```swift
import Foundation

enum CompressionPreset: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case conservative
    case aggressive
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .conservative: "Conservativo"
        case .aggressive: "Aggressivo"
        case .custom: "Personalizzato"
        }
    }
}

enum LivePhotoCompressionMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case keepLive
    case convertToStaticPhoto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepLive: "Mantieni Live Photo"
        case .convertToStaticPhoto: "Converti in foto statica HEIC"
        }
    }
}

enum VideoCompressionCodec: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case hevc
    case h264

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hevc: "HEVC (H.265)"
        case .h264: "H.264 (fallback)"
        }
    }
}

enum VideoMaxResolution: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case original
    case p1080

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Originale"
        case .p1080: "Max 1080p"
        }
    }
}

struct CompressionProfile: Equatable, Hashable, Codable, Sendable {
    var preset: CompressionPreset
    /// Qualità HEIC tra 0.50 e 0.95 (Conservativo: 0.85, Aggressivo: 0.70).
    var photoQuality: Double
    /// Lato lungo massimo in pixel (`nil` = risoluzione originale; Aggressivo: `2560`).
    var photoMaxLongEdge: Int?
    var livePhotoMode: LivePhotoCompressionMode
    var videoCodec: VideoCompressionCodec
    var videoMaxResolution: VideoMaxResolution
    /// Soglia minima percentuale anti-gonfiamento (default 10%).
    var minimumSavingsPercent: Double

    static let conservative = CompressionProfile(
        preset: .conservative,
        photoQuality: 0.85,
        photoMaxLongEdge: nil,
        livePhotoMode: .keepLive,
        videoCodec: .hevc,
        videoMaxResolution: .original,
        minimumSavingsPercent: 10.0
    )

    static let aggressive = CompressionProfile(
        preset: .aggressive,
        photoQuality: 0.70,
        photoMaxLongEdge: 2560,
        livePhotoMode: .convertToStaticPhoto,
        videoCodec: .hevc,
        videoMaxResolution: .p1080,
        minimumSavingsPercent: 10.0
    )

    /// Descrizione compatta del trattamento applicato nella `ReviewSheetView`.
    func actionSummary(for category: MediaCategory) -> String {
        let qualityPct = Int((photoQuality * 100).rounded())
        let photoRes = photoMaxLongEdge.map { "max \($0)px" } ?? "originale"

        switch category {
        case .photos:
            return "HEIC \(qualityPct)% · \(photoRes)"
        case .livePhotos:
            switch livePhotoMode {
            case .keepLive:
                return "Mantieni Live · HEIC \(qualityPct)% + \(videoCodec == .hevc ? "HEVC" : "H.264")"
            case .convertToStaticPhoto:
                return "Converti in HEIC statico \(qualityPct)% · \(photoRes)"
            }
        case .videos:
            let codecLabel = videoCodec == .hevc ? "HEVC" : "H.264"
            return "\(codecLabel) · \(videoMaxResolution.title)"
        }
    }

    mutating func applyPreset(_ newPreset: CompressionPreset) {
        let currentSavings = minimumSavingsPercent
        switch newPreset {
        case .conservative:
            self = .conservative
            self.minimumSavingsPercent = currentSavings
        case .aggressive:
            self = .aggressive
            self.minimumSavingsPercent = currentSavings
        case .custom:
            self.preset = .custom
        }
    }
}
```

---

### 3.3 `Models/AutoSelectionRule.swift`

```swift
import Foundation

struct AutoSelectionRule: Equatable, Hashable, Codable, Sendable {
    var includePhotos: Bool = true
    /// Soglia minima in MB decimali (1 MB = 1_000_000 byte, coerente con ByteCountFormatter .file).
    var minPhotoSizeMB: Double = 5.0

    var includeLivePhotos: Bool = true
    var minLivePhotoSizeMB: Double = 10.0

    var includeVideos: Bool = true
    var minVideoSizeMB: Double = 50.0

    static let defaultRule = AutoSelectionRule()

    var hasAnyCategoryEnabled: Bool {
        includePhotos || includeLivePhotos || includeVideos
    }

    func isEnabled(for category: MediaCategory) -> Bool {
        switch category {
        case .photos: includePhotos
        case .livePhotos: includeLivePhotos
        case .videos: includeVideos
        }
    }

    func minSizeMB(for category: MediaCategory) -> Double {
        switch category {
        case .photos: minPhotoSizeMB
        case .livePhotos: minLivePhotoSizeMB
        case .videos: minVideoSizeMB
        }
    }

    func minBytes(for category: MediaCategory) -> Int64 {
        Int64((max(0, minSizeMB(for: category)) * 1_000_000).rounded())
    }

    /// Verifica se un asset rientra nei criteri automatici.
    /// Invariante v1: gli asset esclusi (`isEdited || isSlowMo`) non vengono MAI selezionati.
    func matches(_ asset: ScannedAsset) -> Bool {
        guard !asset.isExcludedInV1 else { return false }
        guard isEnabled(for: asset.category) else { return false }
        return asset.estimatedFileSize >= minBytes(for: asset.category)
    }
}
```

> **Nota sulle unità di misura:** macOS Finder e `ByteCountFormatter(countStyle: .file)` usano MB decimali (`1 MB = 1_000_000` byte). Usare la stessa convenzione in `minBytes(for:)` garantisce coerenza perfetta tra il peso letto nella tabella e il filtro in MB.

---

### 3.4 `Models/ReviewSession.swift`

```swift
import Foundation

enum ReviewSource: Equatable, Sendable {
    case manual
    case automatic(AutoSelectionRule)

    var title: String {
        switch self {
        case .manual: "Selezione manuale"
        case .automatic: "Selezione automatica"
        }
    }
}

struct ReviewSession: Identifiable, Sendable {
    let id: UUID
    let source: ReviewSource
    /// Solo asset idonei (`!isExcludedInV1`), ordinati per dimensione decrescente.
    let candidates: [ScannedAsset]

    init(id: UUID = UUID(), source: ReviewSource, candidates: [ScannedAsset]) {
        self.id = id
        self.source = source
        self.candidates = candidates
            .filter { !$0.isExcludedInV1 }
            .sorted { $0.estimatedFileSize > $1.estimatedFileSize }
    }
}
```

---

### 3.5 `App/AppSettings.swift`

```swift
import Foundation
import Observation

@Observable
@MainActor
final class AppSettings {
    private enum StorageKey {
        static let compressionProfile = "PhotoCompressInator.compressionProfile.v1"
        static let autoSelectionRule = "PhotoCompressInator.autoSelectionRule.v1"
    }

    private let defaults: UserDefaults

    var compressionProfile: CompressionProfile {
        didSet { save(compressionProfile, forKey: StorageKey.compressionProfile) }
    }

    var autoSelectionRule: AutoSelectionRule {
        didSet { save(autoSelectionRule, forKey: StorageKey.autoSelectionRule) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.compressionProfile = Self.load(CompressionProfile.self, forKey: StorageKey.compressionProfile, from: defaults) ?? .conservative
        self.autoSelectionRule = Self.load(AutoSelectionRule.self, forKey: StorageKey.autoSelectionRule, from: defaults) ?? .defaultRule
    }

    func resetToDefaults() {
        compressionProfile = .conservative
        autoSelectionRule = .defaultRule
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
```

---

### 3.6 `Services/ThumbnailService.swift`

```swift
import AppKit
import CoreGraphics
import Foundation
import os
import Photos

enum ThumbnailQuality: Hashable, Sendable {
    /// Miniature compatte per righe di tabella e lista revisione (es. 80×80 px, .fastFormat).
    case tableRow
    /// Anteprima più nitida per il pannello Inspector (es. 600×600 px, .highQualityFormat).
    case inspectorPreview

    var pixelSize: CGSize {
        switch self {
        case .tableRow: CGSize(width: 80, height: 80)
        case .inspectorPreview: CGSize(width: 600, height: 600)
        }
    }
}

protocol ThumbnailProviding: Sendable {
    func thumbnail(for assetID: String, quality: ThumbnailQuality) async -> CGImage?
    func preheat(assetIDs: [String], quality: ThumbnailQuality) async
    func stopPreheating(assetIDs: [String], quality: ThumbnailQuality) async
    func resetCache() async
}

actor ThumbnailService: ThumbnailProviding { ... }
```

---

### 3.7 `Services/AlbumResolver.swift`

```swift
import Foundation
import Photos

protocol AlbumResolving: Sendable {
    func resolveAlbums(forAssetID assetID: String) async -> [ResolvedAlbum]
}

actor AlbumResolver: AlbumResolving {
    func resolveAlbums(forAssetID assetID: String) async -> [ResolvedAlbum] { ... }
}
```

---

### 3.8 Estensioni a `ViewModels/LibraryViewModel.swift`

Aggiungere a `LibraryViewModel` (mantenendo retrocompatibili tutti gli stati e metodi di Milestone 1):

```swift
enum SidebarDestination: Hashable, Sendable {
    case category(MediaCategory)
    case autoSelection
}
```

Nuove proprietà e metodi principali su `LibraryViewModel`:
- **Navigazione:**
  - `var sidebarSelection: SidebarDestination? = .category(.photos)` (sincronizzato con `selectedCategory` per compatibilità pulita: quando `sidebarSelection == .category(cat)` aggiorna `displayedAssets`).
- **Indice O(1) e selezione riga (Inspector):**
  - `private var assetsByID: [ScannedAsset.ID: ScannedAsset] = [:]` (popolato in `appendBatch`, azzerato in `startScan`).
  - `selectedAssetIDs: Set<ScannedAsset.ID>` resta la selezione riga della `Table` (usata per pilotare `InspectorView`).
  - `var inspectedAsset: ScannedAsset?` — se `selectedAssetIDs.count == 1`, restituisce `assetsByID[id]`, altrimenti `nil`.
  - `var highlightedAssets: [ScannedAsset]` — elenco degli asset evidenziati in tabella (utile per riepilogo multi-selezione nell'Inspector).
- **Spunta persistente per compressione manuale (separata dall'evidenziazione riga!):**
  - `private(set) var checkedAssetIDs: Set<ScannedAsset.ID> = []` (persiste quando l'utente passa da *Foto* a *Live Photo* a *Video*!).
  - `func isChecked(_ id: ScannedAsset.ID) -> Bool`
  - `func toggleChecked(for asset: ScannedAsset)` — ignora silenziosamente se `asset.isExcludedInV1`.
  - `func setChecked(_ checked: Bool, for asset: ScannedAsset)` — ignora se `asset.isExcludedInV1`.
  - `func checkAllVisibleEligible()` — spunta tutti gli elementi idonei attualmente visibili in `displayedAssets`.
  - `func uncheckAllInCurrentCategory()` — rimuove le spunte della categoria attiva.
  - `func clearAllChecked()` — svuota tutte le spunte in tutte le categorie.
  - `var checkedAssets: [ScannedAsset]` — risolve tutti gli ID spuntati su tutte le 3 categorie, ordinati per `estimatedFileSize` decrescente.
  - `var checkedTotalBytes: Int64`
  - `func checkedCount(for category: MediaCategory) -> Int`
- **Valutazione Regole Automatiche:**
  - `struct AutoSelectionEvaluation: Sendable` con `candidates: [ScannedAsset]`, `countByCategory: [MediaCategory: Int]`, `bytesByCategory: [MediaCategory: Int64]`, `totalBytes: Int64`, `skippedExcludedCount: Int` (quanti asset avrebbero superato la soglia MB ma sono stati esclusi perché Modificati o Slo-Mo!).
  - `func evaluateAutoSelection(rule: AutoSelectionRule) -> AutoSelectionEvaluation`
- **Sessione di Revisione e Conferma (ponte verso Milestone 3):**
  - `var activeReviewSession: ReviewSession?`
  - `var lastConfirmedReviewNotice: String?` (messaggio informativo non distruttivo mostrato dopo la conferma in Milestone 2; in Milestone 3 verrà sostituito dal passaggio a `CompressionQueueViewModel`).
  - `func openManualReview()` — crea `ReviewSession(source: .manual, candidates: checkedAssets)` se non vuoto.
  - `func openAutoReview(rule: AutoSelectionRule)` — crea `ReviewSession(source: .automatic(rule), candidates: evaluateAutoSelection(rule: rule).candidates)` se non vuoto.
  - `func handleReviewConfirmed(assets: [ScannedAsset], profile: CompressionProfile)` — chiude lo sheet e valorizza `lastConfirmedReviewNotice` senza eseguire alcun download né modifica.

---

## 4. Dettagli Tecnici PhotoKit (Zero Download iCloud)

### 4.1 Miniature Fluide On-Demand (`ThumbnailService` + `PHCachingImageManager`)
1. **Zero traffico iCloud garantito:**
   - Impostare sempre `options.isNetworkAccessAllowed = false`.
   - `options.isSynchronous = false`.
   - Per `.tableRow`: `options.deliveryMode = .fastFormat`, `options.resizeMode = .fast`, `contentMode = .aspectFill`.
   - Per `.inspectorPreview`: `options.deliveryMode = .highQualityFormat`, `options.resizeMode = .fast`, `contentMode = .aspectFit`.
   - Se una miniatura non è presente nella cache locale di Apple Foto, restituire `nil` e mostrare il placeholder SF Symbol della categoria (`photo`, `livephoto`, `video`) senza scaricare mai da iCloud.
2. **Cache memoria limitata (Intel Mac friendly):**
   - Chiave cache: `struct CacheKey: Hashable { let assetID: String; let quality: ThumbnailQuality }`.
   - Dizionario LRU semplice (o due dizionari + coda chiavi) isolato dentro `actor ThumbnailService`:
     - Max `350` miniature `.tableRow` (80×80 RGBA ≈ 25 KB ciascuna → max ~9 MB RAM).
     - Max `24` anteprime `.inspectorPreview` (600×600 RGBA ≈ 1,4 MB ciascuna → max ~34 MB RAM).
   - `resetCache()` svuota entrambi i dizionari e chiama `imageManager.stopCachingImagesForAllAssets()` (invocato su `startScan()`).
3. **Preheating (`PHCachingImageManager`):**
   - `preheat(assetIDs:quality:)` risolve i `PHAsset` corrispondenti (in blocchi ridotti, es. max 40 ID) e chiama `imageManager.startCachingImages(for: assets, targetSize: quality.pixelSize, contentMode: ..., options: ...)`.
   - `stopPreheating(assetIDs:quality:)` chiama `imageManager.stopCachingImages(...)`.
4. **Pattern sicuro `withTaskCancellationHandler` + `OSAllocatedUnfairLock`:**
   ```swift
   private struct PendingRequestState: Sendable {
       var continuation: CheckedContinuation<CGImage?, Never>?
       var requestID: PHImageRequestID?
       var isFinished = false
   }
   ```
   - `onCancel` acquisisce il lock, imposta `isFinished = true`, estrae `(continuation, requestID)`, rilascia il lock, chiama `continuation?.resume(returning: nil)` e (se `requestID != nil`) lancia `Task { await self.cancelPhotoKitRequest(requestID) }`.
   - `resultHandler` cattura **solo** il lock (`Sendable`), estrae `CGImage?` sincrono da `NSImage`, verifica `!isDegraded` (o `isCancelled`), acquisisce il lock, estrae `continuation` se `!isFinished`, imposta `isFinished = true`, rilascia il lock e chiama `continuation?.resume(returning: cgImage)`.
   - Se `requestImage` restituisce `PHInvalidImageRequestID` o il task risulta già cancellato, chiude subito la continuation con `nil`.
   - Questo elimina al 100% sia i crash da double-resume sia i task appesi su cancellazione.

### 4.2 Risoluzione Album On-Demand (`AlbumResolver`)
- **MAI** chiamato da `LibraryScanner` né durante lo scrolling della tabella.
- Chiamato **solo** da `InspectorView` tramite `.task(id: asset.id)` (con cancellazione automatica quando l'utente cambia riga).
- Implementazione dentro `actor AlbumResolver`:
  1. `autoreleasepool { ... }`
  2. `guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return [] }`
  3. `let collections = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)`
  4. Ciclo `for index in 0..<collections.count`:
     - `let collection = collections.object(at: index)`
     - `let isEditable = collection.canPerform(.addContent)`
     - `let isShared = collection.assetCollectionSubtype == .albumCloudShared`
     - `let title = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)` (fallback `"Album senza nome"`)
     - Costruisce `ResolvedAlbum(id: collection.localIdentifier, title: ..., isEditable: isEditable, isSharedAlbum: isShared)`.
  5. Ordina prima gli album modificabili (`isEditable == true`), poi alfabeticamente per `title` (`localizedStandardCompare`).

---

## 5. Specifiche UI — Milestone 2

### 5.1 `App/Photo_Compress_InatorApp.swift`
- Aggiornare dimensione finestra per ospitare comodamente Sidebar + Tabella + Inspector:
  - `.frame(minWidth: 960, minHeight: 560)`
  - `.defaultSize(width: 1280, height: 740)`

### 5.2 `Views/ContentView.swift`
- Istanzia e possiede:
  - `@State private var settings = AppSettings()`
  - `@State private var viewModel = LibraryViewModel()`
  - `@State private var isInspectorPresented = true`
  - Istanza condivisa dei servizi (`private let thumbnailService = ThumbnailService()`, `private let albumResolver = AlbumResolver()`) passata alle viste figlie.
- **Sidebar (`List(selection: $viewModel.sidebarSelection)`):**
  - `Section("Libreria")`: le 3 categorie (`MediaCategory.allCases`) taggate come `SidebarDestination.category(category)`, con conteggio, spazio totale stimato, esclusi e piccolo pill blu se `viewModel.checkedCount(for: category) > 0`.
  - `Section("Strumenti")`: voce **"Selezione automatica"** (`wand.and.stars`, tag `SidebarDestination.autoSelection`).
  - Footer sidebar invariato con riepilogo totale libreria + progress bar scansione; aggiungere un riepilogo compatto delle spunte manuali se `checkedAssetIDs` non è vuoto (es. `"12 selezionati · 184 MB"` + pulsante rapido **"Rivedi…"**).
- **Detail:**
  - Switch su `viewModel.sidebarSelection`:
    - `.category(_)`: `MediaBrowserView(...)`
    - `.autoSelection`: `AutoSelectionView(...)`
- **Inspector nativo macOS 15 (`.inspector(isPresented: $isInspectorPresented)`):**
  - Applicato sul detail (visibile quando si naviga la libreria) con `.inspectorColumnWidth(min: 270, ideal: 310, max: 380)`.
  - Contiene `InspectorView(viewModel: viewModel, thumbnailService: thumbnailService, albumResolver: albumResolver)`.
- **Sheet revisione (`.sheet(item: $viewModel.activeReviewSession)`):**
  - Presenta `ReviewSheetView(...)` con dimensione comoda (`.frame(minWidth: 760, minHeight: 540)`).
- **Alert/Banner conferma Milestone 2:**
  - Quando `viewModel.lastConfirmedReviewNotice` è valorizzato, mostrare un alert o banner discreto che conferma l'esito della revisione (*"Pronto per la compressione — il motore sarà attivo dalla Milestone 3"*).

### 5.3 `Views/AssetThumbnailView.swift`
- Vista SwiftUI riutilizzabile:
  - Parametri: `assetID: String`, `category: MediaCategory`, `quality: ThumbnailQuality`, `thumbnailService: any ThumbnailProviding`, `contentMode: ContentMode`.
  - `@State private var image: CGImage?`
  - `@State private var isLoading = false`
  - Carica con `.task(id: assetID)` (cancella automaticamente il fetch PhotoKit quando la cella esce dallo schermo!).
  - Renderizza `Image(decorative: cgImage, scale: 1.0).resizable().aspectRatio(contentMode: contentMode)` oppure placeholder pulito (sfondo `.quaternary` + icona `category.systemImage`).

### 5.4 `Views/MediaBrowserView.swift`
- **Colonne della `Table`:**
  1. **Spunta** (intestazione `""`, width fissata `32 pt`): `Toggle` checkbox legato a `viewModel.isChecked(asset.id)` / `viewModel.setChecked(..., for: asset)`, disabilitato (`.disabled(asset.isExcludedInV1)`) con `.help("Escluso in v1")` sugli asset modificati o Slo-Mo.
  2. **Nome** (`value: \.filename`): `HStack(spacing: 8)` con `AssetThumbnailView(..., quality: .tableRow)` (`34×34 pt`, `clipShape(RoundedRectangle(cornerRadius: 5))`), filename troncato `.middle` e stella preferito.
  3. **Dimensione** (`value: \.estimatedFileSize`): invariata.
  4. **Data** (`value: \.sortableCreationDate`): invariata.
  5. **Dettagli** (`value: \.pixelWidth`): invariata.
  6. **Stato** (`value: \.statusSortRank`): invariata.
- **Preheating leggero:** opzionale `.onAppear` sulla cella / batch degli ID visibili per scaldare la cache `PHCachingImageManager` senza mai sovraccaricare `@MainActor`.
- **Toolbar aggiornata:**
  - Toggle *"Nascondi esclusi"*.
  - Menu compatto *"Selezione"* (`Seleziona idonei visibili`, `Deseleziona categoria`, `Azzera tutte le spunte`).
  - Pulsante primario **"Rivedi selezione (N)"** (`.buttonStyle(.borderedProminent)`, disabilitato se `viewModel.checkedAssetIDs.isEmpty`) → chiama `viewModel.openManualReview()`.
  - Pulsante *"Riscansiona"* / *"Annulla"*.
  - Pulsante toggle Inspector (`Image(systemName: "sidebar.trailing")`).

### 5.5 `Views/InspectorView.swift`
- **Stato vuoto (`selectedAssetIDs.isEmpty`):** `ContentUnavailableView("Nessuna selezione", systemImage: "sidebar.right", description: Text("Seleziona un elemento dalla tabella per visualizzare anteprima, dettagli e album."))`.
- **Selezione multipla (`selectedAssetIDs.count > 1`):** riepilogo numero elementi evidenziati, peso totale, quanti idonei / esclusi, e pulsante rapido *"Spunta idonei selezionati"* / *"Rimuovi spunta"*.
- **Singolo asset (`let asset = viewModel.inspectedAsset`):** `ScrollView` verticale con:
  1. **Anteprima:** `AssetThumbnailView(assetID: asset.id, category: asset.category, quality: .inspectorPreview, ...)` in box con aspect ratio pulito (`maxHeight: 220`, `RoundedRectangle(cornerRadius: 10)`). Se `!asset.isLocallyAvailable`, didascalia discreta *"Originale su iCloud (anteprima da cache locale)"*.
  2. **Intestazione & Azione spunta:** nome file selezionabile (`.textSelection(.enabled)`), badge stato (`Locale`/`iCloud`, `Modificato`, `Slo-Mo`), e controllo chiaro:
     - se `!asset.isExcludedInV1`: `Toggle("Includi nella compressione", isOn: ...)`
     - se `asset.isExcludedInV1`: box arancione/viola esplicativo del motivo di esclusione v1.
  3. **Dettagli tecnici:** griglia chiave-valore (`Categoria`, `Dimensione`, `Data di scatto`, `Risoluzione`, `Durata` se video, `Preferito`).
  4. **Album di appartenenza (on-demand):**
     - Caricati tramite `.task(id: asset.id)` chiamando `await albumResolver.resolveAlbums(forAssetID: asset.id)` (con `@State private var albums: [ResolvedAlbum] = []` e `@State private var isLoadingAlbums = false`).
     - Mostra spinner durante il caricamento, messaggio *"Nessun album utente"* se vuoto, oppure elenco con distinzione visiva tra:
       - Album modificabili (`isEditable == true`): icona `rectangle.stack` + badge *"Verrà preservato"*.
       - Album Condivisi / sola lettura (`isEditable == false`): icona `person.2` + badge *"Solo lettura"* + nota discreta.

### 5.6 `Views/AutoSelectionView.swift`
- `ScrollView` / `Form` pulito in stile macOS (`formStyle(.grouped)`):
  1. **Sezione Criteri per tipo di media:**
     - **Foto:** Toggle attiva/disattiva + campo numerico/stepper `Dimensione minima (MB)` (es. default `5 MB`, range `0.5 – 500 MB`).
     - **Live Photo:** Toggle attiva/disattiva + `Dimensione minima (MB)` (default `10 MB`).
     - **Video:** Toggle attiva/disattiva + `Dimensione minima (MB)` (default `50 MB`).
     - Pulsante *"Ripristina predefiniti"*.
  2. **Sezione Profilo di compressione predefinito:**
     - Picker `Conservativo` / `Aggressivo` / `Personalizzato` legato a `settings.compressionProfile`, con sintesi chiara delle impostazioni applicate ai 3 tipi di media (e controlli base modificabili).
  3. **Sezione Anteprima candidati (live):**
     - Conteggio e spazio attuale dei candidati trovati per Foto, Live Photo, Video e Totale.
     - Nota esplicita se `evaluation.skippedExcludedCount > 0`: *"X elementi sopra soglia sono stati automaticamente esclusi perché Modificati o Slo-Mo (regole v1)"*.
     - Se la scansione è ancora in corso: avviso discreto che i numeri si stanno aggiornando in tempo reale.
  4. **Barra azioni finale:**
     - Pulsante secondario *"Copia nei selezionati manuali"* (opzionale/comodo se l'utente vuole rifinirli in tabella).
     - Pulsante primario **"Rivedi candidati (N)"** (`.buttonStyle(.borderedProminent)`, disabilitato se `evaluation.candidates.isEmpty`) → apre `ReviewSheetView` via `viewModel.openAutoReview(rule: settings.autoSelectionRule)`.

### 5.7 `Views/ReviewSheetView.swift`
- **Header:**
  - Titolo *"Revisione pre-esecuzione"* + badge origine (`Selezione manuale` / `Selezione automatica`).
  - Riepilogo dinamico: `"\(selectedCount) di \(session.candidates.count) elementi selezionati · \(formattedSelectedBytes)"` con breakdown compatto per categoria (`Foto`, `Live Photo`, `Video`).
- **Configurazione profilo (collassabile o compatta in alto):**
  - Picker segmentato `Conservativo` | `Aggressivo` | `Personalizzato`.
  - Controlli modificabili (che passano automaticamente il preset a `.custom` se modificati manualmente):
    - Qualità foto HEIC (`50% – 95%`) e Toggle/Valore lato lungo max (`Originale` / `2560 px`).
    - Modalità Live Photo (`Mantieni Live Photo` / `Converti in foto statica HEIC`).
    - Codec video (`HEVC` / `H.264`) e risoluzione max (`Originale` / `Max 1080p`).
    - Soglia minima risparmio (`5% – 40%`, default `10%`).
- **Lista candidati scorrevole (`List`):**
  - Ogni riga contiene:
    - Checkbox per includere/escludere il singolo elemento (`@State private var includedIDs: Set<ScannedAsset.ID>`, inizializzato con tutti gli ID di `session.candidates`).
    - `AssetThumbnailView` (`38×38 pt`, `.tableRow`).
    - Nome file + categoria + badge `iCloud` se `!asset.isLocallyAvailable`.
    - Dimensione attuale (`monospacedDigit`).
    - Etichetta chiara del **profilo applicato** (`profile.actionSummary(for: asset.category)`).
  - Barra rapida sopra la lista: *"Seleziona tutti"*, *"Deseleziona tutti"*, conteggio elementi su iCloud che richiederanno download on-demand.
- **Footer:**
  - Pulsante **"Annulla"** (chiude lo sheet).
  - Pulsante primario **"Avvia compressione (\(selectedCount))"** (`.buttonStyle(.borderedProminent)`, disabilitato se `selectedCount == 0`) → chiama `onConfirm(selectedAssets, workingProfile)` e chiude lo sheet.

### 5.8 Fuori Perimetro Milestone 2 (NON implementare ora)
- ❌ `CloudDownloadManager`, creazione cartelle temporanee o chiamate a `PHAssetResourceManager` (Milestone 3)
- ❌ `ImageCompressor`, `VideoCompressor`, `LivePhotoCompressor` (Milestone 3–5)
- ❌ `LibraryCommitter`, `PHPhotoLibrary.shared().performChanges`, creazione/eliminazione asset (Milestone 3)
- ❌ `HardwareCapabilityService`, `VTCopyVideoEncoderList`, monitoraggio `thermalState` (Milestone 4)
- ❌ `CompressionJob`, `CompressionQueueViewModel`, `QueueProgressView` (Milestone 3)
- ❌ Qualsiasi `isNetworkAccessAllowed = true` su PhotoKit

---

## 6. Sequenza di Commit Atomici (Branch `milestone/2-ui-album-review`)

Staccare il branch `milestone/2-ui-album-review` da `main`. Ogni commit deve passare `xcodebuild` con exit code `0` e zero warning Swift 6:

1. `feat(models): aggiunge ResolvedAlbum, CompressionProfile, AutoSelectionRule, ReviewSession e AppSettings`
   - Crea `Models/ResolvedAlbum.swift`, `Models/CompressionProfile.swift`, `Models/AutoSelectionRule.swift`, `Models/ReviewSession.swift`, `App/AppSettings.swift`.
   - Verifica `xcodebuild`.

2. `feat(thumbnails): implementa ThumbnailService actor con PHCachingImageManager e cache CGImage`
   - Crea `Services/ThumbnailService.swift` (`isNetworkAccessAllowed = false`, cache LRU limitata, cancellazione sicura con `OSAllocatedUnfairLock`).
   - Verifica `xcodebuild`.

3. `feat(albums): implementa AlbumResolver actor on-demand per album utente e condivisi`
   - Crea `Services/AlbumResolver.swift`.
   - Verifica `xcodebuild`.

4. `feat(viewmodel): estende LibraryViewModel con spunte persistenti, regole auto e sessione revisione`
   - Aggiorna `ViewModels/LibraryViewModel.swift` (`SidebarDestination`, `assetsByID`, `checkedAssetIDs`, `evaluateAutoSelection`, `activeReviewSession`).
   - Verifica `xcodebuild`.

5. `feat(ui): aggiunge AssetThumbnailView, miniature on-demand e spunta manuale in MediaBrowserView`
   - Crea `Views/AssetThumbnailView.swift` e aggiorna `Views/MediaBrowserView.swift`.
   - Verifica `xcodebuild`.

6. `feat(ui): implementa InspectorView con anteprima e album on-demand`
   - Crea `Views/InspectorView.swift`.
   - Verifica `xcodebuild`.

7. `feat(ui): implementa AutoSelectionView, ReviewSheetView e integra NavigationSplitView in ContentView`
   - Crea `Views/AutoSelectionView.swift` e `Views/ReviewSheetView.swift`.
   - Aggiorna `Views/ContentView.swift` e `App/Photo_Compress_InatorApp.swift`.
   - Verifica finale pulita con `xcodebuild`.

---

## 7. Comando Esatto `xcodebuild` di Verifica (Intel `x86_64`)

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

---

## 8. Checklist di Verifica Manuale a Fine Milestone 2 (Libreria Foto di Test)

Prima di fare merge su `main`, verificare sulla **libreria Apple Foto di prova**:

- [ ] **Zero download iCloud con miniature e scrolling:** aprire **Monitoraggio Attività → Rete**, scorrere velocemente tutte e 3 le categorie (*Foto*, *Live Photo*, *Video*) e selezionare vari asset nell'Inspector; confermare che non avvenga alcun download di originali da iCloud.
- [ ] **Fluidità miniature e memoria:** lo scrolling della tabella resta fluido su Intel `x86_64` e la memoria non cresce indefinitamente cambiando categoria o riscansionando.
- [ ] **Inspector e Album on-demand:** selezionare una foto presente in 2–3 album utente e verificare che tutti gli album compaiano nell'Inspector come *"Verrà preservato"*; se presente un Album Condiviso read-only, verificare che compaia come *"Solo lettura"* senza errori.
- [ ] **Selezione manuale persistente tra categorie:** spuntare 2 foto, passare a *Video*, spuntare 1 video, tornare su *Foto*: le spunte precedenti sono conservate e *"Rivedi selezione (3)"* apre `ReviewSheetView` con tutti e 3 gli elementi.
- [ ] **Esclusioni v1 protette:** gli asset *Modificato (escluso)* e *Slo-Mo (escluso)* non sono spuntabili in tabella e non compaiono mai nei candidati della *Selezione automatica* né in `ReviewSheetView`, anche se superano la soglia MB.
- [ ] **Regole automatiche e persistenza:** impostare soglie MB per Foto/Live Photo/Video, verificare il conteggio live dei candidati, chiudere e riaprire l'app confermando che regole e profilo scelto restino salvati.
- [ ] **Revisione pre-esecuzione (`ReviewSheetView`):** verificare che si possano deselezionare singoli elementi, cambiare profilo (`Conservativo` / `Aggressivo` / `Personalizzato`) vedendo aggiornarsi la descrizione del trattamento per ciascuna riga, e che la conferma mostri solo il riepilogo Milestone 2 senza alterare alcun file nella libreria.
