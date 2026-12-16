#!/usr/bin/env bash
# update.sh — trae los últimos cambios del repo y refresca enlaces/dependencias.
#
# Uso: ./update.sh [--no-pull] [--skip-deps] [--force] [--quiet]
#   --no-pull    No ejecuta 'sync.sh pull'; solo re-aplica enlaces/dependencias.
#   --skip-deps  No ejecuta npm ci/bun install.
#   --force      Pasa --force a install.sh (respalda y aplica el repo ante conflictos).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$SCRIPT_DIR/scripts/lib.sh"

NO_PULL=0
SKIP_DEPS=0
FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-pull) NO_PULL=1; shift ;;
        --skip-deps) SKIP_DEPS=1; shift ;;
        --force) FORCE=1; shift ;;
        --quiet) OC_QUIET=1; export OC_QUIET; shift ;;
        -h|--help)
            sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "Opción desconocida: $1" >&2; exit 2 ;;
    esac
done

require_repo
[ -d "$OC_REPO_DIR/.git" ] || die "No es un repositorio Git: $OC_REPO_DIR"

echo "== opencode-personal-config :: update =="
if [ "$NO_PULL" -eq 0 ]; then
    if git_has_remote; then
        echo "-- Descargando cambios remotos (sync.sh pull) --"
        if ! "$OC_REPO_DIR/sync.sh" pull; then
            rc=$?
            err "No se pudo actualizar desde el remoto (código $rc). No se modificó la configuración local."
            exit "$rc"
        fi
    else
        say "Sin remoto origin; se omite pull (solo se refrescan enlaces locales)."
    fi
else
    say "Pull omitido (--no-pull)."
fi

echo
echo "-- Re-aplicando enlaces y dependencias (install.sh) --"
args=(--skip-opencode-check)
if [ "$FORCE" -eq 1 ]; then args+=(--force); fi
if [ "$SKIP_DEPS" -eq 1 ]; then args+=(--skip-deps); fi
if [ "$OC_QUIET" = "1" ]; then args+=(--quiet); fi
exec "$OC_REPO_DIR/install.sh" "${args[@]}"
