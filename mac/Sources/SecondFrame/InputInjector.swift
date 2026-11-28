import ApplicationServices
import CoreGraphics
import Foundation

/// Turns raw tablet pointer streams into macOS input:
///  - Stylus -> native tablet events (pressure, tilt, proximity, barrel button = right click)
///  - 1 finger -> tap = click (double/triple-tap), drag = mouse drag (or scroll), long-press = right click
///  - 2 fingers -> continuous trackpad-style scroll with momentum, pinch = magnify, tap = right click
///  - 3 fingers -> swipe left/right = switch Spaces, swipe up = Mission Control, swipe down = App Exposé
///  - 4 fingers -> pinch/spread = Show Desktop
final class InputInjector {
    enum OneFingerDrag: String { case mouse, scroll }
    enum CursorReturnMode: String, Codable, CaseIterable, Identifiable {
        case off = "Off"
        case otherDisplays = "Other Displays Only"
        case always = "Always (All Displays)"
        var id: String { rawValue }
    }

    var oneFingerDrag: OneFingerDrag = .mouse
    /// Controls whether finger and pen touches restore the macOS cursor to its pre-touch location.
    var cursorReturnMode: CursorReturnMode = .otherDisplays
    /// Hides the captured macOS mouse cursor on the tablet while the stylus is active (Android draws a dot pointer).
    var hideCursorForPen: Bool = true
    /// Called when the pen enters/exits proximity so ScreenCapturer can hide/show the macOS cursor.
    var onPenCursorVisibility: ((Bool) -> Void)?
    /// Global bounds (points) of the virtual display; updated by the session.
    var displayBounds: CGRect = .zero
    /// Optional: forward raw contacts to an alternative backend (virtual HID digitizer).
    var rawSink: ((InputEvent, CGRect) -> Bool)?

    private let q = DispatchQueue(label: "sf.input", qos: .userInteractive)
    private let src = CGEventSource(stateID: .hidSystemState)

    static func ensureAccessibilityPermission() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    func handle(_ ev: InputEvent) {
        q.async { self.process(ev) }
    }

    // MARK: - Dispatch

    private func process(_ ev: InputEvent) {
        let bounds = displayBounds
        guard bounds.width > 0, let ap = ev.actionPointer else { return }
        if let sink = rawSink, sink(ev, bounds) { return }

        switch ap.tool {
        case AMotion.toolStylus, AMotion.toolEraser:
            lastPenActivity = Date()
            pen(ev, ap)
        case AMotion.toolFinger:
            // Palm rejection: ignore fingers while the pen is near the screen.
            if penInProximity || Date().timeIntervalSince(lastPenActivity) < 0.3 { return }
            touch(ev)
        default:
            pen(ev, ap) // mouse etc.: behave like a pointer
        }
    }

    private func point(_ p: InputPointer) -> CGPoint {
        let b = displayBounds
        let x = min(max(p.x, 0), 0.9999), y = min(max(p.y, 0), 0.9999)
        return CGPoint(x: b.minX + x * b.width, y: b.minY + y * b.height)
    }

    // MARK: - Pen

    private var penInProximity = false
    private var penEraser = false
    private var penButton: CGMouseButton? = nil
    private var lastPenActivity = Date.distantPast
    private var penExitWork: DispatchWorkItem?
    private let deviceID: Int64 = 0x5346

    // Unified cursor-return state shared by both finger touches and pen input.
    private var savedCursor: CGPoint?
    private var cursorRestoreWork: DispatchWorkItem?

    private func captureCursorIfNeeded() {
        cursorRestoreWork?.cancel()
        cursorRestoreWork = nil
        guard cursorReturnMode != .off, savedCursor == nil,
              let cur = CGEvent(source: nil)?.location else { return }
        if cursorReturnMode == .always || !displayBounds.contains(cur) {
            savedCursor = cur
        }
    }

    private func scheduleCursorRestore(delay: TimeInterval = 0.015) {
        cursorRestoreWork?.cancel()
        cursorRestoreWork = nil
        guard cursorReturnMode != .off, savedCursor != nil else {
            savedCursor = nil
            return
        }
        // Keep `savedCursor` intact until the warp actually executes so rapid follow-up
        // taps/touches cancel this work item and preserve the original cursor position.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cursorRestoreWork = nil
            guard self.cursorReturnMode != .off, let saved = self.savedCursor else {
                self.savedCursor = nil
                return
            }
            self.savedCursor = nil
            CGWarpMouseCursorPosition(saved)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        cursorRestoreWork = work
        q.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func exitPenProximityAndRestore() {
        penExitWork?.cancel()
        penExitWork = nil
        if penInProximity {
            proximity(false, eraser: penEraser)
            penInProximity = false
        }
        if hideCursorForPen { onPenCursorVisibility?(true) }
        scheduleCursorRestore()
    }

    private func pen(_ ev: InputEvent, _ p: InputPointer) {
        let loc = point(p)
        let eraser = p.tool == AMotion.toolEraser
        let barrel = ev.buttons & (AMotion.buttonStylusPrimary | AMotion.buttonStylusSecondary) != 0
        let pressure = max(0, min(1, p.pressure))
        // Android tilt is the angle from perpendicular, orientation the azimuth. Convert to -1...1 tilt X/Y.
        let tiltX = sin(p.tilt) * sin(p.orientation)
        let tiltY = -sin(p.tilt) * cos(p.orientation)

        func ensureProximity() {
            penExitWork?.cancel()
            penExitWork = nil
            captureCursorIfNeeded()
            if hideCursorForPen { onPenCursorVisibility?(false) }
            if !penInProximity || penEraser != eraser {
                if penInProximity { proximity(false, eraser: penEraser) }
                proximity(true, eraser: eraser)
                penInProximity = true
                penEraser = eraser
            }
        }

        switch ev.action {
        case AMotion.actionHoverEnter, AMotion.actionHoverMove:
            ensureProximity()
            tabletMouse(.mouseMoved, loc, button: .left, pressure: 0, tiltX: tiltX, tiltY: tiltY, buttons: 0)
        case AMotion.actionHoverExit:
            exitPenProximityAndRestore()
        case AMotion.actionDown:
            ensureProximity()
            let button: CGMouseButton = barrel ? .right : .left
            penButton = button
            tabletMouse(button == .left ? .leftMouseDown : .rightMouseDown, loc, button: button,
                        pressure: button == .left ? max(pressure, 0.01) : 1, tiltX: tiltX, tiltY: tiltY,
                        buttons: button == .left ? 1 : 2, clickState: clickCount(at: loc))
        case AMotion.actionMove:
            guard let b = penButton else { return }
            tabletMouse(b == .left ? .leftMouseDragged : .rightMouseDragged, loc, button: b,
                        pressure: b == .left ? max(pressure, 0.01) : 1, tiltX: tiltX, tiltY: tiltY,
                        buttons: b == .left ? 1 : 2, clickState: lastClickCount)
        case AMotion.actionUp, AMotion.actionCancel:
            guard let b = penButton else { return }
            penButton = nil
            tabletMouse(b == .left ? .leftMouseUp : .rightMouseUp, loc, button: b,
                        pressure: 0, tiltX: tiltX, tiltY: tiltY, buttons: 0, clickState: lastClickCount)
            // If no hover event follows (quick tap & pull away), exit proximity & restore cursor shortly.
            penExitWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.penButton == nil else { return }
                self.exitPenProximityAndRestore()
            }
            penExitWork = work
            q.asyncAfter(deadline: .now() + 0.14, execute: work)
        default: break
        }
    }

    private func tabletMouse(_ type: CGEventType, _ loc: CGPoint, button: CGMouseButton, pressure: Double,
                             tiltX: Double, tiltY: Double, buttons: Int64, clickState: Int64 = 1) {
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: loc, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        e.setIntegerValueField(.mouseEventClickState, value: clickState)
        e.setDoubleValueField(.mouseEventPressure, value: pressure)
        e.setIntegerValueField(.tabletEventPointX, value: Int64(loc.x * 100))
        e.setIntegerValueField(.tabletEventPointY, value: Int64(loc.y * 100))
        e.setIntegerValueField(.tabletEventPointPressure, value: Int64(pressure * 65535))
        e.setDoubleValueField(.tabletEventTiltX, value: tiltX)
        e.setDoubleValueField(.tabletEventTiltY, value: tiltY)
        e.setIntegerValueField(.tabletEventPointButtons, value: buttons)
        e.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
        e.post(tap: .cghidEventTap)
    }

    private func proximity(_ enter: Bool, eraser: Bool) {
        guard let e = CGEvent(source: src) else { return }
        e.type = .tabletProximity
        e.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletProximity.rawValue))
        e.setIntegerValueField(.tabletProximityEventVendorID, value: 0x056A)
        e.setIntegerValueField(.tabletProximityEventTabletID, value: 1)
        e.setIntegerValueField(.tabletProximityEventPointerID, value: eraser ? 2 : 1)
        e.setIntegerValueField(.tabletProximityEventDeviceID, value: deviceID)
        e.setIntegerValueField(.tabletProximityEventSystemTabletID, value: 1)
        e.setIntegerValueField(.tabletProximityEventVendorPointerType, value: eraser ? 0x080A : 0x0802)
        e.setIntegerValueField(.tabletProximityEventVendorPointerSerialNumber, value: 1)
        e.setIntegerValueField(.tabletProximityEventVendorUniqueID, value: 0x5346)
        // device id | abs x | abs y | buttons | tilt x | tilt y | pressure
        e.setIntegerValueField(.tabletProximityEventCapabilityMask, value: 0x05C7)
        e.setIntegerValueField(.tabletProximityEventPointerType, value: eraser ? 3 : 1)
        e.setIntegerValueField(.tabletProximityEventEnterProximity, value: enter ? 1 : 0)
        e.post(tap: .cghidEventTap)
    }

    // MARK: - Click counting (double / triple click)

    private var lastClickTime = Date.distantPast
    private var lastClickPos = CGPoint.zero
    private var lastClickCount: Int64 = 1

    private func clickCount(at p: CGPoint) -> Int64 {
        let now = Date()
        if now.timeIntervalSince(lastClickTime) < NSEvent.doubleClickInterval && hypot(p.x - lastClickPos.x, p.y - lastClickPos.y) < 16 {
            lastClickCount = min(lastClickCount + 1, 3)
        } else {
            lastClickCount = 1
        }
        lastClickTime = now
        lastClickPos = p
        return lastClickCount
    }

    // MARK: - Touch gestures

    private enum TouchState { case idle, pending, dragging, scrolling1, longPressed, twoFinger, threeFinger, ignoring }
    private enum TwoMode { case undecided, scroll, pinch }

    private var state: TouchState = .idle
    private var contacts: [Int: CGPoint] = [:]
    private var start = CGPoint.zero
    private var startTime = Date()
    private var generation = 0

    private var twoMode: TwoMode = .undecided
    private var twoStartCentroid = CGPoint.zero
    private var twoStartDistance: CGFloat = 0
    private var lastCentroid = CGPoint.zero
    private var lastDistance: CGFloat = 0
    private var twoStartTime = Date()
    private var threeStartCentroid = CGPoint.zero
    private var threeTriggered = false
    private var velocitySamples: [(t: TimeInterval, d: CGPoint)] = []

    private let slop: CGFloat = 6           // points
    private let longPress: TimeInterval = 0.55

    private func centroid(limit: Int = 2) -> CGPoint {
        let ps = Array(contacts.values.prefix(limit))
        guard !ps.isEmpty else { return .zero }
        return CGPoint(x: ps.map(\.x).reduce(0, +) / CGFloat(ps.count), y: ps.map(\.y).reduce(0, +) / CGFloat(ps.count))
    }

    private func spread() -> CGFloat {
        let ps = Array(contacts.values.prefix(2))
        guard ps.count == 2 else { return 0 }
        return hypot(ps[0].x - ps[1].x, ps[0].y - ps[1].y)
    }

    private func touch(_ ev: InputEvent) {
        for p in ev.pointers where p.tool == AMotion.toolFinger { contacts[p.id] = point(p) }
        let ap = ev.actionPointer!
        let loc = point(ap)

        switch ev.action {
        case AMotion.actionDown:
            stopMomentum()
            captureCursorIfNeeded()
            contacts = [ap.id: loc]
            start = loc
            startTime = Date()
            state = .pending
            if savedCursor == nil { mouse(.mouseMoved, loc) }
            generation += 1
            let g = generation
            q.asyncAfter(deadline: .now() + longPress) { [weak self] in
                guard let self, self.generation == g, self.state == .pending else { return }
                self.state = .longPressed
                self.click(.right, at: self.start, count: 1)
                self.scheduleCursorRestore()
            }

        case AMotion.actionPointerDown:
            if contacts.count == 2 && (state == .pending || state == .dragging || state == .scrolling1) {
                if state == .dragging { mouse(.leftMouseUp, loc, clickState: lastClickCount) }
                else if state == .scrolling1 { scroll(phase: 4, delta: .zero, at: loc) }
                state = .twoFinger
                twoMode = .undecided
                twoStartCentroid = centroid(); lastCentroid = twoStartCentroid
                twoStartDistance = spread(); lastDistance = twoStartDistance
                twoStartTime = Date()
                velocitySamples = []
                mouse(.mouseMoved, twoStartCentroid)
            } else if contacts.count == 3 && state != .ignoring {
                if state == .dragging { mouse(.leftMouseUp, loc, clickState: lastClickCount) }
                else if state == .scrolling1 { scroll(phase: 4, delta: .zero, at: loc) }
                else if state == .twoFinger { endTwoFinger(allowTap: false) }
                state = .threeFinger
                threeStartCentroid = centroid(limit: 3)
                threeTriggered = false
            } else if contacts.count > 3 {
                if state == .twoFinger { endTwoFinger(allowTap: false) }
                state = .ignoring
            }

        case AMotion.actionMove:
            switch state {
            case .pending:
                if hypot(loc.x - start.x, loc.y - start.y) > slop {
                    if oneFingerDrag == .scroll {
                        state = .scrolling1
                        lastCentroid = start
                        velocitySamples = []
                        scroll(phase: 1, delta: .zero, at: start)
                        scrollMove(to: loc)
                    } else {
                        state = .dragging
                        mouse(.leftMouseDown, start, clickState: clickCount(at: start))
                        mouse(.leftMouseDragged, loc, clickState: lastClickCount)
                    }
                }
            case .dragging:
                mouse(.leftMouseDragged, loc, clickState: lastClickCount)
            case .scrolling1:
                scrollMove(to: loc)
            case .twoFinger:
                twoFingerMove()
            case .threeFinger:
                threeFingerMove()
            default: break
            }

        case AMotion.actionPointerUp:
            if state == .twoFinger { endTwoFinger(allowTap: true); state = .ignoring }
            else if state == .threeFinger { state = .ignoring }
            contacts.removeValue(forKey: ap.id)

        case AMotion.actionUp, AMotion.actionCancel:
            let cancel = ev.action == AMotion.actionCancel
            switch state {
            case .pending where !cancel:
                let n = clickCount(at: start)
                click(.left, at: start, count: n)
            case .dragging:
                mouse(.leftMouseUp, loc, clickState: lastClickCount)
            case .scrolling1:
                _ = endScroll(at: loc)
            case .twoFinger:
                _ = endTwoFinger(allowTap: !cancel)
            default: break
            }
            state = .idle
            contacts = [:]
            generation += 1
            if momentumTimer == nil { scheduleCursorRestore() }

        default: break
        }
    }

    private func twoFingerMove() {
        let c = centroid(), d = spread()
        if twoMode == .undecided {
            if abs(d - twoStartDistance) > 24 {
                twoMode = .pinch
                gesture(phase: 1, magnification: 0, at: c)
            } else if hypot(c.x - twoStartCentroid.x, c.y - twoStartCentroid.y) > slop {
                twoMode = .scroll
                scroll(phase: 1, delta: .zero, at: c)
            }
        }
        switch twoMode {
        case .scroll:
            scrollMove(to: c)
        case .pinch:
            if lastDistance > 0 { gesture(phase: 2, magnification: Double(d / lastDistance - 1), at: c) }
            lastDistance = d
        case .undecided: break
        }
    }

    @discardableResult
    private func endTwoFinger(allowTap: Bool) -> Bool {
        let c = lastCentroid
        var momentumStarted = false
        switch twoMode {
        case .undecided:
            if allowTap && Date().timeIntervalSince(twoStartTime) < 0.35 { click(.right, at: twoStartCentroid, count: 1) }
        case .scroll:
            momentumStarted = endScroll(at: c)
        case .pinch:
            gesture(phase: 4, magnification: 0, at: c)
        }
        twoMode = .undecided
        return momentumStarted
    }

    /// 3-finger swipes: Left/Right = Switch macOS Spaces, Up = Mission Control, Down = App Exposé.
    private func threeFingerMove() {
        guard !threeTriggered else { return }
        let c = centroid(limit: 3)
        let dx = c.x - threeStartCentroid.x
        let dy = c.y - threeStartCentroid.y
        let threshold: CGFloat = 40
        if abs(dx) > threshold || abs(dy) > threshold {
            threeTriggered = true
            if abs(dx) > abs(dy) {
                // Natural swipe direction: swipe left -> next space right (Ctrl+Right)
                Log.info("3-finger swipe: \(dx < 0 ? "left (next space)" : "right (prev space)")")
                sendCtrlArrow(dx < 0 ? 124 : 123)
            } else {
                // Swipe up -> Mission Control (Ctrl+Up), swipe down -> App Exposé (Ctrl+Down)
                Log.info("3-finger swipe: \(dy < 0 ? "up (Mission Control)" : "down (App Exposé)")")
                sendCtrlArrow(dy < 0 ? 126 : 125)
            }
        }
    }

    /// Posts Control + Arrow with `.maskSecondaryFn` and explicit modifier transitions so macOS
    /// symbolic hotkeys (Mission Control & Spaces) recognize the shortcut reliably.
    private func sendCtrlArrow(_ arrowKeyCode: CGKeyCode) {
        let ctrlKey: CGKeyCode = 59
        let flags: CGEventFlags = [.maskControl, .maskSecondaryFn]
        guard let ctrlDown = CGEvent(keyboardEventSource: src, virtualKey: ctrlKey, keyDown: true),
              let arrowDown = CGEvent(keyboardEventSource: src, virtualKey: arrowKeyCode, keyDown: true),
              let arrowUp = CGEvent(keyboardEventSource: src, virtualKey: arrowKeyCode, keyDown: false),
              let ctrlUp = CGEvent(keyboardEventSource: src, virtualKey: ctrlKey, keyDown: false) else { return }
        ctrlDown.flags = .maskControl
        arrowDown.flags = flags
        arrowUp.flags = flags
        ctrlUp.flags = []
        ctrlDown.post(tap: .cghidEventTap)
        arrowDown.post(tap: .cghidEventTap)
        arrowUp.post(tap: .cghidEventTap)
        ctrlUp.post(tap: .cghidEventTap)
    }

    // MARK: - Scrolling with momentum

    private var scrollRemainder = CGPoint.zero
    private var momentumTimer: DispatchSourceTimer?

    private func scrollMove(to c: CGPoint) {
        let d = CGPoint(x: c.x - lastCentroid.x, y: c.y - lastCentroid.y)
        lastCentroid = c
        let now = Date().timeIntervalSinceReferenceDate
        velocitySamples.append((now, d))
        velocitySamples.removeAll { now - $0.t > 0.08 }
        scroll(phase: 2, delta: d, at: c)
    }

    @discardableResult
    private func endScroll(at c: CGPoint) -> Bool {
        scroll(phase: 4, delta: .zero, at: c)
        guard let first = velocitySamples.first else { return false }
        let span = max(Date().timeIntervalSinceReferenceDate - first.t, 1.0 / 120)
        let sum = velocitySamples.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.d.x, y: $0.y + $1.d.y) }
        var v = CGPoint(x: sum.x / span, y: sum.y / span) // points / s
        guard hypot(v.x, v.y) > 150 else { return false }

        let t = DispatchSource.makeTimerSource(queue: q)
        var first_ = true
        t.schedule(deadline: .now(), repeating: 1.0 / 120)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            v = CGPoint(x: v.x * 0.955, y: v.y * 0.955)
            if hypot(v.x, v.y) < 20 {
                self.scroll(phase: 0, momentum: 3, delta: .zero, at: c)
                self.stopMomentum()
                self.scheduleCursorRestore()
                return
            }
            self.scroll(phase: 0, momentum: first_ ? 1 : 2, delta: CGPoint(x: v.x / 120, y: v.y / 120), at: c)
            first_ = false
        }
        momentumTimer = t
        t.resume()
        return true
    }

    private func stopMomentum() {
        momentumTimer?.cancel()
        momentumTimer = nil
    }

    /// Continuous (trackpad-like) pixel scroll. Content follows the finger.
    private func scroll(phase: Int64, momentum: Int64 = 0, delta: CGPoint, at loc: CGPoint) {
        scrollRemainder.x += delta.x
        scrollRemainder.y += delta.y
        let ix = scrollRemainder.x.rounded(.towardZero), iy = scrollRemainder.y.rounded(.towardZero)
        scrollRemainder.x -= ix; scrollRemainder.y -= iy
        guard let e = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2,
                              wheel1: Int32(iy), wheel2: Int32(ix), wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(delta.y))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(delta.x))
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(iy))
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(ix))
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        e.location = loc
        e.post(tap: .cghidEventTap)
    }

    // MARK: - Magnify (pinch). Uses undocumented gesture event fields; best effort.

    private static func field(_ raw: UInt32) -> CGEventField { unsafeBitCast(raw, to: CGEventField.self) }

    private func gesture(phase: Int64, magnification: Double, at loc: CGPoint) {
        guard let e = CGEvent(source: nil) else { return }
        e.setIntegerValueField(Self.field(55), value: 29)        // kCGSEventTypeField = NSEventTypeGesture
        e.setIntegerValueField(Self.field(110), value: 8)        // gesture HID type: zoom / magnify
        e.setDoubleValueField(Self.field(113), value: magnification)
        e.setIntegerValueField(Self.field(132), value: phase)    // 1 began, 2 changed, 4 ended
        e.location = loc
        e.post(tap: .cghidEventTap)
    }

    // MARK: - Mouse helpers

    private func mouse(_ type: CGEventType, _ loc: CGPoint, button: CGMouseButton = .left, clickState: Int64 = 1) {
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: loc, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clickState)
        e.post(tap: .cghidEventTap)
    }

    private func click(_ button: CGMouseButton, at loc: CGPoint, count: Int64) {
        let (down, up): (CGEventType, CGEventType) = button == .left ? (.leftMouseDown, .leftMouseUp) : (.rightMouseDown, .rightMouseUp)
        mouse(.mouseMoved, loc)
        mouse(down, loc, button: button, clickState: count)
        mouse(up, loc, button: button, clickState: count)
    }
}

import AppKit
