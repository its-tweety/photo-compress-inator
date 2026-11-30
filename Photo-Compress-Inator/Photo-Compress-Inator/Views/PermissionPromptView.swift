import AppKit
import Foundation
import SwiftUI

struct PermissionPromptView: View {
    let authorizationState: LibraryAuthorizationState
    let onRequestAccess: () -> Void
    let onRefreshStatus: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: iconName)
                .font(.system(size: 52))
                .foregroundStyle(iconTint)

            VStack(spacing: 8) {
                Text(titleText)
                    .font(.title2.weight(.semibold))

                Text(descriptionText)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            actionButtons
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var iconName: String {
        switch authorizationState {
        case .notDetermined:
            "photo.on.rectangle.angled"
        case .denied:
            "lock.shield"
        case .restricted:
            "exclamationmark.shield"
        case .authorized, .limited:
            "checkmark.shield"
        }
    }

    private var iconTint: Color {
        switch authorizationState {
        case .notDetermined:
            .accentColor
        case .denied:
            .orange
        case .restricted:
            .red
        case .authorized, .limited:
            .green
        }
    }

    private var titleText: String {
        switch authorizationState {
        case .notDetermined:
            "Accesso alla libreria Foto"
        case .denied:
            "Accesso a Foto negato"
        case .restricted:
            "Accesso a Foto limitato dal sistema"
        case .authorized, .limited:
            "Accesso consentito"
        }
    }

    private var descriptionText: String {
        switch authorizationState {
        case .notDetermined:
            "Photo-Compress-Inator legge solo i metadati locali durante la scansione e non scarica file originali da iCloud."
        case .denied:
            "Per scansionare la libreria Foto, abilita l'accesso per Photo-Compress-Inator in Impostazioni di Sistema → Privacy e sicurezza → Foto."
        case .restricted:
            "L'accesso alla libreria Foto è bloccato da una policy di sistema, Tempo di utilizzo o profilo MDM e non può essere modificato dall'app."
        case .authorized, .limited:
            "Autorizzazione attiva."
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch authorizationState {
        case .notDetermined:
            Button("Consenti accesso a Foto", action: onRequestAccess)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .denied:
            HStack(spacing: 12) {
                Button("Apri Impostazioni di Sistema", action: openPhotosPrivacySettings)
                    .buttonStyle(.borderedProminent)
                Button("Ricontrolla permessi", action: onRefreshStatus)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        case .restricted, .authorized, .limited:
            EmptyView()
        }
    }

    private func openPhotosPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
