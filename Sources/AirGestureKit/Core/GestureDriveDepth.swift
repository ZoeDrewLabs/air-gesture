import CoreGraphics
import Foundation

// MARK: - Gestos de profundidade (eixo Z virtual) — 02/12/2026, pedido dela
//
// A câmera do Mac não mede distância: a "profundidade" é o TAMANHO APARENTE DA PALMA (perto = maior). Esse tamanho
// também muda quando a mão gira (B86/B88), então o gesto exige a mudança de tamanho dentro de `window` (1,5 s: cabe
// o atraso humano) e confirmada em `confirmFrames` quadros seguidos. A mão PODE andar de lado (pedido dela).
//   • punho + AFASTAR da tela (palma encolhe `fistPull`) = ⌘M.
// O zoom pela pinça para a frente/trás saiu em 03/12/2026: o único zoom é o das duas mãos (`TwoHandZoom`, pedido dela).
// Pura e determinística. Chave `NOAHGestureDepth` (padrão ligado).
struct DepthGestureDetector: Sendable {
    enum Event: Equatable, Sendable { case showDesktop }
    enum Hold: Equatable, Sendable { case none, fist }

    /// Punho afastando: palma até esta fração do tamanho inicial.
    var fistPull: CGFloat = 0.8
    /// A mudança tem que acontecer dentro deste tempo desde a referência (s).
    var window: TimeInterval = 1.5
    var confirmFrames = 3
    var fistCooldown: TimeInterval = 1.5

    private var hold: Hold = .none
    private var holdSince: TimeInterval?
    /// Janela DESLIZANTE de `window` s: compara o agora com o maior/menor tamanho dela (movimento lento ou que começa
    /// atrasado não se perde, como aconteceria com uma referência fixa).
    private var samples: [(t: TimeInterval, size: CGFloat, center: CGPoint)] = []
    private var streak = 0
    private var streakDir = 0
    private var lastFire: TimeInterval = -10
    private var history: [CGFloat] = []

    init() {}

    mutating func reset() { hold = .none; holdSince = nil; samples.removeAll(); streak = 0; streakDir = 0; history.removeAll() }

    /// `palm` = tamanho da palma no quadro; `center` = centro da palma (0…1 da imagem).
    mutating func update(hold h: Hold, palm: CGFloat?, center: CGPoint?, at t: TimeInterval) -> Event? {
        guard h != .none, let palm, palm > 0.01, let center else { reset(); return nil }
        if h != hold { reset(); hold = h; holdSince = t }
        // Mediana de 3 quadros: um quadro com a palma mal lida não conta.
        history.append(palm); if history.count > 3 { history.removeFirst() }
        let size = history.sorted()[history.count / 2]
        samples.removeAll { t - $0.t > window }
        defer { samples.append((t, size, center)) }
        guard let biggest = samples.map(\.size).max() else { return nil }
        let dir = size / biggest <= fistPull ? -1 : 0
        if dir == 0 { streak = 0; return nil }
        streak = dir == streakDir ? streak + 1 : 1
        streakDir = dir
        guard streak >= confirmFrames else { return nil }
        guard t - lastFire >= fistCooldown else { return nil }
        lastFire = t; streak = 0
        samples.removeAll()
        return .showDesktop
    }
}

// MARK: - Zoom com as DUAS mãos (02/12/2026, ideia dela; CONTÍNUO desde a mesma noite)
//
// Polegar + indicador mostrados nas duas mãos = COMEÇA o zoom. Daí em diante a sessão fica aberta: AFASTAR as mãos
// = zoom + e JUNTAR = zoom −, sem parar, a cada `step` de distância (como a pinça do trackpad), mesmo que os dedos
// relaxem no caminho. Só PARA quando ela FECHA a mão (punho em qualquer uma das mãos) ou as mãos somem por mais de
// `lostGrace` s. A mão pode subir/descer junto: vale a distância entre os pontos (meio do polegar–indicador).
struct TwoHandZoom: Sendable {
    enum Event: Equatable, Sendable { case zoomIn, zoomOut }

    /// Cada 10% a mais/a menos de distância = um passo de zoom.
    var step: CGFloat = 1.10
    /// As duas mãos na pose por isto antes de começar (s).
    var settle: TimeInterval = 0.12
    var confirmFrames = 2
    var cooldown: TimeInterval = 0.12
    var lostGrace: TimeInterval = 0.5

    private(set) var active = false
    private var since: TimeInterval?
    private var ref: CGFloat?
    private var streak = 0, streakDir = 0
    private var lastFire: TimeInterval = -10
    private var lastSeen: TimeInterval?
    private var history: [CGFloat] = []

    init() {}

    mutating func reset() { active = false; since = nil; ref = nil; streak = 0; streakDir = 0; history.removeAll(); lastSeen = nil }

    /// Polegar e indicador à mostra, médio/anelar/mínimo fechados.
    static func isThumbIndex(_ f: FingerStates?) -> Bool {
        guard let f else { return false }
        return f.thumb && f.index && !f.middle && !f.ring && !f.little
    }

    /// `posed` = as duas mãos na pose de começar; `closed` = alguma mão fechou (punho) = para.
    /// `a`/`b` = ponto de cada mão (0…1); `palm` = média das palmas.
    mutating func update(posed: Bool, closed: Bool = false, a: CGPoint?, b: CGPoint?, palm: CGFloat?, at t: TimeInterval) -> Event? {
        if closed { reset(); return nil }
        if active, let l = lastSeen, t - l > lostGrace { reset() }   // as mãos sumiram: a sessão acabou
        guard let a, let b, let palm, palm > 0.01 else {
            if active, let l = lastSeen, t - l <= lostGrace { return nil }   // piscou: segura a sessão
            reset(); return nil
        }
        lastSeen = t
        if !active {
            guard posed else { since = nil; history.removeAll(); return nil }
            if since == nil { since = t }
        }
        history.append(hypot(a.x - b.x, a.y - b.y) / palm); if history.count > 3 { history.removeFirst() }
        let d = history.sorted()[history.count / 2]
        if !active {
            guard let s = since, t - s >= settle else { return nil }
            active = true
        }
        guard let r = ref else { ref = d; return nil }
        let dir = d / r >= step ? 1 : (d / r <= 1 / step ? -1 : 0)
        if dir == 0 { streak = 0; return nil }
        streak = dir == streakDir ? streak + 1 : 1; streakDir = dir
        guard streak >= confirmFrames, t - lastFire >= cooldown else { return nil }
        lastFire = t; streak = 0; ref = d
        return dir > 0 ? .zoomIn : .zoomOut
    }
}

// MARK: - Palma aberta mostrada = atalho (02/12/2026, pedido dela: "mostrou a palma da mão aberta, F3")
//
// Palma aberta PARADA por `hold` s dispara UMA vez; só rearma quando a palma sai. Parada = o centro andou menos que
// `maxDrift` palmas (o aceno, que solta o cursor, anda muito mais e nunca dispara).
struct PalmHoldShortcut: Sendable {
    var hold: TimeInterval = 0.8
    var maxDrift: CGFloat = 0.5

    private var since: TimeInterval?
    private var start: CGPoint?
    private var fired = false

    init() {}

    mutating func reset() { since = nil; start = nil; fired = false }

    mutating func update(openPalm: Bool, center: CGPoint?, palm: CGFloat?, at t: TimeInterval) -> Bool {
        guard openPalm, let center, let palm, palm > 0.01 else { reset(); return false }
        if let s0 = start, hypot(center.x - s0.x, center.y - s0.y) / palm > maxDrift { since = t; start = center; return false }
        if since == nil { since = t; start = center }
        guard !fired, let s = since, t - s >= hold else { return false }
        fired = true
        return true
    }
}

// MARK: - Agarrar e sair RÁPIDO (02/12/2026, pedido dela: "mão aberta, fechou rapidinho, tirou da tela" = ⌘M)
//
// Mão aberta vista (≥ `openFrames` quadros) → punho em até `toFistWindow` s (bastam `fistFrames` quadros: gesto
// rápido) → a mão SOME (≥ `lostFrames` quadros sem mão) ou ENCOLHE (≤ `shrink` do tamanho no punho) em até
// `leaveWindow` s depois do último punho. Sem a mão aberta antes, não dispara (baixar a mão fechada para descansar
// não minimiza nada). Pura e determinística; números escolhidos por `Tests/GestureNodeTrain.swift` (pessoas rápidas
// e lentas, e quem só baixa a mão).
struct FistAwayDetector: Sendable {
    /// 1 quadro de mão aberta basta (simulação de 10 mil pessoas, 02/12: 2 perdia as mais rápidas).
    var openFrames = 1
    var toFistWindow: TimeInterval = 0.6
    var fistFrames = 2
    var lostFrames = 2
    var leaveWindow: TimeInterval = 0.5
    var shrink: CGFloat = 0.8
    var cooldown: TimeInterval = 1.5

    private var openCount = 0
    private var lastOpenAt: TimeInterval?
    private var fistCount = 0
    private var lastFistAt: TimeInterval?
    private var fistSize: CGFloat = 0
    private var lostCount = 0
    private var lastFire: TimeInterval = -10

    init() {}

    mutating func reset() { openCount = 0; lastOpenAt = nil; fistCount = 0; lastFistAt = nil; fistSize = 0; lostCount = 0 }

    /// `pose` nil = sem mão no quadro.
    mutating func update(pose: HandPose?, palm: CGFloat?, at t: TimeInterval) -> Bool {
        guard t - lastFire >= cooldown else { return false }
        guard let pose else {
            lostCount += 1
            if let f = lastFistAt, fistCount >= fistFrames, t - f <= leaveWindow, lostCount >= lostFrames { return fire(t) }
            if let f = lastFistAt, t - f > leaveWindow { reset() }
            return false
        }
        lostCount = 0
        switch pose {
        case .openPalm5:
            openCount += 1; lastOpenAt = t
            fistCount = 0; lastFistAt = nil; fistSize = 0
        case .fist:
            guard openCount >= openFrames, let o = lastOpenAt, t - o <= toFistWindow || lastFistAt != nil else {
                fistCount = 0; return false
            }
            fistCount += 1; lastFistAt = t
            if let p = palm { fistSize = max(fistSize, p) }
            if fistCount >= fistFrames, let p = palm, fistSize > 0, p <= fistSize * shrink { return fire(t) }
        case .other:
            // Quadro de transição (mão fechando ou saindo borrada): não quebra a sequência.
            if let f = lastFistAt, t - f > leaveWindow { reset() }
        default:
            reset()
        }
        return false
    }

    private mutating func fire(_ t: TimeInterval) -> Bool { lastFire = t; reset(); return true }
}
