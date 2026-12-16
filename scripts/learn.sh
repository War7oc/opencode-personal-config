#!/usr/bin/env bash
# scripts/learn.sh — registra un aprendizaje/nota en el repo para sincronizar.
#
# Uso:
#   ./scripts/learn.sh "texto del aprendizaje" [--categoria X] [--etiqueta Y]
#   echo "texto" | ./scripts/learn.sh [--categoria X]
#
# Crea opencode/learnings/YYYY-MM-DD-<slug>.md con frontmatter y, si hay remoto,
# ejecuta ./sync.sh push para subirlo a GitHub.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

require_repo

TEXTO=""
CATEGORIA="general"
ETIQUETAS=""

while [ $# -gt 0 ]; do
    case "$1" in
        --categoria) CATEGORIA="${2:?--categoria necesita un valor}"; shift 2 ;;
        --etiqueta|--tag|--etiquetas) ETIQUETAS="${2:?--etiqueta necesita un valor}"; shift 2 ;;
        -h|--help)
            cat <<'EOF'
Uso: ./scripts/learn.sh "texto" [--categoria CAT] [--etiqueta ETIQ]
     echo "texto" | ./scripts/learn.sh [--categoria CAT]
Registra un aprendizaje en opencode/learnings/ y lo sube al repo privado.
EOF
            exit 0 ;;
        *)
            if [ -z "$TEXTO" ]; then
                TEXTO="$1"
            else
                TEXTO="$TEXTO $1"
            fi
            shift ;;
    esac
done

if [ -z "$TEXTO" ]; then
    TEXTO="$(cat)"
fi

if [ -z "$TEXTO" ]; then
    echo "Uso: ./scripts/learn.sh \"texto\" [--categoria general] [--etiqueta ...]" >&2
    exit 2
fi

FECHA="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
DIA="$(date -u +%Y-%m-%d)"
SLUG="$(printf '%s' "$TEXTO" | head -c 80 | tr '[:upper:]' '[:lower:]' \
    | tr -cs 'a-z0-9áéíóúñü-' '-' | sed 's/^-*//;s/-*$//')"
[ -z "$SLUG" ] && SLUG="nota"

ARCHIVO="opencode/learnings/${DIA}-${SLUG}.md"
RUTA_COMPLETA="$OC_REPO_DIR/$ARCHIVO"

mkdir -p "$(dirname "$RUTA_COMPLETA")"

cat > "$RUTA_COMPLETA" <<EOF
---
fecha: $FECHA
categoria: $CATEGORIA
etiquetas: $ETIQUETAS
origen: opencode-personal-config
---

$TEXTO
EOF

echo "Aprendizaje registrado: $ARCHIVO"

# Subir si hay remoto configurado; si no, avisar para hacerlo después.
if git_has_remote; then
    echo "Subiendo a GitHub ..."
    "$OC_REPO_DIR/sync.sh" push || true
else
    echo "Sin remoto configurado. Ejecuta './sync.sh push' cuando lo tengas."
fi
