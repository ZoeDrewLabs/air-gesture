import Foundation

// MARK: - Detector de presença do Air Gesture (02/12/2026, pedido dela)
//
// "Quando não tiver ninguém na frente do computador, ele desliga o modo de captura para não ficar gastando memória nem
// bateria e só volta quando for detectado. Detectou a pessoa, aí libera o movimento para rastrear a mão."
// Peça pura (testada em Tests/GestureDriveTests.swift); quem lê a câmera é `GestureCameraFeed`.
//
// Níveis:
//  - presente: rastreio da mão normal (o Vision das mãos roda);
//  - ausente: ninguém (rosto, tronco ou mão) há `absentAfter` s → o Vision das mãos PARA; só uma conferência barata de
//    presença (rosto + tronco) a cada `absentCheckEvery` s, nos quadros pequenos;
//  - longe: ausente há mais `deepAfter` s (ou a tela dormiu/bloqueou) → a sessão da câmera é PARADA; a cada `probeEvery`
//    s ela abre por `probeFor` s só para conferir presença.
// Volta a "presente" com `confirmChecks` conferências seguidas vendo alguém (uma leitura falsa não acorda).

struct PresenceGate: Sendable {
    enum Level: String, Sendable { case present = "presente", absent = "ausente", deep = "longe" }

    var absentAfter: TimeInterval = 30
    var deepAfter: TimeInterval = 120
    var absentCheckEvery: TimeInterval = 1
    /// Com a pessoa presente e sem mão no quadro, confere rosto/tronco a cada tanto (a mão vista já conta).
    var presentCheckEvery: TimeInterval = 2
    var confirmChecks = 2
    var probeEvery: TimeInterval = 8
    var probeFor: TimeInterval = 1.5

    private(set) var level: Level = .present
    private(set) var lastSeen: TimeInterval
    private var streak = 0

    init(now: TimeInterval = 0) { lastSeen = now }

    /// Uma conferência (ou um quadro com mão). Devolve o nível novo quando muda.
    mutating func observe(person: Bool, at t: TimeInterval) -> Level? {
        if person {
            lastSeen = t
            if level == .present { streak = 0; return nil }
            streak += 1
            if streak >= confirmChecks { streak = 0; level = .present; return .present }
            return nil
        }
        streak = 0
        return tick(at: t)
    }

    /// Passagem do tempo (também sem quadros). Devolve o nível novo quando muda.
    mutating func tick(at t: TimeInterval) -> Level? {
        let away = t - lastSeen
        switch level {
        case .present where away > absentAfter:
            level = .absent; return .absent
        case .absent where away > absentAfter + deepAfter:
            level = .deep; return .deep
        default:
            return nil
        }
    }

    /// Tela dormiu / sessão bloqueada: vai direto para "longe". Acordou: volta a conferir (ausente), sem esperar.
    mutating func screen(asleep: Bool, at t: TimeInterval) -> Level? {
        if asleep {
            guard level != .deep else { return nil }
            level = .deep; streak = 0; return .deep
        }
        guard level == .deep else { return nil }
        level = .absent; streak = 0
        lastSeen = t - absentAfter   // conta "longe" de novo só depois de `deepAfter` sem ninguém
        return .absent
    }

    /// O Vision das mãos roda neste nível?
    var tracksHands: Bool { level == .present }
}
