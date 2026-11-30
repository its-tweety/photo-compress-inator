import Foundation
import SwiftUI

struct AutoSelectionView: View {
    @Bindable var viewModel: LibraryViewModel
    @Bindable var settings: AppSettings

    private var evaluation: AutoSelectionEvaluation {
        viewModel.evaluateAutoSelection(rule: settings.autoSelectionRule)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                criteriaSection
                profileSection
                previewSection
            }
            .formStyle(.grouped)

            Divider()
            actionBar
        }
        .navigationTitle("Selezione automatica")
        .navigationSubtitle("Regole per tipo di media e dimensione minima")
    }

    // MARK: - Sezioni Form

    private var criteriaSection: some View {
        Section {
            categoryCriterionRow(
                title: "Foto",
                systemImage: MediaCategory.photos.systemImage,
                isIncluded: $settings.autoSelectionRule.includePhotos,
                minSizeMB: $settings.autoSelectionRule.minPhotoSizeMB
            )

            categoryCriterionRow(
                title: "Live Photo",
                systemImage: MediaCategory.livePhotos.systemImage,
                isIncluded: $settings.autoSelectionRule.includeLivePhotos,
                minSizeMB: $settings.autoSelectionRule.minLivePhotoSizeMB
            )

            categoryCriterionRow(
                title: "Video",
                systemImage: MediaCategory.videos.systemImage,
                isIncluded: $settings.autoSelectionRule.includeVideos,
                minSizeMB: $settings.autoSelectionRule.minVideoSizeMB
            )

            HStack {
                Text("Unità decimali (1 MB = 1.000.000 byte), coerenti con Finder e tabella.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Ripristina predefiniti") {
                    settings.autoSelectionRule = .defaultRule
                }
                .buttonStyle(.link)
            }
        } header: {
            Text("Criteri per tipo di media")
        }
    }

    private func categoryCriterionRow(
        title: String,
        systemImage: String,
        isIncluded: Binding<Bool>,
        minSizeMB: Binding<Double>
    ) -> some View {
        HStack(spacing: 12) {
            Toggle(isOn: isIncluded) {
                Label(title, systemImage: systemImage)
                    .frame(width: 110, alignment: .leading)
            }
            .toggleStyle(.checkbox)

            Spacer()

            Text("Dimensione minima:")
                .foregroundStyle(isIncluded.wrappedValue ? .secondary : .tertiary)

            TextField("MB", value: minSizeMB, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 72)
                .disabled(!isIncluded.wrappedValue)

            Stepper("", value: minSizeMB, in: 0.5...2000.0, step: 1.0)
                .labelsHidden()
                .disabled(!isIncluded.wrappedValue)

            Text("MB")
                .foregroundStyle(isIncluded.wrappedValue ? .secondary : .tertiary)
                .frame(width: 24, alignment: .leading)
        }
    }

    private var profileSection: some View {
        Section {
            Picker("Profilo predefinito", selection: presetBinding) {
                ForEach(CompressionPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 6) {
                summaryRow(category: .photos, text: settings.compressionProfile.actionSummary(for: .photos))
                summaryRow(category: .livePhotos, text: settings.compressionProfile.actionSummary(for: .livePhotos))
                summaryRow(category: .videos, text: settings.compressionProfile.actionSummary(for: .videos))
            }
            .padding(.vertical, 2)

            HStack {
                Text("Qualità Foto HEIC (\(Int((settings.compressionProfile.photoQuality * 100).rounded()))%)")
                Spacer()
                Slider(value: photoQualityBinding, in: 0.50...0.95, step: 0.05)
                    .frame(width: 200)
            }

            Picker("Risoluzione massima Foto", selection: photoMaxEdgeBinding) {
                Text("Originale").tag(Int?.none)
                Text("Max 2560 px").tag(Int?.some(2560))
            }

            Picker("Live Photo", selection: livePhotoModeBinding) {
                ForEach(LivePhotoCompressionMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            Picker("Codec Video", selection: videoCodecBinding) {
                ForEach(VideoCompressionCodec.allCases) { codec in
                    Text(codec.title).tag(codec)
                }
            }

            Picker("Risoluzione massima Video", selection: videoResolutionBinding) {
                ForEach(VideoMaxResolution.allCases) { res in
                    Text(res.title).tag(res)
                }
            }

            Stepper(value: $settings.compressionProfile.minimumSavingsPercent, in: 5...40, step: 5) {
                HStack {
                    Text("Soglia minima risparmio (anti-gonfiamento)")
                    Spacer()
                    Text("\(Int(settings.compressionProfile.minimumSavingsPercent))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Profilo di compressione predefinito")
        }
    }

    private func summaryRow(category: MediaCategory, text: String) -> some View {
        HStack {
            Label(category.title, systemImage: category.systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(text)
                .font(.caption)
        }
    }

    private var previewSection: some View {
        let eval = evaluation
        return Section {
            ForEach(MediaCategory.allCases) { category in
                let count = eval.countByCategory[category] ?? 0
                let bytes = eval.bytesByCategory[category] ?? 0
                HStack {
                    Label(category.title, systemImage: category.systemImage)
                    Spacer()
                    Text("\(count.formatted()) elementi · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                        .monospacedDigit()
                        .foregroundStyle(count > 0 ? .primary : .secondary)
                }
            }

            HStack {
                Text("Totale candidati")
                    .fontWeight(.semibold)
                Spacer()
                Text("\(eval.candidates.count.formatted()) elementi · \(ByteCountFormatter.string(fromByteCount: eval.totalBytes, countStyle: .file))")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }

            if eval.skippedExcludedCount > 0 {
                Label(
                    "\(eval.skippedExcludedCount.formatted()) elementi sopra soglia sono stati automaticamente esclusi perché Modificati o Slo-Mo (regole v1).",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            if viewModel.isScanning {
                Label("Scansione libreria in corso: i conteggi si aggiornano in tempo reale.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Anteprima candidati")
        }
    }

    private var actionBar: some View {
        let eval = evaluation
        return HStack {
            Button("Copia nei selezionati manuali") {
                viewModel.checkEligible(assets: eval.candidates)
            }
            .disabled(eval.candidates.isEmpty)

            Spacer()

            Button("Rivedi candidati (\(eval.candidates.count))") {
                viewModel.openAutoReview(rule: settings.autoSelectionRule)
            }
            .buttonStyle(.borderedProminent)
            .disabled(eval.candidates.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Bindings con passaggio automatico a .custom

    private var presetBinding: Binding<CompressionPreset> {
        Binding(
            get: { settings.compressionProfile.preset },
            set: { settings.compressionProfile.applyPreset($0) }
        )
    }

    private var photoQualityBinding: Binding<Double> {
        Binding(
            get: { settings.compressionProfile.photoQuality },
            set: {
                settings.compressionProfile.photoQuality = $0
                settings.compressionProfile.preset = .custom
            }
        )
    }

    private var photoMaxEdgeBinding: Binding<Int?> {
        Binding(
            get: { settings.compressionProfile.photoMaxLongEdge },
            set: {
                settings.compressionProfile.photoMaxLongEdge = $0
                settings.compressionProfile.preset = .custom
            }
        )
    }

    private var livePhotoModeBinding: Binding<LivePhotoCompressionMode> {
        Binding(
            get: { settings.compressionProfile.livePhotoMode },
            set: {
                settings.compressionProfile.livePhotoMode = $0
                settings.compressionProfile.preset = .custom
            }
        )
    }

    private var videoCodecBinding: Binding<VideoCompressionCodec> {
        Binding(
            get: { settings.compressionProfile.videoCodec },
            set: {
                settings.compressionProfile.videoCodec = $0
                settings.compressionProfile.preset = .custom
            }
        )
    }

    private var videoResolutionBinding: Binding<VideoMaxResolution> {
        Binding(
            get: { settings.compressionProfile.videoMaxResolution },
            set: {
                settings.compressionProfile.videoMaxResolution = $0
                settings.compressionProfile.preset = .custom
            }
        )
    }
}
