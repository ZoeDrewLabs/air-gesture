import ApplicationServices
import AppKit
import CoreGraphics
import Foundation

// MARK: - Trava da pinça e ímã do Dock (02/12/2026, pedido dela)
//
// "O ponteiro do mouse vai ficar só para navegação, e assim que ele identificar que eu estou começando um gesto de
// pinça, ele vai travar o ponteiro." e "Se eu estou em cima de um aplicativo [no Dock] e ele vê que o meu dedo está
// parado, ele vai fazer um lock-in nesse aplicativo. Se o dedo começou a mexer para cima ou para baixo, ele vai
// passando para o próximo e depois para o próximo."
// As duas peças são puras (o simulador do dia a dia usa as mesmas); só `DockItemsLocator` lê o Dock pela
// Acessibilidade.

/// Trava o cursor assim que a pinça COMEÇA a fechar: polegar e indicador abaixo de `start` (palmas) depois de caírem
/// pelo menos `drop` em relação ao mais aberto dos últimos `window` s (o polegar parado perto do dedo não trava).
/// Destrava se a mão reabre (acima de `start + reopen`) sem pinçar.
struct PinchCloseLock: Sendable {
    var start: CGFloat = 0.55
    var drop: CGFloat = 0.12
    var window: TimeInterval = 0.5
    var reopen: CGFloat = 0.08
    /// Travado sem a pinça confirmar por mais que isto = não era pinça: solta (o cursor não fica preso).
    var maxWait: TimeInterval = 1.0

    private var recent: [(t: TimeInterval, r: CGFloat)] = []
    private(set) var locked = false
    private var lockedAt: TimeInterval = 0
    /// Depois de soltar por `maxWait`, só volta a travar quando a mão abrir de novo.
    private var needsOpen = false

    init() {}

    mutating func reset() { recent.removeAll(); locked = false; needsOpen = false }

    /// true = cursor parado neste quadro. `pinching` = a pinça já confirmou (aí quem segura é a própria pinça).
    mutating func update(ratio: CGFloat?, pinching: Bool, at t: TimeInterval) -> Bool {
        guard let r = ratio else { return locked }
        recent.append((t, r)); recent.removeAll { t - $0.t > window }
        if pinching { if !locked { lockedAt = t }; locked = true; return true }
        if needsOpen { if r > start + reopen { needsOpen = false }; return false }
        if locked {
            if r > start + reopen { locked = false }
            else if t - lockedAt > maxWait { locked = false; needsOpen = true }
            return locked
        }
        let top = recent.map(\.r).max() ?? r
        if r < start, top - r >= drop { locked = true; lockedAt = t }
        return locked
    }
}

/// Ímã numa FILEIRA de alvos (Dock na vertical, botões fechar/minimizar/redimensionar na horizontal): cursor em cima de
/// um alvo = preso no CENTRO dele (dedo parado = fica). Mexer o dedo ao longo da fileira passa para o alvo seguinte a
/// cada `stepFraction` do espaço entre eles (no mínimo `minStep` pt; um de cada vez, sem pular); afastar da fileira mais
/// que `exitDistance` solta. Pedido dela, 02/12/2026 ("trava no primeiro botão; mexendo para o lado esquerdo vai para o
/// botão esquerdo, para o direito vai para o direito").
struct TargetRowSnap: Sendable {
    /// Alvos na ordem da fileira (de cima para baixo ou da esquerda para a direita).
    var items: [CGRect] = []
    var vertical = true
    /// Passo = espaço entre alvos × isto. 1,0 (simulação 02/12/2026: 0,6 deixava o cursor mais rápido que a mão e a
    /// pessoa passava do alvo — Dock 43% → 39,5%).
    var stepFraction: CGFloat = 1.0
    /// Alvo mais largo que isto no eixo de lado (linha de lista): o cursor anda LIVRE de lado dentro dele (só o eixo
    /// da fileira fica preso); menor (ícone, botão): fica no centro. Simulação: prender no meio de linha larga 36% → 25%.
    var centerBelow: CGFloat = 60
    var minStep: CGFloat = 20
    var exitDistance: CGFloat = 45
    /// Só o lado de DENTRO da tela solta (Dock: ir para a borda não solta). false = qualquer lado solta (botões).
    var exitInwardOnly = true
    /// Passar do primeiro/último alvo solta (botões); false = fica no da ponta (Dock).
    var exitPastEnds = false
    /// Margem para "estar em cima" de um alvo ao entrar.
    var catchMargin: CGFloat = 4
    /// TRILHO (barra de rolagem, 02/12/2026 pedido dela): um alvo comprido; preso, o cursor fica na linha do meio dele
    /// e anda LIVRE ao longo (para clicar/arrastar com a pinça); afastar para o lado solta.
    var track = false
    private var trackPos: CGFloat = 0

    private(set) var index: Int?
    private var along: CGFloat = 0
    private var away: CGFloat = 0
    private var perp: CGFloat = 0
    /// Alvo que acabou de soltar: não prende de novo até o cursor sair dele (senão o cursor, ainda em cima do ícone,
    /// era pego de volta no quadro seguinte e nunca saía).
    private var skip: Int?

    init() {}

    mutating func reset() { if let i = index { skip = i }; index = nil; along = 0; away = 0; perp = 0 }

    private func perpRange(_ r: CGRect) -> (lo: CGFloat, hi: CGFloat) { vertical ? (r.minX, r.maxX - 1) : (r.minY, r.maxY - 1) }
    private func point(_ r: CGRect) -> CGPoint {
        let size = vertical ? r.width : r.height
        let (lo, hi) = perpRange(r)
        let q = size > centerBelow ? min(max(perp, lo), hi) : (vertical ? r.midX : r.midY)
        return vertical ? CGPoint(x: q, y: r.midY) : CGPoint(x: r.midX, y: q)
    }

    private var pitch: CGFloat {
        guard items.count > 1, let a = items.first, let b = items.last else {
            return vertical ? (items.first?.height ?? 60) : (items.first?.width ?? 60)
        }
        let span = vertical ? abs(b.midY - a.midY) : abs(b.midX - a.midX)
        return span / CGFloat(items.count - 1)
    }

    /// `proposed` = onde o cursor iria; `move` = o deslocamento deste quadro; `screenMid` = meio da tela no eixo
    /// perpendicular (decide qual lado é "dentro"). Devolve o ponto preso no alvo, ou nil (fora: o cursor anda normal).
    mutating func update(proposed p: CGPoint, move: CGVector, screenMid: CGFloat) -> CGPoint? {
        guard !items.isEmpty else { reset(); return nil }
        if track, let i = index, i < items.count {
            let r = items[i]
            away += vertical ? move.dx : move.dy
            if abs(away) > exitDistance { reset(); return nil }
            trackPos += vertical ? move.dy : move.dx
            let lo = vertical ? r.minY : r.minX, hi = vertical ? r.maxY - 1 : r.maxX - 1
            if trackPos < lo - exitDistance || trackPos > hi + exitDistance { reset(); return nil }
            let a = min(max(trackPos, lo), hi)
            return vertical ? CGPoint(x: r.midX, y: a) : CGPoint(x: a, y: r.midY)
        }
        if let i = index, i < items.count {
            along += vertical ? move.dy : move.dx
            let o = vertical ? move.dx : move.dy
            perp += o
            if exitInwardOnly {
                // +1 = a fileira está do lado maior (direita/embaixo): ir para dentro é andar para −.
                let side: CGFloat = (vertical ? items[i].midX : items[i].midY) > screenMid ? 1 : -1
                away = max(0, away - o * side)
                if away > exitDistance { reset(); return nil }
            } else {
                // Sai quando passa da BEIRA do alvo (de lado) mais que `exitDistance`.
                let (lo, hi) = perpRange(items[i])
                let size = vertical ? items[i].width : items[i].height
                let (a, b) = size > centerBelow ? (lo, hi) : ((lo + hi) / 2, (lo + hi) / 2)
                if perp < a - exitDistance || perp > b + exitDistance { reset(); return nil }
            }
            let step = max(pitch * stepFraction, minStep)
            var j = i
            while abs(along) >= step {
                let dir = along > 0 ? 1 : -1
                let next = j + dir
                if next < 0 || next >= items.count {
                    if exitPastEnds, abs(along) >= step * 1.5 { reset(); return nil }
                    along = CGFloat(dir) * min(abs(along), step * 1.5)
                    break
                }
                j = next; along -= CGFloat(dir) * step
            }
            index = j
            return point(items[j])
        }
        if let k = skip, k < items.count, items[k].insetBy(dx: -catchMargin, dy: -catchMargin).contains(p) { return nil }
        skip = nil
        guard let i = items.firstIndex(where: { $0.insetBy(dx: -catchMargin, dy: -catchMargin).contains(p) }) else { return nil }
        index = i; along = 0; away = 0
        perp = vertical ? p.x : p.y
        if track {
            let r = items[i]
            trackPos = vertical ? min(max(p.y, r.minY), r.maxY - 1) : min(max(p.x, r.minX), r.maxX - 1)
            return vertical ? CGPoint(x: r.midX, y: trackPos) : CGPoint(x: trackPos, y: r.midY)
        }
        return point(items[i])
    }
}

/// Ímã em GRADE (02/12/2026, pedido dela: "a gente pega toda e qualquer interface, como a do YouTube, e transforma em
/// vários quadrados; o direcionamento vai ser quadrado por quadrado… até a pinça clicar"). Vídeos do YouTube/Facebook,
/// ícones do Finder, Fotos, álbuns do Music: preso no centro do quadrado; mexer a mão passa para o VIZINHO naquela
/// direção (o mais perto, um de cada vez) depois de andar ~`stepFraction` da distância até ele; sem vizinho, empurrar
/// mais `exitDistance` solta.
struct TargetGridSnap: Sendable {
    var items: [CGRect] = []
    var stepFraction: CGFloat = 1.0
    var minStep: CGFloat = 24
    var exitDistance: CGFloat = 60

    private(set) var index: Int?
    private var acc = CGVector.zero
    private var skip: Int?

    init() {}

    mutating func reset() { if let i = index { skip = i }; index = nil; acc = .zero }

    private func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    /// Vizinho na direção (dx, dy unitário num eixo): à frente e não muito de lado; o de menor (frente + 2× lado).
    func neighbor(of i: Int, dx: CGFloat, dy: CGFloat) -> Int? {
        let c = center(items[i])
        var best: (j: Int, score: CGFloat)?
        for (j, r) in items.enumerated() where j != i {
            let d = CGPoint(x: r.midX - c.x, y: r.midY - c.y)
            let ahead = d.x * dx + d.y * dy
            let side = abs(d.x * dy - d.y * dx)
            guard ahead > 4, side < ahead * 1.2 + (dx != 0 ? items[i].height : items[i].width) * 0.5 else { continue }
            let score = ahead + 2 * side
            if best.map({ score < $0.score }) ?? true { best = (j, score) }
        }
        return best?.j
    }

    mutating func update(proposed p: CGPoint, move: CGVector) -> CGPoint? {
        guard !items.isEmpty else { reset(); return nil }
        if var i = index, i < items.count {
            acc.dx += move.dx; acc.dy += move.dy
            for _ in 0..<4 {
                let horiz = abs(acc.dx) >= abs(acc.dy)
                let a = horiz ? acc.dx : acc.dy
                guard abs(a) > 0.5 else { break }
                let s: CGFloat = a > 0 ? 1 : -1
                guard let j = neighbor(of: i, dx: horiz ? s : 0, dy: horiz ? 0 : s) else {
                    let half = (horiz ? items[i].width : items[i].height) / 2
                    if abs(a) > half + exitDistance { reset(); return nil }
                    break
                }
                let dist = horiz ? abs(items[j].midX - items[i].midX) : abs(items[j].midY - items[i].midY)
                let step = max(dist * stepFraction, minStep)
                guard abs(a) >= step else { break }
                i = j
                if horiz { acc.dx -= s * step; acc.dy = 0 } else { acc.dy -= s * step; acc.dx = 0 }
            }
            index = i
            return center(items[i])
        }
        if let k = skip, k < items.count, items[k].contains(p) { return nil }
        skip = nil
        guard let i = items.firstIndex(where: { $0.contains(p) }) else { return nil }
        index = i; acc = .zero
        return center(items[i])
    }
}

/// Ímã da JANELA (02/12/2026, pedido dela: "ímã nos quatro cantos para redimensionar… um ímã em cada borda… e um na
/// parte do meio da barra para segurar e reposicionar"). Nove pontos da janela debaixo do cursor: 4 cantos e o meio de
/// cada lado (redimensionar) e o meio da barra de cima (arrastar). Perto de um ponto (`catchRadius`) o cursor PRENDE nele
/// (dedo parado = fica); a pinça segura e arrasta dali. Afastar mais que `exitDistance` solta.
struct WindowHandleSnap: Sendable {
    enum Handle: String, Sendable, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, titleBar
    }
    var catchRadius: CGFloat = 20
    var exitDistance: CGFloat = 34
    /// Altura da barra de título: o ponto de arrastar fica no meio dela.
    var titleBarHeight: CGFloat = 28

    private(set) var window: CGRect?
    private(set) var handle: Handle?
    private var offset = CGVector.zero
    private var skip: Handle?

    init() {}

    mutating func setWindow(_ w: CGRect?) {
        guard handle == nil else { return }   // preso: mantém a janela de antes até soltar
        window = w
    }

    mutating func reset() { if let h = handle { skip = h }; handle = nil; offset = .zero }

    func point(_ h: Handle, in w: CGRect) -> CGPoint {
        switch h {
        case .topLeft: CGPoint(x: w.minX, y: w.minY)
        case .top: CGPoint(x: w.midX, y: w.minY)
        case .topRight: CGPoint(x: w.maxX - 1, y: w.minY)
        case .right: CGPoint(x: w.maxX - 1, y: w.midY)
        case .bottomRight: CGPoint(x: w.maxX - 1, y: w.maxY - 1)
        case .bottom: CGPoint(x: w.midX, y: w.maxY - 1)
        case .bottomLeft: CGPoint(x: w.minX, y: w.maxY - 1)
        case .left: CGPoint(x: w.minX, y: w.midY)
        case .titleBar: CGPoint(x: w.midX, y: w.minY + min(titleBarHeight / 2, w.height / 4))
        }
    }

    mutating func update(proposed p: CGPoint, move: CGVector) -> CGPoint? {
        guard let w = window, w.width > 60, w.height > 60 else { reset(); return nil }
        if let h = handle {
            offset.dx += move.dx; offset.dy += move.dy
            if hypot(offset.dx, offset.dy) > exitDistance { reset(); return nil }
            return point(h, in: w)
        }
        var best: (Handle, CGFloat)?
        for h in Handle.allCases {
            let q = point(h, in: w)
            let d = hypot(q.x - p.x, q.y - p.y)
            if d <= catchRadius, best.map({ d < $0.1 }) ?? true { best = (h, d) }
        }
        if let s = skip {
            let q = point(s, in: w)
            if hypot(q.x - p.x, q.y - p.y) <= catchRadius { return nil }
            skip = nil
        }
        guard let (h, _) = best else { return nil }
        handle = h; offset = .zero
        return point(h, in: w)
    }
}
