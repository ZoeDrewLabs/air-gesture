import CoreGraphics
import Foundation

// MARK: - Simulação e aprendizado dos ZOOMS (02/12/2026, pedido dela)
//
// Regra dela: "todo treinamento com as simulações deve ir para o machine learning do aplicativo". Por isso este
// simulador é CÓDIGO DO APP (não só de teste): o trainer de `Tests/` chama estas funções para gerar
// `GestureZoomWeights.swift`, e o retreino no aparelho (`NodeLearner`) chama as MESMAS funções, com pessoas
// simuladas que se mexem na velocidade que ela realmente usa (medida no uso), e só aceita valores sem piora.
//
// Cenas simuladas (pessoas diferentes, câmera do Mac a 24–30 fps, leitura de pose falhando, mão sumindo):
//   • zoom com as DUAS mãos (polegar+indicador) na timeline do editor de vídeo do N.O.A.H. (dar e tirar zoom),
//     no PDF (ler e ampliar) e no app Fotos (ampliar muito e voltar);
//   • as duas mãos fazendo outra coisa (digitando, falando com as mãos) — não pode dar zoom sozinho;
//   • zoom de abrir/fechar os dedos de UMA mão (PDF/Fotos) e cliques normais que não podem virar zoom.

/// Os valores dos dois zooms (fábrica = `GestureZoomWeights.tuning`; pessoal = retreino no aparelho).
struct ZoomTuning: Codable, Sendable, Equatable {
    // Duas mãos (`TwoHandZoom`).
    var step = 1.10, settle = 0.12, confirmFrames = 2.0, cooldown = 0.12, lostGrace = 0.5
    // Uma mão (`PinchSpreadZoom`).
    var holdMin = 0.3, spreadRatio = 0.9, spreadWindow = 0.4, closeWindow = 0.45

    init() {}
    init(_ v: [Double]) {
        step = v[0]; settle = v[1]; confirmFrames = v[2].rounded(); cooldown = v[3]; lostGrace = v[4]
        holdMin = v[5]; spreadRatio = v[6]; spreadWindow = v[7]; closeWindow = v[8]
    }
    var vector: [Double] { [step, settle, confirmFrames, cooldown, lostGrace, holdMin, spreadRatio, spreadWindow, closeWindow] }
    /// Faixas da busca (mesma ordem do vetor). Índices 0–4 = duas mãos, 5–8 = uma mão.
    static let ranges: [(lo: Double, hi: Double)] = [(1.04, 1.25), (0.04, 0.40), (1, 4), (0.03, 0.30), (0.15, 1.0),
                                                     (0.15, 0.7), (0.7, 1.2), (0.2, 0.7), (0.2, 0.8)]
    static func clamp(_ v: [Double]) -> [Double] {
        zip(ranges, v).enumerated().map { i, p in let c = min(max(p.1, p.0.lo), p.0.hi); return i == 2 ? c.rounded() : c }
    }

    func apply(_ z: inout TwoHandZoom) {
        z.step = CGFloat(step); z.settle = settle; z.confirmFrames = Int(confirmFrames); z.cooldown = cooldown; z.lostGrace = lostGrace
    }
    func apply(_ s: inout PinchSpreadZoom) {
        s.holdMin = holdMin; s.spreadRatio = CGFloat(spreadRatio); s.spreadWindow = spreadWindow; s.closeWindow = closeWindow
    }
}

/// Onde ela está dando zoom (muda quanto ela quer ampliar e se volta).
enum ZoomPlace: Int, CaseIterable, Sendable {
    case timeline, pdf, photos
    var name: String { ["timeline do editor de vídeo", "PDF", "Fotos"][rawValue] }
}

struct TwoHandZoomRun: Sendable { var place: ZoomPlace; var ok = false; var over = 0; var time = 0.0; var stray = 0; var falseStop = 0 }
struct ZoomIdleRun: Sendable { var events = 0; var seconds = 0.0 }
struct SpreadZoomRun: Sendable { var inOK = false, outOK = false, falseIn = false, falseOut = false; var clickDelay = 0.0 }

enum ZoomSimulator {
    /// Uma pessoa dá zoom com as duas mãos até o nível que quer (e às vezes volta), vendo a tela com atraso, e
    /// PARA fechando a mão. `herSpeeds` = velocidades reais dela (palmas/s), usadas em metade das pessoas.
    static func twoHand(seed: UInt64, tuning: ZoomTuning, place forced: ZoomPlace? = nil, herSpeeds: [Double] = []) -> TwoHandZoomRun {
        var rng = SimRNG2(seed &+ 0x2A11)
        let place = forced ?? ZoomPlace(rawValue: Int(rng.u(0, 3)))!
        var run = TwoHandZoomRun(place: place)
        var z = TwoHandZoom(); tuning.apply(&z)
        // Pessoa.
        let fps = rng.u(24, 30), dt = 1 / fps
        let palm = rng.u(0.10, 0.22), noise = rng.u(0.01, 0.05), pPose = rng.u(0.7, 0.98)
        let pFistMis = rng.u(0, 0.01), pDrop = rng.u(0, 0.08)
        let speed = !herSpeeds.isEmpty && rng.chance(0.5) ? rng.pick(herSpeeds) * exp(0.15 * rng.n()) : exp(rng.u(log(0.8), log(5)))
        let delay = rng.u(0.12, 0.3) + rng.u(0.08, 0.2), closeDur = rng.u(0.08, 0.25), closeJitter = rng.u(0.1, 0.5)
        // O que ela quer: lista de níveis (0 = como estava).
        var goals: [Int]
        switch place {
        case .timeline: let a = Int(rng.u(1, 6)); goals = rng.chance(0.6) ? [a, a - Int(rng.u(1, Double(a) + 1))] : [a]
        case .pdf: let a = Int(rng.u(1, 5)); goals = rng.chance(0.4) ? [a, 0] : [a]
        case .photos: let a = Int(rng.u(2, 9)); goals = rng.chance(0.5) ? [a, 0] : [a]
        }
        let finalGoal = goals.last!
        var level = 0, seenLog: [(t: Double, l: Int)] = [(0, 0)]
        var d = rng.u(1.5, 3.0)                 // distância verdadeira entre as mãos (palmas)
        var cy = rng.u(0.4, 0.7), cx = rng.u(0.4, 0.6)
        var t = 0.0, poseAt = rng.u(0.15, 0.4), posedTrue = false
        var goalIdx = 0, stopUntil = -1.0, closingAt: Double? = nil, regrip: Double? = nil, doneAt: Double? = nil
        var stableSince: Double? = nil
        let limit = 12.0
        while t < limit {
            let seen = seenLog.last(where: { t - $0.t >= delay })?.l ?? 0
            // Intenção.
            if closingAt == nil, regrip == nil {
                if t >= poseAt { posedTrue = true }
                let goal = goals[goalIdx]
                if posedTrue, seen == goal {
                    if goalIdx + 1 < goals.count { goalIdx += 1; stopUntil = t + rng.u(0.2, 0.6) }
                    else { if stableSince == nil { stableSince = t }; if t - stableSince! >= rng.u(0.2, 0.4) { closingAt = t } }
                } else { stableSince = nil }
                let target = goals[goalIdx]
                if posedTrue, t >= stopUntil, seen != target {
                    // Continua mexendo até perceber (atraso da tela + reação já entram pelo `seen`): passa um pouco.
                    // Perto do nível que quer, ela desacelera (como no trackpad).
                    let dir = target > seen ? 1.0 : -1.0, left = Double(abs(target - seen))
                    d += dir * speed * max(min(1, left / 3), 0.3) * dt
                    if d > 7.5 || d < 0.6 {   // sem espaço: fecha a mão, reposiciona, volta a mostrar a pose
                        d = min(max(d, 0.6), 7.5); regrip = t; posedTrue = false
                    }
                }
            }
            if let r = regrip, closingAt == nil {
                if t - r > closeDur + 0.45 {
                    let target = goals[goalIdx]
                    d = target > level ? rng.u(1.0, 1.6) : rng.u(4.5, 6.0)
                    regrip = nil; poseAt = t + rng.u(0.15, 0.35)
                }
            }
            // O que a câmera lê.
            var closingK = 0.0, fistTrue = false
            if let c = closingAt ?? regrip { closingK = min(1, (t - c) / closeDur); fistTrue = closingK >= 1 }
            if let c = closingAt, doneAt == nil, t - c > closeDur + 0.5 { doneAt = t }
            if doneAt != nil { break }
            let jit = closingK > 0 ? closingJitterOffset(closingK, closeJitter, &rng) : 0
            cy += 0.02 * rng.n() * dt; cx += 0.02 * rng.n() * dt
            func noisy(_ x: Double, _ y: Double) -> CGPoint? {
                rng.chance(pDrop) ? nil : CGPoint(x: x + palm * noise * rng.n(), y: y + palm * noise * rng.n())
            }
            let a = noisy(cx - d * palm / 2, cy), b = noisy(cx + d * palm / 2 + jit * palm, cy + 0.3 * jit * palm)
            let posedRead = posedTrue && closingK == 0 && rng.chance(pPose)
            let fistRead = fistTrue ? rng.chance(0.85) : (z.active && rng.chance(pFistMis))
            if z.active, fistRead, !fistTrue { run.falseStop += 1 }
            if let ev = z.update(posed: posedRead, closed: z.active && fistRead, a: a, b: b,
                                 palm: CGFloat(palm * (1 + 0.03 * rng.n())), at: t) {
                level += ev == .zoomIn ? 1 : -1
                seenLog.append((t, level)); if seenLog.count > 60 { seenLog.removeFirst() }
                if closingAt != nil { run.stray += 1 }
                if goals.count == 1 || goalIdx == goals.count - 1, (ev == .zoomIn ? level > goals[goalIdx] : level < goals[goalIdx]) { run.over += 1 }
            }
            if run.time == 0, level == finalGoal, goalIdx == goals.count - 1 { run.time = t }
            t += dt
        }
        if run.time == 0 { run.time = limit }
        run.ok = level == finalGoal
        return run
    }

    /// A mão que fecha anda um pouco (o ponto polegar–indicador escorrega) antes do punho aparecer.
    private static func closingJitterOffset(_ k: Double, _ amp: Double, _ rng: inout SimRNG2) -> Double {
        amp * k * (rng.chance(0.5) ? 1 : -1) * rng.u(0.5, 1)
    }

    /// As duas mãos à vista fazendo OUTRA coisa (digitando, falando com as mãos, arrumando o cabelo): a pose de
    /// zoom pisca por engano em rajadas curtas. Conta zooms à toa.
    static func twoHandIdle(seed: UInt64, tuning: ZoomTuning) -> ZoomIdleRun {
        var rng = SimRNG2(seed &+ 0x1D1E)
        var z = TwoHandZoom(); tuning.apply(&z)
        let fps = rng.u(24, 30), dt = 1 / fps, palm = rng.u(0.10, 0.22)
        let pFlick = rng.u(0, 0.06), burst = rng.u(1, 5), moveSpeed = rng.u(0.5, 4), pFist = rng.u(0, 0.08), pDrop = rng.u(0, 0.1)
        var d = rng.u(1, 5), flickLeft = 0, t = 0.0, run = ZoomIdleRun()
        let dur = 10.0
        while t < dur {
            d = min(max(d + moveSpeed * rng.n() * dt * 3, 0.6), 7.5)
            if flickLeft == 0, rng.chance(pFlick) { flickLeft = Int(rng.u(1, burst + 1)) }
            let posed = flickLeft > 0; if flickLeft > 0 { flickLeft -= 1 }
            let a: CGPoint? = rng.chance(pDrop) ? nil : CGPoint(x: 0.5 - d * palm / 2 + 0.01 * rng.n(), y: 0.6 + 0.01 * rng.n())
            let b: CGPoint? = rng.chance(pDrop) ? nil : CGPoint(x: 0.5 + d * palm / 2 + 0.01 * rng.n(), y: 0.6 + 0.01 * rng.n())
            if z.update(posed: posed, closed: z.active && rng.chance(pFist), a: a, b: b, palm: CGFloat(palm), at: t) != nil { run.events += 1 }
            t += dt
        }
        run.seconds = dur
        return run
    }

    /// Zoom de UMA mão: (a) zoom + (pinça parada, abre largo), (b) clique normal que não pode virar zoom,
    /// (c) zoom − (mão aberta → pinça direto), (d) mão aberta e, depois, uma pinça para clicar (não é zoom −).
    static func spread(seed: UInt64, tuning: ZoomTuning, herOpenTimes: [Double] = []) -> SpreadZoomRun {
        var rng = SimRNG2(seed &+ 0x5B2E)
        var r = SpreadZoomRun()
        let fps = rng.u(24, 30), dt = 1 / fps, noise = rng.u(0.03, 0.1), pStill = rng.u(0.7, 0.98)
        // (a) zoom +
        do {
            var s = PinchSpreadZoom(); tuning.apply(&s)
            let hold = rng.u(0.25, 0.9)
            let openDur = !herOpenTimes.isEmpty && rng.chance(0.5) ? rng.pick(herOpenTimes) * exp(0.15 * rng.n()) : rng.u(0.08, 0.35)
            let rmax = rng.u(0.75, 1.3)
            if s.released(heldFor: hold, stationary: rng.chance(pStill), at: 1) {
                var t = 1.0
                while t < 2 {
                    let k = min(1, (t - 1) / openDur)
                    if let res = s.pendingUpdate(ratio: CGFloat(0.08 + (rmax - 0.08) * k + noise * rng.n()), at: t) { r.inOK = res == .zoomIn; break }
                    t += dt
                }
            }
        }
        // (b) clique normal (às vezes longo, às vezes abre bem a mão depois)
        do {
            var s = PinchSpreadZoom(); tuning.apply(&s)
            let hold = rng.chance(0.85) ? rng.u(0.05, 0.22) : rng.u(0.3, 0.8)
            let rOpen = rng.chance(0.1) ? rng.u(0.8, 1.1) : rng.u(0.45, 0.85), openDur = rng.u(0.1, 0.4)
            if s.released(heldFor: hold, stationary: rng.chance(pStill), at: 1) {
                var t = 1.0
                while t < 2 {
                    let k = min(1, (t - 1) / openDur)
                    if let res = s.pendingUpdate(ratio: CGFloat(0.08 + (rOpen - 0.08) * k + noise * rng.n()), at: t) {
                        r.falseIn = res == .zoomIn; r.clickDelay = res == .expired ? t - 1 : 0; break
                    }
                    t += dt
                }
            }
        }
        // (c) zoom −: mão aberta lida em parte dos quadros, fecha em pinça
        let pOpen = rng.u(0.6, 0.95)
        do {
            var s = PinchSpreadZoom(); tuning.apply(&s)
            let palmFor = rng.u(0.2, 0.8), closeDur = rng.u(0.12, 0.6)
            var t = 0.0
            while t < palmFor { if rng.chance(pOpen) { s.noteOpenPalm(at: t) }; t += dt }
            r.outOK = s.pinchBegan(at: palmFor + closeDur)
        }
        // (d) mão aberta (aceno, F3) e, um tempo depois, pinça para clicar
        do {
            var s = PinchSpreadZoom(); tuning.apply(&s)
            let palmFor = rng.u(0.2, 1.5), gap = rng.u(0.2, 2.5), closeDur = rng.u(0.12, 0.6)
            var t = 0.0
            while t < palmFor { if rng.chance(pOpen) { s.noteOpenPalm(at: t) }; t += dt }
            r.falseOut = s.pinchBegan(at: palmFor + gap + closeDur)
        }
        return r
    }
}

/// Notas e busca (a mesma no trainer e no aparelho).
enum ZoomTrainer {
    struct Score: Sendable {
        var two: Double, spread: Double
        var text: String
        var perPlace: [ZoomPlace: Double] = [:]
    }

    /// `map` deixa o trainer de testes rodar em paralelo; no app é sequencial.
    static func evaluate(_ z: ZoomTuning, n: Int, seed: UInt64, herSpeeds: [Double] = [], herOpenTimes: [Double] = [],
                         map: (Int, (Int) -> TwoHandZoomRun) -> [TwoHandZoomRun] = { n, f in (0..<n).map(f) }) -> Score {
        let runs = map(n) { ZoomSimulator.twoHand(seed: seed &+ UInt64($0), tuning: z, herSpeeds: herSpeeds) }
        let idle = (0..<max(n / 4, 1)).map { ZoomSimulator.twoHandIdle(seed: seed &+ 7_000_000 &+ UInt64($0), tuning: z) }
        let sp = (0..<n).map { ZoomSimulator.spread(seed: seed &+ 9_000_000 &+ UInt64($0), tuning: z, herOpenTimes: herOpenTimes) }
        let N = Double(n)
        let ok = Double(runs.filter(\.ok).count) / N
        let over = Double(runs.map(\.over).reduce(0, +)) / N, stray = Double(runs.map(\.stray).reduce(0, +)) / N
        let time = runs.map(\.time).reduce(0, +) / N, fstop = Double(runs.map(\.falseStop).reduce(0, +)) / N
        let idlePerMin = Double(idle.map(\.events).reduce(0, +)) / max(idle.map(\.seconds).reduce(0, +) / 60, 1e-9)
        let two = (1 - ok) + 0.3 * over + 0.5 * stray + 0.05 * time + 0.5 * idlePerMin
        let inOK = Double(sp.filter(\.inOK).count) / N, outOK = Double(sp.filter(\.outOK).count) / N
        let fIn = Double(sp.filter(\.falseIn).count) / N, fOut = Double(sp.filter(\.falseOut).count) / N
        let delay = sp.map(\.clickDelay).reduce(0, +) / N
        let spread = (1 - inOK) + (1 - outOK) + 6 * fIn + 6 * fOut + delay   // disparo errado pesa o dobro de não disparar
        var per: [ZoomPlace: Double] = [:]
        for p in ZoomPlace.allCases { let g = runs.filter { $0.place == p }; if !g.isEmpty { per[p] = Double(g.filter(\.ok).count) / Double(g.count) } }
        let text = String(format: "2 mãos: chega no zoom certo %.1f%% · passa %.2f passos · zoom depois de fechar %.2f · tempo %.1f s · zoom à toa %.2f/min | 1 mão: zoom + %.1f%% · zoom − %.1f%% · clique virou zoom %.2f%% · zoom − à toa %.2f%% · clique atrasa %.0f ms",
                          ok * 100, over, stray, time, idlePerMin, inOK * 100, outOK * 100, fIn * 100, fOut * 100, delay * 1000)
        _ = fstop
        return Score(two: two, spread: spread, text: text, perPlace: per)
    }

    /// Busca aleatória + refinamento; valida em cenas NOVAS e só troca cada parte (duas mãos / uma mão) se não piorar.
    static func search(current: ZoomTuning, budget: Int, seed: UInt64, herSpeeds: [Double] = [], herOpenTimes: [Double] = [],
                       map: (Int, (Int) -> TwoHandZoomRun) -> [TwoHandZoomRun] = { n, f in (0..<n).map(f) })
        -> (tuning: ZoomTuning, before: Score, after: Score) {
        var rng = SimRNG2(seed &+ 0x7E57)
        let cand1 = 24, n1 = max(20, budget * 40 / 100 / cand1)
        var pool: [([Double], Score)] = [(current.vector, evaluate(current, n: n1, seed: seed, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map))]
        for _ in 0..<cand1 {
            let v = ZoomTuning.clamp(ZoomTuning.ranges.map { rng.u($0.lo, $0.hi) })
            pool.append((v, evaluate(ZoomTuning(v), n: n1, seed: seed, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map)))
        }
        // As duas partes são independentes: escolhe a melhor de cada.
        func best(_ part: (Score) -> Double) -> [Double] { pool.min { part($0.1) < part($1.1) }!.0 }
        var bTwo = best(\.two), bSp = best(\.spread)
        let n2 = max(20, budget * 30 / 100 / 16)
        for i in 0..<16 {
            let base = i % 2 == 0 ? bTwo : bSp
            let v = ZoomTuning.clamp(zip(base, ZoomTuning.ranges).map { x, r in x + 0.08 * (r.hi - r.lo) * rng.n() })
            let s = evaluate(ZoomTuning(v), n: n2, seed: seed &+ 1, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map)
            let sb = evaluate(ZoomTuning(base), n: n2, seed: seed &+ 1, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map)
            if i % 2 == 0, s.two < sb.two { bTwo = v }
            if i % 2 == 1, s.spread < sb.spread { bSp = v }
        }
        let cand = ZoomTuning(Array(bTwo[0..<5]) + Array(bSp[5..<9]))
        let n3 = max(40, budget * 30 / 100 / 2)
        let vSeed = seed &+ 50_000_000
        let before = evaluate(current, n: n3, seed: vSeed, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map)
        let after = evaluate(cand, n: n3, seed: vSeed, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map)
        var out = current.vector
        if after.two <= before.two { for i in 0..<5 { out[i] = cand.vector[i] } }
        if after.spread <= before.spread { for i in 5..<9 { out[i] = cand.vector[i] } }
        let chosen = ZoomTuning(out)
        let final = chosen == current ? before : evaluate(chosen, n: n3, seed: vSeed, herSpeeds: herSpeeds, herOpenTimes: herOpenTimes, map: map)
        return (chosen, before, final)
    }
}
