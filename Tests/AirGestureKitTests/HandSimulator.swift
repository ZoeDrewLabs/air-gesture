@testable import AirGestureKit
import Foundation
import CoreGraphics

// Mão sintética para o núcleo headless (`AirGestureEngine`). Nada aqui toca câmera nem cursor do sistema.
//
// Modelo: 21 juntas na imagem do Vision (0…1, origem embaixo, SEM espelho), geradas de: punho, tamanho da palma
// (profundidade), giro, dobra de cada dedo, razão polegar–indicador e o mergulho do indexMCP na pinça. Ruído por
// quadro = (0,0004 + 0,012·palma) — o mesmo do simulador antigo (Tests/GestureCursorSimulation.swift, medido no log
// real) —, maior com confiança baixa; tremor senoidal 8–12 Hz + harmônica; usuário em malha fechada que VÊ o cursor
// com atraso visual-motor de ~0,1 s.

struct SimRNG {
    private var state: UInt64
    private var spare: Double?

    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 &+ 0x2545F4914F6CDD1D }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func u() -> Double { Double(next() >> 11) * (1.0 / 9007199254740992.0) }
    mutating func u(_ a: Double, _ b: Double) -> Double { a + (b - a) * u() }
    mutating func i(_ a: Int, _ b: Int) -> Int { a + Int(u() * Double(b - a + 1)) % (b - a + 1) }
    mutating func chance(_ p: Double) -> Bool { u() < p }

    mutating func n() -> Double {
        if let s = spare { spare = nil; return s }
        let u1 = max(u(), 1e-12), u2 = u()
        let r = (-2 * log(u1)).squareRoot()
        spare = r * sin(2 * .pi * u2)
        return r * cos(2 * .pi * u2)
    }
}

struct Curls: Equatable {
    var index: Double, middle: Double, ring: Double, little: Double
    static let pointing = Curls(index: 0.02, middle: 0.95, ring: 1, little: 1)
    static let open = Curls(index: 0, middle: 0, ring: 0, little: 0.05)
    static let fist = Curls(index: 1, middle: 1, ring: 1, little: 1)
    static let twoFingers = Curls(index: 0, middle: 0, ring: 1, little: 1)
    static let relaxed = Curls(index: 0.4, middle: 0.5, ring: 0.55, little: 0.6)

    static func lerp(_ a: Curls, _ b: Curls, _ k: Double) -> Curls {
        Curls(index: a.index + (b.index - a.index) * k, middle: a.middle + (b.middle - a.middle) * k,
              ring: a.ring + (b.ring - a.ring) * k, little: a.little + (b.little - a.little) * k)
    }
}

struct HandState {
    var wrist: CGPoint
    var palm: Double
    var roll: Double
    var curls: Curls
    var pinch: Double
    /// Mergulho máximo do indexMCP (imagem normalizada) e quanto dele está aplicado (0…1).
    var dipVector = CGVector.zero
    var dipProgress = 0.0
}

enum HandRender {
    private static let mcp: [(HandJoint, Double, Double, HandJoint, HandJoint, HandJoint, Double)] = [
        (.indexMCP, -0.28, 0.95, .indexPIP, .indexDIP, .indexTip, 0.85),
        (.middleMCP, 0.0, 1.0, .middlePIP, .middleDIP, .middleTip, 0.95),
        (.ringMCP, 0.24, 0.95, .ringPIP, .ringDIP, .ringTip, 0.88),
        (.littleMCP, 0.45, 0.85, .littlePIP, .littleDIP, .littleTip, 0.70),
    ]

    /// Mergulho em função da razão da pinça: começa em 0,45 e está todo aplicado em 0,15.
    static func dipProgress(ratio r: Double) -> Double {
        let x = min(max((0.45 - r) / 0.30, 0), 1)
        return x * x * (3 - 2 * x)
    }

    static func sample(_ h: HandState, time: Double, sigma: Double, common: CGVector, rng: inout SimRNG) -> HandSample {
        let c = cos(h.roll), s = sin(h.roll)
        func P(_ lat: Double, _ up: Double) -> CGPoint {
            CGPoint(x: h.wrist.x + h.palm * (lat * c - up * s), y: h.wrist.y + h.palm * (lat * s + up * c))
        }
        var pts: [HandJoint: CGPoint] = [:]
        pts.reserveCapacity(21)
        pts[.wrist] = P(0, 0)
        let curls = [h.curls.index, h.curls.middle, h.curls.ring, h.curls.little]
        let dip = CGVector(dx: h.dipVector.dx * h.dipProgress, dy: h.dipVector.dy * h.dipProgress)
        var indexTip = CGPoint.zero
        for (k, f) in mcp.enumerated() {
            let phi = curls[k] * 2.0, L = f.6
            let pipUp = f.2 + 0.45 * L * cos(phi / 2)
            let dipUp = pipUp + 0.30 * L * cos(phi)
            let tipUp = dipUp + 0.25 * L * cos(1.2 * phi)
            var a = P(f.1, f.2), b = P(f.1, pipUp), d = P(f.1, dipUp), e = P(f.1, tipUp)
            if k == 0 {
                a.x += dip.dx; a.y += dip.dy; b.x += dip.dx; b.y += dip.dy
                d.x += dip.dx; d.y += dip.dy; e.x += dip.dx; e.y += dip.dy
                indexTip = e
            }
            pts[f.0] = a; pts[f.3] = b; pts[f.4] = d; pts[f.5] = e
        }
        pts[.thumbCMC] = P(-0.35, 0.15)
        pts[.thumbMP] = P(-0.50, 0.40)
        pts[.thumbIP] = P(-0.60, 0.62)
        // Ponta do polegar a `pinch` palmas da ponta do indicador, do lado do polegar.
        let tx = -0.96 * c + 0.28 * s, ty = -0.96 * s - 0.28 * c
        pts[.thumbTip] = CGPoint(x: indexTip.x + h.pinch * h.palm * tx, y: indexTip.y + h.pinch * h.palm * ty)
        // Ordem FIXA das juntas (a ordem de um Dictionary muda de instância para instância: a simulação deixava de
        // ser reprodutível).
        for j in HandJoint.allCases {
            guard let p = pts[j] else { continue }
            pts[j] = CGPoint(x: p.x + common.dx + sigma * 0.85 * rng.n(), y: p.y + common.dy + sigma * 0.85 * rng.n())
        }
        return HandSample(points: pts, time: time)
    }
}

// MARK: - Perfis e métricas

enum Profile: Int, CaseIterable, Sendable {
    case social, video, research, biomech

    var title: String {
        switch self {
        case .social: "Redes sociais / Web"
        case .video: "Edição de vídeo / Timeline"
        case .research: "Pesquisa / Texto"
        case .biomech: "Estresse biomecânico / HW"
        }
    }

    var sessions: Int {
        switch self {
        case .social: 15_000
        case .video: 15_000
        case .research: 10_000
        case .biomech: 10_000
        }
    }
}

struct Metrics: Sendable {
    var sessions = 0, frames = 0, minFrames = Int.max, maxFrames = 0, truncated = 0, stale = 0
    var steps = 0, stepNs: UInt64 = 0, maxStepNs: UInt64 = 0, stepsOver3ms = 0
    var jitterSession: [Double] = []
    var jitterSumSq = 0.0, jitterN = 0
    /// Só os usuários com TREMOR ESSENCIAL (0,010–0,030 palma, 8–12 Hz): "mão que treme" (pedido dela, 02/12/2026).
    var shakySumSq = 0.0, shakyN = 0, shakySession: [Double] = []
    var shakyRMS: Double { shakyN > 0 ? (shakySumSq / Double(shakyN)).squareRoot() : 0 }
    var clicksIntended = 0, clicksRegistered = 0, clickDrift: [Double] = [], clickTargets = 0, clickHits = 0
    var clicksBecameDrag = 0
    var phantomDowns = 0, phantomSessions = 0, negativeSessions = 0
    var compoundIntended = 0, compoundHit = 0, compoundDouble = 0
    var compoundFalseSessions = 0, compoundFalseFires = 0, compoundNegativeTrials = 0
    var dragsIntended = 0, dragsCompleted = 0, releaseJump: [Double] = [], dragFinalErr: [Double] = []
    var reachAttempts = 0, reachFails = 0, reachTime: [Double] = []
    var reentries = 0, reentryMaxJump: [Double] = [], reentryEarlyMoves = 0
    var fpsSeen = Set<Int>()
    var notes: [String] = []

    mutating func merge(_ o: Metrics) {
        sessions += o.sessions; frames += o.frames; minFrames = min(minFrames, o.minFrames); maxFrames = max(maxFrames, o.maxFrames)
        truncated += o.truncated; stale += o.stale
        steps += o.steps; stepNs += o.stepNs; maxStepNs = max(maxStepNs, o.maxStepNs); stepsOver3ms += o.stepsOver3ms
        jitterSession += o.jitterSession; jitterSumSq += o.jitterSumSq; jitterN += o.jitterN
        shakySumSq += o.shakySumSq; shakyN += o.shakyN; shakySession += o.shakySession
        clicksIntended += o.clicksIntended; clicksRegistered += o.clicksRegistered; clickDrift += o.clickDrift
        clickTargets += o.clickTargets; clickHits += o.clickHits; clicksBecameDrag += o.clicksBecameDrag
        phantomDowns += o.phantomDowns; phantomSessions += o.phantomSessions; negativeSessions += o.negativeSessions
        compoundIntended += o.compoundIntended; compoundHit += o.compoundHit; compoundDouble += o.compoundDouble
        compoundFalseSessions += o.compoundFalseSessions; compoundFalseFires += o.compoundFalseFires
        compoundNegativeTrials += o.compoundNegativeTrials
        dragsIntended += o.dragsIntended; dragsCompleted += o.dragsCompleted; releaseJump += o.releaseJump; dragFinalErr += o.dragFinalErr
        reachAttempts += o.reachAttempts; reachFails += o.reachFails; reachTime += o.reachTime
        reentries += o.reentries; reentryMaxJump += o.reentryMaxJump; reentryEarlyMoves += o.reentryEarlyMoves
        fpsSeen.formUnion(o.fpsSeen)
        if notes.count < 40 { notes += o.notes.prefix(40 - notes.count) }
    }

    static func pct(_ v: [Double], _ q: Double) -> Double {
        guard !v.isEmpty else { return .nan }
        let s = v.sorted()
        return s[min(s.count - 1, Int(Double(s.count - 1) * q))]
    }

    var jitterRMS: Double { jitterN > 0 ? (jitterSumSq / Double(jitterN)).squareRoot() : 0 }
    var clickDriftOK: Double { clickDrift.isEmpty ? 1 : Double(clickDrift.filter { $0 < 1.5 }.count) / Double(clickDrift.count) }
    /// Cliques pedidos que saíram limpos (registrados, sem virar arrasto, deriva < 1,5 px).
    var clickSuccess: Double { clicksIntended > 0 ? Double(clickDrift.filter { $0 < 1.5 }.count) / Double(clicksIntended) : 1 }
    var compoundAccuracy: Double { compoundIntended > 0 ? Double(compoundHit) / Double(compoundIntended) : 1 }
    var compoundFPRate: Double { sessions > 0 ? Double(compoundFalseSessions) / Double(sessions) : 0 }
    var meanStepMs: Double { steps > 0 ? Double(stepNs) / Double(steps) / 1e6 : 0 }
}

// MARK: - Sessão

struct SimUser {
    var kp: Double
    var visualDelay: Double
    var motorNoise: Double
    var noiseScale: Double
    var tremorAmp: Double        // palmas
    var tremorFreq: Double
    var tremorPhase: Double
    var tremorDir: CGVector
    var dipMaxPx: Double
    var restPinch: Double
}

final class SimSession {
    enum Mode { case still, track(CGPoint, Double, Double), velocity(CGVector) }

    let profile: Profile
    var rng: SimRNG
    var engine: AirGestureEngine
    let layout: DisplayLayout
    let config: AirGestureConfig
    var user: SimUser
    var hand: HandState
    var handVel = CGVector.zero          // palmas/s no sentido da TELA (x direita, y baixo)
    var mode: Mode = .still
    var t = 0.0
    var lastDt = 1.0 / 30
    var frames = 0
    let maxFrames = 400
    var truncated = false
    // Hardware
    var fps: Double
    var dynamicFPS: Bool
    var nextFpsSwitch = 0.0
    var dropBurstChance = 0.0
    var dropLeft = 0
    var lowConfChance = 0.0
    var lowConfUntil = -1.0
    var visible = true
    var fatigueStart = 0.0
    var fatigue = false
    // Registro
    var history: [(t: Double, p: CGPoint)] = []
    var m = Metrics()
    var events: [CursorEvent] = []
    var pinchWindow = false
    var compoundWindow = false
    var down: CGPoint?, up: CGPoint?, dragged = false, extraDowns = 0
    var compoundFires = 0
    var unexpectedCompound = 0
    var phantom = 0
    var isNegativeSession = true
    var trace: ((String) -> Void)?

    let seedLabel: String

    init(profile: Profile, seed: UInt64, config: AirGestureConfig) {
        self.profile = profile
        seedLabel = "\(profile.rawValue):\(seed & 0xffff_ffff)"
        rng = SimRNG(seed)
        self.config = config
        // Dois monitores: principal 1512×982 e um externo à direita, mais alto, começando acima (y negativo).
        layout = DisplayLayout(displays: [CGRect(x: 0, y: 0, width: 1512, height: 982),
                                          CGRect(x: 1512, y: -300, width: 2560, height: 1440)])
        let biomech = profile == .biomech
        let essential = biomech && rng.chance(0.5)
        user = SimUser(kp: rng.u(2.0, 3.0), visualDelay: rng.u(0.09, 0.14), motorNoise: rng.u(0.04, 0.12),
                       noiseScale: biomech ? rng.u(0.8, 1.5) : rng.u(0.5, 1.1),
                       tremorAmp: essential ? rng.u(0.010, 0.030) : rng.u(0.002, biomech ? 0.012 : 0.008),
                       tremorFreq: rng.u(8, 12), tremorPhase: rng.u(0, 2 * .pi), tremorDir: .zero,
                       dipMaxPx: biomech ? rng.u(6, 14) : rng.u(1, 8), restPinch: rng.u(0.6, 0.9))
        let a = rng.u(0, 2 * .pi)
        user.tremorDir = CGVector(dx: cos(a), dy: sin(a))
        let palm = rng.u(0.085, 0.22)     // ~90 cm … ~35 cm
        hand = HandState(wrist: CGPoint(x: rng.u(0.35, 0.65), y: rng.u(0.15, 0.4)), palm: palm, roll: rng.u(-0.35, 0.35),
                         curls: .pointing, pinch: user.restPinch)
        dynamicFPS = biomech
        let fpsChoices: [Double] = [30, 60, 120]
        fps = biomech ? 30 : fpsChoices[rng.i(0, 2)]
        if biomech { dropBurstChance = 0.012; lowConfChance = 0.01 }
        if profile == .video { fatigue = true; fatigueStart = rng.u(0, 60) }
        let start = CGPoint(x: rng.u(200, 1300), y: rng.u(150, 850))
        engine = AirGestureEngine(config: config, layout: layout, cursor: start)
    }

    // MARK: Quadro

    var budget: Double { Double(maxFrames) / fps }

    var tremorScale: Double {
        guard fatigue else { return 1 }
        let elapsed = fatigueStart + t
        return min(3, 1 + 1.5 * max(0, elapsed - 20) / 20)   // fadiga: tremor cresce depois de 20 s seguidos
    }

    func delayedCursor() -> CGPoint {
        let target = t - user.visualDelay
        var best = history.first?.p ?? engine.cursor
        for h in history.reversed() where h.t <= target { best = h.p; break }
        return best
    }

    @discardableResult
    func frame() -> Bool {
        guard frames < maxFrames else { truncated = true; return false }
        if dynamicFPS, t >= nextFpsSwitch {
            fps = [30.0, 60, 120][rng.i(0, 2)]
            nextFpsSwitch = t + rng.u(0.3, 1.5)
        }
        let nominal = 1 / fps
        let dt = min(max(nominal + rng.n() * 0.0004, nominal * 0.6), nominal * 1.4)
        t += dt; lastDt = dt
        m.fpsSeen.insert(Int(fps))

        // Controle do usuário (velocidade da mão em palmas/s na tela).
        switch mode {
        case .still:
            let k = exp(-dt / 0.05)
            handVel = CGVector(dx: handVel.dx * k, dy: handVel.dy * k)
        case .track(let target, let tol, let vmax):
            let seen = delayedCursor()
            let ex = target.x - seen.x, ey = target.y - seen.y, e = hypot(ex, ey)
            var vx = 0.0, vy = 0.0
            if e > tol * 0.5 {
                let g = min(user.kp * e, vmax) / e
                vx = ex * g / config.gainPxPerPalm * (1 + user.motorNoise * rng.n())
                vy = ey * g / config.gainPxPerPalm * (1 + user.motorNoise * rng.n())
            }
            let k = 1 - exp(-dt / 0.07)
            handVel = CGVector(dx: handVel.dx + (vx - handVel.dx) * k, dy: handVel.dy + (vy - handVel.dy) * k)
        case .velocity(let v):
            handVel = v
        }
        hand.wrist.x -= handVel.dx * hand.palm * dt     // direita na tela = x da imagem diminuindo (sem espelho)
        hand.wrist.y -= handVel.dy * hand.palm * dt     // para baixo na tela = y do Vision diminuindo
        hand.dipProgress = HandRender.dipProgress(ratio: hand.pinch)

        // Hardware: confiança, perda de quadros.
        if lowConfChance > 0, t > lowConfUntil, rng.chance(lowConfChance) { lowConfUntil = t + rng.u(0.2, 1.0) }
        let conf: Float = t < lowConfUntil ? Float(rng.u(0.35, 0.65)) : Float(rng.u(0.82, 0.97))
        if dropBurstChance > 0, dropLeft == 0, rng.chance(dropBurstChance) { dropLeft = rng.i(1, 4) }
        var sample: HandSample?
        if visible, dropLeft == 0 {
            let amp = user.tremorAmp * tremorScale * hand.palm
            let ph = 2 * .pi * user.tremorFreq * t + user.tremorPhase
            let tr = amp * (sin(ph) + 0.25 * sin(2 * ph + 1.3))
            let sigma = user.noiseScale * (0.0004 + 0.012 * hand.palm) * (1 + 1.5 * (1 - Double(conf)))
            let common = CGVector(dx: user.tremorDir.dx * tr + sigma * 0.5 * rng.n(), dy: user.tremorDir.dy * tr + sigma * 0.5 * rng.n())
            sample = HandRender.sample(hand, time: t, sigma: sigma, common: common, rng: &rng)
        } else if dropLeft > 0 { dropLeft -= 1 }

        let f = AirHandFrame(time: t, sample: sample, confidence: sample == nil ? 0 : conf)
        events.removeAll(keepingCapacity: true)
        let t0 = DispatchTime.now().uptimeNanoseconds
        engine.step(f) { events.append($0) }
        let ns = DispatchTime.now().uptimeNanoseconds &- t0
        m.steps += 1; m.stepNs &+= ns; m.maxStepNs = max(m.maxStepNs, ns)
        if ns > 3_000_000 { m.stepsOver3ms += 1 }
        for e in events { record(e) }
        if let tr = trace {
            let r = sample.flatMap { s -> Double? in guard let a = s.p(.thumbTip), let b = s.p(.indexTip), let pl = s.palmSize else { return nil }; return Double(hypot(a.x - b.x, a.y - b.y) / pl) }
            tr(String(format: "t=%.3f fps=%3.0f conf=%.2f ratio=%.2f phase=%@ eng=%d cur=(%.1f,%.1f) hv=(%.2f,%.2f) spd=%.2f stage=%d hand=%@ open=%.2f lk=%d int=%.2f spr=%.4f nz=%.4f %@",
                      t, fps, Double(f.confidence), r ?? -1, "\(engine.phase)", engine.engaged ? 1 : 0, engine.cursor.x, engine.cursor.y,
                      handVel.dx, handVel.dy, engine.handSpeed, engine.compound.live.stage, engine.compound.live.hand.rawValue,
                      Double(engine.compound.live.openness), engine.restLocked ? 1 : 0, engine.intentSpeed, engine.tremorSpread, engine.pathNoise, events.map { "\($0)" }.joined(separator: " ")))
        }
        history.append((t, engine.cursor))
        if history.count > 128 { history.removeFirst(history.count - 96) }
        frames += 1
        return true
    }

    func record(_ e: CursorEvent) {
        switch e {
        case .move: break
        case .leftDown(let p):
            if pinchWindow { if down == nil { down = p } else { extraDowns += 1 } } else { phantom += 1 }
        case .leftUp(let p):
            if pinchWindow { up = p }
        case .leftDragged:
            if pinchWindow { dragged = true }
        case .compound:
            if compoundWindow { compoundFires += 1 } else { unexpectedCompound += 1 }
        }
    }

    // MARK: Ações

    @discardableResult
    func run(_ dur: Double, mode md: Mode, curls: Curls? = nil, pinch: Double? = nil,
             each: (() -> Void)? = nil) -> Bool {
        mode = md
        let c0 = hand.curls, p0 = hand.pinch, start = t
        while t - start < dur {
            let k0 = min(max((t - start) / max(dur, 1e-6), 0), 1)
            let k = k0 * k0 * (3 - 2 * k0)
            if let c = curls { hand.curls = Curls.lerp(c0, c, k) }
            if let p = pinch { hand.pinch = p0 + (p - p0) * k }
            guard frame() else { return false }
            each?()
        }
        if let c = curls { hand.curls = c }
        if let p = pinch { hand.pinch = p }
        return true
    }

    /// Deslocamento com perfil de jerk mínimo (palmas, sentido da tela) em `dur` s.
    @discardableResult
    func minJerk(_ d: CGVector, dur: Double, curls: Curls? = nil, each: ((Double) -> Void)? = nil) -> Bool {
        let start = t, c0 = hand.curls
        while t - start < dur {
            let tau = min(max((t - start) / dur, 0), 1)
            each?(tau)
            let ds = 30 * tau * tau * (1 - tau) * (1 - tau)
            mode = .velocity(CGVector(dx: d.dx * ds / dur, dy: d.dy * ds / dur))
            if let c = curls { hand.curls = Curls.lerp(c0, c, min(1, tau * 1.5)) }
            guard frame() else { return false }
        }
        mode = .still
        return true
    }

    func enter() -> Bool {
        run(rng.u(0.25, 0.4), mode: .still)
    }

    /// Alcance como gente faz: um movimento PLANEJADO (jerk mínimo, duração pela lei de Fitts, erro de ~8% na
    /// amplitude e ~4° na direção, usando um modelo interno da curva balística) e depois correções vendo o cursor.
    func reach(_ target: CGPoint, tol: Double, vmax: Double, timeout: Double) -> Bool {
        m.reachAttempts += 1
        let start = t
        let ex = target.x - engine.cursor.x, ey = target.y - engine.cursor.y, D = hypot(ex, ey)
        if D > tol * 2 {
            let T = min(0.25 + 0.11 * log2(D / max(tol * 2, 4) + 1), max(0.3, D / vmax * 1.875))
            var palms = D / config.gainPxPerPalm
            for _ in 0..<4 { palms = D / (config.gainPxPerPalm * config.ballisticFactor(palms * 1.875 / T * 0.8)) }
            palms *= 1 + 0.08 * rng.n()
            let ang = atan2(ey, ex) + 0.07 * rng.n()
            guard minJerk(CGVector(dx: palms * cos(ang), dy: palms * sin(ang)), dur: T) else { return false }
        }
        // Correções em SUBMOVIMENTOS discretos (como gente faz): espera o atraso visual, olha o erro e, se ainda
        // fora, faz um novo movimento curto de jerk mínimo do tamanho do erro (com erro de amplitude/direção).
        mode = .still
        var settled = 0.0, lastMoveEnd = t
        while true {
            guard frame() else { return false }
            let seen = delayedCursor()
            let e = hypot(target.x - seen.x, target.y - seen.y)
            let sp = hypot(handVel.dx, handVel.dy)
            if e < tol, sp < 0.06 { settled += lastDt } else { settled = 0 }
            if settled >= 0.12 { m.reachTime.append(t - start); mode = .still; return true }
            if e >= tol, t - lastMoveEnd >= user.visualDelay + 0.05 {
                let ex = target.x - seen.x, ey = target.y - seen.y
                let Tm = min(0.15 + 0.08 * log2(e / max(tol, 1) + 1), 0.4)
                var palms = e / (config.gainPxPerPalm * config.ballisticFactor(e / config.gainPxPerPalm * 1.875 / Tm * 0.8))
                palms *= 1 + 0.12 * rng.n()
                let ang = atan2(ey, ex) + 0.12 * rng.n()
                guard minJerk(CGVector(dx: palms * cos(ang), dy: palms * sin(ang)), dur: Tm) else { return false }
                lastMoveEnd = t
            }
            if t - start > timeout {
                m.reachFails += 1; mode = .still
                return false
            }
        }
    }

    /// Mão parada; mede o tremor do cursor depois de 0,15 s.
    func holdStill(_ dur: Double, measure: Bool) -> Bool {
        let start = t
        var pts: [CGPoint] = []
        trace?("HOLD begin measure=\(measure)")
        let ok = run(dur, mode: .still) {
            if measure, self.t - start >= 0.15 { pts.append(self.engine.cursor) }
        }
        trace?("HOLD end")
        if measure, pts.count >= 5 {
            let mx = pts.map(\.x).reduce(0, +) / Double(pts.count), my = pts.map(\.y).reduce(0, +) / Double(pts.count)
            let ss = pts.map { ($0.x - mx) * ($0.x - mx) + ($0.y - my) * ($0.y - my) }.reduce(0, +)
            m.jitterSumSq += ss; m.jitterN += pts.count
            m.jitterSession.append((ss / Double(pts.count)).squareRoot())
            if user.tremorAmp >= 0.010 {
                m.shakySumSq += ss; m.shakyN += pts.count; m.shakySession.append((ss / Double(pts.count)).squareRoot())
            }
            if (ss / Double(pts.count)).squareRoot() > 2 { m.notes.append(String(format: "tremor %.1f %@", (ss / Double(pts.count)).squareRoot(), seedLabel)) }
        }
        return ok
    }

    func setDip() {
        let px = rng.u(0.3, 1) * user.dipMaxPx
        let ang = rng.u(-0.7, 0.7)          // para baixo na tela ± 40°
        let sx = sin(ang), sy = cos(ang)
        let norm = px / config.gainPxPerPalm * hand.palm
        hand.dipVector = CGVector(dx: -sx * norm, dy: -sy * norm)   // tela → imagem (espelho, y invertido)
    }

    /// Clique por pinça (fecha, segura, abre). Devolve (down, up, arrastou).
    func pinchClick(hold: Double, target: CGRect?) -> Bool {
        setDip()
        let aim = engine.cursor
        pinchWindow = true; down = nil; up = nil; dragged = false; extraDowns = 0
        trace?("CLICK begin aim=\(aim)")
        let closed = rng.u(0.04, 0.14)
        // Sessão que acaba (limite de quadros) no meio do clique não conta como clique pretendido.
        guard run(rng.u(0.08, 0.22), mode: .still, pinch: closed),
              run(hold, mode: .still),
              run(rng.u(0.08, 0.20), mode: .still, pinch: user.restPinch),
              run(0.2, mode: .still) else { pinchWindow = false; return false }
        pinchWindow = false
        m.clicksIntended += 1
        if let d = down, let u = up {
            m.clicksRegistered += 1
            if dragged { m.clicksBecameDrag += 1 }
            let drift = max(hypot(d.x - aim.x, d.y - aim.y), hypot(u.x - d.x, u.y - d.y))
            m.clickDrift.append(dragged ? max(drift, 99) : drift)
            if dragged || drift >= 1.5 { m.notes.append(String(format: "deriva %.1f%@ %@", drift, dragged ? " (arrasto)" : "", seedLabel)) }
            if let r = target {
                m.clickTargets += 1
                if r.contains(d), r.contains(u) { m.clickHits += 1 }
            }
        } else {
            if target != nil { m.clickTargets += 1 }
            m.notes.append("nao-registrado \(down == nil ? "semDown" : "semUp") \(seedLabel)")
        }
        return true
    }

    func pinchDrag(to target: CGPoint, vmax: Double, timeout: Double) -> Bool {
        setDip()
        pinchWindow = true; down = nil; up = nil; dragged = false
        m.dragsIntended += 1
        guard run(rng.u(0.08, 0.2), mode: .still, pinch: rng.u(0.04, 0.12)),
              run(rng.u(0.08, 0.2), mode: .still) else { pinchWindow = false; return false }
        guard reach(target, tol: 2.5, vmax: vmax, timeout: timeout) else { pinchWindow = false; return false }
        guard run(rng.u(0.12, 0.3), mode: .still) else { pinchWindow = false; return false }
        let before = engine.cursor
        guard run(rng.u(0.08, 0.2), mode: .still, pinch: user.restPinch), run(0.2, mode: .still) else { pinchWindow = false; return false }
        pinchWindow = false
        if let d = down, let u = up, dragged {
            _ = d
            m.dragsCompleted += 1
            m.releaseJump.append(hypot(u.x - before.x, u.y - before.y))
            m.dragFinalErr.append(hypot(u.x - target.x, u.y - target.y))
        }
        return true
    }

    /// Mão aberta → punho → empurrão para a direita (intencional) ou variações que NÃO podem disparar.
    enum CompoundKind { case intended, abortHesitate, fistNoThrow, throwLeft, pointingThrow, slowFistRight, conversationalNear }

    /// Gente espera o cursor "acordar" antes de gesticular para ele (o portão anti-Midas ignora o que vem antes).
    func waitEngaged(max limit: Double = 1.5) -> Bool {
        let start = t
        while !engine.engaged, t - start < limit { guard frame() else { return false } }
        return true
    }

    func compound(_ kind: CompoundKind) -> Bool {
        guard waitEngaged() else { return false }
        let intended = kind == .intended
        if intended { m.compoundIntended += 1; isNegativeSession = false } else { m.compoundNegativeTrials += 1 }
        compoundWindow = intended
        compoundFires = 0
        defer { compoundWindow = false }
        let fistPinch = rng.u(0.34, 0.6)
        guard run(rng.u(0.08, 0.15), mode: .still, curls: .open, pinch: 0.9),
              run(kind == .conversationalNear ? rng.u(0.16, 0.5) : rng.u(0.17, 0.35), mode: .still) else { return false }
        let vAng = rng.u(-0.32, 0.32)
        switch kind {
        case .intended, .abortHesitate, .throwLeft, .slowFistRight, .conversationalNear, .fistNoThrow:
            guard run(rng.u(0.07, 0.14), mode: .still, curls: .fist, pinch: fistPinch) else { return false }
        case .pointingThrow:
            guard run(rng.u(0.07, 0.14), mode: .still, curls: .pointing, pinch: user.restPinch) else { return false }
        }
        guard run(rng.u(0, 0.05), mode: .still) else { return false }
        switch kind {
        case .intended:
            let d = rng.u(1.0, 2.0), dur = rng.u(0.14, 0.26)
            guard minJerk(CGVector(dx: d * cos(vAng), dy: d * sin(vAng)), dur: dur) else { return false }
        case .pointingThrow:
            let d = rng.u(1.0, 2.0), dur = rng.u(0.14, 0.26)
            guard minJerk(CGVector(dx: d * cos(vAng), dy: d * sin(vAng)), dur: dur) else { return false }
        case .abortHesitate:
            guard minJerk(CGVector(dx: rng.u(0.15, 0.35), dy: 0), dur: 0.1),
                  run(0.2, mode: .still) else { return false }
            if rng.chance(0.5) {
                guard minJerk(CGVector(dx: -rng.u(0.3, 0.6), dy: 0), dur: rng.u(0.15, 0.3)) else { return false }
            } else {
                guard run(rng.u(0.08, 0.15), mode: .still, curls: .open, pinch: 0.9) else { return false }
            }
        case .fistNoThrow:
            guard run(rng.u(0.5, 1.0), mode: .still) else { return false }
        case .throwLeft:
            let d = rng.u(1.0, 2.0), dur = rng.u(0.14, 0.26)
            guard minJerk(CGVector(dx: -d * cos(vAng), dy: d * sin(vAng)), dur: dur) else { return false }
        case .slowFistRight:
            guard minJerk(CGVector(dx: rng.u(0.4, 0.9), dy: 0), dur: rng.u(0.6, 1.0)) else { return false }
        case .conversationalNear:
            // Batida de conversa: punho e mão para o lado, pico ≤ ~3,3 palmas/s.
            let d = rng.u(0.3, 0.8)
            guard minJerk(CGVector(dx: d, dy: rng.u(-0.2, 0.2)), dur: d * 1.875 / rng.u(2.0, 3.3)) else { return false }
        }
        guard run(rng.u(0.25, 0.4), mode: .still) else { return false }
        guard run(0.15, mode: .still, curls: .pointing, pinch: user.restPinch), run(0.2, mode: .still) else { return false }
        if intended {
            if compoundFires >= 1 { m.compoundHit += 1 } else { m.notes.append("composto-perdido \(seedLabel)") }
            if compoundFires > 1 { m.compoundDouble += 1 }
        }
        return true
    }

    /// Gesticulação de conversa (não pode clicar nem minimizar).
    func converse(_ dur: Double) -> Bool {
        let end = t + dur
        while t < end {
            let poses: [Curls] = [.open, .pointing, .relaxed, .relaxed, .twoFingers]
            let pose = poses[rng.i(0, poses.count - 1)]
            let a = rng.u(0, 2 * .pi), d = rng.u(0.3, 1.2), v = rng.u(1.5, 3.0)
            let moveDur = d * 1.875 / v
            // Encosta o polegar no indicador NO MEIO do movimento (40–120 ms).
            let contact = rng.chance(0.35)
            let pinchTarget = rng.u(0.3, 0.9)
            guard run(rng.u(0.05, 0.12), mode: .still, curls: pose, pinch: pinchTarget) else { return false }
            if contact {
                // Um único movimento; o toque cai no trecho rápido do meio (não numa parada entre segmentos).
                let p0 = hand.pinch, pc = rng.u(0.1, 0.2)
                let w = min(0.3, max(rng.u(0.04, 0.12), moveDur * 0.2) / moveDur)
                let a0 = 0.5 - w / 2
                guard minJerk(CGVector(dx: d * cos(a), dy: d * sin(a)), dur: moveDur, each: { tau in
                    self.hand.pinch = (tau >= a0 && tau <= a0 + w) ? pc : p0
                }) else { return false }
                hand.pinch = p0
            } else {
                guard minJerk(CGVector(dx: d * cos(a), dy: d * sin(a)), dur: moveDur) else { return false }
            }
            guard run(rng.u(0.05, 0.25), mode: .still) else { return false }
        }
        return run(0.2, mode: .still, curls: .pointing, pinch: user.restPinch)
    }

    /// Mão sai da câmera e volta em outro lugar.
    func exitAndReturn() -> Bool {
        let gone = rng.u(0.3, 1.5)
        visible = false
        guard run(gone, mode: .still) else { visible = true; return false }
        hand.wrist.x = min(max(hand.wrist.x + rng.u(-0.25, 0.25), 0.2), 0.8)
        hand.wrist.y = min(max(hand.wrist.y + rng.u(-0.15, 0.15), 0.1), 0.6)
        visible = true
        m.reentries += 1
        let before = engine.cursor
        let back = t
        var maxJump = 0.0, early = false
        // A mão reaparece PARADA em outro lugar da imagem: qualquer pulo do cursor aqui é defeito (só tremor vale).
        guard run(0.3, mode: .still) else { return false }
        for h in history where h.t > back {
            maxJump = max(maxJump, hypot(h.p.x - before.x, h.p.y - before.y))
            if gone > config.reengageAfter, h.t - back < config.engageHold * 0.9, hypot(h.p.x - before.x, h.p.y - before.y) > 0.01 { early = true }
        }
        m.reentryMaxJump.append(maxJump)
        if early { m.reentryEarlyMoves += 1 }
        // E volta a usar: anda até um ponto e clica num campo de busca.
        return clickTask(size: CGSize(width: 300, height: 32))
    }

    func scroll() -> Bool {
        guard run(0.12, mode: .still, curls: .twoFingers) else { return false }
        let n = rng.i(2, 5)
        for _ in 0..<n {
            let d = rng.u(0.3, 0.8) * (rng.chance(0.5) ? 1 : -1)
            guard minJerk(CGVector(dx: rng.u(-0.05, 0.05), dy: d), dur: abs(d) * 1.875 / rng.u(1.0, 3.0)),
                  run(rng.u(0.05, 0.2), mode: .still) else { return false }
        }
        return run(0.15, mode: .still, curls: .pointing)
    }

    // MARK: Roteiros por perfil

    func randomPoint(margin: Double = 60) -> CGPoint {
        let r = layout.displays[rng.chance(0.8) ? 0 : 1]
        return CGPoint(x: rng.u(r.minX + margin, r.maxX - margin), y: rng.u(r.minY + margin, r.maxY - margin))
    }

    func nearTarget(maxDist: Double) -> CGPoint {
        let a = rng.u(0, 2 * .pi), d = rng.u(60, maxDist)
        return layout.clamp(CGPoint(x: engine.cursor.x + d * cos(a), y: engine.cursor.y + d * sin(a)))
    }

    func clickTask(size: CGSize, hold: ClosedRange<Double> = 0.05...0.2) -> Bool {
        let maxDist = min(700, 150 * budget)
        let c = nearTarget(maxDist: maxDist)
        let rect = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
        let tol = min(size.width, size.height) * 0.25
        guard reach(c, tol: max(2.5, tol), vmax: 1500, timeout: min(3, budget * 0.6)) else { return true }
        guard holdStill(rng.u(0.3, 0.55), measure: true) else { return false }
        return pinchClick(hold: rng.u(hold.lowerBound, hold.upperBound), target: rect)
    }

    func dragTask(minLen: Double, maxLen: Double, vmax: Double, horizontal: Bool) -> Bool {
        let start = nearTarget(maxDist: min(400, 150 * budget))
        guard reach(start, tol: 3, vmax: 1500, timeout: min(2.5, budget * 0.35)) else { return true }
        guard holdStill(rng.u(0.25, 0.4), measure: true) else { return false }
        let room = max(budget - (t + 1.6), 0.3)
        let len = min(rng.u(minLen, maxLen), max(minLen * 0.5, room * vmax * 0.5))
        let a = horizontal ? (rng.chance(0.5) ? 0 : .pi) : rng.u(0, 2 * .pi)
        let end = layout.clamp(CGPoint(x: engine.cursor.x + len * cos(a), y: engine.cursor.y + len * sin(a)))
        return pinchDrag(to: end, vmax: vmax, timeout: max(room, 1))
    }

    func runScript() {
        guard enter() else { return finish() }
        switch profile {
        case .social:
            let r = rng.u()
            if r < 0.35 { _ = clickTask(size: CGSize(width: 24, height: 24)) }
            else if r < 0.50 { _ = clickTask(size: CGSize(width: 120, height: 28)) }
            else if r < 0.65 { _ = scroll() }
            else if r < 0.85 { _ = compound(.intended) }
            else {
                let k: [CompoundKind] = [.abortHesitate, .abortHesitate, .fistNoThrow, .throwLeft, .pointingThrow, .slowFistRight]
                _ = compound(k[rng.i(0, k.count - 1)])
            }
        case .video:
            let r = rng.u()
            if r < 0.40 { _ = dragTask(minLen: 20, maxLen: 150, vmax: rng.u(15, 60), horizontal: true) }
            else if r < 0.70 { _ = clickTask(size: CGSize(width: 60, height: 40), hold: 0.5...min(2.0, max(0.6, budget - 2.2))) }
            else { _ = clickTask(size: CGSize(width: 24, height: 24)) }
        case .research:
            let r = rng.u()
            if r < 0.35 { _ = dragTask(minLen: 200, maxLen: 700, vmax: rng.u(300, 600), horizontal: true) }
            else if r < 0.60 { _ = clickTask(size: CGSize(width: 300, height: 32)) }
            else if r < 0.85 {
                if rng.chance(0.3) { _ = compound(.conversationalNear) }
                _ = converse(rng.u(1.0, min(5.0, budget - 1.0)))
            } else { _ = exitAndReturn() }
        case .biomech:
            let r = rng.u()
            if r < 0.35 { _ = clickTask(size: CGSize(width: 24, height: 24)) }
            else if r < 0.60 { _ = holdStill(rng.u(0.6, 1.2), measure: true); _ = pinchClick(hold: rng.u(0.05, 0.2), target: nil) }
            else if r < 0.80 { _ = dragTask(minLen: 40, maxLen: 300, vmax: rng.u(80, 400), horizontal: false) }
            else if r < 0.90 { _ = compound(.intended) }
            else { _ = converse(rng.u(1.0, min(3.0, budget - 1.0))) }
        }
        finish()
    }

    func finish() {
        while frames < 150, frame() {}
        m.sessions = 1
        m.frames = frames; m.minFrames = frames; m.maxFrames = frames
        m.truncated = truncated ? 1 : 0
        m.stale = engine.staleFrames
        m.phantomDowns = phantom
        if phantom > 0 { m.phantomSessions = 1; m.notes.append("fantasma \(seedLabel)") }
        if isNegativeSession { m.negativeSessions = 1 }
        if unexpectedCompound > 0 { m.compoundFalseSessions = 1; m.compoundFalseFires = unexpectedCompound }
    }
}
