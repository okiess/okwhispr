import Testing
@testable import OkWhisprCore

private typealias Bit = HotkeyStateMachine.FlagBit

@Suite struct HotkeyStateMachineTests {

    private let rightCmdKey: Int64 = 54
    private let leftCmdKey: Int64 = 55
    private let rightDown = Bit.command | Bit.deviceRightCommand
    private let leftDown = Bit.command | Bit.deviceLeftCommand

    @Test func rightCommandPressAndRelease() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: rightDown) == .start)
        #expect(machine.isHeld)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: 0) == .stop)
        #expect(!machine.isHeld)
    }

    @Test func leftCommandAloneDoesNothing() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        #expect(machine.flagsChanged(keyCode: leftCmdKey, flags: leftDown) == nil)
        #expect(machine.flagsChanged(keyCode: leftCmdKey, flags: 0) == nil)
    }

    @Test func releasingRightWhileLeftIsHeldStops() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: rightDown) == .start)
        #expect(machine.flagsChanged(keyCode: leftCmdKey, flags: rightDown | leftDown) == nil)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: leftDown) == .stop)
    }

    @Test func eventsWithoutDeviceBitsUseTheGenericFlag() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: Bit.command) == .start)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: 0) == .stop)
    }

    @Test func fnIgnoresOtherModifiers() {
        var machine = HotkeyStateMachine(key: .fn)
        #expect(machine.flagsChanged(keyCode: 63, flags: Bit.secondaryFn) == .start)
        #expect(machine.flagsChanged(keyCode: 56, flags: Bit.secondaryFn | 0x20000) == nil)
        #expect(machine.flagsChanged(keyCode: 63, flags: 0) == .stop)
    }

    @Test(arguments: [HotkeyKey.rightCommand, .fn])
    func shortcutCancelsOnceAndSuppressesStop(key: HotkeyKey) {
        var machine = HotkeyStateMachine(key: key)
        let down = key == .fn ? Bit.secondaryFn : rightDown
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: down) == .start)
        #expect(machine.otherKeyDown() == .cancel)
        #expect(machine.otherKeyDown() == nil)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: 0) == nil)
        #expect(!machine.isHeld)
    }

    @Test func otherKeysWithoutHoldDoNothing() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        #expect(machine.otherKeyDown() == nil)
    }

    @Test func newPressAfterCancelledHoldWithLostReleaseStarts() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        _ = machine.flagsChanged(keyCode: rightCmdKey, flags: rightDown)
        _ = machine.otherKeyDown()
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: rightDown) == .start)
        #expect(machine.flagsChanged(keyCode: rightCmdKey, flags: 0) == .stop)
    }

    @Test func lostReleaseIsRecoveredAfterTwoMismatches() {
        var machine = HotkeyStateMachine(key: .fn)
        _ = machine.flagsChanged(keyCode: 63, flags: Bit.secondaryFn)
        #expect(machine.reconcile(physicallyDown: true) == nil)
        #expect(machine.reconcile(physicallyDown: false) == nil)
        #expect(machine.reconcile(physicallyDown: false) == .stop)
        #expect(!machine.isHeld)
    }

    @Test func singleMismatchDoesNotStop() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        _ = machine.flagsChanged(keyCode: rightCmdKey, flags: rightDown)
        for _ in 0..<5 {
            #expect(machine.reconcile(physicallyDown: true) == nil)
            #expect(machine.reconcile(physicallyDown: false) == nil)
        }
        #expect(machine.isHeld)
    }

    @Test func physicalStateIsIgnoredUntilItWasSeenDown() {
        var machine = HotkeyStateMachine(key: .fn)
        _ = machine.flagsChanged(keyCode: 63, flags: Bit.secondaryFn)
        for _ in 0..<10 { #expect(machine.reconcile(physicallyDown: false) == nil) }
        #expect(machine.isHeld)
    }

    @Test func recoveredReleaseOfCancelledHoldDoesNotStop() {
        var machine = HotkeyStateMachine(key: .rightCommand)
        _ = machine.flagsChanged(keyCode: rightCmdKey, flags: rightDown)
        _ = machine.reconcile(physicallyDown: true)
        _ = machine.otherKeyDown()
        _ = machine.reconcile(physicallyDown: false)
        #expect(machine.reconcile(physicallyDown: false) == nil)
        #expect(!machine.isHeld)
    }
}
