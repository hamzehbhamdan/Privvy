import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI Ctrl-C rule")
struct CLIInterruptTests {
    private let t0 = ContinuousClock.now

    @Test func theNoteIsExact() {
        #expect(CLIInterrupt.pressAgain == "Press Ctrl-C again to quit")
        #expect(CLIInterrupt.window == .seconds(2))
    }

    @Test func stopsWhatsRunningFirst() {
        var i = CLIInterrupt()
        #expect(i.press(busy: true, pickerOpen: true, lineEmpty: false, now: t0) == .stop)
        #expect(!i.isArmed(now: t0))
        // Two presses while busy never quit.
        #expect(i.press(busy: true, lineEmpty: true, now: t0) == .stop)
        #expect(i.press(busy: true, lineEmpty: true, now: t0 + .milliseconds(10)) == .stop)
    }

    @Test func thenClosesThePickerThenClearsTheLine() {
        var i = CLIInterrupt()
        #expect(i.press(busy: false, pickerOpen: true, lineEmpty: false, now: t0) == .closePicker)
        #expect(i.press(busy: false, lineEmpty: false, now: t0) == .clearLine)
        #expect(!i.isArmed(now: t0))
    }

    @Test func onAnEmptyLineTwiceWithinTwoSecondsQuits() {
        var i = CLIInterrupt()
        #expect(i.press(busy: false, lineEmpty: true, now: t0) == .armed)
        #expect(i.isArmed(now: t0 + .milliseconds(1999)))
        #expect(i.press(busy: false, lineEmpty: true, now: t0 + .milliseconds(1999)) == .quit)
        #expect(!i.isArmed(now: t0 + .milliseconds(1999)))
    }

    @Test func aSecondPressAfterTheWindowArmsAgain() {
        var i = CLIInterrupt()
        _ = i.press(busy: false, lineEmpty: true, now: t0)
        #expect(!i.isArmed(now: t0 + .seconds(2)))
        #expect(i.press(busy: false, lineEmpty: true, now: t0 + .seconds(2)) == .armed)
        #expect(i.press(busy: false, lineEmpty: true, now: t0 + .seconds(3)) == .quit)
    }

    @Test func clearingTheLineOrStartingARequestForgetsTheFirstPress() {
        var i = CLIInterrupt()
        _ = i.press(busy: false, lineEmpty: true, now: t0)
        #expect(i.press(busy: false, lineEmpty: false, now: t0 + .milliseconds(100)) == .clearLine)
        #expect(i.press(busy: false, lineEmpty: true, now: t0 + .milliseconds(200)) == .armed)
        i.disarm()
        #expect(!i.isArmed(now: t0 + .milliseconds(300)))
        #expect(i.press(busy: false, lineEmpty: true, now: t0 + .milliseconds(300)) == .armed)
    }
}
