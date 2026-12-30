import AppKit
import Foundation

/// Protocol for observing foreground application focus changes.
/// Enables deterministic unit testing without posting real workspace notifications.
public protocol ForegroundAppProviding: AnyObject {
    /// Current foreground application identity, if known.
    var frontmostApplication: ApplicationIdentity? { get }

    /// Start observing application activation/deactivation events.
    func startObserving(
        onActivate: @escaping @Sendable (ApplicationIdentity?) -> Void,
        onDeactivate: @escaping @Sendable (ApplicationIdentity?) -> Void
    )

    /// Stop observing application focus events and release notification observers.
    func stopObserving()
}

/// Observes foreground application changes using NSWorkspace notifications (zero polling).
public final class WorkspaceForegroundAppMonitor: ForegroundAppProviding {

    private let notificationCenter: NotificationCenter
    private let frontmostProvider: @Sendable () -> ApplicationIdentity?
    private var activateObserver: NSObjectProtocol?
    private var deactivateObserver: NSObjectProtocol?
    private var spaceChangeObserver: NSObjectProtocol?

    public init(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        frontmostProvider: @escaping @Sendable () -> ApplicationIdentity? = {
            NSWorkspace.shared.frontmostApplication.map(ApplicationIdentity.init(runningApplication:))
        }
    ) {
        self.notificationCenter = notificationCenter
        self.frontmostProvider = frontmostProvider
    }

    deinit {
        stopObserving()
    }

    public var frontmostApplication: ApplicationIdentity? {
        frontmostProvider()
    }

    public func startObserving(
        onActivate: @escaping @Sendable (ApplicationIdentity?) -> Void,
        onDeactivate: @escaping @Sendable (ApplicationIdentity?) -> Void
    ) {
        stopObserving()

        activateObserver = notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                .map(ApplicationIdentity.init(runningApplication:))
            onActivate(app)
        }

        deactivateObserver = notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                .map(ApplicationIdentity.init(runningApplication:))
            onDeactivate(app)
        }

        let provider = self.frontmostProvider
        spaceChangeObserver = notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            onActivate(provider())
        }
    }

    public func stopObserving() {
        if let observer = activateObserver {
            notificationCenter.removeObserver(observer)
            activateObserver = nil
        }
        if let observer = deactivateObserver {
            notificationCenter.removeObserver(observer)
            deactivateObserver = nil
        }
        if let observer = spaceChangeObserver {
            notificationCenter.removeObserver(observer)
            spaceChangeObserver = nil
        }
    }
}
