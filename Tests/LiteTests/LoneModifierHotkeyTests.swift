import AppKit
import XCTest
@testable import Lite

/// Right Option alone in the hybrid slot. No event taps or monitors are installed, and key state is faked.
final class LoneModifierHotkeyTests: XCTestCase {
    private let rightOption: UInt16 = 0x3D
    /// Generic Option flag plus the device bit of the right key.
    private let rightOptionFlags: UInt64 = CGEventFlags.maskAlternate.rawValue | 0x40

    private var service: HotkeyService!
    private var starts = 0
    private var stops = 0
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private var held = false
    private var eventTime: CGEventTimestamp = 1_000_000_000

    override func setUp() {
        service = HotkeyService()
        service.suspendMonitoring()
        starts = 0
        stops = 0
        held = false
        service.onDictationStart = { [unowned self] _ in starts += 1 }
        service.onDictationStop = { [unowned self] in stops += 1 }
        service.now = { [unowned self] in clock }
        service.keyStateProvider = { _ in false }
        service.mouseButtonStateProvider = { _ in false }
        service.modifierFlagsStateProvider = { [unowned self] in
            held ? NSEvent.ModifierFlags(rawValue: UInt(rightOptionFlags)) : []
        }
        service.hybridModifierHoldActivationDelay = 30
        service.setHotkeyForTesting(UnifiedHotkey(keyCode: rightOption, modifierFlags: 0, isFn: false), for: .hybrid)
    }

    override func tearDown() {
        // Also cancels a hold that is still pending.
        service.setHotkeyForTesting(UnifiedHotkey(keyCode: rightOption, modifierFlags: 0, isFn: false), for: .hybrid)
        service = nil
    }

    private func send(_ keyCode: UInt16, type: CGEventType, flags: UInt64) throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: type != .keyUp))
        event.type = type
        event.flags = CGEventFlags(rawValue: flags)
        eventTime += 1_000_000
        event.timestamp = eventTime
        _ = service.processEventForTesting(try XCTUnwrap(NSEvent(cgEvent: event)), source: .monitor)
    }

    private func press() throws {
        held = true
        try send(rightOption, type: .flagsChanged, flags: rightOptionFlags)
    }

    private func release() throws {
        held = false
        try send(rightOption, type: .flagsChanged, flags: 0)
    }

    private func typeAnotherKey() throws {
        try send(8, type: .keyDown, flags: rightOptionFlags)
        try send(8, type: .keyUp, flags: rightOptionFlags)
    }

    /// The service ignores a second identical press within 0.12 s of real time.
    private func pauseBetweenTaps() { Thread.sleep(forTimeInterval: 0.2) }

    func testTapStartsAndSecondTapStops() throws {
        try press()
        XCTAssertEqual(starts, 0)
        try release()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(stops, 0)
        XCTAssertEqual(service.currentMode, .toggle)

        pauseBetweenTaps()
        clock += 5
        try press()
        try release()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(stops, 1)
    }

    func testShortcutWithAnotherKeyStartsNothing() throws {
        try press()
        try typeAnotherKey()
        try release()
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(stops, 0)
    }

    private func assertShortcutDoesNotStopRecording(secondsAfterStart: TimeInterval) throws {
        try press()
        try release()
        XCTAssertEqual(starts, 1)

        pauseBetweenTaps()
        clock += secondsAfterStart
        try press()
        try typeAnotherKey()
        try release()
        XCTAssertEqual(stops, 0, "a shortcut typed while recording must not stop it")
        XCTAssertEqual(service.currentMode, .toggle)
    }

    func testShortcutRightAfterStartDoesNotStopRecording() throws {
        try assertShortcutDoesNotStopRecording(secondsAfterStart: 0.5)
    }

    func testShortcutLaterInTheRecordingDoesNotStopIt() throws {
        try assertShortcutDoesNotStopRecording(secondsAfterStart: 5)
    }

    func testHoldStartsAndReleaseStops() async throws {
        service.hybridModifierHoldActivationDelay = 0.05
        let started = expectation(description: "hold starts dictation")
        service.onDictationStart = { [unowned self] _ in
            starts += 1
            started.fulfill()
        }
        try press()
        XCTAssertEqual(starts, 0)
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(service.currentMode, .pushToTalk)
        try release()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(stops, 1)
    }

    // MARK: Fn

    private func sendFn(_ down: Bool) throws {
        try send(0x3F, type: .flagsChanged, flags: down ? CGEventFlags.maskSecondaryFn.rawValue : 0)
    }

    func testFnTapStartsAndNextTapStops() throws {
        service.setHotkeyForTesting(UnifiedHotkey(keyCode: 0, modifierFlags: 0, isFn: true), for: .hybrid)
        try sendFn(true)
        XCTAssertEqual(starts, 0)
        try sendFn(false)
        XCTAssertEqual(starts, 1)
        pauseBetweenTaps()
        try sendFn(true)
        try sendFn(false)
        XCTAssertEqual(stops, 1)
    }

    func testFnWithAnotherKeyStartsNothing() throws {
        service.setHotkeyForTesting(UnifiedHotkey(keyCode: 0, modifierFlags: 0, isFn: true), for: .hybrid)
        try sendFn(true)
        try send(0x33, type: .keyDown, flags: CGEventFlags.maskSecondaryFn.rawValue)
        try send(0x33, type: .keyUp, flags: CGEventFlags.maskSecondaryFn.rawValue)
        try sendFn(false)
        XCTAssertEqual(starts, 0)
    }

    func testAnotherKeyDuringAHeldRecordingReportsAnInterruption() throws {
        var interruptions = 0
        service.onPushToTalkInterruption = { interruptions += 1 }
        service.discardPushToTalkRecordingOnExtraKeyPress = true
        service.hybridModifierHoldActivationDelay = 0.01
        try press()
        let started = expectation(description: "started")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { started.fulfill() }
        wait(for: [started], timeout: 1)
        XCTAssertEqual(starts, 1)
        try send(0x7B, type: .keyDown, flags: rightOptionFlags)
        XCTAssertEqual(interruptions, 1)
    }
}
