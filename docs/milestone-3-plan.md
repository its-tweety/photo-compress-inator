# Piano Operativo — Milestone 3: Download On-Demand, Motore Foto e Commit Sicuro

Questo documento è una guida autosufficiente per l'implementazione della **Milestone 3** di **Photo-Compress-Inator** sul branch `milestone/3-photo-engine-commit` (staccato da `main`).

> **Vincolo di perimetro:** questa milestone implementa la pipeline completa end-to-end per le **Foto statiche** (`.photos`): download on-demand da iCloud con `defer` cleanup e pulizia directory temporanea all'avvio (`CloudDownloadManager`), compressione HEIC via `ImageIO` con preservazione EXIF/GPS/colore e controllo anti-gonfiamento (`ImageCompressor`), commit atomico con ripristino album multipli, verifica post-creazione e batch delete finale su conferma utente (`LibraryCommitter`), oltre alla coda concorrente (`CompressionQueueViewModel`) e alla vista di avanzamento (`QueueProgressView`). I motori Video e Live Photo restano fuori perimetro (Milestone 4 e 5) e vengono saltati in sicurezza senza toccare gli originali.

---

## 1. Stato di Partenza (Fine Milestone 2 su `main`)

Baseline verificata sul branch `main` (commit `be41f8b`):
- **Target / Scheme:** `Photo-Compress-Inator` (`MACOSX_DEPLOYMENT_TARGET = 15.8`, `SWIFT_VERSION = 6.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`, `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`, `ENABLE_APP_SANDBOX = NO`, Buildable Folders `PBXFileSystemSynchronizedRootGroup`).
- **Componenti esistenti da riutilizzare direttamente:**
  - `Models/CompressionProfile.swift` (`photoQuality`, `photoMaxLongEdge`, `minimumSavingsPercent` già definiti)
  - `Models/ResolvedAlbum.swift` (`id`, `title`, `isEditable`, `isSharedAlbum`)
  - `Services/AlbumResolver.swift` (`AlbumResolving`, `actor AlbumResolver`)
  - `Services/ThumbnailService.swift` (`ThumbnailProviding`, `actor ThumbnailService`)
  - `App/AppSettings.swift` (`@Observable @MainActor`)
  - `Views/ReviewSheetView.swift` (espone già `onConfirm: ([ScannedAsset], CompressionProfile) -> Void`)
  - `Views/ContentView.swift` (contiene già il punto di aggancio in `.sheet(item: $viewModel.activeReviewSession)`)

---

## 2. Elenco Esatto dei File da Creare o Modificare

Tutti i sorgenti risiedono sotto `Photo-Compress-Inator/Photo-Compress-Inator/` (Buildable Folder: **nessuna modifica manuale a `project.pbxproj`**).

```text
Photo-Compress-Inator/Photo-Compress-Inator/
├── App/
│   ├── Photo_Compress_InatorApp.swift         [INVARIATO]
│   └── AppSettings.swift                      [MODIFICATO: aggiunge photoConcurrency (1...4, default 2)]
├── Models/
│   └── CompressionJob.swift                   [NUOVO: CompressionJob, CompressionJobStatus, QueuePhase, BatchDeletionState, QueueLogEntry]
├── Services/
│   ├── CloudDownloadManager.swift             [NUOVO: actor download on-demand + temp dir + retry + cleanup]
│   ├── ImageCompressor.swift                  [NUOVO: struct Sendable ImageIO HEIC + metadati + anti-gonfiamento]
│   └── LibraryCommitter.swift                 [NUOVO: actor commit atomico + album multipli + verifica + batch delete]
├── ViewModels/
│   ├── LibraryViewModel.swift                 [MODIFICATO: aggiunge SidebarDestination.queue, rimuove alert placeholder M2]
│   └── CompressionQueueViewModel.swift        [NUOVO: @Observable @MainActor coda con concorrenza foto 1..4 e defer cleanup]
└── Views/
    ├── ContentView.swift                      [MODIFICATO: cleanup temp all'avvio, voce sidebar Coda, aggancio ReviewSheet -> Coda]
    ├── ReviewSheetView.swift                  [MODIFICATO: controllo concorrenza foto + avviso informativo su Video/Live Photo in M3]
    └── QueueProgressView.swift                [NUOVO: avanzamento, riepilogo MB risparmiati, log, batch delete finale]
```

---

## 3. Contratti e Tipi Swift 6 (Strict Concurrency & Data-Race Safety)

### Regole Concurrency critiche per Milestone 3
1. **Import espliciti obbligatori (`MemberImportVisibility = YES`):** importare esplicitamente `Foundation`, `CoreGraphics`, `ImageIO`, `UniformTypeIdentifiers`, `Photos`, `os`, `Observation`, `SwiftUI`, `AppKit` in ciascun file dove usati.
2. **Parallelismo reale su Intel `x86_64`:**
   - `ImageCompressor` **deve** essere una `struct` stateless `Sendable` (NON un singolo `actor` seriale!), così `withTaskGroup` può comprimere **fino a `photoConcurrency` (default 2) foto realmente in parallelo** sui core Intel.
   - `LibraryCommitter` invece **è un `actor`**: serializza in modo sicuro le chiamate `PHPhotoLibrary.shared().performChanges` evitando contese su `photolibraryd`.
3. **Zero cattura di oggetti PhotoKit dentro `performChanges` (`@Sendable`):**
   - `PHPhotoLibrary.shared().performChanges` accetta una closure `@Sendable () -> Void`.
   - Passare alla closure **solo** valori `Sendable` (`originalAssetID: String`, `compressedFileURL: URL`, `suggestedFilename: String`, `editableAlbumIDs: [String]`, `createdIDBox: OSAllocatedUnfairLock<String?>`).
   - Recuperare `PHAsset` e `PHAssetCollection` tramite `fetchAssets(withLocalIdentifiers:)` e `fetchAssetCollections(withLocalIdentifiers:)` **direttamente dentro la closure `performChanges`**.
4. **Cancellazione sicura in `CloudDownloadManager`:**
   - Proteggere `CheckedContinuation<Void, any Error>` e `PHAssetResourceDataRequestID` con `OSAllocatedUnfairLock` + `withTaskCancellationHandler` (stesso pattern di `ThumbnailService`) per garantire zero double-resume e zero continuation leak.

---

### 3.1 `App/AppSettings.swift` (estensione)
Aggiungere la proprietà persistita in `UserDefaults`:
- `var photoConcurrency: Int` (default `2`, clamped automaticamente in `1...4`, chiave `"PhotoCompressInator.photoConcurrency.v1"`).
- In `resetToDefaults()`: ripristinare anche `photoConcurrency = 2`.

---

### 3.2 `Models/CompressionJob.swift`

```swift
import Foundation

enum CompressionJobStatus: Equatable, Sendable {
    case queued
    case downloading(progress: Double)
    case compressing
    case committing
    case succeeded(
        newAssetID: String,
        originalBytes: Int64,
        compressedBytes: Int64,
        restoredAlbumCount: Int,
        readOnlySharedAlbums: [String]
    )
    case skippedAlreadyOptimized(
        originalBytes: Int64,
        candidateBytes: Int64,
        thresholdPercent: Double
    )
    case skippedUnsupported(reason: String)
    case failed(message: String)
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .queued, .downloading, .compressing, .committing:
            false
        case .succeeded, .skippedAlreadyOptimized, .skippedUnsupported, .failed, .cancelled:
            true
        }
    }
}

struct CompressionJob: Identifiable, Equatable, Sendable {
    let id: UUID
    let asset: ScannedAsset
    let profile: CompressionProfile
    var status: CompressionJobStatus
    var startedAt: Date?
    var finishedAt: Date?

    init(
        id: UUID = UUID(),
        asset: ScannedAsset,
        profile: CompressionProfile,
        status: CompressionJobStatus = .queued
    ) {
        self.id = id
        self.asset = asset
        self.profile = profile
        self.status = status
    }
}

enum QueuePhase: Equatable, Sendable {
    case idle
    case running
    case completed
    case cancelled
}

enum BatchDeletionState: Equatable, Sendable {
    case idle
    case deleting
    case deleted(count: Int)
    case userCancelled
    case failed(message: String)
}

enum QueueLogLevel: String, Sendable {
    case info
    case success
    case warning
    case error
}

struct QueueLogEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let level: QueueLogLevel
    let message: String

    init(id: UUID = UUID(), timestamp: Date = Date(), level: QueueLogLevel, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}
```

---

### 3.3 `Services/CloudDownloadManager.swift`

```swift
import Foundation
import os
import Photos

struct DownloadedPhotoResource: Sendable {
    let fileURL: URL
    let originalFilename: String
    let fileSizeBytes: Int64
}

enum CloudDownloadError: LocalizedError, Sendable {
    case assetNotFound(assetID: String)
    case primaryResourceNotFound(assetID: String)
    case temporaryDirectoryUnavailable
    case downloadFailed(underlyingDescription: String)

    var errorDescription: String? { ... }
}

protocol CloudDownloading: Sendable {
    func cleanupAllTemporaryFiles() async
    func makeJobTemporaryDirectory(jobID: UUID) async throws -> URL
    func removeTemporaryDirectory(_ url: URL) async
    func downloadPrimaryPhoto(
        forAssetID assetID: String,
        into directoryURL: URL,
        maxRetries: Int,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedPhotoResource
}

actor CloudDownloadManager: CloudDownloading {
    static let rootTempFolderName = "PhotoCompressInatorTemp"
    ...
}
```

---

### 3.4 `Services/ImageCompressor.swift`

```swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageCompressionOutcome: Sendable {
    case compressed(outputURL: URL, originalBytes: Int64, compressedBytes: Int64)
    case skippedBelowThreshold(originalBytes: Int64, candidateBytes: Int64, thresholdPercent: Double)
}

enum ImageCompressionError: LocalizedError, Sendable {
    case unableToOpenSource
    case unableToCreateDestination
    case finalizationFailed
    case invalidOutputFile

    var errorDescription: String? { ... }
}

protocol ImageCompressing: Sendable {
    func compressPhoto(
        sourceURL: URL,
        originalBytes: Int64,
        outputDirectory: URL,
        baseFilename: String,
        profile: CompressionProfile
    ) async throws -> ImageCompressionOutcome
}

struct ImageCompressor: ImageCompressing, Sendable { ... }
```

---

### 3.5 `Services/LibraryCommitter.swift`

```swift
import Foundation
import os
import Photos

struct PhotoCommitResult: Sendable {
    let newAssetID: String
    let restoredAlbumCount: Int
    let readOnlySharedAlbums: [String]
}

enum LibraryCommitError: LocalizedError, Sendable {
    case originalAssetNotFound(assetID: String)
    case missingCreatedAssetPlaceholder
    case postCreationVerificationFailed(expectedAssetID: String)
    case userCancelledDeletion
    case photoLibraryError(String)

    var errorDescription: String? { ... }
}

protocol LibraryCommitting: Sendable {
    func commitCompressedPhoto(
        compressedFileURL: URL,
        suggestedFilename: String,
        originalAssetID: String
    ) async throws -> PhotoCommitResult

    func batchDeleteOriginals(assetIDs: [String]) async throws -> Int
}

actor LibraryCommitter: LibraryCommitting {
    private let albumResolver: any AlbumResolving

    init(albumResolver: any AlbumResolving = AlbumResolver()) {
        self.albumResolver = albumResolver
    }
    ...
}
```

---

### 3.6 `ViewModels/CompressionQueueViewModel.swift`

```swift
import Foundation
import Observation

@Observable
@MainActor
final class CompressionQueueViewModel {
    // MARK: - Dipendenze
    private let downloadManager: any CloudDownloading
    private let imageCompressor: any ImageCompressing
    private let committer: any LibraryCommitting
    private var queueTask: Task<Void, Never>?

    // MARK: - Stato osservabile
    private(set) var jobs: [CompressionJob] = []
    private(set) var phase: QueuePhase = .idle
    private(set) var logs: [QueueLogEntry] = []
    private(set) var pendingDeletionIDs: [String] = []
    private(set) var deletionState: BatchDeletionState = .idle
    private(set) var activeProfile: CompressionProfile?

    // MARK: - Metriche calcolate
    var isRunning: Bool { phase == .running }
    var totalCount: Int { jobs.count }
    var completedCount: Int { ... }
    var succeededCount: Int { ... }
    var skippedCount: Int { ... }
    var failedCount: Int { ... }
    var totalOriginalBytesSucceeded: Int64 { ... }
    var totalCompressedBytesSucceeded: Int64 { ... }
    var totalSavedBytes: Int64 { max(0, totalOriginalBytesSucceeded - totalCompressedBytesSucceeded) }
    var overallProgress: Double { ... }
    var canDeletePendingOriginals: Bool { !isRunning && !pendingDeletionIDs.isEmpty && deletionState != .deleting }

    // MARK: - Azioni
    init(
        downloadManager: any CloudDownloading = CloudDownloadManager(),
        imageCompressor: any ImageCompressing = ImageCompressor(),
        committer: any LibraryCommitting = LibraryCommitter()
    ) { ... }

    func cleanupTempOnLaunch() async { ... }
    func startQueue(assets: [ScannedAsset], profile: CompressionProfile, photoConcurrency: Int) { ... }
    func cancelQueue() { ... }
    func executeBatchDeleteOriginals() async -> Bool { ... }
    func clearFinishedQueue() { ... }
}
```

---

## 4. Specifiche Tecniche Dettagliate dei Servizi

### 4.1 Gestione Disco On-Demand e Download iCloud (`CloudDownloadManager`)
1. **Cartella temporanea dedicata:**
   - `FileManager.default.temporaryDirectory.appendingPathComponent("PhotoCompressInatorTemp", isDirectory: true)`.
   - `cleanupAllTemporaryFiles()` viene chiamato **all'avvio dell'app** (`ContentView` `.task`) e rimuove ricorsivamente la cartella `PhotoCompressInatorTemp/` se presente (senza errori se non esiste).
2. **Isolamento per singolo job (`defer` garantito):**
   - Ogni job crea la propria sottocartella `PhotoCompressInatorTemp/<jobID>/` tramite `makeJobTemporaryDirectory(jobID:)`.
   - Sia il file scaricato (`source/...`) sia il file compresso (`output/...`) vivono dentro quella cartella.
   - Nel runner del singolo job in `CompressionQueueViewModel`:
     ```swift
     let jobTempDir = try await downloadManager.makeJobTemporaryDirectory(jobID: jobID)
     defer {
         Task.detached(priority: .utility) {
             await downloadManager.removeTemporaryDirectory(jobTempDir)
         }
     }
     ```
     (Oppure, ancora più deterministico e sincrono prima di lasciare lo scope del job: invocare `await downloadManager.removeTemporaryDirectory(jobTempDir)` nel blocco di cleanup garantito subito dopo il `do/catch` — in Swift 6 `defer` non supporta `await`, quindi usare una funzione helper o `FileManager.default.removeItem(at: jobTempDir)` dentro `defer` sincrono! **ATTENZIONE SWIFT:** `defer { try? FileManager.default.removeItem(at: jobTempDir) }` è sincrono, deterministico, garantito anche su `throw` o `CancellationError`, e gira sul thread worker in background — mai su `@MainActor`!)
3. **Download risorsa primaria Foto:**
   - Recupera `PHAsset` via `PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject`.
   - Recupera `PHAssetResource.assetResources(for: asset)` e seleziona la risorsa `.photo`.
   - **Doppio controllo di sicurezza v1:** se tra scansione e compressione l'asset fosse stato modificato (`.adjustmentData`, `.fullSizePhoto`, `.fullSizeVideo`), rifiutare la compressione con errore/skip sicuro senza toccare l'originale!
   - Configura `PHAssetResourceRequestOptions`:
     - `options.isNetworkAccessAllowed = true`
     - `options.progressHandler = { progress in progressHandler(min(1.0, max(0.0, progress))) }`
   - Chiama `PHAssetResourceManager.default().writeData(for: resource, toFile: destinationURL, options: options, completionHandler: ...)`.
   - Rimuove sempre un eventuale `destinationURL` preesistente prima di ogni tentativo (perché `writeData` fallisce se il file esiste già).
4. **Retry su errori transienti iCloud/rete (max 2 retry):**
   - Se `writeData` fallisce e `attempt < maxRetries`:
     - Non fare retry su `CancellationError` o su spazio disco esaurito (`CocoaError.fileWriteOutOfSpace` / POSIX `ENOSPC`).
     - Elimina l'eventuale file parziale.
     - Attendi backoff (`1.5s`, poi `3.0s`) via `try await Task.sleep(for: .seconds(...))` (cooperativo con `Task.isCancelled`).
     - Riprova il download.
   - Al termine riuscito, leggi `fileSize` reale su disco con `destinationURL.resourceValues(forKeys: [.fileSizeKey]).fileSize` e restituisci `DownloadedPhotoResource`.

---

### 4.2 Compressione Foto (`ImageCompressor` — ImageIO HEIC)
1. **Esecuzione fuori `@MainActor`:**
   - `compressPhoto(...)` esegue il lavoro sincrono di `ImageIO` in `await Task.detached(priority: .utility) { autoreleasepool { ... } }.value`, così 2 task in parallelo usano 2 core CPU senza bloccare la UI e liberando subito i buffer `CGImage` tramite `autoreleasepool`.
2. **Nome file output HEIC:**
   - Deriva dal `baseFilename` sostituendo l'estensione con `.heic` (es. `IMG_1234.JPG` → `IMG_1234.heic`).
3. **Lettura dimensioni e metadati sorgente:**
   - `guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else { throw .unableToOpenSource }`
   - Leggi proprietà indice 0: `CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]`.
   - Determina `pixelWidth` e `pixelHeight` reali (`kCGImagePropertyPixelWidth`, `kCGImagePropertyPixelHeight`).
   - Calcola se serve ridimensionamento: `let needsResize = (profile.photoMaxLongEdge != nil) && (max(pixelWidth, pixelHeight) > profile.photoMaxLongEdge!)`.
4. **Scrittura HEIC preservando EXIF, GPS, profilo colore e orientamento:**
   - Crea `CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.heic.identifier as CFString, 1, nil)`.
   - **Percorso primario (`CGImageDestinationAddImageFromSource`):**
     - Costruisci dizionario `options: [CFString: Any]`:
       - `kCGImageDestinationLossyCompressionQuality: profile.photoQuality`
       - `kCGImageDestinationOptimizeColorForSharing: false` (mantiene Display P3 / profilo colore originale)
       - Se `needsResize`, imposta `kCGImageDestinationImageMaxPixelSize: maxLongEdge`.
     - **Non** sovrascrivere manualmente `kCGImagePropertyPixelWidth`, `kCGImagePropertyPixelHeight` o `kCGImagePropertyOrientation` con i vecchi valori: `CGImageDestinationAddImageFromSource` trasferisce automaticamente EXIF, GPS, TIFF, IPTC, profilo colore e aggiorna coerentemente dimensioni e orientamento!
     - Chiama `CGImageDestinationFinalize(destination)`.
   - **Percorso fallback (se `AddImageFromSource` + `Finalize` fallisce su un formato particolare es. RAW/TIFF):**
     - Decodifica con `CGImageSourceCreateThumbnailAtIndex` (se `needsResize`, con `kCGImageSourceCreateThumbnailFromImageAlways: true`, `kCGImageSourceThumbnailMaxPixelSize: maxLongEdge`, `kCGImageSourceCreateThumbnailWithTransform: true`) oppure `CGImageSourceCreateImageAtIndex`.
     - Copia i metadati sorgente ripulendo l'orientamento se già applicato (`kCGImagePropertyOrientation = 1` e rimozione `kCGImagePropertyTIFFOrientation` dal sotto-dizionario TIFF), e scrivi con `CGImageDestinationAddImage(destination, cgImage, mergedOptions)`.
5. **Controllo anti-gonfiamento (su byte reali su disco):**
   - Leggi `compressedBytes` reali del file `outputURL` via `resourceValues(forKeys: [.fileSizeKey])`.
   - Verifica `compressedBytes > 0`.
   - Calcola risparmio reale:
     ```swift
     guard originalBytes > 0 else { ... }
     let savedBytes = originalBytes - compressedBytes
     let savingsPercent = (Double(savedBytes) / Double(originalBytes)) * 100.0
     if savedBytes <= 0 || savingsPercent < profile.minimumSavingsPercent {
         try? FileManager.default.removeItem(at: outputURL)
         return .skippedBelowThreshold(
             originalBytes: originalBytes,
             candidateBytes: compressedBytes,
             thresholdPercent: profile.minimumSavingsPercent
         )
     }
     ```
   - Solo se il risparmio raggiunge almeno `profile.minimumSavingsPercent` (default `10%`), restituisce `.compressed(outputURL: outputURL, originalBytes: originalBytes, compressedBytes: compressedBytes)`.

---

### 4.3 Commit Atomico, Album Multipli, Verifica e Batch Delete (`LibraryCommitter`)
1. **Risoluzione album prima del commit:**
   - Chiama `let resolvedAlbums = await albumResolver.resolveAlbums(forAssetID: originalAssetID)`.
   - Separa:
     - `let editableAlbumIDs = resolvedAlbums.filter(\.isEditable).map(\.id)`
     - `let readOnlySharedAlbums = resolvedAlbums.filter { !$0.isEditable }.map(\.title)`
   - Gli Album Condivisi read-only **non causano mai errore**: vengono restituiti nel `PhotoCommitResult` e registrati nel log della coda.
2. **Commit atomico (`performChanges`):**
   - Verifica `FileManager.default.fileExists(atPath: compressedFileURL.path)`.
   - Crea `let createdIDBox = OSAllocatedUnfairLock<String?>(initialState: nil)` e `let restoredCountBox = OSAllocatedUnfairLock<Int>(initialState: 0)`.
   - Esegue un singolo `try await PHPhotoLibrary.shared().performChanges { ... }`:
     - `guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [originalAssetID], options: nil).firstObject else { return }`
     - `let request = PHAssetCreationRequest.forAsset()`
     - `let resourceOptions = PHAssetResourceCreationOptions()`
     - `resourceOptions.originalFilename = suggestedFilename`
     - `resourceOptions.shouldMoveFile = false`
     - `request.addResource(with: .photo, fileURL: compressedFileURL, options: resourceOptions)`
     - Copia esplicita dei metadati PhotoKit:
       - `request.creationDate = original.creationDate`
       - `request.location = original.location`
       - `request.isFavorite = original.isFavorite`
     - Recupera `guard let placeholder = request.placeholderForCreatedAsset else { return }`.
     - Salva `placeholder.localIdentifier` in `createdIDBox`.
     - Se `!editableAlbumIDs.isEmpty`:
       - `let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: editableAlbumIDs, options: nil)`
       - Per `index in 0..<collections.count`:
         - `let collection = collections.object(at: index)`
         - `if collection.canPerform(.addContent), let albumRequest = PHAssetCollectionChangeRequest(for: collection)` → `albumRequest.addAssets([placeholder] as NSArray)` e incrementa contatore.
3. **Verifica post-creazione obbligatoria (Hard Constraint #4):**
   - Estrae `guard let newAssetID = createdIDBox.withLock({ $0 }) else { throw LibraryCommitError.missingCreatedAssetPlaceholder }`.
   - Esegue `let verified = PHAsset.fetchAssets(withLocalIdentifiers: [newAssetID], options: nil).firstObject != nil`.
   - Se `!verified` → `throw LibraryCommitError.postCreationVerificationFailed(expectedAssetID: newAssetID)`.
   - Solo se `verified == true`, restituisce `PhotoCommitResult`.
4. **Eliminazione batch finale (`batchDeleteOriginals(assetIDs:)`):**
   - **MAI** chiamata dentro il loop di compressione!
   - Invocata una sola volta su conferma esplicita dell'utente.
   - Esegue un unico blocco `try await PHPhotoLibrary.shared().performChanges`:
     ```swift
     let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: uniqueIDs, options: nil)
     guard assetsToDelete.count > 0 else { return }
     PHAssetChangeRequest.deleteAssets(assetsToDelete)
     ```
   - Intercetta `PHPhotosError.userCancelled` (o `NSError` con `domain == PHPhotosErrorDomain && code == PHPhotosError.userCancelled.rawValue`) e lo mappa a `LibraryCommitError.userCancelledDeletion`, così la UI mantiene intatti `pendingDeletionIDs` senza segnalare un crash/fallimento.

---

### 4.4 Orchestrazione Coda (`CompressionQueueViewModel`)
1. **Concorrenza foto controllata (Intel `x86_64`):**
   - `let maxConcurrentPhotos = min(4, max(1, photoConcurrency))` (default `2`).
   - Esecuzione tramite `withTaskGroup(of: Void.self)` a finestra scorrevole:
     - Avvia al massimo `maxConcurrentPhotos` task contemporanei; appena uno termina (`await group.next()`), avvia il successivo fino a esaurimento lista o `Task.isCancelled`.
   - Per ogni job:
     - Se `job.asset.isExcludedInV1`: salta immediatamente con `.skippedUnsupported(reason: "Asset escluso dalle regole v1")`.
     - Se `job.asset.category != .photos`: marca come `.skippedUnsupported(reason: ...)` (*"Motore Video disponibile in Milestone 4"* / *"Motore Live Photo disponibile in Milestone 5"*) e logga un avviso informativo senza toccare l'originale.
     - Se `job.asset.category == .photos`:
       1. Crea `jobTempDir` via `downloadManager.makeJobTemporaryDirectory(jobID:)`.
       2. `defer { try? FileManager.default.removeItem(at: jobTempDir) }` (eseguito sul worker task in background, garantito in ogni ramo di uscita!).
       3. Stato → `.downloading(progress: 0)` → download via `downloadManager.downloadPrimaryPhoto(...)` aggiornando progress sul `@MainActor` (throttled es. delta ≥ 0.05 per non spammare render SwiftUI!).
       4. Stato → `.compressing` → compressione via `imageCompressor.compressPhoto(...)`.
       5. Se `.skippedBelowThreshold`: aggiorna stato → `.skippedAlreadyOptimized(...)`, logga il dettaglio e **non** accoda l'originale in `pendingDeletionIDs`.
       6. Se `.compressed`: stato → `.committing` → commit via `committer.commitCompressedPhoto(...)`.
       7. Se il commit e la verifica post-creazione riescono:
          - Stato → `.succeeded(...)`.
          - Aggiunge `job.asset.id` a `pendingDeletionIDs` (solo dopo verifica positiva!).
          - Se `result.readOnlySharedAlbums` non è vuoto, aggiunge una voce `.warning` in `logs` (es. *"Originale presente in Album Condiviso read-only: Vacanze (non modificabile)"*).
       8. Su `CancellationError`: stato → `.cancelled`.
       9. Su qualsiasi altro errore: stato → `.failed(message:)`, log `.error`, **la coda prosegue sugli asset successivi senza interrompersi**.
2. **Annullamento coda (`cancelQueue()`):**
   - Chiama `queueTask?.cancel()`.
   - I job ancora in stato `.queued` vengono marcati `.cancelled`.
   - I job già completati e verificati mantengono i loro ID in `pendingDeletionIDs` così l'utente può comunque spostare nel cestino gli originali già sostituiti con successo.

---

## 5. Specifiche UI — Milestone 3

### 5.1 Integrazione in `Views/ContentView.swift`
- **Pulizia directory temporanea all'avvio:** nel `.task` iniziale eseguire `await queueViewModel.cleanupTempOnLaunch()`.
- **Sidebar (`Section("Strumenti")`):**
  - Voce esistente: **"Selezione automatica"** (`SidebarDestination.autoSelection`).
  - Nuova voce: **"Coda compressione"** (`SidebarDestination.queue`, icona `arrow.triangle.2.circlepath` o `tray.and.arrow.down`) con badge compatto:
    - se `queueViewModel.isRunning`: `ProgressView().controlSize(.mini)` o `"X/Y"`
    - altrimenti se `!queueViewModel.pendingDeletionIDs.isEmpty`: badge arancione con conteggio originali pronti per l'eliminazione.
- **Aggancio `ReviewSheetView.onConfirm`:**
  - Salva `settings.compressionProfile = chosenProfile`.
  - Se `queueViewModel.isRunning`, mostra un alert che invita ad attendere o annullare la coda attiva.
  - Altrimenti:
    - Chiama `viewModel.activeReviewSession = nil` e `viewModel.clearAllChecked()` (se proveniva da selezione manuale, o opzionalmente deseleziona gli asset accodati).
    - Avvia `queueViewModel.startQueue(assets: confirmedAssets, profile: chosenProfile, photoConcurrency: settings.photoConcurrency)`.
    - Passa `viewModel.sidebarSelection = .queue` per mostrare subito `QueueProgressView`.
- Nascondere l'`InspectorView` quando `sidebarSelection == .queue` (come già avviene per `.autoSelection`).

### 5.2 Aggiornamenti minimi in `Views/ReviewSheetView.swift`
- Aggiungere un binding/parametro opzionale per `photoConcurrency` (Stepper `1...4`, default `2`, con nota *"Consigliato: 2 su Mac Intel"*) nel pannello parametri espandibile.
- Se nella sessione sono presenti Video o Live Photo, mostrare un banner informativo compatto in alto: *"In questa versione (Milestone 3) vengono elaborate solo le Foto; Video e Live Photo selezionati verranno saltati senza modifiche."*

### 5.3 `Views/QueueProgressView.swift`
- **Stato vuoto (`jobs.isEmpty`):** `ContentUnavailableView` (*"Nessuna compressione in coda"*, istruzione per selezionare elementi dalla libreria o da Selezione automatica).
- **Header & Metriche:**
  - Titolo *"Coda di compressione"* + stato corrente (`In esecuzione`, `Completata`, `Annullata`).
  - `ProgressView(value: queueViewModel.overallProgress)` con conteggio `"X di Y elaborati"`.
  - 4 card compatte: **Riusciti**, **Saltati**, **Errori**, **Spazio risparmiato** (byte + percentuale media).
- **Elenco Job (`List(queueViewModel.jobs)`):**
  - Miniatura `AssetThumbnailView` (`34×34 pt`), nome file, categoria.
  - A destra: stato dettagliato:
    - `.downloading(progress)`: `ProgressView(value: progress)` + `"Download iCloud… XX%"`
    - `.compressing`: spinner mini + `"Compressione HEIC…"`
    - `.committing`: spinner mini + `"Salvataggio e album…"`
    - `.succeeded`: verde `"12,4 MB → 3,1 MB (-75%)"` + eventuale nota album ripristinati
    - `.skippedAlreadyOptimized`: secondario `"Saltato (risparmio < 10%)"`
    - `.skippedUnsupported`: secondario con motivo
    - `.failed`: rosso con messaggio leggibile
    - `.cancelled`: grigio `"Annullato"`
- **Pannello Log collassabile (`DisclosureGroup("Log operazioni (\(logs.count))")`):**
  - Elenco cronologico monospace/caption con timestamp e icona per livello (`.info`, `.success`, `.warning`, `.error`), utile per verificare Album Condivisi read-only, retry iCloud ed eventuali errori.
- **Footer Azioni & Batch Delete Sicuro:**
  - Durante esecuzione: pulsante **"Annulla coda"**.
  - A coda ferma:
    - Se `!pendingDeletionIDs.isEmpty` e non ancora eliminati:
      - Box evidenziato di sicurezza: *"I nuovi file compressi sono stati creati e verificati in libreria. Spostando gli originali in Eliminati di recente potrai comunque recuperarli per 30 giorni."*
      - Pulsante prominente (`.tint(.red)` / `.borderedProminent`) **"Sposta \(pendingDeletionIDs.count) originali in Eliminati di recente"** → invoca `queueViewModel.executeBatchDeleteOriginals()`.
    - Se `deletionState == .userCancelled`: nota discreta *"Eliminazione annullata: gli originali sono rimasti in libreria."* (pulsante ancora disponibile).
    - Se `deletionState == .deleted(let count)`: banner verde *"Spostati \(count) originali in Eliminati di recente."* + pulsante **"Riscansiona libreria"** (chiama `onRescanLibrary()` → `viewModel.startScan()`).
    - Pulsante secondario **"Pulisci riepilogo"** quando non ci sono eliminazioni pendenti (o dopo conferma).

### 5.4 Fuori Perimetro Milestone 3 (NON implementare ora)
- ❌ `VideoCompressor` / `AVAssetReader` / `AVAssetWriter` (Milestone 4)
- ❌ `HardwareCapabilityService` / `VTCopyVideoEncoderList` / monitoraggio `thermalState` (Milestone 4)
- ❌ `LivePhotoCompressor` / sincronizzazione `ContentIdentifier` / `.pairedVideo` (Milestone 5)

---

## 6. Sequenza di Commit Atomici (Branch `milestone/3-photo-engine-commit`)

Staccare il branch `milestone/3-photo-engine-commit` da `main`. Ogni commit deve passare `xcodebuild` con exit code `0` e zero warning Swift 6:

1. `feat(models): aggiunge CompressionJob, QueueLogEntry e impostazione photoConcurrency`
   - Crea `Models/CompressionJob.swift` e aggiorna `App/AppSettings.swift`.
   - Verifica `xcodebuild`.

2. `feat(download): implementa CloudDownloadManager actor con cleanup temp, retry e cancellazione`
   - Crea `Services/CloudDownloadManager.swift`.
   - Verifica `xcodebuild`.

3. `feat(photo): implementa ImageCompressor ImageIO HEIC con metadati e controllo anti-gonfiamento`
   - Crea `Services/ImageCompressor.swift`.
   - Verifica `xcodebuild`.

4. `feat(commit): implementa LibraryCommitter actor con ripristino album, verifica e batch delete`
   - Crea `Services/LibraryCommitter.swift`.
   - Verifica `xcodebuild`.

5. `feat(queue): implementa CompressionQueueViewModel con concorrenza foto limitata e defer cleanup`
   - Crea `ViewModels/CompressionQueueViewModel.swift`.
   - Verifica `xcodebuild`.

6. `feat(ui): aggiunge QueueProgressView e collega ReviewSheetView alla coda in ContentView`
   - Crea `Views/QueueProgressView.swift`.
   - Aggiorna `ViewModels/LibraryViewModel.swift`, `Views/ReviewSheetView.swift`, `Views/ContentView.swift`.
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

## 8. Checklist di Verifica Manuale a Fine Milestone 3 (Libreria Foto di Test)

Eseguire tutti i test **esclusivamente sulla libreria Apple Foto di prova**:

- [ ] **Compressione Conservativa & Aggressiva:** testare almeno 2 foto grandi (es. JPEG/PNG/HEIC > 5 MB, di cui una verticale e una orizzontale) con profilo *Conservativo* (risoluzione originale, qualità 0.85) e *Aggressivo* (lato lungo max 2560 px, qualità 0.70); verificare che l'orientamento, la data di scatto, la posizione GPS e lo stato *Preferiti* siano preservati sul nuovo asset in Apple Foto.
- [ ] **Album multipli:** inserire una foto di test in **3 album utente contemporaneamente**; dopo la compressione verificare che il nuovo asset compresso compaia in tutti e 3 gli album.
- [ ] **Anti-gonfiamento (soglia 10%):** provare a ricomprimere una foto già compressa (es. appena esportata in profilo Aggressivo); verificare che venga marcata *"Saltata (già ottimizzata)"*, che non venga creato alcun duplicato e che l'originale non compaia tra le eliminazioni pendenti.
- [ ] **Pulizia cartella temporanea:** verificare in Finder/Terminale che `$TMPDIR/PhotoCompressInatorTemp/` sia vuota al termine della coda (anche in caso di annullamento a metà) e venga ripulita all'avvio dell'app.
- [ ] **Batch Delete unico e sicuro:** confermare che durante la compressione di 5 foto non compaia **alcun** popup di eliminazione; a fine coda cliccare *"Sposta originali in Eliminati di recente"* e verificare che compaia **un solo** dialogo di sistema macOS e che gli originali finiscano in *Eliminati di recente*.
- [ ] **Riscansione post-eliminazione:** cliccare *"Riscansiona libreria"* e verificare che lo spazio totale stimato rifletta i nuovi file compressi.
- [ ] **Sicurezza su Video / Live Photo:** includere un video o una Live Photo nella revisione e verificare che in Milestone 3 vengano saltati pulitamente senza errori e senza alterare gli originali.
