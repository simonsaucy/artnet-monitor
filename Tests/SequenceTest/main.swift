import Foundation

// Sequence-gap accounting. Art-Net numbers ArtDmx 1...255 per universe and
// wraps; 0 means the sender has sequencing switched off.
func feed(_ engine: CaptureEngine, universe: Int, sequences: [UInt8], from: String = "10.0.0.5") {
    for sequence in sequences {
        engine.ingest(TestPacketSender.artDmx(universe: universe, sequence: sequence, phase: 0.1),
                      from: from)
    }
}

func only(_ engine: CaptureEngine) -> UniverseSnapshot {
    let universes = engine.snapshot().universes
    precondition(universes.count == 1, "expected exactly one universe, got \(universes.count)")
    return universes[0]
}

var failures: [String] = []

// Top-level code in main.swift is main-actor isolated, so the helper must be too.
@MainActor
func check(_ what: String, _ got: Int, _ want: Int) {
    if got != want { failures.append("\(what): got \(got), want \(want)") }
}

// 1. A clean run loses nothing.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: Array(1...20))
    let u = only(engine)
    check("clean run missed", u.missedFrames, 0)
    check("clean run repeated", u.repeatedFrames, 0)
    if u.sequencingDisabled { failures.append("clean run should not report sequencing disabled") }
}

// 2. One dropped frame.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [1, 2, 4, 5])       // 3 never arrived
    check("single drop", only(engine).missedFrames, 1)
}

// 3. A burst: 10 frames lost in one hole.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [1, 2, 13, 14])      // 3...12 lost
    check("burst of 10", only(engine).missedFrames, 10)
}

// 4. Wrap-around 255 -> 1 is not a gap.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [253, 254, 255, 1, 2])
    check("wrap with no loss", only(engine).missedFrames, 0)
}

// 5. Loss across the wrap: 255 then 2 means 1 was lost.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [254, 255, 2])
    check("loss across the wrap", only(engine).missedFrames, 1)
}

// 6. A duplicate is a repeat, not a loss.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [1, 2, 2, 3])
    let u = only(engine)
    check("duplicate counted as repeat", u.repeatedFrames, 1)
    check("duplicate not counted as loss", u.missedFrames, 0)
}

// 7. Reordering (UDP is allowed to) is a repeat, not a loss.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [1, 2, 3, 2, 4])
    let u = only(engine)
    if u.repeatedFrames == 0 { failures.append("reorder should count as a repeat") }
    check("reorder not counted as loss", u.missedFrames, 0)
}

// 8. Sequence 0 means the sender disabled sequencing: report that, count nothing.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [0, 0, 0, 0])
    let u = only(engine)
    if !u.sequencingDisabled { failures.append("sequence 0 should report sequencing disabled") }
    check("sequencing off, no loss counted", u.missedFrames, 0)
}

// 9. Counts are per universe, not shared.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [1, 5])              // 3 lost
    feed(engine, universe: 2, sequences: Array(1...4))        // clean
    let universes = engine.snapshot().universes
    guard universes.count == 2 else {
        failures.append("expected 2 universes, got \(universes.count)")
        print("FAILURES:"); for f in failures { print(" - \(f)") }; exit(1)
    }
    check("universe 1 missed", universes[0].missedFrames, 3)
    check("universe 2 missed", universes[1].missedFrames, 0)
}

// 10. Same universe from two sources is tracked separately.
do {
    let engine = CaptureEngine()
    feed(engine, universe: 1, sequences: [1, 9], from: "10.0.0.5")    // 7 lost
    feed(engine, universe: 1, sequences: [1, 2], from: "10.0.0.23")   // clean
    let universes = engine.snapshot().universes
    check("source count", universes.count, 2)
    if universes.count == 2 {
        check("10.0.0.5 missed", universes[0].missedFrames, 7)
        check("10.0.0.23 missed", universes[1].missedFrames, 0)
    }
}

if failures.isEmpty { print("SEQUENCE OK") }
else { print("FAILURES:"); for f in failures { print(" - \(f)") }; exit(1) }
