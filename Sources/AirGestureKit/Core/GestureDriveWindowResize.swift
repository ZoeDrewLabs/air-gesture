import Foundation
import CoreGraphics

// MARK: - Air Gesture: redimensionar janela pela PINÇA NO CANTO (03/12/2026, pedido dela)
//
// "Pinça no canto do app e arrastar para redimensionar." Antes a pinça segurada no canto virava um arrasto de mouse
// comum (leftDown + dragged) no ponto congelado — e a borda de redimensionar do macOS tem poucos pontos: a mão quase
// nunca acertava, e quando errava arrastava o conteúdo. Agora o canto tem uma ZONA GRANDE (dentro e fora da janela) e,
// dentro dela, a pinça arrastada muda o tamanho da janela DIRETO (AX do app dono / `setFrame` nas janelas do próprio
// N.O.A.H.), com o canto OPOSTO parado no lugar. Não depende de o cursor estar em cima da borda exata.
//
// Lógica pura (sem AppKit, sem AX), testada em `Tests/run-gesture-tests.sh`. Coordenadas do CG (origem em cima à
// esquerda, y para baixo), as mesmas do cursor do Air Gesture.

enum WindowCorner: String, Sendable, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }

    var label: String {
        switch self {
        case .topLeft: "canto de cima à esquerda"
        case .topRight: "canto de cima à direita"
        case .bottomLeft: "canto de baixo à esquerda"
        case .bottomRight: "canto de baixo à direita"
        }
    }
}

enum WindowResizeGeometry {
    /// Zona do canto: até `inside` pt para dentro da janela e `outside` pt para fora, nos DOIS eixos.
    static let insideMargin: CGFloat = 40
    static let outsideMargin: CGFloat = 24
    /// Tamanho mínimo quando o app não diz o dele.
    static let fallbackMinSize = CGSize(width: 220, height: 140)
    /// Faixa de cima reservada à barra de menus (a janela não sobe por baixo dela).
    static let menuBarHeight: CGFloat = 24

    /// Qual canto da janela está debaixo do cursor (nil = nenhum). Janela pequena: o canto mais perto ganha.
    static func corner(at p: CGPoint, in frame: CGRect,
                       inside: CGFloat = insideMargin, outside: CGFloat = outsideMargin) -> WindowCorner? {
        guard frame.width > 1, frame.height > 1 else { return nil }
        let dl = p.x - frame.minX, dr = frame.maxX - p.x
        let dt = p.y - frame.minY, db = frame.maxY - p.y
        func inZone(_ d: CGFloat) -> Bool { d >= -outside && d <= inside }
        let left = inZone(dl), right = inZone(dr), top = inZone(dt), bottom = inZone(db)
        guard left || right, top || bottom else { return nil }
        let isLeft = left && (!right || abs(dl) <= abs(dr))
        let isTop = top && (!bottom || abs(dt) <= abs(db))
        switch (isTop, isLeft) {
        case (true, true): return .topLeft
        case (true, false): return .topRight
        case (false, true): return .bottomLeft
        case (false, false): return .bottomRight
        }
    }

    /// Novo quadro da janela: o canto pego anda `delta`, o canto oposto fica parado. Respeita o tamanho mínimo, a
    /// área da tela (`bounds`, já sem a barra de menus) e, com `aspect` > 0, a proporção largura/altura (manda a largura).
    static func resized(_ start: CGRect, corner: WindowCorner, delta: CGVector, minSize: CGSize = fallbackMinSize,
                        bounds: CGRect, aspect: CGFloat = 0) -> CGRect {
        let minW = max(minSize.width, 1), minH = max(minSize.height, 1)
        // Borda que fica parada (âncora) e o quanto a borda que anda pode ir.
        let anchorX = corner.isLeft ? start.maxX : start.minX
        let anchorY = corner.isTop ? start.maxY : start.minY
        let maxW = corner.isLeft ? anchorX - bounds.minX : bounds.maxX - anchorX
        let maxH = corner.isTop ? anchorY - bounds.minY : bounds.maxY - anchorY
        var w = start.width + (corner.isLeft ? -delta.dx : delta.dx)
        var h = start.height + (corner.isTop ? -delta.dy : delta.dy)
        w = min(max(w, minW), max(maxW, minW))
        h = min(max(h, minH), max(maxH, minH))
        if aspect > 0 {
            let lowW = max(minW, minH * aspect)
            let highW = max(lowW, min(max(maxW, minW), max(maxH, minH) * aspect))
            w = min(max(w, lowW), highW)
            h = w / aspect
        }
        let x = corner.isLeft ? anchorX - w : anchorX
        let y = corner.isTop ? anchorY - h : anchorY
        return CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
    }
}

/// Uma sessão de redimensionar: do fechar da pinça no canto até soltar. Só guarda o começo; o quadro de cada
/// momento sai do cursor (o cursor continua andando com a mão, e o canto da janela vai junto com ele).
struct WindowResizeSession: Sendable, Equatable {
    let corner: WindowCorner
    let startFrame: CGRect
    let startCursor: CGPoint
    var minSize: CGSize = WindowResizeGeometry.fallbackMinSize
    var aspect: CGFloat = 0

    func frame(for cursor: CGPoint, bounds: CGRect) -> CGRect {
        WindowResizeGeometry.resized(startFrame, corner: corner,
                                     delta: CGVector(dx: cursor.x - startCursor.x, dy: cursor.y - startCursor.y),
                                     minSize: minSize, bounds: bounds, aspect: aspect)
    }
}
