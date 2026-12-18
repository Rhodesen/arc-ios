import UIKit

/// Central dependency & state container for Arca UIKit Shell.
/// Holds data store seam, feature flags, appearance preference, and mode switching.
@MainActor
final class ArcaEnvironment {
    static let shared = ArcaEnvironment()

    private static let appearancePreferenceKey = "arca.appearance.preference.v1"

    let featureFlags: ArcaFeatureFlags
    private(set) var store: ArcaStoreProviding
    private(set) var appearancePreference: ArcaAppearancePreference
    private var observers: [UUID: () -> Void] = [:]

    var realEngine: ArcaRealEngineControlling? {
        store as? ArcaRealEngineControlling
    }

    var isPreviewModeAvailable: Bool {
        #if ARCA_PREVIEW_MODE
        return true
        #else
        return false
        #endif
    }

    init(featureFlags: ArcaFeatureFlags = ArcaFeatureFlags()) {
        self.featureFlags = featureFlags
        if UserDefaults.standard.object(forKey: Self.appearancePreferenceKey) != nil,
           let saved = ArcaAppearancePreference(rawValue: UserDefaults.standard.integer(forKey: Self.appearancePreferenceKey)) {
            self.appearancePreference = saved
        } else {
            self.appearancePreference = .system
        }
        #if ARCA_REAL_ENGINE
        self.store = ArcaRealEngineStore()
        #elseif ARCA_PREVIEW_MODE
        self.store = ArcaDebugPreviewStore()
        #else
        self.store = ArcaLiveEmptyStore()
        #endif
        bindStore()
    }

    private func bindStore() {
        store.onChange = { [weak self] in
            self?.notifyObservers()
        }
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func setDataMode(_ mode: ArcaDataMode) {
        guard mode != store.mode else { return }
        switch mode {
        case .live:
            #if ARCA_REAL_ENGINE
            store = ArcaRealEngineStore()
            #else
            store = ArcaLiveEmptyStore()
            #endif
        case .debugPreview:
            #if ARCA_PREVIEW_MODE
            store = ArcaDebugPreviewStore()
            #elseif ARCA_REAL_ENGINE
            store = ArcaRealEngineStore()
            #else
            store = ArcaLiveEmptyStore()
            #endif
        }
        bindStore()
        store.checkConnectionOnLaunch()
        notifyObservers()
    }

    func setAppearance(_ pref: ArcaAppearancePreference, in window: UIWindow?) {
        appearancePreference = pref
        UserDefaults.standard.set(pref.rawValue, forKey: Self.appearancePreferenceKey)
        window?.overrideUserInterfaceStyle = pref.userInterfaceStyle
        notifyObservers()
    }

    private func notifyObservers() {
        for handler in observers.values {
            handler()
        }
    }
}
