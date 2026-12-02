import Foundation
import CoreGraphics

// MARK: - Sessão do Air Gesture (pura: sem câmera, sem AppKit, sem postar evento)
//
// Junta as peças do núcleo num quadro só: `AirGestureEngine` (cursor + pinça = clique/arrasto + punho = embreagem +
// "agarrar e jogar"), `TiltScrollController` (rolagem pela direção dos 2 dedos) e `ClickCounter` (clique duplo/triplo
// nativo). Quem chama entrega o quadro da mão já escolhida pelo `HandLock` e posta o que sair em `emit`.
// Testada em `Tests/AirGestureKitTests/AirGestureSessionTests.swift`.

/// O que o app tem que fazer no sistema. Pontos em coordenadas globais do Quartz.
public enum AirOutput: Sendable, Equatable {
    case move(CGPoint)
    case leftDown(CGPoint, clicks: Int64)
    case leftDragged(CGPoint)
    case leftUp(CGPoint, clicks: Int64)
    /// Pixels de rolagem (positivo = sobe a página, como a roda para cima).
    case scroll(Int32)
    /// "Agarrar e jogar para o Dock" (mão aberta → punho → empurrão para a direita): minimiza a janela da frente.
    case minimizeWindow
}

/// Estado para o menu (o que a mão está fazendo agora).
public enum AirActivity: String, Sendable, Equatable {
    case noHand = "Sem mão na câmera"
    case waiting = "Mão vista, esperando firmar"
    case pointing = "Movendo o cursor"
    case pinching = "Pinça (clique)"
    case dragging = "Arrastando"
    case scrolling = "Rolando"
}

struct AirGestureSession: Sendable {
    var engine: AirGestureEngine
    var tilt = TiltScrollController()
    var clicks: ClickCounter
    var scrollEnabled = true
    var minimizeEnabled = true
    /// Freio perto de botões, campos, abas, itens de menu, botões da janela e dentro de caixas de diálogo.
    var brake = TargetBrake()
    var brakeEnabled = true
    /// Velocidade do cursor no último quadro (pt/s): o app usa para olhar um pouco À FRENTE do cursor.
    private(set) var cursorVelocity = CGVector.zero

    private(set) var activity: AirActivity = .noHand
    private var lastTime: TimeInterval?
    private var downClicks: Int64 = 1
    /// Onde o cursor ficou estacionado enquanto os 2 dedos rolam (o cursor não anda durante a rolagem).
    private var parked: CGPoint?
    /// Régua estável da palma (para a inclinação dos dedos não tremer com a palma do quadro).
    private var palmRef: CGFloat?
    /// Pontos postados há pouco (o cursor do sistema anda atrás dos eventos: não confundir isso com o mouse físico).
    private var recentPosts: [(t: TimeInterval, p: CGPoint)] = []

    init(config: AirGestureConfig = .camera30, layout: DisplayLayout, cursor: CGPoint, doubleClickInterval: TimeInterval) {
        engine = AirGestureEngine(config: config, layout: layout, cursor: cursor)
        clicks = ClickCounter(interval: doubleClickInterval)
    }

    var busy: Bool { engine.phase != .idle }

    /// Um quadro. `systemCursor` = onde o cursor do sistema está agora (mouse/trackpad físico pode tê-lo movido).
    mutating func step(_ f: AirHandFrame, systemCursor: CGPoint?, emit: (AirOutput) -> Void) {
        let t = f.time
        if let lt = lastTime, t <= lt { return }
        let dt = min(max(lastTime.map { t - $0 } ?? (1.0 / 30), 0.001), 0.1)
        lastTime = t
        recentPosts.removeAll { t - $0.t > 0.25 }

        // Mouse/trackpad físico mexeu o cursor (longe de tudo o que postamos há pouco): o núcleo continua DALI.
        if let sc = systemCursor, engine.phase == .idle, parked == nil {
            let near = hypot(sc.x - engine.cursor.x, sc.y - engine.cursor.y) <= 3
                || recentPosts.contains { hypot(sc.x - $0.p.x, sc.y - $0.p.y) <= 3 }
            if !near { engine.follow(sc) }
        }

        // Rolagem pelos 2 dedos (indicador + médio esticados), só fora de pinça.
        var scrollPx: Int32?
        if let s = f.sample, let palm = s.palmSize {
            palmRef = palmRef.map { $0 + (palm - $0) * CGFloat(1 - exp(-dt / 0.4)) } ?? palm
            let stable = palmRef.map { min(max(palm, $0 * 0.75), $0 * 1.33) } ?? palm
            let pose = HandGestureClassifier.classify(s)
            if pose == .singlePointer, let tip = s.p(.indexTip), let mcp = s.p(.indexMCP) {
                tilt.learnNeutral(tilt: (tip.y - mcp.y) / stable)
            }
            if scrollEnabled, engine.engaged, engine.phase == .idle, pose == .twoFingersScroll,
               let iT = s.p(.indexTip), let mT = s.p(.middleTip), let iM = s.p(.indexMCP), let mM = s.p(.middleMCP) {
                let v = ((iT.y + mT.y) / 2 - (iM.y + mM.y) / 2) / stable
                scrollPx = tilt.update(tilt: v, dt: dt, at: t)
            } else {
                tilt.poseLost(at: t)
            }
        } else {
            tilt.poseLost(at: t)
        }
        if scrollPx != nil, parked == nil { parked = engine.cursor }

        // Núcleo: cursor, pinça, arrasto, punho (embreagem), gesto composto.
        let isScrolling = parked != nil
        var events: [CursorEvent] = []
        let before = engine.cursor
        engine.step(f) { events.append($0) }
        // Freio perto de alvo: só o deslocamento de cada movimento encolhe (sem pulo); o núcleo segue o ponto freado.
        var out = before
        var braked = false
        func brakeMove(_ p: CGPoint) -> CGPoint {
            let d = CGVector(dx: p.x - out.x, dy: p.y - out.y)
            guard brakeEnabled else { out = p; return p }
            let k = brake.factor(at: out, speed: hypot(d.dx, d.dy) / CGFloat(dt), t: t)
            if k < 1 { braked = true }
            out = engine.layout.clamp(CGPoint(x: out.x + d.dx * k, y: out.y + d.dy * k))
            return out
        }
        for e in events {
            switch e {
            case .move(let p):
                if !isScrolling { let q = brakeMove(p); emit(.move(q)); recentPosts.append((t, q)) }
            case .leftDragged(let p):
                let q = brakeMove(p)
                emit(.leftDragged(q)); recentPosts.append((t, q))
            case .leftDown(let p):
                out = p
                downClicks = clicks.next(at: p, time: t)
                emit(.leftDown(p, clicks: downClicks)); recentPosts.append((t, p))
            case .leftUp(let p):
                out = p
                emit(.leftUp(p, clicks: downClicks)); recentPosts.append((t, p))
            case .compound(let id):
                if id == CompoundGestureDefinition.minimizeToDock.id, minimizeEnabled { emit(.minimizeWindow) }
            }
        }
        if braked, parked == nil { engine.follow(out) }
        cursorVelocity = isScrolling ? .zero : CGVector(dx: (out.x - before.x) / dt, dy: (out.y - before.y) / dt)
        if let p = parked {
            if let px = scrollPx, engine.phase == .idle {
                // O núcleo continua medindo a mão (filtro e trava sem pulo), mas o cursor fica onde estava.
                engine.follow(p)
                if px != 0 { emit(.scroll(px)) }
            } else {
                engine.follow(p)
                parked = nil
            }
        }

        activity = {
            if f.sample == nil { return engine.engaged ? activity : .noHand }
            if !engine.engaged { return .waiting }
            if parked != nil { return .scrolling }
            switch engine.phase {
            case .pressed: return .pinching
            case .dragging: return .dragging
            default: return .pointing
            }
        }()
    }
}
