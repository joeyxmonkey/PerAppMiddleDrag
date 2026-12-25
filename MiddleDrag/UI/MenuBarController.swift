import Cocoa
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Manages the menu bar UI and user interactions
@MainActor
public class MenuBarController: NSObject, NSMenuDelegate {

    // MARK: - Properties

    private struct StatusItemBox: @unchecked Sendable {
        let value: NSStatusItem
    }

    private var statusItemStorage: StatusItemBox?
    private var statusItem: NSStatusItem! {
        get { statusItemStorage?.value }
        set { statusItemStorage = newValue.map(StatusItemBox.init(value:)) }
    }
    private weak var multitouchManager: MultitouchManager?
    private var preferences: UserPreferences
    private(set) var isMenuBarVisible = true
    private weak var runningAppsSubmenu: NSMenu?
    private weak var sensitivityLabel: NSTextField?
    private weak var sensitivitySlider: NSSlider?
    private weak var smoothingLabel: NSTextField?
    private weak var smoothingSlider: NSSlider?

    // Menu item tags for easy reference
    private enum MenuItemTag: Int {
        case enabled = 1
        case launchAtLogin = 2
        case middleDrag = 3
        case tapToClick = 4
        case appAllowlist = 5
    }

    // MARK: - Initialization

    public init(multitouchManager: MultitouchManager, preferences: UserPreferences) {
        self.multitouchManager = multitouchManager
        self.preferences = preferences
        super.init()

        setupStatusItem()

        // Listen for late device connections (e.g., Bluetooth trackpad connecting after boot)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceDidConnect),
            name: .middleDragDeviceConnected,
            object: nil
        )

        // Listen for polling timeout (no device found within time limit)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pollingDidTimeout),
            name: .middleDragPollingTimedOut,
            object: nil
        )

        // Listen for foreground application changes (from NSWorkspace notifications)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(foregroundAppDidChange),
            name: .middleDragForegroundAppChanged,
            object: nil
        )
    }

    deinit {
        let statusItemToRemove = statusItemStorage

        if Thread.isMainThread {
            if let statusItemToRemove {
                NSStatusBar.system.removeStatusItem(statusItemToRemove.value)
            }
            return
        }

        DispatchQueue.main.async {
            if let statusItemToRemove {
                NSStatusBar.system.removeStatusItem(statusItemToRemove.value)
            }
        }
    }

    // MARK: - Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if statusItem.button != nil {
            updateStatusIcon(enabled: multitouchManager?.isEnabled ?? false)
        }

        buildMenu()

        // Respect saved menu bar visibility across launches (keep visible if Accessibility isn't granted yet)
        let shouldShow = preferences.showMenuBarIcon || !AXIsProcessTrusted()
        isMenuBarVisible = shouldShow
        statusItem.isVisible = shouldShow
    }

    func updateStatusIcon(enabled: Bool) {
        guard let button = statusItem.button else { return }

        let pausedForApp = enabled
            && preferences.appAllowlistEnabled
            && (multitouchManager?.isForegroundAppAllowed == false)
        let iconName: String
        let targetAlpha: CGFloat
        if !enabled {
            iconName = "hand.raised.slash"
            targetAlpha = 1.0
        } else if pausedForApp {
            iconName = "hand.raised"
            targetAlpha = 0.65
        } else {
            iconName = "hand.raised.fingers.spread"
            targetAlpha = 1.0
        }

        button.image = NSImage(systemSymbolName: iconName, accessibilityDescription: "MiddleDrag")
        button.image?.isTemplate = true

        // Animate the change and settle at the target alpha
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            button.animator().alphaValue = targetAlpha * 0.7
        }, completionHandler: {
            // Ensure mutation happens on the main actor
            Task { @MainActor in
                button.alphaValue = targetAlpha
            }
        })
    }

    // MARK: - Menu Building

    func buildMenu() {
        let menu = NSMenu()

        // Status
        menu.addItem(createStatusItem())
        if !AXIsProcessTrusted() {
            menu.addItem(
                createMenuItem(
                    title: "Grant Accessibility Permission…",
                    action: #selector(requestAccessibilityPermission)
                )
            )
        }
        menu.addItem(NSMenuItem.separator())

        // Enable/Disable
        menu.addItem(createEnabledItem())
        menu.addItem(createTapToClickItem())
        menu.addItem(createMiddleDragItem())
        menu.addItem(NSMenuItem.separator())

        // Per-Application Allowlist
        menu.addItem(createApplicationAllowlistMenu())
        menu.addItem(NSMenuItem.separator())

        // Settings
        menu.addItem(createSensitivityMenu())
        menu.addItem(createAdvancedMenu())
        menu.addItem(NSMenuItem.separator())

        // App items
        menu.addItem(createMenuItem(title: "About PerAppMiddleDrag", action: #selector(showAbout)))
        menu.addItem(createLaunchAtLoginItem())
        #if canImport(Sparkle)
        menu.addItem(createCheckForUpdatesItem())
        menu.addItem(createAutoUpdateItem())
        #endif
        menu.addItem(NSMenuItem.separator())

        // Actions
        menu.addItem(createMenuItem(title: "Quick Setup", action: #selector(showQuickSetup)))
        menu.addItem(
            createMenuItem(
                title: "Hide Menu Bar Icon (\(preferences.menuBarHotKey.displayString) or Spotlight to restore)",
                action: #selector(hideMenuBarIcon)
            )
        )
        menu.addItem(createMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))

        statusItem.menu = menu
    }

    private func createStatusItem() -> NSMenuItem {
        let isEnabled = multitouchManager?.isEnabled ?? false
        let isPolling = multitouchManager?.isPollingForDevices ?? false
        let isAllowed = multitouchManager?.isForegroundAppAllowed ?? true
        let activeAppName = multitouchManager?.currentForegroundApp?.displayName
        let title: String
        if !AXIsProcessTrusted() {
            title = "Permission Required — Accessibility"
        } else if isPolling {
            title = "Waiting for Trackpad…"
        } else if !isEnabled {
            title = "PerAppMiddleDrag Disabled"
        } else if preferences.appAllowlistEnabled && !isAllowed {
            if preferences.allowedApplications.isEmpty {
                title = "No Apps Allowed — Add via Allowlist"
            } else if let activeAppName {
                title = "Paused — \(activeAppName) (Native Gestures)"
            } else {
                title = "Paused — App Not Allowed"
            }
        } else if preferences.appAllowlistEnabled, let activeAppName {
            title = "Active for \(activeAppName)"
        } else {
            title = "PerAppMiddleDrag Active"
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func createApplicationAllowlistMenu() -> NSMenuItem {
        let rootItem = NSMenuItem(title: "Application Allowlist", action: nil, keyEquivalent: "")
        rootItem.tag = MenuItemTag.appAllowlist.rawValue
        let submenu = NSMenu()

        let toggleItem = NSMenuItem(
            title: "Restrict to Allowed Apps",
            action: #selector(toggleAppAllowlistEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = preferences.appAllowlistEnabled ? .on : .off
        submenu.addItem(toggleItem)

        submenu.addItem(NSMenuItem.separator())

        let headerTitle = preferences.allowedApplications.isEmpty
            ? "Allowed Apps: (None)"
            : "Allowed Apps:"
        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        submenu.addItem(headerItem)

        for (index, app) in preferences.allowedApplications.enumerated() {
            let lockBadge = app.lockCursorDuringDrag ? " • Cursor Locked" : ""
            let entryTitle = "\(app.displayName) (\(app.identifierSummary))\(lockBadge)"
            let entryItem = NSMenuItem(title: entryTitle, action: nil, keyEquivalent: "")
            let entrySubmenu = NSMenu()

            if let bundleID = app.bundleIdentifier {
                let idItem = NSMenuItem(title: "Bundle ID: \(bundleID)", action: nil, keyEquivalent: "")
                idItem.isEnabled = false
                entrySubmenu.addItem(idItem)
            }
            if let execName = app.executableName {
                let execItem = NSMenuItem(title: "Executable: \(execName)", action: nil, keyEquivalent: "")
                execItem.isEnabled = false
                entrySubmenu.addItem(execItem)
            }
            entrySubmenu.addItem(NSMenuItem.separator())

            let lockCursorItem = NSMenuItem(
                title: "Lock Cursor During Drag",
                action: #selector(toggleLockCursorForApplication(_:)),
                keyEquivalent: ""
            )
            lockCursorItem.target = self
            lockCursorItem.state = app.lockCursorDuringDrag ? .on : .off
            lockCursorItem.representedObject = index
            entrySubmenu.addItem(lockCursorItem)

            entrySubmenu.addItem(NSMenuItem.separator())

            let removeItem = NSMenuItem(
                title: "Remove \"\(app.displayName)\"",
                action: #selector(removeAllowedApplication(_:)),
                keyEquivalent: ""
            )
            removeItem.target = self
            removeItem.representedObject = index
            entrySubmenu.addItem(removeItem)

            entryItem.submenu = entrySubmenu
            submenu.addItem(entryItem)
        }

        submenu.addItem(NSMenuItem.separator())

        // Dynamically populated only when opened (zero background polling)
        let runningItem = NSMenuItem(title: "Add Running App…", action: nil, keyEquivalent: "")
        let runningSubmenu = NSMenu()
        runningSubmenu.delegate = self
        self.runningAppsSubmenu = runningSubmenu
        runningItem.submenu = runningSubmenu
        submenu.addItem(runningItem)

        let browseItem = NSMenuItem(
            title: "Add Application…",
            action: #selector(addApplicationFromPanel),
            keyEquivalent: ""
        )
        browseItem.target = self
        submenu.addItem(browseItem)

        let clearItem = NSMenuItem(
            title: "Clear Allowlist",
            action: #selector(clearAllowlist),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.isEnabled = !preferences.allowedApplications.isEmpty
        submenu.addItem(clearItem)

        rootItem.submenu = submenu
        return rootItem
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === runningAppsSubmenu else { return }
        menu.removeAllItems()

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSWorkspace.shared.runningApplications
            .filter { app in
                app.activationPolicy == .regular
                    && app.processIdentifier != ownPID
                    && !app.isTerminated
            }
            .map(ApplicationIdentity.init(runningApplication:))
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

        var seen: [AllowedApplication] = []
        for identity in runningApps {
            let candidate = AllowedApplication.from(identity: identity)
            if seen.contains(where: { $0.representsSameApplication(as: candidate) }) {
                continue
            }
            seen.append(candidate)

            let alreadyAllowed = preferences.allowedApplications.contains {
                $0.representsSameApplication(as: candidate)
            }
            let title = "\(candidate.displayName) (\(candidate.identifierSummary))"
            let item = NSMenuItem(
                title: title,
                action: alreadyAllowed ? nil : #selector(addRunningApplication(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.state = alreadyAllowed ? .on : .off
            item.isEnabled = !alreadyAllowed
            item.representedObject = candidate
            menu.addItem(item)
        }

        if menu.items.isEmpty {
            let emptyItem = NSMenuItem(title: "No running applications", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        }
    }

    private func createEnabledItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "e")
        item.target = self  // IMPORTANT: Set target
        item.state = (multitouchManager?.isEnabled ?? false) ? .on : .off
        item.tag = MenuItemTag.enabled.rawValue
        return item
    }

    private func createMiddleDragItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Drag", action: #selector(toggleMiddleDrag), keyEquivalent: "")
        item.target = self
        let isMainEnabled = multitouchManager?.isEnabled ?? false
        // Only show checkmark and enable if main toggle is on
        item.isEnabled = isMainEnabled
        item.state = (isMainEnabled && preferences.middleDragEnabled) ? .on : .off
        item.tag = MenuItemTag.middleDrag.rawValue
        return item
    }

    private func createTapToClickItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Tap to Click", action: #selector(toggleTapToClick), keyEquivalent: "")
        item.target = self
        let isMainEnabled = multitouchManager?.isEnabled ?? false
        item.isEnabled = isMainEnabled
        item.state = (isMainEnabled && preferences.tapToClickEnabled) ? .on : .off
        item.tag = MenuItemTag.tapToClick.rawValue
        return item
    }

    private func createLaunchAtLoginItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        item.target = self  // IMPORTANT: Set target
        item.state = preferences.launchAtLogin ? .on : .off
        item.tag = MenuItemTag.launchAtLogin.rawValue
        return item
    }

    private func createCheckForUpdatesItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        item.target = self
        return item
    }

    private func createAutoUpdateItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Automatically Check for Updates", action: #selector(toggleAutoUpdate), keyEquivalent: "")
        item.target = self
        item.state = UpdateManager.shared.automaticallyChecksForUpdates ? .on : .off
        return item
    }

    private func createMenuItem(title: String, action: Selector, keyEquivalent: String = "")
        -> NSMenuItem
    {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self  // IMPORTANT: Set target
        return item
    }

    private func createSensitivityMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Drag Sensitivity & Smoothing", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        // Interactive Sensitivity Slider
        let sliderContainer = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 52))
        let label = NSTextField(labelWithString: formatSensitivityLabel(preferences.dragSensitivity))
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.frame = NSRect(x: 16, y: 29, width: 192, height: 16)
        sliderContainer.addSubview(label)
        self.sensitivityLabel = label

        let slider = NSSlider(
            value: preferences.dragSensitivity,
            minValue: 0.1,
            maxValue: 3.0,
            target: self,
            action: #selector(sensitivitySliderChanged(_:))
        )
        slider.isContinuous = true
        slider.frame = NSRect(x: 16, y: 6, width: 192, height: 20)
        sliderContainer.addSubview(slider)
        self.sensitivitySlider = slider

        let sliderItem = NSMenuItem()
        sliderItem.view = sliderContainer
        submenu.addItem(sliderItem)

        // Interactive Smoothing Slider
        let smoothContainer = NSView(frame: NSRect(x: 0, y: 0, width: 224, height: 52))
        let smoothLabel = NSTextField(labelWithString: formatSmoothingLabel(preferences.smoothingFactor))
        smoothLabel.font = .systemFont(ofSize: 12, weight: .medium)
        smoothLabel.frame = NSRect(x: 16, y: 29, width: 192, height: 16)
        smoothContainer.addSubview(smoothLabel)
        self.smoothingLabel = smoothLabel

        let smoothSlider = NSSlider(
            value: preferences.smoothingFactor,
            minValue: 0.0,
            maxValue: 0.75,
            target: self,
            action: #selector(smoothingSliderChanged(_:))
        )
        smoothSlider.isContinuous = true
        smoothSlider.frame = NSRect(x: 16, y: 6, width: 192, height: 20)
        smoothContainer.addSubview(smoothSlider)
        self.smoothingSlider = smoothSlider

        let smoothItem = NSMenuItem()
        smoothItem.view = smoothContainer
        submenu.addItem(smoothItem)

        submenu.addItem(NSMenuItem.separator())

        let presetsHeader = NSMenuItem(title: "Sensitivity Presets:", action: nil, keyEquivalent: "")
        presetsHeader.isEnabled = false
        submenu.addItem(presetsHeader)

        let sensitivities: [(String, Float)] = [
            ("Very Slow (0.25x)", 0.25),
            ("Slow (0.5x)", 0.5),
            ("Precision (0.75x)", 0.75),
            ("Normal (1.0x)", 1.0),
            ("Fast (1.5x)", 1.5),
            ("Very Fast (2.0x)", 2.0),
            ("Ultra (3.0x)", 3.0),
        ]

        for (title, value) in sensitivities {
            let menuItem = NSMenuItem(
                title: title, action: #selector(setSensitivity(_:)), keyEquivalent: "")
            menuItem.target = self  // IMPORTANT: Set target
            menuItem.representedObject = value
            if abs(Float(preferences.dragSensitivity) - value) < 0.02 {
                menuItem.state = .on
            }
            submenu.addItem(menuItem)
        }

        item.submenu = submenu
        return item
    }

    private func formatSensitivityLabel(_ value: Double) -> String {
        unsafe String(format: "Sensitivity: %.2fx", value)
    }

    private func formatSmoothingLabel(_ value: Double) -> String {
        let pct = Int((value * 100).rounded())
        return "Smoothing: \(pct)%"
    }

    private func createAdvancedMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        // Add system gesture configuration option
        let gestureItem = NSMenuItem(
            title: "Configure System Gestures...",
            action: #selector(configureSystemGestures),
            keyEquivalent: ""
        )
        gestureItem.target = self
        submenu.addItem(gestureItem)

        submenu.addItem(NSMenuItem.separator())

        // Palm Rejection section
        submenu.addItem(createPalmRejectionMenu())

        submenu.addItem(NSMenuItem.separator())

        // Minimum Window Size section (separate from palm rejection as it's window-based)
        let windowSizeItem = createAdvancedMenuItem(
            title: "Ignore Small Windows",
            isOn: preferences.minimumWindowSizeFilterEnabled,
            action: #selector(toggleMinimumWindowSizeFilter)
        )
        submenu.addItem(windowSizeItem)

        // Window size threshold options (only shown when enabled)
        if preferences.minimumWindowSizeFilterEnabled {
            let sizes: [(String, Double)] = [
                ("Very Small (50px)", 50),
                ("Small (100px)", 100),
                ("Medium (200px)", 200),
                ("Large (300px)", 300),
            ]

            for (title, value) in sizes {
                let sizeItem = NSMenuItem(
                    title: "    \(title)", action: #selector(setMinimumWindowSize(_:)),
                    keyEquivalent: "")
                sizeItem.target = self
                sizeItem.representedObject = value
                if abs(preferences.minimumWindowWidth - value) < 0.01 {
                    sizeItem.state = .on
                }
                submenu.addItem(sizeItem)
            }
        }

        // Ignore Desktop option (suppress gestures when cursor is over desktop)
        let ignoreDesktopItem = createAdvancedMenuItem(
            title: "Ignore Desktop",
            isOn: preferences.ignoreDesktop,
            action: #selector(toggleIgnoreDesktop)
        )
        submenu.addItem(ignoreDesktopItem)

        // Window Bar Drag - pass through gestures when cursor is over title bar
        // Allows macOS native three-finger drag to work for window dragging
        let windowBarDragItem = createAdvancedMenuItem(
            title: "Window Bar Drag",
            isOn: preferences.passThroughTitleBar,
            action: #selector(toggleWindowBarDrag)
        )
        submenu.addItem(windowBarDragItem)

        submenu.addItem(NSMenuItem.separator())

        // Relift during drag - Linux-style text selection
        submenu.addItem(
            createAdvancedMenuItem(
                title: "Allow Relift During Drag",
                isOn: preferences.allowReliftDuringDrag,
                action: #selector(toggleAllowReliftDuringDrag)
            ))

        submenu.addItem(NSMenuItem.separator())
        
        // Emergency release for stuck drags
        let forceReleaseItem = NSMenuItem(
            title: "Force Release Stuck Drag",
            action: #selector(forceReleaseStuckDrag),
            keyEquivalent: ""
        )
        forceReleaseItem.target = self
        submenu.addItem(forceReleaseItem)
        
        submenu.addItem(NSMenuItem.separator())

        // Hotkey rebinding
        let hotkeyItem = NSMenuItem(
            title: "Change Toggle Hotkey (\(preferences.toggleHotKey.displayString))…",
            action: #selector(rebindToggleHotKey),
            keyEquivalent: ""
        )
        hotkeyItem.target = self
        submenu.addItem(hotkeyItem)

        let menuBarHotkeyItem = NSMenuItem(
            title: "Change Menu Bar Hotkey (\(preferences.menuBarHotKey.displayString))…",
            action: #selector(rebindMenuBarHotKey),
            keyEquivalent: ""
        )
        menuBarHotkeyItem.target = self
        submenu.addItem(menuBarHotkeyItem)

        #if canImport(Sentry)
        submenu.addItem(NSMenuItem.separator())

        // Telemetry section header
        let telemetryHeader = NSMenuItem(
            title: "Help Improve MiddleDrag:", action: nil, keyEquivalent: "")
        telemetryHeader.isEnabled = false
        submenu.addItem(telemetryHeader)

        // Crash reporting (only sends on crash)
        submenu.addItem(
            createAdvancedMenuItem(
                title: "Send Crash Reports",
                isOn: CrashReporter.shared.isEnabled,
                action: #selector(toggleCrashReporting)
            ))

        // Performance monitoring (sends during use)
        submenu.addItem(
            createAdvancedMenuItem(
                title: "Send Performance Data",
                isOn: CrashReporter.shared.performanceMonitoringEnabled,
                action: #selector(togglePerformanceMonitoring)
            ))
        #endif

        item.submenu = submenu
        return item
    }

    private func createPalmRejectionMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Palm Rejection", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        // Exclusion Zone section
        let exclusionItem = createAdvancedMenuItem(
            title: "Exclusion Zone",
            isOn: preferences.exclusionZoneEnabled,
            action: #selector(toggleExclusionZone)
        )
        submenu.addItem(exclusionItem)

        // Exclusion zone size options (only shown when enabled)
        if preferences.exclusionZoneEnabled {
            let sizes: [(String, Double)] = [
                ("10% (Small)", 0.10),
                ("15% (Default)", 0.15),
                ("20% (Medium)", 0.20),
                ("25% (Large)", 0.25),
            ]

            for (title, value) in sizes {
                let sizeItem = NSMenuItem(
                    title: "    \(title)", action: #selector(setExclusionZoneSize(_:)),
                    keyEquivalent: "")
                sizeItem.target = self
                sizeItem.representedObject = value
                if abs(preferences.exclusionZoneSize - value) < 0.01 {
                    sizeItem.state = .on
                }
                submenu.addItem(sizeItem)
            }
        }

        submenu.addItem(NSMenuItem.separator())

        // Modifier Key section
        let modifierItem = createAdvancedMenuItem(
            title: "Require Modifier Key",
            isOn: preferences.requireModifierKey,
            action: #selector(toggleRequireModifierKey)
        )
        submenu.addItem(modifierItem)

        // Modifier key options (only shown when enabled)
        if preferences.requireModifierKey {
            for keyType in ModifierKeyType.allCases {
                let keyItem = NSMenuItem(
                    title: "    \(keyType.displayName)", action: #selector(setModifierKeyType(_:)),
                    keyEquivalent: "")
                keyItem.target = self
                keyItem.representedObject = keyType.rawValue
                if preferences.modifierKeyType == keyType {
                    keyItem.state = .on
                }
                submenu.addItem(keyItem)
            }
        }

        submenu.addItem(NSMenuItem.separator())

        // Contact Size Filter section
        let contactSizeItem = createAdvancedMenuItem(
            title: "Filter Large Contacts",
            isOn: preferences.contactSizeFilterEnabled,
            action: #selector(toggleContactSizeFilter)
        )
        submenu.addItem(contactSizeItem)

        // Contact size threshold options (only shown when enabled)
        if preferences.contactSizeFilterEnabled {
            let thresholds: [(String, Double)] = [
                ("Strict (1.0)", 1.0),
                ("Normal (1.5)", 1.5),
                ("Lenient (2.0)", 2.0),
            ]

            for (title, value) in thresholds {
                let thresholdItem = NSMenuItem(
                    title: "    \(title)", action: #selector(setContactSizeThreshold(_:)),
                    keyEquivalent: "")
                thresholdItem.target = self
                thresholdItem.representedObject = value
                if abs(preferences.maxContactSize - value) < 0.01 {
                    thresholdItem.state = .on
                }
                submenu.addItem(thresholdItem)
            }
        }

        item.submenu = submenu
        return item
    }

    private func createAdvancedMenuItem(title: String, isOn: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self  // IMPORTANT: Set target
        item.state = isOn ? .on : .off
        return item
    }

    // MARK: - Actions

    @objc func deviceDidConnect() {
        let isEnabled = multitouchManager?.isEnabled ?? false
        updateStatusIcon(enabled: isEnabled)
        buildMenu()
    }

    @objc func pollingDidTimeout() {
        updateStatusIcon(enabled: false)
        buildMenu()
    }

    @objc func foregroundAppDidChange() {
        let isEnabled = multitouchManager?.isEnabled ?? false
        updateStatusIcon(enabled: isEnabled)
        buildMenu()
    }

    @objc func requestAccessibilityPermission() {
        AlertHelper.showAccessibilityPermissionPrompt()
    }

    // MARK: - Application Allowlist Actions

    @objc func toggleAppAllowlistEnabled() {
        preferences.appAllowlistEnabled.toggle()
        applyAllowlistPreferences()
    }

    @objc func addRunningApplication(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? AllowedApplication else { return }
        addAllowedApplication(app)
    }

    @objc func addApplicationFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Allow Application"
        panel.message = "Choose an application bundle to enable PerAppMiddleDrag gestures inside it."
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let app = AllowedApplication.from(appBundleURL: url) else {
            let alert = NSAlert()
            alert.messageText = "Could Not Read Application"
            alert.informativeText = "The selected bundle did not contain a valid identifier or executable name."
            alert.alertStyle = .warning
            alert.runModal()
            return
        }
        addAllowedApplication(app)
    }

    @objc func toggleLockCursorForApplication(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int else { return }
        toggleLockCursor(at: index)
    }

    func toggleLockCursor(at index: Int) {
        guard preferences.allowedApplications.indices.contains(index) else { return }
        preferences.allowedApplications[index].lockCursorDuringDrag.toggle()
        applyAllowlistPreferences()
    }

    @objc func removeAllowedApplication(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int,
              preferences.allowedApplications.indices.contains(index)
        else { return }
        preferences.allowedApplications.remove(at: index)
        applyAllowlistPreferences()
    }

    @objc func clearAllowlist() {
        preferences.appAllowlistEnabled = true
        preferences.allowedApplications = []
        applyAllowlistPreferences()
    }

    func addAllowedApplication(_ app: AllowedApplication) {
        guard !preferences.allowedApplications.contains(where: { $0.representsSameApplication(as: app) }) else {
            return
        }
        preferences.allowedApplications.append(app)
        applyAllowlistPreferences()
    }

    private func applyAllowlistPreferences() {
        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.appAllowlistEnabled = preferences.appAllowlistEnabled
        config.allowedApplications = preferences.allowedApplications
        multitouchManager?.updateConfiguration(config)

        updateStatusIcon(enabled: multitouchManager?.isEnabled ?? false)
        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc public func toggleEnabled() {
        multitouchManager?.toggleEnabled()
        let isEnabled = multitouchManager?.isEnabled ?? false

        if let item = statusItem.menu?.item(withTag: MenuItemTag.enabled.rawValue) {
            item.state = isEnabled ? .on : .off
        }

        updateStatusIcon(enabled: isEnabled)
        buildMenu()  // Rebuild to update status text
    }

    @objc func toggleMiddleDrag() {
        preferences.middleDragEnabled.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.middleDragEnabled = preferences.middleDragEnabled
        multitouchManager?.updateConfiguration(config)

        if let item = statusItem.menu?.item(withTag: MenuItemTag.middleDrag.rawValue) {
            item.state = preferences.middleDragEnabled ? .on : .off
        }

        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleTapToClick() {
        preferences.tapToClickEnabled.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.tapToClickEnabled = preferences.tapToClickEnabled
        multitouchManager?.updateConfiguration(config)

        if let item = statusItem.menu?.item(withTag: MenuItemTag.tapToClick.rawValue) {
            item.state = preferences.tapToClickEnabled ? .on : .off
        }

        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func sensitivitySliderChanged(_ sender: NSSlider) {
        let snapped = (sender.doubleValue * 20.0).rounded() / 20.0
        let clamped = max(0.1, min(3.0, snapped))
        applySensitivity(clamped, updateSlider: false)
    }

    @objc func smoothingSliderChanged(_ sender: NSSlider) {
        let snapped = (sender.doubleValue * 20.0).rounded() / 20.0
        let clamped = max(0.0, min(0.75, snapped))
        preferences.smoothingFactor = clamped
        smoothingLabel?.stringValue = formatSmoothingLabel(clamped)

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.smoothingFactor = Float(clamped)
        multitouchManager?.updateConfiguration(config)

        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func setSensitivity(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Float else { return }

        if let menu = unsafe sender.menu {
            for item in menu.items {
                if item.action == #selector(setSensitivity(_:)) {
                    item.state = item == sender ? .on : .off
                }
            }
        }

        applySensitivity(Double(value), updateSlider: true)
    }

    private func applySensitivity(_ value: Double, updateSlider: Bool) {
        preferences.dragSensitivity = value
        sensitivityLabel?.stringValue = formatSensitivityLabel(value)
        if updateSlider {
            sensitivitySlider?.doubleValue = value
        }

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.sensitivity = Float(value)
        multitouchManager?.updateConfiguration(config)

        if let menu = unsafe sensitivitySlider?.enclosingMenuItem?.menu {
            for item in menu.items {
                if item.action == #selector(setSensitivity(_:)),
                   let preset = item.representedObject as? Float
                {
                    item.state = abs(Float(value) - preset) < 0.02 ? .on : .off
                }
            }
        }

        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func configureSystemGestures() {
        // Check if settings are already optimal
        if !SystemGestureHelper.hasConflictingSettings() {
            AlertHelper.showGestureConfigurationAlreadyOptimal()
            return
        }

        // Show prompt and apply if user confirms
        if AlertHelper.showGestureConfigurationPrompt() {
            if SystemGestureHelper.applyRecommendedSettings() {
                AlertHelper.showGestureConfigurationSuccess()
            } else {
                AlertHelper.showGestureConfigurationFailure()
            }
        }
    }
    
    @objc func rebindToggleHotKey() {
        showHotKeyRecorderPanel(
            title: "Toggle MiddleDrag Hotkey",
            current: preferences.toggleHotKey
        ) { [weak self] newBinding in
            guard let self else { return }
            self.preferences.toggleHotKey = newBinding
            NotificationCenter.default.post(name: .preferencesChanged, object: self.preferences)
            self.buildMenu()
        }
    }

    @objc func rebindMenuBarHotKey() {
        showHotKeyRecorderPanel(
            title: "Menu Bar Visibility Hotkey",
            current: preferences.menuBarHotKey
        ) { [weak self] newBinding in
            guard let self else { return }
            self.preferences.menuBarHotKey = newBinding
            NotificationCenter.default.post(name: .preferencesChanged, object: self.preferences)
            self.buildMenu()
        }
    }

    private func showHotKeyRecorderPanel(
        title: String,
        current: HotKeyBinding,
        onAccept: @escaping (HotKeyBinding) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Press a new key combination (with at least one modifier). Press Escape to cancel."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let recorder = HotKeyRecorderView(binding: current)
        recorder.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        alert.accessoryView = recorder

        // Bring app to front so the alert can receive key events
        NSApp.activate(ignoringOtherApps: true)

        let response = alert.runModal()

        // Ensure the recorder's local keyboard monitor is cleaned up regardless
        // of how the alert was dismissed (clicking OK/Cancel without pressing a key
        // does not trigger resignFirstResponder on the accessory view)
        recorder.cancelRecording()

        if response == .alertFirstButtonReturn {
            onAccept(recorder.binding)
        }
    }

    // MARK: - Palm Rejection Actions

    @objc func toggleExclusionZone() {
        preferences.exclusionZoneEnabled.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.exclusionZoneEnabled = preferences.exclusionZoneEnabled
        config.exclusionZoneSize = Float(preferences.exclusionZoneSize)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func setExclusionZoneSize(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }

        preferences.exclusionZoneSize = value

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.exclusionZoneSize = Float(value)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleRequireModifierKey() {
        preferences.requireModifierKey.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.requireModifierKey = preferences.requireModifierKey
        config.modifierKeyType = preferences.modifierKeyType
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func setModifierKeyType(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
            let keyType = ModifierKeyType(rawValue: rawValue)
        else { return }

        preferences.modifierKeyType = keyType

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.modifierKeyType = keyType
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleContactSizeFilter() {
        preferences.contactSizeFilterEnabled.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.contactSizeFilterEnabled = preferences.contactSizeFilterEnabled
        config.maxContactSize = Float(preferences.maxContactSize)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func setContactSizeThreshold(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }

        preferences.maxContactSize = value

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.maxContactSize = Float(value)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleMinimumWindowSizeFilter() {
        preferences.minimumWindowSizeFilterEnabled.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.minimumWindowSizeFilterEnabled = preferences.minimumWindowSizeFilterEnabled
        config.minimumWindowWidth = CGFloat(preferences.minimumWindowWidth)
        config.minimumWindowHeight = CGFloat(preferences.minimumWindowHeight)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func setMinimumWindowSize(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }

        // Set both width and height to the same value (square threshold)
        preferences.minimumWindowWidth = value
        preferences.minimumWindowHeight = value

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.minimumWindowWidth = CGFloat(value)
        config.minimumWindowHeight = CGFloat(value)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleIgnoreDesktop() {
        preferences.ignoreDesktop.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.ignoreDesktop = preferences.ignoreDesktop
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleWindowBarDrag() {
        preferences.passThroughTitleBar.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.passThroughTitleBar = preferences.passThroughTitleBar
        config.titleBarHeight = CGFloat(preferences.titleBarHeight)
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func toggleAllowReliftDuringDrag() {
        preferences.allowReliftDuringDrag.toggle()

        var config = multitouchManager?.configuration ?? GestureConfiguration()
        config.allowReliftDuringDrag = preferences.allowReliftDuringDrag
        multitouchManager?.updateConfiguration(config)

        buildMenu()
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }
    
    @objc func forceReleaseStuckDrag() {
        multitouchManager?.forceReleaseStuckDrag()
        
        // Provide visual feedback that the action was triggered
        flashStatusBarIcon()
    }
    
    /// Flash the status bar icon to provide visual feedback for actions
    /// Uses alpha animation consistent with updateStatusIcon pattern
    private func flashStatusBarIcon() {
        guard let button = statusItem?.button else { return }
        
        // Use alpha animation for visual feedback (consistent with updateStatusIcon)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            button.animator().alphaValue = 0.3
        } completionHandler: { [weak button] in
            // NSAnimationContext runs completion handlers on the main thread,
            // but Swift's concurrency doesn't know that statically
            MainActor.assumeIsolated {
                guard let button = button else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.1
                    button.animator().alphaValue = 1.0
                }
            }
        }
    }

    @objc func toggleLaunchAtLogin() {
        preferences.launchAtLogin.toggle()

        if let item = statusItem.menu?.item(withTag: MenuItemTag.launchAtLogin.rawValue) {
            item.state = preferences.launchAtLogin ? .on : .off
        }

        NotificationCenter.default.post(
            name: .launchAtLoginChanged, object: preferences.launchAtLogin)
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)
    }

    @objc func checkForUpdates() {
        UpdateManager.shared.checkForUpdates()
    }

    @objc func toggleAutoUpdate() {
        UpdateManager.shared.automaticallyChecksForUpdates.toggle()
        buildMenu()  // Rebuild to update checkmark
    }

    @objc func toggleCrashReporting() {
        CrashReporter.shared.isEnabled.toggle()
        buildMenu()  // Rebuild to update checkmark
    }

    @objc func togglePerformanceMonitoring() {
        CrashReporter.shared.performanceMonitoringEnabled.toggle()
        buildMenu()  // Rebuild to update checkmark
    }

    @objc private func showAbout() {
        AlertHelper.showAbout()
    }

    @objc private func showQuickSetup() {
        AlertHelper.showQuickSetup()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Menu Bar Visibility

    @objc func hideMenuBarIcon() {
        setMenuBarVisible(false)
    }

    /// Show the menu bar icon and open its menu. Called from Spotlight / Applications reopen.
    public func showMenuBarIcon() {
        setMenuBarVisible(true)
    }

    /// Toggle menu bar icon visibility. Called from the global hotkey (⌘⇧M).
    public func toggleMenuBarVisibility() {
        setMenuBarVisible(!isMenuBarVisible)
    }

    private func setMenuBarVisible(_ visible: Bool) {
        isMenuBarVisible = visible
        preferences.showMenuBarIcon = visible
        statusItem.isVisible = visible
        NotificationCenter.default.post(name: .preferencesChanged, object: preferences)

        if visible {
            // Rebuild menu and update icon to reflect current state
            let isEnabled = multitouchManager?.isEnabled ?? false
            updateStatusIcon(enabled: isEnabled)
            buildMenu()

            // Pop the menu open so reopening from Spotlight / Applications always shows controls,
            // even if the status item was already visible, clipped by a MacBook notch, or hidden
            // by macOS Control Center.
            // Skip during tests — performClick/popUp opens a modal menu loop that stalls CI.
            let isRunningTests = NSClassFromString("XCTestCase") != nil
                || ProcessInfo.processInfo.environment["CI"] != nil
            if !isRunningTests {
                NSApp.activate(ignoringOtherApps: true)
                if let button = statusItem.button,
                   let buttonWindow = button.window,
                   buttonWindow.isVisible,
                   buttonWindow.frame.width > 0
                {
                    button.performClick(nil)
                } else {
                    statusItem.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
            }
        }
    }
}

// MARK: - Notification Names

extension Notification.Name {
    public static let preferencesChanged = Notification.Name("MiddleDragPreferencesChanged")
    public static let launchAtLoginChanged = Notification.Name("MiddleDragLaunchAtLoginChanged")
    /// Posted when a multitouch device connects after polling (e.g., Bluetooth trackpad at boot)
    public static let middleDragDeviceConnected = Notification.Name("MiddleDragDeviceConnected")
    /// Posted when device polling times out without finding a device
    public static let middleDragPollingTimedOut = Notification.Name("MiddleDragPollingTimedOut")
    /// Posted when the foreground app or its allowlist status changes
    public static let middleDragForegroundAppChanged = Notification.Name("MiddleDragForegroundAppChanged")
}

