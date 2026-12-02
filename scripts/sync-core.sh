#!/bin/bash
# Copia de novo os arquivos puros do núcleo de outra pasta (ex.: depois de ajustar o filtro lá) e roda os testes.
#   ./scripts/sync-core.sh /caminho/para/Services
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${1:?uso: $0 <pasta com AirGestureEngine.swift, CompoundGestureCore.swift, GestureDriveCore.swift, GestureDriveMouse.swift>}"
for f in AirGestureEngine CompoundGestureCore GestureDriveCore GestureDriveMouse; do
    cp "$SRC/$f.swift" "Sources/AirGestureKit/Core/$f.swift"
    echo "copiado: $f.swift"
done
swift test -c release -Xswiftc -enable-testing
