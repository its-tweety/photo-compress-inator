import Foundation
import Observation

@Observable
@MainActor
final class AppSettings {
    private enum StorageKey {
        static let compressionProfile = "PhotoCompressInator.compressionProfile.v1"
        static let autoSelectionRule = "PhotoCompressInator.autoSelectionRule.v1"
        static let photoConcurrency = "PhotoCompressInator.photoConcurrency.v1"
    }

    static let defaultPhotoConcurrency = 2
    static let photoConcurrencyRange = 1...4

    private let defaults: UserDefaults

    var compressionProfile: CompressionProfile {
        didSet { save(compressionProfile, forKey: StorageKey.compressionProfile) }
    }

    var autoSelectionRule: AutoSelectionRule {
        didSet { save(autoSelectionRule, forKey: StorageKey.autoSelectionRule) }
    }

    var photoConcurrency: Int {
        didSet {
            let clamped = Self.clampPhotoConcurrency(photoConcurrency)
            if photoConcurrency != clamped {
                photoConcurrency = clamped
                return
            }
            defaults.set(clamped, forKey: StorageKey.photoConcurrency)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.compressionProfile = Self.load(CompressionProfile.self, forKey: StorageKey.compressionProfile, from: defaults) ?? .conservative
        self.autoSelectionRule = Self.load(AutoSelectionRule.self, forKey: StorageKey.autoSelectionRule, from: defaults) ?? .defaultRule
        if defaults.object(forKey: StorageKey.photoConcurrency) != nil {
            self.photoConcurrency = Self.clampPhotoConcurrency(defaults.integer(forKey: StorageKey.photoConcurrency))
        } else {
            self.photoConcurrency = Self.defaultPhotoConcurrency
        }
    }

    func resetToDefaults() {
        compressionProfile = .conservative
        autoSelectionRule = .defaultRule
        photoConcurrency = Self.defaultPhotoConcurrency
    }

    private static func clampPhotoConcurrency(_ value: Int) -> Int {
        min(photoConcurrencyRange.upperBound, max(photoConcurrencyRange.lowerBound, value))
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
