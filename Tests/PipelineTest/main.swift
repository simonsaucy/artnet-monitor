import Foundation

// Exercise the REAL capture pipeline: mkfifo, O_RDWR open, poll loop, line
// buffering, hex parsing, Art-Net offset search, engine ingest and the PID
// watchdog — everything except the AppleScript elevation, which needs root.
let dumpFile = CommandLine.arguments[1]

let engine = CaptureEngine()
let capture = PktapCapture(engine: engine)

// Unprivileged stand-in for "tcpdump > FIFO": stream the real tcpdump text in
// slowly, in small chunks, so the reader has to cope with split lines.
capture.launch = { fifoPath in
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", """
        exec 3> '\(fifoPath)'
        while IFS= read -r line; do
          printf '%s\\n' "$line" >&3
          sleep 0.004
        done < '\(dumpFile)'
        exec 3>&-
        """]
    do { try process.run() } catch { return .failed("could not start writer: \(error)") }
    return .started(process.processIdentifier)
}

capture.start()
guard case .starting = capture.state else {
    print("FAIL: unexpected initial state \(capture.state)"); exit(1)
}
// Let it run; the writer exits on its own and the watchdog should notice.
Thread.sleep(forTimeInterval: 6)

let snap = engine.snapshot()
capture.stop()

print("--- pipeline snapshot ---")
print("total=\(snap.totalPackets) dmx=\(snap.dmxPackets) universes=\(snap.universes.count)")
for u in snap.universes {
    print("  universe \(u.universe) [\(u.triple)] from \(u.sourceIP) seq=\(u.sequence) len=\(u.length) active=\(u.activeCount)")
}
print("--- log ---")
for line in snap.log.reversed() { print("  \(line)") }

var failures: [String] = []
// The pcap holds: universe 21 broadcast from 10.0.0.5, an ArtPoll from the same,
// and universes 0-4 unicast from 10.0.0.23 to each pixel processor.
if snap.dmxPackets != 6 { failures.append("expected 6 ArtDmx, got \(snap.dmxPackets)") }
if snap.totalPackets != 7 { failures.append("expected 7 total (6 dmx + 1 poll), got \(snap.totalPackets)") }
if snap.universes.count != 6 { failures.append("expected 6 universes, got \(snap.universes.count)") }

if let u21 = snap.universes.first(where: { $0.universe == 21 }) {
    if u21.sourceIP != "10.0.0.5" { failures.append("universe 21 source \(u21.sourceIP) != 10.0.0.5") }
    if u21.triple != "0.1.5" { failures.append("universe 21 triple \(u21.triple) != 0.1.5") }
    if u21.sequence != 7 { failures.append("universe 21 seq \(u21.sequence) != 7") }
    if u21.length != 512 { failures.append("universe 21 len \(u21.length) != 512") }
    if u21.activeCount == 0 { failures.append("universe 21 has no active channels") }
} else { failures.append("universe 21 missing") }

// Resolume's outgoing unicast — the traffic Listen mode can never see.
for n in 0...4 {
    guard let u = snap.universes.first(where: { $0.universe == n }) else {
        failures.append("universe \(n) (pixel output) missing"); continue
    }
    if u.sourceIP != "10.0.0.23" { failures.append("universe \(n) source \(u.sourceIP) != 10.0.0.23") }
    if u.sequence != 11 + n { failures.append("universe \(n) seq \(u.sequence) != \(11+n)") }
}
// Cards must come out sorted by source then universe. Note 10.0.0.5 has to sort
// BEFORE 10.0.0.23 — a plain string sort gets that backwards.
let actualOrder = snap.universes.map { "\($0.sourceIP)|\($0.universe)" }
let wantOrder = ["10.0.0.5|21",
                 "10.0.0.23|0", "10.0.0.23|1", "10.0.0.23|2", "10.0.0.23|3", "10.0.0.23|4"]
if actualOrder != wantOrder {
    failures.append("order was \(actualOrder), want \(wantOrder)")
}

if !snap.log.contains(where: { $0.contains("ArtPoll") }) { failures.append("ArtPoll not logged") }
if !snap.log.contains(where: { $0.contains("exited") }) {
    failures.append("PID watchdog never noticed the writer exiting")
}

if failures.isEmpty { print("\nPIPELINE OK") }
else { print("\nFAILURES:"); for f in failures { print(" - \(f)") }; exit(1) }
