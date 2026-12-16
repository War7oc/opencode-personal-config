#!/usr/bin/env bash
# install.sh — instala/enlaza la configuración personal de OpenCode en esta máquina.
#
# Uso:
#   ./install.sh [--dry-run] [--force] [--skip-deps] [--skip-opencode-check]
#                [--auto-sync | --no-auto-sync] [--quiet]
#   ./install.sh --repo-url URL [--repo-dir DIR] [opciones...]
#
# Linux/macOS: crea symlinks desde ~/.config/opencode hacia el repo.
# Los archivos existentes que se reemplacen se respaldan antes en
# ~/.local/state/opencode-config-sync/backups/.
# Las credenciales locales (auth.json, service.json, secretos) nunca se tocan.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$SCRIPT_DIR/scripts/lib.sh"

DRY_RUN=0
FORCE=0
SKIP_DEPS=0
SKIP_OPENCODE_CHECK=0
AUTO_SYNC=0
REPO_URL=""
REPO_DIR_ARG=""

usage() {
    cat <<'EOF'
Uso: ./install.sh [opciones]

Opciones:
  --dry-run               Muestra el plan sin modificar nada.
  --force                 Si hay archivos/directorios locales distintos al repo,
                          los respalda y aplica la versión del repo (repo gana).
                          Sin --force, install aborta ante conflictos.
  --skip-deps             No ejecuta npm ci/bun install para dependencias de plugins.
  --skip-opencode-check   No verifica que OpenCode esté instalado.
  --auto-sync             Configura el timer/servicio de sincronización periódica.
  --no-auto-sync          No configurar sincronización automática (por defecto).
  --repo-url URL          Clona el repo privado en --repo-dir (o ~/opencode-personal-config)
                          si todavía no existe, y luego instala desde ese clon.
  --repo-dir DIR          Directorio donde vive/estará el clon del repo.
  --quiet                 Salida mínima (el log sigue en el archivo de estado).
  -h, --help              Muestra esta ayuda.

Sin --force, si un archivo local difiere del repo o hay un directorio real con
contenido en conflicto, el instalador no sobrescribe nada y lista los conflictos.
Los archivos nuevos locales (por ejemplo agentes/skills que solo existen en esta
máquina) se adoptan al repo automáticamente y se avisa por pantalla.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --force) FORCE=1; shift ;;
        --skip-deps) SKIP_DEPS=1; shift ;;
        --skip-opencode-check) SKIP_OPENCODE_CHECK=1; shift ;;
        --auto-sync) AUTO_SYNC=1; shift ;;
        --no-auto-sync) AUTO_SYNC=0; shift ;;
        --repo-url) REPO_URL="${2:?--repo-url necesita una URL}"; shift 2 ;;
        --repo-dir) REPO_DIR_ARG="${2:?--repo-dir necesita una ruta}"; shift 2 ;;
        --quiet) OC_QUIET=1; export OC_QUIET; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Opción desconocida: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [ "$DRY_RUN" -eq 1 ]; then
    OC_DRY_RUN=1
fi
export OC_DRY_RUN

# --- Clonado opcional del repositorio privado --------------------------------
if [ -n "$REPO_URL" ]; then
    DEST="${REPO_DIR_ARG:-$HOME/opencode-personal-config}"
    if [ -f "$DEST/manifest.json" ] && [ -d "$DEST/.git" ]; then
        echo "Repo ya presente en $DEST; se continúa con la instalación."
    else
        command -v git >/dev/null 2>&1 || { echo "ERROR: git es necesario para clonar." >&2; exit 1; }
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "[dry-run] clonaría $REPO_URL en $DEST"
        else
            echo "Clonando repositorio privado en $DEST ..."
            mkdir -p "$(dirname "$DEST")"
            if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
                if ! gh repo clone "$REPO_URL" "$DEST"; then
                    echo "ERROR: no se pudo clonar con gh. Verificá 'gh auth status'." >&2
                    exit 1
                fi
            else
                GIT_TERMINAL_PROMPT=0 git clone "$REPO_URL" "$DEST" || {
                    echo "ERROR: no se pudo clonar el repo privado. Autenticá con:" >&2
                    echo "  gh auth login && gh auth setup-git" >&2
                    echo "o configurá una clave SSH para GitHub." >&2
                    exit 1
                }
            fi
        fi
        if [ "$DRY_RUN" -eq 0 ]; then
            # Re-ejecutar el instalador desde el clon, sin --repo-url para evitar bucles.
            args=()
            if [ "$FORCE" -eq 1 ]; then args+=(--force); fi
            if [ "$SKIP_DEPS" -eq 1 ]; then args+=(--skip-deps); fi
            if [ "$SKIP_OPENCODE_CHECK" -eq 1 ]; then args+=(--skip-opencode-check); fi
            if [ "$AUTO_SYNC" -eq 1 ]; then args+=(--auto-sync); fi
            exec "$DEST/install.sh" ${args[@]+"${args[@]}"}
        fi
    fi
fi

require_repo
[ -d "$OC_REPO_DIR/.git" ] || die "El directorio $OC_REPO_DIR no es un clon Git del repo (falta .git)."

echo "== opencode-personal-config :: instalación =="
echo "Sistema:  $(uname -s 2>/dev/null || echo desconocido)"
echo "Repo:     $OC_REPO_DIR"
echo "Config:   $OC_CONFIG_DIR"
echo "Backups:  $OC_BACKUP_ROOT"
if [ "$DRY_RUN" -eq 1 ]; then echo "Modo:     dry-run (no se modifica nada)"; fi
echo

# --- Comprobación de dependencias y OpenCode ---------------------------------
echo "-- Comprobando dependencias --"
command -v git >/dev/null 2>&1 || die "git no está instalado."
find_python || exit 1
echo "  ok  git $(git --version | awk '{print $3}')"
echo "  ok  $("$PYTHON_BIN" --version 2>&1)"

if [ "$SKIP_OPENCODE_CHECK" -eq 0 ]; then
    if command -v opencode >/dev/null 2>&1; then
        OC_VERSION="$(opencode --version 2>/dev/null | head -n1 | tr -d '\r' || true)"
        echo "  ok  opencode ${OC_VERSION:-instalado}"
        MIN_VERSION="$("$PYTHON_BIN" - "$OC_REPO_DIR/manifest.json" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get("opencode", {}).get("minVersion", "0"))
except Exception:
    print("0")
PY
)"
        if ! "$PYTHON_BIN" - "$OC_VERSION" "$MIN_VERSION" <<'PY'
import re, sys
def parts(v): return [int(x) for x in re.findall(r"\d+", v or "")][:3] or [0]
a, b = parts(sys.argv[1]), parts(sys.argv[2])
a += [0] * (3 - len(a)); b += [0] * (3 - len(b))
raise SystemExit(0 if a >= b else 1)
PY
        then
            warn "OpenCode instalado ($OC_VERSION) es anterior al mínimo sugerido ($MIN_VERSION)."
        fi
    else
        warn "OpenCode no está instalado en esta máquina. Instalalo con el método oficial (https://opencode.ai) y volvé a ejecutar ./update.sh."
    fi
else
    echo "  --  verificación de OpenCode omitida (--skip-opencode-check)"
fi

if command -v gh >/dev/null 2>&1; then
    if gh auth status >/dev/null 2>&1; then
        echo "  ok  GitHub CLI autenticado"
    else
        echo "  --  gh instalado pero sin autenticación: ejecutá 'gh auth login' y 'gh auth setup-git'"
    fi
else
    echo "  --  gh no instalado (opcional para clonar/pushear; ver README)"
fi

if ! git_has_remote; then
    echo "  --  remoto 'origin' sin configurar todavía; sync push/pull funcionará local hasta agregarlo."
fi
echo

# --- Planificar cambios (sin tocar nada) -------------------------------------
PLAN_FILE="$(mktemp "${TMPDIR:-/tmp}/oc-install-plan.XXXXXX")"
BACKUP_LIST="$(mktemp "${TMPDIR:-/tmp}/oc-install-backup.XXXXXX")"
CONFLICTS=0
trap 'rm -f "$PLAN_FILE" "$BACKUP_LIST"' EXIT

if [ "$DRY_RUN" -eq 0 ]; then
    ensure_repo_dirs
fi
while IFS=$'\t' read -r src tgt kind req; do
    [ -n "$src" ] || continue
    source="$OC_REPO_DIR/$src"
    target="$(target_for "$tgt")"

    if [ -L "$target" ] && resolves_to "$target" "$source"; then
        printf 'ok\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
        continue
    fi

    if [ -L "$target" ] && [ ! -e "$target" ]; then
        # symlink roto
        if [ -e "$source" ]; then
            printf 'link\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
        else
            printf 'skip\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
        fi
        continue
    fi

    if [ ! -e "$target" ] && [ ! -L "$target" ]; then
        if [ -e "$source" ]; then
            printf 'link\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
        else
            printf 'skip\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
        fi
        continue
    fi

    # Existe algo en el destino que no es un symlink correcto al repo.
    if [ -L "$target" ]; then
        if [ "$FORCE" -eq 1 ]; then
            printf 'force-link\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
            printf '%s\n' "$target" >> "$BACKUP_LIST"
        else
            echo "  CONFLICTO symlink ajeno: $target" >&2
            CONFLICTS=$((CONFLICTS + 1))
        fi
        continue
    fi

    if [ "$kind" = "file" ]; then
        if [ -f "$target" ]; then
            if [ -f "$source" ] && "$PYTHON_BIN" "$OC_TOOL" same "$source" "$target"; then
                printf 'relink-file\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
                printf '%s\n' "$target" >> "$BACKUP_LIST"
            elif [ -f "$source" ] && [ "$FORCE" -eq 1 ]; then
                printf 'force-link\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
                printf '%s\n' "$target" >> "$BACKUP_LIST"
            elif [ ! -e "$source" ]; then
                printf 'adopt-file\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
                printf '%s\n' "$target" >> "$BACKUP_LIST"
            else
                echo "  CONFLICTO archivo distinto: $target (distinto de $src)" >&2
                CONFLICTS=$((CONFLICTS + 1))
            fi
        else
            echo "  CONFLICTO tipo inesperado en $target (se esperaba archivo)" >&2
            CONFLICTS=$((CONFLICTS + 1))
        fi
    elif [ "$kind" = "dir" ]; then
        if [ "$DRY_RUN" -eq 0 ]; then
            mkdir -p "$source"
        fi
        if [ -d "$target" ]; then
            dir_state="$("$PYTHON_BIN" "$OC_TOOL" dir-state "$source" "$target" || true)"
            dir_conflicts="$(printf '%s\n' "$dir_state" | grep '^C	' || true)"
            dir_new="$(printf '%s\n' "$dir_state" | grep '^N	' || true)"
            if [ -n "$dir_conflicts" ]; then
                if [ "$FORCE" -eq 1 ]; then
                    printf 'force-link\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
                    printf '%s\n' "$target" >> "$BACKUP_LIST"
                else
                    while IFS=$'\t' read -r _ rel; do
                        if [ -n "$rel" ]; then
                            echo "  CONFLICTO $tgt/$rel distinto en repo" >&2
                        fi
                    done <<EOF
$dir_conflicts
EOF
                    CONFLICTS=$((CONFLICTS + 1))
                fi
            elif [ -n "$dir_new" ]; then
                printf 'adopt-dir\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
                printf '%s\n' "$target" >> "$BACKUP_LIST"
            elif [ -n "$(ls -A "$target" 2>/dev/null || true)" ]; then
                printf 'relink-dir\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
                printf '%s\n' "$target" >> "$BACKUP_LIST"
            else
                printf 'link\t%s\t%s\t%s\t%s\n' "$src" "$tgt" "$kind" "$req" >> "$PLAN_FILE"
            fi
        else
            echo "  CONFLICTO tipo inesperado en $target (se esperaba directorio)" >&2
            CONFLICTS=$((CONFLICTS + 1))
        fi
    fi
done <<EOF
$(manifest_rows)
EOF

if [ "$CONFLICTS" -gt 0 ]; then
    echo >&2
    echo "Instalación detenida: $CONFLICTS conflicto(s). No se modificó nada." >&2
    echo "Revisá los archivos listados y luego:" >&2
    echo "  ./install.sh --force   # respalda lo local y aplica la versión del repo" >&2
    exit 3
fi

echo "-- Plan de instalación --"
while IFS=$'\t' read -r action src tgt kind req; do
    case "$action" in
        ok) : ;;
        link) echo "  enlazar       $tgt -> $src" ;;
        relink-file) echo "  reenlazar     $tgt (idéntico; se respalda copia local)" ;;
        relink-dir) echo "  reenlazar dir $tgt (idéntico; se respalda copia local)" ;;
        adopt-file) echo "  adoptar       $tgt -> $src" ;;
        adopt-dir) echo "  adoptar dir   $tgt -> $src" ;;
        force-link) echo "  forzar repo   $tgt (se respalda lo local)" ;;
        skip) : ;;
    esac
done < "$PLAN_FILE"
[ -s "$PLAN_FILE" ] || true

if [ "$DRY_RUN" -eq 1 ]; then
    echo
    echo "[dry-run] No se aplicaron cambios. Dependencias de plugins: $([ "$SKIP_DEPS" -eq 1 ] && echo 'omitidas' || echo 'se instalarían con npm ci')."
    exit 0
fi

acquire_lock
trap 'release_lock; rm -f "$PLAN_FILE" "$BACKUP_LIST"' EXIT

# --- Backup único de todo lo que se va a reemplazar --------------------------
if [ -s "$BACKUP_LIST" ]; then
    backup_args=()
    while IFS= read -r line; do
        if [ -n "$line" ]; then
            backup_args+=("$line")
        fi
    done < "$BACKUP_LIST"
    if backup_targets "install" "${backup_args[@]}"; then
        echo "-- Backup creado: $OC_BACKUP_DIR"
    fi
fi

# --- Aplicar plan ------------------------------------------------------------
while IFS=$'\t' read -r action src tgt kind req; do
    source="$OC_REPO_DIR/$src"
    target="$(target_for "$tgt")"
    case "$action" in
        ok|skip) ;;
        link|relink-file|relink-dir|force-link)
            replace_with_symlink "$source" "$target"
            echo "  enlazado  $target -> $source"
            ;;
        adopt-file)
            mkdir -p "$(dirname "$source")"
            cp -pL "$target" "$source"
            replace_with_symlink "$source" "$target"
            echo "  adoptado  $target -> $source"
            log_event INFO "Instalación adoptó archivo local: $src"
            ;;
        adopt-dir)
            skipped="$("$PYTHON_BIN" "$OC_TOOL" adopt-dir "$target" "$source" 2>/dev/null || true)"
            if [ -n "$skipped" ]; then
                warn "En $target se omitieron archivos sensibles/excluidos (quedan en el backup): $skipped"
            fi
            replace_with_symlink "$source" "$target"
            echo "  adoptado  $target -> $source"
            log_event INFO "Instalación adoptó directorio local: $src"
            ;;
    esac
done < "$PLAN_FILE"

ensure_hooks
echo "-- Hooks de Git activados (core.hooksPath=.githooks) --"

# --- Dependencias de plugins -------------------------------------------------
if [ "$SKIP_DEPS" -eq 0 ]; then
    install_plugin_deps 0 || true
else
    echo "-- Dependencias de plugins omitidas (--skip-deps) --"
fi

# --- Notas de credenciales locales -------------------------------------------
DATA_AUTH="$HOME/.local/share/opencode/auth.json"
if [ ! -f "$DATA_AUTH" ]; then
    echo
    echo "Nota: no hay credenciales locales en $DATA_AUTH."
    echo "      En cada máquina ejecutá 'opencode auth login' (recomendado)."
    echo "      Plantillas de referencia: $OC_REPO_DIR/templates/"
fi
if [ ! -f "$OC_CONFIG_DIR/service.json" ]; then
    echo "Nota: service.json local se generará solo al iniciar OpenCode; no se versiona."
fi

# --- Auto-sync opcional ------------------------------------------------------
if [ "$AUTO_SYNC" -eq 1 ]; then
    if [ -x "$OC_REPO_DIR/scripts/setup-autosync.sh" ]; then
        echo
        echo "-- Configurando sincronización automática --"
        "$OC_REPO_DIR/scripts/setup-autosync.sh" --enable || warn "No se pudo activar la sincronización automática; revisar con scripts/setup-autosync.sh --status"
    fi
fi

log_event INFO "Instalación completada en $OC_REPO_DIR -> $OC_CONFIG_DIR"
echo
echo "Listo. Próximos pasos:"
echo "  1) ./sync.sh status     # ver estado del repo y enlaces"
echo "  2) ./sync.sh push       # primer commit/push cuando el remoto esté configurado"
if [ "$AUTO_SYNC" -eq 0 ]; then
    echo "  3) scripts/setup-autosync.sh --enable   # activar sincronización periódica"
fi
