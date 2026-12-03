#!/bin/bash
# Copia de novo os arquivos puros do núcleo de outra pasta (ex.: Services do N.O.A.H.) e roda os testes.
#   ./scripts/sync-core.sh /caminho/para/Services
# O aprendizado das FUNÇÕES do N.O.A.H. (GestureFunctionLearner) não vem: aqui fica o GestureFunctionShim.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${1:?uso: $0 <pasta Services do N.O.A.H.>}"
for f in AirGestureEngine CompoundGestureCore GestureDriveCore GestureDriveMouse GestureDriveDepth \
         GestureNodeModel GestureNodeWeights GestureHandSimulator GestureZoomSimulator GestureZoomWeights GesturePalmFacing GestureDockSnap GesturePresence GestureCameraChoice GestureDriveWindowResize; do
    cp "$SRC/$f.swift" "Sources/AirGestureKit/Core/$f.swift"
    echo "copiado: $f.swift"
done
swift test -c release -Xswiftc -enable-testing
