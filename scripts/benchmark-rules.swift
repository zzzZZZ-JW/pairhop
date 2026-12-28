// Compile with Rules.swift using swiftc -O. No accessibility or browser access.
import Foundation

@main
struct RulesBenchmark {
    static func main() {
        let pin = "012345"
        let frames = (0...6).map { count in
            pin.enumerated().map { index, digit in index < count ? String(digit) : "" }
        }
        var checksum = 0
        for _ in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 0..<200_000 {
                let n = i % 7
                if PairingRules.isExpectedProgress(values: frames[n], pin: pin, entered: n) { checksum += 1 }
                if PairingRules.isExpectedProgress(values: frames[n], pin: pin, entered: (n + 1) % 7) { checksum += 1 }
                if PairingRules.pin(from: i % 2 == 0 ? "012 345" : "0 1 2 3 4 5") != nil { checksum += 1 }
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            print("synthetic 200k pairs + parse (ms):", Double(elapsed) / 1_000_000)
        }
        precondition(checksum == 2_000_000)
    }
}
