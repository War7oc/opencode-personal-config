#!/usr/bin/env bash
# sync.sh — sincronización Git de la configuración personal de OpenCode.
#
# Uso:
#   ./sync.sh status [--offline]      SYNC STATUS: cambios locales, remoto, enlaces y conflictos
#   ./sync.sh push                    SYNC PUSH: adopta cambios locales, commitea y sube
#   ./sync.sh pull                    SYNC PULL: descarga e integra cambios remotos sin pisar lo local
#   ./sync.sh sync                    SYNC completo seguro: adopta, commitea, integra y sube
#   ./sync.sh backup                  Crea un backup local de las rutas gestionadas
#   ./sync.sh backups                 Lista backups
#   ./sync.sh restore <id|latest>     Restaura un backup (crea backup de seguridad antes)
#   ./sync.sh ignore [--shared] PAT   Excluye rutas/patrones de Git (local o compartido)
#   ./sync.sh log [--lines N]         Muestra el registro de sincronizaciones
#   ./sync.sh doctor                  Diagnóstico completo (entorno, enlaces, secretos)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
source "$SCRIPT_DIR/scripts/lib.sh"

ACTION="${1:-status}"
if [ $# -gt 0 ]; then shift; fi

OFFLINE=0
SHARED=0
LINES=80
POSITIONAL=()
while [ $# -gt 0 ]; do
    case "$1" in
        --quiet) OC_QUIET=1; export OC_QUIET; shift ;;
        --offline) OFFLINE=1; shift ;;
        --shared) SHARED=1; shift ;;
        --lines) LINES="${2:?--lines necesita un número}"; shift 2 ;;
        -h|--help) ACTION="help"; shift ;;
        *) POSITIONAL+=("$1"); shift ;;
    esac
done

usage() {
    cat <<'EOF'
Uso: ./sync.sh <comando> [opciones]

Comandos:
  status [--offline]       Muestra cambios locales, estado remoto (adelante/detrás),
                           enlaces de configuración y conflictos/potenciales conflictos.
  push                     Adopta cambios hechos en las rutas vivas, commitea y sube a origin.
  pull                     Descarga cambios remotos. Si hay modificaciones locales sin commitear,
                           se detiene sin sobrescribir. Ante conflicto, aborta y deja backup.
  sync                     Sincronización completa: adopta, commitea, integra remoto y sube.
  backup                   Backup manual de las rutas gestionadas.
  backups                  Lista backups disponibles.
  restore <id|latest>      Restaura un backup en las rutas vivas (hace backup de seguridad antes).
  ignore [--shared] PAT    Agrega PAT a .git/info/exclude (local) o .gitignore (--shared).
  log [--lines N]          Últimas líneas del registro de sincronización.
  doctor                   Verifica dependencias, repo, hooks, enlaces y escaneo de secretos.

Opciones globales:
  --quiet                  Salida mínima por consola (el log se sigue escribiendo).
  --offline                En status/doctor no consulta el remoto.
  --shared                 Para 'ignore': modifica .gitignore versionado en vez de exclude local.
  --lines N                Para 'log': cantidad de líneas (default 80).
EOF
}

redact_text() {
    printf '%s' "$1" | redact_stream
}

fetch_origin() {
    local out
    if ! out="$(GIT_TERMINAL_PROMPT=0 git -C "$OC_REPO_DIR" fetch origin --prune 2>&1)"; then
        printf '%s\n' "$out" | redact_stream >&2
        err "No se pudo consultar el remoto origin. Verificá red y autenticación ('gh auth login' + 'gh auth setup-git' o SSH)."
        log_event ERROR "Fetch fallido"
        return 1
    fi
    return 0
}

remote_branch_exists() {
    local branch="$1"
    git -C "$OC_REPO_DIR" show-ref --verify --quiet "refs/remotes/origin/$branch"
}

ab_counts() {
    # Imprime: "<ahead> <behind>"
    local branch="$1" counts
    counts="$(git -C "$OC_REPO_DIR" rev-list --left-right --count "HEAD...origin/$branch" 2>/dev/null || true)"
    if [ -z "$counts" ]; then
        echo "0 0"
    else
        printf '%s\n' "$counts" | tr '\t' ' '
    fi
}

update_deps_if_lock_changed() {
    local old="$1" new="$2"
    [ -n "$old" ] && [ -n "$new" ] && [ "$old" != "$new" ] || return 0
    if git -C "$OC_REPO_DIR" diff --name-only "$old" "$new" | grep -qx 'opencode/package-lock.json'; then
        say "package-lock.json cambió; actualizando dependencias de plugins..."
        install_plugin_deps 0 || warn "No se actualizaron las dependencias automáticamente."
    fi
}

commit_local_changes() {
    local message="$1"
    ensure_hooks
    if [ -z "$(git -C "$OC_REPO_DIR" status --porcelain)" ]; then
        return 0
    fi
    if ! run_scan_worktree; then
        err "Escaneo de secretos bloqueó el commit. No se commiteó nada."
        return 1
    fi
    git -C "$OC_REPO_DIR" add -A
    if git -C "$OC_REPO_DIR" diff --cached --quiet; then
        return 0
    fi
    if ! git -C "$OC_REPO_DIR" commit -m "$message"; then
        git -C "$OC_REPO_DIR" reset -q
        err "El commit fue rechazado (hook pre-commit/secretos). Cambios quedan sin commitear."
        return 1
    fi
    local short
    short="$(git -C "$OC_REPO_DIR" rev-parse --short HEAD)"
    say "Commit creado: $short"
    return 0
}

merge_remote() {
    local branch="$1" old new out conflicts
    backup_managed "pre-merge" || true
    old="$(git -C "$OC_REPO_DIR" rev-parse HEAD)"
    if ! out="$(git -C "$OC_REPO_DIR" merge --no-edit "origin/$branch" 2>&1)"; then
        printf '%s\n' "$out" | redact_stream >&2
        conflicts="$(git -C "$OC_REPO_DIR" diff --name-only --diff-filter=U || true)"
        if [ -n "$conflicts" ]; then
            err "Conflicto de merge en: $(printf '%s' "$conflicts" | tr '\n' ' ')"
        fi
        git -C "$OC_REPO_DIR" merge --abort >/dev/null 2>&1 || true
        err "Merge abortado. No se sobrescribieron cambios locales${OC_BACKUP_DIR:+; backup: $OC_BACKUP_DIR}."
        log_event ERROR "Conflicto de merge con origin/$branch; abortado"
        return 2
    fi
    new="$(git -C "$OC_REPO_DIR" rev-parse HEAD)"
    if [ "$old" != "$new" ]; then
        say "Repo actualizado con origin/$branch ($(git -C "$OC_REPO_DIR" rev-parse --short "$old") -> $(git -C "$OC_REPO_DIR" rev-parse --short "$new"))."
        log_event INFO "Integrado origin/$branch: $old -> $new"
        ensure_links || warn "Algunos enlaces requieren revisión (ver sync.sh status)."
        update_deps_if_lock_changed "$old" "$new"
    fi
    return 0
}

publish_config() {
    local branch attempt out
    if ! collect_live_changes; then
        err "No se pudieron adoptar todas las rutas locales. Revisá 'sync.sh status'."
        return 1
    fi
    commit_local_changes "chore(sync): actualizar configuración personal de OpenCode" || return 1

    if ! git_has_remote; then
        warn "No hay remoto 'origin' configurado; los cambios quedaron commiteados solo en local."
        log_event WARN "Push omitido: sin remoto origin"
        return 0
    fi

    branch="$(current_branch)"
    attempt=1
    while [ "$attempt" -le 3 ]; do
        fetch_origin || return 1
        if remote_branch_exists "$branch"; then
            local ahead behind
            read -r ahead behind <<EOF
$(ab_counts "$branch")
EOF
            if [ "${behind:-0}" -gt 0 ]; then
                merge_remote "$branch" || return $?
            fi
        fi
        out="$(GIT_TERMINAL_PROMPT=0 git -C "$OC_REPO_DIR" push -u origin "$branch" 2>&1)" && {
            say "Push completado: origin/$branch ($(git -C "$OC_REPO_DIR" rev-parse --short HEAD))."
            return 0
        }
        if printf '%s' "$out" | grep -Eqi 'non-fast-forward|fetch first|rejected'; then
            if [ "$attempt" -lt 3 ]; then
                warn "Push rechazado porque el remoto avanzó; reintentando integración ($attempt/3)..."
                attempt=$((attempt + 1))
                continue
            fi
        fi
        printf '%s\n' "$out" | redact_stream >&2
        err "Push falló. Revisá autenticación/permisos (repo privado) y reintentá."
        log_event ERROR "Push fallido a origin/$branch"
        return 1
    done
    return 1
}

pull_config() {
    local branch out old new ahead behind
    if git_in_progress; then
        err "Hay una operación de Git en curso (merge/rebase). Resolvela o abortala antes de sincronizar."
        return 2
    fi
    if [ -n "$(git -C "$OC_REPO_DIR" status --porcelain)" ]; then
        err "Hay cambios locales sin commitear. No se descarga nada para no pisarlos."
        echo "      Usá './sync.sh status' para verlos, './sync.sh push' para subirlos o './sync.sh sync'." >&2
        log_event WARN "Pull omitido: cambios locales sin commitear"
        return 1
    fi
    if pull_has_local_drift; then
        err "Hay cambios locales en las rutas vivas sin adoptar al repo. No se descarga nada para no pisarlos."
        echo "      Usá './sync.sh status', luego './sync.sh push' (o './sync.sh sync') para adoptarlos." >&2
        log_event WARN "Pull omitido: drift en rutas vivas"
        return 1
    fi
    if ! git_has_remote; then
        say "Sin remoto 'origin' configurado; nada para descargar."
        return 0
    fi
    fetch_origin || return 1
    branch="$(current_branch)"
    if ! remote_branch_exists "$branch"; then
        say "La rama origin/$branch todavía no existe; ejecutá './sync.sh push' para crearla."
        return 0
    fi
    read -r ahead behind <<EOF
$(ab_counts "$branch")
EOF
    if [ "${behind:-0}" -eq 0 ]; then
        if [ "${ahead:-0}" -gt 0 ]; then
            say "Al día con el remoto; tenés $ahead commit(s) locales listos para subir con './sync.sh push'."
        else
            say "Al día con origin/$branch. No hay cambios remotos."
        fi
        log_event INFO "Pull: sin cambios remotos (ahead=$ahead behind=$behind)"
        return 0
    fi
    if [ "${ahead:-0}" -gt 0 ]; then
        merge_remote "$branch" || return $?
        say "Integración lista. Ejecutá './sync.sh push' para subir los commits locales."
        return 0
    fi
    # Solo remoto adelante: fast-forward seguro con backup previo.
    backup_managed "pre-pull" || true
    old="$(git -C "$OC_REPO_DIR" rev-parse HEAD)"
    if ! out="$(git -C "$OC_REPO_DIR" merge --ff-only "origin/$branch" 2>&1)"; then
        printf '%s\n' "$out" | redact_stream >&2
        err "No se pudo aplicar fast-forward de origin/$branch."
        log_event ERROR "Fast-forward fallido"
        return 2
    fi
    new="$(git -C "$OC_REPO_DIR" rev-parse HEAD)"
    say "Actualizado desde origin/$branch: $behind commit(s) nuevo(s) ($(git -C "$OC_REPO_DIR" rev-parse --short "$old") -> $(git -C "$OC_REPO_DIR" rev-parse --short "$new"))."
    log_event INFO "Pull aplicado: $old -> $new ($behind commits)"
    ensure_links || warn "Algunos enlaces requieren revisión (ver sync.sh status)."
    update_deps_if_lock_changed "$old" "$new"
    return 0
}

print_link_status() {
    local src="$1" tgt="$2" kind="$3" req="$4" source target rc=0
    source="$OC_REPO_DIR/$src"
    target="$(target_for "$tgt")"
    if [ -L "$target" ]; then
        if resolves_to "$target" "$source"; then
            printf '  ok        %-22s -> %s\n' "$tgt" "$src"
        else
            printf '  AJENO     %-22s apunta a otro destino\n' "$tgt"
            rc=1
        fi
        return "$rc"
    fi
    if [ -e "$target" ]; then
        if [ "$kind" = "file" ]; then
            if [ -f "$source" ] && "$PYTHON_BIN" "$OC_TOOL" same "$source" "$target"; then
                printf '  REAL=     %-22s idéntico al repo pero sin symlink (re-enlazar con install.sh)\n' "$tgt"
            elif [ ! -e "$source" ]; then
                printf '  ADOPTAR   %-22s archivo nuevo local se incorpora en próximo push\n' "$tgt"
            else
                printf '  DRIFT     %-22s archivo real distinto del repo (se adopta en próximo push)\n' "$tgt"
            fi
        else
            local state conflicts newf
            state="$("$PYTHON_BIN" "$OC_TOOL" dir-state "$source" "$target" 2>/dev/null || true)"
            conflicts="$(printf '%s\n' "$state" | grep -c '^C	' || true)"
            newf="$(printf '%s\n' "$state" | grep -c '^N	' || true)"
            if [ "${conflicts:-0}" -gt 0 ]; then
                printf '  REAL!     %-22s directorio real con %s archivo(s) distinto(s) al repo\n' "$tgt" "$conflicts"
                rc=1
            elif [ "${newf:-0}" -gt 0 ]; then
                printf '  ADOPTAR   %-22s directorio real con %s archivo(s) nuevos se incorporan en próximo push\n' "$tgt" "$newf"
            else
                printf '  REAL      %-22s directorio real sin enlazar\n' "$tgt"
            fi
        fi
        return "$rc"
    fi
    if [ -e "$source" ]; then
        printf '  FALTA     %-22s falta el enlace (repo tiene %s)\n' "$tgt" "$src"
        rc=1
    else
        printf '  opcional  %-22s sin archivo en repo todavía\n' "$tgt"
    fi
    return "$rc"
}

cmd_status() {
    local branch remote_status ahead behind changed local_tmp remote_tmp overlap links_bad=0 inprog=0
    echo "== opencode-personal-config :: estado =="
    echo "Repo:    $OC_REPO_DIR"
    echo "Config:  $OC_CONFIG_DIR"
    branch="$(current_branch)"
    echo "Rama:    $branch"
    if git_has_remote; then
        echo "Remoto:  origin -> $(remote_url_redacted)"
    else
        echo "Remoto:  (sin origin configurado)"
    fi
    echo "Commit:  $(git -C "$OC_REPO_DIR" log -1 --format='%h %cs %s' 2>/dev/null || echo 'sin commits')"

    if git_in_progress; then
        inprog=1
        echo
        echo "CONFLICTO/OPERACIÓN EN CURSO: hay un merge/rebase a medio resolver."
        git -C "$OC_REPO_DIR" diff --name-only --diff-filter=U 2>/dev/null | sed 's/^/  conflicto: /' || true
    fi

    changed="$(git -C "$OC_REPO_DIR" status --porcelain=v1 || true)"
    echo
    if [ -n "$changed" ]; then
        echo "Cambios locales sin commitear:"
        printf '%s\n' "$changed" | sed 's/^/  /'
    else
        echo "Working tree de Git: limpio."
    fi

    echo
    if ! git_has_remote; then
        echo "Sincronización remota: sin remoto (solo local)."
    elif [ "$OFFLINE" -eq 1 ]; then
        echo "Sincronización remota: no consultada (--offline)."
    else
        if fetch_origin >/dev/null 2>&1; then
            if remote_branch_exists "$branch"; then
                read -r ahead behind <<EOF
$(ab_counts "$branch")
EOF
                if [ "${ahead:-0}" -eq 0 ] && [ "${behind:-0}" -eq 0 ]; then
                    echo "Sincronización remota: AL DÍA con origin/$branch."
                elif [ "${behind:-0}" -eq 0 ]; then
                    echo "Sincronización remota: $ahead commit(s) locales ADELANTE (sin subir)."
                elif [ "${ahead:-0}" -eq 0 ]; then
                    echo "Sincronización remota: DESACTUALIZADO, $behind commit(s) DETRÁS de origin/$branch (hacer './sync.sh pull')."
                else
                    echo "Sincronización remota: DIVERGIDO ($ahead adelante, $behind detrás). './sync.sh pull' integra o './sync.sh sync'."
                fi
                # Potenciales conflictos: archivos tocados localmente y también en remoto.
                local_tmp="$(mktemp "${TMPDIR:-/tmp}/oc-local.XXXXXX")"
                remote_tmp="$(mktemp "${TMPDIR:-/tmp}/oc-remote.XXXXXX")"
                {
                    git -C "$OC_REPO_DIR" diff --name-only HEAD 2>/dev/null || true
                    git -C "$OC_REPO_DIR" diff --cached --name-only 2>/dev/null || true
                    git -C "$OC_REPO_DIR" ls-files --others --exclude-standard 2>/dev/null || true
                } | sort -u > "$local_tmp"
                git -C "$OC_REPO_DIR" diff --name-only "HEAD..origin/$branch" 2>/dev/null | sort -u > "$remote_tmp" || true
                overlap="$(comm -12 "$local_tmp" "$remote_tmp" || true)"
                rm -f "$local_tmp" "$remote_tmp"
                if [ -n "$overlap" ]; then
                    echo "  CONFLICTO POTENCIAL (tocados local y remotamente):"
                    printf '%s\n' "$overlap" | sed 's/^/    /'
                    inprog=1
                fi
                if [ "${behind:-0}" -gt 0 ]; then
                    echo "  Archivos cambiados en remoto:"
                    git -C "$OC_REPO_DIR" diff --name-only "HEAD..origin/$branch" | sed 's/^/    /'
                fi
            else
                echo "Sincronización remota: origin/$branch todavía no existe (primer push pendiente)."
            fi
        else
            echo "Sincronización remota: no se pudo consultar origin (red/auth)."
        fi
    fi

    echo
    echo "Enlaces de configuración:"
    while IFS=$'\t' read -r src tgt kind req; do
        [ -n "$src" ] || continue
        if ! print_link_status "$src" "$tgt" "$kind" "$req"; then
            links_bad=$((links_bad + 1))
        fi
    done <<EOF
$(manifest_rows)
EOF
    if [ "$links_bad" -gt 0 ]; then
        echo "  ($links_bad ruta(s) requieren atención)"
    fi

    echo
    echo "Backups: $(list_backups | wc -l | tr -d ' ') disponible(s) en $OC_BACKUP_ROOT"
    echo "Log:     $OC_LOG_FILE"
    if [ "$inprog" -eq 1 ]; then
        echo
        echo "Resultado: hay conflictos o una operación pendiente de resolución."
    elif [ -n "$changed" ]; then
        echo
        echo "Resultado: cambios locales listos para './sync.sh push' (o './sync.sh sync')."
    fi
    return 0
}

cmd_doctor() {
    local rc=0
    echo "== opencode-personal-config :: doctor =="
    echo "Sistema: $(uname -srm 2>/dev/null || echo desconocido)"
    command -v git >/dev/null 2>&1 && echo "  ok  git $(git --version | awk '{print $3}')" || { echo "  FALTA git"; rc=1; }
    if find_python; then echo "  ok  $("$PYTHON_BIN" --version 2>&1)"; else rc=1; fi
    for c in node npm bun opencode gh; do
        if command -v "$c" >/dev/null 2>&1; then
            case "$c" in
                opencode) echo "  ok  opencode $(opencode --version 2>/dev/null | head -n1)" ;;
                node|npm|bun) echo "  ok  $c $("$c" --version 2>/dev/null | head -n1)" ;;
                gh) echo "  ok  gh $(gh --version 2>/dev/null | head -n1 | awk '{print $3}')" ;;
            esac
        else
            echo "  --  $c no instalado (opcional)"
        fi
    done
    [ -d "$OC_REPO_DIR/.git" ] && echo "  ok  repo Git" || { echo "  FALTA repo Git"; rc=1; }
    if "$PYTHON_BIN" -c 'import json,sys; json.load(open(sys.argv[1]))' "$OC_MANIFEST" 2>/dev/null; then
        echo "  ok  manifest.json válido"
    else
        echo "  ERROR manifest.json inválido"; rc=1
    fi
    local hooks_path
    hooks_path="$(git -C "$OC_REPO_DIR" config --get core.hooksPath || true)"
    if [ "$hooks_path" = ".githooks" ] && [ -x "$OC_REPO_DIR/.githooks/pre-commit" ]; then
        echo "  ok  hook pre-commit activo (.githooks)"
    else
        echo "  ERROR hook pre-commit no activo (ejecutá ./install.sh)"; rc=1
    fi
    if git_has_remote; then
        echo "  ok  remoto origin: $(remote_url_redacted)"
        if command -v gh >/dev/null 2>&1; then
            gh auth status >/dev/null 2>&1 && echo "  ok  gh autenticado" || echo "  --  gh sin autenticación (necesario para clonar/push HTTPS)"
        fi
    else
        echo "  --  remoto origin sin configurar"
    fi
    echo
    echo "-- Escaneo de secretos sobre archivos versionados --"
    if run_scan_tracked; then
        echo "  ok  sin secretos detectados en archivos versionados"
    else
        echo "  ERROR: el escáner encontró problemas en archivos versionados"; rc=1
    fi
    echo
    echo "-- Estado --"
    cmd_status || rc=1
    if [ -x "$OC_REPO_DIR/scripts/setup-autosync.sh" ]; then
        echo
        "$OC_REPO_DIR/scripts/setup-autosync.sh" --status || true
    fi
    return "$rc"
}

cmd_backup() {
    acquire_lock
    trap 'release_lock' EXIT
    if backup_managed "manual"; then
        say "Backup creado en: $OC_BACKUP_DIR"
    else
        say "No había archivos gestionados para respaldar."
    fi
}

cmd_restore() {
    local id="${POSITIONAL[0]:-}" backup_path
    if [ -z "$id" ]; then
        echo "Backups disponibles:"
        list_backups | sed 's/^/  /'
        echo "Uso: ./sync.sh restore <id|latest>"
        return 2
    fi
    if [ "$id" = "latest" ]; then
        backup_path="$(list_backups | tail -n 1)"
        if [ -n "$backup_path" ]; then
            backup_path="$OC_BACKUP_ROOT/$backup_path"
        fi
    elif [ -d "$id" ]; then
        backup_path="$id"
    else
        backup_path="$OC_BACKUP_ROOT/$id"
    fi
    [ -d "$backup_path" ] || die "No se encontró el backup: $id"
    acquire_lock
    trap 'release_lock' EXIT
    backup_managed "pre-restore" || true
    "$PYTHON_BIN" "$OC_TOOL" restore "$HOME" "$backup_path" || die "Restauración falló."
    log_event WARN "Backup restaurado: $backup_path (backup previo: ${OC_BACKUP_DIR:-n/a})"
    say "Backup restaurado en las rutas vivas: $(basename "$backup_path")"
    echo "Nota: las rutas restauradas quedaron como archivos reales; './sync.sh push' las adopta al repo o './install.sh --force' las reenlaza."
}

cmd_ignore() {
    [ "${#POSITIONAL[@]}" -gt 0 ] || { err "Falta el patrón a excluir. Uso: ./sync.sh ignore [--shared] PATRÓN"; return 2; }
    local file
    if [ "$SHARED" -eq 1 ]; then
        file="$OC_REPO_DIR/.gitignore"
        say "Modo compartido: se agrega a .gitignore (se versiona al hacer push)."
    else
        file="$OC_REPO_DIR/.git/info/exclude"
        mkdir -p "$(dirname "$file")"
        say "Modo local: se agrega a .git/info/exclude (no se comparte entre PCs)."
    fi
    local pat
    for pat in "${POSITIONAL[@]}"; do
        if grep -Fxq -- "$pat" "$file" 2>/dev/null; then
            say "Ya estaba excluido: $pat"
        else
            printf '%s\n' "$pat" >> "$file"
            log_event INFO "Patrón de exclusión agregado a $(basename "$file")"
            say "Excluido: $pat"
        fi
    done
}

case "$ACTION" in
    status)
        require_repo
        cmd_status
        ;;
    pull)
        require_repo
        acquire_lock
        trap 'release_lock' EXIT
        pull_config
        ;;
    push)
        require_repo
        acquire_lock
        trap 'release_lock' EXIT
        publish_config
        ;;
    sync)
        require_repo
        acquire_lock
        trap 'release_lock' EXIT
        rc=0
        # Registrar automáticamente notas del inbox antes de sincronizar.
        if [ -x "$OC_REPO_DIR/scripts/auto-learn.sh" ]; then
            echo "-- Registrando notas del inbox --"
            "$OC_REPO_DIR/scripts/auto-learn.sh" || true
        fi
        publish_config || rc=$?
        if [ "$rc" -eq 0 ]; then
            log_event INFO "Sync completo finalizado correctamente"
        else
            log_event ERROR "Sync completo finalizó con código $rc"
        fi
        exit "$rc"
        ;;
    backup)
        require_repo
        cmd_backup
        ;;
    backups)
        require_repo
        list_backups
        ;;
    restore)
        require_repo
        cmd_restore
        ;;
    ignore|exclude)
        require_repo
        cmd_ignore
        ;;
    log)
        require_repo
        if [ -f "$OC_LOG_FILE" ]; then
            tail -n "$LINES" "$OC_LOG_FILE"
        else
            echo "Todavía no hay registro en $OC_LOG_FILE"
        fi
        ;;
    doctor)
        require_repo
        cmd_doctor
        ;;
    help|-h|--help)
        usage
        ;;
    *)
        echo "Comando desconocido: $ACTION" >&2
        usage >&2
        exit 2
        ;;
esac
