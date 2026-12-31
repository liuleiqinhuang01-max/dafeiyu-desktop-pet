// swiftc -swift-version 5 -O Sources/Fingering.swift Tests/FingerTest.swift -o finger-test
@main
enum FingerTest {
    static func main() {
        let planner = Fingering()
        // Negative digits denote the left hand only in these assertions.
        func fingers(_ notes: [Int]) -> [Int] {
            planner.reset()
            return notes.map {
                let choice = planner.next($0)
                return choice.right ? choice.finger : -choice.finger
            }
        }

        let scale = [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65, 64, 62, 60]
        precondition(fingers(scale) == [1, 2, 3, 1, 2, 3, 4, 5, 4, 3, 2, 1, 3, 2, 1])
        precondition(fingers(scale.map { $0 - 12 }) ==
                     [-5, -4, -3, -2, -1, -3, -2, -1, -2, -3, -1, -2, -3, -4, -5])
        precondition(fingers(Array(60...72)) == [1, 3, 1, 3, 1, 2, 3, 1, 3, 1, 3, 1, 2])
        precondition(fingers([60, 64, 67, 72, 67, 64, 60]) == [1, 2, 3, 5, 3, 2, 1])
        precondition(fingers([48, 52, 55, 60, 55, 52, 48]) == [-5, -3, -2, -1, -2, -3, -5])
        precondition(fingers([60, 62, 62, 60, 62, 60]) == [1, 2, 2, 1, 2, 1])
        precondition(fingers([59, 60, 59, 61, 63, 64]).map { $0 > 0 } ==
                     [false, false, false, false, false, true])
        precondition(fingers([60, 59, 61, 58, 56, 55]).map { $0 > 0 } ==
                     [true, true, true, true, true, false])
        precondition(fingers([36, 84, 36, 84]) == [-5, 5, -5, 5])

        func check(_ previous: FingerChoice, _ current: FingerChoice, _ from: Int, _ to: Int) {
            precondition((1...5).contains(current.finger))
            if from == to { precondition(previous == current) }
            if to >= 64 { precondition(current.right) }
            if to < 56 { precondition(!current.right) }
            if (56...63).contains(to) && abs(to - from) < 7 {
                precondition(current.right == previous.right)
            }
            if previous.right == current.right && (1...7).contains(abs(to - from)) {
                precondition(previous.finger != current.finger)
            }
            if (1...2).contains(abs(to - from)) && [1, 3, 6, 8, 10].contains(to % 12) {
                precondition(current.finger != 1)
            }
        }

        let keys = 36...84
        var triples = 0
        for first in keys {
            for second in keys {
                for third in keys {
                    planner.reset()
                    let a = planner.next(first)
                    let b = planner.next(second)
                    let c = planner.next(third)
                    check(a, b, first, second)
                    check(b, c, second, third)
                    triples += 1
                }
            }
        }
        print("Fingering passed scales, arpeggios, trills, hand switches and \(triples) three-note inputs.")
    }
}
