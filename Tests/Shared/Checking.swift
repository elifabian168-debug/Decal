import Foundation

// Compiled into both test programs (Tests/SelfTest and Tests/SaverLoad).

/// How many checks have failed so far.
var failures = 0

/// Prints PASS or FAIL and what was checked, counting the failures.
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS" : "FAIL", what)
    if !ok { failures += 1 }
}

/// Lets the run loop work (timers, animations, events) for `seconds`.
func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
