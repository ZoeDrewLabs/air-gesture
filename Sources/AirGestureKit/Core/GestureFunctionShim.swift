import Foundation

// App separado (02/12/2026): o aprendizado das FUNÇÕES do N.O.A.H. (`GestureFunctionLearner.swift`) depende dos
// simuladores grandes do app (dia a dia, editor de vídeo, deslizes) que não vêm para cá. Aqui fica só o mínimo para o
// `NodeLearner` compilar igual ao do N.O.A.H.: dedos, intenção e zooms aprendem de verdade; as funções ficam nos
// valores do código.
nonisolated(unsafe) var tuneQuiet = false

struct FunctionTuning: Codable, Sendable, Equatable {
    var values: [String: [Double]] = [:]
}

enum GestureFunctionWeights {
    static let tuning = FunctionTuning()
}

/// Perfil do iPhone "iCamera" do N.O.A.H. (03/12/2026): este app não tem o receptor do iPhone, então é igual ao do Mac.
enum GestureFunctionWeightsIPhone {
    static let tuning = FunctionTuning()
}

enum FunctionTrainer {
    static func apply(_ t: FunctionTuning, to c: inout VirtualMouseConfig) {}
    static func train(from base: VirtualMouseConfig, scale: Double, parallel: Bool) -> (tuning: FunctionTuning, report: [String]) {
        (FunctionTuning(), ["funções: não treinadas no app separado"])
    }
}
