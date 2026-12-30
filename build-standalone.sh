#!/bin/bash

# Standalone build script for Apple Silicon macOS using Command Line Tools (no Xcode required).
# Builds a lightweight native arm64 MiddleDrag.app with zero Sentry/Sparkle runtime overhead.
# Usage:
#   ./build-standalone.sh              # Build Release MiddleDrag.app into build-standalone/
#   ./build-standalone.sh --debug      # Build Debug configuration
#   ./build-standalone.sh --install    # Build and install to /Applications/MiddleDrag.app
#   ./build-standalone.sh --test       # Compile and run core unit tests

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="PerAppMiddleDrag"
BUNDLE_ID="com.joeyxmonkey.PerAppMiddleDrag"
VERSION="1.0.0"
MIN_MACOS="15.0"
TARGET="arm64-apple-macosx${MIN_MACOS}"
BUILD_ROOT="$SCRIPT_DIR/build-standalone"
CONFIGURATION="Release"
INSTALL_APP=false
RUN_TESTS=false
CLEAN=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug|-d)
            CONFIGURATION="Debug"
            shift
            ;;
        --install|-i)
            INSTALL_APP=true
            shift
            ;;
        --test|-t)
            RUN_TESTS=true
            shift
            ;;
        --clean|-c)
            CLEAN=true
            shift
            ;;
        --help|-h)
            echo "Usage: ./build-standalone.sh [--debug] [--install] [--test] [--clean]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [ "$CLEAN" = true ]; then
    rm -rf "$BUILD_ROOT"
fi

SDK_PATH="$(xcrun --show-sdk-path)"
CONFIG_DIR="$BUILD_ROOT/$CONFIGURATION"
MODULES_DIR="$CONFIG_DIR/modules"
APP_BUNDLE="$CONFIG_DIR/$APP_NAME.app"

mkdir -p "$CONFIG_DIR" "$MODULES_DIR"

CORE_SOURCES=(
    "MiddleDrag/Core/GestureRecognizer.swift"
    "MiddleDrag/Core/MouseEventGenerator.swift"
    "MiddleDrag/Core/MultitouchFramework.swift"
    "MiddleDrag/Core/TouchDeviceProviding.swift"
    "MiddleDrag/Managers/AccessibilityMonitor.swift"
    "MiddleDrag/Managers/AccessibilityWrappers.swift"
    "MiddleDrag/Managers/DeviceMonitor.swift"
    "MiddleDrag/Managers/ForegroundAppMonitor.swift"
    "MiddleDrag/Managers/MultitouchManager.swift"
    "MiddleDrag/Models/GestureModels.swift"
    "MiddleDrag/Models/TouchModels.swift"
    "MiddleDrag/UI/AlertHelper.swift"
    "MiddleDrag/UI/HotKeyRecorderView.swift"
    "MiddleDrag/UI/MenuBarController.swift"
    "MiddleDrag/Utilities/AnalyticsManager.swift"
    "MiddleDrag/Utilities/GlobalHotKeyManager.swift"
    "MiddleDrag/Utilities/LaunchAtLoginManager.swift"
    "MiddleDrag/Utilities/PreferencesManager.swift"
    "MiddleDrag/Utilities/ScreenHelper.swift"
    "MiddleDrag/Utilities/SystemGestureHelper.swift"
    "MiddleDrag/Utilities/UpdateManager.swift"
    "MiddleDrag/Utilities/WindowHelper.swift"
)

APP_SOURCES=(
    "MiddleDrag/AppDelegate.swift"
    "MiddleDrag/MiddleDragApp.swift"
)

if [ "$CONFIGURATION" = "Release" ]; then
    SWIFT_OPT_FLAGS=(-O -whole-module-optimization)
else
    SWIFT_OPT_FLAGS=(-Onone -g -D DEBUG)
fi

echo "Building MiddleDragCore ($CONFIGURATION, $TARGET)..."
swiftc \
    -sdk "$SDK_PATH" \
    -target "$TARGET" \
    -swift-version 6 \
    -strict-concurrency=targeted \
    -parse-as-library \
    -enable-testing \
    -emit-module \
    -emit-library \
    -module-name MiddleDragCore \
    -emit-module-path "$MODULES_DIR/MiddleDragCore.swiftmodule" \
    -o "$CONFIG_DIR/libMiddleDragCore.dylib" \
    -Xlinker -install_name -Xlinker "@rpath/libMiddleDragCore.dylib" \
    -F /System/Library/PrivateFrameworks \
    -framework MultitouchSupport \
    -framework AppKit \
    -framework Carbon \
    -framework CoreFoundation \
    -framework CoreGraphics \
    -framework Foundation \
    -framework ServiceManagement \
    -framework UniformTypeIdentifiers \
    "${SWIFT_OPT_FLAGS[@]}" \
    "${CORE_SOURCES[@]}"

if [ "$RUN_TESTS" = true ]; then
    echo "Building and running standalone verification suite..."
    CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
    if [ -d "$CLT_FRAMEWORKS/XCTest.framework" ]; then
        TEST_RUNNER="$CONFIG_DIR/run_tests.swift"
        TEST_BIN="$CONFIG_DIR/MiddleDragCoreTests"
        TEST_SOURCES=(
            "MiddleDrag/MiddleDragTests/Mocks/MockDeviceMonitor.swift"
            "MiddleDrag/MiddleDragTests/ForegroundAppAllowlistTests.swift"
            "MiddleDrag/MiddleDragTests/GestureModelsTests.swift"
            "MiddleDrag/MiddleDragTests/GestureRecognizerTests.swift"
            "MiddleDrag/MiddleDragTests/PreferencesManagerTests.swift"
            "MiddleDrag/MiddleDragTests/TouchModelsTests.swift"
            "MiddleDrag/MiddleDragTests/ScreenHelperTests.swift"
            "MiddleDrag/MiddleDragTests/WindowHelperTests.swift"
            "MiddleDrag/MiddleDragTests/SystemGestureHelperTests.swift"
            "MiddleDrag/MiddleDragTests/AccessibilityMonitorTests.swift"
            "MiddleDrag/MiddleDragTests/MenuBarControllerTests.swift"
        )
        cat > "$TEST_RUNNER" << 'EOF'
import XCTest
import AppKit

@main
struct TestRunner {
    static func main() {
        _ = NSApplication.shared
        let suites: [XCTestCase.Type] = [
            ForegroundAppAllowlistTests.self,
            GestureModelsTests.self,
            GestureRecognizerTests.self,
            PreferencesManagerTests.self,
            TouchModelsTests.self,
            ScreenHelperTests.self,
            WindowHelperTests.self,
            SystemGestureHelperTests.self,
            AccessibilityMonitorTests.self,
            MenuBarControllerTests.self,
        ]
        var totalFailures = 0
        for suiteType in suites {
            let suite = suiteType.defaultTestSuite
            suite.run()
            if let run = suite.testRun {
                totalFailures += run.totalFailureCount
            }
        }
        if totalFailures > 0 {
            fputs("FAILED with \(totalFailures) failure(s)\n", stderr)
            exit(1)
        }
        print("ALL XCTEST SUITES PASSED")
    }
}
EOF
        swiftc \
            -sdk "$SDK_PATH" \
            -target "$TARGET" \
            -swift-version 6 \
            -strict-concurrency=targeted \
            -I "$MODULES_DIR" \
            -L "$CONFIG_DIR" \
            -lMiddleDragCore \
            -F "$CLT_FRAMEWORKS" \
            -framework XCTest \
            -framework AppKit \
            -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS" \
            -Xlinker -rpath -Xlinker "$CONFIG_DIR" \
            -Xlinker -rpath -Xlinker /usr/lib/swift \
            -o "$TEST_BIN" \
            "${TEST_SOURCES[@]}" \
            "$TEST_RUNNER"
        CI=1 "$TEST_BIN"
    else
        echo "Note: XCTest.framework not found in Command Line Tools; running native verification harness."
        VERIFY_SRC="$CONFIG_DIR/verify_allowlist.swift"
        VERIFY_BIN="$CONFIG_DIR/verify_allowlist"
        cat > "$VERIFY_SRC" << 'EOF'
import AppKit
import CoreGraphics
import Foundation
@testable import MiddleDragCore

final class MockDevice: TouchDeviceProviding {
    weak var delegate: DeviceMonitorDelegate?
    private(set) var started = false
    func start() -> Bool { started = true; return true }
    func stop() { started = false }
}

final class MockAppMonitor: ForegroundAppProviding {
    var frontmostApplication: ApplicationIdentity?
    private var onActivate: (@Sendable (ApplicationIdentity?) -> Void)?
    private var onDeactivate: (@Sendable (ApplicationIdentity?) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(_ initial: ApplicationIdentity?) { frontmostApplication = initial }

    func startObserving(
        onActivate: @escaping @Sendable (ApplicationIdentity?) -> Void,
        onDeactivate: @escaping @Sendable (ApplicationIdentity?) -> Void
    ) {
        startCount += 1
        self.onActivate = onActivate
        self.onDeactivate = onDeactivate
    }

    func stopObserving() {
        stopCount += 1
        onActivate = nil
        onDeactivate = nil
    }

    func activate(_ app: ApplicationIdentity?) {
        frontmostApplication = app
        onActivate?(app)
    }

    func deactivate(_ app: ApplicationIdentity?) {
        onDeactivate?(app)
    }
}

@MainActor
enum Results {
    static var passed = 0
    static var failed = 0
}

@MainActor func expect(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() {
        Results.passed += 1
        print("  [PASS] \(name)")
    } else {
        Results.failed += 1
        fputs("  [FAIL] \(name)\n", stderr)
    }
}

@MainActor
func runAll() {
    _ = NSApplication.shared

    let sampleGame = AllowedApplication.executableMatch(
        displayName: "Sample Game",
        executableName: "samplegame"
    )
    let sampleGameID = ApplicationIdentity(
        localizedName: "samplegame",
        bundleIdentifier: "",
        executableName: "samplegame",
        bundleName: "samplegame",
        processIdentifier: 4242
    )
    let finder = ApplicationIdentity(
        localizedName: "Finder",
        bundleIdentifier: "com.apple.finder",
        executableName: "Finder",
        bundleName: "Finder",
        processIdentifier: 100
    )
    let safari = ApplicationIdentity(
        localizedName: "Safari",
        bundleIdentifier: "com.apple.Safari",
        executableName: "Safari",
        bundleName: "Safari",
        processIdentifier: 200
    )

    print("1. Defaults & AllowedApplication matching")
    let defaultPrefs = UserPreferences()
    expect(defaultPrefs.appAllowlistEnabled == true, "UserPreferences enables allowlist by default")
    expect(defaultPrefs.allowedApplications.isEmpty, "Default public allowlist starts empty")
    expect(sampleGame.matches(sampleGameID), "Executable fallback matches empty CFBundleIdentifier")
    expect(!sampleGame.matches(finder), "Finder does not match sample game")
    expect(!sampleGame.matches(safari), "Safari does not match sample game")
    let launcher = ApplicationIdentity(localizedName: "Game Launcher", bundleIdentifier: "com.example.launcher", executableName: "Game Launcher", bundleName: "Game Launcher", processIdentifier: 300)
    expect(!sampleGame.matches(launcher), "Launcher does not match sample game")

    let safariEntry = AllowedApplication(displayName: "Safari", bundleIdentifier: "com.apple.Safari", executableName: "Safari")
    let fakeSafari = ApplicationIdentity(localizedName: "Safari", bundleIdentifier: "com.evil.FakeSafari", executableName: "Safari", bundleName: "Safari", processIdentifier: 999)
    expect(safariEntry.matches(safari), "Exact bundle ID matches")
    expect(!safariEntry.matches(fakeSafari), "Different bundle ID rejected despite same executable name")

    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PerAppMiddleDragTest-\(UUID().uuidString)")
    let bundleURL = tempDir.appendingPathComponent("samplegame.app")
    let contentsURL = bundleURL.appendingPathComponent("Contents")
    if (try? FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)) != nil {
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let plist: [String: Any] = [
            "CFBundleExecutable": "samplegame",
            "CFBundleIdentifier": "",
            "CFBundleName": "",
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: contentsURL.appendingPathComponent("Info.plist"))
            let parsed = AllowedApplication.from(appBundleURL: bundleURL)
            expect(parsed != nil, "Parsed app bundle with empty CFBundleIdentifier")
            expect(parsed?.bundleIdentifier == nil, "Empty CFBundleIdentifier normalized to nil")
            expect(parsed?.executableName == "samplegame", "Extracted executableName")
            expect(parsed?.matches(sampleGameID) == true, "Parsed entry matches runtime identity")
        }
    }

    print("2. PreferencesManager persistence")
    let suiteName = "com.joeyxmonkey.perappmiddledrag.verify.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let pm = PreferencesManager(userDefaults: defaults)
    let fresh = pm.loadPreferences()
    expect(fresh.appAllowlistEnabled == true, "Fresh defaults enable allowlist")
    expect(fresh.allowedApplications.isEmpty, "Fresh defaults start with empty allowlist")

    var custom = UserPreferences()
    let blender = AllowedApplication(displayName: "Blender", bundleIdentifier: "org.blenderfoundation.blender", executableName: "Blender")
    custom.allowedApplications = [sampleGame, blender]
    pm.savePreferences(custom)
    expect(pm.loadPreferences().allowedApplications == [sampleGame, blender], "Custom allowlist persists")

    var empty = UserPreferences()
    empty.allowedApplications = []
    pm.savePreferences(empty)
    expect(pm.loadPreferences().allowedApplications.isEmpty, "Explicitly empty allowlist persists")

    var disabled = UserPreferences()
    disabled.appAllowlistEnabled = false
    pm.savePreferences(disabled)
    expect(pm.loadPreferences().appAllowlistEnabled == false, "Allowlist disabled toggle persists")

    var hiddenMenu = UserPreferences()
    expect(hiddenMenu.showMenuBarIcon == true, "Menu bar icon visible by default")
    hiddenMenu.showMenuBarIcon = false
    pm.savePreferences(hiddenMenu)
    expect(pm.loadPreferences().showMenuBarIcon == false, "Hidden menu bar icon preference persists")

    print("3. MultitouchManager NSWorkspace notification switching & safe release")
    let device = MockDevice()
    let monitor = MockAppMonitor(finder)
    let manager = MultitouchManager(
        deviceProviderFactory: { device },
        eventTapSetup: { true },
        foregroundAppMonitor: monitor
    )
    var config = defaultPrefs.gestureConfig
    config.allowedApplications = [sampleGame]
    manager.updateConfiguration(config)
    manager.start()
    expect(monitor.startCount == 1, "Starts foreground app observer once")
    expect(manager.isEnabled, "Master toggle remains enabled")
    expect(!manager.isForegroundAppAllowed, "Finder is not allowed at launch")
    expect(!manager.isGesturePipelineActive, "Gesture pipeline suspended in Finder")
    expect(!manager.isEventTapEnabled, "CGEventTap disabled in Finder")

    manager.currentFingerCount = 3
    if let ev = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 100, y: 100), mouseButton: .left) {
        let out = manager.processEvent(ev, type: .leftMouseDown)
        expect(out != nil, "Left click with 3 fingers untouched outside allowed apps")
    }

    monitor.activate(sampleGameID)
    expect(manager.isForegroundAppAllowed, "Allowed app active on activation")
    expect(manager.isGesturePipelineActive, "Gesture pipeline active in allowed app")
    expect(manager.isEventTapEnabled, "CGEventTap enabled in allowed app")

    monitor.deactivate(safari)
    expect(manager.isForegroundAppAllowed, "Background app deactivation ignored")
    expect(manager.isEventTapEnabled, "CGEventTap stays enabled after background deactivation")

    let recognizer = GestureRecognizer()
    manager.gestureRecognizerDidStart(recognizer, at: MTPoint(x: 0.5, y: 0.5))
    manager.gestureRecognizerDidBeginDragging(recognizer)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    expect(manager.isActivelyDragging, "Synthetic drag active in allowed app")

    monitor.deactivate(sampleGameID)
    expect(!manager.isActivelyDragging, "Held synthetic drag released on deactivate")
    expect(!manager.isInThreeFingerGesture, "Gesture state cleared on deactivate")
    expect(manager.currentFingerCount == 0, "Finger count cleared on deactivate")
    expect(!manager.isForegroundAppAllowed, "Deactivated allowed app suspends pipeline")
    expect(!manager.isEventTapEnabled, "CGEventTap disabled immediately on deactivate")

    monitor.activate(finder)
    expect(!manager.isGesturePipelineActive, "Pipeline stays suspended in Finder")

    monitor.activate(sampleGameID)
    expect(manager.isGesturePipelineActive, "Pipeline re-enabled returning to allowed app")
    config.allowedApplications = []
    manager.updateConfiguration(config)
    expect(!manager.isGesturePipelineActive, "Removing app suspends immediately")
    config.appAllowlistEnabled = false
    manager.updateConfiguration(config)
    expect(manager.isGesturePipelineActive, "Disabling allowlist allows all apps")

    manager.stop()
    expect(monitor.stopCount == 1, "Stops foreground app observer cleanly")

    print("4. MouseEventGenerator synchronous drag release")
    let gen = MouseEventGenerator()
    expect(!gen.releaseDragSynchronously(), "No-op when no drag is held")
    gen.startDrag(at: CGPoint(x: 200, y: 200))
    expect(gen.releaseDragSynchronously(), "Releases active synthetic drag synchronously")
    expect(!gen.releaseDragSynchronously(), "Second release is a safe no-op")

    print("5. MenuBarController allowlist management")
    let menuManager = MultitouchManager(
        deviceProviderFactory: { MockDevice() },
        eventTapSetup: { true },
        foregroundAppMonitor: MockAppMonitor(finder)
    )
    let menuPrefs = UserPreferences()
    menuManager.updateConfiguration(menuPrefs.gestureConfig)
    menuManager.start()
    let controller = MenuBarController(multitouchManager: menuManager, preferences: menuPrefs)
    controller.buildMenu()
    controller.addAllowedApplication(blender)
    expect(menuManager.configuration.allowedApplications.contains(blender), "Menu controller adds app to allowlist")
    controller.addAllowedApplication(blender)
    expect(menuManager.configuration.allowedApplications.filter { $0.representsSameApplication(as: blender) }.count == 1, "Duplicate app entry ignored")
    controller.clearAllowlist()
    expect(menuManager.configuration.allowedApplications.isEmpty, "Clear allowlist empties list")
    menuManager.stop()

    print("6. Real WorkspaceForegroundAppMonitor notification delivery")
    final class FlagBox: @unchecked Sendable {
        let lock = NSLock()
        var activate = false
        var deactivate = false
    }
    let flags = FlagBox()
    let testNC = NotificationCenter()
    let wsMonitor = WorkspaceForegroundAppMonitor(notificationCenter: testNC, frontmostProvider: { nil })
    wsMonitor.startObserving(
        onActivate: { _ in flags.lock.withLock { flags.activate = true } },
        onDeactivate: { _ in flags.lock.withLock { flags.deactivate = true } }
    )
    testNC.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    testNC.post(name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    expect(flags.lock.withLock { flags.activate }, "WorkspaceForegroundAppMonitor delivers activate notification")
    expect(flags.lock.withLock { flags.deactivate }, "WorkspaceForegroundAppMonitor delivers deactivate notification")
    wsMonitor.stopObserving()

    print("7. Guided Accessibility permission alert")
    let permAlert = AlertHelper.createAccessibilityPermissionAlert()
    expect(permAlert.buttons.count == 2, "Permission alert has Open Settings + Later buttons")
    expect(permAlert.messageText.contains("Accessibility"), "Permission alert mentions Accessibility")

    print("8. Per-app lockCursorDuringDrag, sub-pixel accumulation & DockControl/scroll suppression")
    expect(sampleGame.lockCursorDuringDrag == false, "New apps default to lockCursorDuringDrag = false")
    let legacyJSON = #"[{"displayName":"Sample Game","executableName":"samplegame"}]"#.data(using: .utf8)!
    let decodedLegacy = try? JSONDecoder().decode([AllowedApplication].self, from: legacyJSON)
    expect(decodedLegacy?.count == 1 && decodedLegacy?[0].lockCursorDuringDrag == false, "Legacy allowlist JSON decodes cleanly with lockCursorDuringDrag = false")

    let lockGen = MouseEventGenerator()
    lockGen.lockCursorDuringDrag = true
    lockGen.startDrag(at: CGPoint(x: 300, y: 300))
    let anchor = lockGen.dragAnchorPosition
    expect(lockGen.isActiveDragLockingCursor, "Active drag locks cursor when enabled")
    lockGen.updateDrag(deltaX: 50, deltaY: -40)
    expect(lockGen.dragAnchorPosition == anchor, "Locked drag preserves anchor position")
    expect(lockGen.lastDragPosition.x > anchor.x, "Locked drag advances synthetic event position for absolute-position apps")
    lockGen.releaseDragSynchronously()
    expect(!lockGen.isActiveDragLockingCursor, "Releasing drag clears active lock flag")

    let unlockGen = MouseEventGenerator()
    unlockGen.lockCursorDuringDrag = false
    unlockGen.smoothingFactor = 0
    unlockGen.startDrag(at: CGPoint(x: 300, y: 300))
    let unlockAnchor = unlockGen.dragAnchorPosition
    unlockGen.updateDrag(deltaX: 0.4, deltaY: 0.4)
    unlockGen.updateDrag(deltaX: 0.4, deltaY: 0.4)
    expect(unlockGen.lastDragPosition.x > unlockAnchor.x && unlockGen.lastDragPosition.y > unlockAnchor.y, "Sub-pixel unlocked drags accumulate cleanly without stalling")
    unlockGen.releaseDragSynchronously()

    let dockManager = MultitouchManager(
        deviceProviderFactory: { MockDevice() },
        eventTapSetup: { true },
        foregroundAppMonitor: MockAppMonitor(sampleGameID)
    )
    var dockConfig = UserPreferences().gestureConfig
    dockConfig.allowedApplications = [sampleGame]
    dockManager.updateConfiguration(dockConfig)
    dockManager.start()
    if let dummyEvent = CGEvent(source: nil),
       let dockType = CGEventType(rawValue: 30),
       let phaseField = CGEventField(rawValue: 132)
    {
        dummyEvent.type = dockType
        dockManager.currentFingerCount = 4
        dummyEvent.setIntegerValueField(phaseField, value: 1)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "4-finger DockControl passes through inside allowed app")

        dockManager.currentFingerCount = 3
        dummyEvent.setIntegerValueField(phaseField, value: 1)
        expect(dockManager.processEvent(dummyEvent, type: dockType) == nil, "3-finger DockControl began suppressed inside allowed app")
        dummyEvent.setIntegerValueField(phaseField, value: 2)
        expect(dockManager.processEvent(dummyEvent, type: dockType) == nil, "3-finger DockControl changed suppressed (phase-balanced)")
        dummyEvent.setIntegerValueField(phaseField, value: 4)
        expect(dockManager.processEvent(dummyEvent, type: dockType) == nil, "3-finger DockControl ended suppressed (phase-balanced)")

        // CRITICAL REGRESSION: 1-frame race where DockControl began(1) passed through before
        // 3rd finger landed -> changed(2) & ended(4) MUST pass through even with 3 fingers
        // so macOS Dock NEVER freezes mid-Space-switch!
        dockManager.currentFingerCount = 2
        dummyEvent.setIntegerValueField(phaseField, value: 1)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "2-finger DockControl began passes through")
        dockManager.currentFingerCount = 3
        dummyEvent.setIntegerValueField(phaseField, value: 2)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "DockControl changed passes through after unsuppressed began (prevents Dock freeze)")
        dummyEvent.setIntegerValueField(phaseField, value: 4)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "DockControl ended passes through after unsuppressed began (prevents Dock freeze)")

        // CRITICAL REGRESSION: Switching Spaces into an allowed app mid-swipe (changed/ended in .idle)
        dockManager.currentFingerCount = 3
        dummyEvent.setIntegerValueField(phaseField, value: 2)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "Mid-stream DockControl changed passes through when idle")
        dummyEvent.setIntegerValueField(phaseField, value: 4)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "Mid-stream DockControl ended passes through when idle")

        // CRITICAL REGRESSION: 4-finger swipe dropping to 3 fingers mid-swipe MUST finish cleanly
        dockManager.currentFingerCount = 4
        dummyEvent.setIntegerValueField(phaseField, value: 1)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "4-finger DockControl began passes through")
        dockManager.currentFingerCount = 3
        dummyEvent.setIntegerValueField(phaseField, value: 2)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "4->3 finger DockControl changed passes through")
        dummyEvent.setIntegerValueField(phaseField, value: 4)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "4->3 finger DockControl ended passes through")

        // Orphan ended/cancelled while idle must always pass through
        dockManager.currentFingerCount = 3
        dummyEvent.setIntegerValueField(phaseField, value: 4)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "Orphan DockControl ended passes through")
        dummyEvent.setIntegerValueField(phaseField, value: 8)
        expect(dockManager.processEvent(dummyEvent, type: dockType) != nil, "Orphan DockControl cancelled passes through")

        // Same strict phase guarantee for kCGEventGesture (type 29, hidType 30)
        if let gestureEvent = CGEvent(source: nil),
           let gestureType = CGEventType(rawValue: 29),
           let hidTypeField = CGEventField(rawValue: 110)
        {
            gestureEvent.type = gestureType
            gestureEvent.setIntegerValueField(hidTypeField, value: 30)
            dockManager.currentFingerCount = 3
            gestureEvent.setIntegerValueField(phaseField, value: 1)
            expect(dockManager.processEvent(gestureEvent, type: gestureType) == nil, "3-finger swipe Gesture began suppressed")
            gestureEvent.setIntegerValueField(phaseField, value: 2)
            expect(dockManager.processEvent(gestureEvent, type: gestureType) == nil, "3-finger swipe Gesture changed suppressed")
            gestureEvent.setIntegerValueField(phaseField, value: 4)
            expect(dockManager.processEvent(gestureEvent, type: gestureType) == nil, "3-finger swipe Gesture ended suppressed")

            dockManager.currentFingerCount = 2
            gestureEvent.setIntegerValueField(phaseField, value: 1)
            expect(dockManager.processEvent(gestureEvent, type: gestureType) != nil, "Unsuppressed swipe Gesture began passes through")
            dockManager.currentFingerCount = 3
            gestureEvent.setIntegerValueField(phaseField, value: 2)
            expect(dockManager.processEvent(gestureEvent, type: gestureType) != nil, "Swipe Gesture changed passes through after unsuppressed began")
            gestureEvent.setIntegerValueField(phaseField, value: 4)
            expect(dockManager.processEvent(gestureEvent, type: gestureType) != nil, "Swipe Gesture ended passes through after unsuppressed began")
        }

        // Unmatched leftMouseUp during 3-finger drag MUST pass through (never stick left click)
        if let leftUp = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: 100, y: 100), mouseButton: .left) {
            dockManager.currentFingerCount = 3
            expect(dockManager.processEvent(leftUp, type: .leftMouseUp) != nil, "Unmatched leftMouseUp passes through during 3-finger gesture")
        }

        if let scrollEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 10, wheel2: 0, wheel3: 0) {
            dockManager.currentFingerCount = 3
            expect(dockManager.processEvent(scrollEvent, type: .scrollWheel) == nil, "Accidental scrollWheel suppressed while 3 fingers touching")
            dockManager.currentFingerCount = 2
            scrollEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
            expect(dockManager.processEvent(scrollEvent, type: .scrollWheel) != nil, "Intentional 2-finger scrollWheel passes through cleanly")
        }
    }
    dockManager.stop()

    let lockMenuManager = MultitouchManager(
        deviceProviderFactory: { MockDevice() },
        eventTapSetup: { true },
        foregroundAppMonitor: MockAppMonitor(sampleGameID)
    )
    var lockPrefs = UserPreferences()
    lockPrefs.allowedApplications = [sampleGame]
    lockMenuManager.updateConfiguration(lockPrefs.gestureConfig)
    lockMenuManager.start()
    let lockController = MenuBarController(multitouchManager: lockMenuManager, preferences: lockPrefs)
    lockController.buildMenu()
    expect(lockMenuManager.configuration.shouldLockCursorDuringDrag(for: sampleGameID) == false, "Sample game starts unlocked")
    lockController.toggleLockCursor(at: 0)
    expect(lockMenuManager.configuration.shouldLockCursorDuringDrag(for: sampleGameID) == true, "Per-app toggle locks cursor live")
    lockController.toggleLockCursor(at: 0)
    expect(lockMenuManager.configuration.shouldLockCursorDuringDrag(for: sampleGameID) == false, "Per-app toggle unlocks cursor live")
    lockMenuManager.stop()

    print("\nSummary: \(Results.passed) passed, \(Results.failed) failed")
    if Results.failed > 0 { exit(1) }
}

runAll()
EOF
        swiftc \
            -sdk "$SDK_PATH" \
            -target "$TARGET" \
            -swift-version 6 \
            -strict-concurrency=targeted \
            -I "$MODULES_DIR" \
            -L "$CONFIG_DIR" \
            -lMiddleDragCore \
            -framework AppKit \
            -framework CoreGraphics \
            -framework Foundation \
            -Xlinker -rpath -Xlinker "$CONFIG_DIR" \
            -o "$VERIFY_BIN" \
            "$VERIFY_SRC"
        CI=1 "$VERIFY_BIN"
    fi
    exit 0
fi

echo "Building $APP_NAME executable ($CONFIGURATION, $TARGET)..."
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Frameworks" "$APP_BUNDLE/Contents/Resources"

# Rebuild libMiddleDragCore.dylib without -enable-testing for Release app
if [ "$CONFIGURATION" = "Release" ]; then
    swiftc \
        -sdk "$SDK_PATH" \
        -target "$TARGET" \
        -swift-version 6 \
        -strict-concurrency=targeted \
        -parse-as-library \
        -emit-module \
        -emit-library \
        -module-name MiddleDragCore \
        -emit-module-path "$MODULES_DIR/MiddleDragCore.swiftmodule" \
        -o "$APP_BUNDLE/Contents/Frameworks/libMiddleDragCore.dylib" \
        -Xlinker -install_name -Xlinker "@rpath/libMiddleDragCore.dylib" \
        -F /System/Library/PrivateFrameworks \
        -framework MultitouchSupport \
        -framework AppKit \
        -framework Carbon \
        -framework CoreFoundation \
        -framework CoreGraphics \
        -framework Foundation \
        -framework ServiceManagement \
        -framework UniformTypeIdentifiers \
        "${SWIFT_OPT_FLAGS[@]}" \
        "${CORE_SOURCES[@]}"
else
    cp "$CONFIG_DIR/libMiddleDragCore.dylib" "$APP_BUNDLE/Contents/Frameworks/libMiddleDragCore.dylib"
fi

swiftc \
    -sdk "$SDK_PATH" \
    -target "$TARGET" \
    -swift-version 6 \
    -strict-concurrency=targeted \
    -parse-as-library \
    -I "$MODULES_DIR" \
    -L "$APP_BUNDLE/Contents/Frameworks" \
    -lMiddleDragCore \
    -framework AppKit \
    -framework SwiftUI \
    -framework Carbon \
    -framework CoreFoundation \
    -framework CoreGraphics \
    -framework Foundation \
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME" \
    "${SWIFT_OPT_FLAGS[@]}" \
    "${APP_SOURCES[@]}"

# Generate AppIcon.icns from AppIcon.appiconset using iconutil
ICONSET_SRC="$SCRIPT_DIR/MiddleDrag/Assets.xcassets/AppIcon.appiconset"
ICONSET_TMP="$CONFIG_DIR/AppIcon.iconset"
if [ -d "$ICONSET_SRC" ]; then
    rm -rf "$ICONSET_TMP"
    mkdir -p "$ICONSET_TMP"
    cp "$ICONSET_SRC/icon_16x16.png" "$ICONSET_TMP/icon_16x16.png"
    cp "$ICONSET_SRC/icon_16x16@2x.png" "$ICONSET_TMP/icon_16x16@2x.png"
    cp "$ICONSET_SRC/icon_32x32.png" "$ICONSET_TMP/icon_32x32.png"
    cp "$ICONSET_SRC/icon_32x32@2x.png" "$ICONSET_TMP/icon_32x32@2x.png"
    cp "$ICONSET_SRC/icon_128x128.png" "$ICONSET_TMP/icon_128x128.png"
    cp "$ICONSET_SRC/icon_128x128@2x.png" "$ICONSET_TMP/icon_128x128@2x.png"
    cp "$ICONSET_SRC/icon_256x256.png" "$ICONSET_TMP/icon_256x256.png"
    cp "$ICONSET_SRC/icon_256x256@2x.png" "$ICONSET_TMP/icon_256x256@2x.png"
    cp "$ICONSET_SRC/icon_512x512.png" "$ICONSET_TMP/icon_512x512.png"
    cp "$ICONSET_SRC/icon_512x512@2x.png" "$ICONSET_TMP/icon_512x512@2x.png"
    iconutil -c icns "$ICONSET_TMP" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET_TMP"
fi

# Copy licenses into bundle
for lic in LICENSE THIRD_PARTY_LICENSES; do
    if [ -f "$SCRIPT_DIR/$lic" ]; then
        cp "$SCRIPT_DIR/$lic" "$APP_BUNDLE/Contents/Resources/"
    fi
done

# Write resolved Info.plist
cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>$APP_NAME</string>
	<key>CFBundleExecutable</key>
	<string>$APP_NAME</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$VERSION</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MIN_MACOS</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSAccessibilityUsageDescription</key>
	<string>PerAppMiddleDrag needs Accessibility permissions to simulate middle mouse button events inside apps you add to the allowlist.</string>
	<key>NSMainStoryboardFile</key>
	<string></string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
EOF

printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

# Ad-hoc sign the embedded dylib and app bundle
echo "Signing app bundle (ad-hoc)..."
codesign --force --sign - "$APP_BUNDLE/Contents/Frameworks/libMiddleDragCore.dylib"
codesign --force --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Build complete: $APP_BUNDLE"

if [ "$INSTALL_APP" = true ]; then
    DEST="/Applications/$APP_NAME.app"
    echo "Installing to $DEST..."
    killall "$APP_NAME" 2>/dev/null || true
    rm -rf "$DEST"
    ditto "$APP_BUNDLE" "$DEST"
    chmod -R 755 "$DEST"
    codesign --verify --deep --strict "$DEST"
    echo "Installed successfully to $DEST"
fi
