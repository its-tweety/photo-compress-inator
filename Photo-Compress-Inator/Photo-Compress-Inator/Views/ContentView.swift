import AppKit
import Foundation
import SwiftUI

struct ContentView: View {
    @State private var viewModel = LibraryViewModel()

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
    }

    private var authorizedSplitView: some View {
        NavigationSplitView {
            List(selection: $viewModel.selectedCategory) {
                Section("Libreria") {
                    ForEach(MediaCategory.allCases) { category in
                        SidebarCategoryRow(
                            category: category,
                            summary: viewModel.summary(for: category)
                        )
                        .tag(category)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
        } detail: {
            VStack(spacing: 0) {
                if viewModel.authorizationState == .limited {
                    limitedAccessBanner
                }
                MediaBrowserView(viewModel: viewModel)
            }
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Label(category.title, systemImage: category.systemImage)
                    .font(.body.weight(.medium))
                Spacer()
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
