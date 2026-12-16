#!/usr/bin/env bash
# Funciones comunes de opencode-personal-config para Linux/macOS (bash 3.2+).
# Este archivo se sourcea desde install.sh, update.sh y sync.sh.

OC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OC_REPO_DIR="${OC_CONFIG_REPO:-$(cd "$OC_LIB_DIR/.." && pwd)}"
OC_MANIFEST="$OC_REPO_DIR/manifest.json"
OC_CONFIG_DIR="${OC_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
OC_STATE_DIR="${OC_SYNC_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/opencode-config-sync}"
OC_BACKUP_ROOT="$OC_STATE_DIR/backups"
OC_LOG_FILE="$OC_STATE_DIR/sync.log"
OC_LOCK_FILE="$OC_STATE_DIR/sync.lock"
OC_TOOL="$OC_REPO_DIR/scripts/oc_tool.py"
OC_SCANNER="$OC_REPO_DIR/scripts/secret_scan.py"
OC_QUIET="${OC_QUIET:-0}"
OC_KEEP_BACKUPS="${OC_SYNC_KEEP_BACKUPS:-20}"
OC_BACKUP_DIR=""
OC_LOCK_KIND=""

find_python() {
    if [ -n "${PYTHON_BIN:-}" ] && command -v "$PYTHON_BIN" >/dev/null 2>&1; then
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        PYTHON_BIN="python3"
    elif command -v python >/dev/null 2>&1; then
        PYTHON_BIN="python"
    else
        echo "ERROR: se requiere python3 (o python) para las utilidades de sincronización." >&2
        return 1
    fi
}

ensure_state_dir() {
    mkdir -p "$OC_STATE_DIR" "$OC_BACKUP_ROOT"
    chmod 700 "$OC_STATE_DIR" "$OC_BACKUP_ROOT" 2>/dev/null || true
    touch "$OC_LOG_FILE" 2>/dev/null || true
    chmod 600 "$OC_LOG_FILE" 2>/dev/null || true
}

log_event() {
    # Uso: log_event LEVEL "mensaje"  (nunca pasar secretos)
    if [ "${OC_DRY_RUN:-0}" = "1" ]; then
        return 0
    fi
    local level="$1"; shift
    ensure_state_dir
    printf '%s [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$level" "$*" >> "$OC_LOG_FILE"
}

say() {
    log_event INFO "$*"
    if [ "$OC_QUIET" != "1" ]; then
        printf '%s\n' "$*"
    fi
}

warn() {
    log_event WARN "$*"
    printf 'AVISO: %s\n' "$*" >&2
}

err() {
    log_event ERROR "$*"
    printf 'ERROR: %s\n' "$*" >&2
}

die() {
    err "$*"
    exit 1
}

acquire_lock() {
    ensure_state_dir
    if command -v flock >/dev/null 2>&1; then
        exec 9>"$OC_LOCK_FILE"
        if ! flock -n 9; then
            err "Ya hay otra sincronización/instalación en curso (lock: $OC_LOCK_FILE)."
            exit 4
        fi
        OC_LOCK_KIND="flock"
        return 0
    fi
    local lockdir="${OC_LOCK_FILE}.d"
    if mkdir "$lockdir" 2>/dev/null; then
        printf '%s\n' "$$" > "$lockdir/pid"
        OC_LOCK_KIND="mkdir"
        return 0
    fi
    local oldpid=""
    if [ -f "$lockdir/pid" ]; then
        oldpid="$(cat "$lockdir/pid" 2>/dev/null || true)"
    fi
    if [ -n "$oldpid" ] && ! kill -0 "$oldpid" 2>/dev/null; then
        rm -rf "$lockdir"
        if mkdir "$lockdir" 2>/dev/null; then
            printf '%s\n' "$$" > "$lockdir/pid"
            OC_LOCK_KIND="mkdir"
            return 0
        fi
    fi
    err "Ya hay otra sincronización/instalación en curso (lock: $lockdir)."
    exit 4
}

release_lock() {
    if [ "$OC_LOCK_KIND" = "mkdir" ]; then
        rm -rf "${OC_LOCK_FILE}.d"
        OC_LOCK_KIND=""
    fi
}

require_repo() {
    find_python || exit 1
    [ -d "$OC_REPO_DIR" ] || die "No existe el repo: $OC_REPO_DIR"
    [ -f "$OC_MANIFEST" ] || die "No se encontró manifest.json en $OC_REPO_DIR"
    [ -f "$OC_TOOL" ] || die "No se encontró scripts/oc_tool.py en $OC_REPO_DIR"
    command -v git >/dev/null 2>&1 || die "git no está instalado."
}

manifest_rows() {
    # Salida TSV: source, target, kind, required
    "$PYTHON_BIN" "$OC_TOOL" mappings "$OC_REPO_DIR"
}

ensure_repo_dirs() {
    # Directorios opcionales que Git no versiona vacíos; se crean en el clon local
    # para poder enlazarlos y que los archivos nuevos caigan directo en el repo.
    local d
    for d in opencode/agents opencode/skills opencode/commands opencode/plugins opencode/learnings opencode/inbox; do
        mkdir -p "$OC_REPO_DIR/$d"
    done
}

target_for() {
    printf '%s/%s' "$OC_CONFIG_DIR" "$1"
}

resolves_to() {
    local link_path="$1" want="$2"
    "$PYTHON_BIN" - "$link_path" "$want" <<'PY'
import os, sys
a = os.path.realpath(sys.argv[1])
b = os.path.realpath(sys.argv[2])
raise SystemExit(0 if a == b else 1)
PY
}

replace_with_symlink() {
    local source="$1" target="$2"
    mkdir -p "$(dirname "$target")"
    rm -rf -- "$target"
    ln -s "$source" "$target"
}

# Crea un backup de los targets indicados. Deja la ruta en OC_BACKUP_DIR.
backup_targets() {
    local label="${1:-manual}"; shift
    ensure_state_dir
    local stamp base dir
    # Timestamp UTC con microsegundos para que el orden lexicográfico de backups
    # sea cronológico incluso cuando se crean varios en el mismo segundo.
    stamp="$("$PYTHON_BIN" -c 'from datetime import datetime, timezone; print(datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S-%f"))' 2>/dev/null || date -u +%Y%m%d-%H%M%S)"
    if [ -z "$stamp" ]; then
        stamp="$(date -u +%Y%m%d-%H%M%S)"
    fi
    base="$OC_BACKUP_ROOT/${stamp}-${label}"
    dir="$base"
    local n=1
    while [ -e "$dir" ]; do
        n=$((n + 1))
        dir="${base}-${n}"
    done
    local existing=0 t
    for t in "$@"; do
        if [ -e "$t" ] || [ -L "$t" ]; then
            if [ -L "$t" ] && [ ! -e "$t" ]; then
                continue
            fi
            existing=1
        fi
    done
    if [ "$existing" -eq 0 ]; then
        OC_BACKUP_DIR=""
        return 1
    fi
    mkdir -p "$dir"
    chmod 700 "$dir" 2>/dev/null || true
    if "$PYTHON_BIN" "$OC_TOOL" backup "$HOME" "$dir" "$@" >/dev/null 2>&1; then
        "$PYTHON_BIN" "$OC_TOOL" prune "$OC_BACKUP_ROOT" "$OC_KEEP_BACKUPS" >/dev/null 2>&1 || true
        OC_BACKUP_DIR="$dir"
        log_event INFO "Backup '$label' creado en $dir"
        return 0
    fi
    rm -rf -- "$dir"
    OC_BACKUP_DIR=""
    return 1
}

backup_managed() {
    local label="$1" src tgt kind req
    local -a targets=()
    while IFS=$'\t' read -r src tgt kind req; do
        [ -n "$tgt" ] || continue
        targets+=("$(target_for "$tgt")")
    done <<EOF
$(manifest_rows)
EOF
    backup_targets "$label" ${targets[@]+"${targets[@]}"}
}

prune_backups() {
    find_python || return 0
    "$PYTHON_BIN" "$OC_TOOL" prune "$OC_BACKUP_ROOT" "${OC_KEEP_BACKUPS:-20}" >/dev/null 2>&1 || true
}

ensure_hooks() {
    if [ -d "$OC_REPO_DIR/.git" ]; then
        chmod +x "$OC_REPO_DIR/.githooks/pre-commit" 2>/dev/null || true
        git -C "$OC_REPO_DIR" config core.hooksPath .githooks
    fi
}

run_scan_worktree() {
    find_python || return 1
    "$PYTHON_BIN" "$OC_SCANNER" --repo "$OC_REPO_DIR" --worktree-changes
}

run_scan_staged() {
    find_python || return 1
    "$PYTHON_BIN" "$OC_SCANNER" --repo "$OC_REPO_DIR" --staged
}

run_scan_tracked() {
    find_python || return 1
    "$PYTHON_BIN" "$OC_SCANNER" --repo "$OC_REPO_DIR" --tracked
}

redact_stream() {
    sed -E 's#(https?://)[^/@[:space:]]+@#\1<redacted>@#g'
}

remote_url_redacted() {
    local url
    url="$(git -C "$OC_REPO_DIR" remote get-url origin 2>/dev/null || true)"
    printf '%s' "$url" | sed -E 's#(https?://)[^/@]+@#\1<redacted>@#g'
}

git_has_remote() {
    git -C "$OC_REPO_DIR" remote get-url origin >/dev/null 2>&1
}

current_branch() {
    git -C "$OC_REPO_DIR" symbolic-ref --short -q HEAD || git -C "$OC_REPO_DIR" rev-parse --short HEAD
}

git_in_progress() {
    local gdir
    gdir="$(git -C "$OC_REPO_DIR" rev-parse --git-dir)"
    case "$gdir" in /*) ;; *) gdir="$OC_REPO_DIR/$gdir" ;; esac
    [ -d "$gdir/rebase-merge" ] || [ -d "$gdir/rebase-apply" ] || [ -f "$gdir/MERGE_HEAD" ] || [ -f "$gdir/CHERRY_PICK_HEAD" ]
}

# Adopta cambios hechos en las rutas vivas que no llegaron por el symlink
# (por ejemplo si una app reemplazó el symlink por un archivo real, o si se
# creó un AGENTS.md/agente/skill nuevo antes de instalar).
collect_live_changes() {
    local rc=0 src tgt kind req source target
    ensure_repo_dirs
    while IFS=$'\t' read -r src tgt kind req; do
        [ -n "$src" ] || continue
        source="$OC_REPO_DIR/$src"
        target="$(target_for "$tgt")"

        if [ -L "$target" ]; then
            if resolves_to "$target" "$source"; then
                continue
            fi
            if [ ! -e "$target" ]; then
                # Symlink roto: se recrea si la fuente existe.
                if [ -e "$source" ]; then
                    replace_with_symlink "$source" "$target"
                    say "Enlace roto reparado: $target"
                fi
                continue
            fi
            # Symlink a otro lugar: no se adopta su contenido automáticamente
            # porque podría apuntar a otra configuración. Solo se reemplaza si
            # el contenido es idéntico al del repo y hay backup.
            if [ "$kind" = "file" ] && [ -f "$source" ] && [ -f "$target" ] && "$PYTHON_BIN" "$OC_TOOL" same "$source" "$target"; then
                if backup_targets "relink-${tgt//\//_}" "$target"; then
                    replace_with_symlink "$source" "$target"
                    say "Symlink ajeno idéntico reemplazado por el del repo: $target"
                    continue
                fi
                rc=1
                continue
            fi
            warn "El enlace $target apunta a otro destino distinto del repo; no se adopta automáticamente (resolver con install.sh --force o manualmente)."
            rc=1
            continue
        fi

        if [ ! -e "$target" ] && [ ! -L "$target" ]; then
            if [ -e "$source" ]; then
                replace_with_symlink "$source" "$target"
                say "Enlace faltante recreado: $target"
            fi
            continue
        fi

        if [ "$kind" = "file" ]; then
            if [ -f "$target" ] || [ -L "$target" ]; then
                if [ -f "$source" ] && "$PYTHON_BIN" "$OC_TOOL" same "$source" "$target"; then
                    if ! backup_targets "relink-${tgt//\//_}" "$target"; then
                        warn "No se pudo respaldar $target; no se modifica."
                        rc=1
                        continue
                    fi
                    replace_with_symlink "$source" "$target"
                    continue
                fi
                if ! backup_targets "adopt-file-${tgt//\//_}" "$target"; then
                    warn "No se pudo respaldar $target; no se adopta el cambio."
                    rc=1
                    continue
                fi
                mkdir -p "$(dirname "$source")"
                cp -pL "$target" "$source"
                replace_with_symlink "$source" "$target"
                say "Cambio local adoptado en repo: $src (backup: ${OC_BACKUP_DIR:-n/a})"
            else
                warn "Se esperaba archivo en $target (tipo $kind); se omite."
                rc=1
            fi
        elif [ "$kind" = "dir" ]; then
            if [ -L "$target" ]; then
                warn "No se adopta automáticamente un symlink de directorio ajeno: $target"
                rc=1
                continue
            fi
            if [ -d "$target" ]; then
                local -a live_entries=()
                local entry
                # Detectar si el directorio real tiene contenido.
                for entry in "$target"/* "$target"/.[!.]* "$target"/..?*; do
                    [ -e "$entry" ] || [ -L "$entry" ] || continue
                    live_entries+=("$entry")
                done
                if [ "${#live_entries[@]}" -eq 0 ]; then
                    replace_with_symlink "$source" "$target"
                    continue
                fi
                if ! backup_targets "adopt-dir-${tgt//\//_}" "$target"; then
                    warn "No se pudo respaldar el directorio $target; no se adopta."
                    rc=1
                    continue
                fi
                local skipped
                skipped="$("$PYTHON_BIN" "$OC_TOOL" adopt-dir "$target" "$source" 2>/dev/null || true)"
                if [ -n "$skipped" ]; then
                    warn "Archivos sensibles/excluidos en $target no se copiaron al repo (quedan en el backup): $skipped"
                fi
                replace_with_symlink "$source" "$target"
                say "Directorio local adoptado en repo: $src (backup: ${OC_BACKUP_DIR:-n/a})"
            else
                warn "Se esperaba directorio en $target (tipo $kind); se omite."
                rc=1
            fi
        fi
    done <<EOF
$(manifest_rows)
EOF
    return "$rc"
}

# Garantiza que los enlaces existan tras un pull (sin pisar archivos reales).
ensure_links() {
    local rc=0 src tgt kind req source target
    while IFS=$'\t' read -r src tgt kind req; do
        [ -n "$src" ] || continue
        source="$OC_REPO_DIR/$src"
        target="$(target_for "$tgt")"
        if [ -L "$target" ]; then
            if resolves_to "$target" "$source"; then
                continue
            fi
            warn "Enlace $target apunta a otro destino; no se pisa automáticamente."
            rc=1
            continue
        fi
        if [ -e "$target" ]; then
            if [ "$kind" = "file" ] && [ -f "$source" ] && "$PYTHON_BIN" "$OC_TOOL" same "$source" "$target"; then
                if backup_targets "relink-${tgt//\//_}" "$target"; then
                    replace_with_symlink "$source" "$target"
                    say "Archivo idéntico re-enlazado: $target"
                else
                    warn "No se pudo respaldar $target; no se re-enlaza."
                    rc=1
                fi
                continue
            fi
            if [ "$kind" = "dir" ] && [ -d "$source" ] && [ -d "$target" ] && [ "$req" = "0" ]; then
                # Directorio real preexistente: no se pisa; collect/push o install --force lo resuelven.
                warn "Directorio real en $target (no enlazado). Revisar con sync.sh status."
                rc=1
                continue
            fi
            warn "El destino $target existe y no es un enlace al repo; no se sobrescribe."
            rc=1
            continue
        fi
        if [ -e "$source" ]; then
            replace_with_symlink "$source" "$target"
            say "Enlace recreado: $target -> $source"
        fi
    done <<EOF
$(manifest_rows)
EOF
    return "$rc"
}

# Devuelve 0 si hay cambios locales en las rutas vivas que 'pull' no debe pisar.
pull_has_local_drift() {
    local src tgt kind req source target rc=1 state
    while IFS=$'\t' read -r src tgt kind req; do
        [ -n "$src" ] || continue
        source="$OC_REPO_DIR/$src"
        target="$(target_for "$tgt")"
        if [ -L "$target" ]; then
            if ! resolves_to "$target" "$source"; then
                [ ! -e "$target" ] && [ -e "$source" ] && continue
                warn "Drift: el enlace $target no apunta al repo."
                rc=0
            fi
            continue
        fi
        if [ ! -e "$target" ]; then
            continue
        fi
        if [ "$kind" = "file" ]; then
            if [ -f "$target" ]; then
                if [ ! -f "$source" ]; then
                    warn "Drift: archivo local nuevo sin adoptar: $target"
                    rc=0
                elif ! "$PYTHON_BIN" "$OC_TOOL" same "$source" "$target"; then
                    warn "Drift: archivo local distinto del repo (sin enlazar): $target"
                    rc=0
                fi
            else
                warn "Drift: tipo inesperado en $target"
                rc=0
            fi
        elif [ "$kind" = "dir" ] && [ -d "$target" ]; then
            state="$("$PYTHON_BIN" "$OC_TOOL" dir-state "$source" "$target" 2>/dev/null || true)"
            if printf '%s\n' "$state" | grep -qE '^[CN]	'; then
                warn "Drift: directorio local con archivos nuevos/distintos sin adoptar: $target"
                rc=0
            fi
        else
            warn "Drift: tipo inesperado en $target"
            rc=0
        fi
    done <<EOF
$(manifest_rows)
EOF
    return "$rc"
}

install_plugin_deps() {
    local skip="${1:-0}"
    if [ "$skip" = "1" ]; then
        return 0
    fi
    if [ ! -f "$OC_REPO_DIR/opencode/package.json" ]; then
        return 0
    fi
    if command -v npm >/dev/null 2>&1; then
        say "Instalando dependencias de plugins (npm ci) en $OC_CONFIG_DIR ..."
        if (cd "$OC_CONFIG_DIR" && npm ci --no-audit --no-fund >/dev/null 2>&1); then
            log_event INFO "Dependencias npm instaladas en $OC_CONFIG_DIR"
        else
            warn "npm ci falló en $OC_CONFIG_DIR. Instalá las dependencias a mano (npm ci) o revisá la red."
            return 1
        fi
    elif command -v bun >/dev/null 2>&1; then
        say "Instalando dependencias de plugins (bun install) en $OC_CONFIG_DIR ..."
        if (cd "$OC_CONFIG_DIR" && bun install --frozen-lockfile >/dev/null 2>&1); then
            log_event INFO "Dependencias bun instaladas en $OC_CONFIG_DIR"
        else
            warn "bun install falló en $OC_CONFIG_DIR."
            return 1
        fi
    else
        warn "No se encontró npm ni bun; no se pudieron instalar las dependencias de plugins."
        return 1
    fi
}

list_backups() {
    if [ ! -d "$OC_BACKUP_ROOT" ]; then
        return 0
    fi
    find "$OC_BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sort
}
