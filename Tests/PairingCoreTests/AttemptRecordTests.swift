import Foundation
import XCTest
@testable import PairingCore

final class AttemptRecordTests: XCTestCase {
    func testLegacyRecordsDecodeWithoutInventingReadbackOrRetries() throws {
        let json = #"{"id":"sample","timestamp":0,"outcome":"aborted","enteredDigits":2,"reason":"user_input_detected"}"#
        let record = try JSONDecoder().decode(AttemptRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.enteredDigits, 2)
        XCTAssertNil(record.acknowledgedDigits)
        XCTAssertNil(record.retryCount)
        XCTAssertNil(record.inputActivity)
        XCTAssertNil(record.timing)
        XCTAssertNil(record.confirmation)
    }

    func testTimingContainsOnlyAggregateDurationsAndCounts() throws {
        var timing = AttemptRecord.InputTiming()
        timing.readyToLastPostMS = 75.5
        timing.focusWakeups = 4
        timing.readbacks = 7
        let record = AttemptRecord(id: "sample", outcome: "confirmed", readyToInputMS: 80,
                                   observedToInputMS: 120, observedToConfirmedMS: 450,
                                   enteredDigits: 6, reason: nil, acknowledgedDigits: 6,
                                   retryCount: 0, timing: timing)
        let data = try JSONEncoder().encode(record)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metrics = try XCTUnwrap(json["timing"] as? [String: NSNumber])
        XCTAssertEqual(Set(metrics.keys), ["readyToLastPostMS", "scheduledWaitMS", "permissionWaitMS",
                                          "revalidationMS", "readbackMS", "focusWakeups", "readbacks"])
        let decoded = try XCTUnwrap(JSONDecoder().decode(AttemptRecord.self, from: data).timing)
        XCTAssertEqual(decoded.readyToLastPostMS, 75.5)
        XCTAssertEqual(decoded.focusWakeups, 4)
        XCTAssertEqual(decoded.readbacks, 7)
    }

    func testExistingInputTimingDecodesWithoutConfirmationMetrics() throws {
        let json = #"""
        {"id":"sample","timestamp":0,"outcome":"confirmed","enteredDigits":6,
         "timing":{"scheduledWaitMS":50,"permissionWaitMS":0,"revalidationMS":0,
                   "readbackMS":2,"focusWakeups":4,"readbacks":8}}
        """#
        let record = try JSONDecoder().decode(AttemptRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.timing?.readbacks, 8)
        XCTAssertNil(record.confirmation)
    }

    func testConnectionMetricsContainOnlyCountersDurationsAndTrigger() throws {
        var schedule = ConfirmationSchedule()
        schedule.record(.timer, start: 1, end: 1.001, matched: false)
        schedule.arm(acknowledged: 6, now: 1.001)
        schedule.record(.timer, start: 1.076, end: 1.077, matched: false)
        schedule.arm(acknowledged: 6, now: 1.077)
        schedule.record(.precise, start: 1.092, end: 1.093, matched: true)
        let record = AttemptRecord(id: "sample", outcome: "confirmed", readyToInputMS: 80,
                                   observedToInputMS: 120, observedToConfirmedMS: 450,
                                   enteredDigits: 6, reason: nil, acknowledgedDigits: 6,
                                   retryCount: 0, confirmation: schedule.timing)
        let data = try JSONEncoder().encode(record)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metrics = try XCTUnwrap(json["confirmation"] as? [String: Any])
        XCTAssertEqual(Set(metrics.keys), ["checks", "extraChecks", "scanMS", "confirmedBy",
                                          "lastNegativeToMatchMS", "maxTimerWaitMS"])
        let decoded = try XCTUnwrap(JSONDecoder().decode(AttemptRecord.self, from: data).confirmation)
        XCTAssertEqual(decoded.confirmedBy, .precise)
        XCTAssertEqual(decoded.checks, 3)
        XCTAssertEqual(decoded.extraChecks, 1)
    }

    func testInterruptionAddsOnlyProgressCountsAndAnActivityCategory() throws {
        let record = AttemptRecord(id: "sample", outcome: "aborted", readyToInputMS: nil,
                                   observedToInputMS: nil, observedToConfirmedMS: nil,
                                   enteredDigits: 3, reason: "user_input_detected",
                                   acknowledgedDigits: 2, retryCount: 1, inputActivity: .mouse)
        let data = try JSONEncoder().encode(record)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["id", "timestamp", "outcome", "reason", "enteredDigits",
                                          "acknowledgedDigits", "retryCount", "inputActivity"])
        let decoded = try JSONDecoder().decode(AttemptRecord.self, from: data)
        XCTAssertEqual(decoded.inputActivity, .mouse)
        XCTAssertEqual(decoded.acknowledgedDigits, 2)
        XCTAssertEqual(decoded.retryCount, 1)
    }
}
