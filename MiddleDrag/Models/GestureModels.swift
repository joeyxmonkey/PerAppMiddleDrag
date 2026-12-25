import Foundation
import AppKit
import Carbon.HIToolbox

// MARK: - Gesture State

/// Represents the current state of gesture recognition
enum GestureState: Sendable {
    case idle
    case possibleTap
    case dragging
    case waitingForRelease

    var isActive: Bool {
        switch self {
        case .dragging, .possibleTap:
            return true
        case .idle, .waitingForRelease:
            return false
        }
    }
}

// MARK: - Application Allowlist

/// Snapshot of an application's identity extracted from NSRunningApplication or an app bundle.
public struct ApplicationIdentity: Equatable, Sendable {
    public let localizedName: String?
    public let bundleIdentifier: String?
    public let executableName: String?
    public let bundleName: String?
    public let processIdentifier: pid_t?

    public init(
        localizedName: String? = nil,
        bundleIdentifier: String? = nil,
        executableName: String? = nil,
        bundleName: String? = nil,
        processIdentifier: pid_t? = nil
    ) {
        self.localizedName = Self.normalizedOptional(localizedName)
        self.bundleIdentifier = Self.normalizedOptional(bundleIdentifier)
        self.executableName = Self.normalizedOptional(executableName)
        self.bundleName = Self.normalizedOptional(bundleName)
        self.processIdentifier = processIdentifier
    }

    public init(runningApplication: NSRunningApplication) {
        let rawBundleName = runningApplication.bundleURL?.deletingPathExtension().lastPathComponent
        self.init(
            localizedName: runningApplication.localizedName,
            bundleIdentifier: runningApplication.bundleIdentifier,
            executableName: runningApplication.executableURL?.lastPathComponent,
            bundleName: rawBundleName,
            processIdentifier: runningApplication.processIdentifier
        )
    }

    /// Best human-readable name available for UI display.
    public var displayName: String {
        localizedName ?? bundleName ?? executableName ?? bundleIdentifier ?? "Unknown App"
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}

/// Represents an application allowed to use MiddleDrag gestures when per-app filtering is enabled.
/// Supports matching by bundle identifier (preferred when available) and executable/bundle name
/// (essential for apps such as Steam/Paradox games whose Info.plist leaves CFBundleIdentifier empty).
public struct AllowedApplication: Codable, Equatable, Hashable, Sendable {
    public var displayName: String
    public var bundleIdentifier: String?
    public var executableName: String?
    /// When true, the visible mouse cursor stays locked at the drag starting point
    /// while middle-drag deltas are sent (ideal for map panning / 3D cameras).
    public var lockCursorDuringDrag: Bool

    /// Default allowlist for public builds: empty until the user adds apps via the menu bar.
    /// Native macOS trackpad gestures remain untouched in all apps until configured.
    public static let defaultAllowedApplications: [AllowedApplication] = []

    /// Example preset helper showing how apps with empty CFBundleIdentifier can be matched
    /// by executable name (e.g., many Steam/game bundles).
    public static func executableMatch(
        displayName: String,
        executableName: String,
        lockCursorDuringDrag: Bool = false
    ) -> AllowedApplication {
        AllowedApplication(
            displayName: displayName,
            bundleIdentifier: nil,
            executableName: executableName,
            lockCursorDuringDrag: lockCursorDuringDrag
        )
    }

    private enum CodingKeys: String, CodingKey {
        case displayName
        case bundleIdentifier
        case executableName
        case lockCursorDuringDrag
    }

    public init(
        displayName: String,
        bundleIdentifier: String? = nil,
        executableName: String? = nil,
        lockCursorDuringDrag: Bool = false
    ) {
        let cleanedBundleID = Self.clean(bundleIdentifier)
        let cleanedExecutable = Self.clean(executableName)
        let cleanedDisplay = Self.clean(displayName)
            ?? cleanedExecutable
            ?? cleanedBundleID
            ?? "Unknown App"

        self.displayName = cleanedDisplay
        self.bundleIdentifier = cleanedBundleID
        self.executableName = cleanedExecutable
        self.lockCursorDuringDrag = lockCursorDuringDrag
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let displayName = try container.decode(String.self, forKey: .displayName)
        let bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        let executableName = try container.decodeIfPresent(String.self, forKey: .executableName)
        let lockCursorDuringDrag = try container.decodeIfPresent(Bool.self, forKey: .lockCursorDuringDrag) ?? false
        self.init(
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            executableName: executableName,
            lockCursorDuringDrag: lockCursorDuringDrag
        )
    }

    /// Build an allowlist entry from a running application.
    public static func from(runningApplication: NSRunningApplication) -> AllowedApplication {
        from(identity: ApplicationIdentity(runningApplication: runningApplication))
    }

    /// Build an allowlist entry from an ApplicationIdentity.
    public static func from(identity: ApplicationIdentity) -> AllowedApplication {
        let exec = identity.executableName ?? identity.bundleName
        return AllowedApplication(
            displayName: identity.displayName,
            bundleIdentifier: identity.bundleIdentifier,
            executableName: exec
        )
    }

    /// Build an allowlist entry from a `.app` bundle URL on disk.
    public static func from(appBundleURL url: URL) -> AllowedApplication? {
        guard let bundle = Bundle(url: url) else { return nil }
        let info = bundle.infoDictionary
        let bundleID = Self.clean(bundle.bundleIdentifier)
        let executable = Self.clean(info?["CFBundleExecutable"] as? String)
            ?? Self.clean(url.deletingPathExtension().lastPathComponent)
        let display = Self.clean(info?["CFBundleDisplayName"] as? String)
            ?? Self.clean(info?["CFBundleName"] as? String)
            ?? Self.clean(url.deletingPathExtension().lastPathComponent)
            ?? executable
            ?? bundleID
            ?? "Unknown App"

        guard bundleID != nil || executable != nil else { return nil }
        return AllowedApplication(
            displayName: display,
            bundleIdentifier: bundleID,
            executableName: executable
        )
    }

    /// Short identifier label for display in settings menus.
    public var identifierSummary: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return bundleIdentifier
        }
        if let executableName, !executableName.isEmpty {
            return executableName
        }
        return "unspecified"
    }

    /// Check whether this allowlist entry matches the given application identity.
    public func matches(_ app: ApplicationIdentity) -> Bool {
        let entryBundleID = Self.clean(bundleIdentifier)?.lowercased()
        let entryExec = Self.clean(executableName)?.lowercased()
        let appBundleID = Self.clean(app.bundleIdentifier)?.lowercased()
        let appExec = Self.clean(app.executableName)?.lowercased()
        let appBundleName = Self.clean(app.bundleName)?.lowercased()

        // If both sides have a bundle identifier, require an exact match.
        if let entryBundleID, let appBundleID {
            return entryBundleID == appBundleID
        }

        // Fall back to executable name (or bundle name when executable is missing),
        // which handles apps (such as certain games) that ship with an empty CFBundleIdentifier.
        if let entryExec {
            if let appExec, entryExec == appExec {
                return true
            }
            if let appBundleName, entryExec == appBundleName {
                return true
            }
        }

        return false
    }

    /// Returns true if two entries refer to the same application identifier.
    public func representsSameApplication(as other: AllowedApplication) -> Bool {
        let lhsBundle = Self.clean(bundleIdentifier)?.lowercased()
        let rhsBundle = Self.clean(other.bundleIdentifier)?.lowercased()
        if let lhsBundle, let rhsBundle {
            return lhsBundle == rhsBundle
        }
        let lhsExec = Self.clean(executableName)?.lowercased()
        let rhsExec = Self.clean(other.executableName)?.lowercased()
        if let lhsExec, let rhsExec {
            return lhsExec == rhsExec
        }
        return displayName.lowercased() == other.displayName.lowercased()
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Configuration

/// Configuration for gesture detection and mouse behavior
public struct GestureConfiguration: Sendable {
    // Sensitivity and smoothing
    var sensitivity: Float = 1.0
    var smoothingFactor: Float = 0.3

    // Timing thresholds
    var tapThreshold: Double = 0.15  // 150ms for tap detection
    var maxTapHoldDuration: Double = 0.5  // 500ms max hold for tap (safety check)
    var moveThreshold: Float = 0.010  // Responsive drag engagement threshold (1% of trackpad)

    // Finger requirements
    @available(
        *, deprecated, message: "Always requires exactly 3 fingers now to support Mission Control"
    )
    var requiresExactlyThreeFingers: Bool = true
    var blockSystemGestures: Bool = false

    // Feature toggles
    var middleDragEnabled: Bool = true  // Allow disabling drag while keeping tap
    var tapToClickEnabled: Bool = true  // Allow disabling tap while keeping drag

    // Velocity scaling
    var enableVelocityBoost: Bool = true
    var maxVelocityBoost: Float = 2.0

    // Performance
    var minimumMovementThreshold: Float = 0.5  // pixels

    // Palm rejection - Exclusion zone
    var exclusionZoneEnabled: Bool = false
    var exclusionZoneSize: Float = 0.15  // Bottom 15% of trackpad (normalized 0-1)

    // Palm rejection - Modifier key
    var requireModifierKey: Bool = false
    var modifierKeyType: ModifierKeyType = .shift

    // Palm rejection - Contact size filter
    var contactSizeFilterEnabled: Bool = false
    var maxContactSize: Float = 1.5  // Maximum zTotal value to include (larger = palm)

    // Window size filter - ignore small windows (menus, popups)
    var minimumWindowSizeFilterEnabled: Bool = false
    var minimumWindowWidth: CGFloat = 100  // Minimum window width in pixels
    var minimumWindowHeight: CGFloat = 100  // Minimum window height in pixels

    // Desktop filter - ignore gestures when cursor is over desktop (no window)
    var ignoreDesktop: Bool = false

    // Relift during drag - allow continuing drag with 2 fingers after lifting one
    var allowReliftDuringDrag: Bool = false

    // Title bar passthrough - pass gesture to system when cursor is over window title bar
    // This allows macOS native three-finger drag to work for window dragging
    var passThroughTitleBar: Bool = false
    var titleBarHeight: CGFloat = 28  // Height of title bar region in pixels (accounts for toolbar)

    // Per-application allowlist
    // Defaults to false in raw GestureConfiguration so standalone unit tests remain unrestricted;
    // UserPreferences enables it by default with an empty allowlist until apps are added.
    var appAllowlistEnabled: Bool = false
    var allowedApplications: [AllowedApplication] = []
    /// Fallback cursor-lock behavior when allowlist mode is disabled (per-app entries override this).
    var lockCursorDuringDrag: Bool = false

    /// Returns the matching allowlist entry for the given foreground application, if any.
    func matchingAllowedApplication(for app: ApplicationIdentity?) -> AllowedApplication? {
        guard appAllowlistEnabled, let app else { return nil }
        return allowedApplications.first { $0.matches(app) }
    }

    /// Returns true when the given foreground application is permitted to receive MiddleDrag gestures.
    func isApplicationAllowed(_ app: ApplicationIdentity?) -> Bool {
        guard appAllowlistEnabled else { return true }
        return matchingAllowedApplication(for: app) != nil
    }

    /// Effective cursor-lock setting for the given foreground application.
    func shouldLockCursorDuringDrag(for app: ApplicationIdentity?) -> Bool {
        if appAllowlistEnabled {
            return matchingAllowedApplication(for: app)?.lockCursorDuringDrag ?? false
        }
        return lockCursorDuringDrag
    }

    /// Calculate effective sensitivity based on velocity
    func effectiveSensitivity(for velocity: MTPoint) -> Float {
        guard enableVelocityBoost else { return sensitivity }

        let velocityMagnitude = abs(velocity.x) + abs(velocity.y)
        let velocityBoost = 1.0 + min(velocityMagnitude, maxVelocityBoost) * 0.5
        return sensitivity * velocityBoost
    }
}

// MARK: - Modifier Key Type

/// Types of modifier keys that can be required for gesture activation
enum ModifierKeyType: String, Codable, CaseIterable, Sendable {
    case shift
    case control
    case option
    case command

    var displayName: String {
        switch self {
        case .shift: return "⇧ Shift"
        case .control: return "⌃ Control"
        case .option: return "⌥ Option"
        case .command: return "⌘ Command"
        }
    }
}

// MARK: - Hot Key Binding

/// Persistable hotkey binding (virtual key code + modifier flags)
public struct HotKeyBinding: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    
    // Human-readable strings
    var displayString: String {
        var parts: [String] = []
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("⌘ Command") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("⌥ Option") }
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("⌃ Control") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("⇧ Shift") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined()
    }
    
    private static func keyName(for keyCode: UInt32) -> String {
        let source = CGEventSource(stateID: .hidSystemState)
        if let cgEvent = CGEvent(keyboardEventSource: source, virtualKey: UInt16(keyCode), keyDown: true),
           let nsEvent = NSEvent(cgEvent: cgEvent) {
            let chars = nsEvent.charactersIgnoringModifiers?.uppercased() ?? ""
            if !chars.isEmpty && chars.rangeOfCharacter(from: .controlCharacters) == nil {
                return chars
            }
        }
    
        // Fallback for non-pritable keys
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_Space: return "Space"
        case kVK_Tab: return "Tab"
        case kVK_Return: return "Return"
        case kVK_Delete: return "Delete"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default: return unsafe String(format: "0x%02X", keyCode)
        }
    }
}

// MARK: - User Preferences

/// User preferences that persist across app launches
public struct UserPreferences: Codable, Sendable {
    public var launchAtLogin: Bool = false
    var dragSensitivity: Double = 1.0
    var tapThreshold: Double = 0.15
    var maxTapHoldDuration: Double = 0.5  // 500ms max hold for tap
    var smoothingFactor: Double = 0.3
    @available(
        *, deprecated, message: "Always requires exactly 3 fingers now to support Mission Control"
    )
    var requiresExactlyThreeFingers: Bool = true
    var blockSystemGestures: Bool = false
    var middleDragEnabled: Bool = true  // Allow disabling drag while keeping tap
    var tapToClickEnabled: Bool = true  // Allow disabling tap while keeping drag

    // Palm rejection - Exclusion zone
    var exclusionZoneEnabled: Bool = false
    var exclusionZoneSize: Double = 0.15  // Bottom 15% of trackpad

    // Palm rejection - Modifier key
    var requireModifierKey: Bool = false
    var modifierKeyType: ModifierKeyType = .shift

    // Palm rejection - Contact size filter
    var contactSizeFilterEnabled: Bool = false
    var maxContactSize: Double = 1.5  // Maximum contact size to include

    // Window size filter - ignore small windows
    var minimumWindowSizeFilterEnabled: Bool = false
    var minimumWindowWidth: Double = 100
    var minimumWindowHeight: Double = 100

    // Desktop filter - ignore gestures when cursor is over desktop (no window)
    var ignoreDesktop: Bool = false

    // Relift during drag - allow continuing drag with 2 fingers after lifting one
    var allowReliftDuringDrag: Bool = false

    // Title bar passthrough - pass gesture to system when cursor is over window title bar
    var passThroughTitleBar: Bool = false
    var titleBarHeight: Double = 28  // Height of title bar region in pixels

    // Per-application allowlist (starts empty so native gestures stay untouched until user adds apps)
    public var appAllowlistEnabled: Bool = true
    public var allowedApplications: [AllowedApplication] = AllowedApplication.defaultAllowedApplications

    // Menu bar visibility (persisted across launches; restore via global hotkey or reopening app)
    public var showMenuBarIcon: Bool = true
    
    // Hotkey bindings
    public var toggleHotKey: HotKeyBinding = HotKeyBinding(
        keyCode: UInt32(kVK_ANSI_E),
        carbonModifiers: UInt32(cmdKey) | UInt32(optionKey)
    )
    public var menuBarHotKey: HotKeyBinding = HotKeyBinding(
        keyCode: UInt32(kVK_ANSI_M),
        carbonModifiers: UInt32(cmdKey) | UInt32(shiftKey)
    )

    /// Convert to GestureConfiguration
    public var gestureConfig: GestureConfiguration {
        return GestureConfiguration(
            sensitivity: Float(dragSensitivity),
            smoothingFactor: Float(smoothingFactor),
            tapThreshold: tapThreshold,
            maxTapHoldDuration: maxTapHoldDuration,
            requiresExactlyThreeFingers: true,  // Always true now
            blockSystemGestures: blockSystemGestures,
            middleDragEnabled: middleDragEnabled,
            tapToClickEnabled: tapToClickEnabled,
            exclusionZoneEnabled: exclusionZoneEnabled,
            exclusionZoneSize: Float(exclusionZoneSize),
            requireModifierKey: requireModifierKey,
            modifierKeyType: modifierKeyType,
            contactSizeFilterEnabled: contactSizeFilterEnabled,
            maxContactSize: Float(maxContactSize),
            minimumWindowSizeFilterEnabled: minimumWindowSizeFilterEnabled,
            minimumWindowWidth: CGFloat(minimumWindowWidth),
            minimumWindowHeight: CGFloat(minimumWindowHeight),
            ignoreDesktop: ignoreDesktop,
            allowReliftDuringDrag: allowReliftDuringDrag,
            passThroughTitleBar: passThroughTitleBar,
            titleBarHeight: CGFloat(titleBarHeight),
            appAllowlistEnabled: appAllowlistEnabled,
            allowedApplications: allowedApplications
        )
    }
}
