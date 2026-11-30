import Foundation

// Listen mode end to end: UDPListener -> CaptureEngine -> snapshot.
// Note this binds UDP 6454, so quit the app before running it — macOS gives a
// unicast datagram on a shared port to exactly one socket, and whichever of the
// two is unlucky will see nothing.
let engine = CaptureEngine()
let listener = UDPListener(engine: engine)
listener.start()
guard case .running = listener.state else {
    print("FAIL: listener did not start: \(listener.state)")
    print("      (is the app running and holding UDP 6454?)")
    exit(1)
}

let sender = TestPacketSender()
for _ in 0..<5 {
    _ = sender.sendBurst()
    usleep(120_000)
}
usleep(400_000)

let snap = engine.snapshot()
listener.stop()

print("total=\(snap.totalPackets) dmx=\(snap.dmxPackets) universes=\(snap.universes.count)")
for u in snap.universes {
    print("  universe \(u.universe) [\(u.triple)] from \(u.sourceIP) "
          + "seq=\(u.sequence) active=\(u.activeCount)")
}

var failures: [String] = []
if snap.universes.count != 3 { failures.append("expected 3 universes, got \(snap.universes.count)") }
if snap.dmxPackets != 15 { failures.append("expected 15 ArtDmx, got \(snap.dmxPackets)") }
if snap.totalPackets != 20 { failures.append("expected 20 total, got \(snap.totalPackets)") }
if let u = snap.universes.first(where: { $0.universe == 21 }) {
    if u.triple != "0.1.5" { failures.append("universe 21 triple \(u.triple) != 0.1.5") }
    if u.length != 512 { failures.append("universe 21 len \(u.length) != 512") }
    if u.sourceIP != "127.0.0.1" { failures.append("universe 21 from \(u.sourceIP)") }
} else { failures.append("universe 21 missing") }
if snap.log.filter({ $0.contains("ArtPoll") }).count != 1 {
    failures.append("ArtPoll should be logged exactly once (2 s throttle)")
}

// Universe numbering, the thing that decides which Resolume input to look at.
for (universe, expected) in [(0, "0.0.0"), (1, "0.0.1"), (19, "0.1.3"),
                             (21, "0.1.5"), (256, "1.0.0"), (300, "1.2.12")] {
    let p = ArtDmxPacket(sequence: 0, subUni: universe & 0xFF,
                         net: (universe >> 8) & 0x7F, length: 512, dataOffset: 0)
    if p.triple != expected { failures.append("universe \(universe) -> \(p.triple), want \(expected)") }
}

if failures.isEmpty { print("\nLISTEN OK") }
else { print("\nFAILURES:"); for f in failures { print(" - \(f)") }; exit(1) }
