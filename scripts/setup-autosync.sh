#!/usr/bin/env bash
# setup-autosync.sh — instala/consulta/desinstala la sincronización periódica.
#
# Linux:   systemd --user (timer) o cron como fallback.
# macOS:   launchd (LaunchAgent).
# Windows: usar platform/windows/setup-autosync.ps1
#
# Uso: scripts/setup-autosync.sh [--enable|--disable|--status]
#                               [--interval MINUTOS] [--method auto|systemd|cron|launchd]
#                               [--dry-run]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

ACTION="status"
INTERVAL=""
METHOD="auto"
DRY_RUN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --enable) ACTION="enable"; shift ;;
        --disable) ACTION="disable"; shift ;;
        --status) ACTION="status"; shift ;;
        --interval) INTERVAL="${2:?--interval necesita minutos}"; shift 2 ;;
        --method) METHOD="${2:?--method necesita valor}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Opción desconocida: $1" >&2; exit 2 ;;
    esac
done

require_repo
if [ "$DRY_RUN" -eq 1 ]; then
    OC_DRY_RUN=1
fi
if [ -z "$INTERVAL" ]; then
    INTERVAL="$("$PYTHON_BIN" - "$OC_REPO_DIR/manifest.json" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get("sync", {}).get("autosyncIntervalMinutes", 10))
except Exception:
    print(10)
PY
)"
fi
case "$INTERVAL" in
    ''|*[!0-9]*) die "--interval debe ser un entero de minutos" ;;
esac
[ "$INTERVAL" -ge 1 ] && [ "$INTERVAL" -le 1440 ] || die "--interval debe estar entre 1 y 1440"

OS_NAME="$(uname -s 2>/dev/null || echo unknown)"
SERVICE_NAME="opencode-config-sync"

systemd_user_available() {
    command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1
}

detect_method() {
    if [ "$METHOD" != "auto" ]; then
        echo "$METHOD"; return 0
    fi
    case "$OS_NAME" in
        Linux)
            if systemd_user_available; then echo systemd
            elif command -v crontab >/dev/null 2>&1; then echo cron
            else echo none
            fi
            ;;
        Darwin) echo launchd ;;
        *) echo none ;;
    esac
}

# ---------------------------- Linux: systemd --------------------------------
linux_systemd_enable() {
    local unit_dir="$HOME/.config/systemd/user"
    local svc="$unit_dir/$SERVICE_NAME.service"
    local tmr="$unit_dir/$SERVICE_NAME.timer"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] crear $svc (ExecStart=\"$OC_REPO_DIR/sync.sh\" sync --quiet, cada ${INTERVAL} min)"
        echo "[dry-run] crear $tmr"
        echo "[dry-run] systemctl --user daemon-reload && systemctl --user enable --now $SERVICE_NAME.timer"
        return 0
    fi
    mkdir -p "$unit_dir"
    cat > "$svc" <<EOF
[Unit]
Description=Sync personal OpenCode configuration (opencode-personal-config)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
WorkingDirectory=$OC_REPO_DIR
ExecStart=/usr/bin/env bash "$OC_REPO_DIR/sync.sh" sync --quiet
Environment=GIT_TERMINAL_PROMPT=0
Nice=10
TimeoutStartSec=180
EOF
    cat > "$tmr" <<EOF
[Unit]
Description=Periodic sync of personal OpenCode configuration

[Timer]
OnBootSec=2min
OnUnitActiveSec=${INTERVAL}min
RandomizedDelaySec=60
Persistent=true
Unit=$SERVICE_NAME.service

[Install]
WantedBy=timers.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now "$SERVICE_NAME.timer"
    log_event INFO "Auto-sync systemd habilitado cada ${INTERVAL} min"
    say "Auto-sync activado con systemd --user (timer cada ${INTERVAL} min)."
    echo "  Ver estado: systemctl --user list-timers $SERVICE_NAME.timer"
    echo "  En servidores sin sesión gráfica quizá necesites: loginctl enable-linger $USER"
}

linux_systemd_disable() {
    local unit_dir="$HOME/.config/systemd/user"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] deshabilitar timer y borrar units de $unit_dir"
        return 0
    fi
    if systemctl --user show-environment >/dev/null 2>&1; then
        systemctl --user disable --now "$SERVICE_NAME.timer" >/dev/null 2>&1 || true
    fi
    rm -f "$unit_dir/$SERVICE_NAME.service" "$unit_dir/$SERVICE_NAME.timer"
    if systemctl --user show-environment >/dev/null 2>&1; then
        systemctl --user daemon-reload >/dev/null 2>&1 || true
    fi
    log_event INFO "Auto-sync systemd deshabilitado"
    say "Auto-sync systemd deshabilitado."
}

linux_systemd_status() {
    local svc="$HOME/.config/systemd/user/$SERVICE_NAME.service"
    local tmr="$HOME/.config/systemd/user/$SERVICE_NAME.timer"
    if [ -f "$svc" ] && [ -f "$tmr" ]; then
        echo "Auto-sync (systemd --user): instalado"
        if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
            systemctl --user is-enabled "$SERVICE_NAME.timer" 2>/dev/null | sed 's/^/  timer enabled: /' || true
            systemctl --user list-timers --all "$SERVICE_NAME.timer" --no-pager 2>/dev/null | sed 's/^/  /' || true
        fi
    else
        echo "Auto-sync (systemd --user): no instalado"
    fi
}

# ------------------------------ Linux: cron ---------------------------------
cron_marker="# opencode-config-sync"
linux_cron_enable() {
    command -v crontab >/dev/null 2>&1 || die "crontab no está disponible para el fallback cron."
    local line="*/${INTERVAL} * * * * cd \"$OC_REPO_DIR\" && \"$OC_REPO_DIR/sync.sh\" sync --quiet >>\"$OC_STATE_DIR/autosync.log\" 2>&1 $cron_marker"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] agregar a crontab: $line"
        return 0
    fi
    ensure_state_dir
    local current
    current="$(crontab -l 2>/dev/null || true)"
    {
        printf '%s\n' "$current" | grep -vF "$cron_marker" || true
        printf '%s\n' "$line"
    } | crontab -
    log_event INFO "Auto-sync cron habilitado cada ${INTERVAL} min"
    say "Auto-sync activado con cron (cada ${INTERVAL} min)."
}

linux_cron_disable() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] quitar entrada cron marcada '$cron_marker'"
        return 0
    fi
    if command -v crontab >/dev/null 2>&1; then
        local current
        current="$(crontab -l 2>/dev/null || true)"
        if [ -n "$current" ]; then
            printf '%s\n' "$current" | grep -vF "$cron_marker" | crontab - || true
        fi
    fi
    log_event INFO "Auto-sync cron deshabilitado"
    say "Auto-sync cron deshabilitado."
}

linux_cron_status() {
    if command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -Fq "$cron_marker"; then
        echo "Auto-sync (cron): instalado"
        crontab -l 2>/dev/null | grep -F "$cron_marker" | sed 's/^/  /'
    else
        echo "Auto-sync (cron): no instalado"
    fi
}

# ------------------------------ macOS: launchd -------------------------------
MAC_LABEL="com.opencode-personal-config.sync"
MAC_PLIST="$HOME/Library/LaunchAgents/$MAC_LABEL.plist"

mac_enable() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] crear $MAC_PLIST (cada ${INTERVAL} min) y cargarlo con launchctl"
        return 0
    fi
    mkdir -p "$(dirname "$MAC_PLIST")"
    "$PYTHON_BIN" - "$MAC_PLIST" "$OC_REPO_DIR" "$INTERVAL" "$OC_STATE_DIR" "$MAC_LABEL" <<'PY'
import plistlib, sys
plist_path, repo, interval, state, label = sys.argv[1:6]
data = {
    "Label": label,
    "ProgramArguments": ["/bin/bash", f"{repo}/sync.sh", "sync", "--quiet"],
    "WorkingDirectory": repo,
    "StartInterval": int(interval) * 60,
    "RunAtLoad": True,
    "ProcessType": "Background",
    "EnvironmentVariables": {
        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "GIT_TERMINAL_PROMPT": "0",
    },
    "StandardOutPath": f"{state}/autosync.log",
    "StandardErrorPath": f"{state}/autosync.log",
}
with open(plist_path, "wb") as fh:
    plistlib.dump(data, fh)
PY
    local domain="gui/$(id -u)"
    launchctl bootout "$domain/$MAC_LABEL" >/dev/null 2>&1 || true
    if ! launchctl bootstrap "$domain" "$MAC_PLIST" >/dev/null 2>&1; then
        launchctl unload "$MAC_PLIST" >/dev/null 2>&1 || true
        launchctl load -w "$MAC_PLIST"
    fi
    log_event INFO "Auto-sync launchd habilitado cada ${INTERVAL} min"
    say "Auto-sync activado con launchd ($MAC_LABEL, cada ${INTERVAL} min)."
}

mac_disable() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] descargar $MAC_LABEL y borrar $MAC_PLIST"
        return 0
    fi
    local domain="gui/$(id -u)"
    launchctl bootout "$domain/$MAC_LABEL" >/dev/null 2>&1 || launchctl unload "$MAC_PLIST" >/dev/null 2>&1 || true
    rm -f "$MAC_PLIST"
    log_event INFO "Auto-sync launchd deshabilitado"
    say "Auto-sync launchd deshabilitado."
}

mac_status() {
    if [ -f "$MAC_PLIST" ]; then
        echo "Auto-sync (launchd): instalado ($MAC_PLIST)"
        launchctl print "gui/$(id -u)/$MAC_LABEL" >/dev/null 2>&1 && echo "  agente cargado" || echo "  agente no cargado actualmente"
    else
        echo "Auto-sync (launchd): no instalado"
    fi
}

echo "== opencode-personal-config :: auto-sync ($OS_NAME) =="
if [ "$OS_NAME" = "Windows_NT" ] || [ "${OS_NAME#MINGW}" != "$OS_NAME" ] || [ "${OS_NAME#MSYS}" != "$OS_NAME" ]; then
    echo "En Windows usá platform/windows/setup-autosync.ps1 (o install.ps1 -AutoSync)."
    exit 0
fi

case "$ACTION" in
    status)
        case "$OS_NAME" in
            Linux)
                linux_systemd_status
                linux_cron_status
                ;;
            Darwin)
                mac_status
                ;;
            *)
                echo "Sistema no soportado por este script: $OS_NAME"
                ;;
        esac
        ;;
    enable)
        chosen="$(detect_method)"
        case "$chosen" in
            systemd) linux_systemd_enable ;;
            cron) linux_cron_enable ;;
            launchd) mac_enable ;;
            *) die "No se detectó systemd --user, cron ni launchd. Configurá un scheduler manualmente." ;;
        esac
        ;;
    disable)
        case "$OS_NAME" in
            Linux)
                linux_systemd_disable
                linux_cron_disable
                ;;
            Darwin) mac_disable ;;
            *) die "Sistema no soportado: $OS_NAME" ;;
        esac
        ;;
esac
