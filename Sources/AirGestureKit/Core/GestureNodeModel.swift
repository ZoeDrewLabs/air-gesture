import CoreGraphics
import Foundation

// MARK: - Aprendizado dos 16 nós (02/12/2026, pedido dela: "aprender com as simulações e continuar aprendendo no dia a dia")
//
// 16 NÓS (pedido dela, 02/12/2026 à noite, "nas simulações dela ficou melhor" que 11): um na PALMA e 3 em cada dedo —
// BASE, FALANGE DO MEIO e PONTA (no polegar: MP, IP e ponta). Cada dedo tem um classificador próprio (regressão
// logística) que decide ESTICADO × DOBRADO. Medidas de cada dedo (em palmas, independentes de distância e giro):
//   1. ponta → palma   2. meio → palma   3. ponta → meio   4. dobra no meio (base→meio × meio→ponta)
//   5. dobra na base (palma→base × base→meio)   6. ponta→palma ÷ meio→palma   7. ponta → meio do indicador
//   8. ponta → base   9. retidão (ponta→base ÷ caminho base→meio→ponta)   10. ponta → base do indicador
//
// • BASE: pesos treinados por `Tests/GestureNodeTrain.swift` com dezenas de milhares de mãos 3D simuladas (pessoas,
//   giros, tremor e erros do Vision diferentes) → `Services/GestureNodeWeights.swift` (gerado; não editar à mão).
// • DIA A DIA (`NodeLearner`): quando um gesto dela dá certo (clique apontando, rolagem, palma = F3, punho, 4 dedos,
//   zoom de 2 mãos), os quadros do último meio segundo viram exemplos com o rótulo certo e o modelo dá um passo
//   pequeno na direção da mão DELA. O que ele aprende fica num "ajuste" separado da base, puxado de volta para zero
//   aos poucos (não deriva), salvo em ~/Library/Application Support/NOAH/air-gesture-aprendizado.json (só números,
//   nenhuma imagem). Apagar o arquivo = volta à base. Chave `NOAHGestureLearn = NO` desliga o aprendizado diário.

enum Finger: Int, CaseIterable, Sendable {
    case thumb, index, middle, ring, little

    var base: HandJoint {
        switch self {
        case .thumb: .thumbMP
        case .index: .indexMCP
        case .middle: .middleMCP
        case .ring: .ringMCP
        case .little: .littleMCP
        }
    }

    var mid: HandJoint {
        switch self {
        case .thumb: .thumbIP
        case .index: .indexPIP
        case .middle: .middlePIP
        case .ring: .ringPIP
        case .little: .littlePIP
        }
    }

    var tip: HandJoint {
        switch self {
        case .thumb: .thumbTip
        case .index: .indexTip
        case .middle: .middleTip
        case .ring: .ringTip
        case .little: .littleTip
        }
    }
}

enum NodeFeatures {
    static let count = 10

    /// Os 16 nós desenhados e usados: palma + (base, meio, ponta) de cada dedo.
    static let joints: [HandJoint] = Finger.allCases.flatMap { [$0.base, $0.mid, $0.tip] }

    static func cosine(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
        let ax = Double(b.x - a.x), ay = Double(b.y - a.y), bx = Double(c.x - b.x), by = Double(c.y - b.y)
        let na = hypot(ax, ay), nb = hypot(bx, by)
        return na > 1e-6 && nb > 1e-6 ? (ax * bx + ay * by) / (na * nb) : 0
    }

    /// Medidas de um dedo pelos 16 nós (nil se faltar nó).
    static func finger(_ s: HandSample, _ f: Finger) -> [Double]? {
        guard let palm = s.palmNode, let size = s.palmSize, size > 0.005, let bn = s.p(f.base),
              let m = s.p(f.mid), let t = s.p(f.tip), let im = s.p(.indexPIP), let ib = s.p(.indexMCP) else { return nil }
        let sz = Double(size)
        let tp = Double(HandSample.distance(t, palm)) / sz
        let mp = Double(HandSample.distance(m, palm)) / sz
        let tm = Double(HandSample.distance(t, m)) / sz
        let bendMid = cosine(bn, m, t)
        let bendBase = cosine(palm, bn, m)
        let ratio = tp / max(mp, 0.05)
        let toIndexMid = Double(HandSample.distance(t, im)) / sz
        let tb = Double(HandSample.distance(t, bn)) / sz
        let path = Double(HandSample.distance(m, bn) + HandSample.distance(t, m)) / sz
        let straight = path > 1e-6 ? tb / path : 0
        let toIndexBase = Double(HandSample.distance(t, ib)) / sz
        // Polegar: a distância da falange do meio até a palma muda muito de pessoa para pessoa (a junta salta ou não)
        // e enganava o modelo (polegar recolhido lido como aberto); para ele não entram meio→palma nem a razão.
        if f == .thumb { return [tp, 0, tm, bendMid, bendBase, 0, toIndexMid, tb, straight, toIndexBase] }
        return [tp, mp, tm, bendMid, bendBase, min(ratio, 4), toIndexMid, tb, straight, toIndexBase]
    }
}

/// Um classificador logístico (pesos já na escala padronizada).
struct NodeLogistic: Sendable, Codable, Equatable {
    var mean: [Double]
    var std: [Double]
    var w: [Double]
    var b: Double

    func z(_ x: [Double], delta: NodeLogistic.Delta? = nil) -> Double {
        var s = b + (delta?.b ?? 0)
        for i in 0..<w.count {
            let xi = (x[i] - mean[i]) / max(std[i], 1e-6)
            s += (w[i] + (delta?.w[i] ?? 0)) * xi
        }
        return s
    }

    func prob(_ x: [Double], delta: Delta? = nil) -> Double { 1 / (1 + exp(-z(x, delta: delta))) }

    func standardized(_ x: [Double]) -> [Double] { (0..<x.count).map { (x[$0] - mean[$0]) / max(std[$0], 1e-6) } }

    /// Ajuste aprendido no dia a dia (somado aos pesos da base).
    struct Delta: Sendable, Codable, Equatable {
        var w: [Double]
        var b: Double
        static func zero(_ n: Int) -> Delta { Delta(w: Array(repeating: 0, count: n), b: 0) }
        func dot(_ xs: [Double]) -> Double { var s = b; for i in 0..<min(w.count, xs.count) { s += w[i] * xs[i] }; return s }
    }
}

/// O modelo dos 5 dedos: base (simulações) + ajuste dela (dia a dia).
enum NodeFingerModel {
    /// Probabilidade de o dedo estar ESTICADO (nil = faltou nó). Modelo dela (retreinado no Mac) ou a base de fábrica,
    /// mais o ajuste fino desde o último retreino.
    static func prob(_ s: HandSample, _ f: Finger) -> Double? {
        guard let x = NodeFeatures.finger(s, f) else { return nil }
        let m = NodeLearner.shared.fingerModel(f)
        return m.prob(x, delta: NodeLearner.shared.delta(f))
    }
}

/// Aprendizado do dia a dia. Seguro entre threads (trava própria); grava e retreina fora da Main (fila `.utility`).
///
/// Duas velocidades:
/// 1. AJUSTE FINO (na hora): cada gesto confirmado dá um passo pequeno num ajuste somado ao modelo.
/// 2. RETREINO (a cada `retrainEvery` exemplos novos, em segundo plano): o simulador de mãos (`GestureHandSimulator`)
///    gera mãos novas de pessoas variadas + a vida normal, junta com TODOS os exemplos reais guardados dela (peso
///    `ownWeight`) e treina os classificadores de novo. O modelo novo só entra se não piorar nas pessoas simuladas de
///    conferência (nenhum downgrade) e acertar mais nos exemplos dela; aí o ajuste fino volta a zero.
final class NodeLearner: @unchecked Sendable {
    static let shared = NodeLearner()

    /// Passo de cada exemplo e puxão de volta para o modelo (por exemplo).
    var rate = 0.03
    var decay = 0.002
    /// Teto do ajuste por peso (o dia a dia afina, não reescreve).
    var maxDelta = 2.0
    /// Exemplos novos entre retreinos; exemplos guardados por dedo / da intenção; peso dos exemplos dela no retreino.
    var retrainEvery = 150
    var keepPerFinger = 3000
    var keepIntent = 4000
    var ownWeight = 3
    /// Mãos simuladas em cada retreino no Mac.
    var simHands = 8000

    private let lock = NSLock()
    private var deltas: [NodeLogistic.Delta] = Finger.allCases.map { _ in .zero(NodeFeatures.count) }
    private var intentDelta: NodeLogistic.Delta = .zero(IntentFeatures.count)
    private var intentLearned = 0
    private var learned = 0
    private var unsaved = 0
    private var sinceRetrain = 0
    private var retraining = false
    private var retrains = 0
    // Zooms (02/12/2026, regra dela: todo treino por simulação vai para o ML do app): valores pessoais achados pelo
    // retreino com o simulador de zoom do app, e como ELA faz (velocidade das mãos, tempo de abrir os dedos).
    private var personalZoom: ZoomTuning?
    private var zoomSpeeds: [Double] = [], openTimes: [Double] = []
    private var zoomGen = 0
    // Funções (cursor do dia a dia, círculo, deslizes, 4 dedos, toque, inclinação): treino pessoal 1×/dia.
    private var personalFunctions: FunctionTuning?
    private var functionsTrainedAt: Date?
    /// Fração das simulações de fábrica usada no retreino do aparelho (0,02 = 6 mil no dia a dia, 2 mil nas outras).
    var functionScale = 0.02
    private var personalFingers: [NodeLogistic]?
    private var personalIntent: NodeMLP?
    /// Exemplos reais dela (só números: as medidas dos nós e o rótulo).
    private var fingerExamples: [[Example]] = Finger.allCases.map { _ in [] }
    private var intentExamples: [Example] = []
    private var url: URL?
    private var enabled = false
    private let io = DispatchQueue(label: "noah.airgesture.learner", qos: .utility)

    struct Example: Codable, Sendable { var x: [Double]; var y: Double }

    struct Saved: Codable {
        var version = 3; var learned: Int; var deltas: [NodeLogistic.Delta]
        var intent: NodeLogistic.Delta?; var intentLearned: Int?
        var fingerExamples: [[Example]]?; var intentExamples: [Example]?
        var personalFingers: [NodeLogistic]?; var personalIntent: NodeMLP?; var retrains: Int?
        var personalZoom: ZoomTuning?; var zoomSpeeds: [Double]?; var openTimes: [Double]?
        var personalFunctions: FunctionTuning?; var functionsTrainedAt: Date?
    }

    /// Liga o aprendizado diário e carrega o que já aprendeu (o app chama ao abrir; os testes não).
    func enable(at url: URL) {
        lock.lock(); defer { lock.unlock() }
        self.url = url; enabled = true
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        // Medidas de outro tamanho (ex.: arquivo dos 11 nós) não servem: começa do modelo de fábrica.
        if s.deltas.count == Finger.allCases.count, s.deltas.allSatisfy({ $0.w.count == NodeFeatures.count }) {
            deltas = s.deltas; learned = s.learned
        }
        if let i = s.intent, i.w.count == IntentFeatures.count { intentDelta = i; intentLearned = s.intentLearned ?? 0 }
        if let fe = s.fingerExamples, fe.count == Finger.allCases.count,
           fe.allSatisfy({ $0.allSatisfy { $0.x.count == NodeFeatures.count } }) { fingerExamples = fe }
        if let ie = s.intentExamples, ie.allSatisfy({ $0.x.count == IntentFeatures.count }) { intentExamples = ie }
        if let pf = s.personalFingers, pf.count == Finger.allCases.count, pf.allSatisfy({ $0.w.count == NodeFeatures.count }) {
            personalFingers = pf
        }
        if let pi = s.personalIntent, pi.mean.count == IntentFeatures.count { personalIntent = pi }
        retrains = s.retrains ?? 0
        personalZoom = s.personalZoom; zoomSpeeds = s.zoomSpeeds ?? []; openTimes = s.openTimes ?? []
        zoomGen += 1
        personalFunctions = s.personalFunctions; functionsTrainedAt = s.functionsTrainedAt
    }

    /// Valores das funções em uso (pessoais depois de um retreino; senão os de fábrica).
    func functionTuning() -> FunctionTuning {
        lock.lock(); defer { lock.unlock() }
        return (enabled ? personalFunctions : nil) ?? GestureFunctionWeights.tuning
    }

    /// Treina as funções agora (testes e o botão de retreino); normalmente roda sozinho 1×/dia no retreino.
    func retrainFunctionsNow(base: VirtualMouseConfig) -> [String] {
        io.sync { trainFunctions(base: base) }
    }

    private func trainFunctions(base: VirtualMouseConfig) -> [String] {
        lock.lock(); let scale = functionScale; lock.unlock()
        var b = base
        FunctionTrainer.apply(functionTuning(), to: &b)
        tuneQuiet = true
        let r = FunctionTrainer.train(from: b, scale: scale, parallel: false)
        lock.lock()
        personalFunctions = r.tuning; functionsTrainedAt = Date()
        let snapshot = snapshotLocked(); let u = url
        lock.unlock()
        if let u { Self.write(snapshot, to: u) }
        return r.report
    }

    /// Valores dos zooms em uso (pessoais depois de um retreino aceito; senão os de fábrica).
    func zoomTuning() -> (ZoomTuning, Int) {
        lock.lock(); defer { lock.unlock() }
        return ((enabled ? personalZoom : nil) ?? GestureZoomWeights.tuning, zoomGen)
    }

    /// Uso real: velocidade com que ela abriu/juntou as mãos numa sessão de zoom (palmas/s).
    func noteZoomSpeed(_ v: Double) {
        guard v.isFinite, v > 0.2, v < 12 else { return }
        lock.lock(); guard enabled else { lock.unlock(); return }
        zoomSpeeds.append(v); if zoomSpeeds.count > 200 { zoomSpeeds.removeFirst(zoomSpeeds.count - 200) }
        let r = afterChangeLocked(); lock.unlock(); dispatch(r.0, retrain: r.1)
    }

    /// Uso real: quanto tempo ela leva para abrir os dedos depois da pinça (zoom + de uma mão), em s.
    func noteSpreadOpen(_ s: Double) {
        guard s.isFinite, s > 0.02, s < 1 else { return }
        lock.lock(); guard enabled else { lock.unlock(); return }
        openTimes.append(s); if openTimes.count > 200 { openTimes.removeFirst(openTimes.count - 200) }
        let r = afterChangeLocked(); lock.unlock(); dispatch(r.0, retrain: r.1)
    }

    var examplesLearned: Int { lock.lock(); defer { lock.unlock() }; return learned }
    var intentExamplesCount: Int { lock.lock(); defer { lock.unlock() }; return intentLearned }
    var retrainCount: Int { lock.lock(); defer { lock.unlock() }; return retrains }

    func fingerModel(_ f: Finger) -> NodeLogistic {
        lock.lock(); defer { lock.unlock() }
        return (enabled ? personalFingers?[f.rawValue] : nil) ?? GestureNodeWeights.fingers[f.rawValue]
    }

    func intentModel() -> NodeMLP {
        lock.lock(); defer { lock.unlock() }
        return (enabled ? personalIntent : nil) ?? GestureNodeWeights.intent
    }

    func delta(_ f: Finger) -> NodeLogistic.Delta? {
        lock.lock(); defer { lock.unlock() }
        return enabled ? deltas[f.rawValue] : nil
    }

    func intent() -> NodeLogistic.Delta? {
        lock.lock(); defer { lock.unlock() }
        return enabled ? intentDelta : nil
    }

    /// Esquece tudo o que aprendeu no dia a dia (volta à base de fábrica das simulações).
    func reset() {
        lock.lock()
        deltas = Finger.allCases.map { _ in .zero(NodeFeatures.count) }; learned = 0; unsaved = 0
        intentDelta = .zero(IntentFeatures.count); intentLearned = 0
        fingerExamples = Finger.allCases.map { _ in [] }; intentExamples = []
        personalFingers = nil; personalIntent = nil; retrains = 0; sinceRetrain = 0
        personalZoom = nil; zoomSpeeds = []; openTimes = []; zoomGen += 1
        personalFunctions = nil; functionsTrainedAt = nil
        let u = url
        lock.unlock()
        if let u { io.async { try? FileManager.default.removeItem(at: u) } }
    }

    private func snapshotLocked() -> Saved {
        Saved(learned: learned, deltas: deltas, intent: intentDelta, intentLearned: intentLearned,
              fingerExamples: fingerExamples, intentExamples: intentExamples,
              personalFingers: personalFingers, personalIntent: personalIntent, retrains: retrains,
              personalZoom: personalZoom, zoomSpeeds: zoomSpeeds, openTimes: openTimes,
              personalFunctions: personalFunctions, functionsTrainedAt: functionsTrainedAt)
    }

    /// Depois de mudar algo (com a trava): grava a cada 30 e retreina a cada `retrainEvery`.
    private func afterChangeLocked() -> (Saved?, Bool) {
        unsaved += 1; sinceRetrain += 1
        let save = unsaved >= 30
        if save { unsaved = 0 }
        let retrain = sinceRetrain >= retrainEvery && !retraining
        if retrain { sinceRetrain = 0; retraining = true }
        return (save ? snapshotLocked() : nil, retrain)
    }

    private func dispatch(_ snapshot: Saved?, retrain: Bool) {
        let u = url
        if let snapshot, let u { io.async { Self.write(snapshot, to: u) } }
        if retrain { io.async { [self] in runRetrain() } }
    }

    /// Um exemplo confirmado: `labels[f]` = true esticado, false dobrado, nil = não se sabe (não aprende esse dedo).
    /// Devolve quantos dedos ajustou.
    @discardableResult
    func learn(_ s: HandSample, labels: [Finger: Bool]) -> Int {
        lock.lock()
        guard enabled else { lock.unlock(); return 0 }
        var touched = 0
        for (f, y) in labels {
            guard let x = NodeFeatures.finger(s, f) else { continue }
            let base = personalFingers?[f.rawValue] ?? GestureNodeWeights.fingers[f.rawValue]
            var d = deltas[f.rawValue]
            let p = base.prob(x, delta: d)
            let target = y ? 1.0 : 0.0
            let err = p - target
            let xs = base.standardized(x)
            for i in 0..<d.w.count {
                d.w[i] -= rate * err * xs[i] + decay * d.w[i]
                d.w[i] = min(max(d.w[i], -maxDelta), maxDelta)
            }
            d.b -= rate * err + decay * d.b
            d.b = min(max(d.b, -maxDelta), maxDelta)
            deltas[f.rawValue] = d
            fingerExamples[f.rawValue].append(Example(x: x, y: target))
            if fingerExamples[f.rawValue].count > keepPerFinger { fingerExamples[f.rawValue].removeFirst() }
            touched += 1
        }
        var out: (Saved?, Bool) = (nil, false)
        if touched > 0 { learned += 1; out = afterChangeLocked() }
        lock.unlock()
        dispatch(out.0, retrain: out.1)
        return touched
    }

    /// Um exemplo de GESTO (true) ou de mão fazendo outra coisa (false). `weight` < 1 para exemplos menos certos
    /// (autoaprendizado com os quadros em que o modelo já tinha muita certeza).
    func learnIntent(_ s: HandSample, isGesture: Bool, weight: Double = 1) {
        guard let x = IntentFeatures.of(s) else { return }
        lock.lock()
        guard enabled else { lock.unlock(); return }
        let m = personalIntent ?? GestureNodeWeights.intent
        var d = intentDelta
        let xs = m.standardized(x)
        let p = 1 / (1 + exp(-(m.z(x) + d.dot(xs))))
        let err = (p - (isGesture ? 1 : 0)) * weight
        for i in 0..<d.w.count {
            d.w[i] -= rate * err * xs[i] + decay * d.w[i]
            d.w[i] = min(max(d.w[i], -maxDelta), maxDelta)
        }
        d.b -= rate * err + decay * d.b
        d.b = min(max(d.b, -maxDelta), maxDelta)
        intentDelta = d; intentLearned += 1
        if weight >= 0.99 || intentExamples.count < keepIntent / 2 {   // autoaprendizado não enche a memória
            intentExamples.append(Example(x: x, y: isGesture ? 1 : 0))
            if intentExamples.count > keepIntent { intentExamples.removeFirst() }
        }
        let out = afterChangeLocked()
        lock.unlock()
        dispatch(out.0, retrain: out.1)
    }

    /// Grava agora (ao desligar o Air Gesture).
    func flush() {
        lock.lock()
        let snapshot = snapshotLocked(); let u = url; let go = enabled && unsaved > 0
        unsaved = 0
        lock.unlock()
        if go, let u { io.async { Self.write(snapshot, to: u) } }
    }

    /// Retreina agora (testes / "Noah, treina o Air Gesture"). Bloqueia até acabar; devolve o relatório.
    @discardableResult
    func retrainNow() -> String {
        io.sync {}   // espera um retreino automático que já estava na fila
        lock.lock()
        if retraining { lock.unlock(); return "já está retreinando" }
        retraining = true
        lock.unlock()
        return io.sync { runRetrain() }
    }

    /// O retreino em si (na fila `io`).
    @discardableResult
    private func runRetrain() -> String {
        lock.lock()
        let fe = fingerExamples, ie = intentExamples, seed = UInt64(learned &* 7919 &+ intentLearned &+ retrains)
        let curFingers = personalFingers ?? GestureNodeWeights.fingers
        let curIntent = personalIntent ?? GestureNodeWeights.intent
        let n = simHands
        let zCur = personalZoom ?? GestureZoomWeights.tuning, zs = zoomSpeeds, ot = openTimes
        lock.unlock()
        let report = HandModelTrainer.retrain(simHands: n, seed: seed, fingerExamples: fe, intentExamples: ie, ownWeight: ownWeight,
                                              current: (curFingers, curIntent))
        // Zooms: as mesmas cenas do trainer (timeline do editor, PDF, Fotos, mãos fazendo outra coisa, cliques), com
        // metade das pessoas na velocidade DELA. Só troca o que não piorar.
        let z = ZoomTrainer.search(current: zCur, budget: max(n / 2, 1500), seed: seed &+ 313, herSpeeds: zs, herOpenTimes: ot)
        let zoomChanged = z.tuning != zCur
        lock.lock()
        retraining = false
        var accepted = false
        if let nf = report.fingers { personalFingers = nf; deltas = Finger.allCases.map { _ in .zero(NodeFeatures.count) }; accepted = true }
        if let ni = report.intent { personalIntent = ni; intentDelta = .zero(IntentFeatures.count); accepted = true }
        if zoomChanged { personalZoom = z.tuning; zoomGen += 1; accepted = true }
        if accepted { retrains += 1 }
        let snapshot = snapshotLocked(); let u = url
        lock.unlock()
        if let u { Self.write(snapshot, to: u) }
        var text = report.text + " | zoom (" + (zoomChanged ? "aceito" : "mantido") + "): " + z.after.text
        // Funções: 1×/dia (a busca é maior), partindo dos valores em uso; vale ao religar o Air Gesture.
        lock.lock(); let due = enabled && (functionsTrainedAt.map { Date().timeIntervalSince($0) > 20 * 3600 } ?? true); lock.unlock()
        if due { text += " | funções: " + trainFunctions(base: VirtualMouseConfig.fromDefaults()).joined(separator: " · ") }
        Self.onRetrain?(text)
        return text
    }

    /// Avisado (fora da Main) a cada retreino, com o resumo — o tracker escreve no log do Air Gesture.
    nonisolated(unsafe) static var onRetrain: (@Sendable (String) -> Void)?

    private static func write(_ s: Saved, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: url, options: .atomic) }
    }
}

/// Rótulos que um gesto CONFIRMADO dá a cada dedo (o que a pose tem que ser para aquele gesto ter funcionado).
enum NodeConfirm {
    static func labels(for pose: HandPose) -> [Finger: Bool] {
        switch pose {
        case .openPalm5: [.thumb: true, .index: true, .middle: true, .ring: true, .little: true]
        case .fourFingersTrackpad: [.thumb: false, .index: true, .middle: true, .ring: true, .little: true]
        case .twoFingersScroll: [.index: true, .middle: true, .ring: false, .little: false]
        case .singlePointer: [.index: true, .middle: false, .ring: false, .little: false]
        case .fist: [.index: false, .middle: false, .ring: false, .little: false]
        case .other: [:]
        }
    }

    /// Polegar + indicador (zoom de 2 mãos).
    static let thumbIndex: [Finger: Bool] = [.thumb: true, .index: true, .middle: false, .ring: false, .little: false]
}

// MARK: - É GESTO ou é a vida normal? (02/12/2026, pedido dela)
//
// Uma rede pequena (14 medidas → 16 neurônios → 1) treinada por `Tests/GestureNodeTrain.swift` com pessoas
// simuladas fazendo gestos E fazendo outras coisas: digitando, segurando xícara, bebendo água, segurando o celular
// (gravando com uma mão e gesticulando com a outra), isqueiro, fumando, mexendo no cabelo. No dia a dia, os gestos
// que dão certo ensinam "é gesto" e os quadros em que a rede já tem muita certeza de "não é" reforçam o "não é" (com
// peso pequeno). O ajuste diário é uma camada somada à rede, puxada de volta para zero aos poucos (`NodeLearner`).
enum IntentFeatures {
    static let count = 17

    static func of(_ s: HandSample, fingers models: [NodeLogistic] = GestureNodeWeights.fingers) -> [Double]? {
        guard let palm = s.palmNode, let size = s.palmSize, size > 0.005 else { return nil }
        let sz = Double(size)
        var probs: [Double] = []
        for f in Finger.allCases {
            guard let x = NodeFeatures.finger(s, f) else { return nil }
            probs.append(models[f.rawValue].prob(x))
        }
        let tips: [HandJoint] = [.indexTip, .middleTip, .ringTip, .littleTip]
        let tp = tips.compactMap { s.p($0) }
        guard tp.count == 4, let mm = s.p(.middlePIP), let ip = s.p(.indexPIP), let lp = s.p(.littlePIP),
              let tt = s.p(.thumbTip), let it = s.p(.indexTip), let mt = s.p(.middleTip),
              let ib = s.p(.indexMCP), let lb = s.p(.littleMCP) else { return nil }
        let cx = tp.map(\.x).reduce(0, +) / 4, cy = tp.map(\.y).reduce(0, +) / 4
        let spread = tp.map { Double(hypot($0.x - cx, $0.y - cy)) }.reduce(0, +) / 4 / sz
        let ux = Double(mm.x - palm.x), uy = Double(mm.y - palm.y), un = max(hypot(ux, uy), 1e-6)
        let mids: [HandJoint] = [.indexPIP, .middlePIP, .ringPIP, .littlePIP]
        let midDist = mids.compactMap { s.p($0) }.map { Double(HandSample.distance($0, palm)) / sz }
        guard midDist.count == 4 else { return nil }
        return probs + [abs(Double(palm.x) - 0.5) * 2, Double(palm.y), sz, uy / un, spread,
                        Double(HandSample.distance(tt, it)) / sz, Double(HandSample.distance(tt, mt)) / sz,
                        midDist.reduce(0, +) / 4, Double(HandSample.distance(ip, lp)) / sz,
                        // 16 nós: pontas do indicador e do médio coladas (cigarro) × em V (rolagem); largura da
                        // palma pelas bases (mão de lado segurando algo); indicador+médio esticados juntos.
                        Double(HandSample.distance(it, mt)) / sz, Double(HandSample.distance(ib, lb)) / sz,
                        probs[1] * probs[2] * (1 - probs[3]) * (1 - probs[4])]
    }
}

/// Rede pequena: tanh na camada escondida, saída logística.
struct NodeMLP: Sendable, Equatable, Codable {
    var mean: [Double]
    var std: [Double]
    var w1: [[Double]]
    var b1: [Double]
    var w2: [Double]
    var b2: Double

    func standardized(_ x: [Double]) -> [Double] { (0..<x.count).map { (x[$0] - mean[$0]) / max(std[$0], 1e-6) } }

    func z(_ x: [Double]) -> Double {
        let xs = standardized(x)
        var out = b2
        for h in 0..<w1.count {
            var a = b1[h]
            for i in 0..<xs.count { a += w1[h][i] * xs[i] }
            out += w2[h] * tanh(a)
        }
        return out
    }
}

enum GestureIntentModel {
    /// Probabilidade de a mão estar FAZENDO GESTO (nil = faltou nó).
    static func prob(_ s: HandSample) -> Double? {
        guard let x = IntentFeatures.of(s) else { return nil }
        let m = NodeLearner.shared.intentModel()
        let d = NodeLearner.shared.intent()?.dot(m.standardized(x)) ?? 0
        return 1 / (1 + exp(-(m.z(x) + d)))
    }
}
