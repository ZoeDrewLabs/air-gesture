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
    /// Palma aberta parada = F3 (Mostrar Mesa).
    case showDesktop
    /// Zoom com as duas mãos: true = ⌘= (zoom +), false = ⌘− (zoom −).
    case zoom(Bool)
    /// Pinça de 3 dedos (polegar + indicador + médio) = botão direito (abre os menus).
    case rightClick(CGPoint)
    /// Pinça no CANTO da janela + arrastar = redimensionar (03/12/2026, vindo do N.O.A.H.): a janela que começou com o
    /// quadro `start` vai para `frame` (coordenadas do Quartz). `left`/`top` = qual canto anda (o oposto fica parado).
    /// Nenhum botão do mouse desce: o app aplica pela Acessibilidade.
    case resizeWindow(start: CGRect, frame: CGRect, left: Bool, top: Bool)
    /// Fim do redimensionar (pinça solta).
    case resizeEnded
}

/// Estado para o menu (o que a mão está fazendo agora).
public enum AirActivity: String, Sendable, Equatable {
    case noHand = "Sem mão na câmera"
    case waiting = "Mão vista, esperando firmar"
    case pointing = "Movendo o cursor"
    case pinching = "Pinça (clique)"
    case dragging = "Arrastando"
    case resizing = "Redimensionando a janela"
    case scrolling = "Rolando"
    case zooming = "Zoom com as duas mãos"
    case away = "Ninguém na frente (câmera em espera)"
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
    /// Atalhos (vindos do N.O.A.H., 02/12/2026): palma aberta parada = F3; mão aberta → fecha rápido → sai = ⌘M.
    var shortcutsEnabled = true
    /// Zoom com as duas mãos (polegar + indicador nas duas): afastar = zoom +, juntar = zoom −, para ao fechar a mão.
    var zoomEnabled = true
    /// Machine learning: cada gesto confirmado ensina o modelo dos dedos e da intenção (retreina sozinho, sem piora).
    var learnEnabled = true
    /// Portão de intenção: mão segurando celular, xícara, isqueiro, cigarro ou no cabelo não mexe o cursor.
    var intentGate = true
    /// Pinça de 3 dedos = botão direito (vindo do N.O.A.H., 02/12/2026).
    var tripleRightClick = true
    /// Pinça COMEÇANDO a fechar trava o cursor: o ponteiro só navega.
    var pinchLockEnabled = true
    /// Ímãs: Dock (sobe/desce = próximo ícone), botões da janela (esquerda/direita), fileiras da interface (lista item
    /// por item, abas, barras de ícones) e barra de rolagem (trilho). O app entrega os alvos lidos pela Acessibilidade.
    var snapEnabled = true
    /// Palma virada (vindo do N.O.A.H., 03/12/2026): costas da mão para a câmera (palma para quem usa) = a mão não
    /// interfere em nada; palma para o computador = prestando atenção. Punho, pinça/arrasto e rolagem não são barrados.
    var palmGate = true
    /// Mão principal (1 direita, −1 esquerda, 0 qualquer): o lado suposto quando o Vision não diz qual mão é.
    var mainHand = 1
    private var palmFacing = PalmFacingDetector()
    /// Pinça fechada/arrastando sem mão desde quando (aguenta `VirtualMouseConfig.pinchMissingGrace`: aba do Chrome
    /// puxada para fora, o puxão rápido perde a mão por alguns quadros).
    private var pinchMissingSince: TimeInterval?
    private var pinchLock = PinchCloseLock()
    private(set) var dockSnap: TargetRowSnap = { var d = TargetRowSnap(); d.centerBelow = 1000; return d }()
    private var buttonSnap: TargetRowSnap = {
        var b = TargetRowSnap()
        b.vertical = false; b.minStep = 28; b.exitDistance = 34; b.exitInwardOnly = false; b.exitPastEnds = true; b.catchMargin = 6
        return b
    }()
    private(set) var uiSnap: TargetRowSnap = {
        var b = TargetRowSnap()
        b.minStep = 18; b.exitDistance = 40; b.exitInwardOnly = false; b.exitPastEnds = true; b.catchMargin = 0
        return b
    }()
    private(set) var gridSnap = TargetGridSnap()
    /// Cantos, bordas e meio da barra de título da janela debaixo do cursor (redimensionar/arrastar pinçando).
    private(set) var windowSnap = WindowHandleSnap()
    /// Pinça no canto da janela + arrastar = redimensionar direto (zona de 40 pt para dentro e 24 pt para fora, canto
    /// oposto parado; `GestureDriveWindowResize.swift`). Fora do canto, a pinça arrasta como sempre.
    var cornerResizeEnabled = VirtualMouseConfig().windowCornerResizeEnabled
    /// Janela debaixo do cursor (para a zona do canto) e a pinça que fechou nela, ainda sem saber se é clique ou arrasto.
    private var cornerWindow: CGRect?
    private var cornerDown: (p: CGPoint, corner: WindowCorner, frame: CGRect)?
    private(set) var resize: WindowResizeSession?
    /// Rolagem: ângulo parado = leitura; mão andando no mesmo sentido acelera (vindo do N.O.A.H., 02/12/2026).
    var scrollBoostEnabled = true
    private var scrollBoost = ScrollHandBoost()
    private var snapShown: CGPoint?
    private var rightPending = false
    private var tripleSeenAt: TimeInterval = -10
    private var lastScrollAt: TimeInterval = -10
    private var palmShortcut = PalmHoldShortcut()
    private var fistAway = FistAwayDetector()
    private var twoZoom = TwoHandZoom()
    private var zoomGen = -1
    private var intentEMA: Double?
    private var lastMinimizeAt: TimeInterval = -10
    private var lastScrollLearnAt: TimeInterval = -10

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

    /// Ícones do Dock (ordem do Dock). Preso, mantém a lista de antes (a ampliação do Dock mexe nos quadros).
    mutating func setDock(_ items: [CGRect], vertical: Bool) {
        guard dockSnap.index == nil else { return }
        dockSnap.items = items; dockSnap.vertical = vertical
    }

    /// Fileira debaixo do cursor (nil = nenhuma). Preso, mantém a de antes.
    mutating func setRow(_ items: [CGRect], vertical: Bool, track: Bool, grid: Bool = false) {
        guard uiSnap.index == nil, gridSnap.index == nil else { return }
        // Quadrados (vídeos, ícones, fotos): 4 direções; fileira: um eixo só.
        gridSnap.items = grid ? items : []
        uiSnap.items = grid ? [] : items; uiSnap.vertical = vertical; uiSnap.track = track
        uiSnap.catchMargin = track ? 6 : 0; uiSnap.exitDistance = track ? 30 : 40
    }

    /// Fechar/minimizar/redimensionar da janela debaixo do cursor.
    mutating func setWindowButtons(_ centers: [CGPoint]) {
        let items = centers.sorted { $0.x < $1.x }.map { CGRect(x: $0.x - 9, y: $0.y - 9, width: 18, height: 18) }
        if items != buttonSnap.items, buttonSnap.index == nil { buttonSnap.items = items }
    }

    /// Janela debaixo do cursor (quadro do CGWindowList; nil = nenhuma). Preso num canto, mantém a de antes.
    mutating func setWindow(_ frame: CGRect?) {
        windowSnap.setWindow(frame)
        if cornerDown == nil, resize == nil { cornerWindow = frame }
    }
    /// O app deve ler a janela debaixo do cursor para a zona do canto? (mesmo com os ímãs desligados)
    var wantsCornerWindow: Bool { cornerResizeEnabled && cornerDown == nil && resize == nil && parked == nil }
    /// Tamanho mínimo que o app dono da janela informou (o AX lê na primeira aplicação).
    mutating func setResizeMinSize(_ size: CGSize) {
        guard var r = resize else { return }
        r.minSize = CGSize(width: max(size.width, 1), height: max(size.height, 1))
        resize = r
    }
    /// Área onde a janela pode crescer: as telas juntas, sem a faixa da barra de menus no alto.
    private var resizeBounds: CGRect {
        var u = engine.layout.displays.reduce(CGRect.null) { $0.union($1) }
        if u.isNull { return CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5) }
        u.origin.y += WindowResizeGeometry.menuBarHeight
        u.size.height -= WindowResizeGeometry.menuBarHeight
        return u
    }
    var wantsWindow: Bool { snapEnabled && windowSnap.handle == nil && parked == nil }

    /// O app deve ler a fileira debaixo do cursor? (com o ímã solto e sem rolar)
    var wantsRow: Bool { snapEnabled && uiSnap.index == nil && gridSnap.index == nil && parked == nil }

    private mutating func snapPoint(_ target: CGPoint, move: CGVector, t: TimeInterval) -> CGPoint? {
        let mid = engine.layout.displays.reduce(CGRect.null) { $0.union($1) }
        if let p = buttonSnap.update(proposed: target, move: move, screenMid: mid.midY) { uiSnap.reset(); dockSnap.reset(); return p }
        if let p = windowSnap.update(proposed: target, move: move) { uiSnap.reset(); gridSnap.reset(); return p }
        if let p = dockSnap.update(proposed: target, move: move, screenMid: dockSnap.vertical ? mid.midX : mid.midY) { uiSnap.reset(); gridSnap.reset(); return p }
        guard t - lastScrollAt > 0.5 else { uiSnap.reset(); gridSnap.reset(); return nil }
        if !gridSnap.items.isEmpty { uiSnap.reset(); return gridSnap.update(proposed: target, move: move) }
        return uiSnap.update(proposed: target, move: move, screenMid: 0)
    }

    /// Um quadro. `systemCursor` = onde o cursor do sistema está agora (mouse/trackpad físico pode tê-lo movido).
    mutating func step(_ f: AirHandFrame, systemCursor: CGPoint?, emit: (AirOutput) -> Void) {
        let t = f.time
        if let lt = lastTime, t <= lt { return }
        let dt = min(max(lastTime.map { t - $0 } ?? (1.0 / 30), 0.001), 0.1)
        lastTime = t
        recentPosts.removeAll { t - $0.t > 0.25 }
        let raw = f.sample
        let rawPose = raw.map { HandGestureClassifier.classify($0) }
        tilt.grace = 0.3   // dedos para BAIXO fazem a pose piscar (N.O.A.H. B123)
        let scrollHold = t - lastScrollAt < 0.6
        let pd = raw.flatMap { HandGestureClassifier.pinchDistances($0) }
        let tripleNow = pd.map { $0.index < 0.34 && $0.indexMiddle < 0.32 && $0.middle < 0.4 } ?? false
        if tripleNow { tripleSeenAt = t }
        var f = f
        func learn(_ pose: HandPose, _ h: HandSample?) {
            guard learnEnabled, let h else { return }
            NodeLearner.shared.learn(h, labels: NodeConfirm.labels(for: pose))
            NodeLearner.shared.learnIntent(h, isGesture: true)
        }

        // Zoom com as duas mãos (valores do machine learning: simulação + retreino com o jeito de quem usa).
        let (zt, zg) = NodeLearner.shared.zoomTuning()
        if zg != zoomGen { zt.apply(&twoZoom); zoomGen = zg }
        if zoomEnabled {
            let other = raw?.supportSample
            let posed = raw.map { TwoHandZoom.isThumbIndex(HandGestureClassifier.fingers($0)) } == true
                && other.map { TwoHandZoom.isThumbIndex(HandGestureClassifier.fingers($0)) } == true
            func point(_ h: HandSample?) -> CGPoint? {
                guard let h, let a = h.p(.thumbTip), let b = h.p(.indexTip) else { return nil }
                return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            }
            let palms = [raw?.palmSize, other?.palmSize].compactMap { $0 }
            let closed = twoZoom.active && (rawPose == .fist || other.map { HandGestureClassifier.classify($0) == .fist } == true)
            if let ev = twoZoom.update(posed: posed && engine.phase == .idle, closed: closed, a: point(raw), b: point(other),
                                       palm: palms.count == 2 ? palms.reduce(0, +) / 2 : nil, at: t) {
                emit(.zoom(ev == .zoomIn))
                if learnEnabled, let r = raw {
                    NodeLearner.shared.learn(r, labels: NodeConfirm.thumbIndex)
                    if let o = other { NodeLearner.shared.learn(o, labels: NodeConfirm.thumbIndex) }
                }
            }
            if twoZoom.active { activity = .zooming; cursorVelocity = .zero; return }   // cursor parado durante o zoom
        }

        // Atalhos rápidos (pela pose crua: o gesto rápido não espera o portão).
        if shortcutsEnabled {
            if fistAway.update(pose: rawPose, palm: raw?.palmSize, at: t), t - lastMinimizeAt > 1.5 {
                lastMinimizeAt = t; emit(.minimizeWindow)
            }
            if palmShortcut.update(openPalm: rawPose == .openPalm5 && engine.phase == .idle, center: raw?.palmCenter,
                                   palm: raw?.palmSize, at: t) {
                emit(.showDesktop); learn(.openPalm5, raw)
            }
        }

        // Palma virada para quem usa (dorso CONFIRMADO para a câmera): como se não houvesse mão.
        palmFacing.assumedHand = PalmHandSide(chirality: mainHand)
        palmFacing.update(raw, hand: PalmHandSide(chirality: raw?.side ?? 0), at: t)
        if palmGate, palmFacing.facingAway, f.sample != nil, engine.phase == .idle, rawPose != .fist, !scrollHold {
            f.sample = nil
        }

        // Portão de intenção: mão ocupada (celular, xícara, isqueiro, cigarro, cabelo) não controla o cursor.
        if intentGate, !scrollHold, let s = raw, engine.phase == .idle, let p = GestureIntentModel.prob(s) {
            let e = intentEMA.map { 0.6 * $0 + 0.4 * p } ?? p
            intentEMA = e
            if e < 0.25 { f.sample = nil }
        } else if raw == nil { intentEMA = nil }

        // Pinça fechada/arrastando aguenta 0,5 s sem mão (o botão não sobe no meio do puxão).
        let handSeen = f.sample?.palmSize != nil && f.sample?.p(.indexMCP) != nil && f.confidence >= engine.config.lostConfidence
        if handSeen || !(engine.phase == .pressed || engine.phase == .dragging) { pinchMissingSince = nil }
        else if t - (pinchMissingSince ?? t) < VirtualMouseConfig().pinchMissingGrace {
            if pinchMissingSince == nil { pinchMissingSince = t }
            return
        }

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
                if scrollBoostEnabled, let px = scrollPx {
                    scrollPx = scrollBoost.apply(px: px, handY: s.palmCenter.map { $0.y / stable }, at: t)
                }
                lastScrollAt = t
            } else {
                tilt.poseLost(at: t)
                if t - lastScrollAt > 0.3 { scrollBoost.reset() }
            }
        } else {
            tilt.poseLost(at: t)
            if t - lastScrollAt > 0.3 { scrollBoost.reset() }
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
        let held = pinchLockEnabled && pinchLock.update(ratio: pd?.index, pinching: engine.phase != .idle, at: t)
        let passSpeed = VirtualMouseConfig().snapPassSpeed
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
                if !isScrolling {
                    let from = out
                    var q = held ? out : brakeMove(p)
                    if held { braked = true }
                    // Mão rápida atravessa os ímãs (lista do Music por baixo da barra de controles, por exemplo).
                    if snapEnabled, hypot(q.x - from.x, q.y - from.y) / CGFloat(dt) > passSpeed {
                        dockSnap.reset(); buttonSnap.reset(); uiSnap.reset(); gridSnap.reset(); windowSnap.reset(); snapShown = nil
                    } else if snapEnabled, let sp = snapPoint(q, move: CGVector(dx: q.x - from.x, dy: q.y - from.y), t: t) {
                        // Desliza até o centro do alvo (~0,07 s) em vez de saltar.
                        let k = CGFloat(dt / (0.07 + dt)), a = snapShown ?? from
                        q = CGPoint(x: a.x + (sp.x - a.x) * k, y: a.y + (sp.y - a.y) * k)
                        snapShown = q; out = q; braked = true
                    } else { snapShown = nil }
                    emit(.move(q)); recentPosts.append((t, q))
                }
            case .leftDragged(let p):
                if rightPending { continue }
                dockSnap.reset(); buttonSnap.reset(); uiSnap.reset(); gridSnap.reset(); windowSnap.reset(); snapShown = nil
                let q = brakeMove(p)
                // Pinça fechada no canto da janela e arrastada: redimensiona (o cursor anda sem botão apertado).
                if resize == nil, let d = cornerDown {
                    resize = WindowResizeSession(corner: d.corner, startFrame: d.frame, startCursor: d.p)
                }
                if let r = resize {
                    emit(.move(q)); recentPosts.append((t, q))
                    emit(.resizeWindow(start: r.startFrame, frame: r.frame(for: q, bounds: resizeBounds),
                                       left: r.corner.isLeft, top: r.corner.isTop))
                    continue
                }
                emit(.leftDragged(q)); recentPosts.append((t, q))
            case .leftDown(let p):
                out = p
                if tripleRightClick, t - tripleSeenAt < 0.1 { rightPending = true; continue }
                downClicks = clicks.next(at: p, time: t)
                learn(.singlePointer, raw)
                // No canto de uma janela: segura o botão até saber se é clique (solta parado) ou redimensionar (arrasta).
                if cornerResizeEnabled, let w = cornerWindow, let corner = WindowResizeGeometry.corner(at: p, in: w) {
                    cornerDown = (p, corner, w); resize = nil
                    continue
                }
                emit(.leftDown(p, clicks: downClicks)); recentPosts.append((t, p))
            case .leftUp(let p):
                out = p
                if rightPending { rightPending = false; emit(.rightClick(p)); recentPosts.append((t, p)); continue }
                if let r = resize {
                    emit(.resizeWindow(start: r.startFrame, frame: r.frame(for: p, bounds: resizeBounds),
                                       left: r.corner.isLeft, top: r.corner.isTop))
                    emit(.resizeEnded)
                    resize = nil; cornerDown = nil; cornerWindow = nil   // o quadro mudou: a próxima leitura traz o novo
                    continue
                }
                if let d = cornerDown {
                    // Pinça no canto sem arrastar = clique comum no ponto da pinça.
                    cornerDown = nil
                    emit(.leftDown(d.p, clicks: downClicks)); recentPosts.append((t, d.p))
                }
                emit(.leftUp(p, clicks: downClicks)); recentPosts.append((t, p))
            case .compound(let id):
                if id == CompoundGestureDefinition.minimizeToDock.id, minimizeEnabled, t - lastMinimizeAt > 1.5 {
                    lastMinimizeAt = t; emit(.minimizeWindow)
                }
            }
        }
        if braked, parked == nil { engine.follow(out) }
        // Pinça acabou sem leftUp (não deveria): não deixa o redimensionar pendurado.
        if engine.phase != .pressed, engine.phase != .dragging, resize != nil || cornerDown != nil {
            if resize != nil { emit(.resizeEnded) }
            resize = nil; cornerDown = nil; cornerWindow = nil
        }
        cursorVelocity = isScrolling ? .zero : CGVector(dx: (out.x - before.x) / dt, dy: (out.y - before.y) / dt)
        if let p = parked {
            if let px = scrollPx, engine.phase == .idle {
                // O núcleo continua medindo a mão (filtro e trava sem pulo), mas o cursor fica onde estava.
                engine.follow(p)
                if px != 0 {
                    emit(.scroll(px))
                    if t - lastScrollLearnAt > 0.5 { lastScrollLearnAt = t; learn(.twoFingersScroll, f.sample) }
                }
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
            case .dragging: return resize != nil ? .resizing : .dragging
            default: return .pointing
            }
        }()
    }
}
