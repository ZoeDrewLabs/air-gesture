@testable import AirGestureKit
import CoreGraphics
import Foundation
import XCTest

/// A sessão do app (núcleo + rolagem de 2 dedos + contagem de cliques + mouse físico). Nenhum evento sai para o sistema.
final class AirGestureSessionTests: XCTestCase {

    static let screen = DisplayLayout(displays: [CGRect(x: 0, y: 0, width: 1440, height: 900)])

    static func hand(wristX: Double = 0.5, curls: Curls = .pointing, pinch: Double = 0.8) -> HandState {
        var h = HandState(wrist: CGPoint(x: wristX, y: 0.3), palm: 0.15, roll: 0, curls: curls, pinch: pinch)
        h.dipProgress = HandRender.dipProgress(ratio: pinch)
        return h
    }

    @discardableResult
    static func feed(_ s: inout AirGestureSession, from t0: Double, dur: Double, fps: Double = 30,
                     cursor: ((Double) -> CGPoint?)? = nil, _ state: (Double) -> HandState?) -> (end: Double, out: [AirOutput]) {
        var out: [AirOutput] = []
        var t = t0
        for _ in 0..<Int((dur * fps).rounded()) {
            t += 1 / fps
            var rng = SimRNG(1)
            let sample = state(t).map { HandRender.sample($0, time: t, sigma: 0, common: .zero, rng: &rng) }
            let f = AirHandFrame(time: t, sample: sample, confidence: sample == nil ? 0 : 0.92)
            s.step(f, systemCursor: cursor?(t)) { out.append($0) }
        }
        return (t, out)
    }

    static func engaged() -> (AirGestureSession, Double) {
        var s = AirGestureSession(layout: screen, cursor: CGPoint(x: 720, y: 450), doubleClickInterval: 0.5)
        let r = feed(&s, from: 0, dur: 0.6) { _ in hand() }
        XCTAssertTrue(s.engine.engaged)
        return (s, r.end)
    }

    func testPointingMovesCursor() {
        var (s, t) = Self.engaged()
        let start = s.engine.cursor
        let r = Self.feed(&s, from: t, dur: 0.6) { u in Self.hand(wristX: 0.5 - 0.12 * min((u - t) / 0.4, 1)) }
        XCTAssertTrue(r.out.contains { if case .move = $0 { return true }; return false })
        XCTAssertGreaterThan(s.engine.cursor.x - start.x, 100, "mão para a esquerda da imagem = cursor para a direita (espelho)")
        XCTAssertEqual(s.activity, .pointing)
    }

    func testTwoFingersUpScrollsWithCursorParked() {
        var (s, t) = Self.engaged()
        let parked = s.engine.cursor
        // 2 dedos apontados para cima, e a mão ainda escorrega um pouco: a página sobe e o cursor não sai do lugar.
        let r = Self.feed(&s, from: t, dur: 1.0) { u in Self.hand(wristX: 0.5 - 0.03 * (u - t), curls: .twoFingers) }
        let px = r.out.reduce(Int32(0)) { if case .scroll(let p) = $1 { return $0 + p }; return $0 }
        XCTAssertGreaterThan(px, 100, "rolou para cima: \(px)")
        XCTAssertFalse(r.out.contains { if case .move = $0 { return true }; return false }, "cursor parado na rolagem")
        XCTAssertEqual(s.engine.cursor, parked)
        XCTAssertEqual(s.activity, .scrolling)
        // Voltou a apontar: para de rolar na hora.
        let back = Self.feed(&s, from: r.end, dur: 0.3) { _ in Self.hand(wristX: 0.47) }
        XCTAssertFalse(back.out.contains { if case .scroll = $0 { return true }; return false })
    }

    func testScrollOffMeansNoScroll() {
        var (s, t) = Self.engaged()
        s.scrollEnabled = false
        let r = Self.feed(&s, from: t, dur: 1.0) { _ in Self.hand(curls: .twoFingers) }
        XCTAssertFalse(r.out.contains { if case .scroll = $0 { return true }; return false })
    }

    func testPinchClicksAndQuickSecondPinchIsDoubleClick() {
        var (s, t) = Self.engaged()
        var outs: [AirOutput] = []
        for _ in 0..<2 {
            let close = Self.feed(&s, from: t, dur: 0.15) { u in Self.hand(pinch: max(0.8 - (u - t) * 8, 0.08)) }
            let hold = Self.feed(&s, from: close.end, dur: 0.06) { _ in Self.hand(pinch: 0.08) }
            let open = Self.feed(&s, from: hold.end, dur: 0.2) { _ in Self.hand(pinch: 0.8) }
            outs += close.out + hold.out + open.out
            t = open.end
        }
        let downs = outs.compactMap { if case .leftDown(_, let n) = $0 { return n }; return nil }
        let ups = outs.compactMap { if case .leftUp(_, let n) = $0 { return n }; return nil }
        XCTAssertEqual(downs, [1, 2], "2ª pinça rápida no mesmo lugar = clique duplo nativo: \(outs)")
        XCTAssertEqual(ups, [1, 2])
    }

    func testPhysicalMouseMoveIsFollowed() {
        var (s, t) = Self.engaged()
        let far = CGPoint(x: 100, y: 120)
        Self.feed(&s, from: t, dur: 0.1, cursor: { _ in far }) { _ in Self.hand() }
        XCTAssertEqual(s.engine.cursor, far, "o mouse físico levou o cursor: o Air Gesture continua dali")
    }
}
