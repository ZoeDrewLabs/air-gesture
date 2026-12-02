import Foundation
import CoreGraphics
import Synchronization

// MARK: - Air Gesture: núcleo HEADLESS do cursor (02/12/2026, pedido dela: auditoria + 50 mil simulações)
//
// Matemática e decisões do cursor sem câmera, sem AppKit e sem postar evento: quem entrega os quadros é um
// `HandPoseSource` (câmera de verdade ou mão sintética) e quem recebe os eventos é um `CursorEventSink` (Quartz de
// verdade, fora da MainActor, ou um gravador nos testes — o cursor do sistema não se mexe durante os testes).
// Validado por `Tests/AirGesturesStress` (`swift test -c release`: 50 mil sessões simuladas, 30–120 fps).
//
// Tudo é medido em TEMPO (dt real do relógio monotônico do quadro) e em PALMAS (punho → base do médio), nunca em
// contagem de quadros nem em pixels da imagem: o mesmo gesto vale a 30 e a 120 fps, a 35 e a 90 cm da câmera.

/// Um quadro da mão. `time` = relógio monotônico da captura (s). `sample` nil = sem mão no quadro.
struct AirHandFrame: Sendable {
    var time: TimeInterval
    var sample: HandSample?
    /// Confiança da observação do Vision (0…1).
    var confidence: Float

    init(time: TimeInterval, sample: HandSample?, confidence: Float) {
        self.time = time; self.sample = sample; self.confidence = confidence
    }
}

/// Fonte de quadros da mão (câmera + Vision no app; mão sintética nos testes).
protocol HandPoseSource: AnyObject, Sendable {
    func start(_ deliver: @escaping @Sendable (AirHandFrame) -> Void)
    func stop()
}

/// O que o núcleo pede ao sistema. Pontos em coordenadas GLOBAIS do Quartz (origem no canto de cima à esquerda da
/// tela principal, y para baixo; outras telas podem ter coordenadas negativas).
enum CursorEvent: Sendable, Equatable {
    case move(CGPoint)
    case leftDown(CGPoint)
    case leftDragged(CGPoint)
    case leftUp(CGPoint)
    /// Gesto composto disparado (o app executa a ação, ex.: ⌘M).
    case compound(String)
}

/// Destino dos eventos (Quartz de verdade ou gravador de teste).
protocol CursorEventSink: Sendable {
    func send(_ event: CursorEvent)
}

/// Posta os eventos no Quartz numa fila serial PRÓPRIA (fora da MainActor; a ordem dos eventos é mantida).
/// O `CGEvent` é criado dentro da fila: só valores `Sendable` atravessam a fronteira.
final class QuartzCursorEventSink: CursorEventSink {
    private let queue: DispatchQueue
    private let marker: Int64

    init(marker: Int64, label: String = "noah.airgestures.quartz") {
        self.marker = marker
        self.queue = DispatchQueue(label: label, qos: .userInteractive)
    }

    func send(_ event: CursorEvent) {
        let marker = self.marker
        queue.async {
            let type: CGEventType, p: CGPoint
            switch event {
            case .move(let q): type = .mouseMoved; p = q
            case .leftDown(let q): type = .leftMouseDown; p = q
            case .leftDragged(let q): type = .leftMouseDragged; p = q
            case .leftUp(let q): type = .leftMouseUp; p = q
            case .compound: return   // ação do app, não é evento de mouse
            }
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
            e.setIntegerValueField(.eventSourceUserData, value: marker)
            e.post(tap: .cghidEventTap)
        }
    }
}

/// Liga fonte → núcleo → destino FORA da MainActor: cada quadro entra numa fila serial própria (um de cada vez, na
/// ordem de chegada); o estado do núcleo fica num `Mutex` (leitura segura de qualquer thread para o inspetor).
final class AirGestureDriver: Sendable {
    private let queue: DispatchQueue
    private let state: Mutex<AirGestureEngine>
    private let source: any HandPoseSource
    private let sink: any CursorEventSink

    init(engine: AirGestureEngine, source: any HandPoseSource, sink: any CursorEventSink,
         label: String = "noah.airgestures.engine") {
        self.state = Mutex(engine)
        self.source = source
        self.sink = sink
        self.queue = DispatchQueue(label: label, qos: .userInteractive)
    }

    func start() {
        source.start { [weak self] frame in
            guard let self else { return }
            self.queue.async { self.process(frame) }
        }
    }

    func stop() { source.stop() }

    /// Processa um quadro já (também usado pelos testes). Os eventos saem na ordem, dentro da seção crítica.
    func process(_ frame: AirHandFrame) {
        let sink = self.sink
        state.withLock { engine in engine.step(frame) { sink.send($0) } }
    }

    /// Espera os quadros já enfileirados terminarem (testes / desligar com ordem).
    func drain() { queue.sync {} }

    /// Cópia do estado do núcleo (cursor, fase, presença) — de qualquer thread.
    var snapshot: AirGestureEngine { state.withLock { $0 } }
}

// MARK: - Telas (vários monitores)

/// Retângulos das telas ativas em coordenadas globais do Quartz.
struct DisplayLayout: Sendable, Equatable {
    var displays: [CGRect]

    init(displays: [CGRect]) {
        self.displays = displays.filter { $0.width > 0 && $0.height > 0 }
        if self.displays.isEmpty { self.displays = [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
    }

    /// Telas ativas agora (CoreGraphics; pode ser chamado de qualquer thread).
    static func active() -> DisplayLayout {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return DisplayLayout(displays: [CGDisplayBounds(CGMainDisplayID())])
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return DisplayLayout(displays: [CGDisplayBounds(CGMainDisplayID())])
        }
        return DisplayLayout(displays: ids.prefix(Int(count)).map { CGDisplayBounds($0) })
    }

    /// Último pixel endereçável de uma tela (o cursor nunca fica em maxX/maxY, que já é a tela vizinha ou o nada).
    private static func clamp(_ p: CGPoint, to r: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX - 1), y: min(max(p.y, r.minY), r.maxY - 1))
    }

    func contains(_ p: CGPoint) -> Bool {
        displays.contains { p.x >= $0.minX && p.x <= $0.maxX - 1 && p.y >= $0.minY && p.y <= $0.maxY - 1 }
    }

    /// Ponto mais perto dentro de ALGUMA tela (passa de uma tela para a vizinha; encosta nas bordas de fora).
    func clamp(_ p: CGPoint) -> CGPoint {
        if contains(p) { return p }
        var best = Self.clamp(p, to: displays[0])
        var bestD = hypot(best.x - p.x, best.y - p.y)
        for r in displays.dropFirst() {
            let q = Self.clamp(p, to: r)
            let d = hypot(q.x - p.x, q.y - p.y)
            if d < bestD { best = q; bestD = d }
        }
        return best
    }

    /// Tela que contém o ponto (ou a mais perto).
    func display(containing p: CGPoint) -> CGRect {
        let q = clamp(p)
        return displays.first { q.x >= $0.minX && q.x <= $0.maxX - 1 && q.y >= $0.minY && q.y <= $0.maxY - 1 } ?? displays[0]
    }

    /// Ponto do Vision (0…1, origem EMBAIXO à esquerda, imagem SEM espelho) → ponto do Quartz numa tela, com o espelho
    /// (a direita dela é a direita da tela) e o y invertido. Exato nas pontas: (1,1) → canto de cima à esquerda.
    static func quartzPoint(fromVision v: CGPoint, in r: CGRect, mirrored: Bool = true) -> CGPoint {
        let u = mirrored ? 1 - v.x : v.x
        let p = CGPoint(x: r.minX + u * (r.width - 1), y: r.minY + (1 - v.y) * (r.height - 1))
        return clamp(p, to: r)
    }

    /// Ponto do Cocoa (`NSEvent.mouseLocation`: origem EMBAIXO da tela principal) → Quartz global.
    static func quartzPoint(fromCocoa p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }
}

// MARK: - Filtro One Euro com piso de ruído e confiança

/// One Euro (Casiez et al.) em 2D com dt REAL. Duas mudanças medidas nas simulações: (1) a velocidade só abre o filtro
/// acima de `speedFloor` (o ruído do Vision parado dá ~0,2 palma/s de "velocidade" e abria o filtro à toa);
/// (2) `trust` (confiança do quadro) reduz o passo — quadro duvidoso pesa menos.
struct AdaptiveOneEuro2D: Sendable {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double
    var speedFloor: Double

    private(set) var value: CGPoint?
    private var dx = 0.0, dy = 0.0
    /// Velocidade suavizada (unidades/s).
    private(set) var speed = 0.0

    init(minCutoff: Double, beta: Double, dCutoff: Double, speedFloor: Double) {
        self.minCutoff = minCutoff; self.beta = beta; self.dCutoff = dCutoff; self.speedFloor = speedFloor
    }

    @inline(__always) static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1.0 / (2 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    mutating func reset(to p: CGPoint? = nil) { value = p; dx = 0; dy = 0; speed = 0 }

    /// `externalSpeed`: velocidade medida fora (ex.: inclinação por mínimos quadrados numa janela de tempo), que é mais
    /// estável que a derivada suavizada — esta fica mais ruidosa quanto MAIOR a taxa de quadros.
    mutating func filter(_ x: CGPoint, dt: Double, trust: Double = 1, externalSpeed: Double? = nil) -> CGPoint {
        guard let prev = value, dt > 0 else { value = x; dx = 0; dy = 0; speed = 0; return x }
        let rx = (Double(x.x) - Double(prev.x)) / dt, ry = (Double(x.y) - Double(prev.y)) / dt
        let ad = Self.alpha(dCutoff, dt)
        dx += ad * (rx - dx); dy += ad * (ry - dy)
        speed = externalSpeed ?? (dx * dx + dy * dy).squareRoot()
        let cutoff = minCutoff + beta * max(0, speed - speedFloor)
        let a = Self.alpha(cutoff, dt) * min(max(trust, 0.05), 1)
        let out = CGPoint(x: Double(prev.x) + a * (Double(x.x) - Double(prev.x)),
                          y: Double(prev.y) + a * (Double(x.y) - Double(prev.y)))
        value = out
        return out
    }
}

// MARK: - Configuração

struct AirGestureConfig: Sendable, Equatable {
    // Filtro (espaço da palma). A velocidade que abre o filtro é a inclinação por mínimos quadrados do caminho da mão
    // nos últimos `speedWindow` s (palmas/s): o ruído dela CAI com mais quadros por segundo.
    var minCutoff: Double = 0.35
    var beta: Double = 3.0
    var dCutoff: Double = 1.0
    var speedFloor: Double = 0.12
    var speedWindow: TimeInterval = 0.25
    // Trava de repouso (espaço da palma, mesma ideia da zona morta parada de 0,012 palma do app): mão parada
    // (< `restSpeed` por `restHold`) = cursor travado; solta quando a mão passa de `restRadius` (só o excedente anda,
    // sem pulo) ou acelera acima de `restReleaseSpeed`. Não vale no arrasto (arrasto fino sub-pixel continua livre).
    var restSpeed: Double = 0.10
    var restHold: TimeInterval = 0.12
    var restRadius: Double = 0.004
    var restReleaseSpeed: Double = 0.6
    /// Mão que treme (02/12/2026): intenção (palmas/s, média por ciclo de tremor) abaixo disto = "parada tremendo";
    /// o raio da trava passa a cobrir `tremorRadiusGain` × a amplitude do tremor, até `tremorRadiusMax` palma.
    var tremorIntentSpeed: Double = 0.12
    var tremorRadiusGain: Double = 1.3
    var tremorRadiusMax: Double = 0.06
    /// Raio da trava antes de medir o ruído (palma): cobre um tremor essencial forte (0,028 + harmônica).
    var restRadiusUnknown: Double = 0.04
    /// Janela (s) da estimativa de intenção/amplitude do tremor.
    var tremorWindow: Double = 0.3
    // Curva balística (mesma forma do `RelativeCursorMapper`)
    var gainPxPerPalm: Double = 700
    var baseGain: Double = 1.0
    var maxGain: Double = 4.2
    var accelExponent: Double = 1.6
    var accelSpeedRef: Double = 14
    /// Rampa do meio suave (0 = potência pura; 1 = rampa em S) — mesma conta do mapeador (`BallisticCurve`).
    var accelSoftness: Double = BallisticCurve.defaultSoftness
    // Zona morta (px) escalada pela profundidade: palma grande (perto, ~35 cm) = 1,5 px; pequena (~90 cm) = 2,0 px.
    var deadzoneNear: Double = 1.5
    var deadzoneFar: Double = 2.0
    var palmNear: Double = 0.22
    var palmFar: Double = 0.085
    /// Acima desta velocidade do cursor (px/s) a zona morta sai do caminho (movimento de verdade sem atraso).
    var deadzoneMaxSpeed: Double = 120
    // Pinça (razão polegar–indicador ÷ palma)
    var aimCaptureRatio: Double = 0.55
    var approachRatio: Double = 0.34
    var pressRatio: Double = 0.22
    var releaseRatio: Double = 0.30
    /// Amortecimento do deslocamento do `indexMCP` na aproximação (0,85 = anda só 15%).
    var dipDamping: Double = 0.85
    var pressConfirm: TimeInterval = 0.030
    var releaseConfirm: TimeInterval = 0.030
    /// Mão andando mais rápido que isto (palmas/s) não começa pinça (gesticulação de conversa).
    var pressMaxHandSpeed: Double = 0.8
    var dragConfirmPx: Double = 6
    var dragConfirmHold: TimeInterval = 0.040
    /// Média do caminho da mão para medir os 6 px do arrasto (o ruído parado não vira arrasto).
    var dragSmoothTau: TimeInterval = 0.15
    /// Soltura: razão subindo isto acima do mínimo do arrasto = os dedos começaram a abrir (o cursor segura ali).
    var releaseOpenMargin: Double = 0.06
    /// Ao apertar, o clique cai onde o cursor estava quando o polegar começou a chegar (até este raio).
    var rewindMaxPx: Double = 12
    /// Início da pinça = razão (suavizada) caiu isto abaixo do patamar de descanso dos últimos 0,4 s.
    var aimOnsetDrop: Double = 0.03
    var restAfterRelease: TimeInterval = 0.12
    // Presença (anti "toque de Midas")
    var engageHold: TimeInterval = 0.120
    var engageConfidence: Float = 0.75
    var lostConfidence: Float = 0.30
    var occlusionHold: TimeInterval = 0.25
    var reengageAfter: TimeInterval = 0.50
    /// Região da imagem (Vision 0…1) em que a palma tem que estar para o cursor assumir.
    var roi = CGRect(x: 0.04, y: 0.03, width: 0.92, height: 0.92)
    // Tempo
    var maxDt: TimeInterval = 0.10
    var rulerTau: TimeInterval = 0.40
    var maxJumpPalms: Double = 0.8
    // Gestos compostos
    var compound = CompoundThresholds()

    init() { compound.minConfidence = 0.35 }

    func ballisticFactor(_ speed: Double) -> Double {
        let x = min(1, max(0, speed / max(accelSpeedRef, 0.001)))
        return baseGain + (maxGain - baseGain) * BallisticCurve.shape(x, exponent: accelExponent, softness: accelSoftness)
    }

    func deadzone(palm: Double) -> Double {
        let k = min(1, max(0, (palmNear - palm) / max(palmNear - palmFar, 0.001)))
        return deadzoneNear + (deadzoneFar - deadzoneNear) * k
    }

    /// Câmera comum (~30 fps) e câmera dedicada de 120 fps: os números são em segundos/palmas e valem para as duas;
    /// a de 120 fps aguenta um corte parado um pouco mais alto (mais quadros = mais média) com o mesmo tremor.
    static let camera30 = AirGestureConfig()
    static var camera120: AirGestureConfig { var c = AirGestureConfig(); c.minCutoff = 0.45; return c }
}

// MARK: - Núcleo

struct AirGestureEngine: Sendable {
    enum PinchPhase: Sendable, Equatable { case idle, approaching, pressed, dragging }

    var config: AirGestureConfig
    var layout: DisplayLayout
    private(set) var cursor: CGPoint
    private(set) var engaged = false
    private(set) var phase: PinchPhase = .idle
    private(set) var compound = CompoundGestureEngine()
    /// Quadros descartados por relógio fora de ordem (diagnóstico).
    private(set) var staleFrames = 0

    private var lastTime: TimeInterval?
    private var lastPresentAt: TimeInterval?
    private var stableSince: TimeInterval?
    private var ruler: Double?
    private var prevMCP: CGPoint?
    /// Mão do último quadro (`HandSample.hand`): mudou = outra mão, recomeça a medida.
    private var lastHand = 0
    /// Lado pela GEOMETRIA da mão (polegar/mindinho de que lado da linha punho→médio): a esquerda é o espelho da
    /// direita. Virou de um quadro para o outro = é outra mão (o Vision trocou as mãos com o rótulo errado).
    private var lastGeo = 0
    /// Caminho integrado em palmas: amortecido (guia o cursor) e sem amortecimento (mede arrasto e velocidade da mão).
    private var pathDamped = CGPoint.zero
    private var pathRaw = CGPoint.zero
    private var euro: AdaptiveOneEuro2D
    private var lastFiltered: CGPoint?
    private var rawCursor: CGPoint
    private var deadbandAnchor: CGPoint?
    private var clutched = false
    // Pinça
    private var aimPoint: CGPoint?
    private var belowPressSince: TimeInterval?
    private var aboveReleaseSince: TimeInterval?
    private var dragOverSince: TimeInterval?
    private var pressPoint: CGPoint = .zero
    private var openingHold: CGPoint?
    private var restUntil: TimeInterval = -1
    // Velocidade por mínimos quadrados (janela de tempo) e trava de repouso
    private var lsBuf: [(t: Double, x: Double, y: Double)] = []
    private(set) var handSpeed: Double = 0
    /// Ruído medido do caminho (palmas, desvio por eixo em torno da reta dos mínimos quadrados) e o erro-padrão da
    /// velocidade. De longe (palma pequena) o mesmo ruído da câmera vale mais palmas: os limiares de repouso crescem
    /// junto, em vez de o cursor tremer a 90 cm.
    private(set) var pathNoise: Double = 0
    private var speedSE: Double = 0
    private var slowSince: TimeInterval?
    private(set) var restLocked = false
    private var restAnchor = CGPoint.zero
    /// Desvio acumulado entre o caminho filtrado e o efetivo (só importa a diferença entre quadros: modo relativo).
    private var restOffset = CGPoint.zero
    // Arrasto
    private var rawSmooth: CGPoint?
    private var pressRawSmooth = CGPoint.zero
    private var ratioSmooth: Double?
    private var minDragRatio = 1.0
    private var dragHist: [(t: Double, p: CGPoint, r: Double)] = []
    private var ratioRate = 0.0
    private var minPressRatio = 1.0
    private var maxSpeedBelowPress = 0.0
    private var approachMaxSpeed = 0.0
    private var aimHist: [(t: Double, p: CGPoint, r: Double, locked: Bool)] = []
    private var refSum = CGPoint.zero, refN = 0, refStart: TimeInterval = 0
    /// MÃO QUE TREME (02/12/2026, pedido dela: "mais firme mesmo com a mão tremendo"). Histórico curto do caminho
    /// (sem filtro e filtrado) para medir a INTENÇÃO (média de um ciclo de tremor, 0,1 s, que cancela o vai-e-volta de
    /// 8–12 Hz) e a AMPLITUDE do tremor (quanto o filtrado oscila em volta da própria média).
    private var tremBuf: [(t: Double, raw: CGPoint, f: CGPoint)] = []
    private(set) var intentSpeed: Double = 0
    private(set) var tremorSpread: Double = 0
    /// Janela de intenção ainda curta (recém-engatado): a velocidade sozinha não solta a trava, só a distância.
    private var intentKnown = false

    init(config: AirGestureConfig = .camera30, layout: DisplayLayout, cursor: CGPoint) {
        self.config = config
        self.layout = layout
        let c = layout.clamp(cursor)
        self.cursor = c
        self.rawCursor = c
        self.euro = AdaptiveOneEuro2D(minCutoff: config.minCutoff, beta: config.beta, dCutoff: config.dCutoff, speedFloor: config.speedFloor)
        compound.definition.thresholds = config.compound
    }

    private mutating func rebase() {
        prevMCP = nil
        lastFiltered = nil
        euro.reset(to: .zero)   // começa do zero do caminho (não da 1ª amostra ruidosa)
        pathDamped = .zero; pathRaw = .zero
        lsBuf.removeAll(keepingCapacity: true); handSpeed = 0; speedSE = 0
        // Engata travado: o portão de presença já exigiu mão estável; a trava solta sozinha quando ela andar.
        slowSince = nil; restLocked = true; restAnchor = .zero; restOffset = .zero; pathNoise = 0
        rawSmooth = nil
        tremBuf.removeAll(keepingCapacity: true); intentSpeed = 0; tremorSpread = 0; intentKnown = false
        rawCursor = cursor
        deadbandAnchor = cursor
    }

    /// Inclinação (palmas/s) do caminho sem amortecimento por mínimos quadrados nos últimos `speedWindow` s.
    /// Ao contrário da derivada quadro a quadro, mais quadros = estimativa MAIS precisa (independe do fps).
    private mutating func lsSpeed(_ t: Double, _ p: CGPoint) -> Double? {
        lsBuf.append((t, Double(p.x), Double(p.y)))
        let cut = t - config.speedWindow
        var drop = 0
        while drop < lsBuf.count - 1, lsBuf[drop].t < cut { drop += 1 }
        if drop > 0 { lsBuf.removeFirst(drop) }
        let n = Double(lsBuf.count)
        // Pelo menos 5 amostras E 100 ms de janela: com 30 ms a inclinação do ruído dá "picos" de velocidade.
        guard lsBuf.count >= 5, lsBuf[lsBuf.count - 1].t - lsBuf[0].t >= 0.1 else { return nil }
        var st = 0.0, sx = 0.0, sy = 0.0
        for e in lsBuf { st += e.t; sx += e.x; sy += e.y }
        let mt = st / n, mx = sx / n, my = sy / n
        var stt = 0.0, stx = 0.0, sty = 0.0
        for e in lsBuf { let dt = e.t - mt; stt += dt * dt; stx += dt * (e.x - mx); sty += dt * (e.y - my) }
        guard stt > 1e-9 else { return nil }
        let vx = stx / stt, vy = sty / stt
        let v = (vx * vx + vy * vy).squareRoot()
        if lsBuf.count >= 5 {
            var rss = 0.0
            for e in lsBuf {
                let dt = e.t - mt
                let rx = e.x - mx - vx * dt, ry = e.y - my - vy * dt
                rss += rx * rx + ry * ry
            }
            let sig = (rss / (2 * (n - 2))).squareRoot()
            if v < 0.5 {
                let span = lsBuf[lsBuf.count - 1].t - lsBuf[lsBuf.count - 2].t
                // Sobe rápido (confiança caiu = ruído maior já), desce devagar.
                let k = 1 - exp(-max(span, 0.001) / (sig > pathNoise ? 0.08 : 0.6))
                pathNoise = pathNoise == 0 ? sig : pathNoise + (sig - pathNoise) * k
            }
            speedSE = pathNoise * (2 / stt).squareRoot()
        }
        return v
    }

    /// Velocidade "agora" (últimos 120 ms): a janela longa atrasa no começo de um movimento — um toque do polegar no
    /// meio de um gesto rápido de conversa não pode ver "mão parada".
    private func recentSpeed(_ t: Double) -> Double {
        var n = 0.0, st = 0.0, sx = 0.0, sy = 0.0
        for e in lsBuf.reversed() { if t - e.t > 0.12 { break }; n += 1; st += e.t; sx += e.x; sy += e.y }
        guard n >= 3 else { return handSpeed }
        let mt = st / n, mx = sx / n, my = sy / n
        var stt = 0.0, stx = 0.0, sty = 0.0
        for e in lsBuf.reversed() {
            if t - e.t > 0.12 { break }
            let dt = e.t - mt; stt += dt * dt; stx += dt * (e.x - mx); sty += dt * (e.y - my)
        }
        guard stt > 1e-9 else { return handSpeed }
        // Sem desconto de ruído de propósito: na dúvida, NÃO clicar (clique fantasma é pior que clique perdido).
        return max(handSpeed, ((stx / stt) * (stx / stt) + (sty / stt) * (sty / stt)).squareRoot())
    }

    /// +1 / −1 conforme o lado em que ficam indicador e mindinho em relação ao eixo punho → base do médio; 0 = mão de
    /// lado (sem decisão). Não diz "direita/esquerda" de verdade (palma virada inverte); serve para ver a TROCA.
    static func geometricSide(_ s: HandSample) -> Int {
        guard let w = s.p(.wrist), let m = s.p(.middleMCP), let i = s.p(.indexMCP), let l = s.p(.littleMCP) else { return 0 }
        let ax = m.x - w.x, ay = m.y - w.y, bx = l.x - i.x, by = l.y - i.y
        let na = hypot(ax, ay), nb = hypot(bx, by)
        guard na > 1e-6, nb > 1e-6 else { return 0 }
        let c = (bx * ay - by * ax) / (na * nb)
        return c > 0.35 ? 1 : (c < -0.35 ? -1 : 0)
    }

    /// O app moveu o cursor por fora (toque no ar, permanência, volta da pinça, mouse físico): o núcleo continua DALI.
    /// Só translada tudo o que está em coordenadas de tela — filtro, trava de repouso e pinça seguem intactos (sem pulo
    /// nem reinício). Sem efeito se o ponto já é o do núcleo.
    mutating func follow(_ p: CGPoint) {
        let q = layout.clamp(p)
        let dx = q.x - cursor.x, dy = q.y - cursor.y
        guard abs(dx) >= 0.01 || abs(dy) >= 0.01 else { return }
        func sh(_ v: CGPoint) -> CGPoint { CGPoint(x: v.x + dx, y: v.y + dy) }
        cursor = q
        rawCursor = sh(rawCursor)
        deadbandAnchor = deadbandAnchor.map(sh)
        aimPoint = aimPoint.map(sh)
        pressPoint = sh(pressPoint)
        openingHold = openingHold.map(sh)
        for i in dragHist.indices { dragHist[i].p = sh(dragHist[i].p) }
        for i in aimHist.indices { aimHist[i].p = sh(aimHist[i].p) }
    }

    private mutating func moveCursor(to p: CGPoint, emit: (CursorEvent) -> Void) {
        guard hypot(p.x - cursor.x, p.y - cursor.y) >= 0.001 else { return }
        cursor = p
        emit(phase == .dragging ? .leftDragged(p) : .move(p))
    }

    /// Um quadro. Os eventos saem por `emit` na ordem certa; nada aqui posta evento sozinho.
    mutating func step(_ f: AirHandFrame, emit: (CursorEvent) -> Void) {
        let t = f.time
        if let lt = lastTime, t <= lt { staleFrames += 1; return }   // relógio monotônico: quadro velho/fora de ordem
        let dt = min(max(lastTime.map { t - $0 } ?? (1.0 / 60), 0.0005), config.maxDt)
        lastTime = t
        let c = config

        guard let s = f.sample, f.confidence >= c.lostConfidence, let palmFrame = s.palmSize,
              let mcp = s.p(.indexMCP) else {
            handleMissing(at: t, emit: emit)
            return
        }
        let gap = lastPresentAt.map { t - $0 } ?? .infinity
        lastPresentAt = t
        if gap > c.occlusionHold { prevMCP = nil }   // voltou depois de sumir: nada de pulo
        if s.hand != 0, s.hand != lastHand {
            // Outra mão assumiu: a pinça da anterior termina, a medida recomeça (nada de pulo de uma mão para a outra).
            if lastHand != 0 {
                switch phase {
                case .pressed: emit(.leftUp(pressPoint))
                case .dragging: emit(.leftUp(openingHold ?? cursor))
                default: break
                }
                if phase != .idle { phase = .idle; aimPoint = nil; openingHold = nil; restUntil = t + c.restAfterRelease }
                prevMCP = nil; ruler = nil; compound.reset(); clutched = false
            }
            lastHand = s.hand
        }

        // Anti "toque de Midas": 120 ms de presença contínua, na região útil, com confiança > 0,75.
        if !engaged {
            let inROI = s.palmCenter.map { c.roi.contains($0) } ?? false
            if f.confidence > c.engageConfidence, inROI, gap <= c.occlusionHold || stableSince == nil {
                if stableSince == nil || gap > c.occlusionHold { stableSince = t }
            } else {
                stableSince = nil
            }
            guard let since = stableSince, t - since >= c.engageHold else { return }
            engaged = true
            ruler = Double(palmFrame)
            rebase()
            prevMCP = mcp
            compound.reset()
            return
        }

        // Régua estável da palma (média com constante de TEMPO, não por quadro).
        let pf = Double(palmFrame)
        if let r = ruler {
            if pf > r * 0.6, pf < r * 1.6 { ruler = r + (pf - r) * (1 - exp(-dt / c.rulerTau)) }
        } else { ruler = pf }
        let R = max(ruler ?? pf, 0.01)
        let ratio: Double = {
            guard let a = s.p(.thumbTip), let b = s.p(.indexTip) else { return 1 }
            return Double(hypot(a.x - b.x, a.y - b.y)) / R
        }()

        // Gestos compostos (só sem pinça) e embreagem (punho).
        var frozen = false
        // O punho real deixa o polegar a ~0,3–0,5 palma do indicador dobrado: a "aproximação" não desmonta o gesto.
        if phase == .idle || phase == .approaching {
            switch compound.update(s, palm: CGFloat(R), at: t, confidence: f.confidence) {
            case .none: break
            case .freezeCursor: frozen = true
            case .fired(let id): emit(.compound(id)); frozen = true
            case .fallbackToClutch: clutched = true; frozen = true
            }
            if compound.live.hand == .closedFist { clutched = true; frozen = true }
            else if clutched, !frozen { clutched = false; prevMCP = nil }   // 1º quadro depois do punho é descartado
        } else {
            compound.reset()
        }

        // Mão trocada no mesmo rótulo (duas mãos perto, o Vision perdeu uma e chamou a outra pelo nome dela): a
        // geometria espelha de um quadro para o outro → este quadro não mede deslocamento (nada de pulo de 300 px).
        let geo = Self.geometricSide(s)
        if geo != 0 {
            if lastGeo != 0, geo != lastGeo { prevMCP = nil }
            lastGeo = geo
        }

        // Deslocamento do indexMCP em palmas (espelhado; y para baixo como o Quartz).
        guard let pm = prevMCP else {
            prevMCP = mcp; lastFiltered = nil
            euro.reset(to: pathDamped)
            lsBuf.removeAll(keepingCapacity: true); slowSince = nil
            return
        }
        prevMCP = mcp
        let dqx = -Double(mcp.x - pm.x) / R, dqy = -Double(mcp.y - pm.y) / R
        if (dqx * dqx + dqy * dqy).squareRoot() > c.maxJumpPalms { return }   // leitura falsa / troca de mão
        if frozen { return }

        // Supressão do mergulho antes da pinça: polegar chegando (< 0,34) = o indexMCP anda só 15%.
        let damp = (phase == .approaching || phase == .pressed || (phase == .idle && ratio < c.approachRatio)) ? (1 - c.dipDamping) : 1
        pathRaw.x += dqx; pathRaw.y += dqy
        pathDamped.x += dqx * damp; pathDamped.y += dqy * damp
        let trust = Double(min(max((f.confidence - c.lostConfidence) / max(0.85 - c.lostConfidence, 0.01), 0.3), 1))
        let noiseKnownBefore = pathNoise > 0
        let vLS = lsSpeed(t, pathRaw)
        // O filtro só "abre" com a parte da velocidade que está acima do ruído medido da própria estimativa.
        // Sem janela de velocidade ainda (recém-engatado / volta da oclusão): filtro FECHADO, não aberto pelo ruído.
        // Mão só tremendo (intenção medida e baixa): o filtro abre pela intenção, não pela velocidade do vai-e-volta.
        let vOpen = intentKnown && intentSpeed < c.tremorIntentSpeed ? min(vLS ?? 0, intentSpeed) : (vLS ?? 0)
        let fdRaw = euro.filter(pathDamped, dt: dt, trust: trust, externalSpeed: vOpen)
        let v = vLS ?? 0
        handSpeed = v
        let aS = 1 - exp(-dt / c.dragSmoothTau)
        if let rs = rawSmooth { rawSmooth = CGPoint(x: rs.x + (pathRaw.x - rs.x) * aS, y: rs.y + (pathRaw.y - rs.y) * aS) }
        else { rawSmooth = pathRaw }
        let aR = 1 - exp(-dt / 0.04)
        let prevRS = ratioSmooth ?? ratio
        ratioSmooth = prevRS + (ratio - prevRS) * aR
        ratioRate += ((ratioSmooth! - prevRS) / dt - ratioRate) * (1 - exp(-dt / 0.05))

        // Tremor: intenção = deslocamento entre a média da metade NOVA e a da metade VELHA da janela (≥ 0,125 s = um
        // ciclo de tremor de 8 Hz em cada metade, até 0,25 s; o vai-e-volta se cancela); amplitude = maior distância
        // do filtrado à média da janela. Vale logo depois de parar (antes esperava 0,28 s e o cursor tremia ali).
        tremBuf.append((t, pathRaw, fdRaw))
        while let f0 = tremBuf.first, t - f0.t > c.tremorWindow { tremBuf.removeFirst() }
        if let f0 = tremBuf.first, t - f0.t >= c.tremorWindow * 0.75 - 1e-9 {
            // Inclinação de mínimos quadrados da posição crua na janela: o vai-e-volta do tremor (8–12 Hz, ou o
            // "alias" dele a 30 fps) quase se cancela em 0,3 s; o movimento de verdade não.
            let n = Double(tremBuf.count)
            var mt = 0.0, mx = 0.0, my = 0.0, m = CGPoint.zero
            for e in tremBuf { mt += e.t; mx += e.raw.x; my += e.raw.y; m.x += e.f.x; m.y += e.f.y }
            mt /= n; mx /= n; my /= n; m = CGPoint(x: m.x / n, y: m.y / n)
            var stt = 0.0, stx = 0.0, sty = 0.0
            for e in tremBuf { let d = e.t - mt; stt += d * d; stx += d * (e.raw.x - mx); sty += d * (e.raw.y - my) }
            intentSpeed = stt > 1e-12 ? hypot(stx, sty) / stt : v
            tremorSpread = tremBuf.map { hypot($0.f.x - m.x, $0.f.y - m.y) }.max() ?? 0
            intentKnown = true
        } else {
            intentSpeed = v; tremorSpread = 0; intentKnown = false
        }

        // Trava de repouso (palma): mão parada = cursor parado; ao sair, só o que passou do raio anda (sem pulo).
        var fd = CGPoint(x: fdRaw.x + restOffset.x, y: fdRaw.y + restOffset.y)
        // Corte que o filtro está usando de fato (a velocidade medida, mesmo ruidosa, abre o filtro um pouco).
        let cutNow = c.minCutoff + c.beta * max(0, min(v, c.restReleaseSpeed) - c.speedFloor)
        let aMin = AdaptiveOneEuro2D.alpha(cutNow, dt)
        // Ruído ainda não medido (recém-engatado): raio generoso até haver 5 amostras.
        var radius = pathNoise == 0 ? max(c.restRadius, c.restRadiusUnknown) : max(c.restRadius, 4 * pathNoise * (aMin / (2 - aMin)).squareRoot())
        let slowBelow = max(c.restSpeed, 3 * speedSE), fastAbove = max(c.restReleaseSpeed, 4 * speedSE)
        // Mão tremendo mas sem intenção de andar: o raio da trava cobre a amplitude do tremor (até `tremorRadiusMax`).
        let tremorOnly = !intentKnown || intentSpeed < c.tremorIntentSpeed
        if tremorOnly { radius = max(radius, min(c.tremorRadiusGain * tremorSpread, c.tremorRadiusMax)) }
        if !intentKnown { radius = max(radius, c.restRadiusUnknown) }
        if phase == .dragging {
            restLocked = false; slowSince = nil
        } else if restLocked {
            // Primeira medida do ruído logo após engatar: o raio provisório encolhe — reancora em vez de "soltar".
            // (a saída fica onde está: o desvio vai para o offset, não para o cursor).
            if !noiseKnownBefore, pathNoise > 0 {
                restOffset.x += restAnchor.x - fd.x; restOffset.y += restAnchor.y - fd.y
                fd = restAnchor
            }
            let d = hypot(fd.x - restAnchor.x, fd.y - restAnchor.y)
            // Solta com movimento DE VERDADE: a velocidade instantânea do tremor sozinha não solta.
            if (v > fastAbove && !tremorOnly) || d > radius {
                restLocked = false; slowSince = nil
                let q = d > 1e-12 ? max(0, d - radius) / d : 0
                let eff = CGPoint(x: restAnchor.x + (fd.x - restAnchor.x) * q, y: restAnchor.y + (fd.y - restAnchor.y) * q)
                restOffset.x += eff.x - fd.x; restOffset.y += eff.y - fd.y
                fd = eff
            } else {
                fd = restAnchor
            }
        } else if v < slowBelow || (intentSpeed < c.tremorIntentSpeed && tremorSpread > 0) {
            if slowSince == nil { slowSince = t }
            if t - (slowSince ?? t) >= c.restHold - 1e-9 { restLocked = true; restAnchor = fd }
        } else { slowSince = nil }
        let prevF = lastFiltered ?? fd
        lastFiltered = fd

        // Pinça (estados por TEMPO).
        let outBefore = cursor
        if phase == .idle {
            aimHist.append((t, cursor, ratioSmooth ?? ratio, restLocked))
            while let f0 = aimHist.first, t - f0.t > 0.4 { aimHist.removeFirst() }
        } else if !aimHist.isEmpty { aimHist.removeAll(keepingCapacity: true) }
        switch phase {
        case .idle:
            approachMaxSpeed = 0
            if ratio < c.aimCaptureRatio {
                if aimPoint == nil {
                    // A mira é onde o cursor estava quando o polegar COMEÇOU a fechar (razão ainda no patamar de
                    // descanso), não onde ele está ao cruzar 0,55 — o começo do gesto já mexe a mão.
                    // Patamar de descanso ROBUSTO (percentil 70, não o máximo — o máximo é um pico de ruído).
                    let rs = aimHist.map(\.r).sorted()
                    let rmax = rs.isEmpty ? (ratioSmooth ?? ratio) : rs[min(rs.count - 1, Int(Double(rs.count) * 0.7))]
                    var p = outBefore
                    for e in aimHist.reversed() { p = e.p; if e.r >= rmax - c.aimOnsetDrop { break } }
                    aimPoint = p
                }
            }
            else if ratio > c.aimCaptureRatio + 0.05 { aimPoint = nil }
            if ratio < c.approachRatio, t >= restUntil { phase = .approaching; belowPressSince = nil }
        case .approaching:
            approachMaxSpeed = max(approachMaxSpeed, recentSpeed(t))
            if ratio < c.pressRatio {
                if belowPressSince == nil { belowPressSince = t; maxSpeedBelowPress = 0 }
                maxSpeedBelowPress = max(maxSpeedBelowPress, v)
                if t - (belowPressSince ?? t) >= c.pressConfirm - 1e-9 {
                    if max(maxSpeedBelowPress, approachMaxSpeed) <= c.pressMaxHandSpeed, !clutched, compound.live.stage < 2 {
                        let aim = aimPoint ?? outBefore
                        pressPoint = hypot(aim.x - outBefore.x, aim.y - outBefore.y) <= c.rewindMaxPx ? aim : outBefore
                        moveCursor(to: pressPoint, emit: emit)
                        phase = .pressed
                        pressRawSmooth = rawSmooth ?? pathRaw; refN = 0
                        minPressRatio = ratioSmooth ?? ratio
                        aboveReleaseSince = nil; dragOverSince = nil
                        rawCursor = pressPoint; deadbandAnchor = pressPoint
                        emit(.leftDown(pressPoint))
                        return
                    }
                }
            } else {
                belowPressSince = nil
                if ratio > c.approachRatio + 0.04 { phase = .idle }
            }
        case .pressed:
            // Pinça travada: o cursor fica no ponto do clique. Arrasto só com > 6 px de mão (sem amortecer) por 40 ms.
            // "Pinça travada" = razão parada perto do mínimo. Enquanto os dedos ainda fecham/abrem, o mergulho do
            // indexMCP (que volta ao abrir) não conta como arrasto: a referência acompanha.
            let rsmP = ratioSmooth ?? ratio
            minPressRatio = min(minPressRatio, rsmP)
            let locked = rsmP <= minPressRatio + 0.04 && abs(ratioRate) < 0.6
            // Medida do arrasto: caminho sem amortecimento com média curta (τ 0,15 s). Enquanto a pinça não trava, a
            // média é reiniciada na posição ATUAL (média dos últimos 80 ms) — o degrau do mergulho não vira "andou".
            // A referência é a MÉDIA do caminho desde que a pinça travou (até 0,3 s): uma amostra ruidosa sozinha
            // não pode virar "a mão andou 6 px".
            if !locked {
                refN = 0; dragOverSince = nil
                rawSmooth = pathRaw; pressRawSmooth = pathRaw
            } else if refN == 0 || t - refStart < 0.3 {
                if refN == 0 { refStart = t; refSum = .zero; rawSmooth = pathRaw }
                refSum.x += pathRaw.x; refSum.y += pathRaw.y; refN += 1
                pressRawSmooth = CGPoint(x: refSum.x / Double(refN), y: refSum.y / Double(refN))
            }
            let rs = rawSmooth ?? pathRaw
            let travel = locked ? hypot(rs.x - pressRawSmooth.x, rs.y - pressRawSmooth.y) * c.gainPxPerPalm * c.baseGain : 0
            let aT = 1 - exp(-dt / c.dragSmoothTau)
            let sigT = pathNoise * (aT / (2 - aT) + 1 / Double(max(refN, 1))).squareRoot()
            let travelNoisePx = 4 * sigT * c.gainPxPerPalm * c.baseGain
            let dragThreshold = max(c.dragConfirmPx, travelNoisePx)
            if ratio > c.releaseRatio {
                if aboveReleaseSince == nil { aboveReleaseSince = t }
                if t - (aboveReleaseSince ?? t) >= c.releaseConfirm - 1e-9 {
                    emit(.leftUp(pressPoint))
                    phase = .idle; aimPoint = nil; restUntil = t + c.restAfterRelease
                    rawCursor = cursor; deadbandAnchor = cursor
                }
                return
            }
            aboveReleaseSince = nil
            if travel > dragThreshold {
                if dragOverSince == nil { dragOverSince = t }
                if t - (dragOverSince ?? t) >= c.dragConfirmHold - 1e-9 {
                    phase = .dragging
                    minDragRatio = ratioSmooth ?? ratio; dragHist.removeAll(keepingCapacity: true); openingHold = nil
                    // O arrasto começa do ponto do clique, já com o caminho andado (sem pulo nem atraso).
                    rawCursor = pressPoint; deadbandAnchor = pressPoint
                    let catchUp = CGPoint(x: (rs.x - pressRawSmooth.x) * c.gainPxPerPalm * c.baseGain,
                                          y: (rs.y - pressRawSmooth.y) * c.gainPxPerPalm * c.baseGain)
                    rawCursor = layout.clamp(CGPoint(x: pressPoint.x + catchUp.x, y: pressPoint.y + catchUp.y))
                    deadbandAnchor = rawCursor
                    euro.reset(to: pathDamped); lastFiltered = nil
                    moveCursor(to: rawCursor, emit: emit)
                }
            } else { dragOverSince = nil }
            return
        case .dragging:
            // Abrindo a pinça para soltar: o cursor SEGURA onde estava (o dedo desdobrando não puxa o fim do arrasto).
            let rsm = ratioSmooth ?? ratio
            if openingHold == nil { minDragRatio = min(minDragRatio, rsm) }
            if rsm > min(minDragRatio + c.releaseOpenMargin, c.pressRatio + 0.02) || ratio > c.releaseRatio {
                if openingHold == nil {
                    // Volta ao último ponto em que a pinça ainda estava fechada (até 0,25 s atrás).
                    var h = cursor
                    for e in dragHist.reversed() where t - e.t <= 0.25 {
                        h = e.p
                        if e.r <= minDragRatio + c.releaseOpenMargin * 0.5 { break }
                    }
                    openingHold = h
                    moveCursor(to: h, emit: emit)
                }
                if ratio > c.releaseRatio {
                    if aboveReleaseSince == nil { aboveReleaseSince = t }
                    if t - (aboveReleaseSince ?? t) >= c.releaseConfirm - 1e-9 {
                        let p = openingHold ?? cursor
                        moveCursor(to: p, emit: emit)
                        emit(.leftUp(p))
                        phase = .idle; aimPoint = nil; openingHold = nil; restUntil = t + c.restAfterRelease
                        rawCursor = cursor; deadbandAnchor = cursor
                    }
                } else { aboveReleaseSince = nil }
                return
            }
            if let h = openingHold { openingHold = nil; rawCursor = h; deadbandAnchor = h }   // fechou de novo: continua
            aboveReleaseSince = nil
            dragHist.append((t, cursor, rsm))
            if let f0 = dragHist.first, t - f0.t > 0.4 { dragHist.removeFirst() }
        }

        // Curva balística + zona morta escalada pela profundidade.
        let factor = c.ballisticFactor(euro.speed)
        let k = c.gainPxPerPalm * factor
        let wanted = CGPoint(x: rawCursor.x + (fd.x - prevF.x) * k, y: rawCursor.y + (fd.y - prevF.y) * k)
        let clamped = layout.clamp(wanted)
        rawCursor = clamped
        // Velocidade do que o cursor vai andar DE FATO neste quadro (com a trava, zero) — não a da mão medida, que
        // tem ruído e desligava a zona morta com o cursor parado.
        let pxSpeed = hypot(fd.x - prevF.x, fd.y - prevF.y) * k / dt
        var out: CGPoint
        if pxSpeed > c.deadzoneMaxSpeed || deadbandAnchor == nil {
            out = clamped; deadbandAnchor = clamped
        } else {
            let a = deadbandAnchor!
            let d = hypot(clamped.x - a.x, clamped.y - a.y)
            let r = c.deadzone(palm: R)
            if d <= r { out = a } else {
                let q = (d - r) / d
                out = CGPoint(x: a.x + (clamped.x - a.x) * q, y: a.y + (clamped.y - a.y) * q)
                deadbandAnchor = out
            }
        }
        // Borda: o alvo passou da borda = encosta no último pixel (Dock, barra de menus, cantos ativos).
        // A âncora da zona morta vai junto (senão o cursor alterna entre a borda e a âncora a cada quadro).
        if clamped.x != wanted.x { out.x = clamped.x; deadbandAnchor?.x = clamped.x }
        if clamped.y != wanted.y { out.y = clamped.y; deadbandAnchor?.y = clamped.y }
        moveCursor(to: layout.clamp(out), emit: emit)
    }

    private mutating func handleMissing(at t: TimeInterval, emit: (CursorEvent) -> Void) {
        _ = compound.update(nil, palm: nil, at: t)
        let lost = lastPresentAt.map { t - $0 } ?? .infinity
        guard lost > config.occlusionHold else { return }   // 1–4 quadros perdidos: tudo continua como estava
        switch phase {
        case .pressed: emit(.leftUp(pressPoint))
        case .dragging: let p = openingHold ?? cursor; emit(.leftUp(p))
        default: break
        }
        if phase != .idle { phase = .idle; aimPoint = nil; openingHold = nil; restUntil = t + config.restAfterRelease }
        prevMCP = nil
        if lost > config.reengageAfter { engaged = false; stableSince = nil; clutched = false }
    }
}
