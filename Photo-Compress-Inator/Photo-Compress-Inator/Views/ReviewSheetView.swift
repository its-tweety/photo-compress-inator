import Foundation
import SwiftUI

struct ReviewSheetView: View {
    let session: ReviewSession
    let thumbnailService: any ThumbnailProviding
    @Binding var photoConcurrency: Int
    let onConfirm: ([ScannedAsset], CompressionProfile) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var workingProfile: CompressionProfile
    @State private var includedIDs: Set<ScannedAsset.ID>
    @State private var isProfileExpanded = false

    init(
        session: ReviewSession,
        initialProfile: CompressionProfile,
        photoConcurrency: Binding<Int> = .constant(AppSettings.defaultPhotoConcurrency),
        thumbnailService: any ThumbnailProviding,
        onConfirm: @escaping ([ScannedAsset], CompressionProfile) -> Void
    ) {
        self.session = session
        self.thumbnailService = thumbnailService
        self._photoConcurrency = photoConcurrency
        self.onConfirm = onConfirm
        self._workingProfile = State(initialValue: initialProfile)
        self._includedIDs = State(initialValue: Set(session.candidates.map(\.id)))
    }

    private var selectedAssets: [ScannedAsset] {
        session.candidates.filter { includedIDs.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedAssets.reduce(0) { $0 + $1.estimatedFileSize }
    }

    private var iCloudDownloadCount: Int {
        selectedAssets.filter { !$0.isLocallyAvailable }.count
    }

    private var hasNonPhotoSelected: Bool {
        selectedAssets.contains { $0.category != .photos }
    }

    private var categoryBreakdownText: String {
        let counts = MediaCategory.allCases.compactMap { category -> String? in
            let count = selectedAssets.filter { $0.category == category }.count
            guard count > 0 else { return nil }
            return "\(count) \(category.title)"
        }
        return counts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            if hasNonPhotoSelected {
                milestone3Banner
            }
            Divider()
            profileConfigurationSection
            Divider()
            candidatesListHeader
            candidatesList
            Divider()
            footerSection
        }
    }

    private var milestone3Banner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            Text("In questa versione (Milestone 3) vengono elaborate solo le Foto; Video e Live Photo selezionati verranno saltati senza modifiche.")
                .font(.caption)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Revisione pre-esecuzione")
                    .font(.title2.weight(.semibold))

                Text(session.source.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())

                Spacer()
            }

            HStack(spacing: 8) {
                let formattedBytes = ByteCountFormatter.string(fromByteCount: selectedTotalBytes, countStyle: .file)
                Text("\(selectedAssets.count.formatted()) di \(session.candidates.count.formatted()) elementi selezionati · \(formattedBytes)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)

                if !categoryBreakdownText.isEmpty {
                    Text("(\(categoryBreakdownText))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Configurazione Profilo

    private var profileConfigurationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Profilo:")
                    .font(.callout.weight(.medium))

                Picker("", selection: presetBinding) {
                    ForEach(CompressionPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 340)

                Spacer()

                Button(isProfileExpanded ? "Nascondi dettagli" : "Personalizza parametri") {
                    isProfileExpanded.toggle()
                }
                .buttonStyle(.link)
            }

            if isProfileExpanded {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Qualità Foto HEIC")
                            .foregroundStyle(.secondary)
                        HStack {
                            Slider(value: photoQualityBinding, in: 0.50...0.95, step: 0.05)
                                .frame(width: 150)
                            Text("\(Int((workingProfile.photoQuality * 100).rounded()))%")
                                .monospacedDigit()
                                .frame(width: 38, alignment: .trailing)
                        }

                        Text("Lato lungo max Foto")
                            .foregroundStyle(.secondary)
                        Picker("", selection: photoMaxEdgeBinding) {
                            Text("Originale").tag(Int?.none)
                            Text("2560 px").tag(Int?.some(2560))
                        }
                        .labelsHidden()
                        .frame(width: 140)
                    }

                    GridRow {
                        Text("Live Photo")
                            .foregroundStyle(.secondary)
                        Picker("", selection: livePhotoModeBinding) {
                            ForEach(LivePhotoCompressionMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 195)

                        Text("Codec & Risoluzione Video")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Picker("", selection: videoCodecBinding) {
                                ForEach(VideoCompressionCodec.allCases) { codec in
                                    Text(codec.title).tag(codec)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 130)

                            Picker("", selection: videoResolutionBinding) {
                                ForEach(VideoMaxResolution.allCases) { res in
                                    Text(res.title).tag(res)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 115)
                        }
                    }

                    GridRow {
                        Text("Soglia minima risparmio")
                            .foregroundStyle(.secondary)
                        Stepper(value: $workingProfile.minimumSavingsPercent, in: 5...40, step: 5) {
                            Text("\(Int(workingProfile.minimumSavingsPercent))%")
                                .monospacedDigit()
                        }

                        Text("Concorrenza Foto")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Stepper(value: $photoConcurrency, in: AppSettings.photoConcurrencyRange) {
                                Text("\(photoConcurrency)")
                                    .monospacedDigit()
                            }
                            Text("Consigliato: 2 su Mac Intel")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.caption)
                .padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Lista Candidati

    private var candidatesListHeader: some View {
        HStack(spacing: 12) {
            Button("Seleziona tutti") {
                includedIDs = Set(session.candidates.map(\.id))
            }
            .buttonStyle(.link)
            .disabled(includedIDs.count == session.candidates.count)

            Button("Deseleziona tutti") {
                includedIDs.removeAll()
            }
            .buttonStyle(.link)
            .disabled(includedIDs.isEmpty)

            Spacer()

            if iCloudDownloadCount > 0 {
                Label(
                    "\(iCloudDownloadCount.formatted()) su iCloud richiederanno download on-demand",
                    systemImage: "icloud.and.arrow.down"
                )
                .font(.caption)
                .foregroundStyle(.blue)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var candidatesList: some View {
        List(session.candidates) { asset in
            HStack(spacing: 10) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { includedIDs.contains(asset.id) },
                        set: { isOn in
                            if isOn {
                                includedIDs.insert(asset.id)
                            } else {
                                includedIDs.remove(asset.id)
                            }
                        }
                    )
                )
                .toggleStyle(.checkbox)
                .labelsHidden()

                AssetThumbnailView(
                    assetID: asset.id,
                    category: asset.category,
                    quality: .tableRow,
                    thumbnailService: thumbnailService,
                    contentMode: .fill
                )
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(asset.filename)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if !asset.isLocallyAvailable {
                            Label("iCloud", systemImage: "icloud")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                        }
                    }

                    Text("\(asset.category.title) · \(workingProfile.actionSummary(for: asset.category))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(ByteCountFormatter.string(fromByteCount: asset.estimatedFileSize, countStyle: .file))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
        .listStyle(.inset)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Text("Nessuna modifica verrà applicata agli originali fino al completamento verificato.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Button("Annulla", role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Avvia compressione (\(selectedAssets.count))") {
                onConfirm(selectedAssets, workingProfile)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedAssets.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Bindings profilo locale

    private var presetBinding: Binding<CompressionPreset> {
        Binding(
            get: { workingProfile.preset },
            set: { workingProfile.applyPreset($0) }
        )
    }

    private var photoQualityBinding: Binding<Double> {
        Binding(
            get: { workingProfile.photoQuality },
            set: {
                workingProfile.photoQuality = $0
                workingProfile.preset = .custom
            }
        )
    }

    private var photoMaxEdgeBinding: Binding<Int?> {
        Binding(
            get: { workingProfile.photoMaxLongEdge },
            set: {
                workingProfile.photoMaxLongEdge = $0
                workingProfile.preset = .custom
            }
        )
    }

    private var livePhotoModeBinding: Binding<LivePhotoCompressionMode> {
        Binding(
            get: { workingProfile.livePhotoMode },
            set: {
                workingProfile.livePhotoMode = $0
                workingProfile.preset = .custom
            }
        )
    }

    private var videoCodecBinding: Binding<VideoCompressionCodec> {
        Binding(
            get: { workingProfile.videoCodec },
            set: {
                workingProfile.videoCodec = $0
                workingProfile.preset = .custom
            }
        )
    }

    private var videoResolutionBinding: Binding<VideoMaxResolution> {
        Binding(
            get: { workingProfile.videoMaxResolution },
            set: {
                workingProfile.videoMaxResolution = $0
                workingProfile.preset = .custom
            }
        )
    }
}
