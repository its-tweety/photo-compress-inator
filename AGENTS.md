# AGENTS.md — Contesto, Vincoli e Regole di Sviluppo

Questo file definisce il contesto e i vincoli obbligatori per lavorare su **Photo-Compress-Inator** (app macOS personale per comprimere la libreria Apple Foto su iCloud). Leggerlo integralmente prima di scrivere o modificare codice.

## Contesto del Progetto
- **Nome canonico:** `Photo-Compress-Inator` (target e scheme Xcode: `Photo-Compress-Inator`, modulo Swift: `Photo_Compress_Inator`, bundle ID: `tommaso.Photo-Compress-Inator`).
- **Struttura Xcode:** progetto in `Photo-Compress-Inator/Photo-Compress-Inator.xcodeproj` con **Buildable Folders** (`PBXFileSystemSynchronizedRootGroup`, `objectVersion = 77`) su `Photo-Compress-Inator/Photo-Compress-Inator/`. Ogni `.swift` aggiunto/spostato sotto quella cartella viene compilato automaticamente senza modificare manualmente le liste file in `project.pbxproj`.
- **Obiettivo:** scansionare la libreria Apple Foto senza scaricare gli originali da iCloud, ordinare per dimensione in 3 viste separate (`Foto`, `Live Photo`, `Video`), comprimere i file selezionati preservando metadati e appartenenza agli album, ed eliminare in sicurezza gli originali solo dopo verifica.
- **Uso:** strettamente personale (fuori Mac App Store). Sono consentiti KVC su `PHAssetResource` (es. `"fileSize"`, `"locallyAvailable"`) e la disattivazione dell'App Sandbox (`ENABLE_APP_SANDBOX = NO`).
- **Info.plist:** `GENERATE_INFOPLIST_FILE = YES` — aggiungere chiavi come `INFOPLIST_KEY_NSPhotoLibraryUsageDescription` direttamente nei Build Settings di `project.pbxproj` (non creare un file `Info.plist` fisico nella cartella sincronizzata per evitare conflitti di risorse).
- **Target hardware e OS:**
  - Mac Intel (`x86_64`), CPU Intel Core i5 quad-core 2,3 GHz (accelerazione hardware HEVC via VideoToolbox/T2).
  - macOS **15.8.3** (Deployment Target: **macOS 15.8**), **Xcode 26.3** (Swift 6.2.4, SDK macOS 26.2).
  - Configurazione Swift target: `SWIFT_VERSION = 6.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated`, `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`.
- **Ambiente iCloud utente:** libreria da ~40 GB con *"Ottimizza archiviazione Mac"* attivo.

## Vincoli Non Negoziabili (Hard Constraints)
1. **Zero dipendenze esterne:** usa solo framework nativi Apple (`Photos`, `ImageIO`, `UniformTypeIdentifiers`, `AVFoundation`, `VideoToolbox`, `CoreMedia`, `SwiftUI`, `AppKit`, `Observation`). Non aggiungere SPM package, CocoaPods o binari esterni come `ffmpeg`.
2. **Nessun download iCloud in scansione:** `LibraryScanner` deve leggere solo metadati locali (`PHAsset`, `PHAssetResource`). È vietato chiamare `PHAssetResourceManager.requestData` / `writeData` o `PHImageManager` con `isNetworkAccessAllowed = true` durante la scansione.
3. **Gestione disco on-demand:** scarica gli originali solo al momento della compressione, in una cartella dedicata dentro `FileManager.default.temporaryDirectory` (es. `PhotoCompressInatorTemp/`). Ripulisci i file temporanei con `defer` al termine di ogni singolo asset e svuota la cartella temporanea all'avvio dell'app.
4. **Sicurezza eliminazione (CRITICO):**
   - Non chiamare **mai** `PHAssetChangeRequest.deleteAssets` dentro il loop di compressione.
   - Verifica sempre che il nuovo asset compresso esista in libreria (`fetchAssets(withLocalIdentifiers:)`) prima di accodare l'originale tra le eliminazioni pendenti.
   - L'eliminazione degli originali avviene solo in un unico batch finale, su conferma esplicita dell'utente (spostamento in *Eliminati di recente*).
5. **Esclusioni v1 obbligatorie:**
   - **Salta foto e video modificati:** rileva `.adjustmentData`, `.fullSizePhoto` o `.fullSizeVideo` e non comprimerli (segnalali in UI come esclusi). Progetta il codice in modo modulare per supportarli in v2.
   - **Salta video Slo-Mo:** rileva `asset.mediaSubtypes.contains(.videoHighFrameRate)` e saltali in v1.
   - **Nessun backup locale** su disco esterno.
   - **Tag volti:** non tentare workaround; PhotoKit non li espone e Apple Foto li ricalcolerà in background.
6. **Limiti hardware Intel (`x86_64`):**
   - Concorrenza rigida: **1 video alla volta**, **massimo 2 foto in parallelo** (configurabile 1–4).
   - Monitora `ProcessInfo.processInfo.thermalState`: metti in pausa l'avvio di nuovi job se lo stato è `.serious` o `.critical`.
   - Verifica via `VTCopyVideoEncoderList` la disponibilità hardware HEVC e prevedi fallback manuale H.264.
7. **Controllo anti-gonfiamento:** confronta sempre la dimensione di output con quella originale. Se il risparmio è inferiore alla soglia configurabile (default **10%**), scarta l'output e lascia intatto l'originale.
8. **Revisione pre-esecuzione obbligatoria:** sia la selezione manuale sia quella automatica (basata su tipo di media + dimensione minima in MB) devono passare da una schermata di revisione confermata dall'utente prima di avviare la compressione.

## Profili di Compressione Predefiniti (Modificabili in UI)
- **Conservativo:** Foto HEIC qualità `0.85` (risoluzione originale) | Live Photo mantenute Live (sincronizzando `contentIdentifier` tra foto e `.pairedVideo`) | Video HEVC risoluzione originale.
- **Aggressivo:** Foto HEIC qualità `0.70` (lato lungo max `2560 px`) | Live Photo convertite in foto statica HEIC | Video HEVC max `1080p` (preservando aspect ratio e `preferredTransform`).

## Metadati e Album da Preservare
- Copiare sempre `creationDate`, `location`, `isFavorite`, metadati EXIF/GPS (foto) e metadati QuickTime/ISO 6709 + `preferredTransform` (video).
- Risoluzione album **on-demand** (mai in scansione iniziale): prima del commit recupera gli album utente con `canPerform(.addContent) == true` e aggiungi il nuovo asset agli stessi album all'interno dello stesso blocco `performChanges`. Gli Album Condivisi read-only vanno solo loggati senza causare errori.

## Architettura e Convenzioni di Codice
- Usa **Swift 6** con **SwiftUI** `@Observable` (`@MainActor` esplicito per i ViewModel) e **Swift Concurrency** (`async/await`, `Actor` per scanner e download manager, modelli value type `Sendable`). Evita `ObservableObject` legacy dove non richiesto da API di sistema.
- Con `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`, importa esplicitamente tutti i framework usati in ciascun file (`Foundation`, `Photos`, `SwiftUI`, `AppKit`, `Observation`, ecc.).
- Non passare mai `PHAsset` o `PHAssetResource` oltre i confini di isolamento di un `actor`; convertili sempre in struct `Sendable` prima di inviarli a `@MainActor`.
- Mantieni separati `App/`, `Models/`, `Services/`, `ViewModels/` e `Views/` sotto `Photo-Compress-Inator/Photo-Compress-Inator/`. Nessuna logica PhotoKit o AVFoundation dentro le SwiftUI `View`.
- Non bloccare mai il `@MainActor` durante scansione, compressione o I/O su disco.

## Workflow Git e Comportamento dell'Agente
- **Branch:** non fare mai commit diretti su `main`. Lavora su branch dedicati per milestone o fix (es. `milestone/1-setup-scanner`, `fix/live-photo-id`).
- **Commit:** commit piccoli e atomici in formato Conventional Commits (`feat(scope): ...`, `fix(scope): ...`, `refactor(scope): ...`, `chore(scope): ...`).
- **Verifica prima di concludere:** prima di dichiarare completato un task o una milestone, esegui una build pulita verificata su Intel `x86_64`:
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
  e riepiloga:
  1. File creati o modificati.
  2. Eventuali limitazioni note o edge case rimasti.
  3. Passaggi di test manuale da eseguire sulla **libreria Apple Foto di test**.
- **Libreria di test:** non eseguire mai script o test distruttivi contro la libreria Foto principale dell'utente.
