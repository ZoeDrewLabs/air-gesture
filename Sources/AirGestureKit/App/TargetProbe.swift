import AppKit
import ApplicationServices
import CoreGraphics

// MARK: - Freio perto de alvos: o que há debaixo do cursor (só LEITURA de Acessibilidade, numa fila própria)
//
// Adaptado do N.O.A.H. (`ClickableLocator.precisionTarget` + `WindowButtonsLocator`). Acha o quadro do controle
// pequeno debaixo do ponto (botão, caixa de seleção, campo, aba, item de menu, link), se o ponto está numa caixa de
// diálogo/folha, e os 3 botões da janela (fechar/minimizar/redimensionar). Janela do PRÓPRIO Air Gesture debaixo do
// ponto = nada de AX (o AX de sistema responderia dentro deste processo, fora da Main, e quebra o app).

/// Alvo de seleção fina debaixo do ponto.
struct PrecisionHit: Sendable {
    var frame: CGRect?
    var inDialog: Bool
    /// Fechar, minimizar e redimensionar da janela debaixo do ponto (quando achados).
    var windowButtons: [CGPoint] = []
}

final class TargetProbe: @unchecked Sendable {
    // `busy` e `lastAt` só são tocados na fila de quem chama (a fila do Vision).
    private let queue = DispatchQueue(label: "airgesture.ax", qos: .utility)
    private var busy = false
    private var lastAt: TimeInterval = -.infinity
    private var ahead = false

    static let precisionRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXSearchField",
        "AXComboBox", "AXTab", "AXDisclosureTriangle", "AXIncrementor", "AXSlider", "AXLink", "AXMenuItem", "AXMenuBarItem",
    ]

    /// Pede uma leitura (no máximo ~8×/s, uma por vez), alternando o ponto do cursor e um ponto 0,15 s À FRENTE dele
    /// (o freio já começa chegando no botão). A resposta volta por `deliver` em `replyQueue`.
    func maybeProbe(cursor c: CGPoint, velocity v: CGVector, at t: TimeInterval, replyQueue: DispatchQueue,
                    deliver: @escaping @Sendable (PrecisionHit) -> Void) {
        guard !busy, t - lastAt > 0.12 else { return }
        lastAt = t
        ahead.toggle()
        let speed = hypot(v.dx, v.dy)
        var q = c
        if ahead, speed > 30 {
            let k = min(speed * 0.15, 120) / speed
            q = CGPoint(x: c.x + v.dx * k, y: c.y + v.dy * k)
        }
        busy = true
        let target = q
        queue.async { [self] in
            let hit = Self.ownWindowUnder(target) ? nil : Self.precisionTarget(at: target)
            replyQueue.async { [self] in
                busy = false
                if let hit { deliver(hit) }
            }
        }
    }

    // MARK: Leituras (fila do AX)

    /// Alguma janela do próprio Air Gesture (alerta, menu) cobre o ponto? CGWindowList: vale de qualquer thread.
    static func ownWindowUnder(_ p: CGPoint) -> Bool {
        let me = getpid()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return true }
        for w in list {
            guard let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.insetBy(dx: -4, dy: -4).contains(p) else { continue }
            if (w[kCGWindowOwnerPID as String] as? pid_t) == me { return true }
        }
        return false
    }

    static func precisionTarget(at p: CGPoint) -> PrecisionHit? {
        let me = getpid()
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, var el = hit else { return nil }
        var pid: pid_t = 0
        if AXUIElementGetPid(el, &pid) == .success, pid == me { return nil }
        var frame: CGRect?
        for level in 0..<14 {
            let role = attr(el, kAXRoleAttribute as String)
            if frame == nil, level < 4, precisionRoles.contains(role),
               let f = Self.frame(of: el), f.width <= 600, f.height <= 160 { frame = f }
            if role == "AXSheet" { return PrecisionHit(frame: frame, inDialog: true) }
            if role == "AXWindow" {
                let sub = attr(el, kAXSubroleAttribute as String)
                var h = PrecisionHit(frame: frame, inDialog: sub == "AXDialog" || sub == "AXSystemDialog")
                h.windowButtons = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute]
                    .compactMap { center(el, $0) }
                return h
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            el = parent as! AXUIElement
        }
        return PrecisionHit(frame: frame, inDialog: false)
    }

    private static func attr(_ e: AXUIElement, _ a: String) -> String {
        var rv: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, a as CFString, &rv) == .success ? (rv as? String ?? "") : ""
    }

    private static func frame(of el: AXUIElement) -> CGRect? {
        var pv: CFTypeRef?, sv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success,
              let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &pos), AXValueGetValue(sv as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private static func center(_ win: AXUIElement, _ a: String) -> CGPoint? {
        var bv: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, a as CFString, &bv) == .success, let bv,
              CFGetTypeID(bv) == AXUIElementGetTypeID(), let f = frame(of: bv as! AXUIElement), f.width > 0 else { return nil }
        return CGPoint(x: f.midX, y: f.midY)
    }
}
