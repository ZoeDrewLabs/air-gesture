import ApplicationServices
import AppKit
import CoreGraphics
import Foundation

// MARK: - Redimensionar janela pela pinça no canto (03/12/2026, vindo do N.O.A.H. 76e3aff)
// Vindo de `Services/GestureDriveWindowLocator.swift` do N.O.A.H., aqui síncrono numa fila própria (como o `SnapProbe`),
// sem OffMain. A geometria (zona do canto, canto oposto parado) é pura: `Core/GestureDriveWindowResize.swift`.
// Janelas do próprio Air Gesture não entram (nunca AX no próprio processo).

/// Janela de cima (camada 0) debaixo do ponto, com o dono: o AX precisa do pid para achar a janela.
struct ResizableWindowHit: Sendable, Equatable {
    let pid: pid_t
    let windowNumber: Int
    let frame: CGRect
    let isOwn: Bool
}

extension WindowFrameLocator {
    /// Igual a `frame(at:)` (camada 0, > 60 pt, folga de fora em volta), mas devolve o dono e o número da janela.
    nonisolated static func lookup(at p: CGPoint, outside: CGFloat = WindowResizeGeometry.outsideMargin) -> ResizableWindowHit? {
        let me = getpid()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let number = w[kCGWindowNumber as String] as? Int,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.width > 60, rect.height > 60,
                  rect.insetBy(dx: -outside, dy: -outside).contains(p) else { continue }
            return ResizableWindowHit(pid: pid, windowNumber: number, frame: rect, isOwn: pid == me)
        }
        return nil
    }
}

/// A janela do AX guardada durante a sessão (o quadro muda a cada passo; não dá para achar de novo pelo quadro).
/// Só usada na fila do `WindowResizeDriver`.
final class AXWindowRef: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
}

/// AX da janela de outro app. Síncrono: chame na fila do `WindowResizeDriver`, nunca na Main.
enum WindowResizer {
    /// Acha a janela do AX do app dono que bate com o quadro do CGWindowList e confere se o tamanho é mudável.
    /// nil = não achou ou a janela não redimensiona. Devolve também o tamanho mínimo, se o app informar.
    static func resolve(_ hit: ResizableWindowHit) -> (AXWindowRef, CGSize?)? {
        guard !hit.isOwn else { return nil }
        let app = AXUIElementCreateApplication(hit.pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        for win in windows.prefix(30) {
            guard let f = frame(of: win), abs(f.minX - hit.frame.minX) < 4, abs(f.minY - hit.frame.minY) < 4,
                  abs(f.width - hit.frame.width) < 6, abs(f.height - hit.frame.height) < 6 else { continue }
            var settable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(win, kAXSizeAttribute as CFString, &settable) == .success,
                  settable.boolValue else { return nil }
            var mv: CFTypeRef?
            var minSize: CGSize?
            if AXUIElementCopyAttributeValue(win, "AXMinimumSize" as CFString, &mv) == .success, let mv,
               CFGetTypeID(mv) == AXValueGetTypeID() {
                var s = CGSize.zero
                if AXValueGetValue(mv as! AXValue, .cgSize, &s), s.width > 0, s.height > 0 { minSize = s }
            }
            return (AXWindowRef(win), minSize)
        }
        return nil
    }

    /// Aplica o quadro (coordenadas do CG). Posição → tamanho → posição de novo com o tamanho que o app aceitou, para o
    /// canto oposto ficar parado mesmo quando o app limita o tamanho. Devolve o quadro real (nil = AX falhou).
    @discardableResult
    static func apply(_ ref: AXWindowRef, frame target: CGRect, left: Bool, top: Bool) -> CGRect? {
        let win = ref.element
        let movesOrigin = left || top
        if movesOrigin { _ = setPoint(win, target.origin) }
        guard setSize(win, target.size) else { return nil }
        guard let got = frame(of: win) else { return nil }
        if movesOrigin, got.size != target.size {
            let x = left ? target.maxX - got.width : target.minX
            let y = top ? target.maxY - got.height : target.minY
            _ = setPoint(win, CGPoint(x: x, y: y))
            return frame(of: win) ?? got
        }
        return got
    }

    private static func setPoint(_ win: AXUIElement, _ p: CGPoint) -> Bool {
        var v = p
        guard let ax = AXValueCreate(.cgPoint, &v) else { return false }
        return AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, ax) == .success
    }

    private static func setSize(_ win: AXUIElement, _ s: CGSize) -> Bool {
        var v = s
        guard let ax = AXValueCreate(.cgSize, &v) else { return false }
        return AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, ax) == .success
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
}

/// Recebe da sessão os quadros pedidos (`AirOutput.resizeWindow`) e aplica pelo AX numa fila própria, um por vez, o
/// mais novo ganha. A janela de cada sessão é a última lida pelo `SnapProbe` (`lastHit`) com o mesmo quadro de início.
final class WindowResizeDriver: @unchecked Sendable {
    // Tudo abaixo só é tocado na fila de quem chama (a fila do Vision); o AX roda em `queue`.
    private let queue = DispatchQueue(label: "airgesture.resize", qos: .userInteractive)
    /// Última janela lida debaixo do cursor (com o dono).
    var lastHit: ResizableWindowHit?
    private var start: CGRect?
    private var hit: ResizableWindowHit?
    private var ref: AXWindowRef?
    private var pending: (frame: CGRect, left: Bool, top: Bool)?
    private var busy = false
    private var failed = false
    private var generation = 0
    /// Tamanho mínimo informado pelo app (quem chama repassa à sessão).
    var onMinSize: ((CGSize) -> Void)?

    func handle(_ o: AirOutput, replyQueue: DispatchQueue) {
        switch o {
        case .resizeWindow(let s, let f, let left, let top):
            if start != s {
                // Sessão nova: a janela é a última lida com o mesmo quadro de início.
                generation += 1
                start = s; ref = nil; pending = nil; failed = false
                hit = lastHit.flatMap { h in
                    !h.isOwn && abs(h.frame.minX - s.minX) < 4 && abs(h.frame.minY - s.minY) < 4
                        && abs(h.frame.width - s.width) < 6 && abs(h.frame.height - s.height) < 6 ? h : nil
                }
                if hit == nil { failed = true; Self.beep() } else { Self.tink() }
            }
            pending = (f, left, top)
            pump(replyQueue: replyQueue)
        case .resizeEnded:
            start = nil   // o último quadro já está em `pending`; a próxima leitura traz o novo
            lastHit = nil
        default:
            break
        }
    }

    private func pump(replyQueue: DispatchQueue) {
        guard !busy, !failed, let next = pending, let hit else { return }
        pending = nil
        busy = true
        let known = ref, gen = generation
        queue.async { [self] in
            var r = known
            var minSize: CGSize?
            if r == nil, let found = WindowResizer.resolve(hit) { r = found.0; minSize = found.1 }
            if let r { WindowResizer.apply(r, frame: next.frame, left: next.left, top: next.top) }
            let r2 = r, minSize2 = minSize
            replyQueue.async { [self] in
                let r = r2, minSize = minSize2
                busy = false
                guard gen == generation else { pump(replyQueue: replyQueue); return }
                if r == nil { failed = true; Self.beep(); return }
                ref = r
                if let minSize { onMinSize?(minSize) }
                pump(replyQueue: replyQueue)
            }
        }
    }

    private static func beep() { DispatchQueue.main.async { NSSound.beep() } }
    private static func tink() { DispatchQueue.main.async { NSSound(named: "Tink")?.play() } }
}
