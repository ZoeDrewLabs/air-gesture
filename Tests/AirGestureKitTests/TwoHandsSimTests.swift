@testable import AirGestureKit
import XCTest
import Foundation
import CoreGraphics
import Synchronization

// DUAS MÃOS na frente da câmera (02/12/2026, pedido dela: "sou destra, a principal é a direita; quando ela não estiver
// em vista, pode usar a esquerda — mas tem que fazer a diferença"). Pipeline igual ao do app: Vision devolve até 2 mãos
// (ordem qualquer, rótulo de lado que às vezes erra ou vem "desconhecido", mão que some num quadro) → `HandLock`
// escolhe → `HandSample.hand` → `AirGestureEngine`. Nada toca câmera nem cursor do sistema.
//
// Cenários:
//  1. direita controla; a esquerda atrapalha (cabelo, caneca, gesticular, e até PINÇAR) — 35%
//  2. direita sai da imagem; a esquerda assume e clica — 25%
//  3. esquerda controla; a direita volta (às vezes no meio de uma pinça da esquerda) — 25%
//  4. as duas perto / cruzando, com rótulo trocando — 15%

private struct Mover {
    var from: CGPoint, to: CGPoint, t0: Double, dur: Double
    func at(_ t: Double) -> CGPoint {
        let x = min(max((t - t0) / max(dur, 1e-6), 0), 1)
        let s = 10 * pow(x, 3) - 15 * pow(x, 4) + 6 * pow(x, 5)
        return CGPoint(x: from.x + (to.x - from.x) * s, y: from.y + (to.y - from.y) * s)
    }
}

private struct SimHand {
    var isRight: Bool
    var state: HandState
    var mover: Mover
    var visible = true
    /// Pinça: começa em `pinchAt`, fecha em 0,12 s, segura `pinchHold`, abre em 0,12 s.
    var pinchAt: Double = .infinity
    var pinchHold: Double = 0.1
    var pinchWindows: [(Double, Double)] = []

    mutating func update(_ t: Double, rng: inout SimRNG) {
        state.wrist = mover.at(t)
        let k: Double
        let a = t - pinchAt
        if a < 0 { k = 0 } else if a < 0.12 { k = a / 0.12 } else if a < 0.12 + pinchHold { k = 1 }
        else if a < 0.24 + pinchHold { k = 1 - (a - 0.12 - pinchHold) / 0.12 } else { k = 0 }
        state.pinch = 0.8 + (0.06 - 0.8) * k
        state.dipProgress = HandRender.dipProgress(ratio: state.pinch)
    }

    mutating func schedulePinch(at t: Double, hold: Double) {
        pinchAt = t; pinchHold = hold
        pinchWindows.append((t + 0.06, t + 0.24 + hold + 0.1))
    }
    func pinching(_ t: Double) -> Bool { pinchWindows.contains { t >= $0.0 && t <= $0.1 } }

    /// Amostra do Vision: a esquerda é a direita espelhada em volta do punho.
    func sample(_ t: Double, rng: inout SimRNG) -> HandSample {
        let sigma = 0.0004 + 0.012 * state.palm
        var s = HandRender.sample(state, time: t, sigma: sigma, common: .zero, rng: &rng)
        if !isRight {
            let wx = state.wrist.x
            for (j, p) in s.points { s.points[j] = CGPoint(x: 2 * wx - p.x, y: p.y) }
        }
        return s
    }
}

struct TwoHandMetrics: Sendable {
    var sessions = 0, frames = 0
    var definedFrames = 0, wrongHandFrames = 0
    var leakClicks = 0              // a mão que NÃO controla pinçou e saiu clique
    var stuckButtons = 0            // botão apertado no fim da sessão
    var reclaimDuringPinch = 0      // a direita tomou o controle no meio de uma pinça da esquerda
    var takeover: [Double] = []     // direita saiu → esquerda controlando (s)
    var takeoverMissed = 0
    var reclaim: [Double] = []      // direita voltou → direita controlando (s)
    var reclaimMissed = 0
    var switchJump: [Double] = []   // maior passo do cursor (px) nos quadros em volta de cada troca, mãos paradas
    var leftClicksIntended = 0, leftClicksRegistered = 0
    var byScenario: [Int: (sessions: Int, defined: Int, wrong: Int)] = [:]
    var stuckBy: [Int: Int] = [:]
    var otherHandFrames = 0   // dos errados: a OUTRA mão no controle (o resto = quadro sem mão)
    var samples: [String] = []

    mutating func merge(_ o: TwoHandMetrics) {
        sessions += o.sessions; frames += o.frames; definedFrames += o.definedFrames; wrongHandFrames += o.wrongHandFrames
        leakClicks += o.leakClicks; stuckButtons += o.stuckButtons; reclaimDuringPinch += o.reclaimDuringPinch
        takeover += o.takeover; takeoverMissed += o.takeoverMissed; reclaim += o.reclaim; reclaimMissed += o.reclaimMissed
        switchJump += o.switchJump; leftClicksIntended += o.leftClicksIntended; leftClicksRegistered += o.leftClicksRegistered
        for (k, v) in o.stuckBy { stuckBy[k, default: 0] += v }
        otherHandFrames += o.otherHandFrames
        samples += o.samples.prefix(max(0, 12 - samples.count))
        for (k, v) in o.byScenario {
            let a = byScenario[k] ?? (0, 0, 0)
            byScenario[k] = (a.sessions + v.sessions, a.defined + v.defined, a.wrong + v.wrong)
        }
    }

    static func pct(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return .nan }
        let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }
}

private func runTwoHandSession(seed: UInt64, trace: ((String) -> Void)? = nil) -> TwoHandMetrics {
    var rng = SimRNG(seed)
    var m = TwoHandMetrics()
    m.sessions = 1
    let r = rng.u()
    let scenario = r < 0.35 ? 1 : (r < 0.60 ? 2 : (r < 0.85 ? 3 : 4))
    let fps = [30.0, 60.0, 120.0][rng.i(0, 2)]
    let nFrames = rng.i(150, 400)
    let dur = Double(nFrames) / fps
    let palm = rng.u(0.09, 0.2)
    let flip = rng.u(0, 0.04), unknown = rng.u(0, 0.03), drop = rng.u(0, 0.04)
    var lock = HandLock()
    var engine = AirGestureEngine(config: fps > 90 ? .camera120 : .camera30,
                                  layout: DisplayLayout(displays: [CGRect(x: 0, y: 0, width: 1440, height: 900)]),
                                  cursor: CGPoint(x: 720, y: 450))
    // A direita da pessoa aparece à ESQUERDA da imagem (câmera sem espelho).
    func spot(_ right: Bool) -> CGPoint {
        CGPoint(x: right ? rng.u(0.22, 0.45) : rng.u(0.55, 0.78), y: rng.u(0.18, 0.45))
    }
    let pR = spot(true), pL = spot(false)
    var R = SimHand(isRight: true, state: HandState(wrist: pR, palm: palm, roll: rng.u(-0.2, 0.2), curls: .pointing, pinch: 0.8),
                    mover: Mover(from: pR, to: pR, t0: 0, dur: 1))
    var L = SimHand(isRight: false, state: HandState(wrist: pL, palm: palm * rng.u(0.9, 1.1), roll: rng.u(-0.2, 0.2), curls: .pointing, pinch: 0.8),
                    mover: Mover(from: pL, to: pL, t0: 0, dur: 1))
    R.state.dipVector = CGVector(dx: 0, dy: -0.25 * palm * 0.12); L.state.dipVector = R.state.dipVector

    // Roteiro de cada cenário: quem é o "dono" esperado em cada instante (nil = transição, não conta).
    var owner: (Double) -> Bool? = { _ in true }
    var rightGoneAt = Double.infinity, rightBackAt = Double.infinity
    var leftClickTimes: [Double] = []
    switch scenario {
    case 1:
        // A esquerda faz coisas: cabelo (alto), caneca (meio, punho), gesticular, e pinça própria.
        R.mover = Mover(from: pR, to: spot(true), t0: 0.6, dur: 0.5)
        let task = rng.i(0, 3)
        switch task {
        case 0: L.mover = Mover(from: pL, to: CGPoint(x: pL.x, y: 0.84), t0: 0.2, dur: 0.6)            // cabelo
        case 1: L.state.curls = .fist; L.mover = Mover(from: pL, to: spot(false), t0: 0.3, dur: 0.8)    // caneca
        case 2: L.state.curls = .open; L.mover = Mover(from: pL, to: spot(false), t0: 0.2, dur: 0.4)    // gesticula
        default: break
        }
        // Pinça só se couber inteira antes do fim da sessão (sessão curta terminando no meio da pinça = botão "preso"
        // de mentira).
        let lh = rng.u(0.05, 0.4), la = rng.u(0.6, max(0.7, dur - 0.8))
        if la + 0.24 + lh + 0.25 < dur { L.schedulePinch(at: la, hold: lh) }
        let ra = rng.u(1.3, max(1.4, dur - 0.6))
        if rng.chance(0.5), ra + 0.32 + 0.25 < dur { R.schedulePinch(at: ra, hold: 0.08) }
        owner = { _ in true }
    case 2:
        rightGoneAt = rng.u(0.8, max(0.9, dur * 0.4))
        L.mover = Mover(from: pL, to: spot(false), t0: rightGoneAt + 0.2, dur: 0.6)
        let click = rightGoneAt + lock.releaseAfter + rng.u(0.6, 1.0)
        if click + 0.6 < dur { L.schedulePinch(at: click, hold: 0.08); leftClickTimes.append(click) }
        let gone = rightGoneAt
        let settle = lock.releaseAfter + 0.3
        owner = { t in t < gone ? true : (t > gone + settle ? false : nil) }
    case 3:
        R.visible = false
        rightBackAt = rng.u(0.9, max(1.0, dur * 0.5))
        L.mover = Mover(from: pL, to: spot(false), t0: 0.6, dur: 0.6)
        var pinchEnd = -1.0
        if rng.chance(0.4) {   // a esquerda está pinçando bem quando a direita volta
            let p = rightBackAt - rng.u(0.05, 0.2)
            let hold = rng.u(0.4, 0.9)
            if p + 0.24 + hold + 0.25 < dur {
                L.schedulePinch(at: p, hold: hold)
                pinchEnd = p + 0.24 + hold + 0.1
            }
        }
        let back = rightBackAt, pe = pinchEnd
        owner = { t in
            if t < back { return t > 0.3 ? false : nil }
            let ready = max(back + lock.reclaimAfter, pe) + 0.35
            return t > ready ? true : nil
        }
    default:
        // Cruzando: a esquerda passa por cima/perto da direita (0,05–0,12 de distância).
        let near = CGPoint(x: pR.x + rng.u(0.05, 0.12) * (rng.chance(0.5) ? 1 : -1), y: pR.y + rng.u(-0.05, 0.05))
        L.mover = Mover(from: pL, to: near, t0: 0.5, dur: 0.6)
        R.mover = Mover(from: pR, to: CGPoint(x: pR.x + rng.u(-0.08, 0.08), y: pR.y), t0: 0.8, dur: 0.8)
        owner = { _ in true }
    }

    var t = 0.0
    var pressed = false
    var lastCursor = engine.cursor
    var lastOwnerIsRight: Bool?
    var switchTimes: [Double] = []
    var steps: [(t: Double, d: Double)] = []
    var takeoverDone = false, reclaimDone = false
    for _ in 0..<nFrames {
        t += 1 / fps
        if scenario == 2, t >= rightGoneAt { R.visible = false }
        if scenario == 3, t >= rightBackAt { R.visible = true }
        R.update(t, rng: &rng); L.update(t, rng: &rng)
        // O que o Vision devolve neste quadro.
        var seen: [(hand: SimHand, label: Int)] = []
        for h in [R, L] where h.visible && !rng.chance(drop) {
            var label = h.isRight ? 1 : -1
            if rng.chance(flip) { label = -label } else if rng.chance(unknown) { label = 0 }
            seen.append((h, label))
        }
        if seen.count == 2, rng.chance(0.5) { seen.swapAt(0, 1) }
        let samples = seen.map { $0.hand.sample(t, rng: &rng) }
        let cands: [HandLock.Candidate] = zip(seen, samples).map { e, s in
            let w = s.p(.wrist)!, mm = s.p(.middleMCP)!
            let c = CGPoint(x: (w.x + mm.x) / 2, y: (w.y + mm.y) / 2)
            return HandLock.Candidate(chirality: e.label, palmY: c.y, palm: c)
        }
        let busy = engine.phase != .idle
        let pick = lock.choose(cands, at: t, busy: busy)
        var frame: HandSample?
        var pickedRight: Bool?
        if let i = pick {
            var s = samples[i]; s.time = t; s.confidence = 0.92
            s.hand = lock.controlID ?? 0
            frame = s; pickedRight = seen[i].hand.isRight
        }
        engine.step(AirHandFrame(time: t, sample: frame, confidence: frame == nil ? 0 : 0.92)) { ev in
            switch ev {
            case .leftDown:
                pressed = true
                // Clique de quem não controla: a pinça foi da OUTRA mão (a que controla não estava pinçando).
                if let pr = pickedRight, let o = owner(t), pr != o { m.leakClicks += 1 }
                if pickedRight == true, !R.pinching(t), L.pinching(t) { m.leakClicks += 1 }
                if pickedRight == false, scenario == 2, leftClickTimes.contains(where: { abs(t - $0) < 0.6 }) { m.leftClicksRegistered += 1 }
            case .leftUp: pressed = false
            default: break
            }
        }
        // Mão escolhida × dono esperado.
        let ownerSeen: (Bool) -> Bool = { o in seen.contains { $0.hand.isRight == o } }
        if t > 0.2, let o = owner(t), ownerSeen(o) {
            m.definedFrames += 1
            if pickedRight != o { m.wrongHandFrames += 1; if pickedRight != nil { m.otherHandFrames += 1; if m.samples.count < 4, scenario == 1 { m.samples.append(String(format: "errada cen1 seed %llu t=%.3f", seed, t)) } } }
        }
        if let pr = pickedRight {
            if let lo = lastOwnerIsRight, lo != pr {
                switchTimes.append(t)
                if scenario == 3, pr, L.state.pinch < 0.34 { m.reclaimDuringPinch += 1 }
            }
            lastOwnerIsRight = pr
            if scenario == 2, !takeoverDone, t > rightGoneAt, !pr { takeoverDone = true; m.takeover.append(t - rightGoneAt) }
            if scenario == 3, !reclaimDone, t > rightBackAt, pr { reclaimDone = true; m.reclaim.append(t - rightBackAt) }
        }
        if let trace {
            let desc = zip(seen, cands).map { e, c in String(format: "%@(lab%d %.3f,%.3f p%.2f)", e.hand.isRight ? "R" : "L", c.chirality, c.palm!.x, c.palm!.y, e.hand.state.pinch) }.joined(separator: " ")
            trace(String(format: "t=%.3f %@ -> %@ id=%d cur=(%.1f,%.1f) %@", t, desc, pickedRight.map { $0 ? "R" : "L" } ?? "-", lock.controlID ?? 0,
                         engine.cursor.x, engine.cursor.y, "\(engine.phase)"))
        }
        let c = engine.cursor
        steps.append((t, Double(hypot(c.x - lastCursor.x, c.y - lastCursor.y))))
        lastCursor = c
    }
    if pressed { m.stuckButtons += 1; m.stuckBy[scenario, default: 0] += 1; m.samples.append("preso cen\(scenario) seed \(seed)") }
    if scenario == 2, rightGoneAt + lock.releaseAfter + 0.5 < dur, !takeoverDone { m.takeoverMissed += 1 }
    if scenario == 3, rightBackAt + lock.reclaimAfter + 1.2 < dur, !reclaimDone { m.reclaimMissed += 1 }
    m.leftClicksIntended = leftClickTimes.count
    // Salto na troca: maior passo do cursor nos 0,15 s depois de cada troca (as mãos não estão andando ali, salvo a
    // que acabou de assumir — por isso só conta troca com a nova mão parada).
    // Salto na troca = passo do cursor NO quadro da troca (a partir do seguinte é movimento de verdade da nova mão).
    for st in switchTimes {
        if let s = steps.first(where: { abs($0.t - st) < 1e-9 }) { m.switchJump.append(s.d); if s.d > 5 { m.samples.append(String(format: "salto %.0f cen%d seed %llu t=%.2f", s.d, scenario, seed, st)) } }
    }
    m.frames = nFrames
    m.byScenario[scenario] = (1, m.definedFrames, m.wrongHandFrames)
    return m
}

final class TwoHandsSimTests: XCTestCase {
    func testTwoHandsInFrontOfCamera() {
        let scale = Double(ProcessInfo.processInfo.environment["AIRGESTURES_SCALE"] ?? "1") ?? 1
        let n = max(200, Int(10_000 * scale))
        let out = Mutex(TwoHandMetrics())
        DispatchQueue.concurrentPerform(iterations: 64) { chunk in
            var local = TwoHandMetrics()
            var i = chunk
            while i < n { local.merge(runTwoHandSession(seed: 0x2_0000_0000 | UInt64(i))); i += 64 }
            let done = local
            out.withLock { $0.merge(done) }
        }
        let m = out.withLock { $0 }
        let names = [1: "direita controla, esquerda atrapalha", 2: "direita sai, esquerda assume",
                     3: "esquerda controla, direita volta", 4: "as duas perto / cruzando"]
        var report = "\n=== DUAS MÃOS · \(m.sessions) sessões · \(m.frames) quadros ===\n"
        for k in 1...4 {
            let v = m.byScenario[k] ?? (0, 0, 0)
            report += String(format: "%@ | sess %5d | mão errada %.3f%% (%d de %d quadros)\n",
                              names[k]!.padding(toLength: 38, withPad: " ", startingAt: 0), v.sessions,
                              v.defined > 0 ? Double(v.wrong) / Double(v.defined) * 100 : 0, v.wrong, v.defined)
        }
        report += String(format: "TOTAL mão errada %.3f%% | cliques vazados da outra mão %d | botão preso %d | direita tomou no meio da pinça %d\n",
                          Double(m.wrongHandFrames) / Double(max(m.definedFrames, 1)) * 100, m.leakClicks, m.stuckButtons, m.reclaimDuringPinch)
        report += String(format: "esquerda assume: méd %.2f s, p95 %.2f s, não assumiu %d | direita retoma: méd %.2f s, p95 %.2f s, não retomou %d\n",
                          m.takeover.reduce(0, +) / Double(max(m.takeover.count, 1)), TwoHandMetrics.pct(m.takeover, 0.95), m.takeoverMissed,
                          m.reclaim.reduce(0, +) / Double(max(m.reclaim.count, 1)), TwoHandMetrics.pct(m.reclaim, 0.95), m.reclaimMissed)
        report += String(format: "salto do cursor na troca de mão: p99 %.2f px, máx %.2f px (%d trocas) | cliques da esquerda: %d de %d\n",
                          TwoHandMetrics.pct(m.switchJump, 0.99), m.switchJump.max() ?? 0, m.switchJump.count,
                          m.leftClicksRegistered, m.leftClicksIntended)
        report += String(format: "dos quadros errados: outra mão no controle %d (%.3f%% do total), quadro só ignorado %d\n",
                          m.otherHandFrames, Double(m.otherHandFrames) / Double(max(m.definedFrames, 1)) * 100,
                          m.wrongHandFrames - m.otherHandFrames)
        report += m.samples.joined(separator: "\n") + "\n"
        report += "botão preso por cenário: \(m.stuckBy.sorted { $0.key < $1.key })\n"
        print(report)
        if let path = ProcessInfo.processInfo.environment["AIRGESTURES_TWOHANDS_REPORT"] {
            try? report.write(toFile: path, atomically: true, encoding: .utf8)
        }
        XCTAssertLessThan(Double(m.wrongHandFrames) / Double(max(m.definedFrames, 1)), 0.005, "mão errada no controle")
        XCTAssertEqual(m.leakClicks, 0, "clique vindo da mão que não controla")
        XCTAssertEqual(m.stuckButtons, 0, "botão preso")
        XCTAssertEqual(m.reclaimDuringPinch, 0, "a direita não toma o controle no meio de uma pinça")
        XCTAssertEqual(m.takeoverMissed, 0, "a esquerda tem que assumir quando a direita sai")
        XCTAssertEqual(m.reclaimMissed, 0, "a direita tem que retomar quando volta")
        XCTAssertLessThan(TwoHandMetrics.pct(m.switchJump, 0.99), 2.0, "pulo do cursor ao trocar de mão")
    }

    func testTraceTwoHands() throws {
        guard let v = ProcessInfo.processInfo.environment["AIRGESTURES_TWOHANDS_TRACE"], let seed = UInt64(v) else {
            throw XCTSkip("sem AIRGESTURES_TWOHANDS_TRACE")
        }
        var lines: [String] = []
        _ = runTwoHandSession(seed: seed) { lines.append($0) }
        print(lines.joined(separator: "\n"))
    }
}
