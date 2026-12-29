import Foundation
import RemoteProtocol

/// AIMD-style bitrate control driven by the client's UDP feedback (every ~500 ms):
/// back off hard when frames are lost or loss exceeds what FEC can fix, gently on moderate loss or
/// a growing RTT (queueing = we're filling a buffer somewhere), and creep back up after 2 s of calm.
struct BitrateController {
    let maxMbps: Double
    let minMbps: Double
    private(set) var currentMbps: Double
    private var baseRttMs = Double.infinity
    private var cleanSince: Date?
    /// Smoothed loss rate (EWMA) — a single 500 ms window is too noisy to act on.
    private var smoothedLoss = 0.0
    /// The phone measures RTT over the control channel. After "relay → direct" that channel still goes
    /// through the relay while the video doesn't, so its hiccups say little about the video's path.
    private let rttThroughRelay: Bool
    private var slowReports = 0
    /// Reports in a row (two a second) before a slow relay round trip counts as a full link.
    static let slowReportsNeeded = 4

    init(maxMbps: Double, minMbps: Double, rttThroughRelay: Bool = false) {
        self.maxMbps = maxMbps
        self.minMbps = minMbps
        self.rttThroughRelay = rttThroughRelay
        self.currentMbps = maxMbps
    }

    /// Returns the new bitrate if it changed meaningfully.
    ///
    /// Loss that FEC repairs is treated as link noise (common on Wi-Fi/cellular) rather than congestion,
    /// so it doesn't cost quality. Congestion shows up as unrepairable frames, heavy loss, or RTT growth.
    mutating func update(_ f: UDPFeedback, now: Date = Date()) -> Double? {
        if f.packetsExpected >= 20 {
            smoothedLoss = smoothedLoss * 0.7 + f.lossRate * 0.3
        }
        let loss = smoothedLoss
        let rtt = Double(f.rttMicros) / 1000
        if rtt > 0 { baseRttMs = min(baseRttMs, rtt) }
        var queueing = rtt > 0 && baseRttMs.isFinite && rtt > baseRttMs + (rttThroughRelay ? 150 : 40)
        if rttThroughRelay {
            // Both paths share the phone's own link, so a delay that is large and stays is still believed;
            // a passing one is not, nor any while no video is on its way.
            slowReports = queueing && f.packetsExpected > 0 ? slowReports + 1 : 0
            queueing = slowReports >= Self.slowReportsNeeded
            if queueing { slowReports = 0 }
        }

        var target = currentMbps
        if f.framesLost > 0 || loss > 0.10 {
            target *= 0.7
            cleanSince = nil
        } else if loss > 0.06 || queueing {
            target *= 0.88
            cleanSince = nil
        } else if loss < 0.03 {
            if let since = cleanSince {
                if now.timeIntervalSince(since) >= 2 {
                    target *= 1.08
                    cleanSince = now
                }
            } else {
                cleanSince = now
            }
        }
        target = min(maxMbps, max(minMbps, target))
        guard abs(target - currentMbps) / currentMbps > 0.03 else { return nil }
        currentMbps = target
        return target
    }
}

/// Bitrate control for TCP (the relay path, or the TCP fallback), where there's no loss feedback.
/// The Mac pings the phone over the same connection; a reply that waits behind queued video shows
/// up as RTT above the link's base, which means the link (often cellular) is slower than the encoder.
/// Step down before that becomes seconds of lag; creep back up after 3 s of calm. The app-side
/// socket backlog is a second, coarser signal.
struct TCPBitrateController {
    let maxMbps: Double
    let minMbps: Double
    private(set) var currentMbps: Double
    private var lastCheck = Date.distantPast
    private var calmSince: Date?
    private var baseRttMs = Double.infinity
    /// How long the latest ping waited behind queued data (its RTT above the link's base).
    private(set) var lagMs = 0.0

    mutating func observe(rttMs: Double?) {
        guard let r = rttMs, r > 0 else { return }
        baseRttMs = min(baseRttMs, r)
        lagMs = max(0, r - baseRttMs)
    }

    init(maxMbps: Double, minMbps: Double) {
        self.maxMbps = maxMbps
        self.minMbps = min(minMbps, maxMbps)
        self.currentMbps = maxMbps
    }

    /// Bytes that are about a quarter second at the current rate: more waiting than this is lag.
    var laggingBytes: Int { max(48 * 1024, Int(currentMbps * 1_000_000 / 8 / 4)) }

    /// Call with the socket backlog after each frame; returns a new bitrate when it should change.
    mutating func update(backlog: Int, now: Date = Date()) -> Double? {
        guard now.timeIntervalSince(lastCheck) >= 0.5 else { return nil }
        lastCheck = now
        let queued = lagMs
        var target = currentMbps
        if backlog > laggingBytes || queued > 200 {
            target *= 0.75
            calmSince = nil
        } else if queued > 80 {
            target *= 0.9
            calmSince = nil
        } else if backlog < 16 * 1024 && queued < 40 {
            if let since = calmSince {
                if now.timeIntervalSince(since) >= 3 {
                    target *= 1.12
                    calmSince = now
                }
            } else {
                calmSince = now
            }
        } else {
            calmSince = nil
        }
        target = min(maxMbps, max(minMbps, target))
        guard abs(target - currentMbps) / currentMbps > 0.03 else { return nil }
        currentMbps = target
        return target
    }
}
