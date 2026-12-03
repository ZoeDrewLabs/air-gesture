// GERADO por Tests (SIM_MODE=everyday SIM_ONLY=zoom SIM_ZOOM_WRITE=1 ./Tests/run-gesture-sim.sh). Não edite à mão.
// Valores de fábrica dos zooms (só o de duas mãos; o de uma mão saiu em 03/12/2026), achados por simulação; o retreino no aparelho
// parte destes e ajusta para o jeito dela.
enum GestureZoomWeights {
    static let trainedWith = "100000 cenas de zoom por parte (timeline do editor, PDF, Fotos, mãos ocupadas, cliques) — 2 mãos: chega no zoom certo 73.9% · passa 0.13 passos · zoom depois de fechar 0.01 · tempo 7.1 s · zoom à toa 0.56/min"
    static let tuning = ZoomTuning([1.2500, 0.1559, 3.0000, 0.2215, 0.4459])
}
