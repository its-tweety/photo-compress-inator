import AppKit
import Foundation
import SwiftUI

struct ContentView: View {
    private let thumbnailService: ThumbnailService
    private let albumResolver: AlbumResolver

    @State private var settings = AppSettings()
    @State private var viewModel: LibraryViewModel
    @State private var isInspectorPresented = true

    init() {
        let thumbs = ThumbnailService()
        self.thumbnailService = thumbs
        self.albumResolver = AlbumResolver()
        self._viewModel = State(initialValue: LibraryViewModel(thumbnailService: thumbs))
    }

    private var isBrowsingCategory: Bool {
        if case .autoSelection = viewModel.sidebarSelection {
            return false
        }
        return true
    }

    private var inspectorVisibilityBinding: Binding<Bool> {
        Binding(
            get: { isInspectorPresented && isBrowsingCategory },
            set: { isInspectorPresented = $0 }
        )
    }

    var body: some View {
        Group {
            if viewModel.authorizationState.canScan {
                authorizedSplitView
            } else {
                PermissionPromptView(
                    authorizationState: viewModel.authorizationState,
                    onRequestAccess: {
                        Task {
                            await viewModel.requestAccessAndScan()
                        }
                    },
                    onRefreshStatus: {
                        viewModel.refreshAuthorizationStatus()
                    }
                )
            }
        }
        .task {
            viewModel.handleOnAppear()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshAuthorizationStatus()
        }
        .sheet(item: $viewModel.activeReviewSession) { session in
            ReviewSheetView(
                session: session,
                initialProfile: settings.compressionProfile,
                thumbnailService: thumbnailService
            ) { confirmedAssets, chosenProfile in
                settings.compressionProfile = chosenProfile
                viewModel.handleReviewConfirmed(assets: confirmedAssets, profile: chosenProfile)
            }
            .frame(minWidth: 760, minHeight: 540)
        }
        .alert(
            "Revisione confermata",
            isPresented: Binding(
                get: { viewModel.lastConfirmedReviewNotice != nil },
                set: { if !$0 { viewModel.lastConfirmedReviewNotice = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.lastConfirmedReviewNotice = nil
            }
        } message: {
            Text(viewModel.lastConfirmedReviewNotice ?? "")
        }
    }

    private var authorizedSplitView: some View {
        NavigationSplitView {
            List(selection: $viewModel.sidebarSelection) {
                Section("Libreria") {
                    ForEach(MediaCategory.allCases) { category in
                        SidebarCategoryRow(
                            category: category,
                            summary: viewModel.summary(for: category),
                            checkedCount: viewModel.checkedCount(for: category)
                        )
                        .tag(SidebarDestination.category(category))
                    }
                }

                Section("Strumenti") {
                    Label("Selezione automatica", systemImage: "wand.and.stars")
                        .font(.body.weight(.medium))
                        .padding(.vertical, 2)
                        .tag(SidebarDestination.autoSelection)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 255, max: 300)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
        } detail: {
            detailContent
                .inspector(isPresented: inspectorVisibilityBinding) {
                    InspectorView(
                        viewModel: viewModel,
                        thumbnailService: thumbnailService,
                        albumResolver: albumResolver
                    )
                    .inspectorColumnWidth(min: 270, ideal: 310, max: 380)
                }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        VStack(spacing: 0) {
            if viewModel.authorizationState == .limited {
                limitedAccessBanner
            }

            switch viewModel.sidebarSelection {
            case .autoSelection:
                AutoSelectionView(viewModel: viewModel, settings: settings)
            case .category, .none:
                MediaBrowserView(
                    viewModel: viewModel,
                    thumbnailService: thumbnailService,
                    isInspectorPresented: $isInspectorPresented
                )
            }
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !viewModel.checkedAssetIDs.isEmpty {
                Divider()
                HStack(spacing: 6) {
                    let checkedBytes = ByteCountFormatter.string(fromByteCount: viewModel.checkedTotalBytes, countStyle: .file)
                    Text("\(viewModel.checkedAssetIDs.count.formatted()) spuntati · \(checkedBytes)")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Button("Rivedi…") {
                        viewModel.openManualReview()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }

            Divider()

            HStack {
                Text("Totale")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(viewModel.totalAssetCount.formatted()) elementi")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Spazio stimato")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formattedTotalBytes)
                    .font(.caption.weight(.medium).monospacedDigit())
            }

            if viewModel.isScanning {
                if let fraction = viewModel.scanProgressFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var limitedAccessBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("Accesso limitato: stai visualizzando solo gli elementi selezionati.")
                .font(.callout)
            Spacer()
            Button("Impostazioni di Sistema") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.link)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    private var formattedTotalBytes: String {
        let formatted = ByteCountFormatter.string(fromByteCount: viewModel.totalEstimatedBytes, countStyle: .file)
        return viewModel.hasEstimatedSizes ? "~\(formatted)" : formatted
    }
}

private struct SidebarCategoryRow: View {
    let category: MediaCategory
    let summary: CategorySummary
    let checkedCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Label(category.title, systemImage: category.systemImage)
                    .font(.body.weight(.medium))
                Spacer()
                if checkedCount > 0 {
                    Text(checkedCount.formatted())
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor, in: Capsule())
                }
                Text(summary.totalCount.formatted())
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text(formattedCategoryBytes)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if summary.excludedCount > 0 {
                    Spacer()
                    Text("\(summary.excludedCount.formatted()) esclusi")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var formattedCategoryBytes: String {
        let formatted = ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file)
        return summary.hasEstimatedSizes ? "~\(formatted)" : formatted
    }
}
