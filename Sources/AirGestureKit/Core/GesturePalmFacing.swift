import Foundation
import CoreGraphics

// MARK: - Air Gesture: para onde a PALMA está virada (03/12/2026, pedido dela)
//
// "Tem que aprender a identificar a palma, pra que lado a mão está virada. Mão virada pra mim (costas da mão para a
// câmera, palma para o rosto dela) = não interfere em nada. Mão virada pro computador (palma para a câmera) = está
// prestando atenção."
//
// Lógica pura e determinística (sem câmera, sem Vision, sem AppKit): só as juntas 2D do `HandSample`.
//
// Como funciona: o produto vetorial (punho → base do indicador) × (punho → base do mindinho) diz a "quiralidade
// aparente" da mão na imagem. Mão DIREITA com a palma para a câmera, imagem SEM espelho e y para cima (como o Vision)
// = positivo. Cada uma destas coisas inverte o sinal: mão esquerda, costas da mão para a câmera, imagem espelhada.
// Girar a mão no plano da imagem (rolagem ±qualquer ângulo) NÃO muda o sinal. Mão de lado (borda para a câmera) = perto
// de zero: aí vale a histerese (o estado anterior fica) e, de lado por muito tempo, vira "desconhecido".
//
// Segundo voto: o lado do POLEGAR (base do polegar, `thumbCMC`) em relação ao eixo indicador → mindinho. Ajuda quando
// o punho falta ou treme.
//
// LIMITE FÍSICO: só com pontos 2D, a palma da mão direita e as costas da mão esquerda são a mesma figura espelhada.
// Sem saber QUAL mão é, não há como decidir com certeza. Por isso a mão (direita/esquerda) entra como parâmetro: a
// `chirality` do Vision ou, sem ela (iPhone "iCamera", que não manda a quiralidade), a mão principal configurada
// (`assumedHand`, padrão direita) com uma margem maior.
//
// ESPELHO: `mirrored = true` quando os pontos estão espelhados em relação ao que a câmera vê E a mão informada é a
// mão de verdade (anatômica). Se a mão vem da `chirality` do Vision rodando NA MESMA imagem espelhada, o espelho já
// inverteu as duas coisas: passe `mirrored = false`.

/// Lado da mão (mesma convenção do `HandLock`: 1 = direita, −1 = esquerda, 0 = desconhecida).
enum PalmHandSide: Int, Sendable {
    case left = -1, unknown = 0, right = 1
    init(chirality: Int) { self = chirality > 0 ? .right : (chirality < 0 ? .left : .unknown) }
}

/// Para onde a palma está virada.
enum PalmFacing: String, Sendable {
    case towardCamera   // palma para o computador: prestando atenção
    case away           // costas da mão para a câmera (palma para ela): não interfere em nada
    case unknown        // de lado / sem leitura
}

/// Decide `.towardCamera` / `.away` / `.unknown` quadro a quadro, com histerese e confirmação.
/// Os limiares são `var` para o machine learning ajustar depois (simulação + uso).
struct PalmFacingDetector: Sendable {

    // MARK: Limiares (ajustáveis)

    /// |nota| a partir da qual o quadro VOTA num lado (a nota vai de −1 a 1; mão de frente ≈ 0,5–0,7).
    var enterLevel: CGFloat = 0.16
    /// |nota| abaixo da qual o quadro conta como "de lado" (borda para a câmera).
    var holdLevel: CGFloat = 0.07
    /// Quadros SEGUIDOS votando no outro lado para trocar o estado.
    var confirmFrames: Int = 3
    /// Quadros seguidos de lado (ou sem leitura) até o estado virar `.unknown`.
    var unknownAfterFrames: Int = 10
    /// Depois de sair de "palma para a câmera" para `.unknown`, continua "prestando atenção" por este tempo (s).
    var grace: TimeInterval = 0.4
    /// Sem mão por mais que isto (s) = recomeça do zero.
    var lostReset: TimeInterval = 0.6
    /// Pontos espelhados em relação à câmera (veja a nota ESPELHO acima).
    var mirrored: Bool = false
    /// Mão suposta quando a quiralidade não vem (iPhone, Vision sem certeza). `.unknown` = não decide sem a mão.
    var assumedHand: PalmHandSide = .right
    /// Com a mão SUPOSTA, o voto precisa de `enterLevel × assumedHandMargin` (mais cautela).
    var assumedHandMargin: CGFloat = 1.25
    /// Peso do voto do polegar (o do punho vale 1).
    var thumbWeight: CGFloat = 0.35
    /// Largura ÷ altura da imagem de onde vêm os pontos (16:9 = 1,78; 4:3 = 1,33). 1 = não corrige.
    var imageAspect: CGFloat = 1
    /// Com juntas 3D (`HandSample.world`), a nota vem da profundidade (`depthScore`), que não precisa do lado da mão.
    /// Fraca (|nota| < `depthMin`, mão reta) = volta ao voto 2D. `NOAHGesturePalm3D = NO` desliga.
    var useDepth = true
    var depthMin: CGFloat = 0.08

    // MARK: Estado

    private(set) var state: PalmFacing = .unknown
    /// Última nota (positiva = palma para a câmera), já com mão e espelho aplicados. nil = sem leitura.
    private(set) var lastScore: CGFloat?
    private var voteSign = 0
    private var voteStreak = 0
    private var edgeStreak = 0
    private var lastTowardAt: TimeInterval = -.infinity
    private var lastSeenAt: TimeInterval = -.infinity
    private var now: TimeInterval = 0
    private var lastHandID = 0

    init() {}

    /// Prestando atenção: palma para a câmera, ou desconhecido logo depois de ter estado para a câmera (`grace`).
    var attending: Bool {
        state == .towardCamera || (state == .unknown && now - lastTowardAt <= grace)
    }

    /// Costas da mão para a câmera CONFIRMADAS: o portão recomendado (de lado/desconhecido não bloqueia o ponteiro).
    var facingAway: Bool { state == .away }

    mutating func reset() {
        state = .unknown; lastScore = nil
        voteSign = 0; voteStreak = 0; edgeStreak = 0
        lastTowardAt = -.infinity; lastHandID = 0
    }

    // MARK: Geometria (pura)

    private static func cross(_ a: CGVector, _ b: CGVector) -> CGFloat { a.dx * b.dy - a.dy * b.dx }
    private static func vec(_ from: CGPoint, _ to: CGPoint) -> CGVector { CGVector(dx: to.x - from.x, dy: to.y - from.y) }
    private static func len(_ v: CGVector) -> CGFloat { hypot(v.dx, v.dy) }

    /// Quiralidade APARENTE na imagem (−1…1, sem mão nem espelho aplicados): positiva = parece mão direita de palma
    /// (ou esquerda de costas) numa imagem sem espelho com y para cima. nil = juntas insuficientes.
    /// `aspect` = largura ÷ altura da imagem (os pontos do Vision são normalizados em cada eixo: sem isso a mão sai
    /// "achatada" em x; o SINAL não muda, só o tamanho da nota).
    static func apparentChirality(_ s: HandSample, thumbWeight: CGFloat = 0.35, aspect: CGFloat = 1) -> CGFloat? {
        func p(_ j: HandJoint) -> CGPoint? { s.p(j).map { CGPoint(x: $0.x * aspect, y: $0.y) } }
        var sum: CGFloat = 0, weight: CGFloat = 0
        var ruler: CGFloat?
        // Voto 1: punho → lado do indicador × punho → lado do mindinho (seno do ângulo entre eles). Os dois braços têm
        // o comprimento da palma em qualquer giro, então a nota cai para perto de 0 com a mão de lado.
        if let w = p(.wrist),
           let i = p(.indexMCP) ?? p(.middleMCP),
           let l = p(.littleMCP) ?? p(.ringMCP),
           p(.indexMCP) != nil || p(.littleMCP) != nil {
            let a = vec(w, i), b = vec(w, l)
            let la = len(a), lb = len(b)
            if la > 1e-4, lb > 1e-4 {
                sum += cross(a, b) / (la * lb); weight += 1
                ruler = max(la, lb)
            }
        }
        // Voto 2: a base do polegar fica do lado do punho do eixo indicador → mindinho. Normalizado pela PALMA ao
        // quadrado (não pelo eixo, que encolhe com a mão de lado e fazia a nota pular de +0,2 para −0,3 em 10°).
        if thumbWeight > 0, let i = p(.indexMCP), let l = p(.littleMCP), let t = p(.thumbCMC) ?? p(.thumbMP) {
            let r = ruler ?? p(.wrist).flatMap { w in p(.middleMCP).map { len(vec(w, $0)) } } ?? 0
            if r > 1e-4 {
                let v = -cross(vec(l, i), vec(l, t)) / (r * r)
                sum += thumbWeight * min(1, max(-1, v * 2)); weight += thumbWeight
            }
        }
        return weight > 0 ? sum / weight : nil
    }

    /// PALMA PELA PROFUNDIDADE (03/12/2026, juntas 3D do MediaPipe): os dedos dobram para o lado da PALMA. Se as
    /// juntas dos dedos (meio, ponta) ficam do lado da câmera do plano da palma (punho, base do indicador, base do
    /// mindinho), a palma está para a câmera. NÃO depende de saber se é a mão direita ou a esquerda (o limite do 2D).
    /// −1…1 (positivo = palma para a câmera); perto de 0 com a mão bem aberta e reta (aí vale o voto 2D). nil = sem 3D.
    static func depthScore(_ s: HandSample) -> CGFloat? {
        guard let w = s.world, w.count == HandJoint.allCases.count * 3 else { return nil }
        func v(_ j: HandJoint) -> SIMD3<Double> {
            let i = j.rawValue * 3
            return SIMD3(Double(w[i]), Double(w[i + 1]), Double(w[i + 2]))
        }
        let wr = v(.wrist), a = v(.indexMCP) - wr, b = v(.littleMCP) - wr
        var n = SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        let nl = (n * n).sum().squareRoot()
        let palm = ((v(.middleMCP) - wr) * (v(.middleMCP) - wr)).sum().squareRoot()
        guard nl > 1e-6, palm > 1e-4 else { return nil }
        n /= nl
        if n.z > 0 { n = -n }   // normal apontando para a câmera (z menor = mais perto)
        let curl: [HandJoint] = [.indexPIP, .indexTip, .middlePIP, .middleTip, .ringPIP, .ringTip, .littlePIP, .littleTip]
        let d = curl.map { ((v($0) - wr) * n).sum() }.reduce(0, +) / Double(curl.count)
        return CGFloat(max(-1, min(1, d / palm * 3)))
    }

    /// Nota final: positiva = palma para a câmera. `hand` já resolvida (direita/esquerda).
    static func score(_ s: HandSample, hand: PalmHandSide, mirrored: Bool, thumbWeight: CGFloat = 0.35,
                      aspect: CGFloat = 1) -> CGFloat? {
        guard hand != .unknown, let c = apparentChirality(s, thumbWeight: thumbWeight, aspect: aspect) else { return nil }
        return c * CGFloat(hand.rawValue) * (mirrored ? -1 : 1)
    }

    /// Decisão de UM quadro, sem memória (para simulação/ML): limiar `enter`.
    static func classifyFrame(_ s: HandSample, hand: PalmHandSide, mirrored: Bool, enter: CGFloat = 0.16,
                              aspect: CGFloat = 1) -> PalmFacing {
        guard let sc = score(s, hand: hand, mirrored: mirrored, aspect: aspect) else { return .unknown }
        return sc >= enter ? .towardCamera : (sc <= -enter ? .away : .unknown)
    }

    // MARK: Atualização por quadro

    /// Um quadro. `hand`: quiralidade da mão (do Vision; `.unknown` usa `assumedHand`). `sample == nil` = sem mão.
    @discardableResult
    mutating func update(_ sample: HandSample?, hand: PalmHandSide, at t: TimeInterval) -> PalmFacing {
        now = t
        guard let s = sample else {
            if t - lastSeenAt > lostReset { reset() }
            return state
        }
        // Outra mão assumiu o controle (identidade do `HandLock`): começa do zero.
        if s.hand != 0, lastHandID != 0, s.hand != lastHandID { reset() }
        if s.hand != 0 { lastHandID = s.hand }
        if t - lastSeenAt > lostReset { voteSign = 0; voteStreak = 0; edgeStreak = 0; state = .unknown }
        lastSeenAt = t

        let assumed = hand == .unknown
        let side = assumed ? assumedHand : hand
        let enter = enterLevel * (assumed ? assumedHandMargin : 1)
        var sc = Self.score(s, hand: side, mirrored: mirrored, thumbWeight: thumbWeight, aspect: imageAspect)
        if useDepth, let d = Self.depthScore(s), abs(d) >= depthMin { sc = d }
        lastScore = sc

        let current = state == .towardCamera ? 1 : (state == .away ? -1 : 0)
        if let sc, abs(sc) >= enter {
            let sign = sc > 0 ? 1 : -1
            if sign == voteSign { voteStreak += 1 } else { voteSign = sign; voteStreak = 1 }
            edgeStreak = 0
            if sign != current, voteStreak >= confirmFrames { state = sign > 0 ? .towardCamera : .away }
        } else if let sc, abs(sc) >= holdLevel, (sc > 0 ? 1 : -1) == current {
            // Fraco, mas do MESMO lado do estado: mantém (histerese), sem contar como "de lado".
            edgeStreak = 0
            voteSign = current; voteStreak = max(voteStreak, 1)
        } else {
            // De lado, fraco do outro lado, ou sem leitura: não vota; muito tempo assim = desconhecido.
            voteStreak = 0; voteSign = 0
            edgeStreak += 1
            if edgeStreak >= unknownAfterFrames { state = .unknown }
        }
        if state == .towardCamera { lastTowardAt = t }
        return state
    }
}
