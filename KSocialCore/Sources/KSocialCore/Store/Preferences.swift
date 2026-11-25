import Foundation
import Observation

enum Appearance: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/** The user's settings, kept in UserDefaults. */
@MainActor
@Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    /**
     * Pure black instead of warm charcoal, for OLED screens, with the black
     * app icon. It applies whenever KSocial is dark, so asking for it while
     * the theme is Light switches the theme to Dark.
     */
    var midnight: Bool {
        didSet {
            defaults.set(midnight, forKey: Keys.midnight)
            if midnight && appearance == .light { appearance = .dark }
        }
    }

    var safety: SafetyPreset {
        didSet { defaults.set(safety.rawValue, forKey: Keys.safety) }
    }

    var hideVerified: Bool {
        didSet { defaults.set(hideVerified, forKey: Keys.hideVerified) }
    }

    var sort: ListSort {
        didSet { defaults.set(sort.rawValue, forKey: Keys.sort) }
    }

    private enum Keys {
        static let appearance = "appearance"
        static let midnight = "midnight"
        static let safety = "safety"
        static let hideVerified = "hideVerified"
        static let sort = "sort"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: Keys.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
        midnight = defaults.bool(forKey: Keys.midnight)
        safety = defaults.string(forKey: Keys.safety).flatMap(SafetyPreset.init(rawValue:)) ?? .balanced
        hideVerified = defaults.bool(forKey: Keys.hideVerified)
        sort = defaults.string(forKey: Keys.sort).flatMap(ListSort.init(rawValue:)) ?? .recent
    }
}
