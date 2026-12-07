#!/bin/bash
# Núcleo do Air Gesture x N.O.A.H. (Services/).
#
#   ./scripts/sync-core.sh --check [<repo N.O.A.H.>] [<commit|ramo>]
#       Só confere (não muda nada): lista as CÓPIAS EXATAS que divergem do N.O.A.H. naquele commit/ramo
#       e mostra o tamanho da diferença dos ADAPTADOS. Sai com 1 se alguma cópia exata divergir.
#       Padrões: repo = $NOAH_DIR ou ../../N.O.A.H ; commit = HEAD. Lê pelo git (git show), sem tocar no checkout.
#
#   ./scripts/sync-core.sh <pasta Services do N.O.A.H.>
#       Copia de novo SÓ as cópias exatas e roda os testes. Os adaptados nunca são sobrescritos
#       (antes o GestureDriveMouse era copiado por cima e perdia a adaptação): porte à mão, ver o motivo abaixo.
set -euo pipefail
cd "$(dirname "$0")/.."

# Cópia exata de Services/<nome>.swift (byte a byte).
EXACT=(
    AirGestureEngine CompoundGestureCore GestureDriveCore GestureDriveDepth GestureNodeModel GestureNodeWeights
    GestureHandSimulator GestureZoomSimulator GestureZoomWeights GesturePalmFacing GestureDockSnap GesturePresence
    GestureCameraChoice GestureDriveWindowResize
)
# Adaptados: nome|motivo.
ADAPTED=(
    "GestureDriveMouse|sem a câmera de Continuidade com UDID/modelo pessoais, sem a velocidade/ímã de texto do N.O.A.H. e sem a mão ocupada/aceno do dedo (dependem de modelos e serviços que o app avulso não tem)"
)
# Só do app avulso (não existem no N.O.A.H.).
OWN=(
    "GestureFunctionShim|substitui o GestureFunctionLearner (aprendizado das FUNÇÕES do N.O.A.H.)"
)
CORE=Sources/AirGestureKit/Core

if [[ "${1:-}" == "--check" ]]; then
    REPO="${2:-${NOAH_DIR:-../../N.O.A.H}}"
    REF="${3:-HEAD}"
    git -C "$REPO" rev-parse --verify -q "$REF^{commit}" >/dev/null || { echo "commit/ramo não encontrado: $REF em $REPO" >&2; exit 2; }
    echo "N.O.A.H.: $REPO @ $(git -C "$REPO" rev-parse --short "$REF") ($REF)"
    bad=0
    echo "== cópias exatas"
    for f in "${EXACT[@]}"; do
        if ! git -C "$REPO" cat-file -e "$REF:Services/$f.swift" 2>/dev/null; then
            echo "  AUSENTE no N.O.A.H.  $f.swift"; bad=1
        elif git -C "$REPO" show "$REF:Services/$f.swift" | cmp -s - "$CORE/$f.swift"; then
            echo "  igual                $f.swift"
        else
            n=$(git -C "$REPO" show "$REF:Services/$f.swift" | diff - "$CORE/$f.swift" | grep -c '^[<>]' || true)
            echo "  DIVERGE ($n linhas)   $f.swift"; bad=1
        fi
    done
    echo "== adaptados (diferença esperada; porte à mão)"
    for e in "${ADAPTED[@]}"; do
        f="${e%%|*}"; why="${e#*|}"
        if git -C "$REPO" cat-file -e "$REF:Services/$f.swift" 2>/dev/null; then
            n=$(git -C "$REPO" show "$REF:Services/$f.swift" | diff - "$CORE/$f.swift" | grep -c '^[<>]' || true)
            echo "  $f.swift: $n linhas diferentes — $why"
        else
            echo "  $f.swift: AUSENTE no N.O.A.H. — $why"
        fi
    done
    echo "== só do app avulso"
    for e in "${OWN[@]}"; do echo "  ${e%%|*}.swift — ${e#*|}"; done
    # Arquivo do núcleo fora das listas = alguém esqueceu de classificar.
    for p in "$CORE"/*.swift; do
        b=$(basename "$p" .swift)
        listed=0
        for f in "${EXACT[@]}"; do [[ "$f" == "$b" ]] && listed=1; done
        for e in "${ADAPTED[@]}" "${OWN[@]}"; do [[ "${e%%|*}" == "$b" ]] && listed=1; done
        [[ $listed == 1 ]] || { echo "  SEM CLASSIFICAÇÃO: $b.swift"; bad=1; }
    done
    exit $bad
fi

[[ "${1:-}" == -* ]] && { echo "opção desconhecida: $1" >&2; exit 2; }
SRC="${1:?uso: $0 --check [<repo N.O.A.H.>] [<commit>]  |  $0 <pasta Services do N.O.A.H.>}"
for f in "${EXACT[@]}"; do
    cp "$SRC/$f.swift" "$CORE/$f.swift"
    echo "copiado: $f.swift"
done
for e in "${ADAPTED[@]}"; do echo "NÃO copiado (adaptado): ${e%%|*}.swift — ${e#*|}"; done
swift test -c release -Xswiftc -enable-testing
