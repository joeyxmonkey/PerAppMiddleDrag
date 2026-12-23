import AppKit
import CoreGraphics
import XCTest

@testable import MiddleDragCore

final class MockForegroundAppMonitor: ForegroundAppProviding {
    var frontmostApplication: ApplicationIdentity?
    private var onActivate: (@Sendable (ApplicationIdentity?) -> Void)?
    private var onDeactivate: (@Sendable (ApplicationIdentity?) -> Void)?
    private(set) var startObservingCount = 0
    private(set) var stopObservingCount = 0

    init(initialApp: ApplicationIdentity? = nil) {
        self.frontmostApplication = initialApp
    }

    func startObserving(
        onActivate: @escaping @Sendable (ApplicationIdentity?) -> Void,
        onDeactivate: @escaping @Sendable (ApplicationIdentity?) -> Void
    ) {
        startObservingCount += 1
        self.onActivate = onActivate
        self.onDeactivate = onDeactivate
    }

    func stopObserving() {
        stopObservingCount += 1
        onActivate = nil
        onDeactivate = nil
    }

    func simulateActivate(_ app: ApplicationIdentity?) {
        frontmostApplication = app
        onActivate?(app)
    }

    func simulateDeactivate(_ app: ApplicationIdentity?) {
        onDeactivate?(app)
    }
}

final class ForegroundAppAllowlistTests: XCTestCase {

    private let testSuiteName = "com.joeyxmonkey.perappmiddledrag.tests"
    private var testDefaults: UserDefaults!
    private var preferencesManager: PreferencesManager!

    private let sampleGameEntry = AllowedApplication.executableMatch(
        displayName: "Sample Game",
        executableName: "samplegame"
    )

    private let sampleGameIdentity = ApplicationIdentity(
        localizedName: "samplegame",
        bundleIdentifier: "",
        executableName: "samplegame",
        bundleName: "samplegame",
        processIdentifier: 4242
    )

    private let finderIdentity = ApplicationIdentity(
        localizedName: "Finder",
        bundleIdentifier: "com.apple.finder",
        executableName: "Finder",
        bundleName: "Finder",
        processIdentifier: 100
    )

    private let safariIdentity = ApplicationIdentity(
        localizedName: "Safari",
        bundleIdentifier: "com.apple.Safari",
        executableName: "Safari",
        bundleName: "Safari",
        processIdentifier: 200
    )

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: testSuiteName)!
        testDefaults.removePersistentDomain(forName: testSuiteName)
        preferencesManager = PreferencesManager(userDefaults: testDefaults)
    }

    override func tearDown() {
        testDefaults.removePersistentDomain(forName: testSuiteName)
        testDefaults = nil
        preferencesManager = nil
        super.tearDown()
    }

    // MARK: - AllowedApplication Matching Tests

    func testDefaultUserPreferencesEnableAllowlistWithEmptyList() {
        let prefs = UserPreferences()
        XCTAssertTrue(prefs.appAllowlistEnabled)
        XCTAssertTrue(prefs.allowedApplications.isEmpty)

        let config = prefs.gestureConfig
        XCTAssertTrue(config.appAllowlistEnabled)
        XCTAssertTrue(config.allowedApplications.isEmpty)
    }

    func testExecutableFallbackMatchesEmptyBundleIdentifier() {
        XCTAssertTrue(sampleGameEntry.matches(sampleGameIdentity))

        let nilBundleID = ApplicationIdentity(
            localizedName: "Sample Game",
            bundleIdentifier: nil,
            executableName: "SampleGame",
            bundleName: "samplegame",
            processIdentifier: 5000
        )
        XCTAssertTrue(sampleGameEntry.matches(nilBundleID))
        XCTAssertFalse(sampleGameEntry.matches(finderIdentity))
        XCTAssertFalse(sampleGameEntry.matches(safariIdentity))
    }

    func testBundleIdentifierTakesPrecedenceWhenBothPresent() {
        let safariEntry = AllowedApplication(
            displayName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            executableName: "Safari"
        )

        XCTAssertTrue(safariEntry.matches(safariIdentity))

        let impostor = ApplicationIdentity(
            localizedName: "Safari",
            bundleIdentifier: "com.other.FakeSafari",
            executableName: "Safari",
            bundleName: "Safari",
            processIdentifier: 999
        )
        XCTAssertFalse(safariEntry.matches(impostor))
    }

    func testParsingAppBundleWithEmptyBundleIdentifier() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleGameTest-\(UUID().uuidString)")
        let bundleURL = tempDir.appendingPathComponent("samplegame.app")
        let contentsURL = bundleURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let plist: [String: Any] = [
            "CFBundleExecutable": "samplegame",
            "CFBundleIdentifier": "",
            "CFBundleName": "",
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let entry = AllowedApplication.from(appBundleURL: bundleURL)
        XCTAssertNotNil(entry)
        XCTAssertNil(entry?.bundleIdentifier)
        XCTAssertEqual(entry?.executableName, "samplegame")
        XCTAssertTrue(entry?.matches(sampleGameIdentity) == true)
    }

    // MARK: - Preferences Persistence Tests

    func testPreferencesManagerAllowlistDefaults() {
        let loaded = preferencesManager.loadPreferences()
        XCTAssertTrue(loaded.appAllowlistEnabled)
        XCTAssertTrue(loaded.allowedApplications.isEmpty)
    }

    func testPreferencesManagerSavesAndLoadsCustomAllowlist() {
        var prefs = UserPreferences()
        prefs.appAllowlistEnabled = true
        prefs.allowedApplications = [
            sampleGameEntry,
            AllowedApplication(displayName: "Blender", bundleIdentifier: "org.blenderfoundation.blender", executableName: "Blender"),
        ]

        preferencesManager.savePreferences(prefs)
        let loaded = preferencesManager.loadPreferences()
        XCTAssertTrue(loaded.appAllowlistEnabled)
        XCTAssertEqual(loaded.allowedApplications, prefs.allowedApplications)
    }

    func testPreferencesManagerPreservesExplicitlyEmptyAllowlist() {
        var prefs = UserPreferences()
        prefs.appAllowlistEnabled = true
        prefs.allowedApplications = []

        preferencesManager.savePreferences(prefs)
        let loaded = preferencesManager.loadPreferences()
        XCTAssertTrue(loaded.appAllowlistEnabled)
        XCTAssertTrue(loaded.allowedApplications.isEmpty)
    }

    func testPreferencesManagerSavesDisabledAllowlistMode() {
        var prefs = UserPreferences()
        prefs.appAllowlistEnabled = false
        preferencesManager.savePreferences(prefs)

        let loaded = preferencesManager.loadPreferences()
        XCTAssertFalse(loaded.appAllowlistEnabled)
    }

    // MARK: - MultitouchManager Per-App Switching Tests

    func testManagerStartsInactiveOutsideAllowedAppAndActivatesForAllowedApp() {
        let mockDevice = unsafe MockDeviceMonitor()
        let appMonitor = MockForegroundAppMonitor(initialApp: finderIdentity)
        let manager = MultitouchManager(
            deviceProviderFactory: { unsafe mockDevice },
            eventTapSetup: { true },
            foregroundAppMonitor: appMonitor
        )
        defer { manager.stop() }

        var config = GestureConfiguration()
        config.appAllowlistEnabled = true
        config.allowedApplications = [sampleGameEntry]
        manager.updateConfiguration(config)

        manager.start()
        XCTAssertEqual(appMonitor.startObservingCount, 1)
        XCTAssertTrue(manager.isEnabled)
        XCTAssertFalse(manager.isForegroundAppAllowed)
        XCTAssertFalse(manager.isGesturePipelineActive)
        XCTAssertFalse(manager.isEventTapEnabled)

        appMonitor.simulateActivate(sampleGameIdentity)
        XCTAssertTrue(manager.isForegroundAppAllowed)
        XCTAssertTrue(manager.isGesturePipelineActive)
        XCTAssertTrue(manager.isEventTapEnabled)

        appMonitor.simulateDeactivate(safariIdentity)
        XCTAssertTrue(manager.isForegroundAppAllowed)
        XCTAssertTrue(manager.isEventTapEnabled)

        appMonitor.simulateDeactivate(sampleGameIdentity)
        XCTAssertFalse(manager.isForegroundAppAllowed)
        XCTAssertFalse(manager.isGesturePipelineActive)
        XCTAssertFalse(manager.isEventTapEnabled)

        appMonitor.simulateActivate(finderIdentity)
        XCTAssertFalse(manager.isForegroundAppAllowed)
        XCTAssertFalse(manager.isEventTapEnabled)

        manager.stop()
        XCTAssertEqual(appMonitor.stopObservingCount, 1)
    }

    func testProcessEventPassesThroughCompletelyOutsideAllowedApp() {
        let mockDevice = unsafe MockDeviceMonitor()
        let appMonitor = MockForegroundAppMonitor(initialApp: finderIdentity)
        let manager = MultitouchManager(
            deviceProviderFactory: { unsafe mockDevice },
            eventTapSetup: { true },
            foregroundAppMonitor: appMonitor
        )
        defer { manager.stop() }

        var config = GestureConfiguration()
        config.appAllowlistEnabled = true
        config.allowedApplications = [sampleGameEntry]
        manager.updateConfiguration(config)
        manager.start()

        manager.currentFingerCount = 3

        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: CGPoint(x: 100, y: 100),
            mouseButton: .left
        ) else {
            XCTFail("Could not create test CGEvent")
            return
        }

        let result = unsafe manager.processEvent(event, type: .leftMouseDown)
        XCTAssertNotNil(result)
    }

    func testSwitchingAwayReleasesHeldSyntheticDrag() {
        let mockDevice = unsafe MockDeviceMonitor()
        let appMonitor = MockForegroundAppMonitor(initialApp: sampleGameIdentity)
        let manager = MultitouchManager(
            deviceProviderFactory: { unsafe mockDevice },
            eventTapSetup: { true },
            foregroundAppMonitor: appMonitor
        )
        defer { manager.stop() }

        var config = GestureConfiguration()
        config.appAllowlistEnabled = true
        config.allowedApplications = [sampleGameEntry]
        manager.updateConfiguration(config)
        manager.start()

        let recognizer = GestureRecognizer()
        manager.gestureRecognizerDidStart(recognizer, at: MTPoint(x: 0.5, y: 0.5))
        manager.gestureRecognizerDidBeginDragging(recognizer)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(manager.isActivelyDragging)

        appMonitor.simulateDeactivate(sampleGameIdentity)
        appMonitor.simulateActivate(finderIdentity)

        XCTAssertFalse(manager.isActivelyDragging)
        XCTAssertFalse(manager.isInThreeFingerGesture)
        XCTAssertEqual(manager.currentFingerCount, 0)
        XCTAssertFalse(manager.isEventTapEnabled)
    }

    func testMouseEventGeneratorReleaseDragSynchronously() {
        let generator = MouseEventGenerator()
        XCTAssertFalse(generator.releaseDragSynchronously())
        generator.startDrag(at: CGPoint(x: 200, y: 200))
        XCTAssertTrue(generator.releaseDragSynchronously())
        XCTAssertFalse(generator.releaseDragSynchronously())
    }

    // MARK: - MenuBarController Allowlist Tests

    @MainActor
    func testMenuBarControllerAllowlistOperations() {
        let mockDevice = unsafe MockDeviceMonitor()
        let appMonitor = MockForegroundAppMonitor(initialApp: finderIdentity)
        let manager = MultitouchManager(
            deviceProviderFactory: { unsafe mockDevice },
            eventTapSetup: { true },
            foregroundAppMonitor: appMonitor
        )
        defer { manager.stop() }

        let prefs = UserPreferences()
        manager.updateConfiguration(prefs.gestureConfig)
        manager.start()

        let controller = MenuBarController(multitouchManager: manager, preferences: prefs)
        controller.buildMenu()

        let blender = AllowedApplication(
            displayName: "Blender",
            bundleIdentifier: "org.blenderfoundation.blender",
            executableName: "Blender"
        )
        controller.addAllowedApplication(blender)
        XCTAssertTrue(manager.configuration.allowedApplications.contains(blender))
        controller.addAllowedApplication(blender)
        XCTAssertEqual(
            manager.configuration.allowedApplications.filter { $0.representsSameApplication(as: blender) }.count,
            1
        )

        controller.clearAllowlist()
        XCTAssertTrue(manager.configuration.appAllowlistEnabled)
        XCTAssertTrue(manager.configuration.allowedApplications.isEmpty)
    }
}
