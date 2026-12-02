@testable import AirGestureKit
import XCTest
import Foundation
import CoreGraphics
import Synchronization

/// Testes pontuais do núcleo (determinísticos, sem ruído salvo onde dito). Nenhum evento sai para o sistema.
final class AirGestureEngineUnitTests: XCTestCase {

    // MARK: Utilitários

    static let screen = DisplayLayout(displays: [CGRect(x: 0, y: 0, width: 1440, height: 900)])

    /// Mão sintética sem ruído (mesmo desenho de juntas do simulador).
    static func hand(wristX: Double = 0.5, wristY: Double = 0.3, palm: Double = 0.15, curls: Curls = .pointing,
                     pinch: Double = 0.8, dip: CGVector = .zero) -> HandState {
        var h = HandState(wrist: CGPoint(x: wristX, y: wristY), palm: palm, roll: 0, curls: curls, pinch: pinch)
        h.dipVector = dip
        h.dipProgress = HandRender.dipProgress(ratio: pinch)
        return h
    }

    static func sample(_ h: HandState, at t: Double) -> HandSample {
        var rng = SimRNG(1)
        return HandRender.sample(h, time: t, sigma: 0, common: .zero, rng: &rng)
    }

    /// Alimenta o núcleo de `t0` por `dur` segundos a `fps`; `state(t)` dá a mão em cada instante.
    @discardableResult
    static func feed(_ e: inout AirGestureEngine, from t0: Double, dur: Double, fps: Double, conf: Float = 0.92,
                     _ state: (Double) -> HandState?) -> (end: Double, events: [CursorEvent]) {
        var out: [CursorEvent] = []
        let n = Int((dur * fps).rounded())
        var t = t0
        for _ in 0..<n {
            t += 1 / fps
            let s = state(t).map { sample($0, at: t) }
            e.step(AirHandFrame(time: t, sample: s, confidence: s == nil ? 0 : conf)) { out.append($0) }
        }
        return (t, out)
    }

    static func engaged(fps: Double, config: AirGestureConfig = .camera30) -> (AirGestureEngine, Double) {
        var e = AirGestureEngine(config: config, layout: screen, cursor: CGPoint(x: 720, y: 450))
        let r = feed(&e, from: 0, dur: 0.5, fps: fps) { _ in hand() }
        XCTAssertTrue(e.engaged)
        return (e, r.end)
    }

    // MARK: FPS

    /// O mesmo movimento físico da mão (0,9 palma em 0,5 s, jerk mínimo) leva o cursor à mesma distância a 30, 60 e
    /// 120 fps (dt real em tudo: filtro, curva balística, janelas).
    func testSameMotionSameCursorAt30_60_120fps() {
        var travel: [Double: CGFloat] = [:]
        for fps in [30.0, 60, 120] {
            var (e, t0) = Self.engaged(fps: fps)
            let start = e.cursor
            let D = 0.9, T = 0.5
            let r = Self.feed(&e, from: t0, dur: T, fps: fps) { t in
                let tau = min(max((t - t0) / T, 0), 1)
                let s = 10 * pow(tau, 3) - 15 * pow(tau, 4) + 6 * pow(tau, 5)
                return Self.hand(wristX: 0.5 - D * 0.15 * s)
            }
            Self.feed(&e, from: r.end, dur: 0.6, fps: fps) { _ in Self.hand(wristX: 0.5 - D * 0.15) }
            travel[fps] = e.cursor.x - start.x
        }
        let v = travel.values.map { Double($0) }
        XCTAssertGreaterThan(v.min()!, 200, "o cursor tem que andar de verdade: \(travel)")
        XCTAssertLessThan((v.max()! - v.min()!) / v.max()!, 0.04, "mesmo gesto, mesma distância (±4%): \(travel)")
    }

    // MARK: Coordenadas

    func testVisionToQuartzCornersAndMirror() {
        let r = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        // Vision (1,1) = canto de cima à DIREITA da imagem = canto de cima à ESQUERDA da tela (espelho).
        XCTAssertEqual(DisplayLayout.quartzPoint(fromVision: CGPoint(x: 1, y: 1), in: r), CGPoint(x: 1440, y: -200))
        XCTAssertEqual(DisplayLayout.quartzPoint(fromVision: CGPoint(x: 0, y: 0), in: r), CGPoint(x: 3359, y: 879))
        XCTAssertEqual(DisplayLayout.quartzPoint(fromVision: CGPoint(x: 0, y: 0), in: r, mirrored: false), CGPoint(x: 1440, y: 879))
        // Fora de 0…1 (mão saindo da imagem) encosta na borda, não sai da tela.
        XCTAssertEqual(DisplayLayout.quartzPoint(fromVision: CGPoint(x: -0.2, y: 1.3), in: r), CGPoint(x: 3359, y: -200))
        XCTAssertEqual(DisplayLayout.quartzPoint(fromCocoa: CGPoint(x: 10, y: 900), primaryHeight: 900), CGPoint(x: 10, y: 0))
    }

    func testClampAcrossDisplays() {
        let l = DisplayLayout(displays: [CGRect(x: 0, y: 0, width: 1440, height: 900),
                                         CGRect(x: 1440, y: -200, width: 1920, height: 1080)])
        XCTAssertTrue(l.contains(CGPoint(x: 1440, y: -150)))          // segunda tela
        XCTAssertFalse(l.contains(CGPoint(x: 1439.5, y: 899.5)))       // além do último pixel da principal
        XCTAssertEqual(l.clamp(CGPoint(x: 5000, y: 100)), CGPoint(x: 3359, y: 100))
        XCTAssertEqual(l.clamp(CGPoint(x: 100, y: 950)), CGPoint(x: 100, y: 899))
        XCTAssertEqual(l.clamp(CGPoint(x: 1500, y: -300)), CGPoint(x: 1500, y: -200))   // vão acima: tela mais perto
        XCTAssertEqual(l.clamp(CGPoint(x: 700, y: -50)), CGPoint(x: 700, y: 0))
        XCTAssertEqual(l.display(containing: CGPoint(x: 2000, y: 500)), CGRect(x: 1440, y: -200, width: 1920, height: 1080))
    }

    func testCursorWalksOntoSecondDisplayAndStopsAtOuterEdge() {
        let l = DisplayLayout(displays: [CGRect(x: 0, y: 0, width: 1440, height: 900),
                                         CGRect(x: 1440, y: 0, width: 1920, height: 1080)])
        var e = AirGestureEngine(config: .camera30, layout: l, cursor: CGPoint(x: 1400, y: 450))
        var t = Self.feed(&e, from: 0, dur: 0.5, fps: 60) { _ in Self.hand() }.end
        // Empurra para a direita (palma inteira várias vezes).
        var x = 0.5
        for _ in 0..<12 {
            let r = Self.feed(&e, from: t, dur: 0.3, fps: 60) { tt in Self.hand(wristX: x - 0.3 * (tt - t)) }
            t = r.end; x -= 0.09
        }
        XCTAssertTrue(l.contains(e.cursor))
        XCTAssertEqual(e.cursor.x, 3359, accuracy: 0.001, "encosta no último pixel da tela da direita")
    }

    // MARK: Relógio

    func testStaleAndOutOfOrderFramesAreIgnored() {
        var (e, t) = Self.engaged(fps: 60)
        let before = e.cursor
        var ev: [CursorEvent] = []
        e.step(AirHandFrame(time: t, sample: Self.sample(Self.hand(wristX: 0.2), at: t), confidence: 0.95)) { ev.append($0) }
        e.step(AirHandFrame(time: t - 0.02, sample: Self.sample(Self.hand(wristX: 0.2), at: t), confidence: 0.95)) { ev.append($0) }
        XCTAssertEqual(e.staleFrames, 2)
        XCTAssertTrue(ev.isEmpty)
        XCTAssertEqual(e.cursor, before)
        t += 1.0 / 60
        e.step(AirHandFrame(time: t, sample: Self.sample(Self.hand(), at: t), confidence: 0.95)) { ev.append($0) }
        XCTAssertEqual(e.staleFrames, 2)
    }

    // MARK: Presença (anti "toque de Midas")

    func testMidasGateNeedsConfidenceTimeAndROI() {
        var e = AirGestureEngine(config: .camera30, layout: Self.screen, cursor: CGPoint(x: 720, y: 450))
        // Confiança 0,70 por 1 s: não assume.
        var t = Self.feed(&e, from: 0, dur: 1.0, fps: 60, conf: 0.70) { _ in Self.hand() }.end
        XCTAssertFalse(e.engaged)
        // 0,95 por 100 ms: ainda não.
        t = Self.feed(&e, from: t, dur: 0.10, fps: 60, conf: 0.95) { _ in Self.hand() }.end
        XCTAssertFalse(e.engaged)
        // 120 ms contados do primeiro quadro qualificado: assume.
        Self.feed(&e, from: t, dur: 0.06, fps: 60, conf: 0.95) { _ in Self.hand() }
        XCTAssertTrue(e.engaged)

        // Fora da região útil (palma na beirada da imagem): nunca assume, mesmo com confiança alta.
        var f = AirGestureEngine(config: .camera30, layout: Self.screen, cursor: CGPoint(x: 720, y: 450))
        let r = Self.feed(&f, from: 0, dur: 1.0, fps: 60, conf: 0.97) { _ in Self.hand(wristX: 0.99) }
        XCTAssertFalse(f.engaged)
        XCTAssertTrue(r.events.isEmpty)
    }

    func testShortOcclusionKeepsStateLongAbsenceRegates() {
        var (e, t) = Self.engaged(fps: 60)
        // 4 quadros sem mão: continua assumido.
        t = Self.feed(&e, from: t, dur: 4.0 / 60, fps: 60) { _ in nil }.end
        XCTAssertTrue(e.engaged)
        // 0,6 s sem mão: solta e exige o portão de novo.
        t = Self.feed(&e, from: t, dur: 0.6, fps: 60) { _ in nil }.end
        XCTAssertFalse(e.engaged)
        let back = Self.feed(&e, from: t, dur: 0.10, fps: 60) { _ in Self.hand(wristX: 0.3) }
        XCTAssertFalse(e.engaged)
        XCTAssertTrue(back.events.isEmpty, "nada de cursor antes de 120 ms estáveis")
    }

    // MARK: Pinça

    /// Mergulho de 14 px do indexMCP enquanto o polegar fecha: o clique cai onde o cursor estava (< 1,5 px) e a soltura
    /// não mexe nada.
    func testPrePinchDipIsSuppressedAndClickLandsOnAim() {
        for fps in [30.0, 120] {
            var (e, t) = Self.engaged(fps: fps)
            t = Self.feed(&e, from: t, dur: 0.4, fps: fps) { _ in Self.hand() }.end
            let aim = e.cursor
            let cfg = e.config
            // 14 px para baixo na tela = y do Vision diminuindo.
            let dip = CGVector(dx: 0, dy: -14 / cfg.gainPxPerPalm * 0.15)
            let t0 = t
            var ev = Self.feed(&e, from: t, dur: 0.18, fps: fps) { tt in
                let k = min(1, (tt - t0) / 0.15)
                return Self.hand(pinch: 0.8 + (0.06 - 0.8) * k, dip: dip)
            }
            t = ev.end
            var all = ev.events
            ev = Self.feed(&e, from: t, dur: 0.15, fps: fps) { _ in Self.hand(pinch: 0.06, dip: dip) }
            t = ev.end; all += ev.events
            let t1 = t
            ev = Self.feed(&e, from: t, dur: 0.3, fps: fps) { tt in
                let k = min(1, (tt - t1) / 0.12)
                return Self.hand(pinch: 0.06 + (0.8 - 0.06) * k, dip: dip)
            }
            all += ev.events
            let downs = all.compactMap { if case .leftDown(let p) = $0 { p } else { nil } }
            let ups = all.compactMap { if case .leftUp(let p) = $0 { p } else { nil } }
            XCTAssertEqual(downs.count, 1, "\(fps) fps"); XCTAssertEqual(ups.count, 1, "\(fps) fps")
            guard let d = downs.first, let u = ups.first else { continue }
            XCTAssertLessThan(hypot(d.x - aim.x, d.y - aim.y), 1.5, "\(fps) fps: clique no alvo")
            XCTAssertEqual(u, d, "\(fps) fps: soltura sem pulo")
            XCTAssertFalse(all.contains { if case .leftDragged = $0 { true } else { false } }, "\(fps) fps: não virou arrasto")
        }
    }

    func testDragNeedsLockedPinchAndRealTravel() {
        var (e, t) = Self.engaged(fps: 60)
        t = Self.feed(&e, from: t, dur: 0.3, fps: 60) { _ in Self.hand() }.end
        let t0 = t
        t = Self.feed(&e, from: t, dur: 0.25, fps: 60) { tt in Self.hand(pinch: 0.8 - 0.74 * min(1, (tt - t0) / 0.12)) }.end
        XCTAssertEqual(e.phase, .pressed)
        // Mão anda 0,4 palma com a pinça travada: vira arrasto.
        let t1 = t
        let r = Self.feed(&e, from: t, dur: 0.4, fps: 60) { tt in Self.hand(wristX: 0.5 - 0.06 * min(1, (tt - t1) / 0.3), pinch: 0.06) }
        XCTAssertEqual(e.phase, .dragging)
        XCTAssertTrue(r.events.contains { if case .leftDragged = $0 { true } else { false } })
    }

    // MARK: Gestos compostos

    /// Mão aberta → punho → empurrão para a direita (< 450 ms) dispara UMA vez; dedo apontado, para a esquerda e
    /// reversão no meio não disparam.
    func testCompoundIntendedFiresOnceAndLookalikesDoNot() {
        func run(_ curlsDuringThrow: Curls, _ path: @escaping (Double) -> Double) -> Int {
            var (e, t) = Self.engaged(fps: 60)
            t = Self.feed(&e, from: t, dur: 0.35, fps: 60) { _ in Self.hand(curls: .open, pinch: 0.9) }.end
            let t0 = t
            t = Self.feed(&e, from: t, dur: 0.12, fps: 60) { tt in
                Self.hand(curls: Curls.lerp(.open, curlsDuringThrow, min(1, (tt - t0) / 0.1)), pinch: 0.45)
            }.end
            let t1 = t
            let r = Self.feed(&e, from: t, dur: 0.6, fps: 60) { tt in
                Self.hand(wristX: 0.5 - 0.15 * path(tt - t1), curls: curlsDuringThrow, pinch: 0.45)
            }
            return r.events.filter { if case .compound = $0 { true } else { false } }.count
        }
        func minJerk(_ d: Double, _ T: Double) -> (Double) -> Double {
            { t in let x = min(max(t / T, 0), 1); return d * (10 * pow(x, 3) - 15 * pow(x, 4) + 6 * pow(x, 5)) }
        }
        XCTAssertEqual(run(.fist, minJerk(1.5, 0.2)), 1, "gesto pretendido")
        XCTAssertEqual(run(.pointing, minJerk(1.5, 0.2)), 0, "dedo apontado não é punho")
        XCTAssertEqual(run(.fist, minJerk(-1.5, 0.2)), 0, "para a esquerda")
        XCTAssertEqual(run(.fist, { t in t < 0.12 ? minJerk(0.35, 0.12)(t) : 0.35 - minJerk(0.6, 0.2)(t - 0.12) }), 0, "reversão cancela")
        XCTAssertEqual(run(.fist, minJerk(0.7, 0.9)), 0, "lento demais")
    }

    // MARK: Uso pelo rastreador do app (deslocamento por quadro + follow)

    /// O app move o cursor por fora (toque no ar, volta da pinça) e só aplica o deslocamento de cada quadro: depois de
    /// `follow` o núcleo continua dali sem pulo, a mão parada não mexe nada e o mergulho continua amortecido.
    func testFollowThenDeltaHasNoJumpAndKeepsDipDamping() {
        var (e, t) = Self.engaged(fps: 60)
        t = Self.feed(&e, from: t, dur: 0.4, fps: 60) { _ in Self.hand() }.end
        var app = CGPoint(x: 300, y: 200)
        var maxStill: CGFloat = 0
        for _ in 0..<30 {
            t += 1.0 / 60
            e.follow(app)
            let before = e.cursor
            e.step(AirHandFrame(time: t, sample: Self.sample(Self.hand(), at: t), confidence: 0.92)) { _ in }
            let d = CGVector(dx: e.cursor.x - before.x, dy: e.cursor.y - before.y)
            maxStill = max(maxStill, hypot(d.dx, d.dy))
            app.x += d.dx; app.y += d.dy
        }
        XCTAssertLessThan(maxStill, 0.01, "mão parada depois do follow: cursor parado")
        XCTAssertEqual(e.cursor, app)
        // Mergulho de 14 px com o polegar chegando (sem fechar a pinça): o app anda no máximo ~15%.
        let dip = CGVector(dx: 0, dy: -14 / e.config.gainPxPerPalm * 0.15)
        let start = app, t0 = t
        for _ in 0..<12 {
            t += 1.0 / 60
            let k = min(1, (t - t0) / 0.15)
            e.follow(app)
            let before = e.cursor
            e.step(AirHandFrame(time: t, sample: Self.sample(Self.hand(pinch: 0.8 + (0.28 - 0.8) * k, dip: CGVector(dx: dip.dx * k, dy: dip.dy * k)), at: t), confidence: 0.92)) { _ in }
            app.x += e.cursor.x - before.x; app.y += e.cursor.y - before.y
        }
        XCTAssertLessThan(hypot(app.x - start.x, app.y - start.y), 3.0, "mergulho pré-pinça amortecido também pelo caminho do app")
    }

    // MARK: Concorrência

    final class RecordingSink: CursorEventSink {
        let events = Mutex<[CursorEvent]>([])
        func send(_ event: CursorEvent) { events.withLock { $0.append(event) } }
    }

    /// Fonte sintética que entrega os quadros de uma fila global (como a câmera faz), com ruído e fps variável.
    final class SyntheticSource: HandPoseSource {
        let frames: [AirHandFrame]
        let done: XCTestExpectation
        init(frames: [AirHandFrame], done: XCTestExpectation) { self.frames = frames; self.done = done }
        func start(_ deliver: @escaping @Sendable (AirHandFrame) -> Void) {
            let frames = self.frames, done = self.done
            DispatchQueue.global(qos: .userInitiated).async {
                for f in frames { deliver(f) }
                done.fulfill()
            }
        }
        func stop() {}
    }

    /// 8 motores em paralelo, cada um com a fonte numa fila global e o núcleo na fila própria: tudo termina antes do
    /// prazo (sem impasse), os eventos chegam em ordem e o estado lido de fora é coerente.
    func testDriverSourceEngineSinkUnderConcurrencyWithDeadline() {
        var drivers: [(AirGestureDriver, RecordingSink)] = []
        var exps: [XCTestExpectation] = []
        for k in 0..<8 {
            var rng = SimRNG(UInt64(k + 1))
            var frames: [AirHandFrame] = []
            var t = 0.0
            for i in 0..<1500 {
                t += [1.0 / 30, 1.0 / 60, 1.0 / 120][(i / 200) % 3]
                let h = Self.hand(wristX: 0.5 + 0.1 * sin(t * 1.3), wristY: 0.3 + 0.05 * cos(t), pinch: i % 300 < 40 ? 0.06 : 0.8)
                let s = HandRender.sample(h, time: t, sigma: 0.002, common: .zero, rng: &rng)
                frames.append(AirHandFrame(time: t, sample: i % 97 == 0 ? nil : s, confidence: 0.9))
            }
            let exp = expectation(description: "fonte \(k)")
            let sink = RecordingSink()
            let d = AirGestureDriver(engine: AirGestureEngine(config: .camera30, layout: Self.screen, cursor: CGPoint(x: 720, y: 450)),
                                     source: SyntheticSource(frames: frames, done: exp), sink: sink, label: "teste.\(k)")
            drivers.append((d, sink)); exps.append(exp)
        }
        let all = drivers
        DispatchQueue.concurrentPerform(iterations: all.count) { i in all[i].0.start() }
        // Leitura concorrente do estado enquanto processa.
        DispatchQueue.concurrentPerform(iterations: 200) { i in _ = all[i % all.count].0.snapshot.cursor }
        wait(for: exps, timeout: 10)
        for (d, sink) in all {
            d.drain()
            let ev = sink.events.withLock { $0 }
            XCTAssertFalse(ev.isEmpty)
            // Toda descida tem subida depois, nunca duas descidas seguidas.
            var down = false
            for e in ev {
                if case .leftDown = e { XCTAssertFalse(down); down = true }
                if case .leftUp = e { XCTAssertTrue(down); down = false }
            }
            XCTAssertTrue(Self.screen.contains(d.snapshot.cursor))
        }
    }

    // MARK: Determinismo

    /// Mesma semente = mesma sessão, em paralelo ou em série (a bateria de 50 mil é reprodutível).
    func testStressRunIsDeterministic() {
        let cfg = AirGestureConfig.camera30
        var seq = Metrics()
        for i in 0..<300 {
            let s = SimSession(profile: .biomech, seed: UInt64(Profile.biomech.rawValue) << 32 | UInt64(i), config: cfg)
            s.runScript(); seq.merge(s.m)
        }
        let par = AirGesturesStressTests.run(profile: .biomech, sessions: 300, config: cfg)
        XCTAssertEqual(seq.frames, par.frames)
        XCTAssertEqual(seq.compoundHit, par.compoundHit)
        XCTAssertEqual(seq.clickDrift.sorted(), par.clickDrift.sorted())
        XCTAssertEqual(seq.jitterSumSq, par.jitterSumSq, accuracy: 1e-6)
    }
}
