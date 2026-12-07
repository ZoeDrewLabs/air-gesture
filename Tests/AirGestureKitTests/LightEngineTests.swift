@testable import AirGestureKit
import CoreGraphics
import XCTest

/// Fase 6: modo econômico (regulador térmico, histerese de fps, recorte, varredura de 2 mãos) e cache dos ímãs.
final class LightEngineTests: XCTestCase {

    // MARK: Regulador térmico

    func testThermalCapTable() {
        XCTAssertEqual(ThermalGovernor.cap(thermal: .nominal, lowPower: false, economy: true), 60)
        XCTAssertEqual(ThermalGovernor.cap(thermal: .fair, lowPower: false, economy: true), 30)
        XCTAssertEqual(ThermalGovernor.cap(thermal: .serious, lowPower: false, economy: true), 15)
        XCTAssertEqual(ThermalGovernor.cap(thermal: .critical, lowPower: false, economy: true), 15)
    }

    func testLowPowerCapsAt30() {
        XCTAssertEqual(ThermalGovernor.cap(thermal: .nominal, lowPower: true, economy: true), 30)
        XCTAssertEqual(ThermalGovernor.cap(thermal: .serious, lowPower: true, economy: true), 15)
    }

    func testEconomyOffNeverThrottles() {
        for l in ThermalLevel.allCases {
            for lp in [false, true] { XCTAssertEqual(ThermalGovernor.cap(thermal: l, lowPower: lp, economy: false), 60) }
        }
    }

    func testThermalCapIsMonotonic() {
        var last = Int.max
        for l in ThermalLevel.allCases {
            let c = ThermalGovernor.cap(thermal: l, lowPower: false, economy: true)
            XCTAssertLessThanOrEqual(c, last)
            last = c
        }
    }

    func testThermalLevelFromProcessInfo() {
        XCTAssertEqual(ThermalLevel(.nominal), .nominal)
        XCTAssertEqual(ThermalLevel(.critical), .critical)
        XCTAssertTrue(ThermalLevel.fair < .serious)
    }

    // MARK: Histerese de fps

    func testRateGoesUpImmediately() {
        var r = AdaptiveFrameRate(start: 15)
        XCTAssertEqual(r.update(demand: .active, cap: 60, at: 0), 60)
    }

    func testRateGoesDownOnlyAfterHold() {
        var r = AdaptiveFrameRate(start: 60)
        XCTAssertEqual(r.update(demand: .idle, cap: 60, at: 0), 60)
        XCTAssertEqual(r.update(demand: .idle, cap: 60, at: 1.4), 60)
        XCTAssertEqual(r.update(demand: .idle, cap: 60, at: 1.6), 30)    // um degrau por vez
        XCTAssertEqual(r.update(demand: .idle, cap: 60, at: 3.0), 30)
        XCTAssertEqual(r.update(demand: .idle, cap: 60, at: 4.7), 15)    // 30 → 15 depois de mais 3 s
    }

    func testShortPausesDoNotFlap() {
        // Mão para 1 s, volta, para 1 s, volta…: nunca sai dos 60.
        var r = AdaptiveFrameRate(start: 60)
        var t = 0.0
        for _ in 0..<20 {
            for _ in 0..<60 { XCTAssertEqual(r.update(demand: .watching, cap: 60, at: t), 60); t += 1.0 / 60 }
            XCTAssertEqual(r.update(demand: .active, cap: 60, at: t), 60); t += 1.0 / 60
        }
    }

    func testOscillatingDemandAtBoundaryChangesRateRarely() {
        // Demanda pulando ativo/observando a cada 0,5 s por 30 s: a taxa troca no máximo poucas vezes.
        var r = AdaptiveFrameRate(start: 60)
        var changes = 0, last = 60
        var t = 0.0
        while t < 30 {
            let d: FrameDemand = Int(t * 2) % 2 == 0 ? .active : .watching
            let f = r.update(demand: d, cap: 60, at: t)
            if f != last { changes += 1; last = f }
            t += 1.0 / 60
        }
        XCTAssertEqual(changes, 0)
    }

    func testThermalCapAppliesImmediately() {
        var r = AdaptiveFrameRate(start: 60)
        XCTAssertEqual(r.update(demand: .active, cap: 15, at: 0), 15)
        XCTAssertEqual(r.update(demand: .active, cap: 60, at: 0.1), 60)   // esfriou: sobe na hora
    }

    func testRateNeverAboveCapOrOffTier() {
        var r = AdaptiveFrameRate()
        var t = 0.0
        let demands: [FrameDemand] = [.idle, .watching, .active]
        for i in 0..<2000 {
            let cap = [60, 30, 15, 45][i / 97 % 4]
            let f = r.update(demand: demands[i / 37 % 3], cap: cap, at: t)
            XCTAssertLessThanOrEqual(f, AdaptiveFrameRate.snap(cap))
            XCTAssertTrue(AdaptiveFrameRate.tiers.contains(f))
            t += 1.0 / 60
        }
    }

    // MARK: Portão de quadros

    func testGateHalvesA60CameraAt30() {
        var g = FrameGate()
        var admitted = 0
        for i in 0..<120 { if g.admit(at: Double(i) / 60, fps: 30) { admitted += 1 } }
        XCTAssertEqual(admitted, 60)
    }

    func testGateAt15() {
        var g = FrameGate()
        var admitted = 0
        for i in 0..<120 { if g.admit(at: Double(i) / 60, fps: 15) { admitted += 1 } }
        XCTAssertEqual(admitted, 30)
    }

    func testGateSpeedsUpWithoutWaitingOldSchedule() {
        var g = FrameGate()
        XCTAssertTrue(g.admit(at: 0, fps: 15))
        XCTAssertFalse(g.admit(at: 1.0 / 60, fps: 15))
        XCTAssertTrue(g.admit(at: 2.0 / 60, fps: 60))   // subiu para 60: o próximo quadro já passa
        XCTAssertTrue(g.admit(at: 3.0 / 60, fps: 60))
    }

    // MARK: Recorte e varredura

    func testRegionFollowsHandAndClamps() throws {
        var r = HandRegion()
        r.follow([CGPoint(x: 0.95, y: 0.95), CGPoint(x: 0.99, y: 0.99), CGPoint(x: 0.97, y: 0.93), CGPoint(x: 0.92, y: 0.98)])
        let b = try XCTUnwrap(r.box)
        XCTAssertGreaterThanOrEqual(b.minX, 0); XCTAssertLessThanOrEqual(b.maxX, 1.0001)
        XCTAssertGreaterThanOrEqual(b.width, r.minSide - 1e-6)
        XCTAssertTrue(b.contains(CGPoint(x: 0.95, y: 0.95)))
    }

    func testRegionPointMapping() {
        let roi = CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
        XCTAssertEqual(HandRegion.toImage(CGPoint(x: 0.5, y: 0.5), region: roi), CGPoint(x: 0.75, y: 0.5))
    }

    func testCoordinateProbeDecidesRelative() {
        var p = RegionCoordinateProbe()
        let roi = CGRect(x: 0.5, y: 0.5, width: 0.4, height: 0.4)
        // Pulso visto em (0.7, 0.7); o Vision devolve (0.5, 0.5) relativo à região = (0.7, 0.7).
        let got = p.resolve(raw: CGPoint(x: 0.5, y: 0.5), region: roi, lastFull: CGPoint(x: 0.7, y: 0.7))
        XCTAssertEqual(p.relative, true)
        XCTAssertEqual(got.x, 0.7, accuracy: 1e-9)
    }

    func testCoordinateProbeDecidesFullImage() {
        var p = RegionCoordinateProbe()
        let roi = CGRect(x: 0.5, y: 0.5, width: 0.4, height: 0.4)
        let got = p.resolve(raw: CGPoint(x: 0.71, y: 0.69), region: roi, lastFull: CGPoint(x: 0.7, y: 0.7))
        XCTAssertEqual(p.relative, false)
        XCTAssertEqual(got, CGPoint(x: 0.71, y: 0.69))
    }

    func testEngineDisabledIsLegacy() {
        var e = LightEngine()
        e.enabled = false
        for i in 0..<10 {
            let p = e.plan(at: Double(i) / 60, demand: .idle, cap: 15)
            XCTAssertEqual(p, LightPlan(process: true, maxHands: 2, region: HandRegion.full, scan: false, fps: 60))
        }
    }

    func testEngineOneHandWithRegionAndPeriodicTwoHandScan() {
        var e = LightEngine()
        let hand = [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.45, y: 0.55), CGPoint(x: 0.42, y: 0.48)]
        var t = 0.0
        var oneHand = 0, scans = 0, frames = 0
        while t < 5 {
            let p = e.plan(at: t, demand: .active, cap: 60)
            if p.process {
                frames += 1
                if p.maxHands == 1 { oneHand += 1; XCTAssertNotEqual(p.region, HandRegion.full) }
                if p.scan { scans += 1; XCTAssertEqual(p.maxHands, 2); XCTAssertEqual(p.region, HandRegion.full) }
                e.observed(p, hands: 1, controlled: hand, wrist: hand[0], at: t)
            }
            t += 1.0 / 60
        }
        XCTAssertEqual(scans, 5)                       // 1×/s
        XCTAssertGreaterThan(oneHand, frames * 9 / 10)
    }

    func testSecondHandKeepsTwoHandsForHold() {
        var e = LightEngine()
        let hand = [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.45, y: 0.55), CGPoint(x: 0.42, y: 0.48)]
        let p0 = e.plan(at: 0, demand: .active, cap: 60)   // primeira = varredura
        XCTAssertTrue(p0.scan)
        e.observed(p0, hands: 2, controlled: hand, wrist: hand[0], at: 0)
        let p1 = e.plan(at: 0.5, demand: .active, cap: 60)
        XCTAssertEqual(p1.maxHands, 2)
        XCTAssertEqual(p1.region, HandRegion.full)
        e.observed(p1, hands: 1, controlled: hand, wrist: hand[0], at: 0.5)
        let p2 = e.plan(at: 2.5, demand: .active, cap: 60)
        XCTAssertTrue(p2.maxHands == 1 || p2.scan)
    }

    func testNoLockedHandUsesTwoHandsFullFrame() {
        var e = LightEngine()
        _ = e.plan(at: 0, demand: .idle, cap: 60)
        let p = e.plan(at: 0.2, demand: .idle, cap: 60)
        XCTAssertEqual(p.maxHands, 2)
        XCTAssertEqual(p.region, HandRegion.full)
    }

    // MARK: Cache dos ímãs

    func testSnapCacheReusesRowWhileInside() {
        var c = SnapReadCache()
        let row = UIRowLocator.Row(items: [CGRect(x: 0, y: 0, width: 100, height: 20), CGRect(x: 0, y: 20, width: 100, height: 20)],
                                   titles: ["a", "b"], vertical: true)
        XCTAssertEqual(c.rowDecision(at: CGPoint(x: 10, y: 10), t: 0), .read)
        c.rowRequested(at: 0)
        c.storeRow(row, at: 0, took: 0.01)
        XCTAssertEqual(c.rowDecision(at: CGPoint(x: 50, y: 30), t: 0.5), .cached)
        XCTAssertEqual(c.rowDecision(at: CGPoint(x: 500, y: 300), t: 0.1), .skip)   // limite de taxa
        XCTAssertEqual(c.rowDecision(at: CGPoint(x: 500, y: 300), t: 0.5), .read)
        XCTAssertEqual(c.rowDecision(at: CGPoint(x: 50, y: 30), t: 2.0), .read)     // velha
        c.invalidate()
        XCTAssertEqual(c.rowDecision(at: CGPoint(x: 50, y: 30), t: 0.5), .read)
    }

    func testSnapCacheBacksOffOnSlowRead() {
        var c = SnapReadCache()
        c.rowRequested(at: 0)
        c.storeRow(nil, at: 0, took: 0.6)
        XCTAssertEqual(c.rowDecision(at: .zero, t: 1.0), .skip)
        XCTAssertEqual(c.rowDecision(at: .zero, t: 2.1), .read)
    }

    func testSnapCacheWindowRereadsNearEdges() {
        var c = SnapReadCache()
        let w = ResizableWindowHit(pid: 1, windowNumber: 2, frame: CGRect(x: 0, y: 0, width: 800, height: 600), isOwn: false)
        c.windowRequested(at: 0)
        c.storeWindow(w, at: 0)
        XCTAssertEqual(c.windowDecision(at: CGPoint(x: 400, y: 300), t: 0.5), .cached)
        XCTAssertEqual(c.windowDecision(at: CGPoint(x: 795, y: 595), t: 0.5), .read)  // canto: sempre fresco
    }
}
