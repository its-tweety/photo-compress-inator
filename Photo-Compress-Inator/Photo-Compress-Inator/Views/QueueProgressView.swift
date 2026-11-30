import Foundation
import SwiftUI

struct QueueProgressView: View {
    let queueViewModel: CompressionQueueViewModel
    let thumbnailService: any ThumbnailProviding
    let onRescanLibrary: () -> Void

    @State private var isLogExpanded = false

    var body: some View {
        Group {
            if queueViewModel.jobs.isEmpty {
                emptyStateView
            } else {
                VStack(spacing: 0) {
                    headerSection
                    Divider()
                    jobsList
                    if !queueViewModel.logs.isEmpty {
                        Divider()
                        logsSection
                    }
                    Divider()
                    footerSection
                }
            }
        }
        .navigationTitle("Coda compressione")
    }

    // MARK: - Stato vuoto

    private var emptyStateView: some View {
        ContentUnavailableView(
            "Nessuna compressione in coda",
            systemImage: "arrow.triangle.2.circlepath",
            description: Text("Seleziona le foto dalla libreria o usa Selezione automatica per avviare una compressione.")
        )
    }

    // MARK: - Header & Metriche

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Coda di compressione")
                    .font(.title2.weight(.semibold))

                phaseBadge

                if let profile = queueViewModel.activeProfile {
                    Text(profile.preset.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }

                Spacer()

                Text("\(queueViewModel.completedCount.formatted()) di \(queueViewModel.totalCount.formatted()) elaborati")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: queueViewModel.overallProgress)
                .progressViewStyle(.linear)

            HStack(spacing: 12) {
                MetricCard(
                    title: "Riusciti",
                    value: queueViewModel.succeededCount.formatted(),
                    tint: .green
                )
                MetricCard(
                    title: "Saltati",
                    value: queueViewModel.skippedCount.formatted(),
                    tint: .secondary
                )
                MetricCard(
                    title: "Errori",
                    value: queueViewModel.failedCount.formatted(),
                    tint: queueViewModel.failedCount > 0 ? .red : .secondary
                )
                MetricCard(
                    title: "Spazio risparmiato",
                    value: formattedSavedSummary,
                    tint: queueViewModel.totalSavedBytes > 0 ? .blue : .secondary
                )
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    @ViewBuilder
    private var phaseBadge: some View {
        switch queueViewModel.phase {
        case .idle:
            EmptyView()
        case .running:
            Label("In esecuzione", systemImage: "play.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.blue)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.blue.opacity(0.12), in: Capsule())
        case .completed:
            Label("Completata", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.12), in: Capsule())
        case .cancelled:
            Label("Annullata", systemImage: "xmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.12), in: Capsule())
        }
    }

    private var formattedSavedSummary: String {
        let saved = ByteCountFormatter.string(fromByteCount: queueViewModel.totalSavedBytes, countStyle: .file)
        guard queueViewModel.totalOriginalBytesSucceeded > 0 else {
            return saved
        }
        let pct = Int(queueViewModel.averageSavingsPercent.rounded())
        return "\(saved) (-\(pct)%)"
    }

    // MARK: - Lista Job

    private var jobsList: some View {
        List(queueViewModel.jobs) { job in
            HStack(spacing: 12) {
                AssetThumbnailView(
                    assetID: job.asset.id,
                    category: job.asset.category,
                    quality: .tableRow,
                    thumbnailService: thumbnailService,
                    contentMode: .fill
                )
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(job.asset.filename)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(job.asset.category.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                jobStatusView(for: job.status)
            }
            .padding(.vertical, 3)
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func jobStatusView(for status: CompressionJobStatus) -> some View {
        switch status {
        case .queued:
            Text("In coda")
                .font(.callout)
                .foregroundStyle(.secondary)

        case let .downloading(progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 90)
                Text("Download iCloud… \(Int((progress * 100).rounded()))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.blue)
            }

        case .compressing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Compressione HEIC…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .committing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Salvataggio e album…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case let .succeeded(_, originalBytes, compressedBytes, restoredAlbumCount, _):
            VStack(alignment: .trailing, spacing: 2) {
                let origStr = ByteCountFormatter.string(fromByteCount: originalBytes, countStyle: .file)
                let compStr = ByteCountFormatter.string(fromByteCount: compressedBytes, countStyle: .file)
                let pct = originalBytes > 0
                    ? Int(((Double(originalBytes - compressedBytes) / Double(originalBytes)) * 100.0).rounded())
                    : 0
                Text("\(origStr) → \(compStr) (-\(pct)%)")
                    .font(.callout.weight(.medium).monospacedDigit())
                    .foregroundStyle(.green)

                if restoredAlbumCount > 0 {
                    Text("\(restoredAlbumCount) album ripristinati")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

        case let .skippedAlreadyOptimized(_, _, thresholdPercent):
            Text("Saltata (già ottimizzata, < \(Int(thresholdPercent))%)")
                .font(.callout)
                .foregroundStyle(.secondary)

        case let .skippedUnsupported(reason):
            Text(reason)
                .font(.callout)
                .foregroundStyle(.secondary)

        case let .failed(message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 320, alignment: .trailing)

        case .cancelled:
            Text("Annullato")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Log Operazioni

    private var logsSection: some View {
        DisclosureGroup("Log operazioni (\(queueViewModel.logs.count))", isExpanded: $isLogExpanded) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(queueViewModel.logs) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: iconName(for: entry.level))
                                .foregroundStyle(color(for: entry.level))
                                .font(.caption)
                                .frame(width: 14)

                            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)

                            Text(entry.message)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 150)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func iconName(for level: QueueLogLevel) -> String {
        switch level {
        case .info: "info.circle"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func color(for level: QueueLogLevel) -> Color {
        switch level {
        case .info: .secondary
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }

    // MARK: - Footer & Batch Delete Sicuro

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !queueViewModel.isRunning && !queueViewModel.pendingDeletionIDs.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                    Text("I nuovi file compressi sono stati creati e verificati in libreria. Spostando gli originali in Eliminati di recente potrai comunque recuperarli per 30 giorni.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if queueViewModel.deletionState == .userCancelled {
                Text("Eliminazione annullata: gli originali sono rimasti in libreria.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if case let .failed(message) = queueViewModel.deletionState {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if case let .deleted(count) = queueViewModel.deletionState {
                HStack(spacing: 8) {
                    Image(systemName: "trash.circle.fill")
                        .foregroundStyle(.green)
                    Text("Spostati \(count.formatted()) originali in Eliminati di recente.")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                }
            }

            HStack {
                if queueViewModel.isRunning {
                    Spacer()
                    Button("Annulla coda", role: .destructive) {
                        queueViewModel.cancelQueue()
                    }
                    .buttonStyle(.bordered)
                } else {
                    if queueViewModel.pendingDeletionIDs.isEmpty {
                        Button("Pulisci riepilogo") {
                            queueViewModel.clearFinishedQueue()
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()

                    if case .deleted = queueViewModel.deletionState {
                        Button("Riscansiona libreria") {
                            onRescanLibrary()
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    if !queueViewModel.pendingDeletionIDs.isEmpty {
                        Button {
                            Task {
                                _ = await queueViewModel.executeBatchDeleteOriginals()
                            }
                        } label: {
                            if queueViewModel.deletionState == .deleting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("Sposta \(queueViewModel.pendingDeletionIDs.count.formatted()) originali in Eliminati di recente")
                            }
                        }
                        .tint(.red)
                        .buttonStyle(.borderedProminent)
                        .disabled(!queueViewModel.canDeletePendingOriginals)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
