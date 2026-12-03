import CoreGraphics
import Foundation

// MARK: - Simulador de mãos 3D + treino (02/12/2026, pedido dela: "as simulações têm que fazer parte do código de
// Machine Learning para ele aprender e melhorar com o uso")
//
// Faz parte do APP (não só dos testes): o `NodeLearner` usa este simulador para se RETREINAR no Mac dela — mistura
// mãos simuladas (pessoas variadas fazendo gestos E a vida normal: digitando, xícara, água, celular, isqueiro, fumo,
// cabelo, descanso) com os exemplos reais que os gestos dela confirmaram, e treina de novo os classificadores dos
// dedos e a rede "é gesto". `Tests/GestureNodeTrain.swift` usa o mesmo código para gerar a base de fábrica
// (100 mil simulações) e medir o acerto em pessoas novas.
//
// Cada pessoa sintética: dedos 12% maiores/menores, palma larga/estreita, base do polegar própria, jeito de dobrar
// (punho apertado/frouxo, dedos retos/relaxados), tremor, erros e quadros perdidos do Vision, mão esquerda às vezes.
// Cada mão é montada em 3D (falanges com ângulos de dobra), girada e projetada na imagem (5–24% do quadro).

struct SimRNG2 {
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 6364136223846793005 &+ 1442695040888963407; if s == 0 { s = 1 } }
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    mutating func u() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func u(_ a: Double, _ b: Double) -> Double { a + (b - a) * u() }
    mutating func n() -> Double { let a = max(u(), 1e-12), b = u(); return sqrt(-2 * log(a)) * cos(2 * .pi * b) }
    mutating func chance(_ p: Double) -> Bool { u() < p }
    mutating func pick<T>(_ xs: [T]) -> T { xs[min(Int(u() * Double(xs.count)), xs.count - 1)] }
}

struct V3 { var x, y, z: Double
    static func + (a: V3, b: V3) -> V3 { V3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func * (a: V3, k: Double) -> V3 { V3(x: a.x * k, y: a.y * k, z: a.z * k) }
}

let handSimDeg = Double.pi / 180

struct NodePerson {
    var fingerScale: Double, palmWidth: Double, lengthJitter: [Double]
    var noise: Double, errorRate: Double, dropRate: Double
    var tightFist: Double      // 0 = punho frouxo, 1 = apertado
    var straightness: Double   // 0 = dedos esticados relaxados, 1 = bem retos
    var spread: Double
    var mirrored: Bool
    var tiltStyle: (roll: Double, pitch: Double, yaw: Double)
    var thumbBase: (x: Double, y: Double)

    init(_ r: inout SimRNG2) {
        fingerScale = r.u(0.88, 1.12); palmWidth = r.u(0.88, 1.14)
        lengthJitter = (0..<5).map { _ in r.u(0.94, 1.06) }
        noise = r.u(0.008, 0.045); errorRate = r.u(0, 0.06); dropRate = r.u(0, 0.02)
        tightFist = r.u(0, 1); straightness = r.u(0, 1); spread = r.u(0.5, 1.5)
        mirrored = r.chance(0.3)
        tiltStyle = (r.u(-35, 35) * handSimDeg, r.u(-30, 30) * handSimDeg, r.u(-35, 35) * handSimDeg)
        thumbBase = (r.u(-0.08, 0.08), r.u(-0.1, 0.08))
    }
}

enum FState { case ext, curled, half }
enum TState { case out, tucked, half, pinch }

struct SimHand { var points: [HandJoint: CGPoint]; var labels: [Finger: Bool]; var truthPose: HandPose? }

/// Geometria pura: dobras de cada dedo (graus, 4×3), polegar (ângulo no plano, saída da palma, dobras), giro e lugar.
struct HandShape {
    var flex: [[Double]]
    var abdFactor: [Double] = [1, 1, 1, 1]
    var thumb: (theta: Double, psi: Double, bends: [Double])
    var pinch = false
    var orient: (roll: Double, pitch: Double, yaw: Double)
    var scale: Double
    var center: CGPoint
}

func assembleSimHand(_ p: NodePerson, _ h: HandShape, _ r: inout SimRNG2) -> [HandJoint: CGPoint] {
    var pts3: [HandJoint: V3] = [.wrist: V3(x: 0, y: 0, z: 0)]
    let mcpX: [Double] = [-0.30, -0.10, 0.10, 0.28].map { $0 * p.palmWidth }
    let mcpY: [Double] = [0.95, 1.0, 0.96, 0.88]
    let segs: [[Double]] = [[0.46, 0.27, 0.19], [0.52, 0.31, 0.21], [0.48, 0.29, 0.20], [0.37, 0.22, 0.18]]
    let abd: [Double] = [-9, -2, 6, 14]
    let joints: [[HandJoint]] = [[.indexMCP, .indexPIP, .indexDIP, .indexTip], [.middleMCP, .middlePIP, .middleDIP, .middleTip],
                                 [.ringMCP, .ringPIP, .ringDIP, .ringTip], [.littleMCP, .littlePIP, .littleDIP, .littleTip]]
    for k in 0..<4 {
        let base = V3(x: mcpX[k], y: mcpY[k], z: 0)
        pts3[joints[k][0]] = base
        let a = (abd[k] * p.spread + r.n() * 3) * handSimDeg * h.abdFactor[k]
        var phi = 0.0, pos = base
        for j in 0..<3 {
            phi += h.flex[k][j] * handSimDeg
            let len = segs[k][j] * p.fingerScale * p.lengthJitter[k + 1]
            pos = pos + V3(x: sin(a) * cos(phi), y: cos(a) * cos(phi), z: sin(phi)) * len
            pts3[joints[k][j + 1]] = pos
        }
    }
    let cmc = V3(x: -0.30 * p.palmWidth + p.thumbBase.x, y: 0.22 + p.thumbBase.y, z: 0.02)
    pts3[.thumbCMC] = cmc
    let tl = [0.42, 0.32, 0.26].map { $0 * p.fingerScale * p.lengthJitter[0] }
    var th = h.thumb.theta * handSimDeg, pos = cmc
    let tj: [HandJoint] = [.thumbMP, .thumbIP, .thumbTip]
    for j in 0..<3 {
        th -= h.thumb.bends[j] * handSimDeg
        let ps = h.thumb.psi * handSimDeg + Double(j) * h.thumb.bends[j] * handSimDeg * 0.4
        pos = pos + V3(x: -sin(th) * cos(ps), y: cos(th) * cos(ps), z: sin(ps)) * tl[j]
        pts3[tj[j]] = pos
    }
    if h.pinch, let it = pts3[.indexTip], let mp = pts3[.thumbMP] {
        let tip = it + V3(x: r.n() * 0.03, y: r.n() * 0.03, z: r.n() * 0.03)
        pts3[.thumbTip] = tip
        pts3[.thumbIP] = V3(x: (mp.x + tip.x) / 2 - 0.05, y: (mp.y + tip.y) / 2, z: (mp.z + tip.z) / 2 + 0.05)
    }
    let (roll, pitch, yaw) = h.orient
    func rot(_ v: V3) -> V3 {
        var a = V3(x: v.x * cos(yaw) + v.z * sin(yaw), y: v.y, z: -v.x * sin(yaw) + v.z * cos(yaw))
        a = V3(x: a.x, y: a.y * cos(pitch) - a.z * sin(pitch), z: a.y * sin(pitch) + a.z * cos(pitch))
        return V3(x: a.x * cos(roll) - a.y * sin(roll), y: a.x * sin(roll) + a.y * cos(roll), z: a.z)
    }
    var pts: [HandJoint: CGPoint] = [:]
    for (j, v) in pts3 {
        if r.chance(p.dropRate) { continue }
        var q = rot(v)
        if p.mirrored { q.x = -q.x }
        var x = q.x * h.scale + r.n() * p.noise * h.scale, y = q.y * h.scale + r.n() * p.noise * h.scale
        if r.chance(p.errorRate) { x += r.n() * 0.15 * h.scale; y += r.n() * 0.15 * h.scale }
        pts[j] = CGPoint(x: Double(h.center.x) + x, y: Double(h.center.y) + y)
    }
    return pts
}

/// Mão FAZENDO GESTO (pose do Air Gesture), com o jeito da pessoa.
func buildHand(_ p: NodePerson, fingers fs: [FState], thumb ts: TState, _ r: inout SimRNG2,
               scale fixedScale: Double? = nil, center fixedCenter: CGPoint? = nil) -> SimHand {
    var labels: [Finger: Bool] = [:]
    var flex: [[Double]] = [], abdF: [Double] = []
    for k in 0..<4 {
        switch fs[k] {
        case .ext:
            let loose = 1 - p.straightness
            flex.append([r.u(-12, 10 + 22 * loose), r.u(0, 8 + 25 * loose), r.u(0, 6 + 15 * loose)])
            labels[Finger(rawValue: k + 1)!] = true; abdF.append(1)
        case .curled:
            let lo = 25 + 35 * p.tightFist
            flex.append([r.u(lo, 95), r.u(lo + 20, 115), r.u(25, 80)])
            labels[Finger(rawValue: k + 1)!] = false; abdF.append(0.4)
        case .half:
            flex.append([r.u(25, 55), r.u(25, 55), r.u(10, 35)]); abdF.append(0.4)
        }
    }
    var theta: Double, psi: Double, bends: [Double]
    switch ts {
    case .out: theta = r.u(35, 95); psi = r.u(-12, 25); bends = [r.u(-5, 12), r.u(-5, 15), r.u(-5, 18)]; labels[.thumb] = true
    case .tucked:
        labels[.thumb] = false
        switch r.u() {
        case ..<0.45: theta = r.u(-5, 22); psi = r.u(18, 45); bends = [r.u(10, 30), r.u(25, 50), r.u(25, 70)]   // atravessado na palma
        case ..<0.75: theta = r.u(0, 15); psi = r.u(0, 15); bends = [r.u(0, 10), r.u(10, 30), r.u(20, 50)]      // colado ao lado
        default: theta = r.u(10, 35); psi = r.u(40, 70); bends = [r.u(30, 50), r.u(40, 70), r.u(40, 80)]       // junta saltada
        }
    case .half: theta = r.u(22, 42); psi = r.u(5, 25); bends = [r.u(5, 20), r.u(10, 30), r.u(10, 35)]
    case .pinch: theta = r.u(25, 50); psi = r.u(15, 40); bends = [r.u(0, 15), r.u(5, 25), r.u(5, 25)]
    }
    // 2 dedos apontando para BAIXO ou de lado (rolagem para baixo, 02/12/2026: o log dela mostrou a pose piscando com
    // os dedos para baixo — o simulador só tinha mãos de pé, ±35°). 35% das mãos de 2 dedos giram 60–175°.
    var roll = p.tiltStyle.roll + r.n() * 15 * handSimDeg
    if fs.map({ $0 == .ext }) == [true, true, false, false], r.chance(0.35) {
        roll = (r.chance(0.5) ? 1 : -1) * r.u(60, 175) * handSimDeg
    }
    let shape = HandShape(flex: flex, abdFactor: abdF, thumb: (theta, psi, bends), pinch: ts == .pinch,
                          orient: (roll, p.tiltStyle.pitch + r.n() * 15 * handSimDeg,
                                   p.tiltStyle.yaw + r.n() * 15 * handSimDeg),
                          scale: fixedScale ?? r.u(0.05, 0.2),
                          center: fixedCenter ?? CGPoint(x: r.u(0.25, 0.75), y: r.u(0.2, 0.6)))
    let pts = assembleSimHand(p, shape, &r)
    var truth: HandPose?
    if fs.allSatisfy({ $0 != .half }) {
        let e = fs.map { $0 == .ext }
        if e.allSatisfy({ $0 }) { truth = ts == .out ? .openPalm5 : (ts == .tucked ? .fourFingersTrackpad : nil) }
        else if !e.contains(true) { truth = ts == .out ? nil : .fist }
        else if e == [true, true, false, false] { truth = .twoFingersScroll }
        else if e == [true, false, false, false] { truth = .singlePointer }
        else { truth = .other }
    }
    return SimHand(points: pts, labels: labels, truthPose: truth)
}

// MARK: - A vida normal (NÃO é gesto)

enum HandActivity: String, CaseIterable { case typing = "digitando", cup = "segurando xícara", drinking = "bebendo água",
    phone = "segurando celular", lighter = "isqueiro", smoking = "fumando", hair = "mexendo no cabelo", resting = "mão descansando" }

func activityHand(_ p: NodePerson, _ a: HandActivity, _ r: inout SimRNG2) -> [HandJoint: CGPoint] {
    func f(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>, _ c: ClosedRange<Double>) -> [Double] {
        [r.u(a.lowerBound, a.upperBound), r.u(b.lowerBound, b.upperBound), r.u(c.lowerBound, c.upperBound)]
    }
    let side: Double = r.chance(0.5) ? 1 : -1
    let x = r.u(0.12, 0.88)
    var h: HandShape
    switch a {
    case .typing:
        h = HandShape(flex: (0..<4).map { _ in f(5...35, 20...60, 10...35) }, thumb: (r.u(10, 35), r.u(0, 25), [r.u(0, 15), r.u(0, 20), r.u(0, 20)]),
                      orient: (r.u(-25, 25) * handSimDeg, r.u(-85, -55) * handSimDeg, r.u(-25, 25) * handSimDeg), scale: r.u(0.05, 0.14),
                      center: CGPoint(x: x, y: r.u(0.03, 0.3)))
    case .cup, .drinking:
        let drink = a == .drinking
        h = HandShape(flex: (0..<4).map { _ in f(15...40, 35...70, 15...45) }, abdFactor: [0.3, 0.3, 0.3, 0.3],
                      thumb: (r.u(-10, 25), r.u(25, 55), [r.u(10, 25), r.u(10, 30), r.u(5, 25)]),
                      orient: ((drink ? r.u(-60, -10) : r.u(-20, 30)) * handSimDeg, r.u(-20, 20) * handSimDeg, side * r.u(50, 95) * handSimDeg),
                      scale: drink ? r.u(0.1, 0.24) : r.u(0.05, 0.15),
                      center: CGPoint(x: x, y: drink ? r.u(0.55, 0.9) : r.u(0.05, 0.35)))
    case .phone:
        h = HandShape(flex: (0..<4).map { _ in f(0...30, 15...55, 5...30) }, abdFactor: [0.5, 0.5, 0.5, 0.5],
                      thumb: (r.u(15, 45), r.u(10, 35), [r.u(0, 10), r.u(0, 15), r.u(0, 20)]),
                      orient: (r.u(-30, 30) * handSimDeg, r.u(40, 80) * handSimDeg, r.u(-30, 30) * handSimDeg), scale: r.u(0.06, 0.16),
                      center: CGPoint(x: x, y: r.u(0.1, 0.55)))
    case .lighter:
        h = HandShape(flex: (0..<4).map { _ in f(60...90, 80...110, 30...70) }, abdFactor: [0.3, 0.3, 0.3, 0.3],
                      thumb: (r.u(-10, 15), r.u(40, 70), [r.u(0, 15), r.u(0, 15), r.u(0, 15)]),
                      orient: (r.u(-30, 30) * handSimDeg, r.u(-25, 25) * handSimDeg, side * r.u(30, 80) * handSimDeg), scale: r.u(0.07, 0.2),
                      center: CGPoint(x: x, y: r.u(0.4, 0.85)))
    case .smoking:
        let nearFace = r.chance(0.6)
        h = HandShape(flex: [f(5...25, 5...30, 0...15), f(5...25, 5...30, 0...15), f(40...80, 60...100, 20...60), f(40...80, 60...100, 20...60)],
                      abdFactor: [0.2, 0.2, 0.4, 0.4], thumb: (r.u(15, 40), r.u(10, 35), [r.u(5, 20), r.u(10, 30), r.u(10, 30)]),
                      orient: (r.u(-30, 30) * handSimDeg, r.u(-25, 25) * handSimDeg, side * r.u(30, 80) * handSimDeg),
                      scale: nearFace ? r.u(0.1, 0.22) : r.u(0.05, 0.14),
                      center: CGPoint(x: x, y: nearFace ? r.u(0.55, 0.9) : r.u(0.08, 0.4)))
    case .hair:
        h = HandShape(flex: (0..<4).map { _ in f(20...50, 30...70, 10...40) }, thumb: (r.u(20, 45), r.u(5, 30), [r.u(5, 20), r.u(10, 30), r.u(10, 30)]),
                      orient: (r.u(120, 220) * handSimDeg, r.u(-40, 40) * handSimDeg, r.u(-60, 60) * handSimDeg), scale: r.u(0.1, 0.22),
                      center: CGPoint(x: x, y: r.u(0.75, 0.98)))
    case .resting:
        h = HandShape(flex: (0..<4).map { _ in f(10...35, 25...55, 10...30) }, thumb: (r.u(10, 40), r.u(0, 20), [r.u(0, 15), r.u(5, 20), r.u(5, 20)]),
                      orient: (r.u(-40, 40) * handSimDeg, r.u(-90, -60) * handSimDeg, r.u(-40, 40) * handSimDeg), scale: r.u(0.05, 0.13),
                      center: CGPoint(x: x, y: r.u(0.0, 0.2)))
    }
    return assembleSimHand(p, h, &r)
}

/// Mão de gesto em lugar/tamanho de uso real (às vezes em qualquer lugar, para a rede não decorar só a posição).
func gestureHandForIntent(_ p: NodePerson, _ r: inout SimRNG2) -> [HandJoint: CGPoint] {
    let (fs, ts) = randomPose(&r)
    let anywhere = r.chance(0.15)
    return buildHand(p, fingers: fs, thumb: ts, &r, scale: r.u(0.05, 0.2),
                     center: anywhere ? CGPoint(x: r.u(0.1, 0.9), y: r.u(0.05, 0.9)) : CGPoint(x: r.u(0.2, 0.8), y: r.u(0.15, 0.7))).points
}

/// Pose sorteada como no uso real (mais ponteiro, palma, rolagem e punho; também combinações aleatórias).
func randomPose(_ r: inout SimRNG2) -> ([FState], TState) {
    let k = r.u()
    func loose(_ rr: inout SimRNG2) -> FState { rr.chance(0.85) ? .curled : .half }
    switch k {
    case ..<0.15: return ([.ext, .ext, .ext, .ext], .out)
    case ..<0.25: return ([.ext, .ext, .ext, .ext], .tucked)
    case ..<0.45: return ([.ext, loose(&r), loose(&r), loose(&r)], r.pick([.tucked, .tucked, .out, .half]))
    case ..<0.57: return ([.ext, .ext, loose(&r), loose(&r)], r.pick([.tucked, .half, .out]))
    case ..<0.70: return ([.curled, .curled, .curled, .curled], r.pick([.tucked, .tucked, .half]))
    case ..<0.80: return ([.ext, .curled, .curled, .curled], .out)
    case ..<0.90: return ([r.pick([.ext, .half]), loose(&r), loose(&r), loose(&r)], .pinch)
    default: return ((0..<4).map { _ in r.pick([FState.ext, .curled, .curled, .half]) }, r.pick([.out, .tucked, .half]))
    }
}

func makeSample(_ h: SimHand) -> HandSample { HandSample(points: h.points, time: 0) }

// MARK: - Treino

func trainLogistic(_ X: [[Double]], _ y: [Double], iters: Int = 2500, lr: Double = 0.6, l2: Double = 1e-4) -> NodeLogistic {
    let n = X.count, d = X[0].count
    var mean = [Double](repeating: 0, count: d), std = [Double](repeating: 0, count: d)
    for x in X { for i in 0..<d { mean[i] += x[i] } }
    for i in 0..<d { mean[i] /= Double(n) }
    for x in X { for i in 0..<d { std[i] += (x[i] - mean[i]) * (x[i] - mean[i]) } }
    for i in 0..<d { std[i] = max(sqrt(std[i] / Double(n)), 1e-6) }
    let Z = X.map { x in (0..<d).map { (x[$0] - mean[$0]) / std[$0] } }
    var w = [Double](repeating: 0, count: d), b = 0.0
    // Adam (converge rápido e estável).
    var mw = w, vw = w, mb = 0.0, vb = 0.0
    let b1 = 0.9, b2 = 0.999
    for it in 1...iters {
        var gw = [Double](repeating: 0, count: d), gb = 0.0
        for k in 0..<n {
            var s = b; for i in 0..<d { s += w[i] * Z[k][i] }
            let e = 1 / (1 + exp(-s)) - y[k]
            for i in 0..<d { gw[i] += e * Z[k][i] }
            gb += e
        }
        for i in 0..<d { gw[i] = gw[i] / Double(n) + l2 * w[i] }
        gb /= Double(n)
        for i in 0..<d {
            mw[i] = b1 * mw[i] + (1 - b1) * gw[i]; vw[i] = b2 * vw[i] + (1 - b2) * gw[i] * gw[i]
            let mh = mw[i] / (1 - pow(b1, Double(it))), vh = vw[i] / (1 - pow(b2, Double(it)))
            w[i] -= lr * 0.05 * mh / (sqrt(vh) + 1e-8)
        }
        mb = b1 * mb + (1 - b1) * gb; vb = b2 * vb + (1 - b2) * gb * gb
        b -= lr * 0.05 * (mb / (1 - pow(b1, Double(it)))) / (sqrt(vb / (1 - pow(b2, Double(it)))) + 1e-8)
    }
    return NodeLogistic(mean: mean, std: std, w: w, b: b)
}


func trainMLP(_ X: [[Double]], _ y: [Double], hidden: Int = 16, steps: Int = 8000, batch: Int = 256, seed: UInt64 = 7) -> NodeMLP {
    let n = X.count, d = X[0].count
    var mean = [Double](repeating: 0, count: d), std = [Double](repeating: 0, count: d)
    for x in X { for i in 0..<d { mean[i] += x[i] } }
    for i in 0..<d { mean[i] /= Double(n) }
    for x in X { for i in 0..<d { std[i] += (x[i] - mean[i]) * (x[i] - mean[i]) } }
    for i in 0..<d { std[i] = max(sqrt(std[i] / Double(n)), 1e-6) }
    let Z = X.map { x in (0..<d).map { (x[$0] - mean[$0]) / std[$0] } }
    var r = SimRNG2(seed)
    var w1 = (0..<hidden).map { _ in (0..<d).map { _ in r.n() * 0.4 } }, b1 = [Double](repeating: 0, count: hidden)
    var w2 = (0..<hidden).map { _ in r.n() * 0.4 }, b2 = 0.0
    // Adam
    var m1 = w1.map { $0.map { _ in 0.0 } }, v1 = m1, mb1 = b1, vb1 = b1, m2 = w2.map { _ in 0.0 }, v2 = m2, mb2 = 0.0, vb2 = 0.0
    let lr = 0.01, be1 = 0.9, be2 = 0.999
    for step in 1...steps {
        var g1 = w1.map { $0.map { _ in 0.0 } }, gb1 = [Double](repeating: 0, count: hidden)
        var g2 = [Double](repeating: 0, count: hidden), gb2 = 0.0
        for _ in 0..<batch {
            let k = Int(r.u() * Double(n)) % n
            let x = Z[k]
            var a = [Double](repeating: 0, count: hidden), out = b2
            for h in 0..<hidden { var s = b1[h]; for i in 0..<d { s += w1[h][i] * x[i] }; a[h] = tanh(s); out += w2[h] * a[h] }
            let e = 1 / (1 + exp(-out)) - y[k]
            gb2 += e
            for h in 0..<hidden {
                g2[h] += e * a[h]
                let da = e * w2[h] * (1 - a[h] * a[h])
                gb1[h] += da
                for i in 0..<d { g1[h][i] += da * x[i] }
            }
        }
        let bs = Double(batch)
        let c1 = 1 - pow(be1, Double(step)), c2 = 1 - pow(be2, Double(step))
        func adam(_ w: inout Double, _ g: Double, _ m: inout Double, _ v: inout Double) {
            m = be1 * m + (1 - be1) * g; v = be2 * v + (1 - be2) * g * g
            w -= lr * (m / c1) / (sqrt(v / c2) + 1e-8)
        }
        for h in 0..<hidden {
            for i in 0..<d { adam(&w1[h][i], g1[h][i] / bs + 1e-4 * w1[h][i], &m1[h][i], &v1[h][i]) }
            adam(&b1[h], gb1[h] / bs, &mb1[h], &vb1[h])
            adam(&w2[h], g2[h] / bs + 1e-4 * w2[h], &m2[h], &v2[h])
        }
        adam(&b2, gb2 / bs, &mb2, &vb2)
    }
    return NodeMLP(mean: mean, std: std, w1: w1, b1: b1, w2: w2, b2: b2)
}

func mlpProb(_ m: NodeMLP, _ x: [Double]) -> Double { 1 / (1 + exp(-m.z(x))) }


func simplePose(_ f: FingerStates?, thumbTucked: Bool?) -> HandPose {
    guard let f else { return .other }
    let tucked = thumbTucked ?? false
    if f.index && f.middle && f.ring && f.little {
        if f.thumb && !tucked { return .openPalm5 }
        if tucked { return .fourFingersTrackpad }
        return .other
    }
    if !f.index && !f.middle && !f.ring && !f.little && !f.thumb { return .fist }
    if f.index && f.middle && !f.ring && !f.little { return .twoFingersScroll }
    if f.index && !f.middle && !f.ring && !f.little { return .singlePointer }
    return .other
}

/// Leitura pelo modelo treinado (`models`), sem o ajuste do dia a dia.
func modelFingers(_ s: HandSample, _ models: [NodeLogistic]) -> (FingerStates, Bool)? {
    var pr: [Double] = []
    for f in Finger.allCases { guard let x = NodeFeatures.finger(s, f) else { return nil }; pr.append(models[f.rawValue].prob(x)) }
    let fs = FingerStates(thumb: pr[0] > HandGestureClassifier.modelThumbOut, index: pr[1] >= 0.5, middle: pr[2] >= 0.5,
                          ring: pr[3] >= 0.5, little: pr[4] >= 0.5)
    return (fs, pr[0] < HandGestureClassifier.modelThumbTucked)
}


// MARK: - Retreino (no Mac dela e na fábrica)

enum HandModelTrainer {
    struct Report: Sendable { var fingers: [NodeLogistic]?; var intent: NodeMLP?; var text: String }

    /// Mãos simuladas com rótulo por dedo.
    static func fingerSet(_ n: Int, seed: UInt64) -> (X: [[[Double]]], Y: [[Double]]) {
        var r = SimRNG2(seed)
        var X = Array(repeating: [[Double]](), count: 5), Y = Array(repeating: [Double](), count: 5)
        var person = NodePerson(&r)
        for i in 0..<n {
            if i % 20 == 0 { person = NodePerson(&r) }
            let (fs, ts) = randomPose(&r)
            let h = buildHand(person, fingers: fs, thumb: ts, &r)
            let s = makeSample(h)
            for (f, y) in h.labels { if let x = NodeFeatures.finger(s, f) { X[f.rawValue].append(x); Y[f.rawValue].append(y ? 1 : 0) } }
        }
        return (X, Y)
    }

    /// Quadros simulados de gesto (1) e de vida normal (0).
    static func intentSet(_ n: Int, seed: UInt64, fingers: [NodeLogistic]) -> (X: [[Double]], Y: [Double]) {
        var r = SimRNG2(seed)
        var X: [[Double]] = [], Y: [Double] = []
        var person = NodePerson(&r)
        for i in 0..<n {
            if i % 20 == 0 { person = NodePerson(&r) }
            let gesture = r.chance(0.5)
            let pts = gesture ? gestureHandForIntent(person, &r) : activityHand(person, r.pick(HandActivity.allCases), &r)
            if let x = IntentFeatures.of(HandSample(points: pts, time: 0), fingers: fingers) { X.append(x); Y.append(gesture ? 1 : 0) }
        }
        return (X, Y)
    }

    /// Acerto de POSE em pessoas simuladas novas.
    static func poseAccuracy(_ models: [NodeLogistic], n: Int, seed: UInt64) -> Double {
        var r = SimRNG2(seed)
        var ok = 0, tot = 0
        var person = NodePerson(&r)
        for i in 0..<n {
            if i % 20 == 0 { person = NodePerson(&r) }
            let (fs, ts) = randomPose(&r)
            let h = buildHand(person, fingers: fs, thumb: ts, &r)
            guard let truth = h.truthPose, let (mf, mt) = modelFingers(makeSample(h), models) else { continue }
            tot += 1; if simplePose(mf, thumbTucked: mt) == truth { ok += 1 }
        }
        return Double(ok) / Double(max(tot, 1))
    }

    /// Acerto equilibrado da intenção (média de "gesto aceito" e "vida normal recusada") no limiar `gate`.
    static func intentAccuracy(_ m: NodeMLP, X: [[Double]], Y: [Double], gate: Double = 0.25) -> Double {
        var tp = 0, pN = 0, tn = 0, nN = 0
        for (x, y) in zip(X, Y) {
            let p = 1 / (1 + exp(-m.z(x)))
            if y > 0.5 { pN += 1; if p >= gate { tp += 1 } } else { nN += 1; if p < gate { tn += 1 } }
        }
        return (Double(tp) / Double(max(pN, 1)) + Double(tn) / Double(max(nN, 1))) / 2
    }

    /// DUAS MÃOS, UMA OCUPADA (pedido dela): uma mão fumando / enrolando o cabelo / no celular / na xícara / bebendo /
    /// no isqueiro e a outra gesticulando. O app pode ter escolhido qualquer uma das duas; a regra do feed (escolhida
    /// ocupada + outra gesticulando = troca) tem que deixar a que gesticula no controle e nunca a ocupada.
    /// Devolve (mão certa no controle, ocupada controlando, por atividade).
    static func twoHandScenes(_ n: Int, seed: UInt64, intent: NodeMLP, fingers: [NodeLogistic], gate: Double = 0.25)
        -> (right: Double, busyControls: Double, byActivity: [String: Double]) {
        var r = SimRNG2(seed)
        var ok = 0, bad = 0, tot = 0
        var per: [String: (Int, Int)] = [:]
        let busy: [HandActivity] = [.smoking, .hair, .phone, .cup, .drinking, .lighter]
        var person = NodePerson(&r)
        func p(_ pts: [HandJoint: CGPoint]) -> Double? {
            IntentFeatures.of(HandSample(points: pts, time: 0), fingers: fingers).map { 1 / (1 + exp(-intent.z($0))) }
        }
        for i in 0..<n {
            if i % 10 == 0 { person = NodePerson(&r) }
            let a = r.pick(busy)
            let busyHand = activityHand(person, a, &r)
            let gestHand = gestureHandForIntent(person, &r)
            guard let pb = p(busyHand), let pg = p(gestHand) else { continue }
            tot += 1
            let pickedBusy = r.chance(0.5)
            let controlIsGesture: Bool
            let controlIsBusyActive: Bool
            if pickedBusy {
                let swap = pb < gate && pg >= 0.5
                controlIsGesture = swap
                controlIsBusyActive = !swap && pb >= gate   // ocupada no controle e NÃO barrada = pode clicar sozinha
            } else {
                controlIsGesture = pg >= gate
                controlIsBusyActive = false
            }
            if controlIsGesture { ok += 1 }
            if controlIsBusyActive { bad += 1 }
            var c = per[a.rawValue] ?? (0, 0); c.1 += 1; if controlIsGesture { c.0 += 1 }; per[a.rawValue] = c
        }
        return (Double(ok) / Double(max(tot, 1)), Double(bad) / Double(max(tot, 1)),
                per.mapValues { Double($0.0) / Double(max($0.1, 1)) })
    }

    static func ownAccuracy(_ m: NodeLogistic, _ ex: [NodeLearner.Example]) -> Double {
        guard !ex.isEmpty else { return 1 }
        return Double(ex.filter { (m.prob($0.x) >= 0.5) == ($0.y > 0.5) }.count) / Double(ex.count)
    }

    /// Retreina com `simHands` mãos simuladas + os exemplos dela (peso `ownWeight`). Só devolve modelo novo que não
    /// piora nas pessoas simuladas de conferência e não erra mais nos exemplos dela (nenhum downgrade).
    static func retrain(simHands: Int, seed: UInt64, fingerExamples: [[NodeLearner.Example]], intentExamples: [NodeLearner.Example],
                        ownWeight: Int, current: (fingers: [NodeLogistic], intent: NodeMLP)) -> Report {
        var (X, Y) = fingerSet(simHands, seed: seed &+ 11)
        for f in 0..<5 { for e in fingerExamples[f] { for _ in 0..<ownWeight { X[f].append(e.x); Y[f].append(e.y) } } }
        let newFingers = (0..<5).map { trainLogistic(X[$0], Y[$0], iters: 800) }
        let checkSeed = seed &+ 99
        let simCur = poseAccuracy(current.fingers, n: 2000, seed: checkSeed)
        let simNew = poseAccuracy(newFingers, n: 2000, seed: checkSeed)
        var ownCur = 0.0, ownNew = 0.0, ownN = 0
        for f in 0..<5 where !fingerExamples[f].isEmpty {
            ownCur += ownAccuracy(current.fingers[f], fingerExamples[f]); ownNew += ownAccuracy(newFingers[f], fingerExamples[f]); ownN += 1
        }
        if ownN > 0 { ownCur /= Double(ownN); ownNew /= Double(ownN) }
        let fingersOK = simNew >= simCur - 0.01 && (ownN == 0 || ownNew >= ownCur)

        var (IX, IY) = intentSet(simHands, seed: seed &+ 23, fingers: GestureNodeWeights.fingers)
        for e in intentExamples { for _ in 0..<ownWeight { IX.append(e.x); IY.append(e.y) } }
        let newIntent = trainMLP(IX, IY, hidden: 24, steps: 3000, seed: seed &+ 5)
        let (VX, VY) = intentSet(2000, seed: seed &+ 77, fingers: GestureNodeWeights.fingers)
        let iCur = intentAccuracy(current.intent, X: VX, Y: VY), iNew = intentAccuracy(newIntent, X: VX, Y: VY)
        let oCur = intentExamples.isEmpty ? 1 : intentAccuracy(current.intent, X: intentExamples.map(\.x), Y: intentExamples.map(\.y))
        let oNew = intentExamples.isEmpty ? 1 : intentAccuracy(newIntent, X: intentExamples.map(\.x), Y: intentExamples.map(\.y))
        let intentOK = iNew >= iCur - 0.01 && oNew >= oCur

        let ownCount = fingerExamples.map(\.count).reduce(0, +)
        let text = String(format: "retreino: %d mãos simuladas + %d exemplos dela | dedos: pose simulada %.1f%%→%.1f%%, nos exemplos dela %.1f%%→%.1f%% (%@) | gesto×vida: %.1f%%→%.1f%%, dela %.1f%%→%.1f%% (%@)",
                          simHands, ownCount + intentExamples.count, simCur * 100, simNew * 100, ownCur * 100, ownNew * 100,
                          fingersOK ? "aceito" : "mantido o anterior", iCur * 100, iNew * 100, oCur * 100, oNew * 100,
                          intentOK ? "aceito" : "mantido o anterior")
        return Report(fingers: fingersOK ? newFingers : nil, intent: intentOK ? newIntent : nil, text: text)
    }
}
