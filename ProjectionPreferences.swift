import Foundation
import Combine

/// Local projection window for available-balance. Stored in UserDefaults (no cloud prefs).
@MainActor
final class ProjectionPreferences: ObservableObject {
    static let shared = ProjectionPreferences()
    static let windowDaysKey = "projectionWindowDays"
    static let allowedWindows = [14, 30, 60, 90]

    @Published var windowDays: Int {
        didSet {
            UserDefaults.standard.set(windowDays, forKey: Self.windowDaysKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        let stored = defaults.integer(forKey: Self.windowDaysKey)
        windowDays = Self.allowedWindows.contains(stored) ? stored : 30
    }
}
