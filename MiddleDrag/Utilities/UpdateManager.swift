import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

/// Manages app updates via Sparkle framework when linked.
/// In standalone/fork builds without Sparkle, update checks are safely disabled so
/// upstream releases cannot overwrite custom per-app modifications.
/// Thread-safety: All mutable state is isolated to @MainActor to prevent data races.
@MainActor
public final class UpdateManager: NSObject {

    public static let shared = UpdateManager()

    #if canImport(Sparkle)
    private var updaterController: SPUStandardUpdaterController?
    private var isInitializing = false
    private var isInitialized = false
    private var pendingUpdateCheck = false
    #endif

    // MARK: - Preferences Keys

    private enum Keys {
        static let automaticallyChecksForUpdates = "automaticallyChecksForUpdates"
    }

    // MARK: - Public Properties

    /// Whether Sparkle auto-update is available in this build.
    public var isAvailable: Bool {
        #if canImport(Sparkle)
        return true
        #else
        return false
        #endif
    }

    /// Whether automatic update checks are enabled (opt-in, default false)
    var automaticallyChecksForUpdates: Bool {
        get {
            #if canImport(Sparkle)
            return UserDefaults.standard.object(forKey: Keys.automaticallyChecksForUpdates) as? Bool ?? false
            #else
            return false
            #endif
        }
        set {
            #if canImport(Sparkle)
            let previousValue = UserDefaults.standard.object(forKey: Keys.automaticallyChecksForUpdates) as? Bool ?? false
            UserDefaults.standard.set(newValue, forKey: Keys.automaticallyChecksForUpdates)
            updaterController?.updater.automaticallyChecksForUpdates = newValue
            if newValue && !previousValue {
                updaterController?.startUpdater()
            }
            Log.info("Auto-update checks \(newValue ? "enabled" : "disabled")", category: .app)
            #else
            _ = newValue
            #endif
        }
    }

    /// Whether an update check can be performed right now
    var canCheckForUpdates: Bool {
        #if canImport(Sparkle)
        return updaterController?.updater.canCheckForUpdates ?? false
        #else
        return false
        #endif
    }

    // MARK: - Initialization

    private override init() {
        super.init()
    }

    /// Initialize Sparkle updater asynchronously when available.
    public func initialize() {
        #if canImport(Sparkle)
        guard !isInitializing && !isInitialized else {
            Log.info("UpdateManager already initialized or initializing", category: .app)
            return
        }

        isInitializing = true

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.performInitialization()
        }
        #endif
    }

    #if canImport(Sparkle)
    private func performInitialization() {
        guard isInitializing && !isInitialized else { return }

        updaterController = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: nil
        )

        if let updater = updaterController?.updater {
            updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            if automaticallyChecksForUpdates {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    self?.updaterController?.startUpdater()
                }
            }
        }

        isInitialized = true
        isInitializing = false

        Log.info("UpdateManager initialized (auto-check: \(automaticallyChecksForUpdates))", category: .app)

        if pendingUpdateCheck {
            pendingUpdateCheck = false
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.performUpdateCheck()
            }
        }
    }
    #endif

    // MARK: - Public Methods

    /// Manually check for updates (always available via menu when Sparkle is linked).
    func checkForUpdates() {
        #if canImport(Sparkle)
        if !isInitialized {
            Log.info("Update check requested before initialization - queuing", category: .app)
            pendingUpdateCheck = true
            return
        }

        Task { @MainActor [weak self] in
            await Task.yield()
            self?.performUpdateCheck()
        }
        #else
        Log.info("Update checks are disabled in this standalone build", category: .app)
        #endif
    }

    #if canImport(Sparkle)
    private func performUpdateCheck() {
        guard let controller = updaterController else {
            Log.error("Cannot check for updates: updaterController is not initialized", category: .app)
            return
        }

        let updater = controller.updater
        if !updater.sessionInProgress {
            controller.startUpdater()
        }

        guard updater.canCheckForUpdates else {
            Log.warning("Cannot check for updates: updater is not ready", category: .app)
            return
        }

        Log.info("Manual update check triggered", category: .app)
        controller.checkForUpdates(nil)
    }
    #endif
}

#if canImport(Sparkle)
// MARK: - SPUUpdaterDelegate

extension UpdateManager: SPUUpdaterDelegate {

    nonisolated public func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        return Set()
    }

    nonisolated public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in
            Log.info("Update available: \(version)", category: .app)
        }
    }

    nonisolated public func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in
            Log.info("No updates available", category: .app)
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let errorMessage = error.localizedDescription
        Task { @MainActor in
            Log.error("Update check failed: \(errorMessage)", category: .app)
        }
    }
}
#endif
