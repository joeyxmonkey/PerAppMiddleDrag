import Cocoa

// MARK: - Protocols for Dependency Injection

/// Protocol for presenting alerts and opening URLs, enabling testability
@MainActor
protocol AlertPresenter {
    func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse
    func openURL(_ url: URL)
}

/// Default implementation using NSAlert and NSWorkspace
@MainActor
class DefaultAlertPresenter: AlertPresenter {
    func runModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        return alert.runModal()
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

/// Helper for displaying alerts and dialogs
@MainActor
public class AlertHelper {

    // MARK: - Dependency Injection

    /// Injectable presenter for testing
    static var presenter: AlertPresenter = DefaultAlertPresenter()

    // MARK: - Alert Configuration (Testable)

    /// Creates and returns a configured About alert without presenting it
    static func createAboutAlert() -> NSAlert {
        let version =
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"

        let alert = NSAlert()
        alert.messageText = "PerAppMiddleDrag"
        alert.icon = NSImage(
            systemSymbolName: "hand.raised.fingers.spread", accessibilityDescription: nil)
        alert.informativeText = """
            Per-application three-finger middle-click and middle-drag for macOS.

            Version \(version)

            ✨ Features:
            • Configurable per-application allowlist (bundle ID or executable name)
            • Leaves native 3-finger Mission Control & desktop switching untouched outside allowed apps
            • Uses NSWorkspace notifications (zero polling)
            • Safely releases held synthetic mouse buttons on app switch
            • Guided Accessibility permission setup
            • Minimal CPU and memory overhead

            Based on MIT-licensed MiddleDrag by NullPointerDepressiveDisorder.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open GitHub")
        return alert
    }

    /// Creates and returns a configured Quick Setup alert without presenting it
    static func createQuickSetupAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "PerAppMiddleDrag Quick Setup"
        alert.informativeText = """
            ✅ PerAppMiddleDrag starts in allowlist mode with no apps enabled yet.

            1. Grant Accessibility permission when prompted (required to send middle-mouse events).
            2. Click the menu bar icon → Application Allowlist.
            3. Choose "Add Running App…" or "Add Application…" to enable gestures in specific apps.

            Outside permitted apps, all native macOS trackpad gestures (including
            three-finger Mission Control and desktop switching) remain untouched.

            No global trackpad settings need to be changed.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Got it!")
        alert.addButton(withTitle: "Open Trackpad Settings")
        return alert
    }

    /// Creates and returns a configured Already Optimal alert without presenting it
    static func createGestureConfigurationAlreadyOptimalAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "System Gestures Already Configured"
        alert.informativeText = """
            ✅ Your trackpad is already configured for optimal MiddleDrag compatibility!

            3-finger system gestures are disabled, allowing MiddleDrag to use three-finger gestures without conflicts.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        return alert
    }

    /// Creates and returns a configured Gesture Configuration Prompt alert without presenting it
    /// - Parameter isFirstLaunch: Whether this is shown on first launch (affects both the welcome message and the button text)
    static func createGestureConfigurationPromptAlert(isFirstLaunch: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Configure System Gestures"
        
        let introText = isFirstLaunch
            ? "Welcome to MiddleDrag! We detected that your trackpad has 3-finger gestures enabled which can conflict with MiddleDrag."
            : "MiddleDrag uses 3-finger gestures which can conflict with macOS system gestures."
        
        alert.informativeText = """
            \(introText)

            Current conflicting settings:
            \(SystemGestureHelper.describeConflictingSettings())

            Would you like to automatically:
            • Disable 3-finger system gestures
            • Enable 4-finger gestures instead

            This preserves Mission Control and Spaces functionality while freeing up 3-finger gestures for MiddleDrag.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Apply Changes")
        alert.addButton(withTitle: "Open Trackpad Settings")
        alert.addButton(withTitle: isFirstLaunch ? "Not Now" : "Cancel")
        return alert
    }

    /// Creates and returns a configured Success alert without presenting it
    static func createGestureConfigurationSuccessAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Settings Applied"
        alert.informativeText = """
            ✅ System gesture settings have been updated!

            Changes applied:
            • 3-finger Mission Control → 4-finger
            • 3-finger Spaces swipe → 4-finger

            The Dock has been restarted to apply changes.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        return alert
    }

    /// Creates and returns a configured Failure alert without presenting it
    static func createGestureConfigurationFailureAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Failed to Apply Settings"
        alert.informativeText = """
            ⚠️ Some settings could not be applied automatically.

            Please configure manually:
            1. Open System Settings → Trackpad → More Gestures
            2. Set Mission Control to "Swipe Up with Four Fingers"
            3. Set "Swipe between full-screen applications" to "Swipe Left or Right with Four Fingers"
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Trackpad Settings")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    // MARK: - URL Constants

    /// GitHub project URL
    static let gitHubURL = URL(
        string: "https://github.com/joeyxmonkey/PerAppMiddleDrag")

    /// Trackpad settings URL
    static let trackpadSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.trackpad")

    /// Accessibility settings URL
    static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    /// Creates and returns the Accessibility permission prompt alert
    static func createAccessibilityPermissionAlert() -> NSAlert {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "PerAppMiddleDrag"

        let alert = NSAlert()
        alert.messageText = "Accessibility Permission Required"
        alert.icon = NSImage(
            systemSymbolName: "lock.shield", accessibilityDescription: "Accessibility Permission")
        alert.informativeText = """
            \(appName) needs Accessibility permission to simulate middle-click and middle-drag events inside apps you allowlist.

            • Your global macOS trackpad settings are NOT changed.
            • Outside allowed apps, native 3-finger Mission Control and desktop switching remain untouched.

            Click "Open Accessibility Settings", then toggle \(appName) ON. The app will relaunch automatically once permission is granted.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Later")
        return alert
    }

    // MARK: - Public Methods (Present Alerts)

    static func showAbout() {
        let alert = createAboutAlert()
        if presenter.runModal(alert) == .alertSecondButtonReturn {
            if let url = gitHubURL {
                presenter.openURL(url)
            }
        }
    }

    static func showQuickSetup() {
        let alert = createQuickSetupAlert()
        if presenter.runModal(alert) == .alertSecondButtonReturn {
            openTrackpadSettings()
        }
    }

    /// Show dialog for configuring system gestures when they're already optimal
    static func showGestureConfigurationAlreadyOptimal() {
        let alert = createGestureConfigurationAlreadyOptimalAlert()
        _ = presenter.runModal(alert)
    }

    /// Show dialog explaining gesture conflict and offering to apply changes
    /// - Parameters:
    ///   - isFirstLaunch: Whether this is shown on first launch (affects both the welcome message and the button text)
    ///   - onDismiss: Optional callback when user dismisses without applying changes
    /// - Returns: true if user wants to apply the recommended changes
    public static func showGestureConfigurationPrompt(
        isFirstLaunch: Bool = false,
        onDismiss: (() -> Void)? = nil
    ) -> Bool {
        let alert = createGestureConfigurationPromptAlert(isFirstLaunch: isFirstLaunch)
        let response = presenter.runModal(alert)

        if response == .alertSecondButtonReturn {
            openTrackpadSettings()
            return false
        }

        if response == .alertThirdButtonReturn {
            // User dismissed (Cancel or Not Now)
            onDismiss?()
            return false
        }

        return response == .alertFirstButtonReturn
    }

    /// Show success feedback after applying changes
    public static func showGestureConfigurationSuccess() {
        let alert = createGestureConfigurationSuccessAlert()
        _ = presenter.runModal(alert)
    }

    /// Show failure feedback if changes couldn't be applied
    public static func showGestureConfigurationFailure() {
        let alert = createGestureConfigurationFailureAlert()
        if presenter.runModal(alert) == .alertFirstButtonReturn {
            openTrackpadSettings()
        }
    }

    /// Prompt the user to grant Accessibility permission and open System Settings directly.
    /// Registers the app in the Accessibility list via AXIsProcessTrustedWithOptions when accepted.
    @discardableResult
    public static func showAccessibilityPermissionPrompt() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = createAccessibilityPermissionAlert()
        let response = presenter.runModal(alert)

        if response == .alertFirstButtonReturn {
            // Trigger system registration prompt so the app appears in Privacy & Security -> Accessibility
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            openAccessibilitySettings()
            return true
        }

        return false
    }

    static func openAccessibilitySettings() {
        if let url = accessibilitySettingsURL {
            presenter.openURL(url)
        }
    }

    private static func openTrackpadSettings() {
        if let url = trackpadSettingsURL {
            presenter.openURL(url)
        }
    }
}
