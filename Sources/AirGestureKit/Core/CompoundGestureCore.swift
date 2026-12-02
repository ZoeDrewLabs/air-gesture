import Foundation
import CoreGraphics

// MARK: - Gestos COMPOSTOS: lógica pura (02/12/2026, pedido dela)
//
// Gestos feitos de etapas encadeadas com janelas de tempo e limiares medidos em PALMAS (punho → base do médio), para
// valerem perto e longe da câmera. Sem AppKit/Vision: compila no simulador (`SIM_MODE=compound`). O app liga isto no
// `GestureDriveTracker.process` (Services/GestureDriveSystem.swift); a ação (⌘M) é do app.
//
// Primeiro gesto: "AGARRAR E JOGAR PARA O DOCK" = mão aberta (150 ms) → punho (cursor congela, janela de 450 ms) →
// empurrão rápido para a DIREITA dela → minimiza a janela ativa. Sem empurrão em 450 ms → vira a EMBREAGEM normal do
// trackpad (sem atalho nenhum). Pausa de 650 ms depois de disparar.

/// Abertura da mão: média da distância das 4 pontas (indicador…mínimo) até o punho, em palmas.
enum HandOpenness: String, Sendable {
    case openHand, closedFist, between

    /// Valor bruto (nil = faltou ponto).
    static func value(_ s: HandSample) -> CGFloat? {
        guard let w = s.p(.wrist), let palm = s.palmSize else { return nil }
        let tips = [HandJoint.indexTip, .middleTip, .ringTip, .littleTip].compactMap { s.p($0) }
        guard tips.count >= 3 else { return nil }
        return tips.map { HandSample.distance($0, w) }.reduce(0, +) / CGFloat(tips.count) / palm
    }

    /// Ponta MAIS longe do punho (palmas). 02/12/2026 (auditoria): só a média deixava o dedo APONTADO (indicador ~1,8,
    /// outros dobrados ~0,9 → média ~1,1) passar por punho: o cursor congelava e "abrir → apontar → puxão para a
    /// direita" minimizava a janela. Punho de verdade = nenhuma ponta esticada.
    static func maxTip(_ s: HandSample) -> CGFloat? {
        guard let w = s.p(.wrist), let palm = s.palmSize else { return nil }
        let tips = [HandJoint.indexTip, .middleTip, .ringTip, .littleTip].compactMap { s.p($0) }
        guard tips.count >= 3 else { return nil }
        return (tips.map { HandSample.distance($0, w) }.max() ?? 0) / palm
    }
}

/// Uma etapa de um gesto composto (para o inspetor desenhar os blocos).
struct CompoundStage: Sendable, Identifiable, Equatable {
    var id: String
    var title: String
    var symbol: String
}

/// Limiares de um gesto composto (o inspetor mexe ao vivo).
struct CompoundThresholds: Sendable, Equatable {
    /// Abertura ≥ isto = mão aberta; ≤ `fistBelow` = punho (entre os dois = mantém o estado anterior).
    var openAbove: CGFloat = 1.55
    var fistBelow: CGFloat = 1.20
    var armHold: TimeInterval = 0.150
    var grabWindow: TimeInterval = 0.450
    /// Empurrão: velocidade horizontal (palmas/s, média dos últimos ~0,1 s), deslocamento mínimo desde o punho (palmas)
    /// e horizontal ≥ `dominance` × vertical.
    var minThrowVelocity: CGFloat = 4.0
    var minThrowDistance: CGFloat = 0.7
    var dominance: CGFloat = 2.0
    var cooldown: TimeInterval = 0.650
    /// Quadros sem mão tolerados (s) sem desmontar o gesto.
    var gapTolerance: TimeInterval = 0.15
    // Blindagem (02/12/2026, auditoria + 50 mil simulações: Tests/AirGesturesStress).
    /// Punho também exige que NENHUMA ponta passe disto (palmas): dedo apontado não é punho.
    var fistMaxTip: CGFloat = 1.45
    /// Tempo que a nova leitura (aberta/punho) tem que durar para a etapa mudar (debounce entre estados).
    var stateDebounce: TimeInterval = 0.035
    /// Depois de a mão deixar de estar aberta, o punho tem que chegar em até este tempo (senão desarma).
    var armToFistMax: TimeInterval = 0.35
    /// Anti "toque de Midas": mão presente sem buraco, com confiança acima de `minConfidence`, por este tempo antes de
    /// a mão aberta poder armar.
    var presenceHold: TimeInterval = 0.120
    var minConfidence: Float = 0.75
    /// Reversão: voltou mais que isto (palmas) do ponto mais à direita, ou andou para a esquerda mais rápido que
    /// `reverseSpeed` (palmas/s) = cancela na hora.
    var reversalDistance: CGFloat = 0.12
    var reverseSpeed: CGFloat = 1.5
}

/// Definição declarativa de um gesto composto (identificador, nome, ícone, etapas, limiares; a ação fica no app).
struct CompoundGestureDefinition: Sendable, Identifiable, Equatable {
    var id: String
    var name: String
    var symbol: String
    var stages: [CompoundStage]
    var thresholds: CompoundThresholds

    static let minimizeToDock = CompoundGestureDefinition(
        id: "minimizeToDock", name: "Agarrar e Jogar para o Dock", symbol: "dock.arrow.down.rectangle",
        stages: [CompoundStage(id: "armedOpen", title: "1. Mão Aberta", symbol: "hand.raised"),
                 CompoundStage(id: "grabWindow", title: "2. Punho Fechado", symbol: "hand.raised.fingers.spread"),
                 CompoundStage(id: "throwRight", title: "3. Empurrão Direita → Minimizar", symbol: "arrow.right.to.line")],
        thresholds: CompoundThresholds())

    /// Todos os gestos compostos conhecidos (acrescentar novos aqui).
    static let all: [CompoundGestureDefinition] = [.minimizeToDock]
}

/// O que o motor diz ao app a cada quadro.
enum CompoundOutput: Sendable, Equatable {
    case none
    /// Cursor congelado (punho logo depois da mão aberta): o app não mexe o cursor neste quadro.
    case freezeCursor
    /// Disparou: o app executa a ação (ou só mostra, no modo sandbox).
    case fired(String)
    /// A janela acabou sem empurrão: o app passa para a embreagem normal.
    case fallbackToClutch
}

/// Estado ao vivo (para o inspetor).
struct CompoundLive: Sendable, Equatable {
    var openness: CGFloat = 0
    var hand: HandOpenness = .between
    /// Etapas acesas (0 = nada, 1 = armado, 2 = punho/janela aberta, 3 = disparou).
    var stage = 0
    var horizontalSpeed: CGFloat = 0
    var horizontalDistance: CGFloat = 0
    var windowLeft: TimeInterval = 0
    var lastFiredAt: TimeInterval = -10
}

/// Motor do "Agarrar e Jogar" (e base para os próximos): uma máquina de estados por gesto.
struct CompoundGestureEngine: Sendable {
    var definition: CompoundGestureDefinition = .minimizeToDock
    private(set) var live = CompoundLive()

    private enum Phase: Equatable { case idle, opening(since: TimeInterval), armed, grab(since: TimeInterval, origin: CGPoint) }
    private var phase: Phase = .idle
    private var hand: HandOpenness = .between
    private var trail: [(t: TimeInterval, p: CGPoint)] = []
    private var cooldownUntil: TimeInterval = -10
    private var lastSeen: TimeInterval = -10
    private var rawClass: HandOpenness = .between
    private var rawSince: TimeInterval = -10
    private var lastOpenAt: TimeInterval = -10
    private var presentSince: TimeInterval?
    private var maxDx: CGFloat = 0

    init() {}

    mutating func reset() {
        phase = .idle; hand = .between; trail.removeAll()
        rawClass = .between; rawSince = -10; maxDx = 0
        let fired = live.lastFiredAt
        live = CompoundLive(); live.lastFiredAt = fired
    }

    /// Um quadro. `palmPoint` = base do médio (centroide), Vision 0…1 SEM espelho; `palm` = régua estável.
    mutating func update(_ s: HandSample?, palm: CGFloat?, at t: TimeInterval, confidence: Float = 1) -> CompoundOutput {
        let th = definition.thresholds
        guard let s, let palm, palm > 0.01, let o = HandOpenness.value(s), let c = s.p(.middleMCP) ?? s.palmCenter else {
            // Quadro sem mão: até `gapTolerance` s o estado segue (o Vision perde ~5% dos quadros; simulação 02/12:
            // sem isso, 4 em 10 arremessos de propósito se perdiam). Mais que isso, a janela de agarrar acaba.
            if t - lastSeen <= definition.thresholds.gapTolerance {
                if case .grab = phase { return .freezeCursor }
                return .none
            }
            if case .grab = phase { phase = .idle; live.stage = 0; return .fallbackToClutch }
            phase = .idle; live.stage = 0
            return .none
        }
        // Presença contínua e confiável (anti "toque de Midas"): só conta para ARMAR; com o gesto em andamento, quadro
        // de confiança baixa não desmonta nada.
        if confidence >= th.minConfidence {
            if presentSince == nil || t - lastSeen > th.gapTolerance { presentSince = t }
        } else if phase == .idle {
            presentSince = nil
        }
        lastSeen = t
        // Leitura do quadro: punho só com TODAS as pontas dobradas (dedo apontado não é punho).
        let mx = HandOpenness.maxTip(s) ?? o
        let cls: HandOpenness = o >= th.openAbove ? .openHand : (o <= th.fistBelow && mx <= th.fistMaxTip ? .closedFist : .between)
        if cls != rawClass { rawClass = cls; rawSince = t }
        // Debounce por TEMPO entre estados (35 ms): um quadro trocado não muda a etapa. "Entre" que dura 0,25 s solta
        // o estado anterior (antes ficava "aberta" para sempre).
        if rawClass != .between, t - rawSince >= th.stateDebounce - 1e-9 { hand = rawClass }
        else if rawClass == .between, t - rawSince >= 0.25 { hand = .between }
        if rawClass == .openHand { lastOpenAt = t }
        live.openness = o; live.hand = hand
        // Espelho: a direita DELA = x da imagem diminuindo.
        let p = CGPoint(x: -c.x / palm, y: c.y / palm)
        trail.append((t, p)); trail.removeAll { t - $0.t > 0.5 }
        let recent = trail.first { t - $0.t <= 0.1 } ?? trail[0]
        let dtv = max(t - recent.t, 1.0 / 240)
        live.horizontalSpeed = (p.x - recent.p.x) / CGFloat(dtv)

        if t < cooldownUntil { phase = .idle; live.stage = 0; return .none }
        switch phase {
        case .idle:
            live.stage = 0; live.horizontalDistance = 0; live.windowLeft = 0
            if hand == .openHand, let ps = presentSince, t - ps >= th.presenceHold - 1e-9 { phase = .opening(since: t) }
            return .none
        case .opening(let since):
            if hand != .openHand { phase = .idle; return .none }
            if t - since >= th.armHold { phase = .armed; live.stage = 1 }
            return .none
        case .armed:
            live.stage = 1
            if hand == .closedFist {
                // O punho tem que vir LOGO depois da mão aberta (fechar a mão leva ~0,1–0,25 s).
                guard t - lastOpenAt <= th.armToFistMax + th.stateDebounce else { phase = .idle; live.stage = 0; return .none }
                phase = .grab(since: t, origin: p); maxDx = 0; live.stage = 2
                return .freezeCursor
            }
            if hand != .openHand, t - lastOpenAt > th.armToFistMax { phase = .idle; live.stage = 0 }
            return .none
        case .grab(let since, let origin):
            live.stage = 2
            let dx = p.x - origin.x, dy = p.y - origin.y
            maxDx = max(maxDx, dx)
            live.horizontalDistance = dx
            live.windowLeft = max(0, th.grabWindow - (t - since))
            // Velocidade só com quadros DEPOIS do punho (antes entrava o movimento de antes do gesto), numa base de
            // 50–100 ms: com 1 quadro de base (8 ms a 120 fps) o ruído do Vision parado já parece 2 palmas/s.
            let ref = trail.first { $0.t >= max(t - 0.1, since) && t - $0.t >= 0.05 } ?? (since, origin)
            let dtr = max(t - ref.t, 1.0 / 240)
            let vx = (p.x - ref.p.x) / CGFloat(dtr), vy = (p.y - ref.p.y) / CGFloat(dtr)
            let solid = dtr >= 0.05 - 1e-9
            live.horizontalSpeed = vx
            // Mão abriu de novo: desistiu (não é embreagem).
            if hand == .openHand { phase = .idle; live.stage = 0; return .none }
            // Reversão: voltou do ponto mais à direita ou foi rápido para a esquerda = cancela NA HORA.
            if (solid && vx < -th.reverseSpeed) || (maxDx > 0.05 && maxDx - dx > th.reversalDistance) {
                phase = .idle; live.stage = 0
                return .fallbackToClutch
            }
            // Vetor de direção: o caminho desde o punho E a velocidade agora apontam para a direita dela.
            if solid, dx >= th.minThrowDistance, vx >= th.minThrowVelocity, dx >= th.dominance * abs(dy), vx >= th.dominance * abs(vy) {
                phase = .idle; live.stage = 3; live.lastFiredAt = t
                cooldownUntil = t + th.cooldown
                return .fired(definition.id)
            }
            if t - since > th.grabWindow {
                phase = .idle; live.stage = 0
                return .fallbackToClutch
            }
            return .freezeCursor
        }
    }
}
