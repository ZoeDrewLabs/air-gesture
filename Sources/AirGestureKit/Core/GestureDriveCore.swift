import Foundation
import CoreGraphics

// MARK: - Direção por Gestos: lógica pura (01/12/2026)
//
// Sem câmera, sem AppKit, sem Vision: só geometria e tempo. Por isso compila sozinho nos testes
// (`Tests/run-gesture-tests.sh`). O resto (câmera, Vision, CGEvent, ditado, HUD) fica em
// `Services/GestureDriveSystem.swift` e `UI/GestureDriveHUDView.swift`.

/// Os 21 pontos da mão (mesmos nomes do `VNHumanHandPoseObservation.JointName`).
enum HandJoint: Int, CaseIterable, Sendable {
    case wrist
    case thumbCMC, thumbMP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case littleMCP, littlePIP, littleDIP, littleTip
}

/// Uma leitura da mão. Pontos normalizados da imagem (0…1, origem embaixo à esquerda, como o Vision),
/// SEM espelhar: o espelho é feito só no mapeamento para a tela.
struct HandSample: Sendable {
    var points: [HandJoint: CGPoint]
    var time: TimeInterval
    /// Confiança da observação do Vision (0…1). Usada pelo portão de presença dos gestos compostos.
    var confidence: Float = 1
    /// Qual mão é (02/12/2026): identidade da mão no controle pelo `HandLock` (0 = desconhecida). Mudou = outra mão
    /// assumiu: quem mede deslocamento recomeça a medida (sem pulo do cursor de uma mão para a outra).
    var hand: Int = 0
    /// Lado da mão (03/12/2026, palma virada): 1 direita, -1 esquerda, 0 desconhecido (Mac: voto do `HandLock`;
    /// iPhone: `chirality` do Vision mandada no pacote).
    var side: Int = 0
    /// Juntas da OUTRA mão (a de apoio), quando o Vision viu duas (02/12/2026: mão de apoio modificadora,
    /// `SupportHandModifiers`). nil = só uma mão no quadro.
    var support: [HandJoint: CGPoint]?
    /// Juntas em 3D (03/12/2026, MediaPipe no iPhone): 63 números (x, y, z em metros, ordem de `HandJoint`; z menor =
    /// mais perto da câmera). nil = só 2D (Vision). Usado pela palma virada (`PalmFacingDetector.depthScore`).
    var world: [Float]?

    func p(_ j: HandJoint) -> CGPoint? { points[j] }

    /// A mão de apoio como amostra própria (mesmo tempo), para classificar a pose dela.
    var supportSample: HandSample? { support.map { HandSample(points: $0, time: time) } }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// Tamanho da palma (punho → base do dedo médio): régua para funcionar a qualquer distância da câmera.
    var palmSize: CGFloat? {
        guard let w = p(.wrist) else { return nil }
        // Base do médio; faltando (leitura parcial na beirada da imagem), indicador ou anelar — quase o mesmo tamanho.
        guard let m = p(.middleMCP) ?? p(.indexMCP) ?? p(.ringMCP) else { return nil }
        let s = Self.distance(w, m)
        return s > 0.01 ? s : nil
    }

    /// Centro da palma (punho + bases dos 4 dedos): âncora dos swipes de 4 dedos.
    var palmCenter: CGPoint? {
        let js: [HandJoint] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
        let pts = js.compactMap { p($0) }
        guard pts.count >= 3, p(.wrist) != nil else { return nil }   // leitura parcial: usa o que tiver
        return CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count),
                       y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }

    /// 11 NÓS (pedido dela, 02/12/2026 à noite): um nó principal na PALMA + a falange do meio e a ponta de cada dedo.
    /// O nó da palma é o centro da palma (`palmCenter`); a régua (`palmSize`) continua vindo da palma.
    var palmNode: CGPoint? { palmCenter }

    /// Base do indicador para a direção/avanço do dedo: o nó da palma (11 nós) ou a base do indicador (modo antigo).
    var indexBase: CGPoint? { HandGestureClassifier.simpleNodes ? (palmNode ?? p(.indexMCP)) : p(.indexMCP) }

    /// Distância entre duas juntas dividida pela palma (nil se faltar ponto).
    func normDistance(_ a: HandJoint, _ b: HandJoint) -> CGFloat? {
        guard let pa = p(a), let pb = p(b), let palm = palmSize else { return nil }
        return Self.distance(pa, pb) / palm
    }
}

/// Estado de cada dedo.
struct FingerStates: Equatable, Sendable {
    var thumb = false, index = false, middle = false, ring = false, little = false
    var count: Int { [thumb, index, middle, ring, little].filter { $0 }.count }
}

/// Poses que o modo entende.
enum HandPose: String, Equatable, Sendable {
    case openPalm5           // 5 dedos abertos, polegar afastado
    case fourFingersTrackpad // indicador..mínimo abertos, polegar recolhido junto à palma
    case twoFingersScroll    // indicador + médio
    case singlePointer       // só o indicador
    case fist                // tudo fechado
    case other
}

/// Classificador geométrico (comparação ponta × articulação, normalizada pela palma).
enum HandGestureClassifier {

    /// Ponta mais longe do punho que a articulação do meio (PIP) por esta margem = dedo estendido.
    static let extendRatio: CGFloat = 1.12
    /// Polegar estendido: ponta longe da base do indicador (em palmas).
    static let thumbOutMin: CGFloat = 0.62
    /// Polegar recolhido: ponta perto da base do indicador/médio (em palmas).
    static let thumbTuckedMax: CGFloat = 0.50
    /// Pinça: entra abaixo de `pinchOn`, sai acima de `pinchOff` (histerese).
    static let pinchOn: CGFloat = 0.26
    static let pinchOff: CGFloat = 0.38

    /// 11 nós (padrão desde 02/12/2026 à noite): dedo esticado = ponta mais longe do nó da palma que a falange do meio
    /// por `nodeExtendRatio`; polegar pela distância da ponta ao nó da palma. `NOAHGestureSimpleNodes = NO` volta aos 21.
    static let simpleNodes: Bool = UserDefaults.standard.object(forKey: "NOAHGestureSimpleNodes") as? Bool ?? true
    static let nodeExtendRatio: CGFloat = 1.25
    /// Polegar afastado: ponta a mais que isto do nó da palma (em palmas); recolhido: a menos que `nodeThumbTuckedMax`.
    /// Log dela (02/12, rodada 6): o nó da palma fica perto da base do polegar — polegar→palma ≈ 0,8–0,95 × polegar→base
    /// do indicador. Os limites antigos (0,62 aberto / 0,50 recolhido) viram 0,55 / 0,42 (1,1 / 0,75 liam a mão aberta
    /// como 4 dedos).
    static let nodeThumbOutMin: CGFloat = 0.55
    static let nodeThumbTuckedMax: CGFloat = 0.42
    /// Polegar pelo nó da palma: DESLIGADO até calibrar com o log dela (`polegar-palma=`); até lá o polegar usa a
    /// medida antiga (ponta → base do indicador), já conferida. Chave `NOAHGestureNodeThumb`.
    static let nodeThumb: Bool = UserDefaults.standard.object(forKey: "NOAHGestureNodeThumb") as? Bool ?? false

    static func fingers(_ s: HandSample) -> FingerStates? {
        if simpleNodes { return nodeFingers(s) }
        return jointFingers(s)
    }

    /// Leitura pelos 11 nós.
    /// Leitura pelos 11 nós com o MODELO APRENDIDO (`NodeFingerModel`: base das simulações + ajuste do dia a dia dela).
    static func nodeFingers(_ s: HandSample) -> FingerStates? {
        func ext(_ f: Finger) -> Bool? { NodeFingerModel.prob(s, f).map { $0 >= 0.5 } }
        guard let i = ext(.index), let m = ext(.middle), let r = ext(.ring), let l = ext(.little) else { return nil }
        var f = FingerStates(thumb: false, index: i, middle: m, ring: r, little: l)
        f.thumb = thumbExtended(s) ?? false
        return f
    }

    /// Polegar pelo modelo: aberto acima de 0,6, recolhido abaixo de 0,4 (no meio = nem um nem outro, como antes).
    static let modelThumbOut = 0.6
    static let modelThumbTucked = 0.4

    /// Leitura antiga pelos 21 pontos (punho + base + juntas + ponta).
    static func jointFingers(_ s: HandSample) -> FingerStates? {
        guard let wrist = s.p(.wrist), s.palmSize != nil else { return nil }
        func ext(_ tip: HandJoint, _ pip: HandJoint, _ mcp: HandJoint) -> Bool? {
            guard let t = s.p(tip), let p = s.p(pip), let m = s.p(mcp) else { return nil }
            let dt = HandSample.distance(t, wrist)
            let dp = HandSample.distance(p, wrist)
            let dm = HandSample.distance(m, wrist)
            return dt > dp * extendRatio && dt > dm * 1.35
        }
        guard let i = ext(.indexTip, .indexPIP, .indexMCP),
              let m = ext(.middleTip, .middlePIP, .middleMCP),
              let r = ext(.ringTip, .ringPIP, .ringMCP),
              let l = ext(.littleTip, .littlePIP, .littleMCP) else { return nil }
        var f = FingerStates(thumb: false, index: i, middle: m, ring: r, little: l)
        f.thumb = thumbExtended(s) ?? false
        return f
    }

    /// Polegar afastado da palma (ponta longe da base do indicador e mais longe do punho que o IP).
    static func thumbExtended(_ s: HandSample) -> Bool? {
        if simpleNodes { return NodeFingerModel.prob(s, .thumb).map { $0 > modelThumbOut } }
        if nodeThumb {
            guard let palm = s.palmNode, let size = s.palmSize, let tip = s.p(.thumbTip), let ip = s.p(.thumbIP) else { return nil }
            return HandSample.distance(tip, palm) / size > nodeThumbOutMin && HandSample.distance(tip, palm) > HandSample.distance(ip, palm)
        }
        guard let toIndex = s.normDistance(.thumbTip, .indexMCP),
              let tip = s.p(.thumbTip), let ip = s.p(.thumbIP), let w = s.p(.wrist) else { return nil }
        return toIndex > thumbOutMin && HandSample.distance(tip, w) > HandSample.distance(ip, w)
    }

    /// Polegar recolhido junto à lateral da palma (o que separa 4 dedos de 5).
    static func thumbTucked(_ s: HandSample) -> Bool? {
        if simpleNodes { return NodeFingerModel.prob(s, .thumb).map { $0 < modelThumbTucked } }
        if nodeThumb {
            guard let palm = s.palmNode, let size = s.palmSize, let tip = s.p(.thumbTip) else { return nil }
            return HandSample.distance(tip, palm) / size < nodeThumbTuckedMax
        }
        guard let a = s.normDistance(.thumbTip, .indexMCP),
              let b = s.normDistance(.thumbTip, .middleMCP) else { return nil }
        return min(a, b) < thumbTuckedMax
    }

    static func classify(_ s: HandSample) -> HandPose {
        guard let f = fingers(s) else { return .other }
        return pose(f, thumbTucked: thumbTucked(s) ?? false)
    }

    /// Regra única dedos → pose (a mesma do simulador, `simplePose`).
    static func pose(_ f: FingerStates, thumbTucked tucked: Bool) -> HandPose {
        if f.index && f.middle && f.ring && f.little {
            if f.thumb && !tucked { return .openPalm5 }
            if tucked { return .fourFingersTrackpad }
            return .other   // polegar no meio do caminho: ambíguo de propósito (sem falso positivo)
        }
        if !f.index && !f.middle && !f.ring && !f.little && !f.thumb { return .fist }
        if f.index && f.middle && !f.ring && !f.little { return .twoFingersScroll }
        if f.index && !f.middle && !f.ring && !f.little { return .singlePointer }
        return .other
    }

    /// Distância polegar→indicador e polegar→médio em palmas.
    static func pinchDistances(_ s: HandSample) -> (index: CGFloat, middle: CGFloat, indexMiddle: CGFloat)? {
        guard let i = s.normDistance(.thumbTip, .indexTip),
              let m = s.normDistance(.thumbTip, .middleTip),
              let im = s.normDistance(.indexTip, .middleTip) else { return nil }
        return (i, m, im)
    }

    /// Todas as pontas juntas do polegar (mão "em bico" ou punho): ponto de partida do Spread.
    static func isBunched(_ s: HandSample) -> Bool {
        if classify(s) == .fist { return true }
        let tips: [HandJoint] = [.indexTip, .middleTip, .ringTip, .littleTip]
        let ds = tips.compactMap { s.normDistance(.thumbTip, $0) }
        guard ds.count == tips.count else { return false }
        // Média baixa E nenhuma ponta longe: a pinça do ponteiro (mínimo longe do polegar) não conta.
        return ds.reduce(0, +) / CGFloat(ds.count) < 0.38 && (ds.max() ?? 1) < 0.55
    }
}

// MARK: - Pinça lida como punho (B99, 02/12/2026)

/// No log dela (02/12), a pinça para selecionar texto vinha como PUNHO (indicador dobrado até o polegar, os outros
/// dedos fechados): `pinca` 0,03–0,22 com `pose=fist`. O app tratava o quadro como punho: a pinça nunca começava e,
/// no meio do arrasto, um quadro "punho" soltava a seleção. Regra: com a pinça já fechada, punho/pose ambígua NÃO a
/// interrompe (quem solta é a distância polegar–indicador); para COMEÇAR, punho com as pontas juntas só vale se o
/// indicador estava apontado há pouco (ela vinha mirando) e o ditado não está aberto (punho encerra o ditado).
enum PinchPoseGate {
    static let pointerRecency: TimeInterval = 0.6

    /// Ponta do indicador LONGE da palma (em palmas) = indicador não está enrolado na mão: com o polegar encostado é
    /// pinça, nunca punho (02/12/2026, log dela: pinças lidas como `fist` muito tempo depois do último "apontar" eram
    /// descartadas — 1035 quadros "punho" com pinça < 0,3; no punho de verdade a ponta do indicador encosta na palma).
    static let indexOutFromPalm: CGFloat = 0.85

    static func treatAsPinch(pose: HandPose, pinching: Bool, ratio: CGFloat?, onThreshold: CGFloat,
                             sincePointer: TimeInterval, dictating: Bool, indexTipToPalm: CGFloat? = nil) -> Bool {
        guard pose == .fist || pose == .other else { return false }
        if pinching { return true }
        guard let ratio, ratio < onThreshold + 0.05, !dictating else { return false }
        if let d = indexTipToPalm, d > indexOutFromPalm { return true }
        return sincePointer <= pointerRecency
    }

    /// Ponta do indicador → centro da palma, em palmas (nil = sem leitura).
    static func indexTipToPalm(_ s: HandSample) -> CGFloat? {
        guard let tip = s.p(.indexTip), let c = s.palmCenter, let sz = s.palmSize, sz > 0.01 else { return nil }
        return HandSample.distance(tip, c) / sz
    }
}

// MARK: - Pinçar 2× e segurar = selecionar (02/12/2026, pedido dela)

/// "Pinçar 2× e segurar começa a selecionar o texto". Como o clique duplo segurado do Mac: a 2ª pinça logo depois de
/// um clique (dentro de `window` s e `radius` pt) aperta o botão com contagem 2 NA HORA (sem folga nem "pinça
/// varrendo"); andar com a pinça fechada estende a seleção palavra por palavra; abrir a mão solta. Soltar sem andar =
/// clique duplo (abre arquivo).
struct DoublePinchSelect: Sendable {
    var window: TimeInterval = 0.5
    var radius: CGFloat = 24
    private var last: (t: TimeInterval, p: CGPoint)?

    init() {}

    mutating func reset() { last = nil }

    mutating func clicked(at p: CGPoint, t: TimeInterval) { last = (t, p) }

    /// A pinça acabou de fechar em `p`: true = é a 2ª (começa a seleção agora). Consome o clique anterior.
    mutating func pinchBegan(at p: CGPoint, t: TimeInterval) -> Bool {
        defer { last = nil }
        guard let l = last, t - l.t <= window, hypot(p.x - l.p.x, p.y - l.p.y) <= radius else { return false }
        return true
    }
}

// MARK: - Filtro One Euro (2D)

/// Filtro adaptativo de Casiez et al.: parado = muito suave (sem tremor sobre botões);
/// rápido = quase sem atraso.
struct OneEuroFilter2D: Sendable {
    var minCutoff: Double = 1.2
    var beta: Double = 0.012
    var dCutoff: Double = 1.0

    private var last: CGPoint?
    private var lastDeriv = CGPoint.zero
    private var lastTime: TimeInterval?

    init(minCutoff: Double = 1.2, beta: Double = 0.012, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff; self.beta = beta; self.dCutoff = dCutoff
    }

    private static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1.0 / (2 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    mutating func reset() { last = nil; lastTime = nil; lastDeriv = .zero }

    /// `x` em pontos (de tela) e `t` em segundos.
    mutating func filter(_ x: CGPoint, at t: TimeInterval) -> CGPoint {
        guard let prev = last, let pt = lastTime else {
            last = x; lastTime = t; return x
        }
        // Amostra velha/repetida (t ≤ último): ignora. Antes devolvia o ponto CRU, um pulo de ruído sem filtro.
        guard t > pt else { return prev }
        let dt = t - pt
        let dx = CGPoint(x: (x.x - prev.x) / dt, y: (x.y - prev.y) / dt)
        let ad = Self.alpha(dCutoff, dt)
        let deriv = CGPoint(x: lastDeriv.x + ad * (dx.x - lastDeriv.x),
                            y: lastDeriv.y + ad * (dx.y - lastDeriv.y))
        let speed = hypot(deriv.x, deriv.y)
        let a = Self.alpha(minCutoff + beta * speed, dt)
        let out = CGPoint(x: prev.x + a * (x.x - prev.x), y: prev.y + a * (x.y - prev.y))
        last = out; lastDeriv = deriv; lastTime = t
        return out
    }
}

// MARK: - Swipes de 4 dedos com trava anti-bumerangue

enum TrackpadAction: String, Equatable, Sendable {
    case missionControl, appExpose, spaceLeft, spaceRight, showDesktop
}

/// Direção do movimento da mão NA TELA (já espelhada: "esquerda" = esquerda dela).
enum SwipeDirection: Equatable, Sendable {
    case up, down, left, right
    var opposite: SwipeDirection {
        switch self { case .up: .down; case .down: .up; case .left: .right; case .right: .left }
    }
}

/// Máquina do swipe de 4 dedos:
/// 1. pose confirmada por `confirmDelay` (140 ms) → âncora no centro da palma;
/// 2. deslocamento ≥ `threshold` palmas no eixo dominante → dispara UMA vez (latched) + cooldown 700 ms;
/// 3. travado, ignora tudo (inclusive a volta da mão ao centro). Rearma quando:
///    • os dedos baixam (pose some por `lowerDelay`) → rearme limpo; ou
///    • a mão fica parada `stillDelay` (300 ms) depois do cooldown → rearma com âncora nova, MAS o
///      primeiro movimento no sentido OPOSTO ao último disparo é tratado como "volta" e só reancora
///      (é isso que impede o bumerangue de trocar de Space duas vezes).
struct TrackpadSwipeDetector: Sendable {
    var confirmDelay: TimeInterval = 0.14
    var cooldown: TimeInterval = 0.70
    var stillDelay: TimeInterval = 0.30
    /// 0,3 s (02/12/2026, simulação: a pose de 4 dedos pisca e 0,12 s rearmava no meio da volta da mão).
    var lowerDelay: TimeInterval = 0.3
    /// Deslocamento mínimo (em palmas) para disparar.
    var threshold: CGFloat = 0.85
    /// Movimento abaixo disso (palmas/quadro) = mão parada.
    var stillEpsilon: CGFloat = 0.035
    /// Eixo dominante tem que ser este tanto maior que o outro.
    var dominance: CGFloat = 1.4
    /// true = como o trackpad da Apple (mão para a esquerda = vai para o Space da DIREITA).
    var naturalSpaces = true
    /// Velocidade mínima (palmas/s, pico desde a âncora) para disparar; 0 = não exige (02/12/2026: calibrada na
    /// Etapa 4 do treino — mão se reposicionando devagar com 4 dedos não troca de Space).
    var minVelocity: CGFloat = 0
    private var peakSpeed: CGFloat = 0
    private var lastTime: TimeInterval?

    private(set) var latched = false
    private var poseSince: TimeInterval?
    private var poseLostSince: TimeInterval?
    private var anchor: CGPoint?
    private var cooldownUntil: TimeInterval = 0
    private var stillSince: TimeInterval?
    private var lastPoint: CGPoint?
    private var lastFired: SwipeDirection?
    private var returnGuard: SwipeDirection?

    init() {}

    mutating func reset() {
        latched = false; poseSince = nil; poseLostSince = nil; anchor = nil
        stillSince = nil; lastPoint = nil; returnGuard = nil; lastFired = nil; peakSpeed = 0; lastTime = nil
    }

    /// Um quadro. `isFourFingers` = pose atual; `palm` = centro da palma JÁ espelhado (x cresce para a
    /// direita dela, y para cima); `palmSize` = régua. Devolve a ação, se disparou neste quadro.
    mutating func update(isFourFingers: Bool, palm: CGPoint?, palmSize: CGFloat?, at t: TimeInterval) -> TrackpadAction? {
        guard isFourFingers, let palm, let size = palmSize, size > 0 else {
            // Pose sumiu: depois de `lowerDelay` conta como "baixou os dedos" = rearme limpo.
            if poseLostSince == nil { poseLostSince = t }
            if let lost = poseLostSince, t - lost >= lowerDelay {
                latched = false; anchor = nil; poseSince = nil; stillSince = nil
                lastPoint = nil; returnGuard = nil
            }
            return nil
        }
        poseLostSince = nil
        defer { lastPoint = palm; lastTime = t }
        if let lp = lastPoint, let lt = lastTime, t > lt {
            peakSpeed = max(peakSpeed, HandSample.distance(lp, palm) / size / CGFloat(t - lt))
        }

        // Parado?
        if let lp = lastPoint, HandSample.distance(lp, palm) / size < stillEpsilon {
            if stillSince == nil { stillSince = t }
        } else {
            stillSince = nil
        }

        if latched {
            if t >= cooldownUntil, let s = stillSince, t - s >= stillDelay {
                latched = false
                anchor = palm; peakSpeed = 0
                returnGuard = lastFired?.opposite
            }
            return nil
        }

        if anchor == nil {
            if poseSince == nil { poseSince = t }
            guard let since = poseSince, t - since >= confirmDelay else { return nil }
            anchor = palm; peakSpeed = 0
            return nil
        }
        guard let a = anchor else { return nil }

        let dx = (palm.x - a.x) / size
        let dy = (palm.y - a.y) / size
        let dir: SwipeDirection
        if abs(dx) >= threshold && abs(dx) >= abs(dy) * dominance {
            dir = dx < 0 ? .left : .right
        } else if abs(dy) >= threshold && abs(dy) >= abs(dx) * dominance {
            dir = dy > 0 ? .up : .down
        } else {
            // Parou no meio depois de um rearme por pausa: reancora ali (não acumula deriva).
            if let s = stillSince, t - s >= stillDelay, returnGuard == nil { anchor = palm; peakSpeed = 0 }
            return nil
        }

        // Passou da distância, mas devagar: é a mão se ajeitando, não o gesto — reancora ali sem disparar.
        if minVelocity > 0, peakSpeed < minVelocity {
            anchor = palm; peakSpeed = 0
            return nil
        }
        if let guardDir = returnGuard, dir == guardDir {
            // Volta da mão depois do disparo: consome sem agir e reancora quando ela parar.
            returnGuard = nil
            latched = true
            cooldownUntil = t
            return nil
        }
        returnGuard = nil
        latched = true
        cooldownUntil = t + cooldown
        lastFired = dir
        stillSince = nil
        return action(for: dir)
    }

    func action(for dir: SwipeDirection) -> TrackpadAction {
        switch dir {
        case .up: return .missionControl
        case .down: return .appExpose
        case .left: return naturalSpaces ? .spaceRight : .spaceLeft
        case .right: return naturalSpaces ? .spaceLeft : .spaceRight
        }
    }
}

/// "Espalhar os dedos" a partir da pinça/punho em até `window` → Mostrar Mesa.
struct SpreadDetector: Sendable {
    var window: TimeInterval = 0.6
    var cooldown: TimeInterval = 1.0
    private var bunchedAt: TimeInterval?
    private var blockedUntil: TimeInterval = 0

    init() {}

    mutating func reset() { bunchedAt = nil }

    mutating func update(bunched: Bool, openPalm: Bool, at t: TimeInterval) -> Bool {
        if bunched { bunchedAt = t; return false }
        guard openPalm, let b = bunchedAt else { return false }
        bunchedAt = nil
        guard t - b <= window, t >= blockedUntil else { return false }
        blockedUntil = t + cooldown
        return true
    }
}

// MARK: - Pinças (clique, arrastar, clique direito)

enum PinchEvent: Equatable, Sendable {
    case click            // pinça de 2 dedos (polegar + indicador) rápida
    case dragBegan        // pinça de 2 dedos mantida ≥ holdThreshold
    case dragEnded
    case rightClick       // polegar + médio (indicador longe)
    case doubleClick      // pinça de 3 dedos (polegar + indicador + médio juntos) — pedido dela, 01/12/2026
}

/// Pinças com histerese e tempo. Desde 01/12/2026 (pedido dela: "2 dedos é clique simples, 3 dedos é clique duplo")
/// o tipo da pinça só é decidido ao SOLTAR (os dedos não fecham todos no mesmo quadro): o que fechou durante a pinça
/// decide — indicador = clique; indicador + médio colados no polegar = clique duplo; só o médio = clique direito.
/// Pinça de 2 dedos segurada ≥ 0,35 s = arrastar até soltar.
struct PinchTracker: Sendable {
    var holdThreshold: TimeInterval = 0.35
    /// Pontas do indicador e do médio coladas (em palmas): separa a pinça de 3 dedos do médio só dobrado.
    var tripleTogether: CGFloat = 0.32
    /// Quadros seguidos abaixo do limiar para a pinça contar (debounce; o Air Gesture usa 2 — 02/12/2026).
    var confirmFrames = 1
    /// Limiares (em palmas). Padrão = os do classificador; a calibração mede a pinça dela e grava (02/12/2026).
    var onThreshold: CGFloat = HandGestureClassifier.pinchOn
    var offThreshold: CGFloat = HandGestureClassifier.pinchOff
    /// Quadros seguidos ABERTOS para o arrasto soltar (1 = como era: um quadro com a pinça lida aberta soltava a
    /// seleção de texto no meio). Escolhido pela simulação de pessoas diferentes (Tests/GestureTuneAll.swift).
    var releaseFrames = 1
    /// Pinça segurada PARADA (sem virar arrasto) e solta = clique, não importa o tempo (02/12/2026, simulação do dia a
    /// dia: segurar um pouco mais que `holdThreshold` apertava o botão e qualquer tremida virava arrasto do link — o
    /// vídeo do YouTube não abria). false = como antes (segurou demais e soltou = nada).
    var clickOnLongRelease = false
    /// Pinça de 3 dedos (polegar + indicador + médio) = BOTÃO DIREITO (02/12/2026, pedido dela: "pinça simples, botão
    /// esquerdo; pinça tripla, botão direito, que abre os menus"). false = clique duplo, como era.
    var tripleRightClick = true

    private(set) var downAt: TimeInterval?
    private var closeStreak = 0
    private var openStreak = 0
    private(set) var dragging = false
    private var indexSeen = false
    private var middleSeen = false
    private var tripleSeen = false

    init() {}

    var isPinching: Bool { downAt != nil }
    var indexDownAt: TimeInterval? { indexSeen ? downAt : nil }

    mutating func reset() -> PinchEvent? {
        defer { downAt = nil; dragging = false; indexSeen = false; middleSeen = false; tripleSeen = false; closeStreak = 0; openStreak = 0 }
        return dragging ? .dragEnded : nil
    }

    /// A mão andou com a pinça de 2 dedos fechada (além da folga): vira arrasto já, sem esperar `holdThreshold`.
    mutating func beginDragNow() -> PinchEvent? {
        guard downAt != nil, !dragging, indexSeen, !middleSeen else { return nil }
        dragging = true
        return .dragBegan
    }

    mutating func update(indexDistance: CGFloat?, middleDistance: CGFloat?, indexMiddle: CGFloat? = nil,
                         at t: TimeInterval) -> PinchEvent? {
        let on = onThreshold, off = offThreshold
        guard let i = indexDistance else { return nil }
        let m = middleDistance ?? 1
        let together = (indexMiddle ?? 1) < tripleTogether

        guard let start = downAt else {
            if i < on || m < on {
                closeStreak += 1
                guard closeStreak >= confirmFrames else { return nil }
                closeStreak = 0
                downAt = t
                indexSeen = i < on
                middleSeen = m < on
                tripleSeen = i < on && m < on && together
            } else {
                closeStreak = 0
            }
            return nil
        }

        if dragging {
            if i > off {
                openStreak += 1
                guard openStreak >= max(1, releaseFrames) else { return nil }
                openStreak = 0
                dragging = false; downAt = nil; indexSeen = false; return .dragEnded
            }
            openStreak = 0
            return nil
        }

        if i < on { indexSeen = true }
        if m < on { middleSeen = true }
        if i < on && m < on && together { tripleSeen = true }

        let indexOpen = !indexSeen || i > off
        let middleOpen = !middleSeen || m > off
        if indexOpen && middleOpen {
            let quick = t - start < holdThreshold
            defer { downAt = nil; indexSeen = false; middleSeen = false; tripleSeen = false }
            guard quick || clickOnLongRelease else { return nil }
            if tripleSeen { return tripleRightClick ? .rightClick : .doubleClick }
            if indexSeen { return .click }
            if middleSeen { return .rightClick }
            return nil
        }

        // Só a pinça de 2 dedos (sem o médio) segurada vira arrasto.
        if indexSeen, !middleSeen, !clickOnLongRelease, t - start >= holdThreshold {
            dragging = true
            return .dragBegan
        }
        return nil
    }
}

// MARK: - Mapeamento câmera → tela

enum GestureScreenMapper {
    /// Zona de conforto da webcam (o centro), esticada para a tela inteira.
    static let roi: ClosedRange<CGFloat> = 0.22...0.78

    /// Ponto do Vision (origem embaixo à esquerda, sem espelho) → fração da tela (0…1, origem EM CIMA à
    /// esquerda, espelhado: a mão vai para a direita dela, o cursor vai para a direita).
    static func screenFraction(_ v: CGPoint) -> CGPoint {
        let span = roi.upperBound - roi.lowerBound
        let mx = 1 - v.x
        let fx = ((mx - roi.lowerBound) / span).clamped(0, 1)
        let fy = ((1 - v.y - roi.lowerBound) / span).clamped(0, 1)
        return CGPoint(x: fx, y: fy)
    }

    /// Espelha só o x (para os swipes: direita dela = direita da tela; y continua para cima).
    static func mirrored(_ v: CGPoint) -> CGPoint { CGPoint(x: 1 - v.x, y: v.y) }
}

// MARK: - Prioridade do mouse físico

/// Decide se um movimento do mouse veio dela (físico) ou do próprio N.O.A.H.
enum AutoYieldPolicy {
    /// Marca dos eventos sintéticos do N.O.A.H. ("NOAH" em ASCII).
    static let syntheticMarker: Int64 = 0x4E4F_4148
    /// Distância (pt) do último ponto que o N.O.A.H. mandou abaixo da qual um evento sem marca ainda é dele.
    static let echoRadius: CGFloat = 3
    static let echoWindow: TimeInterval = 0.08

    static func isPhysical(userData: Int64, location: CGPoint, at t: TimeInterval,
                           lastSynthetic: CGPoint?, lastSyntheticAt: TimeInterval?) -> Bool {
        if userData == syntheticMarker { return false }
        if let p = lastSynthetic, let at = lastSyntheticAt, t - at < echoWindow,
           HandSample.distance(p, location) <= echoRadius {
            return false
        }
        return true
    }
}

fileprivate extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}

// MARK: - Duas palmas (liga/desliga sem câmera)

/// Palmas pelo microfone, em blocos curtos (~5 ms). Palma = estalo: sobe de repente bem acima do fundo e some em
/// ≤ 90 ms. Fala, música e batidas longas duram mais → viram "ruído" e bloqueiam palmas por 0,4 s.
/// Duas palmas com 0,12–0,7 s entre os inícios = disparo (depois 1,5 s de descanso).
struct ClapDetector: Sendable {
    var maxClapDuration: Double = 0.09
    var minGap: Double = 0.12
    var maxGap: Double = 0.7
    var noiseHold: Double = 0.4
    var cooldown: Double = 1.5
    /// Limiares absolutos (amostra float, 1.0 = fundo de escala).
    var minRMS: Float = 0.03
    var minPeak: Float = 0.2
    var onsetFactor: Float = 8
    var sustainFactor: Float = 3

    private var background: Float = 0.005
    private var onsetAt: Double?
    private var onsetClean = false
    private var lastClapAt: Double?
    private var lastNoiseAt: Double = -10
    private var blockedUntil: Double = 0

    init() {}

    /// Um bloco. Devolve true quando fecha a segunda palma.
    mutating func feed(rms: Float, peak: Float, at t: Double) -> Bool {
        if let start = onsetAt {
            let stillLoud = rms > max(minRMS * 0.5, background * sustainFactor)
            if stillLoud {
                if t - start > maxClapDuration { onsetClean = false }   // longo demais: não é palma
                return false
            }
            // Evento acabou.
            onsetAt = nil
            guard onsetClean, t - start <= maxClapDuration + 0.01 else {
                lastNoiseAt = t; lastClapAt = nil
                return false
            }
            guard t >= blockedUntil else { return false }
            if let first = lastClapAt, start - first >= minGap, start - first <= maxGap {
                lastClapAt = nil
                blockedUntil = t + cooldown
                return true
            }
            lastClapAt = start
            return false
        }
        if rms > max(minRMS, background * onsetFactor), peak > minPeak {
            onsetAt = t
            onsetClean = t - lastNoiseAt > noiseHold
            return false
        }
        background = max(0.001, background * 0.98 + rms * 0.02)
        if let first = lastClapAt, t - first > maxGap { lastClapAt = nil }
        return false
    }
}

// MARK: - Abrir → fechar → abrir (assume e solta o cursor)

/// Pedido dela (01/12/2026): "boto a mão aberta na frente, fecho, e quando volto o indicador vira o mouse";
/// a mesma sequência de novo solta o cursor. Mão aberta (5 dedos) ≥ `openHold` → punho em até `stepWindow`,
/// ≥ `fistHold` → reabre (qualquer pose que não seja punho, com mão vista) em até `stepWindow` = dispara.
struct OpenCloseOpenDetector: Sendable {
    var openHold: TimeInterval = 0.2
    var fistHold: TimeInterval = 0.12
    var stepWindow: TimeInterval = 2.0

    private enum Step { case idle, opening(since: TimeInterval), opened(at: TimeInterval),
                        closing(since: TimeInterval), closed(at: TimeInterval) }
    private var step: Step = .idle

    init() {}

    mutating func reset() { step = .idle }

    /// `pose` nil = sem mão neste quadro (não quebra a sequência dentro da janela).
    mutating func update(pose: HandPose?, at t: TimeInterval) -> Bool {
        switch step {
        case .idle:
            if pose == .openPalm5 { step = .opening(since: t) }
        case .opening(let since):
            if pose == .openPalm5 {
                if t - since >= openHold { step = .opened(at: t) }
            } else if pose != nil {
                step = .idle
            }
        case .opened(let at):
            if pose == .fist { step = .closing(since: t) }
            else if let p = pose, p != .openPalm5, p != .other { step = .idle }   // pose clara no meio = cancela
            else if t - at > stepWindow { step = pose == .openPalm5 ? .opening(since: t) : .idle }
        case .closing(let since):
            if pose == .fist {
                if t - since >= fistHold { step = .closed(at: t) }
            } else if let p = pose, p != .other {   // .other = quadro de transição da mão fechando
                step = p == .openPalm5 ? .opening(since: t) : .idle
            }
        case .closed(let at):
            if let p = pose, p != .fist {
                step = .idle
                return true
            }
            if t - at > stepWindow { step = .idle }
        }
        return false
    }
}

// MARK: - Mão apontada para a tela (pedido dela, 01/12/2026)

/// "O rastreamento fica sempre ativo; quando a mão não está apontada para a tela do MacBook ele ignora."
/// Pela webcam do topo da tela: mão levantada para a tela = em pé na imagem (base do dedo médio ACIMA do punho) e fora
/// da faixa de baixo; mão no teclado/mesa = colada embaixo, com os dedos apontando para baixo/para a câmera.
/// Histerese: entra com `enterUpright`, só sai abaixo de `stayUpright` (apontar para a câmera inclina a mão um pouco).
struct HandEngagement: Sendable {
    // Folgado de propósito: apontar o dedo DIRETO para a câmera encurta a mão na imagem (fica perto de 0).
    var enterUpright: CGFloat = 0.2
    var stayUpright: CGFloat = -0.1
    var minPalmY: CGFloat = 0.08   // era 0,18: apontando um pouco mais baixo (0,14–0,16) era ignorada (log de 02/12)
    private(set) var engaged = false

    init() {}

    mutating func reset() { engaged = false }

    /// Quanto a mão está "em pé": (y da base do médio − y do punho) / palma. 1 = vertical, ≤ 0 = deitada/para baixo.
    static func uprightness(_ s: HandSample) -> CGFloat? {
        guard let w = s.p(.wrist), let m = s.p(.middleMCP), let palm = s.palmSize else { return nil }
        return (m.y - w.y) / palm
    }

    mutating func update(_ s: HandSample?) -> Bool {
        guard let s, let up = Self.uprightness(s), let c = s.palmCenter else { engaged = false; return false }
        if c.y < minPalmY { engaged = false; return false }
        engaged = engaged ? up >= stayUpright : up >= enterUpright
        return engaged
    }
}

/// Forma normalizada (0…1 → 0…1) da curva balística, com a rampa do meio suavizada (02/12/2026).
/// `softness` mistura a potência `x^e` com a rampa em S `3x² − 2x³`: a parte lenta continua quase plana (mira fina) e
/// a chegada no máximo deixa de ser um degrau. Pura e determinística: usada pelo mapeador, pelo núcleo e pelo inspetor.
enum BallisticCurve {
    /// 0,5 → 0 (02/12/2026): na simulação do dia a dia a rampa do meio não ajudou (25,4% → 24,8–24,9% certas). O
    /// parâmetro e a chave `NOAHGestureAccelSoftness` continuam (slider "Rampa do meio" no inspetor).
    static let defaultSoftness: Double = 0
    static func shape(_ x: Double, exponent: Double, softness: Double) -> Double {
        let x = min(1, max(0, x))
        let k = min(1, max(0, softness))
        let power = pow(x, max(exponent, 0.1))
        let s = x * x * (3 - 2 * x)
        return (1 - k) * power + k * s
    }
}
