import Foundation

// 1) Port conflict: the sidecar may already own 6455.
let engine = CaptureEngine()
let first = WebUIServer(engine: engine, port: 6455)
first.start()
Thread.sleep(forTimeInterval: 0.5)
guard case .running = first.state else { print("FAIL: first server did not start: \(first.state)"); exit(1) }
print("first server:", first.state)

let second = WebUIServer(engine: engine, port: 6455)
second.start()
Thread.sleep(forTimeInterval: 0.5)
switch second.state {
case .failed(let message): print("second server correctly refused:", message)
default: print("FAIL: second server should not have started, got \(second.state)"); exit(1)
}
second.stop()

// 2) Load: 20 universes at 40 fps, the church's worst case.
print("\n--- load: 20 universes x 40 fps for 5 s ---")
var seq: UInt8 = 0
let start = monotonicNow()
var sent = 0
while monotonicNow() - start < 5 {
    seq = seq == 255 ? 1 : seq + 1
    for universe in 0..<20 {
        let packet = TestPacketSender.artDmx(universe: universe, sequence: seq,
                                             phase: Double(universe) + Double(seq) * 0.05)
        engine.ingest(packet, from: "10.0.0.23")
        sent += 1
    }
    Thread.sleep(forTimeInterval: 1.0 / 40.0)
}
let elapsed = monotonicNow() - start
let snap = engine.snapshot()
print("ingested \(sent) packets in \(String(format: "%.1f", elapsed))s "
      + "(\(Int(Double(sent)/elapsed)) pkt/s), universes=\(snap.universes.count)")

// How long does one full snapshot + JSON encode of all 20 universes take?
var encodeTotal = 0.0
for _ in 0..<20 {
    let t0 = monotonicNow()
    let s = engine.snapshot()
    var bytes = 0
    for u in s.universes {
        var channels = "["
        for (i, v) in u.values.enumerated() { if i > 0 { channels += "," }; channels += String(v) }
        channels += "]"
        bytes += channels.utf8.count
    }
    encodeTotal += monotonicNow() - t0
    if bytes == 0 { print("FAIL: encoded nothing"); exit(1) }
}
let perFrame = encodeTotal / 20
print(String(format: "snapshot+encode of 20 universes: %.2f ms per frame", perFrame * 1000))
print(String(format: "at 20 fps that is %.1f%% of one core", perFrame * 20 * 100))

first.stop()
if snap.universes.count != 20 { print("FAIL: expected 20 universes"); exit(1) }
if perFrame * 20 > 0.5 { print("FAIL: encoding would use more than half a core"); exit(1) }
print("\nWEB OK")
