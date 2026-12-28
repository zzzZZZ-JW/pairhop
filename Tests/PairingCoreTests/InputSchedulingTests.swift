import Dispatch
import XCTest
@testable import PairingCore

final class InputSchedulingTests: XCTestCase {
    func testQuickReadBeforeFocusKeepsJustOneNotificationForThisKey() {
        var schedule = ReadbackSchedule()
        let first = schedule.arm(acceptFocus: true)
        XCTAssertTrue(schedule.takeTimer(first))
        let followUp = schedule.rearm()
        XCTAssertFalse(schedule.takeTimer(first))
        XCTAssertTrue(schedule.takeFocus())
        XCTAssertFalse(schedule.takeTimer(followUp))
        let last = schedule.rearm()
        XCTAssertFalse(schedule.takeFocus())
        XCTAssertTrue(schedule.takeTimer(last))
        XCTAssertFalse(schedule.takeTimer(last))
    }

    func testNoFocusWakeupOnLastDigitOrAfterLeavingFastReads() {
        var schedule = ReadbackSchedule()
        let first = schedule.arm(acceptFocus: true)
        XCTAssertTrue(schedule.takeTimer(first))
        let last = schedule.arm(acceptFocus: false)
        XCTAssertFalse(schedule.takeFocus())
        XCTAssertTrue(schedule.takeTimer(last))
        let followUp = schedule.rearm()
        XCTAssertFalse(schedule.takeFocus())
        XCTAssertTrue(schedule.takeTimer(followUp))
    }

    func testFocusCanWinOnlyOnceAndItsTimerCannotFireOnTheNextDigit() {
        var schedule = ReadbackSchedule()
        let first = schedule.arm(acceptFocus: true)
        XCTAssertTrue(schedule.takeFocus())
        XCTAssertFalse(schedule.takeFocus())
        let second = schedule.arm(acceptFocus: true)
        XCTAssertFalse(schedule.takeTimer(first))
        XCTAssertTrue(schedule.takeTimer(second))
        XCTAssertFalse(schedule.takeFocus())
        XCTAssertFalse(schedule.takeTimer(second))
    }

    func testTimeoutStillReadsWhenChromeSendsNoFocusChange() {
        var schedule = ReadbackSchedule()
        let first = schedule.arm(acceptFocus: true)
        XCTAssertTrue(schedule.takeTimer(first))
        XCTAssertFalse(schedule.takeFocus())
        let waiting = schedule.arm(acceptFocus: false)
        XCTAssertFalse(schedule.takeFocus())
        XCTAssertTrue(schedule.takeTimer(waiting))
    }

    func testNoOldTimerCanConsumeAReplacedRead() {
        var schedule = ReadbackSchedule()
        let stale = schedule.arm(acceptFocus: true)
        let latest = schedule.arm(acceptFocus: false)
        XCTAssertFalse(schedule.takeTimer(stale))
        XCTAssertFalse(schedule.takeFocus())
        XCTAssertTrue(schedule.takeTimer(latest))
    }

    func testPreflightStartsBeforeConsumptionAndCannotAuthorizeWhilePending() {
        let queue = DispatchQueue(label: "test.post-permission")
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let check = PostAccessCheck(on: queue) {
            started.signal()
            return release.wait(timeout: .now() + 2) == .success
        }
        XCTAssertEqual(started.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(check.result(until: .now()), .timedOut)
        release.signal()
        XCTAssertEqual(check.result(until: .now() + 1, maxAgeNS: 1_000_000_000), .allowed)
        XCTAssertEqual(check.result(until: .now() + 1, maxAgeNS: 0), .expired)
    }

    func testDenialIsNeverTreatedAsAnExpiredGrant() {
        let check = PostAccessCheck(on: DispatchQueue(label: "test.denial")) { false }
        XCTAssertEqual(check.result(until: .now() + 1, maxAgeNS: 0), .denied)
    }
}
