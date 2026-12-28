import XCTest
@testable import PairingCore

final class InputProgressTests: XCTestCase {
    private let pin = "001233"

    private func fields(_ count: Int) -> [String] {
        pin.enumerated().map { index, digit in index < count ? String(digit) : "" }
    }

    private func afterSending(_ count: Int) -> InputProgress {
        var input = InputProgress()
        for index in 0..<count {
            let action = input.next(values: fields(index), pin: pin, focus: .field(index), now: 0)
            XCTAssertEqual(action, .send(index))
            input.didPost(at: 0)
        }
        return input
    }

    func testFocusAndValueCanUpdateInEitherOrderWithoutDuplicatingADigit() {
        for index in 1...5 {
            for (visible, focus) in [(index, index - 1), (index - 1, index)] {
                var input = afterSending(index)
                XCTAssertEqual(input.next(values: fields(visible), pin: pin, focus: .field(focus), now: 0.010), .wait)
                XCTAssertEqual(input.next(values: fields(index), pin: pin, focus: .field(index), now: 0.030), .send(index))
                XCTAssertEqual(input.acknowledged, index)
                XCTAssertEqual(input.retries, 0)
            }
        }
    }

    func testFastWakeupsAreBoundedPerPostAndExpireOnAStall() {
        var input = InputProgress()
        XCTAssertNil(input.reserveFastRead(at: 0))
        input.didPost(at: 0)
        XCTAssertEqual(input.reserveFastRead(at: 0), 5)
        for time in [0.005, 0.008, 0.011, 0.014] {
            XCTAssertEqual(input.reserveFastRead(at: time), 3)
        }
        XCTAssertNil(input.reserveFastRead(at: 0.017))
        XCTAssertEqual(input.next(values: fields(1), pin: pin, focus: .field(1), now: 0.018), .send(1))
        input.didPost(at: 0.018)
        XCTAssertEqual(input.reserveFastRead(at: 0.018), 5)
        XCTAssertNil(input.reserveFastRead(at: 0.050))
        XCTAssertNil(input.reserveFastRead(at: 0.400))
    }

    func testEarlyReadsCoverTheLastPendingDigitButEndBeforeConfirmation() {
        var input = afterSending(6)
        XCTAssertEqual(input.reserveFastRead(at: 0), 2)
        XCTAssertEqual(input.next(values: fields(5), pin: pin, focus: .field(5), now: 0.002), .wait)
        XCTAssertNotNil(input.reserveFastRead(at: 0.002))
        XCTAssertEqual(input.next(values: fields(6), pin: pin, focus: .field(5), now: 0.004), .awaitConnection)
        XCTAssertNil(input.reserveFastRead(at: 0.004))
        XCTAssertEqual(input.retries, 0)
    }

    func testLastDigitCanUseOneMoreTimerInPlaceOfAFocusNotification() {
        var input = afterSending(6)
        for time in [0.0, 0.003, 0.007, 0.011, 0.015, 0.019] {
            XCTAssertNotNil(input.reserveFastRead(at: time))
            XCTAssertEqual(input.next(values: fields(5), pin: pin, focus: .field(5), now: time), .wait)
        }
        XCTAssertNil(input.reserveFastRead(at: 0.023))
        XCTAssertEqual(input.pollDelayMS(at: 0.023), 15)
        XCTAssertEqual(input.retries, 0)
    }

    func testSlowFormReturnsToNormalPollingAfterTheFirstFrames() {
        let input = afterSending(2)
        XCTAssertEqual(input.pollDelayMS(at: 0.005), 5)
        XCTAssertEqual(input.pollDelayMS(at: 0.030), 10)
        XCTAssertEqual(input.pollDelayMS(at: 0.310), 10)
        let submitted = afterSending(6)
        XCTAssertEqual(submitted.pollDelayMS(at: 0.005), 15)
        XCTAssertEqual(submitted.pollDelayMS(at: 0.350), 15)
    }

    func testPendingValueIsReadLastWhileResultsStayInFormOrder() {
        for index in 0..<6 {
            let input = afterSending(index + 1)
            var reads: [Int] = []
            let expected = fields(index + 1)
            let values = input.readFields { position in
                reads.append(position)
                // The last key becomes visible while reading the other five.
                if position == index && reads.count < 6 { return "" }
                return expected[position]
            }
            XCTAssertEqual(values, expected)
            XCTAssertEqual(reads.last, index)
            XCTAssertEqual(reads.sorted(), Array(0..<6))
            for missing in 0..<6 {
                XCTAssertNil(input.readFields { $0 == missing ? nil : expected[$0] })
            }
        }
    }

    func testPreflightSpeculationStopsAfterTwoReadsOrThirtyMilliseconds() {
        var input = InputProgress()
        XCTAssertTrue(input.reservePreflight(at: 100))
        input.didPost(at: 100)
        XCTAssertTrue(input.reservePreflight(at: 100.002))
        XCTAssertTrue(input.reservePreflight(at: 100.010))
        XCTAssertFalse(input.reservePreflight(at: 100.019))
        XCTAssertEqual(input.next(values: fields(1), pin: pin, focus: .field(1), now: 100.024), .send(1))
        input.didPost(at: 100.025)
        XCTAssertTrue(input.reservePreflight(at: 100.028))
        XCTAssertFalse(input.reservePreflight(at: 100.060))
        XCTAssertFalse(input.reservePreflight(at: 100.400))
        var submitted = afterSending(6)
        XCTAssertFalse(submitted.reservePreflight(at: 0.001))
    }

    func testLostKeyMustStayAbsentAcrossSeparateReadsAndOnlyOnePositionCanBeRetried() {
        for index in 0..<6 {
            var input = afterSending(index + 1)
            let before = fields(index)
            for time in [0.010, 0.170, 0.300, 0.320] {
                XCTAssertEqual(input.next(values: before, pin: pin, focus: .field(index), now: time), .wait)
            }
            guard input.next(values: before, pin: pin, focus: .field(index), now: 0.400) == .retry(index) else {
                XCTFail("Stable missing position should be retried"); continue
            }
            input.didPost(at: 0.400)
            XCTAssertEqual(input.sent, index + 1)
            XCTAssertEqual(input.retries, 1)
            XCTAssertEqual(input.next(values: before, pin: pin, focus: .field(index), now: 0.710), .wait)
            XCTAssertEqual(input.next(values: before, pin: pin, focus: .field(index), now: 0.810), .wait)
            let expected: InputProgress.Action = index == 5 ? .awaitConnection : .send(index + 1)
            XCTAssertEqual(input.next(values: fields(index + 1), pin: pin, focus: .field(min(5, index + 1)), now: 0.820), expected)
            if index < 5 {
                input.didPost(at: 0.820)
                for time in [1.2, 1.3] {
                    XCTAssertEqual(input.next(values: fields(index + 1), pin: pin, focus: .field(index + 1), now: time), .wait)
                }
            }
        }
    }

    func testOneLateSnapshotAndOneUnreadableFrameAreNotProofOfLoss() {
        var input = afterSending(3)
        XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: 0.380), .wait)
        XCTAssertEqual(input.next(values: nil, pin: pin, focus: .field(2), now: 0.390), .wait)
        XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: 0.480), .wait)
        XCTAssertEqual(input.next(values: fields(3), pin: pin, focus: .field(3), now: 0.490), .send(3))
        XCTAssertEqual(input.retries, 0)
    }

    func testSixthKeyWaitsForReadbackAndNeverResubmitsAClearedForm() {
        var input = afterSending(6)
        XCTAssertEqual(input.next(values: fields(5), pin: pin, focus: .field(5), now: 0.015), .wait)
        XCTAssertEqual(input.next(values: fields(6), pin: pin, focus: .unavailable, now: 0.045), .awaitConnection)
        XCTAssertEqual(input.acknowledged, 6)
        XCTAssertEqual(input.next(values: fields(0), pin: pin, focus: .field(0), now: 0.400), .awaitConnection)

        var cleared = afterSending(6)
        XCTAssertEqual(cleared.next(values: fields(0), pin: pin, focus: .field(0), now: 0.010), .awaitConnection)
        XCTAssertNil(cleared.reserveFastRead(at: 0.011))
        XCTAssertEqual(cleared.acknowledged, 5)
        XCTAssertEqual(cleared.next(values: fields(5), pin: pin, focus: .field(5), now: 0.450), .awaitConnection)
    }

    func testAnyInitialContentOrWrongStartingPositionPreventsTyping() {
        for count in 0...6 {
            for focus in 0..<6 where count > 0 || focus > 0 {
                var input = InputProgress()
                XCTAssertEqual(input.next(values: fields(count), pin: pin, focus: .field(focus), now: 0),
                               .stop("unexpected_input_or_focus"))
            }
        }
    }

    func testLateOriginalDuringRevalidationCancelsProposedRetry() {
        for index in 0..<6 {
            var input = afterSending(index + 1)
            XCTAssertEqual(input.next(values: fields(index), pin: pin, focus: .field(index), now: 0.310), .wait)
            XCTAssertEqual(input.next(values: fields(index), pin: pin, focus: .field(index), now: 0.390), .retry(index))
            let expected: InputProgress.Action = index == 5 ? .awaitConnection : .send(index + 1)
            let latest = input.next(values: fields(index + 1), pin: pin, focus: .field(min(5, index + 1)), now: 0.410)
            XCTAssertEqual(latest, expected)
            XCTAssertEqual(input.retries, 0)
        }
    }

    func testFinalReadCanVetoAReplayWithoutLosingTheLateOriginal() {
        var input = afterSending(3)
        XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: 0.310), .wait)
        XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: 0.390), .retry(2))
        XCTAssertFalse(input.canPost(index: 2, focus: .field(2), value: "1", now: 0.400))
        XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: 0.410), .wait)
        XCTAssertEqual(input.next(values: fields(3), pin: pin, focus: .field(3), now: 0.420), .send(3))
        XCTAssertTrue(input.canPost(index: 3, focus: .field(3), value: "", now: 0.430))
        XCTAssertFalse(input.canPost(index: 3, focus: .field(3), value: nil, now: 0.430))
        XCTAssertFalse(input.canPost(index: 3, focus: .field(4), value: "", now: 0.430))
        XCTAssertEqual(input.retries, 0)
    }

    func testFinalCheckDoesNotPostAfterTheReplayWindowExpires() {
        var input = afterSending(4)
        XCTAssertFalse(input.canPost(index: 3, focus: .field(3), value: "", now: 0.2))
        XCTAssertEqual(input.next(values: fields(3), pin: pin, focus: .field(3), now: 0.310), .wait)
        XCTAssertEqual(input.next(values: fields(3), pin: pin, focus: .field(3), now: 0.390), .retry(3))
        XCTAssertFalse(input.canPost(index: 3, focus: .field(3), value: "", now: 0.751))
        XCTAssertEqual(input.next(values: fields(3), pin: pin, focus: .field(3), now: 0.760),
                       .stop("input_progress_timeout"))
        XCTAssertEqual(input.retries, 0)
    }

    func testUncertainOrAdvancingFocusCannotArmAReplay() {
        for focus in [InputProgress.Focus.unavailable, .field(3)] {
            var input = afterSending(3)
            XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: focus, now: 0.01), .wait)
            for time in [0.310, 0.420] {
                XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: time), .wait)
            }
            XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(2), now: 0.760), .stop("input_progress_timeout"))
        }
    }

    func testInterferenceRejectsWrongPrefixHolesOutOfOrderAndFocusOutsideTheForm() {
        let malformed = [fields(0), fields(1), fields(4), ["0", "", "1", "", "", ""],
                         ["0", "0", "8", "", "", ""], ["0", "0", "11", "", "", ""], []]
        for values in malformed {
            var input = afterSending(3)
            XCTAssertEqual(input.next(values: values, pin: pin, focus: .field(2), now: 0.010),
                           .stop("unexpected_input_or_focus"))
        }
        for focus in [InputProgress.Focus.elsewhere, .field(0), .field(4)] {
            var input = afterSending(3)
            XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: focus, now: 0.010),
                           .stop("unexpected_input_or_focus"))
        }
    }

    func testProgressNeverMovesBackwards() {
        var input = afterSending(2)
        XCTAssertEqual(input.next(values: fields(2), pin: pin, focus: .field(1), now: 0.01), .wait)
        XCTAssertEqual(input.next(values: fields(1), pin: pin, focus: .field(1), now: 0.31),
                       .stop("unexpected_input_or_focus"))
        XCTAssertEqual(input.acknowledged, 2)
    }

    func testEveryOrderingOfFirstFiveTransitionsWithZeroOrOneLostEvent() {
        // Five transitions, each synchronous, value-first or focus-first.
        // Combine their 3^5 orders with all six loss positions and the no-loss case.
        for scenario in 0..<243 {
            for lost in -1..<6 {
                var order = scenario
                var input = InputProgress()
                var time = 0.0
                for index in 0..<6 {
                    let before = fields(index)
                    XCTAssertEqual(input.next(values: before, pin: pin, focus: .field(index), now: time), .send(index))
                    XCTAssertTrue(input.canPost(index: index, focus: .field(index), value: before[index], now: time))
                    input.didPost(at: time)
                    if index == lost {
                        time += 0.310
                        XCTAssertEqual(input.next(values: before, pin: pin, focus: .field(index), now: time), .wait)
                        time += 0.080
                        XCTAssertEqual(input.next(values: before, pin: pin, focus: .field(index), now: time), .retry(index))
                        XCTAssertTrue(input.canPost(index: index, focus: .field(index), value: before[index], now: time))
                        input.didPost(at: time)
                    }
                    time += 0.010
                    if index < 5, order % 3 != 0 {
                        let valueFirst = order % 3 == 1
                        let frame = valueFirst ? fields(index + 1) : before
                        let focus = InputProgress.Focus.field(valueFirst ? index : index + 1)
                        XCTAssertEqual(input.next(values: frame, pin: pin, focus: focus, now: time), .wait)
                    }
                    time += 0.010
                    order /= 3
                }
                XCTAssertEqual(input.next(values: fields(6), pin: pin, focus: .unavailable, now: time), .awaitConnection)
                XCTAssertEqual(input.sent, 6)
                XCTAssertEqual(input.acknowledged, 6)
                XCTAssertEqual(input.retries, lost < 0 ? 0 : 1)
            }
        }
    }
}
