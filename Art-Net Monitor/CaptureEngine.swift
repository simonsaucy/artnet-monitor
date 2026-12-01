//
//  CaptureEngine.swift
//  Art-Net Monitor
//
//  The shared, lock-protected state that capture threads write into and the
//  main actor reads snapshots out of. Nothing in here touches SwiftUI, and
//  nothing publishes per packet.
//

import Foundation

// MARK: - Snapshot types (immutable, Sendable, safe to hand to the main actor)

nonisolated struct ChannelChange: Sendable, Equatable {
    var channel: Int   // 1-based
    var from: Int
    var to: Int
}

nonisolated struct UniverseSnapshot: Identifiable, Sendable, Equatable {
    var id: String            // "sourceIP|universe"
    var sourceIP: String
    var universe: Int
    var net: Int
    var subnet: Int
    var uni: Int
    var sequence: Int
    var length: Int
    var packets: Int
    /// Frames the sequence numbers say never arrived. Art-Net numbers ArtDmx
    /// 1...255 per universe, so a jump means the network lost something
    /// between the sender and this Mac.
    var missedFrames: Int
    /// Repeats or out-of-order arrivals, counted separately: UDP is allowed to
    /// reorder, and that is not the same fault as a dropped frame.
    var repeatedFrames: Int
    /// True when the sender puts 0 in the sequence field, which Art-Net defines
    /// as "sequencing disabled" — then gaps cannot be detected at all.
    var sequencingDisabled: Bool
    /// A gap in the last couple of seconds, for a transient warning in the UI.
    var recentGap: Bool
    var values: [UInt8]       // always 512
    var activeCount: Int
    var lastChange: ChannelChange?
    /// Monotonic timestamp (seconds) of the last change per channel, for the
    /// "just changed" outline in the text view.
    var changedAt: [Double]

    var triple: String { "\(net).\(subnet).\(uni)" }
}

/// A non-DMX opcode seen from a source, already 2-second throttled. The web UI
/// server drains these and relays them to the drawer as {type:"other"}.
nonisolated struct OtherOpcodeEvent: Sendable, Equatable {
    var op: String
    var from: String
}

nonisolated struct MonitorStats: Sendable, Equatable {
    var packetsPerSecond: Int = 0
    var universeCount: Int = 0
    var totalPackets: Int = 0
    var dmxPackets: Int = 0
    /// Summed across live universes, so it falls away when a universe is dropped.
    var missedFrames: Int = 0
}

nonisolated struct EngineSnapshot: Sendable {
    var universes: [UniverseSnapshot] = []
    var totalPackets: Int = 0
    var dmxPackets: Int = 0
    var logVersion: Int = 0
    var log: [String] = []
}

nonisolated func monotonicNow() -> Double { ProcessInfo.processInfo.systemUptime }

// MARK: - Engine

nonisolated final class CaptureEngine: @unchecked Sendable {

    /// Universes silent for this long are dropped, like the Node sidecar.
    static let silenceTimeout: Double = 10
    /// Non-DMX opcodes are logged at most once per source per this interval.
    static let otherLogThrottle: Double = 2
    static let maxLogLines = 80

    private final class UniverseState {
        let sourceIP: String
        let universe: Int
        let net: Int
        let subnet: Int
        let uni: Int
        var values = [UInt8](repeating: 0, count: 512)
        var changedAt = [Double](repeating: 0, count: 512)
        var sequence = 0
        var length = 0
        var packets = 0
        var lastSequence = 0          // 0 = nothing seen yet
        var missedFrames = 0
        var repeatedFrames = 0
        var sequencingDisabled = false
        var lastGapTime: Double = 0
        var activeCount = 0
        var lastChange: ChannelChange?
        var lastSeen: Double = 0
        var dirty = true

        init(sourceIP: String, universe: Int, net: Int, subnet: Int, uni: Int) {
            self.sourceIP = sourceIP
            self.universe = universe
            self.net = net
            self.subnet = subnet
            self.uni = uni
        }
    }

    private let lock = NSLock()
    private var universes: [String: UniverseState] = [:]
    private var totalPackets = 0
    private var dmxPackets = 0
    private var otherSeen: [String: Double] = [:]
    private var logLines: [String] = []
    private var logVersion = 0
    private var pendingOther: [OtherOpcodeEvent] = []
    /// Ceiling so the queue can't grow without bound when nothing drains it.
    private static let maxPendingOther = 200

    private let logFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: Writing (capture threads)

    func log(_ text: String) {
        let stamp = logFormatter.string(from: Date())
        lock.lock()
        logLines.insert("\(stamp)  \(text)", at: 0)
        if logLines.count > Self.maxLogLines { logLines.removeLast() }
        logVersion += 1
        lock.unlock()
    }

    /// Feed one captured datagram payload. `bytes` may be a whole IP frame;
    /// we find the Art-Net header inside it.
    func ingest(_ bytes: [UInt8], from sourceIP: String) {
        guard let offset = ArtNetDecoder.headerIndex(in: bytes) else { return }
        guard let packet = ArtNetDecoder.decode(bytes, at: offset) else { return }
        let now = monotonicNow()

        switch packet {
        case .dmx(let dmx):
            lock.lock()
            totalPackets += 1
            dmxPackets += 1
            let key = "\(sourceIP)|\(dmx.universe)"
            let state: UniverseState
            if let existing = universes[key] {
                state = existing
            } else {
                state = UniverseState(sourceIP: sourceIP,
                                      universe: dmx.universe,
                                      net: dmx.net,
                                      subnet: dmx.subnet,
                                      uni: dmx.uni)
                universes[key] = state
                let stamp = logFormatter.string(from: Date())
                logLines.insert("\(stamp)  new universe \(dmx.universe) "
                                + "(net \(dmx.net) / sub \(dmx.subnet) / uni \(dmx.uni)) "
                                + "from \(sourceIP)", at: 0)
                if logLines.count > Self.maxLogLines { logLines.removeLast() }
                logVersion += 1
            }

            var active = 0
            var change: ChannelChange?
            for i in 0..<512 {
                let value: UInt8 = i < dmx.length ? bytes[dmx.dataOffset + i] : 0
                if value > 0 { active += 1 }
                if state.values[i] != value {
                    change = ChannelChange(channel: i + 1,
                                           from: Int(state.values[i]),
                                           to: Int(value))
                    state.values[i] = value
                    state.changedAt[i] = now
                }
            }
            if let change { state.lastChange = change }
            state.activeCount = active
            Self.accountForSequence(dmx.sequence, state: state, now: now)
            state.sequence = dmx.sequence
            state.length = dmx.length
            state.packets += 1
            state.lastSeen = now
            state.dirty = true
            lock.unlock()

        case .other(_, let name):
            lock.lock()
            totalPackets += 1
            let key = "\(name)|\(sourceIP)"
            let last = otherSeen[key] ?? -.greatestFiniteMagnitude
            let shouldLog = now - last > Self.otherLogThrottle
            if shouldLog {
                otherSeen[key] = now
                let stamp = logFormatter.string(from: Date())
                logLines.insert("\(stamp)  \(name)  from \(sourceIP)", at: 0)
                if logLines.count > Self.maxLogLines { logLines.removeLast() }
                logVersion += 1
                pendingOther.append(OtherOpcodeEvent(op: name, from: sourceIP))
                if pendingOther.count > Self.maxPendingOther { pendingOther.removeFirst() }
            }
            lock.unlock()
        }
    }

    // MARK: Reading (main actor)

    func snapshot() -> EngineSnapshot {
        let now = monotonicNow()
        lock.lock()
        defer { lock.unlock() }
        var out = EngineSnapshot()
        out.totalPackets = totalPackets
        out.dmxPackets = dmxPackets
        out.logVersion = logVersion
        out.log = logLines
        // Sorted by source, then universe: with twenty-odd universes on screen,
        // discovery order makes a given card impossible to find, and a
        // dictionary's own order is not stable between snapshots.
        out.universes.reserveCapacity(universes.count)
        for (key, u) in universes.sorted(by: { Self.isOrderedBefore($0.value, $1.value) }) {
            out.universes.append(UniverseSnapshot(id: key,
                                                  sourceIP: u.sourceIP,
                                                  universe: u.universe,
                                                  net: u.net,
                                                  subnet: u.subnet,
                                                  uni: u.uni,
                                                  sequence: u.sequence,
                                                  length: u.length,
                                                  packets: u.packets,
                                                  missedFrames: u.missedFrames,
                                                  repeatedFrames: u.repeatedFrames,
                                                  sequencingDisabled: u.sequencingDisabled,
                                                  recentGap: u.lastGapTime > 0
                                                      && now - u.lastGapTime < Self.gapWarningWindow,
                                                  values: u.values,
                                                  activeCount: u.activeCount,
                                                  lastChange: u.lastChange,
                                                  changedAt: u.changedAt))
        }
        return out
    }

    /// How long a gap keeps the warning lit.
    static let gapWarningWindow: Double = 2

    /// Art-Net sequence numbers run 1...255 and wrap; 0 means the sender has
    /// sequencing switched off. Compare each frame against the one we expect and
    /// put the difference down as either lost frames or a repeat/reorder.
    private static func accountForSequence(_ sequence: Int,
                                           state: UniverseState,
                                           now: Double) {
        guard sequence != 0 else {
            state.sequencingDisabled = true
            return
        }
        state.sequencingDisabled = false
        guard state.lastSequence != 0 else {            // first frame, nothing to compare
            state.lastSequence = sequence
            return
        }

        let expected = state.lastSequence >= 255 ? 1 : state.lastSequence + 1
        guard sequence != expected else {
            state.lastSequence = sequence
            return
        }

        // Distance forward through the 1...255 ring.
        let distance = (sequence - expected + 255) % 255
        if distance < 128 {
            state.missedFrames += distance
            state.lastGapTime = now
            state.lastSequence = sequence
        } else {
            // A long way "forward" is really a step backwards: a repeat, or a
            // datagram that overtook its neighbour. Deliberately do NOT move
            // lastSequence backwards — doing so makes the next in-order frame
            // look like a fresh gap and double-counts every reorder.
            state.repeatedFrames += 1
        }
    }

    /// Source address first (numerically, so .9 sorts before .23), then universe.
    private static func isOrderedBefore(_ a: UniverseState, _ b: UniverseState) -> Bool {
        if a.sourceIP != b.sourceIP {
            return addressKey(a.sourceIP) < addressKey(b.sourceIP)
        }
        return a.universe < b.universe
    }

    /// "10.0.0.23" -> 0x0A000017, so addresses sort the way people read them.
    /// Anything that isn't dotted-quad IPv4 sorts last, by text.
    private static func addressKey(_ address: String) -> (UInt32, String) {
        let parts = address.split(separator: ".")
        guard parts.count == 4 else { return (UInt32.max, address) }
        var key: UInt32 = 0
        for part in parts {
            guard let octet = UInt32(part), octet < 256 else { return (UInt32.max, address) }
            key = key << 8 | octet
        }
        return (key, "")
    }

    /// Take the non-DMX opcode events seen since the last call. Only the web UI
    /// server drains these.
    func drainOtherEvents() -> [OtherOpcodeEvent] {
        lock.lock(); defer { lock.unlock() }
        let out = pendingOther
        pendingOther.removeAll(keepingCapacity: true)
        return out
    }

    /// Drop universes that have gone quiet. Call about once a second.
    func reapSilent() {
        let now = monotonicNow()
        lock.lock()
        var dropped: [UniverseState] = []
        for (key, u) in universes where now - u.lastSeen > Self.silenceTimeout {
            dropped.append(u)
            universes.removeValue(forKey: key)
        }
        dropped.sort { Self.isOrderedBefore($0, $1) }
        if !dropped.isEmpty {
            let stamp = logFormatter.string(from: Date())
            for u in dropped {
                logLines.insert("\(stamp)  universe \(u.universe) from \(u.sourceIP) went silent",
                                at: 0)
            }
            while logLines.count > Self.maxLogLines { logLines.removeLast() }
            logVersion += 1
        }
        lock.unlock()
    }

    /// Clear everything but the log, for a fresh capture run.
    func resetCounters() {
        lock.lock()
        universes.removeAll()
        otherSeen.removeAll()
        pendingOther.removeAll()
        totalPackets = 0
        dmxPackets = 0
        lock.unlock()
    }
}
