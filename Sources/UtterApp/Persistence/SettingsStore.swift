import Foundation
import Observation
import UtterCore

/// UserDefaults key "settings.v1" holding the JSON blob. Saves on every change.
@MainActor
@Observable
final class SettingsStore {
    static let defaultsKey = "settings.v1"

    var settings: Settings { didSet { if settings != oldValue { save() } } }
    private let defaults: UserDefaults

    /// Decodes the stored blob over the defaults (`Settings.decode`), so fields added later keep their defaults.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = defaults.data(forKey: Self.defaultsKey).map(Settings.decode) ?? Settings()
    }

    /// Applies several changes with one save.
    func update(_ change: (inout Settings) -> Void) {
        var copy = settings
        change(&copy)
        settings = copy
    }

    private func save() {
        defaults.set(settings.encoded(), forKey: Self.defaultsKey)
    }
}
