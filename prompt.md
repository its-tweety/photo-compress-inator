# Specifica di Implementazione: App macOS per Compressione Libreria Foto / iCloud

Questo documento definisce l'architettura, i requisiti funzionali e i vincoli tecnici per sviluppare un'app macOS nativa di uso personale dedicata alla compressione selettiva della libreria Apple Foto sincronizzata con iCloud. L'app si chiama Photo-Compress-Inator

---

## 1. Ambiente Target e Vincoli di Sistema

* **Hardware target:** Mac Intel (`x86_64`), CPU Intel Core i5 quad-core 2,3 GHz (tipicamente con chip Apple T2 / accelerazione hardware Quick Sync).
* **Sistema operativo:** macOS 15.8.3 (Sequoia). Impostare Deployment Target a **macOS 15.0** (compatibile con Xcode 16.x).
* **Linguaggio e framework:** Swift 6 / Swift 5.10+, SwiftUI (`@Observable`, `NavigationSplitView`, `Table`), Swift Concurrency (`async/await`, `Actor`).
* **Dipendenze:** zero librerie di terze parti. Usare esclusivamente framework nativi Apple: `Photos` (PhotoKit), `ImageIO`, `UniformTypeIdentifiers`, `AVFoundation`, `VideoToolbox`, `CoreMedia`.
* **Distribuzione:** uso strettamente personale (fuori dal Mac App Store). È consentito l'uso di KVC su `PHAssetResource` (chiave `"fileSize"`) e la disattivazione dell'App Sandbox per semplificare la gestione dei file temporanei.
* **Configurazione iCloud dell'utente:** libreria di circa 40 GB con opzione *"Ottimizza archiviazione Mac"* attiva. **Vincolo critico:** non scaricare mai l'intera libreria in blocco; la scansione deve avvenire sui soli metadati locali e i file originali vanno scaricati on-demand uno per volta (o in micro-lotti controllati) con rimozione immediata dei file temporanei.

---

## 2. Perimetro Funzionale (v1) ed Esclusioni

### Incluso nella v1

* **Tre viste dedicate nella sidebar:** **Foto**, **Live Photo** e **Video**, ciascuna con conteggio elementi e spazio totale stimato.
* **Scansione rapida senza download iCloud** con ordinamento predefinito per dimensione decrescente.
* **Due modalità di selezione:**
1. **Manuale:** spunta libera degli elementi nelle tre viste.
2. **Automatica con revisione obbligatoria:** pre-selezione basata su **tipo di media** e **dimensione minima configurabile**, che porta sempre a una schermata di revisione completa prima di avviare qualsiasi compressione.


* **Due profili di compressione configurabili:** *Conservativo* e *Aggressivo*.
* **Preservazione metadati e album:** mantenimento di data di scatto, posizione GPS, stato *Preferiti*, metadati EXIF/QuickTime e reinserimento negli stessi album utente modificabili dell'originale.
* **Flusso sicuro senza backup locale:** creazione del nuovo asset compresso, verifica della sua presenza in libreria, ed eliminazione finale in blocco degli originali (che finiscono in *Eliminati di recente*, recuperabili per 30 giorni).

### Escluso nella v1 (da saltare in sicurezza)

* **Foto e video modificati non distruttivamente:** rilevare la presenza di modifiche (`PHAssetResourceType.adjustmentData`, `.fullSizePhoto` o `.fullSizeVideo`) e **saltare** l'asset nella v1, mostrandolo chiaramente come *"Modificato (escluso)"* o filtrandolo tramite toggle. Progettare comunque il flusso in modo modulare per aggiungere la gestione in v2.
* **Video Slo-Mo:** rilevare `asset.mediaSubtypes.contains(.videoHighFrameRate)` e **saltare** l'asset nella v1.
* **Backup locale degli originali su disco esterno:** non richiesto.
* **Tag volti / Persone:** comportamento accettato. PhotoKit non consente di copiare i tag volti tra asset; i nuovi asset compressi verranno rianalizzati automaticamente in background da Apple Foto.

---

## 3. Profili di Compressione e Regole

### Profili predefiniti (tutti i parametri devono restare modificabili nella UI)

| Parametro | Profilo Conservativo | Profilo Aggressivo |
| --- | --- | --- |
| **Foto (formato e qualità)** | HEIC, qualità `0.85` | HEIC, qualità `0.70` |
| **Foto (risoluzione)** | Originale | Lato lungo massimo `2560 px` |
| **Live Photo** | Mantieni Live Photo (comprimi foto + video abbinato) | Converti in foto statica HEIC (rimuovi traccia video) |
| **Video (codec)** | HEVC (`AVVideoCodecType.hevc`) | HEVC (`AVVideoCodecType.hevc`) |
| **Video (risoluzione)** | Originale | Massimo `1080p` (mantieni aspect ratio e orientamento) |

### Regole di sicurezza e pre-selezione

* **Soglia minima di risparmio:** default **10%**, modificabile dall'utente nelle impostazioni. Se il file compresso risparmia meno della soglia impostata o risulta più grande dell'originale, scartare il file temporaneo, marcare il job come *"Saltato (già ottimizzato)"* e non toccare l'originale.
* **Regole di selezione automatica:** l'utente imposta il **tipo di media** (Foto, Live Photo, Video o combinazioni) e la **dimensione minima in MB** per ciascun tipo. L'app evidenzia i candidati e apre una **vista di revisione** (elenco dettagliato con miniatura, dimensione attuale, profilo applicato e checkbox) in cui l'utente può deselezionare singoli elementi prima di premere *Avvia compressione*.

---

## 4. Architettura del Progetto

Organizzare il codice Xcode in moduli disaccoppiati:

```text
CloudMediaShrinker/
├── App/
│   ├── CloudMediaShrinkerApp.swift
│   └── AppSettings.swift                 // Preferenze persistenti (@AppStorage / Codable)
├── Models/
│   ├── MediaCategory.swift               // .photos, .livePhotos, .videos
│   ├── ScannedAsset.swift                // Struct leggera Sendable per UI e ordinamento
│   ├── CompressionProfile.swift          // Preset .conservative, .aggressive, .custom
│   ├── AutoSelectionRule.swift           // Criteri: tipi di media + dimensione minima (MB)
│   └── CompressionJob.swift              // Stato job, byte originali/compressi, errori
├── Services/
│   ├── LibraryScanner.swift              // Actor: scansione metadati senza download iCloud
│   ├── AlbumResolver.swift               // Risoluzione album utente modificabili (on-demand)
│   ├── CloudDownloadManager.swift        // Actor: download temporaneo da iCloud + cleanup
│   ├── HardwareCapabilityService.swift   // Rilevamento encoder HEVC hardware su Intel + thermalState
│   ├── ImageCompressor.swift             // Compressione ImageIO + copia EXIF/GPS/orientamento
│   ├── VideoCompressor.swift             // Ricodifica AVFoundation + preferredTransform + metadati
│   ├── LivePhotoCompressor.swift         // Modalità Live (sync ContentIdentifier) vs Statica
│   └── LibraryCommitter.swift            // Commit atomico + ripristino album + batch delete finale
├── ViewModels/
│   ├── LibraryViewModel.swift            // @Observable @MainActor: stato scansione, filtri, selezione
│   └── CompressionQueueViewModel.swift   // @Observable @MainActor: coda, revisione, esecuzione, riepilogo
└── Views/
    ├── ContentView.swift                 // NavigationSplitView (Sidebar 3 categorie + Auto-Regole)
    ├── MediaBrowserView.swift            // Tabella virtualizzata ordinabile con miniature on-demand
    ├── InspectorView.swift               // Anteprima asset, badge stato, album di appartenenza
    ├── ReviewSheetView.swift             // Revisione pre-esecuzione obbligatoria (manuale o auto)
    └── QueueProgressView.swift           // Avanzamento, log, riepilogo MB risparmiati, delete batch

```

---

## 5. Specifiche Tecniche Critiche per l'Implementazione

### A. Scansione senza download da iCloud (`LibraryScanner`)

1. Eseguire `PHAsset.fetchAssets(with: options)` in background (mai sul `@MainActor`).
2. Classificare ogni `PHAsset` in modo mutualmente esclusivo:
* **Video:** `asset.mediaType == .video`
* **Live Photo:** `asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive)`
* **Foto:** `asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive)`


3. Determinare flag di esclusione v1 senza scaricare dati:
* `isSlowMo = (asset.mediaType == .video && asset.mediaSubtypes.contains(.videoHighFrameRate))`
* `resources = PHAssetResource.assetResources(for: asset)`
* `isEdited = resources.contains { $0.type == .adjustmentData || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }`


4. Calcolare `estimatedFileSize` sommando `(resource.value(forKey: "fileSize") as? Int64) ?? 0` sulle sole risorse principali pertinenti (`.photo`, `.video`, `.pairedVideo`). Se il risultato è `0`, fornire una stima di fallback basata su `pixelWidth * pixelHeight` o `duration` segnalandola come stimata.
5. Leggere la disponibilità locale tramite `(resource.value(forKey: "locallyAvailable") as? Bool) ?? false` per mostrare un badge nuvola iCloud nella tabella.
6. **Non** chiamare mai `PHAssetResourceManager.requestData` né `PHImageManager` con download di rete durante la scansione. **Non** risolvere gli album durante la scansione iniziale (farlo solo nell'Inspector sul singolo asset selezionato e subito prima della compressione).
7. Pubblicare gli aggiornamenti verso la UI a lotti (es. ogni 300–500 asset) per mantenere fluida l'interfaccia.

### B. Download On-Demand e Gestione Disco (`CloudDownloadManager`)

* Creare una sottocartella dedicata in `FileManager.default.temporaryDirectory` (es. `CloudMediaShrinkerTemp/`).
* All'avvio dell'app, svuotare eventuali file residui lasciati da crash o interruzioni precedenti.
* Scaricare le risorse tramite `PHAssetResourceManager.default().writeData(for:toFile:options:)` con `options.isNetworkAccessAllowed = true` e `progressHandler` collegato alla UI.
* Garantire con blocchi `defer` l'eliminazione immediata sia del file sorgente scaricato sia del file compresso temporaneo al termine della singola iterazione di ogni job.
* Gestire errori di rete o timeout sul singolo asset (con 1–2 retry opzionali) senza interrompere l'intera coda.

### C. Motori di Compressione

* **Foto (`ImageCompressor`):**
* Leggere sorgente con `CGImageSourceCreateWithURL` e copiare il dizionario completo dei metadati (`CGImageSourceCopyPropertiesAtIndex`).
* Esportare con `CGImageDestinationCreateWithURL` usando `UTType.heic.identifier as CFString`.
* Impostare `kCGImageDestinationLossyCompressionQuality` e, in profilo Aggressivo, `kCGImageDestinationImageMaxPixelSize` (solo se il lato lungo originale supera `2560`).
* Passare i metadati originali preservando EXIF, GPS, profilo colore e orientamento.


* **Video (`VideoCompressor`):**
* Usare `AVAssetReader` + `AVAssetWriter` (oppure `AVAssetExportSession` con preset calibrati, verificando il controllo bitrate/risoluzione) per ricodificare in `AVVideoCodecType.hevc` (con opzione fallback a `AVVideoCodecType.h264` se la codifica hardware HEVC non fosse disponibile).
* Applicare esplicitamente `videoTrack.preferredTransform` al writer per non ruotare i video verticali girati su iPhone.
* Copiare `creationDate` e metadati comuni/QuickTime (inclusa la posizione ISO 6709).


* **Live Photo (`LivePhotoCompressor`):**
* **Modalità Conservativa (Mantieni Live):** comprimere l'immagine statica in HEIC e la traccia `.pairedVideo` in HEVC. Generare un UUID `contentIdentifier` (o estrarre l'esistente) e scriverlo sia nei metadati immagine (`kCGImagePropertyMakerAppleDictionary`, chiave `"17"`) sia nei metadati QuickTime del video (`com.apple.quicktime.content.identifier` in `AVMetadataKeySpace.quickTimeMetadata`). Importare i due file insieme in un'unica `PHAssetCreationRequest` con `.photo` e `.pairedVideo`.
* **Modalità Aggressiva (Converti in statica):** comprimere solo la risorsa `.photo` in HEIC e importarla come foto statica standard.


* **Controllo anti-gonfiamento:** confrontare la dimensione totale di output (per Live Photo: somma foto + video compresso) con la dimensione originale su disco. Se il risparmio percentuale è inferiore alla soglia configurata (default `10%`), scartare l'output e passare al job successivo.

### D. Album, Commit Atomico e Batch Delete (`AlbumResolver` & `LibraryCommitter`)

1. **Prima del commit:** interrogare `PHAssetCollection.fetchAssetCollectionsContaining(originalAsset, with: .album, options: nil)` e filtrare gli album con `collection.canPerform(.addContent) == true`. Registrare nel log eventuali Album Condivisi read-only in cui era presente l'originale, senza andare in errore.
2. **Inserimento atomico:** in un singolo blocco `PHPhotoLibrary.shared().performChanges`:
* Creare il nuovo asset con `PHAssetCreationRequest.forAsset()`.
* Copiare esplicitamente `creationDate`, `location` e `isFavorite` dall'asset originale.
* Recuperare `placeholderForCreatedAsset` e il suo `localIdentifier`.
* Per ciascun album utente raccolto, invocare `PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)`.


3. **Verifica integrità:** dopo il `performChanges`, verificare che `PHAsset.fetchAssets(withLocalIdentifiers: [newID], options: nil).firstObject != nil`. Solo in caso positivo aggiungere l'originale alla lista `pendingDeletions`.
4. **Eliminazione batch finale:** non chiamare **mai** `deleteAssets` dentro il loop di elaborazione (macOS mostrerebbe un popup di conferma per ogni singolo file). Al termine della coda, mostrare il riepilogo (file riusciti, saltati, errori, MB risparmiati) e un unico pulsante **"Sposta gli originali in Eliminati di recente"** che chiama `PHAssetChangeRequest.deleteAssets(pendingDeletions as NSArray)` in un solo blocco.

### E. Ottimizzazioni Specifiche per Mac Intel (`x86_64`)

* **Concorrenza limitata:** elaborare rigorosamente **1 video alla volta** e **massimo 2 foto in parallelo** (rendere la concorrenza foto configurabile tra 1 e 4 nelle impostazioni).
* **Verifica encoder hardware:** all'avvio ispezionare gli encoder disponibili tramite `VTCopyVideoEncoderList` (controllando `kCMVideoCodecType_HEVC` e il flag hardware) per mostrare in UI se HEVC usa accelerazione hardware T2/Quick Sync e offrire un toggle H.264 manuale in caso di necessità.
* **Gestione termica:** monitorare `ProcessInfo.processInfo.thermalState` (e `thermalStateDidChangeNotification`). Se lo stato raggiunge `.serious` o `.critical`, mettere automaticamente in pausa l'avvio del job successivo finché la temperatura non rientra, evitando thermal throttling e ventole costantemente al 100%.

---

## 6. Piano di Implementazione per Milestone

1. **Milestone 1 — Progetto Xcode, Permessi e Scanner:** creare il progetto macOS (`macOS 15.0`, `x86_64`), configurare `NSPhotoLibraryUsageDescription` in `Info.plist`, implementare `LibraryScanner` senza download iCloud e la `NavigationSplitView` con le 3 viste (*Foto*, *Live Photo*, *Video*) ordinate per dimensione, con badge per *Modificati* e *Slo-Mo* (esclusi).
2. **Milestone 2 — Miniature, Inspector, Album e Regole Auto:** integrare `PHCachingImageManager` per miniature fluide on-demand, pannello Inspector con `AlbumResolver`, pannello *Selezione automatica* (per tipo di media e MB minimi) e la `ReviewSheetView` di conferma pre-esecuzione.
3. **Milestone 3 — Download On-Demand, Foto e Commit Sicuro:** implementare `CloudDownloadManager` con cleanup `defer`, `ImageCompressor` (profili Conservativo/Aggressivo + soglia risparmio 10% configurabile), `LibraryCommitter` con ripristino album multipli, verifica post-creazione e batch delete finale.
4. **Milestone 4 — Motore Video e Ottimizzazioni Intel:** implementare `VideoCompressor` (HEVC 1080p/originale, `preferredTransform`, metadati data/GPS), `HardwareCapabilityService` (check VideoToolbox + pausa termica su `thermalState`) e coda con concorrenza 1 video / 2 foto.
5. **Milestone 5 — Motore Live Photo:** implementare `LivePhotoCompressor` per entrambe le modalità (Conservativa con sincronizzazione `ContentIdentifier` immagine+video; Aggressiva con conversione in HEIC statico).
6. **Milestone 6 — Stabilizzazione e Test su Libreria di Prova:** gestione errori di rete iCloud, annullamento pulito della coda a metà esecuzione, pulizia directory temporanea all'avvio, test completi end-to-end.

---

## 7. Checklist di Verifica Prima dell'Uso sulla Libreria Reale

Prima di puntare l'app sulla libreria principale da 40 GB, eseguire tutti i test su una **libreria Apple Foto dedicata** (avviare l'app Foto tenendo premuto il tasto `Option` e creare una nuova libreria di prova):

* [ ] **Zero download in scansione:** verificare con Monitoraggio Attività (scheda Rete) che la scansione iniziale non scarichi file originali da iCloud.
* [ ] **Esclusioni v1:** confermare che foto modificate e video Slo-Mo vengano riconosciuti e saltati senza modifiche.
* [ ] **Album multipli:** testare una foto presente contemporaneamente in 3 album diversi; dopo la compressione il nuovo asset deve risultare in tutti e 3.
* [ ] **Orientamento video:** verificare almeno 1 video verticale (portrait) e 1 orizzontale (landscape) girati da iPhone in entrambi i profili.
* [ ] **Live Photo:** in modalità Conservativa verificare che la nuova Live Photo si animi correttamente in Apple Foto (tenendo premuto/hover su "LIVE"); in modalità Aggressiva verificare che diventi una foto statica con peso drasticamente ridotto.
* [ ] **Anti-gonfiamento:** provare a ricomprimere un'immagine già compressa e verificare che venga saltata automaticamente sotto la soglia del 10%.
* [ ] **Pulizia temporanei e Batch Delete:** verificare che la cartella temporanea sia vuota a fine coda e che l'eliminazione degli originali avvenga con un unico dialogo di sistema e li sposti in *Eliminati di recente*.

## 8. Workflow Git Semplice (Branch e Commit)

Per un progetto personale sviluppato insieme a un agente AI conviene usare un flusso lineare basato sulle milestone, senza complessità inutili (niente `develop` o GitFlow).

### Struttura dei branch

* **`main`:** sempre compilabile e funzionante. L'agente **non** fa mai commit diretti su `main`.
* **Un branch per milestone o fix:** l'agente lavora sempre su un branch dedicato staccato da `main`:
* `milestone/1-setup-scanner`
* `milestone/2-ui-album-review`
* `milestone/3-photo-engine-commit`
* `milestone/4-video-engine-intel`
* `milestone/5-live-photo-engine`
* `milestone/6-hardening-tests`
* Eventuali correzioni mirate: `fix/orientamento-video`, `chore/gitignore`, ecc.



### Regole per i commit

* **Formato Conventional Commits** (corto, leggibile, in italiano o inglese coerente):
* `feat(scanner): scansione metadati PhotoKit senza download iCloud`
* `fix(video): preserva preferredTransform su video verticali`
* `refactor(queue): limita concorrenza foto a 2 su Intel`
* `chore(project): configura Info.plist e .gitignore Xcode`


* **Commit atomici:** un commit per singola unità logica (es. un servizio o una vista), mai un unico commit gigante da 30 file a fine milestone.
* **Build verde obbligatoria:** nessun commit se il progetto non compila senza errori (`xcodebuild build`).
* **`.gitignore` fin dal primo commit:** escludere `xcuserdata/`, `.DS_Store`, `DerivedData/`, `*.xcuserstate` e cartelle temporanee di test.

### Ciclo operativo (Agente + Verifica Umana)

1. L'agente crea il branch della milestone partendo da `main`.
2. Implementa i moduli della milestone facendo piccoli commit verificati da `xcodebuild`.
3. A fine milestone l'agente si ferma, riassume i file toccati e indica cosa testare.
4. Tu provi l'app sulla **libreria Apple Foto di test**.
5. Se tutto funziona, fai merge su `main` (consigliato *merge commit* o *squash* pulito) e, se vuoi un punto di ripristino rapido, aggiungi un tag (`v0.1-m1`, `v0.2-m2`, ecc.) prima di avviare la milestone successiva.

---

## 9. File `AGENTS.md` (da salvare nella root del repository)

```markdown
# AGENTS.md — Contesto, Vincoli e Regole di Sviluppo

Questo file definisce il contesto e i vincoli obbligatori per lavorare su **CloudMediaShrinker** (app macOS personale per comprimere la libreria Apple Foto su iCloud). Leggerlo integralmente prima di scrivere o modificare codice.

## Contesto del Progetto
- **Obiettivo:** scansionare la libreria Apple Foto senza scaricare gli originali da iCloud, ordinare per dimensione in 3 viste separate (`Foto`, `Live Photo`, `Video`), comprimere i file selezionati preservando metadati e appartenenza agli album, ed eliminare in sicurezza gli originali solo dopo verifica.
- **Uso:** strettamente personale (fuori Mac App Store). Sono consentiti KVC su `PHAssetResource` (es. `"fileSize"`, `"locallyAvailable"`) e la disattivazione dell'App Sandbox.
- **Target hardware e OS:**
  - Mac Intel (`x86_64`), CPU Intel Core i5 quad-core 2,3 GHz (accelerazione hardware HEVC via VideoToolbox/T2).
  - macOS 15.8.1 (Deployment Target: **macOS 15.0**), Xcode 16.x.
- **Ambiente iCloud utente:** libreria da ~40 GB con *"Ottimizza archiviazione Mac"* attivo.

## Vincoli Non Negoziabili (Hard Constraints)
1. **Zero dipendenze esterne:** usa solo framework nativi Apple (`Photos`, `ImageIO`, `UniformTypeIdentifiers`, `AVFoundation`, `VideoToolbox`, `CoreMedia`, `SwiftUI`). Non aggiungere SPM package, CocoaPods o binari esterni come `ffmpeg`.
2. **Nessun download iCloud in scansione:** `LibraryScanner` deve leggere solo metadati locali (`PHAsset`, `PHAssetResource`). È vietato chiamare `PHAssetResourceManager.requestData` / `writeData` o `PHImageManager` con `isNetworkAccessAllowed = true` durante la scansione.
3. **Gestione disco on-demand:** scarica gli originali solo al momento della compressione, in una cartella dedicata dentro `FileManager.default.temporaryDirectory`. Ripulisci i file temporanei con `defer` al termine di ogni singolo asset e svuota la cartella temporanea all'avvio dell'app.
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
- Usa **SwiftUI** con `@Observable` (`@MainActor` per i ViewModel) e **Swift Concurrency** (`async/await`, `Actor` per scanner e download manager). Evita `ObservableObject` legacy dove non richiesto da API di sistema.
- Mantieni separati `Models/`, `Services/`, `ViewModels/` e `Views/`. Nessuna logica PhotoKit o AVFoundation dentro le SwiftUI `View`.
- Non bloccare mai il `@MainActor` durante scansione, compressione o I/O su disco.

## Workflow Git e Comportamento dell'Agente
- **Branch:** non fare mai commit diretti su `main`. Lavora su branch dedicati per milestone o fix (es. `milestone/1-setup-scanner`, `fix/live-photo-id`).
- **Commit:** commit piccoli e atomici in formato Conventional Commits (`feat(scope): ...`, `fix(scope): ...`, `refactor(scope): ...`, `chore(scope): ...`).
- **Verifica prima di concludere:** prima di dichiarare completato un task o una milestone, esegui una build pulita (`xcodebuild`) per verificare zero errori di compilazione e riepiloga:
  1. File creati o modificati.
  2. Eventuali limitazioni note o edge case rimasti.
  3. Passaggi di test manuale da eseguire sulla **libreria Apple Foto di test**.
- **Libreria di test:** non eseguire mai script o test distruttivi contro la libreria Foto principale dell'utente.

```