import Dispatch
import XCTest
@testable import PairingCore

final class ConfirmationScheduleTests: XCTestCase {
    func testDelayedTimersCannotEnableExtraReadsBeforeAllSixAreVerified() {
        for count in 0...5 {
            var schedule = ConfirmationSchedule()
            schedule.arm(acknowledged: count, now: 1)
            schedule.record(.timer, start: 1.075, end: 1.076, matched: false)
            schedule.arm(acknowledged: count, now: 1.076)
            XCTAssertFalse(schedule.shouldSupplement(at: 1.100))
            XCTAssertNil(schedule.timing.maxTimerWaitMS)
        }
    }

    func testOnTimeTimersDoNotNeedExtraWakeups() {
        var schedule = ConfirmationSchedule()
        for i in 0..<20 {
            let start = Double(i) * 0.020
            schedule.arm(acknowledged: 6, now: start)
            XCTAssertFalse(schedule.shouldSupplement(at: start))
            schedule.record(.timer, start: start + 0.019, end: start + 0.020, matched: false)
        }
        XCTAssertEqual(schedule.timing.maxTimerWaitMS ?? -1, 19, accuracy: 0.01)
        XCTAssertEqual(schedule.timing.extraChecks, 0)
    }

    func testLateTimersEnableOnlyABoundedWindowOfOptionalReads() {
        var schedule = ConfirmationSchedule()
        schedule.arm(acknowledged: 6, now: 10)
        schedule.record(.timer, start: 10.075, end: 10.076, matched: false)
        schedule.arm(acknowledged: 6, now: 10.076)
        XCTAssertTrue(schedule.shouldSupplement(at: 10.076))
        XCTAssertFalse(schedule.canReadNow(at: 10.078))
        XCTAssertTrue(schedule.canReadNow(at: 10.091))
        schedule.record(.precise, start: 10.091, end: 10.092, matched: false)
        XCTAssertNil(schedule.timing.confirmedBy)
        XCTAssertFalse(schedule.canReadNow(at: 10.093))
        schedule.record(.timer, start: 10.153, end: 10.154, matched: false)
        schedule.arm(acknowledged: 6, now: 10.154)
        XCTAssertEqual(schedule.timing.maxTimerWaitMS ?? -1, 77, accuracy: 0.01)
        XCTAssertTrue(schedule.canReadNow(at: 10.190))
        XCTAssertFalse(schedule.shouldSupplement(at: 10.500))
        XCTAssertFalse(schedule.canReadNow(at: 11))
        XCTAssertEqual(schedule.timing.checks, 3)
        XCTAssertEqual(schedule.timing.extraChecks, 1)
        XCTAssertEqual(schedule.timing.scanMS, 3, accuracy: 0.01)
    }

    func testEitherPathCanConfirmButNeitherCanRearmAfterSuccess() {
        for trigger in [ConfirmationSchedule.Trigger.precise, .timer] {
            var schedule = ConfirmationSchedule()
            schedule.arm(acknowledged: 6, now: 0)
            schedule.record(.timer, start: 0.075, end: 0.076, matched: false)
            schedule.arm(acknowledged: 6, now: 0.076)
            schedule.record(trigger, start: 0.091, end: 0.092, matched: true)
            XCTAssertEqual(schedule.timing.confirmedBy, trigger)
            XCTAssertEqual(schedule.timing.lastNegativeToMatchMS ?? -1, 17, accuracy: 0.01)
            schedule.arm(acknowledged: 6, now: 0.092)
            XCTAssertFalse(schedule.shouldSupplement(at: 0.120))
        }
    }

    func testExtraChecksHaveAnIndependentUpperBound() {
        var schedule = ConfirmationSchedule()
        schedule.arm(acknowledged: 6, now: 0)
        schedule.record(.timer, start: 0.040, end: 0.041, matched: false)
        schedule.arm(acknowledged: 6, now: 0.041)
        for index in 1...28 {
            let time = 0.041 + Double(index) * 0.015
            XCTAssertTrue(schedule.canReadNow(at: time))
            schedule.record(.precise, start: time, end: time + 0.001, matched: false)
        }
        XCTAssertFalse(schedule.shouldSupplement(at: 0.480))
        schedule.record(.timer, start: 0.480, end: 0.481, matched: true)
        XCTAssertEqual(schedule.timing.confirmedBy, .timer)
        XCTAssertEqual(schedule.timing.extraChecks, 28)
    }

    func testCoalescedRegularCallbackCannotUndoObservedLateness() {
        var schedule = ConfirmationSchedule()
        schedule.arm(acknowledged: 6, now: 0)
        schedule.record(.timer, start: 0.075, end: 0.076, matched: false)
        schedule.arm(acknowledged: 6, now: 0.076)
        XCTAssertTrue(schedule.shouldSupplement(at: 0.077))
        schedule.record(.timer, start: 0.094, end: 0.095, matched: false)
        schedule.arm(acknowledged: 6, now: 0.095)
        XCTAssertTrue(schedule.shouldSupplement(at: 0.110))
        XCTAssertFalse(schedule.canReadNow(at: 0.096))
        XCTAssertTrue(schedule.canReadNow(at: 0.111))
        XCTAssertFalse(schedule.shouldSupplement(at: 0.501))
    }

    func testActualTimerIsOneShotAndCanBeRearmed() {
        let triggered = DispatchSemaphore(value: 0)
        let timer = ReadTimer(queue: DispatchQueue(label: "test.confirmation")) {
            triggered.signal()
        }
        timer.arm(afterMS: 2)
        XCTAssertEqual(triggered.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(triggered.wait(timeout: .now() + 0.050), .timedOut)
        timer.arm(afterMS: ConfirmationSchedule.pollMS)
        withExtendedLifetime(timer) {
            XCTAssertEqual(triggered.wait(timeout: .now() + 2), .success)
        }
    }
}
