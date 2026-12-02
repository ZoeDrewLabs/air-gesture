@testable import AirGestureKit
import XCTest
import Foundation
import CoreGraphics
import Synchronization

/// 50 mil sessões simuladas (150–400 quadros cada) contra o núcleo headless. Nenhum evento sai para o sistema: os
/// eventos ficam na memória do simulador. `AIRGESTURES_SCALE=0.1` roda 10% (ajuste rápido); `AIRGESTURES_CONFIG=120`
/// usa a configuração da câmera de 120 fps.
final class AirGesturesStressTests: XCTestCase {

    static func config() -> AirGestureConfig {
        ProcessInfo.processInfo.environment["AIRGESTURES_CONFIG"] == "120" ? .camera120 : .camera30
    }

    static func run(profile: Profile, sessions n: Int, config: AirGestureConfig) -> Metrics {
        let chunks = 64
        let out = Mutex<Metrics>(Metrics())
        DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
            var local = Metrics()
            var i = chunk
            while i < n {
                let seed = UInt64(profile.rawValue) << 32 | UInt64(i)
                let s = SimSession(profile: profile, seed: seed, config: config)
                s.runScript()
                local.merge(s.m)
                i += chunks
            }
            let done = local
            out.withLock { $0.merge(done) }
        }
        return out.withLock { $0 }
    }

    func testFiftyThousandSessions() {
        let scale = Double(ProcessInfo.processInfo.environment["AIRGESTURES_SCALE"] ?? "1") ?? 1
        let cfg = Self.config()
        var all = Metrics()
        var rows: [(Profile, Metrics)] = []
        let t0 = Date()
        let only = ProcessInfo.processInfo.environment["AIRGESTURES_PROFILE"].flatMap { Int($0) }
        for p in Profile.allCases where only == nil || only == p.rawValue {
            let n = max(50, Int(Double(p.sessions) * scale))
            let m = Self.run(profile: p, sessions: n, config: cfg)
            rows.append((p, m))
            all.merge(m)
        }
        let elapsed = Date().timeIntervalSince(t0)
        var report = "\n=== AIR GESTURES · \(all.sessions) sessões · \(all.frames) quadros · \(String(format: "%.1f", elapsed)) s ===\n"
        func line(_ name: String, _ m: Metrics) -> String {
            String(format: "%@ | sess %6d | quadros %3d–%3d (méd %3.0f) | tremor parado %.3f px RMS (p99 sessão %.3f) | clique: %5.2f%% < 1,5 px (p99,5 %.2f px), acerto alvo %6.2f%%, registrados %6.2f%%, viraram arrasto %d | fantasmas %d | composto: acerto %6.2f%% (%d/%d), falso %.3f%% das sessões (%d) | arrasto %6.2f%% salto soltura p99 %.2f px | alcance falho %.2f%% (méd %.2f s) | reentrada salto p99 %.1f px, antes do portão %d | latência méd %.4f ms máx %.3f ms | truncadas %d | fora de ordem %d",
                   name.padding(toLength: 28, withPad: " ", startingAt: 0), m.sessions, m.minFrames, m.maxFrames,
                   Double(m.frames) / Double(max(m.sessions, 1)), m.jitterRMS, Metrics.pct(m.jitterSession, 0.99),
                   m.clickDriftOK * 100, Metrics.pct(m.clickDrift, 0.995),
                   m.clickTargets > 0 ? Double(m.clickHits) / Double(m.clickTargets) * 100 : 100,
                   m.clicksIntended > 0 ? Double(m.clicksRegistered) / Double(m.clicksIntended) * 100 : 100, m.clicksBecameDrag,
                   m.phantomDowns, m.compoundAccuracy * 100, m.compoundHit, m.compoundIntended, m.compoundFPRate * 100,
                   m.compoundFalseFires,
                   m.dragsIntended > 0 ? Double(m.dragsCompleted) / Double(m.dragsIntended) * 100 : 100,
                   Metrics.pct(m.releaseJump, 0.99),
                   m.reachAttempts > 0 ? Double(m.reachFails) / Double(m.reachAttempts) * 100 : 0,
                   m.reachTime.isEmpty ? 0 : m.reachTime.reduce(0, +) / Double(m.reachTime.count),
                   Metrics.pct(m.reentryMaxJump, 0.99), m.reentryEarlyMoves,
                   m.meanStepMs, Double(m.maxStepNs) / 1e6, m.truncated, m.stale)
        }
        for (p, m) in rows { report += line(p.title, m) + "\n" }
        report += line("TOTAL", all) + "\n"
        report += String(format: "MÃO QUE TREME (tremor essencial): tremor parado %.3f px RMS, p90 sessão %.2f px, p99 sessão %.2f px (%d medidas)\n",
                         all.shakyRMS, Metrics.pct(all.shakySession, 0.90), Metrics.pct(all.shakySession, 0.99), all.shakySession.count)
        report += "fps vistos: \(all.fpsSeen.sorted())\n"
        for (_, m) in rows { report += m.notes.prefix(40).joined(separator: " · ") + "\n" }
        print(report)
        if let path = ProcessInfo.processInfo.environment["AIRGESTURES_REPORT"] {
            try? report.write(toFile: path, atomically: true, encoding: .utf8)
        }

        // Critérios de aprovação.
        XCTAssertGreaterThanOrEqual(all.minFrames, 150)
        XCTAssertLessThanOrEqual(all.maxFrames, 400)
        XCTAssertLessThan(all.jitterRMS, 0.8, "tremor residual parado")
        XCTAssertGreaterThanOrEqual(all.clickDriftOK, 0.995, "deriva de clique < 1,5 px")
        XCTAssertGreaterThanOrEqual(all.compoundAccuracy, 0.992, "acurácia do gesto composto")
        XCTAssertLessThan(all.compoundFPRate, 0.002, "falso positivo do gesto composto")
        XCTAssertLessThan(all.meanStepMs, 3.0, "latência média por quadro")
        XCTAssertEqual(all.phantomDowns, 0, "cliques fantasmas")
        XCTAssertEqual(all.reentryEarlyMoves, 0, "cursor antes do portão de presença")
    }
}

/// Rastro de UMA sessão (diagnóstico): AIRGESTURES_TRACE=perfil:semente
final class AirGesturesTraceTests: XCTestCase {
    func testTraceOneSession() throws {
        guard let spec = ProcessInfo.processInfo.environment["AIRGESTURES_TRACE"] else { throw XCTSkip("sem AIRGESTURES_TRACE") }
        let parts = spec.split(separator: ":")
        let p = Profile(rawValue: Int(parts[0]) ?? 0) ?? .social
        let i = UInt64(parts[1]) ?? 0
        let s = SimSession(profile: p, seed: UInt64(p.rawValue) << 32 | i, config: AirGesturesStressTests.config())
        var lines: [String] = []
        s.trace = { lines.append($0) }
        s.runScript()
        print(lines.joined(separator: "\n"))
        print("palm=\(s.hand.palm) user=\(s.user)")
        print("RESULT hit=\(s.m.compoundHit) intended=\(s.m.compoundIntended) notes=\(s.m.notes) frames=\(s.frames) trunc=\(s.truncated)")
    }
}
