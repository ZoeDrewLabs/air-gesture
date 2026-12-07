import ApplicationServices
import AppKit
import CoreGraphics
import Foundation

// MARK: - Leitores do Dock e das fileiras da interface para os ímãs do Air Gesture (02/12/2026)
// Vindos do N.O.A.H. (Services/GestureSnapLocators.swift), aqui síncronos na fila do `SnapProbe`.

/// Lê os ícones do Dock pela Acessibilidade (fora da Main; o Dock quase não muda: o app pede de novo a cada 3 s).
enum DockItemsLocator {
    /// Quadros dos ícones em coordenadas globais do Quartz (origem em cima à esquerda) e se o Dock é vertical.
    static func read() -> (items: [CGRect], titles: [String], vertical: Bool)? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, SnapProbe.globalTimeout)
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let a = v as? [AXUIElement] else { return [] }
            return a
        }
        func string(_ e: AXUIElement, _ k: String) -> String? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success else { return nil }
            return v as? String
        }
        func frame(_ e: AXUIElement) -> CGRect? {
            var pv: CFTypeRef?, sv: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv) == .success,
                  AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
                  let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &s)
            return CGRect(origin: p, size: s)
        }
        guard let list = children(app).first(where: { string($0, kAXRoleAttribute) == "AXList" }) else { return nil }
        let kinds: Set<String> = ["AXApplicationDockItem", "AXFolderDockItem", "AXTrashDockItem", "AXDocumentDockItem",
                                  "AXMinimizedWindowDockItem", "AXURLDockItem"]
        let found: [(CGRect, String)] = children(list).compactMap { e in
            guard let sub = string(e, kAXSubroleAttribute), kinds.contains(sub), let f = frame(e), f.width > 4, f.height > 4 else { return nil }
            return (f, string(e, kAXTitleAttribute) ?? "")
        }
        guard let fx = found.map(\.0.midX).min(), let fX = found.map(\.0.midX).max(),
              let fy = found.map(\.0.midY).min(), let fY = found.map(\.0.midY).max() else { return nil }
        let vertical = (fY - fy) > (fX - fx)
        let sorted = found.sorted { vertical ? $0.0.midY < $1.0.midY : $0.0.midX < $1.0.midX }
        return (sorted.map(\.0), sorted.map(\.1), vertical)
    }
}

/// Fileira da interface debaixo do cursor (02/12/2026, pedido dela: "adapte para todas as interfaces: numa lista vai
/// item por item; no painel de cima com vários ícones desliza de um para o outro"). Só LEITURA, fora da Main
/// (`SnapProbe`); janela do próprio app = nil. Acha o item (linha, célula, botão, aba, item de menu…)
/// debaixo do ponto e os IRMÃOS dele do mesmo papel, alinhados numa linha ou coluna (grade e texto solto não contam).
enum UIRowLocator {
    struct Row: Sendable {
        var items: [CGRect]
        var titles: [String]
        var vertical: Bool
        /// Barra de rolagem: um trilho só (o cursor anda livre ao longo dela).
        var track = false
        /// Quadrados soltos (não uma linha): vídeos, ícones, fotos — anda nas 4 direções (`TargetGridSnap`).
        var grid = false
    }

    static let containerRoles: Set<String> = [
        "AXWindow", "AXScrollArea", "AXWebArea", "AXApplication", "AXSplitGroup", "AXList", "AXTable", "AXOutline",
        "AXBrowser", "AXLayoutArea",
    ]
    static let itemRoles: Set<String> = [
        "AXRow", "AXOutlineRow", "AXCell", "AXButton", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXTab",
        "AXCheckBox", "AXMenuBarItem", "AXMenuItem", "AXLink", "AXDisclosureTriangle", "AXImage",
    ]
    /// Limite de elementos visitados ao procurar os "primos" (página da web pesada não trava a fila do AX).
    nonisolated static let nodeBudget = 1500

    /// Síncrona: chame na fila do AX (`SnapProbe`), nunca na Main.
    static func row(at p: CGPoint) -> Row? {
        let me = getpid()
        do {
            let system = AXUIElementCreateSystemWide()
            // Teto GLOBAL (vale para todo elemento sem teto próprio: filhos, pais, primos). O mesmo do `TargetProbe`,
            // senão o padrão do sistema é ~6 s e um app travado prende a fila dos ímãs.
            AXUIElementSetMessagingTimeout(system, SnapProbe.globalTimeout)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, var el = hit else { return nil }
            var pid: pid_t = 0
            if AXUIElementGetPid(el, &pid) == .success, pid == me { return nil }
            AXUIElementSetMessagingTimeout(el, SnapProbe.elementTimeout)
            func attr(_ e: AXUIElement, _ a: String) -> String {
                var v: CFTypeRef?
                return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? (v as? String ?? "") : ""
            }
            func parent(_ e: AXUIElement) -> AXUIElement? {
                var v: CFTypeRef?
                guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &v) == .success, let v,
                      CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
                return (v as! AXUIElement)
            }
            func children(_ e: AXUIElement) -> [AXUIElement] {
                var v: CFTypeRef?
                guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success,
                      let a = v as? [AXUIElement] else { return [] }
                return a.count > 400 ? Array(a.prefix(400)) : a
            }
            func frame(_ e: AXUIElement) -> CGRect? {
                var pv: CFTypeRef?, sv: CFTypeRef?
                guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv) == .success,
                      AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
                      let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
                var o = CGPoint.zero, s = CGSize.zero
                guard AXValueGetValue(pv as! AXValue, .cgPoint, &o), AXValueGetValue(sv as! AXValue, .cgSize, &s) else { return nil }
                return CGRect(origin: o, size: s)
            }
            func title(_ e: AXUIElement) -> String {
                for k in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] as [String] {
                    let s = attr(e, k); if !s.isEmpty { return s }
                }
                return ""
            }
            // Item REALMENTE à vista (02/12/2026, teste dela no Music: a lista continua POR BAIXO da barra de controles
            // e o ímã prendia nas linhas escondidas, o cursor nunca chegava em avançar/pausar/capa). Confere pelo AX o
            // que está em cima em 3 pontos do item: tem de ser ele (ou um filho dele). Coberto = fora do ímã.
            func onTop(_ f: CGRect, role: String) -> Bool {
                let pts = f.width >= f.height
                    ? [CGPoint(x: f.midX, y: f.midY), CGPoint(x: f.minX + f.width * 0.2, y: f.minY + f.height * 0.8),
                       CGPoint(x: f.maxX - f.width * 0.2, y: f.minY + f.height * 0.8)]
                    : [CGPoint(x: f.midX, y: f.midY), CGPoint(x: f.midX, y: f.minY + f.height * 0.2), CGPoint(x: f.midX, y: f.maxY - f.height * 0.2)]
                for q in pts {
                    var h: AXUIElement?
                    guard AXUIElementCopyElementAtPosition(system, Float(q.x), Float(q.y), &h) == .success, var e = h else { return false }
                    var ok = false
                    for _ in 0..<7 {
                        if attr(e, kAXRoleAttribute as String) == role, let g = frame(e),
                           abs(g.minX - f.minX) < 3, abs(g.minY - f.minY) < 3, abs(g.width - f.width) < 3, abs(g.height - f.height) < 3 { ok = true; break }
                        guard let up = parent(e) else { break }
                        e = up
                    }
                    if !ok { return false }
                }
                return true
            }
            func visibleOnly(_ list: [(CGRect, String)], role: String) -> [(CGRect, String)] {
                list.count > 120 ? list : list.filter { onTop($0.0, role: role) }
            }
            // 0) Barra de rolagem (ou o puxador dela) = trilho.
            var probe = el
            for _ in 0..<2 {
                if attr(probe, kAXRoleAttribute as String) == "AXScrollBar", let f = frame(probe), f.width > 2, f.height > 2 {
                    let vertical = f.height >= f.width
                    return Row(items: [f], titles: [""], vertical: vertical, track: true)
                }
                guard let up = parent(probe) else { break }
                probe = up
            }
            // 1) O item debaixo do ponto (sobe até 4 níveis: o texto do botão é filho dele).
            var item: AXUIElement?
            func pressable(_ e: AXUIElement) -> Bool {
                var names: CFArray?
                guard AXUIElementCopyActionNames(e, &names) == .success, let list = names as? [String] else { return false }
                return list.contains(kAXPressAction as String) || list.contains("AXOpen")
            }
            for _ in 0..<5 {
                let r = attr(el, kAXRoleAttribute as String)
                if itemRoles.contains(r) || (r == "AXGroup" && pressable(el)) { item = el; break }
                if containerRoles.contains(r) { return nil }
                guard let up = parent(el) else { return nil }
                el = up
            }
            guard let item, let mine = frame(item), mine.width <= 900, mine.height <= 600 else { return nil }
            let role = attr(item, kAXRoleAttribute as String)
            // 2) Irmãos do mesmo papel: no pai; se for só ele, um nível acima (barra de ferramentas embrulha cada botão
            // num grupo).
            var found: [(CGRect, String)] = []
            var box: CGRect?
            if let dad = parent(item) {
                found = children(dad).filter { attr($0, kAXRoleAttribute as String) == role }.compactMap { e in frame(e).map { ($0, title(e)) } }
                box = frame(dad)
                if found.count < 2, let grand = parent(dad) {
                    found = children(grand).flatMap { g -> [AXUIElement] in
                        attr(g, kAXRoleAttribute as String) == role ? [g] : children(g).filter { attr($0, kAXRoleAttribute as String) == role }
                    }.compactMap { e in frame(e).map { ($0, title(e)) } }
                    box = frame(grand)
                }
            }
            // Só o que está à vista (lista rolada tem linhas fora da área visível): área de rolagem acima, se houver.
            var up = parent(item)
            for _ in 0..<6 {
                guard let u = up else { break }
                if attr(u, kAXRoleAttribute as String) == "AXScrollArea" { box = frame(u); break }
                up = parent(u)
            }
            if let box { found = found.filter { box.insetBy(dx: -2, dy: -2).contains(CGPoint(x: $0.0.midX, y: $0.0.midY)) } }
            found = found.filter { $0.0.width > 4 && $0.0.height > 4 && $0.0.width <= 900 && $0.0.height <= 160 }
            // 3) Alinhados? Coluna = centros com o mesmo x (±¼ da largura); linha = mesmo y. Senão: QUADRADOS (os
            // "primos" do mesmo papel e tamanho parecido, na mesma profundidade, em volta — vídeos, ícones, fotos).
            let xs = found.map(\.0.midX), ys = found.map(\.0.midY)
            let col = found.count >= 2 && (xs.max()! - xs.min()!) <= max(mine.width * 0.25, 6)
            let line = found.count >= 2 && (ys.max()! - ys.min()!) <= max(mine.height * 0.25, 6)
            guard found.count >= 2, col != line else {
                guard let r = cousins(of: item, role: role, mine: mine, box: box, attr: attr, parent: parent, children: children, frame: frame, title: title) else { return nil }
                let shown = visibleOnly(Array(zip(r.items, r.titles)), role: role)
                guard shown.count >= 2 else { return nil }
                return Row(items: shown.map(\.0), titles: shown.map(\.1), vertical: true, grid: true)
            }
            let sorted = found.sorted { col ? $0.0.midY < $1.0.midY : $0.0.midX < $1.0.midX }
            // Itens sobrepostos (mesmo centro) = leitura repetida: fica um.
            var items: [(CGRect, String)] = []
            for f in sorted where items.last.map({ hypot($0.0.midX - f.0.midX, $0.0.midY - f.0.midY) > 3 }) ?? true { items.append(f) }
            items = visibleOnly(items, role: role)
            guard items.count >= 2 else { return nil }
            return Row(items: items.map(\.0), titles: items.map(\.1), vertical: col)
        }
    }

    /// Quadrados: sobe até 6 níveis e, em cada um, junta os elementos na MESMA profundidade do item (primos) com o mesmo
    /// papel e tamanho parecido (0,6–1,6×), à vista. Fica no nível que mais junta (máx. 200; orçamento de nós).
    private static func cousins(of item: AXUIElement, role: String, mine: CGRect, box: CGRect?,
                                attr: (AXUIElement, String) -> String, parent: (AXUIElement) -> AXUIElement?,
                                children: (AXUIElement) -> [AXUIElement], frame: (AXUIElement) -> CGRect?,
                                title: (AXUIElement) -> String) -> Row? {
        func similar(_ f: CGRect) -> Bool {
            let rw = f.width / max(mine.width, 1), rh = f.height / max(mine.height, 1)
            return rw > 0.6 && rw < 1.6 && rh > 0.6 && rh < 1.6
        }
        let view = box ?? CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
        var best: [(CGRect, String)] = []
        var anc: AXUIElement = item
        var budget = nodeBudget
        for depth in 1...6 {
            guard let up = parent(anc) else { break }
            anc = up
            let r = attr(anc, kAXRoleAttribute as String)
            if r == "AXWindow" || r == "AXApplication" { break }
            var level = [anc]
            for _ in 0..<depth {
                var next: [AXUIElement] = []
                for e in level { next += children(e); budget -= 1; if budget <= 0 { break } }
                level = next
                if budget <= 0 || level.count > 2000 { break }
            }
            guard budget > 0 else { break }
            var got: [(CGRect, String)] = []
            for e in level where attr(e, kAXRoleAttribute as String) == role {
                guard let f = frame(e), similar(f), view.contains(CGPoint(x: f.midX, y: f.midY)) else { continue }
                got.append((f, title(e)))
            }
            if got.count > best.count { best = got }
            if best.count >= 200 { break }
        }
        var items: [(CGRect, String)] = []
        for f in best where !items.contains(where: { hypot($0.0.midX - f.0.midX, $0.0.midY - f.0.midY) < 6 }) { items.append(f) }
        guard items.count >= 2, items.contains(where: { $0.0.contains(CGPoint(x: mine.midX, y: mine.midY)) }) else { return nil }
        return Row(items: items.map(\.0), titles: items.map(\.1), vertical: true, grid: true)
    }
}

/// Janela de cima debaixo do ponto (02/12/2026, ímã dos cantos/bordas/barra): só o CGWindowList (sem AX), camada 0,
/// com 24 pt de folga em volta (os cantos e as bordas ficam na beirada). Janela do próprio app = nil.
enum WindowFrameLocator {
    nonisolated static func frame(at p: CGPoint) -> CGRect? {
        let me = getpid()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.width > 60, rect.height > 60,
                  rect.insetBy(dx: -24, dy: -24).contains(p) else { continue }
            return pid == me ? nil : rect
        }
        return nil
    }
}

// MARK: - Fonte dos alvos (ponto de extensão da Fase 3)

/// De onde os ímãs leem Dock, fileira e janela. Hoje: Acessibilidade + CGWindowList (`AXSnapTargetSource`).
/// FASE 3 (mapa de alvos do N.O.A.H.): quando o mapa existir, ele entra aqui como outra fonte (ex.: um
/// `TargetMapSnapSource` que responde do mapa já montado e só cai no AX quando o mapa não cobre o ponto) e é passado no
/// `SnapProbe(source:)` — o `HandCamera` e a sessão não mudam. As chamadas rodam na fila `.utility` do `SnapProbe`.
/// Regra: SÓ LEITURA. Nunca escrever atributos (nada de `AXEnhancedUserInterface`, que muda o app alheio e deixa o
/// Chrome/Electron lento), nunca executar ações.
protocol SnapTargetSource: Sendable {
    func dock() -> (items: [CGRect], titles: [String], vertical: Bool)?
    func row(at p: CGPoint) -> UIRowLocator.Row?
    func window(at p: CGPoint) -> ResizableWindowHit?
}

/// Fonte padrão: leitura direta pela Acessibilidade (Dock, fileira) e pelo CGWindowList (janela).
struct AXSnapTargetSource: SnapTargetSource {
    func dock() -> (items: [CGRect], titles: [String], vertical: Bool)? { DockItemsLocator.read() }
    func row(at p: CGPoint) -> UIRowLocator.Row? { TargetProbe.ownWindowUnder(p) ? nil : UIRowLocator.row(at: p) }
    func window(at p: CGPoint) -> ResizableWindowHit? { WindowFrameLocator.lookup(at: p) }
}

// MARK: - Cache das leituras (puro: testável sem AX)

/// Guarda a última fileira e a última janela lidas e diz quando dá para reaproveitar em vez de perguntar ao AX de novo:
/// cursor ainda dentro da área da fileira lida (e ela é recente) = mesma fileira; leitura lenta (app travado) = pausa
/// as leituras de fileira por um tempo. Rolagem (`invalidate`) joga a fileira fora.
struct SnapReadCache: Sendable {
    /// Intervalo mínimo entre leituras de verdade (limite de taxa).
    var minInterval: TimeInterval = 0.3
    /// Validade da fileira guardada com o cursor dentro dela.
    var rowTTL: TimeInterval = 1.2
    /// Validade da janela guardada com o cursor longe das bordas.
    var windowTTL: TimeInterval = 1.0
    /// Folga em volta dos itens da fileira (pt) para ainda contar como "dentro".
    var rowSlack: CGFloat = 8
    /// Longe das bordas da janela (pt): perto delas (cantos, redimensionar) lê sempre de novo.
    var windowEdge: CGFloat = 40
    /// Leitura acima disto = app lento: fileira em pausa por `backoff`.
    var slowRead: TimeInterval = 0.25
    var backoff: TimeInterval = 2

    private(set) var row: UIRowLocator.Row?
    private(set) var rowArea: CGRect?
    private(set) var rowAt: TimeInterval = -.infinity
    private(set) var rowTriedAt: TimeInterval = -.infinity
    private(set) var window: ResizableWindowHit?
    private(set) var windowAt: TimeInterval = -.infinity
    private(set) var windowTriedAt: TimeInterval = -.infinity
    private(set) var pausedUntil: TimeInterval = -.infinity

    enum Decision: Equatable { case skip, cached, read }

    func rowDecision(at c: CGPoint, t: TimeInterval) -> Decision {
        if let area = rowArea, row != nil, t - rowAt <= rowTTL, area.contains(c) { return .cached }
        if t < pausedUntil || t - rowTriedAt < minInterval { return .skip }
        return .read
    }

    func windowDecision(at c: CGPoint, t: TimeInterval) -> Decision {
        if let w = window, t - windowAt <= windowTTL, w.frame.insetBy(dx: windowEdge, dy: windowEdge).contains(c) { return .cached }
        if t - windowTriedAt < minInterval { return .skip }
        return .read
    }

    mutating func rowRequested(at t: TimeInterval) { rowTriedAt = t }
    mutating func windowRequested(at t: TimeInterval) { windowTriedAt = t }

    mutating func storeRow(_ r: UIRowLocator.Row?, at t: TimeInterval, took: TimeInterval) {
        row = r
        rowAt = t
        rowArea = r.flatMap { r in
            r.items.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -rowSlack, dy: -rowSlack)
        }
        if took > slowRead { pausedUntil = t + backoff }
    }

    mutating func storeWindow(_ w: ResizableWindowHit?, at t: TimeInterval) {
        window = w
        windowAt = t
    }

    /// Rolou / mudou de app: as posições guardadas não valem mais.
    mutating func invalidate() {
        row = nil; rowArea = nil; rowAt = -.infinity
        window = nil; windowAt = -.infinity
    }
}

// MARK: - Leitor

/// Lê o Dock (a cada 3 s), a fileira debaixo do cursor e a janela numa fila `.utility` própria e entrega na fila de quem
/// chama. Fase 6: com cache (`SnapReadCache`) — cursor ainda dentro da fileira lida = sem pergunta nova ao AX —,
/// limite de taxa, teto curto por mensagem e pausa quando o app demora a responder.
final class SnapProbe: @unchecked Sendable {
    /// Teto por mensagem do AX nos elementos da fileira (s) e o teto global (o mesmo do `TargetProbe`).
    static let elementTimeout: Float = 0.12
    static let globalTimeout: Float = 0.25

    // Tudo abaixo (menos `queue` e `source`) só é tocado na fila de quem chama (a fila do Vision).
    private let queue = DispatchQueue(label: "airgesture.snap", qos: .utility)
    private let source: any SnapTargetSource
    private var busy = false
    private var lastDock: TimeInterval = -.infinity
    private var cache = SnapReadCache()

    init(source: any SnapTargetSource = AXSnapTargetSource()) { self.source = source }

    /// Joga fora a fileira e a janela guardadas (chame na fila de quem chama `maybeRead`, ex.: depois de rolar).
    func invalidate() { cache.invalidate() }

    func maybeRead(cursor c: CGPoint, wantRow: Bool, wantWindow: Bool = false, at t: TimeInterval, replyQueue: DispatchQueue,
                   dock: @escaping @Sendable ((items: [CGRect], titles: [String], vertical: Bool)?) -> Void,
                   row: @escaping @Sendable (UIRowLocator.Row?) -> Void,
                   window: @escaping @Sendable (CGRect?) -> Void = { _ in },
                   windowHit: @escaping @Sendable (ResizableWindowHit?) -> Void = { _ in }) {
        guard !busy else { return }
        let readDock = t - lastDock > 3
        let rowDo = wantRow ? cache.rowDecision(at: c, t: t) : .skip
        let winDo = wantWindow ? cache.windowDecision(at: c, t: t) : .skip
        let readRow = rowDo == .read, readWindow = winDo == .read
        // Do cache: entrega sem tocar no AX (o `setRow`/`setWindow` da sessão aceitam a mesma leitura de novo).
        if rowDo == .cached || winDo == .cached {
            let r = cache.row, w = cache.window
            let sendRow = rowDo == .cached, sendWin = winDo == .cached
            replyQueue.async {
                if sendRow { row(r) }
                if sendWin { window(w.flatMap { $0.isOwn ? nil : $0.frame }); windowHit(w) }
            }
        }
        guard readDock || readRow || readWindow else { return }
        if readDock { lastDock = t }
        if readRow { cache.rowRequested(at: t) }
        if readWindow { cache.windowRequested(at: t) }
        busy = true
        let src = source
        queue.async { [self] in
            let d = readDock ? src.dock() : nil
            let started = ProcessInfo.processInfo.systemUptime
            let r = readRow ? src.row(at: c) : nil
            let took = ProcessInfo.processInfo.systemUptime - started
            // Uma leitura do CGWindowList só: o quadro (ímã) e o dono (redimensionar pelo canto, 03/12/2026).
            let hit = readWindow ? src.window(at: c) : nil
            let w = hit.flatMap { $0.isOwn ? nil : $0.frame }
            replyQueue.async { [self] in
                busy = false
                if readRow { cache.storeRow(r, at: t, took: took) }
                if readWindow { cache.storeWindow(hit, at: t) }
                if readDock { dock(d) }
                if readRow { row(r) }
                if readWindow { window(w); windowHit(hit) }
            }
        }
    }
}
