import AppKit
import CoreGraphics
import Foundation
#if canImport(Sentry)
import Sentry
#endif
@unsafe @preconcurrency import os.log

/// Generates mouse events for middle-click and middle-drag operations
/// Thread-safety: Uses stateLock for internal synchronization
final class MouseEventGenerator: @unchecked Sendable {

    // MARK: - Properties

    /// Smoothing factor for movement (0 = no smoothing, 1 = maximum)
    var smoothingFactor: Float = 0.3

    /// Minimum movement threshold in pixels to prevent jitter
    var minimumMovementThreshold: CGFloat = 0.5

    /// When true, the visible mouse cursor stays locked at the drag starting point
    /// while middle-drag deltas are sent (configured per allowed app).
    var lockCursorDuringDrag: Bool {
        get { stateLock.withLock { _lockCursorDuringDrag } }
        set { stateLock.withLock { _lockCursorDuringDrag = newValue } }
    }
    private var _lockCursorDuringDrag = false
    private var _activeDragLocksCursor = false
    private var _appRecenteredCursorDuringDrag = false
    internal var dragAnchorPosition: CGPoint = .zero
    private var previousDragPosition: CGPoint = .zero
    private var pendingLockedDeltaX: CGFloat = 0
    private var pendingLockedDeltaY: CGFloat = 0

    /// Thread-safe read of whether a synthetic middle-mouse drag is currently held.
    internal var isDragging: Bool {
        stateLock.withLock { _isMiddleMouseDown }
    }

    /// Exposed for unit testing: whether the active drag session is locking the cursor.
    internal var isActiveDragLockingCursor: Bool {
        stateLock.withLock { _isMiddleMouseDown && _activeDragLocksCursor }
    }
    
    /// Timeout in seconds for stuck drag detection (no activity = stuck)
    /// After this many seconds without updateDrag calls, the drag is auto-released
    var stuckDragTimeout: TimeInterval = 10.0

    // State tracking - protected by stateLock for thread safety
    // isMiddleMouseDown is read from multiple threads (updateDrag on gesture queue,
    // written on eventQueue), so it needs synchronization
    private let stateLock = NSLock()
    private var _isMiddleMouseDown = false
    private var isMiddleMouseDown: Bool {
        get { stateLock.withLock { _isMiddleMouseDown } }
        set { stateLock.withLock { _isMiddleMouseDown = newValue } }
    }
    
    /// Drag session generation counter - protected by stateLock
    /// Must be accessed atomically with isMiddleMouseDown to prevent race conditions
    private var _dragGeneration: UInt64 = 0
    
    private var eventSource: CGEventSource?

    /// Avoid posting CGEvents in CI to prevent hangs in headless environments.
    private static let shouldPostEventsInThisProcess: Bool = {
        ProcessInfo.processInfo.environment["CI"] == nil
    }()
    private var shouldPostEvents: Bool { Self.shouldPostEventsInThisProcess }

    // Event generation queue for thread safety
    private let eventQueue = DispatchQueue(label: "com.middledrag.mouse", qos: .userInitiated)
    
    // Watchdog timer for stuck drag detection
    private var watchdogTimer: DispatchSourceTimer?
    private let watchdogQueue = DispatchQueue(label: "com.middledrag.watchdog", qos: .utility)
    private var lastActivityTime: CFTimeInterval = 0
    private let activityLock = NSLock()

    // Smoothing state for EMA (exponential moving average)
    private var previousDeltaX: CGFloat = 0
    private var previousDeltaY: CGFloat = 0
    private var lastDragUpdateTime: CFTimeInterval = 0
    
    // Accumulated drag position: seeded at startDrag from the real cursor,
    // then advanced purely by adding deltas. Used as the event position field
    // (for apps like Fusion 360 that read absolute position) and as the warp
    // target (to move the visible cursor while disassociated).
    // Internal access for testability.
    internal var lastDragPosition: CGPoint = .zero
    
    // Click deduplication: tracks last click time on the serial eventQueue
    // to prevent multiple performClick() calls from different code paths
    // (force-click conversion + gesture tap) from firing within a short window.
    // Thread-safe because it's only read/written on eventQueue.
    // Internal access for testability.
    internal var lastClickTime: CFTimeInterval = 0
    internal var clickDeduplicationWindow: CFTimeInterval = 0.15  // 150ms
    
    // Click counter for testing: _clickCount is incremented on eventQueue each time
    // a click is actually emitted. Use the clickCount property to read safely from
    // other threads (it dispatches sync to eventQueue).
    private var _clickCount: Int = 0
    
    /// Thread-safe click count. Reading syncs to eventQueue; reset from tests before async work.
    internal var clickCount: Int {
        get { eventQueue.sync { _clickCount } }
    }
    
    /// Reset click count — call only when no async work is in flight (e.g., setUp).
    internal func resetClickCount() {
        eventQueue.sync { _clickCount = 0 }
    }

    // MARK: - Cursor Association
    
    /// Re-associate mouse with cursor after drag ends.
    /// Restores normal cursor behavior and default suppression interval.
    private func reassociateCursor() {
        guard shouldPostEvents else { return }
        let error = CGAssociateMouseAndMouseCursorPosition(1)
        if error != CGError.success {
            Log.warning("Failed to re-associate cursor: \(error.rawValue)", category: .gesture)
        }
        if let source = eventSource {
            source.localEventsSuppressionInterval = 0.25
        }
    }

    // MARK: - Initialization

    init() {
        // Create event source with private state to avoid interference with system events
        eventSource = CGEventSource(stateID: .privateState)
    }

    // MARK: - Public Interface

    /// Start a middle mouse drag operation
    /// - Parameter screenPosition: Starting position (used for reference, actual position from current cursor)
    func startDrag(at screenPosition: CGPoint) {
        // CRITICAL: If already in a drag state, cancel it first to prevent stuck drags.
        // Recovery must re-associate + clear state + invalidate generation atomically
        // so watchdog force-release cannot win a race and reassociate after we
        // disassociate for the new drag.
        let recoveredExistingDrag = stateLock.withLock {
            guard _isMiddleMouseDown else { return false }
            reassociateCursor()
            _isMiddleMouseDown = false
            _dragGeneration &+= 1  // Invalidate any watchdog release in-flight for old drag
            return true
        }
        if recoveredExistingDrag {
            Log.warning("startDrag called while already dragging - canceling existing drag first", category: .gesture)
            // Send mouse up for the existing drag immediately (synchronously)
            let currentPos = currentMouseLocationQuartz
            sendMiddleMouseUp(at: currentPos)
        }
        
        let quartzPos = currentMouseLocationQuartz

        // Reset smoothing state
        previousDeltaX = 0
        previousDeltaY = 0
        pendingLockedDeltaX = 0
        pendingLockedDeltaY = 0
        lastDragUpdateTime = 0

        // Seed accumulated drag position and anchor from actual cursor
        lastDragPosition = quartzPos
        previousDragPosition = quartzPos
        dragAnchorPosition = quartzPos
        _appRecenteredCursorDuringDrag = false
        
        // Disassociate mouse from cursor so the window server won't fight with our
        // position field. The cursor freezes; we warp it ourselves each frame.
        // This lets us set both absolute position (for Fusion 360) and deltas (for
        // Blender/Unity) on the same event without causing micro-stutter.
        if shouldPostEvents {
            let error = CGAssociateMouseAndMouseCursorPosition(0)
            if error != CGError.success {
                Log.warning("Failed to disassociate cursor: \(error.rawValue)", category: .gesture)
            }
            // Zero the suppression interval so our high-frequency synthetic events
            // don't suppress each other (default is 0.25s which eats events)
            if let source = eventSource {
                source.localEventsSuppressionInterval = 0
            }
        }
        
        // Record activity time for watchdog
        activityLock.lock()
        lastActivityTime = CACurrentMediaTime()
        activityLock.unlock()

        // CRITICAL: Both flag AND mouse-down event must be set/sent SYNCHRONOUSLY.
        // This prevents two race conditions:
        // 1. endDrag() seeing isMiddleMouseDown=false (original sticky bug)
        // 2. updateDrag() sending drag events before mouse-down reaches macOS
        //
        // sendMiddleMouseDown() just creates and posts a CGEvent, which is thread-safe
        // and takes microseconds. No need for async dispatch here.
        //
        // CRITICAL: isMiddleMouseDown and dragGeneration must be set ATOMICALLY
        // to prevent race with forceReleaseDrag() on watchdogQueue
        stateLock.withLock {
            _isMiddleMouseDown = true
            _activeDragLocksCursor = _lockCursorDuringDrag
            _dragGeneration &+= 1
        }
        sendMiddleMouseDown(at: quartzPos)
        
        // Start watchdog timer to detect stuck drags
        startWatchdog()
    }

    /// Reset EMA smoothing state when fingers hold still so movement stops crisply with zero coasting.
    func resetSmoothing() {
        previousDeltaX = 0
        previousDeltaY = 0
        lastDragUpdateTime = 0
    }
    private let magicUserData: Int64 = 0x4D44

    /// Update drag position with delta movement
    /// - Parameters:
    ///   - deltaX: Horizontal movement delta (in pixels)
    ///   - deltaY: Vertical movement delta (in pixels)
    func updateDrag(deltaX: CGFloat, deltaY: CGFloat) {
        guard isMiddleMouseDown else { return }

        let now = CACurrentMediaTime()
        activityLock.lock()
        lastActivityTime = now
        activityLock.unlock()

        // If fingers paused for >25ms, reset prior EMA velocity so old momentum
        // never shoves/overshoots the camera when movement stops or resumes.
        if lastDragUpdateTime > 0 && (now - lastDragUpdateTime) > 0.025 {
            previousDeltaX = 0
            previousDeltaY = 0
        }
        lastDragUpdateTime = now

        // On immediate direction reversal (e.g., UP -> DOWN), reset prior EMA velocity
        // on that axis so the camera reverses on the very first frame with zero overshoot.
        if deltaX * previousDeltaX < 0 {
            previousDeltaX = 0
            pendingLockedDeltaX = 0
        }
        if deltaY * previousDeltaY < 0 {
            previousDeltaY = 0
            pendingLockedDeltaY = 0
        }

        // Apply EMA smoothing
        let factor = CGFloat(smoothingFactor)
        var smoothedDeltaX = deltaX
        var smoothedDeltaY = deltaY
        if smoothingFactor > 0 {
            smoothedDeltaX = previousDeltaX * factor + deltaX * (1 - factor)
            smoothedDeltaY = previousDeltaY * factor + deltaY * (1 - factor)
        }

        previousDeltaX = smoothedDeltaX
        previousDeltaY = smoothedDeltaY

        // Accumulate sub-pixel fractional movement in BOTH locked and unlocked modes
        // so slow, controlled drags glide smoothly instead of truncating to 0 or stair-stepping.
        let totalX = pendingLockedDeltaX + smoothedDeltaX
        let totalY = pendingLockedDeltaY + smoothedDeltaY
        let roundedX = totalX.rounded()
        let roundedY = totalY.rounded()
        pendingLockedDeltaX = totalX - roundedX
        pendingLockedDeltaY = totalY - roundedY

        let emitDeltaX = Int64(roundedX)
        let emitDeltaY = Int64(roundedY)
        if emitDeltaX == 0 && emitDeltaY == 0 {
            return
        }

        let lockCursor = stateLock.withLock { _activeDragLocksCursor }

        // Detect when the foreground app (e.g., 3D games / GLFW / Wine) externally warps
        // or recenters the OS cursor during a drag (e.g., locking it to screen center).
        // If we kept adding deltas to our stale lastDragPosition instead of re-syncing to
        // the warped OS cursor position, the game would see huge phantom jumps in the old
        // direction every time it recenters!
        if shouldPostEvents {
            let actualOSPos = currentMouseLocationQuartz
            let matchesLast =
                abs(actualOSPos.x - lastDragPosition.x) <= 2.5
                && abs(actualOSPos.y - lastDragPosition.y) <= 2.5
            let matchesPrev =
                abs(actualOSPos.x - previousDragPosition.x) <= 2.5
                && abs(actualOSPos.y - previousDragPosition.y) <= 2.5
            if !matchesLast && !matchesPrev {
                lastDragPosition = actualOSPos
                previousDragPosition = actualOSPos
                _appRecenteredCursorDuringDrag = true
            }
        }

        // Always advance the synthetic event's cursor position (clamped to display bounds)
        // AND emit integer deltas so both absolute-position apps (e.g., CAD / strategy maps)
        // and relative-delta apps (e.g., 3D viewports / games) pan and orbit smoothly.
        // When lockCursor is true, we skip CGWarpMouseCursorPosition(targetPos) while the
        // cursor is disassociated, keeping the visible pointer locked at dragAnchorPosition.
        var targetPos = CGPoint(
            x: lastDragPosition.x + roundedX,
            y: lastDragPosition.y + roundedY
        )
        let globalBounds = Self.globalDisplayBounds
        targetPos.x = max(globalBounds.minX, min(targetPos.x, globalBounds.maxX - 1))
        targetPos.y = max(globalBounds.minY, min(targetPos.y, globalBounds.maxY - 1))
        previousDragPosition = lastDragPosition
        lastDragPosition = targetPos

        guard shouldPostEvents else { return }
        guard
            let event = CGEvent(
                mouseEventSource: eventSource,
                mouseType: .otherMouseDragged,
                mouseCursorPosition: targetPos,
                mouseButton: .center
            )
        else { return }

        event.setIntegerValueField(.mouseEventDeltaX, value: emitDeltaX)
        event.setIntegerValueField(.mouseEventDeltaY, value: emitDeltaY)
        event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        event.setIntegerValueField(.eventSourceUserData, value: magicUserData)
        event.flags = currentModifierFlags()
        event.post(tap: .cghidEventTap)

        if !lockCursor {
            // Warp the visible cursor to match the accumulated position.
            // The cursor is frozen (disassociated) so the event's position field
            // won't move it — we must warp explicitly.
            CGWarpMouseCursorPosition(targetPos)
        }
    }
    func endDrag() {
        guard isMiddleMouseDown else { return }

        // Stop watchdog since drag is ending normally
        stopWatchdog()

        // Capture session state and clear drag flag atomically.
        // Post MIDDLE_UP synchronously (same queue as updateDrag) so drag and up
        // events can never arrive out of order.
        let (wasLocked, appRecentered, anchorPos, finalDragPos, generation): (Bool, Bool, CGPoint, CGPoint, UInt64) = stateLock.withLock {
            let locked = _activeDragLocksCursor
            let recentered = _appRecenteredCursorDuringDrag
            let anchor = dragAnchorPosition
            let finalPos = lastDragPosition
            _isMiddleMouseDown = false
            _activeDragLocksCursor = false
            _appRecenteredCursorDuringDrag = false
            _dragGeneration &+= 1
            if !locked || recentered {
                reassociateCursor()
            }
            return (locked, recentered, anchor, finalPos, _dragGeneration)
        }

        previousDeltaX = 0
        previousDeltaY = 0
        pendingLockedDeltaX = 0
        pendingLockedDeltaY = 0

        if wasLocked && !appRecentered {
            // 1. End the drag at finalDragPos so absolute-position apps don't jump back
            sendMiddleMouseUp(at: finalDragPos)
            // 2. Snap cursor back to the anchor while still disassociated, then re-associate
            if shouldPostEvents {
                CGWarpMouseCursorPosition(anchorPos)
            }
            stateLock.withLock {
                if _dragGeneration == generation {
                    reassociateCursor()
                }
            }
            // 3. Sync software-cursor apps (e.g., tooltips) to the restored anchor position
            sendMouseMoved(at: anchorPos)
            // 4. Guard against any in-flight HID drag event draining right after lift
            if shouldPostEvents {
                eventQueue.asyncAfter(deadline: .now() + 0.015) { [weak self] in
                    guard let self = self else { return }
                    let stillSameSession = self.stateLock.withLock {
                        !self._isMiddleMouseDown && self._dragGeneration == generation
                    }
                    guard stillSameSession else { return }
                    CGWarpMouseCursorPosition(anchorPos)
                    self.sendMouseMoved(at: anchorPos)
                }
            }
        } else if appRecentered {
            // Game manages its own cursor lock/recentering; release cleanly at current position
            sendMiddleMouseUp(at: finalDragPos)
        } else {
            let currentPos = currentMouseLocationQuartz
            sendMiddleMouseUp(at: currentPos)
        }
    }

    /// Perform a middle mouse click
    /// Note: cancelDrag() should be called first if there might be an active drag.
    /// This method handles the edge case where rapid taps might leave the button stuck.
    func performClick() {
        eventQueue.async { [weak self] in
            guard let self = self else { return }

            // If mouse is already down, we're either:
            // 1. In an active drag (normal case) - don't interfere, just return
            // 2. In a stuck state (edge case) - cancelDrag() should have handled this
            // Since cancelDrag() and performClick() are both on the same serial queue,
            // cancelDrag() will have already executed by the time this runs if it was called.
            // If isMiddleMouseDown is still true here and cancelDrag() wasn't called,
            // it means we're in an active drag and shouldn't perform a click.
            if self.isMiddleMouseDown {
                // Don't interfere with active drags - just return
                // This prevents glitches during drag operations
                return
            }
            
            // Deduplication: prevent double-clicks from multiple code paths.
            // Both the force-click conversion (event tap intercepting left clicks with 3 fingers)
            // and the gesture recognizer tap detection can call performClick() for the same
            // physical user action. Since both dispatch here on the serial eventQueue, this
            // timestamp check reliably deduplicates them.
            let now = CACurrentMediaTime()
            if now - self.lastClickTime < self.clickDeduplicationWindow {
                return
            }
            self.lastClickTime = now

            let clickLocation = self.currentMouseLocationQuartz

            // Create mouse down event
            guard
                let downEvent = CGEvent(
                    mouseEventSource: self.eventSource,
                    mouseType: .otherMouseDown,
                    mouseCursorPosition: clickLocation,
                    mouseButton: .center
                )
            else { return }

            downEvent.setIntegerValueField(.mouseEventClickState, value: 1)
            downEvent.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            downEvent.setIntegerValueField(.eventSourceUserData, value: self.magicUserData)
            downEvent.flags = []

            // Create mouse up event
            guard
                let upEvent = CGEvent(
                    mouseEventSource: self.eventSource,
                    mouseType: .otherMouseUp,
                    mouseCursorPosition: clickLocation,
                    mouseButton: .center
                )
            else { return }

            upEvent.setIntegerValueField(.mouseEventClickState, value: 1)
            upEvent.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            upEvent.setIntegerValueField(.eventSourceUserData, value: self.magicUserData)
            upEvent.flags = []

            // Post events with small delay between them
            self._clickCount += 1
            guard self.shouldPostEvents else { return }
            downEvent.post(tap: .cghidEventTap)
            usleep(10000)  // 10ms delay
            upEvent.post(tap: .cghidEventTap)
        }
    }

    /// Cancel any active drag operation
    func cancelDrag() {
        guard isMiddleMouseDown else { return }
        
        // Stop watchdog since drag is being cancelled
        stopWatchdog()

        // CRITICAL: Re-associate cursor and clear drag state atomically.
        // If reassociateCursor() runs outside stateLock, a concurrent startDrag()
        // can disassociate for a new drag and then be overwritten by a stale
        // reassociation, leaving cursor association out of sync with drag state.
        let (wasLocked, anchorPos, finalDragPos, generation): (Bool, CGPoint, CGPoint, UInt64) = stateLock.withLock {
            let locked = _activeDragLocksCursor
            let anchor = dragAnchorPosition
            let finalPos = lastDragPosition
            _isMiddleMouseDown = false
            _activeDragLocksCursor = false
            _dragGeneration &+= 1
            if !locked {
                reassociateCursor()
            }
            return (locked, anchor, finalPos, _dragGeneration)
        }

        if wasLocked {
            previousDeltaX = 0
            previousDeltaY = 0
            pendingLockedDeltaX = 0
            pendingLockedDeltaY = 0
            sendMiddleMouseUp(at: finalDragPos)
            if shouldPostEvents {
                CGWarpMouseCursorPosition(anchorPos)
            }
            stateLock.withLock {
                if _dragGeneration == generation {
                    reassociateCursor()
                }
            }
            if shouldPostEvents {
                eventQueue.asyncAfter(deadline: .now() + 0.015) { [weak self] in
                    guard let self = self else { return }
                    let stillSameSession = self.stateLock.withLock {
                        !self._isMiddleMouseDown && self._dragGeneration == generation
                    }
                    guard stillSameSession else { return }
                    CGWarpMouseCursorPosition(anchorPos)
                }
            }
        } else {
            // Asynchronously send the mouse up event and clean up state
            // The cleanup will happen on the event queue, ensuring proper sequencing
            // with other operations like performClick()
            eventQueue.async { [weak self] in
                guard let self = self else { return }
                self.previousDeltaX = 0
                self.previousDeltaY = 0
                self.pendingLockedDeltaX = 0
                self.pendingLockedDeltaY = 0
                let currentPos = self.currentMouseLocationQuartz
                self.sendMiddleMouseUp(at: currentPos)
            }
        }
    }

    /// Safely release any held synthetic drag synchronously when switching applications.
    /// Does nothing if no middle mouse button is currently held down.
    /// - Returns: `true` if a held drag was released, `false` otherwise.
    @discardableResult
    func releaseDragSynchronously() -> Bool {
        let released: (UInt64, Bool, CGPoint, CGPoint)? = stateLock.withLock {
            guard _isMiddleMouseDown else { return nil }
            let locked = _activeDragLocksCursor
            let anchor = dragAnchorPosition
            let finalPos = lastDragPosition
            _isMiddleMouseDown = false
            _activeDragLocksCursor = false
            _dragGeneration &+= 1
            if !locked {
                reassociateCursor()
            }
            return (_dragGeneration, locked, anchor, finalPos)
        }

        guard let (releasedGeneration, wasLocked, anchorPos, finalDragPos) = released else {
            return false
        }

        stopWatchdog()

        // Send MIDDLE_UP immediately so the outgoing application never sees a stuck button
        let releasePos = wasLocked ? finalDragPos : currentMouseLocationQuartz
        sendMiddleMouseUp(at: releasePos)

        if wasLocked {
            if shouldPostEvents {
                CGWarpMouseCursorPosition(anchorPos)
            }
            stateLock.withLock {
                if _dragGeneration == releasedGeneration {
                    reassociateCursor()
                }
            }
        }

        // Reset smoothing state on eventQueue without touching a newer drag session
        eventQueue.async { [weak self] in
            guard let self = self else { return }
            let currentGen = self.stateLock.withLock { self._dragGeneration }
            guard currentGen == releasedGeneration else { return }
            self.previousDeltaX = 0
            self.previousDeltaY = 0
            self.pendingLockedDeltaX = 0
            self.pendingLockedDeltaY = 0
        }

        return true
    }
    
    /// Force send a MIDDLE_UP event regardless of internal state
    /// Used for manual recovery when system state may be out of sync with our tracking
    /// Unlike cancelDrag(), this ALWAYS sends an UP event even if isMiddleMouseDown is false
    func forceMiddleMouseUp() {
        Log.warning("Force sending MIDDLE_UP (unconditional)", category: .gesture)
        
        // Stop watchdog if running
        stopWatchdog()

        // CRITICAL: Re-associate cursor and clear drag state atomically with generation.
        // This mirrors forceReleaseDrag() and prevents interleaving where startDrag()
        // disassociates for a new session between reassociation and state update.
        let currentGeneration: UInt64 = stateLock.withLock {
            reassociateCursor()
            _isMiddleMouseDown = false
            _activeDragLocksCursor = false
            return _dragGeneration
        }
        
        // Always send the UP event synchronously
        let pos = currentMouseLocationQuartz
        sendMiddleMouseUp(at: pos)
        
        // Also send async as fallback (in case sync was swallowed)
        eventQueue.async { [weak self] in
            guard let self = self else { return }
            
            // Only proceed if no new drag started
            let newGeneration = self.stateLock.withLock { self._dragGeneration }
            guard newGeneration == currentGeneration else { return }
            
            self.previousDeltaX = 0
            self.previousDeltaY = 0
            
            let pos = self.currentMouseLocationQuartz
            self.sendMiddleMouseUp(at: pos)
        }
    }

    // MARK: - Coordinate Conversion
    
    /// Union of all online display rects in Quartz global coordinates.
    /// Cached to avoid per-frame syscalls and heap allocation at 100Hz+.
    /// Invalidated on display reconfiguration via CGDisplayRegisterReconfigurationCallback.
    /// Internal access for testability.
    private static let displayBoundsLock = NSLock()
    nonisolated(unsafe) private static var _cachedDisplayBounds: CGRect?
    nonisolated(unsafe) private static var _displayReconfigToken: Bool = {
        // Register for display changes (resolution, arrangement, connect/disconnect).
        // The callback invalidates the cache so the next read picks up the new geometry.
        unsafe CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            // Only invalidate after the reconfiguration completes
            if flags.contains(.beginConfigurationFlag) { return }
            MouseEventGenerator.displayBoundsLock.lock()
            unsafe MouseEventGenerator._cachedDisplayBounds = nil
            MouseEventGenerator.displayBoundsLock.unlock()
        }, nil)
        return true
    }()
    
    internal static var globalDisplayBounds: CGRect {
        _ = unsafe _displayReconfigToken  // Ensure callback is registered
        
        displayBoundsLock.lock()
        if let cached = unsafe _cachedDisplayBounds {
            displayBoundsLock.unlock()
            return cached
        }
        displayBoundsLock.unlock()
        
        // Compute outside lock (CGGetOnlineDisplayList is thread-safe)
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var displayCount: UInt32 = 0
        unsafe CGGetOnlineDisplayList(16, &displayIDs, &displayCount)
        
        var union = CGRect.null
        for i in 0..<Int(displayCount) {
            union = union.union(CGDisplayBounds(displayIDs[i]))
        }
        let result = union == .null ? CGRect(x: 0, y: 0, width: 1920, height: 1080) : union
        
        displayBoundsLock.lock()
        unsafe _cachedDisplayBounds = result
        displayBoundsLock.unlock()
        
        return result
    }

    /// Reads mouse location via AppKit on the main thread and converts to Quartz coordinates.
    /// AppKit APIs like NSEvent/NSScreen are not thread-safe and must not be read off-main.
    private static func appKitMouseLocationQuartz() -> CGPoint {
        let readOnMain = {
            let cocoaLocation = NSEvent.mouseLocation
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            return CGPoint(x: cocoaLocation.x, y: screenHeight - cocoaLocation.y)
        }

        if Thread.isMainThread {
            return readOnMain()
        }
        return DispatchQueue.main.sync(execute: readOnMain)
    }

    /// Get current mouse position in Quartz coordinates
    private var currentMouseLocationQuartz: CGPoint {
        if !shouldPostEvents {
            // CI callers can be on background queues; avoid AppKit screen APIs off-main.
            guard Thread.isMainThread else { return .zero }

            // Avoid CGEvent calls in headless CI to prevent hangs.
            let cocoaLocation = NSEvent.mouseLocation
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            return CGPoint(x: cocoaLocation.x, y: screenHeight - cocoaLocation.y)
        }
        if let event = CGEvent(source: nil) {
            return event.location
        }

        // Fallback when CGEvent creation fails (e.g., missing permissions).
        return Self.appKitMouseLocationQuartz()
    }

    /// Get current mouse location in Quartz coordinates (public)
    static var currentMouseLocation: CGPoint {
        if !shouldPostEventsInThisProcess {
            // CI callers can be on background queues; avoid AppKit screen APIs off-main.
            guard Thread.isMainThread else { return .zero }

            // Avoid CGEvent calls in headless CI to prevent hangs.
            let cocoaLocation = NSEvent.mouseLocation
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            return CGPoint(x: cocoaLocation.x, y: screenHeight - cocoaLocation.y)
        }
        if let event = CGEvent(source: nil) {
            return event.location
        }
        return appKitMouseLocationQuartz()
    }

    // MARK: - Private Methods

    private func currentModifierFlags() -> CGEventFlags {
        let mask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        return CGEventSource.flagsState(.hidSystemState).intersection(mask)
    }

    private func sendMouseMoved(at location: CGPoint) {
        guard shouldPostEvents else { return }
        guard
            let event = CGEvent(
                mouseEventSource: eventSource,
                mouseType: .mouseMoved,
                mouseCursorPosition: location,
                mouseButton: .left
            )
        else { return }
        event.setIntegerValueField(.eventSourceUserData, value: magicUserData)
        event.post(tap: .cghidEventTap)
    }

    private func sendMiddleMouseDown(at location: CGPoint) {
        guard shouldPostEvents else { return }
        guard
            let event = CGEvent(
                mouseEventSource: eventSource,
                mouseType: .otherMouseDown,
                mouseCursorPosition: location,
                mouseButton: .center
            )
        else { return }

        event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        event.setIntegerValueField(.eventSourceUserData, value: magicUserData)
        event.flags = currentModifierFlags()
        event.post(tap: .cghidEventTap)
    }

    private func sendMiddleMouseUp(at location: CGPoint) {
        guard shouldPostEvents else { return }
        guard
            let event = CGEvent(
                mouseEventSource: eventSource,
                mouseType: .otherMouseUp,
                mouseCursorPosition: location,
                mouseButton: .center
            )
        else { return }

        event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        event.setIntegerValueField(.eventSourceUserData, value: magicUserData)
        event.flags = currentModifierFlags()
        event.post(tap: .cghidEventTap)
    }
    
    // MARK: - Watchdog Timer
    
    /// Start the watchdog timer to detect stuck drags
    /// All watchdogTimer access is synchronized on watchdogQueue to prevent data races
    private func startWatchdog() {
        watchdogQueue.async { [weak self] in
            guard let self = self else { return }
            
            // Cancel any existing timer first
            self.stopWatchdogLocked()
            
            let timer = DispatchSource.makeTimerSource(queue: self.watchdogQueue)
            timer.schedule(deadline: .now() + 1.0, repeating: 1.0)  // Check every second
            
            timer.setEventHandler { [weak self] in
                self?.checkForStuckDrag()
            }
            
            self.watchdogTimer = timer
            timer.resume()
        }
    }
    
    /// Stop the watchdog timer (thread-safe wrapper)
    private func stopWatchdog() {
        watchdogQueue.async { [weak self] in
            self?.stopWatchdogLocked()
        }
    }
    
    /// Stop the watchdog timer - must be called only on watchdogQueue
    private func stopWatchdogLocked() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }
    
    /// Check if the drag has become stuck (no activity for too long)
    /// Called on watchdogQueue
    private func checkForStuckDrag() {
        // CRITICAL: Atomically read both isMiddleMouseDown AND generation
        // This captures which drag session we're checking, preventing race with startDrag()
        let (isDragging, capturedGeneration): (Bool, UInt64) = stateLock.withLock {
            (_isMiddleMouseDown, _dragGeneration)
        }
        
        guard isDragging else {
            // Drag already ended, stop checking
            stopWatchdogLocked()
            return
        }
        
        activityLock.lock()
        let lastActivity = lastActivityTime
        activityLock.unlock()
        
        let timeSinceActivity = CACurrentMediaTime() - lastActivity
        
        if timeSinceActivity > stuckDragTimeout {
            // Drag appears to be stuck - auto-release
            Log.warning(
                unsafe "Stuck drag detected - no activity for \(String(format: "%.1f", timeSinceActivity))s, auto-releasing",
                category: .gesture
            )
            
            // Log to Sentry if telemetry is enabled
            #if canImport(Sentry)
            if CrashReporter.shared.anyTelemetryEnabled {
                let attributes: [String: Any] = [
                    "category": "gesture",
                    "event": "stuck_drag_auto_release",
                    "time_since_activity": timeSinceActivity,
                    "timeout_threshold": stuckDragTimeout,
                    "session_id": Log.sessionID,
                ]
                SentrySDK.logger.warn("Stuck drag auto-released after timeout", attributes: attributes)
            }
            #endif
            
            // Force release the stuck drag, passing the generation we captured
            // This ensures we don't interfere with a new drag that started since our check
            forceReleaseDrag(forGeneration: capturedGeneration)
        }
    }
    
    /// Force release a stuck drag without normal cleanup flow
    /// This is called by the watchdog when a drag appears stuck
    /// Called on watchdogQueue
    /// - Parameter forGeneration: The generation that was captured when deciding to release.
    ///                           If current generation doesn't match, a new drag has started and we abort.
    private func forceReleaseDrag(forGeneration expectedGeneration: UInt64) {
        stopWatchdogLocked()
        
        // CRITICAL: Verify generation, clear state, AND re-associate cursor atomically.
        // If we release the lock between setting _isMiddleMouseDown = false and calling
        // reassociateCursor(), a concurrent startDrag on the gesture queue could
        // disassociate the cursor for a new drag, then our reassociateCursor() would
        // undo it — causing double-speed movement in the new drag.
        // CGAssociateMouseAndMouseCursorPosition is a fast syscall (~microseconds),
        // safe to call under lock.
        let releasedGeneration: UInt64? = stateLock.withLock {
            guard _dragGeneration == expectedGeneration else {
                Log.info("forceReleaseDrag aborted - new drag session started (expected gen \(expectedGeneration), current \(_dragGeneration))", category: .gesture)
                return nil
            }
            _isMiddleMouseDown = false
            _activeDragLocksCursor = false
            reassociateCursor()
            return _dragGeneration
        }
        
        // If generation didn't match, abort without sending any events
        guard let releasedGeneration = releasedGeneration else {
            return
        }
        
        // Send mouse up event synchronously to ensure it gets through
        let currentPos = currentMouseLocationQuartz
        sendMiddleMouseUp(at: currentPos)
        
        // Also try sending via async queue in case the sync one gets swallowed
        // Only proceeds if no new drag has started (same generation)
        eventQueue.async { [weak self] in
            guard let self = self else { return }
            
            // Check if a new drag started - don't interfere with it
            let currentGeneration = self.stateLock.withLock { self._dragGeneration }
            guard currentGeneration == releasedGeneration else {
                Log.info("Skipping async force-release cleanup - new drag session started", category: .gesture)
                return
            }
            
            self.previousDeltaX = 0
            self.previousDeltaY = 0
            
            let pos = self.currentMouseLocationQuartz
            self.sendMiddleMouseUp(at: pos)
        }
    }
}
