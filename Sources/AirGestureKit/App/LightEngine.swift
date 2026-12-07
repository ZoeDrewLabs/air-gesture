import CoreGraphics
import Foundation

// MARK: - Motor leve / "Modo econômico (MacBook Air)" — Fase 6 (07/12/2026)
//
// Versão AVULSA e independente da "Fase 1 motor leve" que está sendo feita no N.O.A.H. (fps adaptativo 60/30/15,
// recorte da região da mão, 1 mão por padrão, regulador térmico). Tudo aqui é PURO (sem câmera, sem Vision, sem
// ProcessInfo): o `HandCamera` lê o relógio, o `thermalState` e o Low Power Mode e pergunta ao `LightEngine` o que
// fazer com cada quadro. Quando a Fase 1 do N.O.A.H. for mesclada, este arquivo é o ponto de troca: a interface que o
// `HandCamera` usa é `LightEngine.plan(at:demand:cap:)` + `observed(...)` + `ThermalGovernor.cap(...)`.

/// Calor do Mac, no mesmo degrau do `ProcessInfo.ThermalState` (sem depender dele, para testar).
enum ThermalLevel: Int, Sendable, Comparable, CaseIterable {
    case nominal, fair, serious, critical

    static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }

    init(_ s: ProcessInfo.ThermalState) {
        switch s {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .serious
        }
    }
}

/// Regulador térmico: teto de quadros/s que o Vision pode ler, pelo calor e pelo Modo de Pouca Energia.
/// Modo econômico desligado = nenhum teto (60, como antes da Fase 6).
enum ThermalGovernor {
    static func cap(thermal: ThermalLevel, lowPower: Bool, economy: Bool) -> Int {
        guard economy else { return AdaptiveFrameRate.tiers.last! }
        var c: Int
        switch thermal {
        case .nominal: c = 60
        case .fair: c = 30
        case .serious, .critical: c = 15
        }
        if lowPower { c = min(c, 30) }
        return c
    }
}

/// Quanto a mão precisa de quadros agora.
enum FrameDemand: Sendable, Equatable {
    /// Ninguém com a mão à vista: só "procurando" (15/s).
    case idle
    /// Mão à vista, mas sem comandar o cursor (30/s).
    case watching
    /// Mão comandando / pinça / arrasto / rolagem (60/s).
    case active

    var fps: Int {
        switch self {
        case .idle: return 15
        case .watching: return 30
        case .active: return 60
        }
    }
}

/// Taxa adaptativa 60/30/15 com HISTERESE: sobe na hora (a mão nunca espera), desce um degrau por vez e só depois de a
/// demanda menor durar `holdDown` (evita ficar trocando 60↔30 a cada parada curta). O teto térmico vale na hora.
struct AdaptiveFrameRate: Sendable, Equatable {
    static let tiers = [15, 30, 60]
    /// Quanto a demanda menor precisa durar para descer de 60 → 30 e de 30 → 15.
    var holdDown60: TimeInterval = 1.5
    var holdDown30: TimeInterval = 3.0
    private(set) var current = 60
    private var lowerSince: TimeInterval?

    init(start: Int = 60) { current = Self.snap(start) }

    /// Degrau igual ou abaixo de `fps`.
    static func snap(_ fps: Int) -> Int { tiers.last(where: { $0 <= fps }) ?? tiers[0] }

    @discardableResult
    mutating func update(demand: FrameDemand, cap: Int, at t: TimeInterval) -> Int {
        let ceiling = Self.snap(cap)
        let want = min(demand.fps, ceiling)
        if current > ceiling {                  // calor / pouca energia: obedece já
            current = ceiling
            lowerSince = nil
            return current
        }
        if want > current {                     // subir: na hora
            current = want
            lowerSince = nil
        } else if want < current {
            if lowerSince == nil { lowerSince = t }
            let hold = current >= 60 ? holdDown60 : holdDown30
            if let s = lowerSince, t - s >= hold {
                current = Self.tiers.last(where: { $0 < current }) ?? current   // um degrau
                lowerSince = current > want ? t : nil
            }
        } else {
            lowerSince = nil
        }
        return current
    }
}

/// Deixa passar só os quadros que cabem na taxa alvo (a câmera continua no formato dela; o núcleo mede em tempo).
struct FrameGate: Sendable, Equatable {
    private(set) var lastProcessed: TimeInterval = -.infinity
    private var nextDue: TimeInterval = -.infinity
    /// Tremido aceito no relógio da câmera (s).
    var jitter: TimeInterval = 0.005

    /// Agenda em fase: câmera a 60 com alvo 30 = 1 sim, 1 não; alvo 15 = 1 em 4 (sem deriva por arredondamento).
    mutating func admit(at t: TimeInterval, fps: Int) -> Bool {
        let period = 1 / Double(max(fps, 1))
        if nextDue - t > period { nextDue = t }   // a taxa subiu: não espera a agenda velha (mais lenta)
        guard t >= nextDue - jitter else { return false }
        // Atrasou mais de um período (quadros perdidos, taxa mudou): recomeça a agenda daqui.
        nextDue = t - nextDue > period ? t + period : nextDue + period
        lastProcessed = t
        return true
    }

    mutating func reset() { lastProcessed = -.infinity; nextDue = -.infinity }
}

/// Região de interesse do Vision em volta da mão travada (coordenadas normalizadas do Vision, origem embaixo à esquerda).
struct HandRegion: Sendable, Equatable {
    /// Folga em volta da caixa dos pontos da mão, em frações do lado maior dela.
    var margin: CGFloat = 0.75
    /// Lado mínimo da região (fração da imagem): mão pequena/longe não vira um recorte minúsculo.
    var minSide: CGFloat = 0.4
    private(set) var box: CGRect?

    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    mutating func follow(_ points: [CGPoint]) {
        guard points.count >= 4, let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(),
              let y0 = points.map(\.y).min(), let y1 = points.map(\.y).max() else { box = nil; return }
        let side = max(x1 - x0, y1 - y0)
        let pad = side * margin
        var w = max(x1 - x0 + 2 * pad, minSide), h = max(y1 - y0 + 2 * pad, minSide)
        w = min(w, 1); h = min(h, 1)
        let cx = (x0 + x1) / 2, cy = (y0 + y1) / 2
        let x = min(max(cx - w / 2, 0), 1 - w), y = min(max(cy - h / 2, 0), 1 - h)
        let r = CGRect(x: x, y: y, width: w, height: h)
        // Quase a imagem inteira: não vale recortar.
        box = r.width * r.height > 0.8 ? nil : r
    }

    mutating func lost() { box = nil }

    /// Ponto relativo à região → ponto na imagem inteira.
    static func toImage(_ p: CGPoint, region r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height)
    }
}

/// Os pontos que o Vision devolve com `regionOfInterest` vêm na imagem inteira ou relativos à região? A documentação
/// não é clara para a pose da mão (o detector de retângulos devolve na imagem inteira). Decide sozinho no primeiro
/// quadro recortado: a interpretação mais perto do último pulso visto na imagem inteira ganha, e fica.
struct RegionCoordinateProbe: Sendable, Equatable {
    /// nil = ainda não sabe; true = relativos à região; false = imagem inteira.
    private(set) var relative: Bool?

    mutating func resolve(raw: CGPoint, region: CGRect, lastFull: CGPoint?) -> CGPoint {
        if let relative { return relative ? HandRegion.toImage(raw, region: region) : raw }
        let mapped = HandRegion.toImage(raw, region: region)
        guard let last = lastFull else { return region.contains(raw) ? raw : mapped }
        let dRaw = hypot(raw.x - last.x, raw.y - last.y), dMap = hypot(mapped.x - last.x, mapped.y - last.y)
        // Só decide com diferença clara (região grande ≈ imagem inteira não diz nada).
        if abs(dRaw - dMap) > 0.05 { relative = dMap < dRaw }
        return dMap < dRaw ? mapped : raw
    }
}

/// O que fazer com o quadro.
struct LightPlan: Sendable, Equatable {
    var process: Bool
    var maxHands: Int
    /// `HandRegion.full` = imagem inteira.
    var region: CGRect
    /// Quadro de varredura (2 mãos, imagem inteira) — procura a segunda mão / a mão principal que voltou.
    var scan: Bool
    var fps: Int
}

/// Junta taxa adaptativa, portão de quadros, recorte e varredura periódica de 2 mãos.
struct LightEngine: Sendable {
    var enabled = true
    var rate = AdaptiveFrameRate()
    var gate = FrameGate()
    var region = HandRegion()
    var coords = RegionCoordinateProbe()
    /// De quanto em quanto tempo um quadro inteiro com 2 mãos (zoom com as duas mãos, troca de mão principal).
    var scanEvery: TimeInterval = 1.0
    /// Segunda mão vista na varredura = 2 mãos e imagem inteira por este tempo depois da última vez que apareceu.
    var twoHandHold: TimeInterval = 2.0
    private(set) var lastScan: TimeInterval = -.infinity
    private(set) var twoHandsUntil: TimeInterval = -.infinity
    /// Último pulso (imagem inteira) — referência do `RegionCoordinateProbe`.
    private(set) var lastWristFull: CGPoint?

    mutating func reset() {
        rate = AdaptiveFrameRate(); gate.reset(); region.lost()
        lastScan = -.infinity; twoHandsUntil = -.infinity; lastWristFull = nil
    }

    mutating func plan(at t: TimeInterval, demand: FrameDemand, cap: Int) -> LightPlan {
        guard enabled else {
            return LightPlan(process: true, maxHands: 2, region: HandRegion.full, scan: false, fps: AdaptiveFrameRate.tiers.last!)
        }
        let fps = rate.update(demand: demand, cap: cap, at: t)
        guard gate.admit(at: t, fps: fps) else {
            return LightPlan(process: false, maxHands: 1, region: HandRegion.full, scan: false, fps: fps)
        }
        let twoHands = t < twoHandsUntil
        let scan = !twoHands && t - lastScan >= scanEvery
        if scan { lastScan = t }
        if twoHands || scan {
            return LightPlan(process: true, maxHands: 2, region: HandRegion.full, scan: scan, fps: fps)
        }
        // 1 mão só com a mão principal TRAVADA no recorte; sem recorte (ninguém travado) = 2 mãos na imagem inteira, para
        // o `HandLock` nunca entregar o comando à outra mão só porque o Vision achou ela primeiro (a taxa aí é baixa).
        guard let box = region.box else {
            return LightPlan(process: true, maxHands: 2, region: HandRegion.full, scan: false, fps: fps)
        }
        return LightPlan(process: true, maxHands: 1, region: box, scan: false, fps: fps)
    }

    /// Depois do Vision: `hands` = quantas mãos passaram da confiança; `controlled` = pontos (imagem inteira) da mão
    /// que comanda (nil = nenhuma travada); `wrist` = pulso dela.
    mutating func observed(_ p: LightPlan, hands: Int, controlled: [CGPoint]?, wrist: CGPoint?, at t: TimeInterval) {
        guard enabled, p.process else { return }
        if p.maxHands >= 2, hands >= 2 { twoHandsUntil = t + twoHandHold }
        if let controlled, !controlled.isEmpty { region.follow(controlled) } else { region.lost() }
        if p.region == HandRegion.full, let wrist { lastWristFull = wrist }
    }

    /// Ponto do Vision → imagem inteira, conforme a região usada no quadro.
    mutating func toImage(_ raw: CGPoint, plan p: LightPlan) -> CGPoint {
        guard p.region != HandRegion.full else { return raw }
        return coords.resolve(raw: raw, region: p.region, lastFull: lastWristFull)
    }
}
