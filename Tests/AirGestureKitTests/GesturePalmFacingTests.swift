@testable import AirGestureKit
import XCTest
import Foundation
import CoreGraphics

// Testes do `PalmFacingDetector` (Core/GesturePalmFacing.swift), vindos do N.O.A.H. (03/12/2026).
// Mãos SINTÉTICAS em 3D (direita/esquerda, palma para a câmera/costas, giro da palma, inclinação, rolagem ±60°,
// perspectiva fraca, imagem 16:9, ruído, juntas perdidas, espelho), projetadas como o Vision entrega
// (0…1, y para cima). Não abre o app, não liga câmera.


// MARK: Gerador determinístico

private struct PFRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(next() >> 11) / Double(1 << 53) }
    mutating func gauss() -> Double {
        let u = max(uniform(0, 1), 1e-12), v = uniform(0, 1)
        return sqrt(-2 * log(u)) * cos(2 * .pi * v)
    }
}

// MARK: Mão sintética 3D

private struct PFVec3 { var x, y, z: Double }

/// Pose da mão: dobra de cada dedo (0 = esticado, 1 = punho), abertura do polegar.
private struct PFPose {
    var curl: [Double] = [0, 0, 0, 0]   // indicador, médio, anelar, mindinho
    var thumbCurl: Double = 0
    var thumbAbduct: Double = 0.5
}

/// Mão DIREITA no referencial próprio: punho na origem, dedos para +y, polegar/indicador para +x, palma olhando +z.
/// (Câmera em +z olhando para −z: normal +z = palma PARA a câmera.) Mão esquerda = x espelhado.
private func handJoints(_ pose: PFPose, left: Bool) -> [HandJoint: PFVec3] {
    var j: [HandJoint: PFVec3] = [:]
    j[.wrist] = PFVec3(x: 0, y: 0, z: 0)
    let mcps: [(HandJoint, Double, Double)] = [(.indexMCP, 0.32, 0.95), (.middleMCP, 0.10, 1.0),
                                               (.ringMCP, -0.10, 0.96), (.littleMCP, -0.29, 0.88)]
    let segs: [[Double]] = [[0.45, 0.27, 0.22], [0.50, 0.30, 0.23], [0.47, 0.28, 0.22], [0.36, 0.22, 0.20]]
    let chains: [[HandJoint]] = [[.indexPIP, .indexDIP, .indexTip], [.middlePIP, .middleDIP, .middleTip],
                                 [.ringPIP, .ringDIP, .ringTip], [.littlePIP, .littleDIP, .littleTip]]
    for f in 0..<4 {
        let (name, x, y) = mcps[f]
        var p = PFVec3(x: x, y: y, z: 0)
        j[name] = p
        var phi = 0.0
        let spread = x * 0.25
        for k in 0..<3 {
            phi += pose.curl[f] * (k == 0 ? 1.4 : 1.6)   // dobra para o lado da PALMA (+z)
            p = PFVec3(x: p.x + segs[f][k] * spread, y: p.y + segs[f][k] * cos(phi), z: p.z + segs[f][k] * sin(phi))
            j[chains[f][k]] = p
        }
    }
    // Polegar: base perto do punho do lado do indicador; abre para fora (+x) e dobra por cima da palma (−x, +z).
    var t = PFVec3(x: 0.22, y: 0.20, z: 0.06)
    j[.thumbCMC] = t
    let lens = [0.34, 0.28, 0.24]
    let names: [HandJoint] = [.thumbMP, .thumbIP, .thumbTip]
    var ang = 0.35 + 0.6 * pose.thumbAbduct   // ângulo a partir de +y para +x
    for k in 0..<3 {
        ang -= pose.thumbCurl * 0.7
        let dz = 0.35 + pose.thumbCurl * 0.5
        let d = PFVec3(x: sin(ang), y: cos(ang), z: dz)
        let n = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
        t = PFVec3(x: t.x + lens[k] * d.x / n, y: t.y + lens[k] * d.y / n, z: t.z + lens[k] * d.z / n)
        j[names[k]] = t
    }
    if left { for (k, v) in j { j[k] = PFVec3(x: -v.x, y: v.y, z: v.z) } }
    return j
}

/// Gira (yaw em torno do eixo dos dedos = virar a palma; pitch; roll = no plano da imagem) e projeta.
private struct PFView {
    var yaw = 0.0, pitch = 0.0, roll = 0.0        // radianos
    var center = CGPoint(x: 0.5, y: 0.5)
    var scale = 0.12                               // palma em fração da ALTURA da imagem
    var aspect = 16.0 / 9.0
    var camDist = 6.0                              // em palmas (perspectiva fraca)
    var mirrored = false

    func rotate(_ v: PFVec3) -> PFVec3 {
        // Ry(yaw)
        var a = PFVec3(x: v.x * cos(yaw) + v.z * sin(yaw), y: v.y, z: -v.x * sin(yaw) + v.z * cos(yaw))
        // Rx(pitch)
        a = PFVec3(x: a.x, y: a.y * cos(pitch) - a.z * sin(pitch), z: a.y * sin(pitch) + a.z * cos(pitch))
        // Rz(roll)
        return PFVec3(x: a.x * cos(roll) - a.y * sin(roll), y: a.x * sin(roll) + a.y * cos(roll), z: a.z)
    }
    /// Componente da normal da palma na direção da câmera (+1 = palma de frente para a câmera).
    var normalZ: Double { rotate(PFVec3(x: 0, y: 0, z: 1)).z }

    func project(_ j: [HandJoint: PFVec3]) -> [HandJoint: CGPoint] {
        var out: [HandJoint: CGPoint] = [:]
        for (k, v) in j {
            let r = rotate(PFVec3(x: v.x, y: v.y - 0.5, z: v.z))
            let s = camDist / (camDist - r.z)
            var x = 0.5 + (center.x - 0.5) + r.x * s * scale / aspect
            let y = center.y + r.y * s * scale
            if mirrored { x = 1 - x }
            out[k] = CGPoint(x: x, y: y)
        }
        return out
    }
}

private func noisy(_ pts: [HandJoint: CGPoint], sigma: Double, aspect: Double, drop: Double,
                   rng: inout PFRandom) -> [HandJoint: CGPoint] {
    var out: [HandJoint: CGPoint] = [:]
    for (k, p) in pts {
        if drop > 0, k != .wrist, rng.uniform(0, 1) < drop { continue }
        out[k] = CGPoint(x: p.x + sigma * rng.gauss() / aspect, y: p.y + sigma * rng.gauss())
    }
    return out
}

private func randomPose(_ rng: inout PFRandom) -> PFPose {
    var p = PFPose()
    let kind = rng.uniform(0, 1)
    if kind < 0.15 {                                    // punho
        p.curl = [0, 0, 0, 0].map { _ in rng.uniform(0.75, 1) }; p.thumbCurl = rng.uniform(0.5, 1)
    } else if kind < 0.35 {                             // apontando (só o indicador)
        p.curl = [rng.uniform(0, 0.15), rng.uniform(0.7, 1), rng.uniform(0.7, 1), rng.uniform(0.7, 1)]
        p.thumbCurl = rng.uniform(0.2, 0.8)
    } else if kind < 0.5 {                              // pinça / dois dedos
        p.curl = [rng.uniform(0.1, 0.5), rng.uniform(0, 0.6), rng.uniform(0.3, 1), rng.uniform(0.3, 1)]
        p.thumbCurl = rng.uniform(0.3, 0.9)
    } else {                                            // aberta / relaxada
        p.curl = [0, 0, 0, 0].map { _ in rng.uniform(0, 0.4) }; p.thumbCurl = rng.uniform(0, 0.4)
    }
    p.thumbAbduct = rng.uniform(0, 1)
    return p
}

// MARK: Verificações

nonisolated(unsafe) private var failures = 0
nonisolated(unsafe) private var checks = 0
private func check(_ cond: Bool, _ msg: @autoclosure () -> String) {
    checks += 1
    if !cond { failures += 1; print("FALHOU: \(msg())") }
}

private func sample(_ pts: [HandJoint: CGPoint], t: TimeInterval = 0, hand: Int = 0) -> HandSample {
    var s = HandSample(points: pts, time: t); s.hand = hand; return s
}

final class GesturePalmFacingTests: XCTestCase {
    func testPalmFacing() {
        failures = 0; checks = 0
        Self.basicCases()
        Self.hysteresisCases()
        Self.simulation(n: 20_000, seed: 0xA1B2, sigma: 0.025, drop: 0.0, label: "ruído 0,025 palma")
        Self.simulation(n: 20_000, seed: 0xC3D4, sigma: 0.06, drop: 0.05, label: "ruído 0,06 palma + 5% juntas perdidas")
        Self.sequenceSimulation(runs: 2_000, seed: 0xE5F6)
        print(failures == 0 ? "OK: \(checks) verificações" : "FALHAS: \(failures) de \(checks)")
        XCTAssertEqual(failures, 0, "palma virada: \(failures) de \(checks) verificações falharam")
    }

    /// Casos fixos: direita/esquerda × palma/costas × espelho × rolagem ±60°, mão sabida e suposta.
    static func basicCases() {
        for left in [false, true] {
            for toward in [true, false] {
                for mirrored in [false, true] {
                    for rollDeg in [-60.0, -30.0, 0, 30, 60] {
                        for curl in [0.0, 0.5, 0.95] {   // aberta, meio dobrada, punho
                            var pose = PFPose(); pose.curl = [curl, curl, curl, curl]; pose.thumbCurl = curl
                            let v = PFView(yaw: toward ? 0.2 : .pi - 0.2, pitch: 0.15, roll: rollDeg * .pi / 180, mirrored: mirrored)
                            let s = sample(v.project(handJoints(pose, left: left)))
                            let side: PalmHandSide = left ? .left : .right
                            let got = PalmFacingDetector.classifyFrame(s, hand: side, mirrored: mirrored, aspect: 16.0 / 9.0)
                            let want: PalmFacing = toward ? .towardCamera : .away
                            check(got == want, "mão \(left ? "esq" : "dir") \(toward ? "palma" : "costas") espelho=\(mirrored) rolagem=\(rollDeg) dobra=\(curl): \(got)")
                            // Mão desconhecida = supõe a direita: certo só para a direita.
                            if !left {
                                var d = PalmFacingDetector(); d.mirrored = mirrored; d.imageAspect = 16.0 / 9.0
                                for k in 0..<4 { d.update(sample(s.points, t: Double(k) / 30), hand: .unknown, at: Double(k) / 30) }
                                check(d.state == want, "mão suposta direita \(toward ? "palma" : "costas") espelho=\(mirrored) rolagem=\(rollDeg): \(d.state)")
                            }
                        }
                    }
                }
            }
        }
        // Mão de lado (borda para a câmera): um quadro sozinho não decide.
        let edge = PFView(yaw: .pi / 2, pitch: 0, roll: 0)
        let se = sample(edge.project(handJoints(PFPose(), left: false)))
        let sc = PalmFacingDetector.score(se, hand: .right, mirrored: false, aspect: 16.0 / 9.0) ?? 0
        check(abs(sc) < 0.16, "de lado deveria ficar abaixo do limiar: \(sc)")
        // Sem juntas: nil.
        check(PalmFacingDetector.score(sample([:]), hand: .right, mirrored: false) == nil, "sem juntas = nil")
    }

    /// Histerese, confirmação, carência, mão perdida e troca de mão.
    static func hysteresisCases() {
        let right = handJoints(PFPose(), left: false)
        let toward = PFView(yaw: 0, pitch: 0, roll: 0).project(right)
        let away = PFView(yaw: .pi, pitch: 0, roll: 0).project(right)
        let edge = PFView(yaw: .pi / 2, pitch: 0, roll: 0).project(right)
        var d = PalmFacingDetector(); d.imageAspect = 16.0 / 9.0
        var t = 0.0
        func step(_ p: [HandJoint: CGPoint]?, hand: Int = 1) {
            t += 1.0 / 30
            d.update(p.map { sample($0, t: t, hand: hand) }, hand: .right, at: t)
        }
        step(toward); step(toward)
        check(d.state == .unknown, "2 quadros ainda não confirmam")
        step(toward)
        check(d.state == .towardCamera && d.attending, "3 quadros confirmam palma para a câmera")
        step(away); step(away)
        check(d.state == .towardCamera, "2 quadros de costas não trocam (histerese)")
        step(toward); step(away); step(away)
        check(d.state == .towardCamera, "a contagem recomeça quando o voto troca")
        step(away)
        check(d.state == .away && !d.attending && d.facingAway, "3 seguidos de costas = costas")
        for _ in 0..<5 { step(edge) }
        check(d.state == .away, "de lado poucos quadros mantém o estado")
        for _ in 0..<10 { step(edge) }
        check(d.state == .unknown && !d.attending, "de lado muito tempo depois de costas = desconhecido sem atenção")
        for _ in 0..<3 { step(toward) }
        for _ in 0..<10 { step(edge) }
        check(d.state == .unknown && d.attending, "desconhecido logo depois de palma = ainda atenção (carência)")
        for _ in 0..<15 { step(edge) }
        check(!d.attending, "carência acaba")
        for _ in 0..<3 { step(away) }
        check(d.state == .away, "costas de novo")
        for _ in 0..<30 { step(nil) }
        check(d.state == .unknown, "1 s sem mão recomeça")
        for _ in 0..<3 { step(toward, hand: 1) }
        step(toward, hand: 2)
        check(d.state == .unknown, "outra mão assumiu: recomeça a confirmação")
    }

    /// Mãos aleatórias isoladas (um quadro): acerto da decisão de um quadro e de 6 quadros parados com ruído.
    static func simulation(n: Int, seed: UInt64, sigma: Double, drop: Double, label: String) {
        var rng = PFRandom(state: seed)
        var clear = 0, decided = 0, correct = 0, wrongSide = 0
        var clearSeq = 0, correctSeq = 0, wrongSeq = 0
        var edgeCount = 0, edgeDecided = 0
        var assumedRightClear = 0, assumedRightCorrect = 0
        var chirErrClear = 0, chirErrCorrect = 0
        for _ in 0..<n {
            let left = rng.uniform(0, 1) < 0.5
            let mirrored = rng.uniform(0, 1) < 0.5
            let pose = randomPose(&rng)
            let v = PFView(yaw: rng.uniform(0, 2 * .pi), pitch: rng.uniform(-0.6, 0.6), roll: rng.uniform(-.pi / 3, .pi / 3),
                         center: CGPoint(x: rng.uniform(0.25, 0.75), y: rng.uniform(0.25, 0.75)),
                         scale: rng.uniform(0.06, 0.2), camDist: rng.uniform(4, 10), mirrored: mirrored)
            let nz = v.normalZ
            let truth: PalmFacing = nz > 0.34 ? .towardCamera : (nz < -0.34 ? .away : .unknown)   // ±70°
            let clean = v.project(handJoints(pose, left: left))
            let side: PalmHandSide = left ? .left : .right
            let s = sample(noisy(clean, sigma: sigma * v.scale, aspect: v.aspect, drop: drop, rng: &rng))
            let got = PalmFacingDetector.classifyFrame(s, hand: side, mirrored: mirrored, aspect: 16.0 / 9.0)
            if truth == .unknown {
                edgeCount += 1; if got != .unknown { edgeDecided += 1 }
                continue
            }
            clear += 1
            if got != .unknown { decided += 1 }
            if got == truth { correct += 1 } else if got != .unknown { wrongSide += 1 }
            // 6 quadros parados com ruído novo a cada quadro, pelo detector com histerese.
            var d = PalmFacingDetector(); d.mirrored = mirrored; d.imageAspect = 16.0 / 9.0
            for k in 0..<6 {
                let sk = sample(noisy(clean, sigma: sigma * v.scale, aspect: v.aspect, drop: drop, rng: &rng), t: Double(k) / 30)
                d.update(sk, hand: side, at: Double(k) / 30)
            }
            clearSeq += 1
            if d.state == truth { correctSeq += 1 } else if d.state != .unknown { wrongSeq += 1 }
            // Mão desconhecida (supõe direita): só faz sentido quando É a direita.
            if !left {
                assumedRightClear += 1
                var a = PalmFacingDetector(); a.mirrored = mirrored; a.imageAspect = 16.0 / 9.0
                for k in 0..<6 { a.update(sample(s.points, t: Double(k) / 30), hand: .unknown, at: Double(k) / 30) }
                if a.state == truth { assumedRightCorrect += 1 }
            }
            // Vision errando a quiralidade em 5% dos quadros.
            chirErrClear += 1
            var c = PalmFacingDetector(); c.mirrored = mirrored; c.imageAspect = 16.0 / 9.0
            for k in 0..<6 {
                let flip = rng.uniform(0, 1) < 0.05
                let sk = sample(noisy(clean, sigma: sigma * v.scale, aspect: v.aspect, drop: drop, rng: &rng), t: Double(k) / 30)
                c.update(sk, hand: flip ? (left ? .right : .left) : side, at: Double(k) / 30)
            }
            if c.state == truth { chirErrCorrect += 1 }
        }
        func pct(_ a: Int, _ b: Int) -> String { String(format: "%.2f%%", b == 0 ? 0 : 100 * Double(a) / Double(b)) }
        print("— Simulação \(n) mãos (\(label)):")
        print("  1 quadro, mão clara (palma a < 70° da câmera ou das costas, \(clear)): certo \(pct(correct, clear)), lado ERRADO \(pct(wrongSide, clear)), decidiu \(pct(decided, clear))")
        print("  6 quadros com histerese: certo \(pct(correctSeq, clearSeq)), lado ERRADO \(pct(wrongSeq, clearSeq))")
        print("  mão suposta direita (sem quiralidade), mãos direitas: certo \(pct(assumedRightCorrect, assumedRightClear))")
        print("  quiralidade do Vision errada em 5% dos quadros: certo \(pct(chirErrCorrect, chirErrClear))")
        print("  de lado (±70–110°, \(edgeCount)): decidiu num quadro só \(pct(edgeDecided, edgeCount))")
        check(Double(wrongSide) / Double(max(clear, 1)) < 0.02, "lado errado num quadro ≥ 2% (\(label))")
        check(Double(correctSeq) / Double(max(clearSeq, 1)) > 0.95, "acerto com histerese ≤ 95% (\(label))")
    }

    /// Mão girando devagar (palma → de lado → costas → de lado → palma) com ruído: conta as trocas falsas (pisca).
    static func sequenceSimulation(runs: Int, seed: UInt64) {
        var rng = PFRandom(state: seed)
        var extraFlips = 0, totalFlips = 0, missedTurns = 0, edgeFlicker = 0
        var awayAttendingFrames = 0, awayFrames = 0
        for _ in 0..<runs {
            let left = rng.uniform(0, 1) < 0.5, mirrored = rng.uniform(0, 1) < 0.5
            let pose = randomPose(&rng)
            let roll = rng.uniform(-.pi / 3, .pi / 3), pitch = rng.uniform(-0.4, 0.4)
            let joints = handJoints(pose, left: left)
            let side: PalmHandSide = left ? .left : .right
            var d = PalmFacingDetector(); d.mirrored = mirrored; d.imageAspect = 16.0 / 9.0
            var last = PalmFacing.unknown, flips = 0
            // 3 s a 30 fps: yaw 0 → 2π (uma volta completa) com velocidade variável.
            let frames = 90
            for k in 0..<frames {
                let u = Double(k) / Double(frames - 1)
                let yaw = 2 * .pi * (u + 0.04 * sin(6 * .pi * u))
                let v = PFView(yaw: yaw, pitch: pitch, roll: roll, mirrored: mirrored)
                let s = sample(noisy(v.project(joints), sigma: 0.04 * v.scale, aspect: v.aspect, drop: 0.02, rng: &rng), t: Double(k) / 30)
                let st = d.update(s, hand: side, at: Double(k) / 30)
                if st != last, st != .unknown, last != .unknown || flips > 0 { flips += 1 }
                if st != .unknown { last = st }
                if v.normalZ < -0.5 { awayFrames += 1; if d.attending { awayAttendingFrames += 1 } }
            }
            // Esperado: palma → costas → palma = 2 trocas.
            totalFlips += flips
            if flips > 2 { extraFlips += flips - 2 }
            if flips < 2 { missedTurns += 1 }
            // Parada DE LADO 2 s com tremor de ±10°: não pode piscar entre palma e costas.
            var e = PalmFacingDetector(); e.mirrored = mirrored; e.imageAspect = 16.0 / 9.0
            var seen = Set<PalmFacing>()
            for k in 0..<60 {
                let v = PFView(yaw: .pi / 2 + rng.uniform(-0.17, 0.17), pitch: pitch, roll: roll, mirrored: mirrored)
                let s = sample(noisy(v.project(joints), sigma: 0.04 * v.scale, aspect: v.aspect, drop: 0.02, rng: &rng), t: Double(k) / 30)
                seen.insert(e.update(s, hand: side, at: Double(k) / 30))
            }
            if seen.contains(.towardCamera) && seen.contains(.away) { edgeFlicker += 1 }
        }
        print("— Sequências: \(runs) mãos girando uma volta inteira em 3 s (ruído 0,04 palma):")
        print("  trocas extras (pisca) \(extraFlips) em \(totalFlips) trocas; voltas não vistas \(missedTurns)")
        print("  quadros de costas (normal < −0,5) com attending=true: \(awayAttendingFrames) de \(awayFrames) (\(String(format: "%.2f%%", 100 * Double(awayAttendingFrames) / Double(max(awayFrames, 1)))))")
        print("  parada de lado 2 s com tremor ±10°: piscou entre palma e costas em \(edgeFlicker) de \(runs)")
        check(Double(extraFlips) / Double(max(runs, 1)) < 0.02, "pisca demais na volta")
        check(Double(edgeFlicker) / Double(max(runs, 1)) < 0.05, "pisca demais de lado")
    }
}
