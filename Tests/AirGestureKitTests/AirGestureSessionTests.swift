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
    /// `side`: o `HandRender` desenha o polegar à ESQUERDA da imagem (sem espelho) = mão esquerda com a palma para a
    /// câmera (−1). A mesma figura dita direita (+1) = costas da mão para a câmera (palma virada).
    static func feed(_ s: inout AirGestureSession, from t0: Double, dur: Double, fps: Double = 30, side: Int = -1,
                     cursor: ((Double) -> CGPoint?)? = nil, _ state: (Double) -> HandState?) -> (end: Double, out: [AirOutput]) {
        var out: [AirOutput] = []
        var t = t0
        for _ in 0..<Int((dur * fps).rounded()) {
            t += 1 / fps
            var rng = SimRNG(1)
            let sample = state(t).map { h -> HandSample in
                var x = HandRender.sample(h, time: t, sigma: 0, common: .zero, rng: &rng); x.side = side; return x
            }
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

    /// Aba do Chrome puxada para fora (03/12/2026): a mão some ~0,4 s no puxão e a pinça continua apertada; mais de
    /// 0,5 s sem mão solta o botão.
    func testPinchSurvivesBriefHandLoss() {
        func run(gap: Double) -> [AirOutput] {
            var (s, t) = Self.engaged()
            let close = Self.feed(&s, from: t, dur: 0.15) { u in Self.hand(pinch: max(0.8 - (u - t) * 8, 0.08)) }
            let hold = Self.feed(&s, from: close.end, dur: 0.1) { _ in Self.hand(pinch: 0.08) }
            let lost = Self.feed(&s, from: hold.end, dur: gap) { _ in nil }
            return close.out + hold.out + lost.out
        }
        func ups(_ o: [AirOutput]) -> Int { o.filter { if case .leftUp = $0 { return true }; return false }.count }
        let short = run(gap: 0.4)
        XCTAssertTrue(short.contains { if case .leftDown = $0 { return true }; return false }, "a pinça apertou: \(short)")
        XCTAssertEqual(ups(short), 0, "0,4 s sem mão: o botão continua apertado")
        XCTAssertEqual(ups(run(gap: 0.9)), 1, "0,9 s sem mão: solta")
    }

    /// Palma virada (03/12/2026): costas da mão para a câmera = a mão não mexe o cursor; palma para a câmera = mexe.
    func testBackOfHandDoesNotMoveCursor() {
        func travel(side: Int, gate: Bool = true) -> CGFloat {
            var s = AirGestureSession(layout: Self.screen, cursor: CGPoint(x: 720, y: 450), doubleClickInterval: 0.5)
            s.palmGate = gate
            let r = Self.feed(&s, from: 0, dur: 0.6, side: side) { _ in Self.hand() }
            let start = s.engine.cursor
            _ = Self.feed(&s, from: r.end, dur: 0.6, side: side) { u in Self.hand(wristX: 0.5 - 0.12 * min((u - r.end) / 0.4, 1)) }
            return s.engine.cursor.x - start.x
        }
        XCTAssertGreaterThan(travel(side: -1), 100, "palma para a câmera: o cursor anda")
        XCTAssertEqual(travel(side: 1), 0, "costas da mão para a câmera: nada acontece")
        XCTAssertGreaterThan(travel(side: 1, gate: false), 100, "portão desligado: anda")
    }

    func testDockSnapHoldsIconAndStepsOneByOne() {
        var (s, t) = Self.engaged()
        // Dock vertical à direita: 6 ícones de 100 pt. Cursor em cima do 3º.
        s.setDock((0..<6).map { CGRect(x: 1340, y: 150 + CGFloat($0) * 100, width: 96, height: 96) }, vertical: true)
        s.engine.follow(CGPoint(x: 1388, y: 380))
        // Mão chega devagar (uns pontos) e para.
        let still = Self.feed(&s, from: t, dur: 0.5) { u in Self.hand(wristX: 0.5 - 0.004 * min((u - t) / 0.2, 1)) }
        let last = still.out.compactMap { if case .move(let p) = $0 { return p }; return nil }.last
        if let last { XCTAssertEqual(last.y, 398, accuracy: 12, "dedo parado: preso no centro do ícone") }
        XCTAssertEqual(s.dockSnap.index, 2)
        t = still.end
        // Mão anda na vertical: passa para o ícone vizinho (um de cada vez).
        _ = Self.feed(&s, from: t, dur: 0.4) { u in
            var h = Self.hand(); h.wrist.y += 0.06 * min((u - t) / 0.4, 1); return h
        }
        XCTAssertNotNil(s.dockSnap.index)
        XCTAssertNotEqual(s.dockSnap.index, 2, "mexer na vertical passa para outro ícone")
    }

    func testGridSnapMovesSquareBySquare() {
        var g = TargetGridSnap()
        g.items = (0..<6).map { CGRect(x: 340 + CGFloat($0 % 3) * 515, y: 360 + CGFloat($0 / 3) * 425, width: 490, height: 280) }
        XCTAssertEqual(g.update(proposed: CGPoint(x: 500, y: 400), move: .zero), CGPoint(x: 585, y: 500))
        _ = g.update(proposed: .zero, move: CGVector(dx: 530, dy: 0))
        XCTAssertEqual(g.index, 1, "direita = vídeo do lado")
        _ = g.update(proposed: .zero, move: CGVector(dx: 0, dy: 440))
        XCTAssertEqual(g.index, 4, "baixo = vídeo de baixo")
    }

    func testPresenceGateSleepsAndWakes() {
        var p = PresenceGate(now: 0)
        XCTAssertEqual(p.observe(person: false, at: 31), .absent)
        XCTAssertFalse(p.tracksHands)
        XCTAssertNil(p.observe(person: true, at: 32), "uma leitura só não acorda")
        XCTAssertEqual(p.observe(person: true, at: 33), .present)
        XCTAssertEqual(p.screen(asleep: true, at: 40), .deep)
    }

    func testScrollBoostOnlyWithHandMovingTheSameWay() {
        var b = ScrollHandBoost()
        var t = 0.0, y: CGFloat = 5, px: Int32 = 0
        for _ in 0..<15 { t += 1.0 / 30; px = b.apply(px: -10, handY: y, at: t) }
        XCTAssertEqual(px, -10, "parada = leitura")
        for _ in 0..<15 { t += 1.0 / 30; y -= 1.5 / 30; px = b.apply(px: -10, handY: y, at: t) }
        XCTAssertLessThanOrEqual(px, -30, "descendo a mão = mais rápido")
    }

    func testPhysicalMouseMoveIsFollowed() {
        var (s, t) = Self.engaged()
        let far = CGPoint(x: 100, y: 120)
        Self.feed(&s, from: t, dur: 0.1, cursor: { _ in far }) { _ in Self.hand() }
        XCTAssertEqual(s.engine.cursor, far, "o mouse físico levou o cursor: o Air Gesture continua dali")
    }

    // MARK: Freio perto de alvos (B114 do N.O.A.H.)

    func testTargetBrakeModel() {
        var b = TargetBrake()
        let ok = CGRect(x: 500, y: 400, width: 80, height: 24)
        XCTAssertEqual(b.factor(at: CGPoint(x: 540, y: 412), speed: 100, t: 0), 1, "sem alvo achado, não freia")
        b.found(frame: ok, inDialog: false, at: 0)
        let inside = b.factor(at: CGPoint(x: 540, y: 412), speed: 100, t: 0.1)
        let edge = b.factor(at: CGPoint(x: 600, y: 412), speed: 100, t: 0.1)
        XCTAssertEqual(inside, b.inside, accuracy: 0.001, "em cima do botão")
        XCTAssertTrue(edge > inside && edge < 1, "chegando perto já freia um pouco: \(edge)")
        XCTAssertEqual(b.factor(at: CGPoint(x: 700, y: 412), speed: 100, t: 0.1), 1, "longe, velocidade normal")
        XCTAssertEqual(b.factor(at: CGPoint(x: 540, y: 412), speed: 2500, t: 0.1), 1, "mão rápida atravessando não freia")
        XCTAssertEqual(b.factor(at: CGPoint(x: 540, y: 412), speed: 100, t: 3), 1, "alvo velho esquecido")
        b.found(frame: nil, inDialog: true, at: 5)
        XCTAssertEqual(b.factor(at: CGPoint(x: 10, y: 10), speed: 100, t: 5.1), b.dialog, accuracy: 0.001, "caixa de diálogo")
        XCTAssertEqual(b.factor(at: CGPoint(x: 10, y: 10), speed: 100, t: 6), 1, "saiu da caixa de diálogo")
        var w = TargetBrake()
        for p in [CGPoint(x: 20, y: 12), CGPoint(x: 40, y: 12), CGPoint(x: 60, y: 12)] {
            w.found(frame: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14), inDialog: false, at: 0)
        }
        XCTAssertEqual(w.targets.count, 3)
        XCTAssertLessThan(w.factor(at: CGPoint(x: 40, y: 12), speed: 100, t: 0), 0.5, "botões da janela")
        XCTAssertTrue(VirtualMouseConfig().targetBrake, "ligado por padrão")
    }

    /// O mesmo movimento lento da mão anda menos em cima de um botão; o núcleo segue o ponto freado (sem pulo depois).
    func testSessionBrakesOverButton() {
        func travel(brakeOn: Bool) -> (CGFloat, [AirOutput]) {
            var (s, t) = Self.engaged()
            s.brakeEnabled = brakeOn
            let c = s.engine.cursor
            s.brake.found(frame: CGRect(x: c.x - 200, y: c.y - 40, width: 400, height: 80), inDialog: false, at: t)
            let start = s.engine.cursor
            let r = Self.feed(&s, from: t, dur: 0.5) { u in Self.hand(wristX: 0.5 - 0.02 * min((u - t) / 0.4, 1)) }
            return (s.engine.cursor.x - start.x, r.out)
        }
        let (free, _) = travel(brakeOn: false)
        let (slow, out) = travel(brakeOn: true)
        XCTAssertGreaterThan(free, 5, "sem freio o cursor anda: \(free)")
        XCTAssertLessThan(slow, free * 0.6, "com freio anda menos: \(slow) × \(free)")
        XCTAssertGreaterThan(slow, 0, "freado, mas não parado")
        // Os pontos postados são os do núcleo (sem pulo entre o freado e o do núcleo).
        if case .move(let last)? = out.last(where: { if case .move = $0 { return true }; return false }) {
            XCTAssertEqual(last.x - (CGFloat(720)), slow, accuracy: 1.5)
        }
    }
}
