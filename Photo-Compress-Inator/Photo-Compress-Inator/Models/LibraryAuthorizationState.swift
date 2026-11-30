import Foundation
import Photos

enum LibraryAuthorizationState: Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    case authorized
    case limited

    init(phStatus: PHAuthorizationStatus) {
        switch phStatus {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .authorized: self = .authorized
        case .limited: self = .limited
        @unknown default: self = .denied
        }
    }

    var canScan: Bool {
        self == .authorized || self == .limited
    }
}
