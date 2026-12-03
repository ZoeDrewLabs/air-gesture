@testable import AirGestureKit
import CoreGraphics
import Foundation
import XCTest

/// Pinça no canto da janela + arrastar = redimensionar (03/12/2026, vindo do N.O.A.H. 76e3aff).
/// Geometria pura (`GestureDriveWindowResize.swift`) e a fiação na sessão (nenhum botão do mouse desce no canto).
final class WindowCornerResizeTests: XCTestCase {
    typealias G = WindowResizeGeometry
    let win = CGRect(x: 100, y: 100, width: 800, height: 500)
    let screen = CGRect(x: 0, y: 24, width: 1470, height: 932)

    func testCornerZone() {
        XCTAssertEqual(G.corner(at: CGPoint(x: 890, y: 590), in: win), .bottomRight, "dentro do canto de baixo à direita")
        XCTAssertEqual(G.corner(at: CGPoint(x: 915, y: 615), in: win), .bottomRight, "um pouco FORA do canto também pega")
        XCTAssertEqual(G.corner(at: CGPoint(x: 110, y: 590), in: win), .bottomLeft)
        XCTAssertEqual(G.corner(at: CGPoint(x: 890, y: 110), in: win), .topRight)
        XCTAssertEqual(G.corner(at: CGPoint(x: 105, y: 105), in: win), .topLeft)
        XCTAssertNil(G.corner(at: CGPoint(x: 500, y: 590), in: win), "meio da borda de baixo não é canto")
        XCTAssertNil(G.corner(at: CGPoint(x: 500, y: 350), in: win), "meio da janela não é canto")
        XCTAssertNil(G.corner(at: CGPoint(x: 960, y: 650), in: win), "longe demais do canto")
        XCTAssertEqual(G.corner(at: CGPoint(x: 50, y: 45), in: CGRect(x: 0, y: 0, width: 60, height: 50)), .bottomRight,
                       "janela pequena: o canto mais perto ganha")
    }

    func testResizedKeepsOppositeCornerAndLimits() {
        XCTAssertEqual(G.resized(win, corner: .bottomRight, delta: CGVector(dx: 100, dy: 50), bounds: screen),
                       CGRect(x: 100, y: 100, width: 900, height: 550))
        let tl = G.resized(win, corner: .topLeft, delta: CGVector(dx: -50, dy: -30), bounds: screen)
        XCTAssertEqual(tl, CGRect(x: 50, y: 70, width: 850, height: 530))
        XCTAssertTrue(tl.maxX == win.maxX && tl.maxY == win.maxY, "canto oposto parado")
        let tiny = G.resized(win, corner: .bottomRight, delta: CGVector(dx: -2000, dy: -2000), bounds: screen)
        XCTAssertTrue(tiny.size == G.fallbackMinSize && tiny.origin == win.origin, "não encolhe abaixo do mínimo")
        let shrinkTL = G.resized(win, corner: .topLeft, delta: CGVector(dx: 2000, dy: 2000), bounds: screen)
        XCTAssertTrue(shrinkTL.maxX == win.maxX && shrinkTL.maxY == win.maxY && shrinkTL.size == G.fallbackMinSize)
        let huge = G.resized(win, corner: .bottomRight, delta: CGVector(dx: 5000, dy: 5000), bounds: screen)
        XCTAssertTrue(huge.maxX == screen.maxX && huge.maxY == screen.maxY, "não passa da borda da tela")
        let up = G.resized(win, corner: .topRight, delta: CGVector(dx: 0, dy: -500), bounds: screen)
        XCTAssertTrue(up.minY == screen.minY && up.maxY == win.maxY, "não sobe por baixo da barra de menus")
        let cam = G.resized(win, corner: .bottomRight, delta: CGVector(dx: 160, dy: 0), bounds: screen, aspect: 16.0 / 10.0)
        XCTAssertTrue(cam.width == 960 && cam.height == 600, "proporção travada")
    }

    func testSessionFollowsCursor() {
        var s = WindowResizeSession(corner: .bottomLeft, startFrame: win, startCursor: CGPoint(x: 110, y: 590))
        s.minSize = CGSize(width: 300, height: 200)
        XCTAssertEqual(s.frame(for: CGPoint(x: 60, y: 640), bounds: screen), CGRect(x: 50, y: 100, width: 850, height: 550))
        XCTAssertEqual(s.frame(for: CGPoint(x: 110, y: 590), bounds: screen), win, "cursor parado = mesma janela")
    }

    // MARK: Sessão do Air Gesture

    typealias S = AirGestureSessionTests

    /// Pinça fecha, segura e (opcional) a mão anda com os dedos juntos, depois abre.
    private func pinch(window: CGRect?, travel: Double) -> (outs: [AirOutput], session: AirGestureSession) {
        var (s, t) = S.engaged()
        s.snapEnabled = false   // sem ímã: o cursor fica onde a mão põe
        s.setWindow(window)
        let close = S.feed(&s, from: t, dur: 0.15) { u in S.hand(pinch: max(0.8 - (u - t) * 8, 0.08)) }
        let hold = S.feed(&s, from: close.end, dur: 0.3) { _ in S.hand(pinch: 0.08) }
        let move = S.feed(&s, from: hold.end, dur: 0.6) { u in
            S.hand(wristX: 0.5 - travel * min((u - hold.end) / 0.4, 1), pinch: 0.08)
        }
        let open = S.feed(&s, from: move.end, dur: 0.3) { _ in S.hand(wristX: 0.5 - travel, pinch: 0.8) }
        return (close.out + hold.out + move.out + open.out, s)
    }

    private func count(_ o: [AirOutput], _ f: (AirOutput) -> Bool) -> Int { o.filter(f).count }
    private func isDown(_ o: AirOutput) -> Bool { if case .leftDown = o { return true }; return false }
    private func isUp(_ o: AirOutput) -> Bool { if case .leftUp = o { return true }; return false }
    private func isDrag(_ o: AirOutput) -> Bool { if case .leftDragged = o { return true }; return false }
    private func isEnd(_ o: AirOutput) -> Bool { if case .resizeEnded = o { return true }; return false }

    /// Cursor em (720, 450): janela com o canto de baixo à direita ali perto.
    private let cornerWindow = CGRect(x: 300, y: 200, width: 430, height: 260)

    func testPinchDragInCornerResizesWithoutMouseButton() {
        let (o, s) = pinch(window: cornerWindow, travel: 0.1)
        let frames = o.compactMap { out -> (CGRect, CGRect, Bool, Bool)? in
            if case .resizeWindow(let a, let b, let l, let tp) = out { return (a, b, l, tp) }; return nil
        }
        XCTAssertFalse(frames.isEmpty, "redimensionou: \(o)")
        XCTAssertEqual(count(o, isDown), 0, "nenhum botão desce no canto")
        XCTAssertEqual(count(o, isDrag), 0)
        XCTAssertEqual(count(o, isUp), 0)
        XCTAssertEqual(count(o, isEnd), 1, "fim do redimensionar quando a pinça abre")
        guard let last = frames.last else { return }
        XCTAssertEqual(last.0, cornerWindow)
        XCTAssertFalse(last.2 || last.3, "canto de baixo à direita")
        XCTAssertEqual(last.1.origin, cornerWindow.origin, "canto oposto (cima à esquerda) parado")
        XCTAssertGreaterThan(last.1.width, cornerWindow.width + 50, "a mão foi para a esquerda da imagem = cursor para a direita")
        XCTAssertNil(s.resize)
    }

    func testPinchWithoutMovingInCornerIsAClick() {
        let (o, _) = pinch(window: cornerWindow, travel: 0)
        XCTAssertEqual(count(o, isDown), 1, "\(o)")
        XCTAssertEqual(count(o, isUp), 1)
        XCTAssertEqual(count(o, isEnd), 0)
    }

    func testPinchDragAwayFromCornerIsAMouseDrag() {
        let (o, _) = pinch(window: CGRect(x: 100, y: 100, width: 1200, height: 700), travel: 0.1)
        XCTAssertEqual(count(o, isDown), 1)
        XCTAssertGreaterThan(count(o, isDrag), 0)
        XCTAssertEqual(count(o, isUp), 1)
        XCTAssertFalse(o.contains { if case .resizeWindow = $0 { return true }; return false })
    }

    func testCornerResizeOffIsAMouseDrag() {
        var (s, t) = S.engaged()
        s.snapEnabled = false
        s.cornerResizeEnabled = false
        s.setWindow(cornerWindow)
        let close = S.feed(&s, from: t, dur: 0.15) { u in S.hand(pinch: max(0.8 - (u - t) * 8, 0.08)) }
        let move = S.feed(&s, from: close.end, dur: 0.9) { u in S.hand(wristX: 0.5 - 0.1 * min((u - close.end) / 0.4, 1), pinch: 0.08) }
        let o = close.out + move.out
        XCTAssertEqual(count(o, isDown), 1)
        XCTAssertFalse(o.contains { if case .resizeWindow = $0 { return true }; return false })
    }
}
