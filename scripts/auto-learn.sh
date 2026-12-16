#!/usr/bin/env bash
# scripts/auto-learn.sh — registra automáticamente notas del inbox en learnings.
#
# Uso:
#   ./scripts/auto-learn.sh
#
# Procesa todos los archivos .md y .txt de opencode/inbox/ (salvo README.md),
# les agrega frontmatter (fecha, categoría inbox, etiqueta auto), los mueve a
# opencode/learnings/ con nombre YYYY-MM-DD-<slug>.md, los archiva en
# opencode/inbox/.procesados/ y, si hay remoto, commitea y sube a GitHub.
#
# Está pensado para ejecutarse desde el auto-sync (systemd/cron/launchd) cada
# 10 minutos, así el usuario solo deja notas rápidas en ~/.config/opencode/inbox/
# y ellas solas se registran y suben al repo privado.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

require_repo

INBOX="$OC_REPO_DIR/opencode/inbox"
LEARNINGS="$OC_REPO_DIR/opencode/learnings"
PROCESSED="$INBOX/.procesados"

mkdir -p "$LEARNINGS" "$PROCESSED"

contador=0
shopt -s nullglob
archivos=("$INBOX"/*.md "$INBOX"/*.txt)

for archivo in "${archivos[@]}"; do
    [ -e "$archivo" ] || continue
    nombre_base="$(basename "$archivo")"

    # Saltar README y archivos ya procesados
    [ "$nombre_base" = "README.md" ] && continue
    case "$nombre_base" in
        .*) continue ;;
    esac

    fecha="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    dia="$(date -u +%Y-%m-%d)"

    # Slug a partir del nombre del archivo (sin extensión)
    slug="$(basename "$nombre_base" | sed 's/\.[^.]*$//' | tr '[:upper:]' '[:lower:]' \
        | tr -cs 'a-z0-9áéíóúñü-' '-' | sed 's/^-*//;s/-*$//')"
    [ -z "$slug" ] && slug="nota"

    destino="$LEARNINGS/${dia}-${slug}.md"
    n=1
    while [ -e "$destino" ]; do
        destino="$LEARNINGS/${dia}-${slug}-${n}.md"
        n=$((n + 1))
    done

    contenido="$(cat "$archivo")"

    cat > "$destino" <<EOF
---
fecha: $fecha
categoria: inbox
etiquetas: auto
origen: opencode-personal-config
---

$contenido
EOF

    mv "$archivo" "$PROCESSED/${nombre_base}.$(date +%s)"
    echo "Registrado aprendizaje: $destino"
    contador=$((contador + 1))
done

if [ "$contador" -gt 0 ]; then
    echo "Se registraron $contador nota(s) del inbox."
    cd "$OC_REPO_DIR"
    git add opencode/learnings/ opencode/inbox/.procesados/ 2>/dev/null || true
    if ! git diff --cached --quiet; then
        git commit -m "chore(learn): registrar notas del inbox automáticamente"
        if git_has_remote; then
            if git push origin main >/dev/null 2>&1; then
                echo "Subido al repositorio privado."
            else
                echo "AVISO: push falló; se reintentará en el próximo ciclo."
            fi
        fi
    fi
else
    echo "No hay notas nuevas en el inbox."
fi

exit 0
