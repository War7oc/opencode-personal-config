#!/usr/bin/env bash
# smoke-test.sh — prueba de humo aislada de opencode-personal-config.
#
# Crea un HOME temporal, un remoto Git bare local y dos "máquinas" (clones)
# para verificar instalación, backups, conflictos, secretos, push/pull/sync,
# restore, drift y auto-sync dry-run. No toca la configuración real del usuario.
#
# Uso: tests/smoke-test.sh [--keep]
set -euo pipefail

SRC_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEEP="${1:-}"
if [ "$KEEP" != "--keep" ]; then
    TRAIL_CLEANUP=1
else
    TRAIL_CLEANUP=0
fi

TMP_ROOT="${TMPDIR:-/tmp}/oc-smoke-$$"
rm -rf "$TMP_ROOT"
mkdir -p "$TMP_ROOT"
cleanup() {
    if [ "$TRAIL_CLEANUP" -eq 1 ]; then
        rm -rf "$TMP_ROOT"
    else
        echo "Sandbox conservado en: $TMP_ROOT"
    fi
}
trap cleanup EXIT

export GIT_AUTHOR_NAME="OC Smoke Test"
export GIT_AUTHOR_EMAIL="smoke@example.invalid"
export GIT_COMMITTER_NAME="OC Smoke Test"
export GIT_COMMITTER_EMAIL="smoke@example.invalid"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL || true
export GIT_TERMINAL_PROMPT=0
# Aislar la config global de Git (identidad vía variables de entorno).
export HOME="$TMP_ROOT/home-admin"
mkdir -p "$HOME"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1" >&2; }
check() {
    # check "descripción" comando...
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}
expect_file_contains() {
    local desc="$1" file="$2" needle="$3"
    if [ -f "$file" ] && grep -Fq -- "$needle" "$file"; then pass "$desc"; else fail "$desc ($file no contiene '$needle')"; fi
}
expect_link_to() {
    local desc="$1" link="$2" target="$3"
    if [ -L "$link" ] && [ "$(readlink -f "$link" 2>/dev/null || true)" = "$(readlink -f "$target" 2>/dev/null || true)" ]; then
        pass "$desc"
    else
        fail "$desc ($link no enlaza a $target)"
    fi
}

echo "== smoke test :: $SRC_REPO =="
echo "Sandbox: $TMP_ROOT"

# ---------------------------------------------------------------------------
# 1. Preparar repo "semilla" y remoto bare local
# ---------------------------------------------------------------------------
echo "-- 1) Repo semilla + remoto bare --"
SEED="$TMP_ROOT/seed"
mkdir -p "$SEED"
(
    cd "$SRC_REPO"
    tar --exclude='.git' --exclude='__pycache__' --exclude='node_modules' \
        --exclude='.pytest_cache' -cf - . | (cd "$SEED" && tar -xf -)
)
mkdir -p "$SEED/opencode/agents" "$SEED/opencode/skills" "$SEED/opencode/commands" "$SEED/opencode/plugins"
git -C "$SEED" init -q -b main
git -C "$SEED" config core.hooksPath .githooks
git -C "$SEED" config user.name "OC Smoke Test"
git -C "$SEED" config user.email "smoke@example.invalid"
chmod +x "$SEED/.githooks/pre-commit"
if git -C "$SEED" add -A && git -C "$SEED" commit -q -m "chore: seed personal OpenCode config"; then
    pass "commit semilla pasa el hook pre-commit (escaneo de secretos)"
else
    fail "commit semilla bloqueado por el hook/escáner"
    exit 1
fi

REMOTE="$TMP_ROOT/remote.git"
git init -q --bare "$REMOTE"
git -C "$REMOTE" symbolic-ref HEAD refs/heads/main
git -C "$SEED" remote add origin "$REMOTE"
git -C "$SEED" push -q -u origin main

# ---------------------------------------------------------------------------
# 2. Máquina A: instalación con conflictos, --force, backups, adopción
# ---------------------------------------------------------------------------
echo "-- 2) Máquina A: install, conflictos, backups y adopción --"
HOME_A="$TMP_ROOT/homeA"
CFG_A="$HOME_A/.config/opencode"
mkdir -p "$CFG_A/agents" "$CFG_A/skills" "$HOME_A/.local/share/opencode"
cp "$SEED/opencode/opencode.jsonc" "$CFG_A/opencode.jsonc"          # idéntico
printf '{"diffs":{"wrap":"none"},"local":"divergente"}\n' > "$CFG_A/cli.json"  # divergente
printf '{"secret":"LOCAL_SERVICE_PASSWORD_PLACEHOLDER"}\n' > "$CFG_A/service.json"         # local, no gestionado
: > "$CFG_A/opencode.json"                                                     # vacío preexistente
printf '{"local":"auth"}\n' > "$HOME_A/.local/share/opencode/auth.json"        # credencial local
printf '# Instrucciones locales\n' > "$CFG_A/AGENTS.md"                        # nuevo -> adoptar
printf '# Agente local\n' > "$CFG_A/agents/local.md"                           # nuevo -> adoptar
printf 'contenido ignorable\n' > "$CFG_A/agents/auth.json"                     # sensible dentro de dir -> no adoptar

git clone -q "$REMOTE" "$TMP_ROOT/repoA"
REPO_A="$TMP_ROOT/repoA"
run_a() { HOME="$HOME_A" "$@"; }

# Primer install: debe detectar conflicto en cli.json y abortar sin tocar nada,
# aunque sí puede adoptar archivos nuevos (eso ocurre en la fase de aplicación).
if run_a "$REPO_A/install.sh" --dry-run --skip-deps --skip-opencode-check >"$TMP_ROOT/a-dry.log" 2>&1; then
    fail "install --dry-run debía detectar conflicto en cli.json"
else
    rc=$?
    if [ "$rc" -eq 3 ]; then pass "install --dry-run aborta con código 3 ante conflicto"; else fail "código inesperado en dry-run con conflicto: $rc"; fi
fi
check "dry-run no modifica cli.json real" test -f "$CFG_A/cli.json"
check "dry-run no modifica repo (opencode.jsonc sin enlazar)" test ! -L "$CFG_A/opencode.jsonc"

if run_a "$REPO_A/install.sh" --skip-deps --skip-opencode-check >"$TMP_ROOT/a-conflict.log" 2>&1; then
    fail "install sin --force debía abortar por conflicto"
else
    rc=$?
    if [ "$rc" -eq 3 ]; then pass "install sin --force aborta con código 3"; else fail "código inesperado install conflicto: $rc"; fi
fi
expect_file_contains "cli.json local intacto tras abortar" "$CFG_A/cli.json" '"local":"divergente"'
check "ningún backup creado al abortar" bash -c "! ls -A '$HOME_A/.local/state/opencode-config-sync/backups' 2>/dev/null | grep -q ."

if run_a timeout 60 "$REPO_A/install.sh" --force --skip-deps --skip-opencode-check >"$TMP_ROOT/a-install.log" 2>&1; then
    pass "install --force completa"
else
    fail "install --force falló (ver $TMP_ROOT/a-install.log)"
    sed -n '1,80p' "$TMP_ROOT/a-install.log" >&2
    exit 1
fi
expect_link_to "opencode.jsonc enlazado al repo" "$CFG_A/opencode.jsonc" "$REPO_A/opencode/opencode.jsonc"
expect_link_to "cli.json enlazado al repo" "$CFG_A/cli.json" "$REPO_A/opencode/cli.json"
expect_link_to "AGENTS.md adoptado y enlazado" "$CFG_A/AGENTS.md" "$REPO_A/opencode/AGENTS.md"
expect_link_to "directorio agents adoptado y enlazado" "$CFG_A/agents" "$REPO_A/opencode/agents"
expect_link_to "directorio skills enlazado" "$CFG_A/skills" "$REPO_A/opencode/skills"
check "agente local adoptado en repo" test -f "$REPO_A/opencode/agents/local.md"
check "auth.json dentro de agents NO se copió al repo" test ! -e "$REPO_A/opencode/agents/auth.json"
check "backup de install creado" bash -c "ls -A '$HOME_A/.local/state/opencode-config-sync/backups' | grep -q -- '-install$'"
BACKUP_A="$(ls -d "$HOME_A/.local/state/opencode-config-sync/backups/"*-install | head -n1)"
expect_file_contains "backup contiene cli.json original" "$BACKUP_A/files/.config/opencode/cli.json" '"local":"divergente"'
expect_file_contains "service.json local preservado intacto" "$CFG_A/service.json" 'LOCAL_SERVICE_PASSWORD_PLACEHOLDER'
check "service.json no está en el repo" test ! -e "$REPO_A/opencode/service.json"
check "opencode.json vacío local preservado" test -f "$CFG_A/opencode.json"
expect_file_contains "auth.json local preservado" "$HOME_A/.local/share/opencode/auth.json" '"local":"auth"'
check "hook pre-commit activo en repo A" bash -c "[ \"\$(git -C '$REPO_A' config core.hooksPath)\" = .githooks ]"

# ---------------------------------------------------------------------------
# 3. Sync push de A (incluye archivos adoptados)
# ---------------------------------------------------------------------------
echo "-- 3) Sync push/pull/status básico --"
if run_a "$REPO_A/sync.sh" push >"$TMP_ROOT/a-push.log" 2>&1; then
    pass "sync push A sube commit de adopción"
else
    fail "sync push A falló"; sed -n '1,80p' "$TMP_ROOT/a-push.log" >&2
fi
check "remoto tiene AGENTS.md" bash -c "git -C '$REMOTE' show main:opencode/AGENTS.md"
check "remoto tiene agents/local.md" bash -c "git -C '$REMOTE' show main:opencode/agents/local.md"

if run_a "$REPO_A/sync.sh" status --offline >"$TMP_ROOT/a-status.log" 2>&1; then
    pass "sync status --offline funciona"
else
    fail "sync status --offline falló"
fi
expect_file_contains "status --offline indica que no consultó el remoto" "$TMP_ROOT/a-status.log" "no consultada (--offline)"
if run_a "$REPO_A/sync.sh" status >"$TMP_ROOT/a-status-online.log" 2>&1; then
    pass "sync status online funciona"
else
    fail "sync status online falló"
fi
expect_file_contains "status online informa al día" "$TMP_ROOT/a-status-online.log" "AL DÍA"

# ---------------------------------------------------------------------------
# 4. Escáner de secretos: bloqueo pre-commit y en push
# ---------------------------------------------------------------------------
echo "-- 4) Escáner de secretos --"
FAKE_GH="ghp_$(printf 'A%.0s' $(seq 1 36))"
printf 'token = %s\n' "$FAKE_GH" > "$CFG_A/agents/fuga.md"
if run_a "$REPO_A/sync.sh" push >"$TMP_ROOT/a-secret.log" 2>&1; then
    fail "sync push debía bloquear un token en agents/fuga.md"
else
    pass "sync push bloquea token en archivo nuevo"
fi
check "no se commiteó el archivo con token" bash -c "! git -C '$REPO_A' ls-files --error-unmatch opencode/agents/fuga.md >/dev/null 2>&1"
check "log de sync no contiene el token" bash -c "! grep -Fq '$FAKE_GH' '$HOME_A/.local/state/opencode-config-sync/sync.log'"
check "salida de error no contiene el token" bash -c "! grep -Fq '$FAKE_GH' '$TMP_ROOT/a-secret.log'"
rm -f "$CFG_A/agents/fuga.md"

# Patrón ignorado localmente
run_a "$REPO_A/sync.sh" ignore 'opencode/agents/privado-*.md' >/dev/null 2>&1
expect_file_contains "sync ignore agrega a .git/info/exclude" "$REPO_A/.git/info/exclude" 'opencode/agents/privado-*.md'
printf 'nota privada\n' > "$CFG_A/agents/privado-1.md"
run_a "$REPO_A/sync.sh" push >/dev/null 2>&1 || true
check "archivo ignorado no se commitea" bash -c "! git -C '$REPO_A' ls-files --error-unmatch opencode/agents/privado-1.md >/dev/null 2>&1"
rm -f "$CFG_A/agents/privado-1.md"

# ---------------------------------------------------------------------------
# 5. Máquina B: clonado e instalación limpia
# ---------------------------------------------------------------------------
echo "-- 5) Máquina B: instalación limpia desde el remoto --"
HOME_B="$TMP_ROOT/homeB"
CFG_B="$HOME_B/.config/opencode"
mkdir -p "$HOME_B"
git clone -q "$REMOTE" "$TMP_ROOT/repoB"
REPO_B="$TMP_ROOT/repoB"
run_b() { HOME="$HOME_B" "$@"; }

if run_b "$REPO_B/install.sh" --skip-deps --skip-opencode-check >"$TMP_ROOT/b-install.log" 2>&1; then
    pass "install B completa sin conflictos"
else
    fail "install B falló"; sed -n '1,80p' "$TMP_ROOT/b-install.log" >&2
fi
expect_link_to "B: cli.json enlazado" "$CFG_B/cli.json" "$REPO_B/opencode/cli.json"
expect_link_to "B: AGENTS.md enlazado" "$CFG_B/AGENTS.md" "$REPO_B/opencode/AGENTS.md"
expect_file_contains "B: recibe agents/local.md vía enlace" "$CFG_B/agents/local.md" '# Agente local'

# ---------------------------------------------------------------------------
# 6. Divergencia sin conflicto (archivos distintos) -> merge automático
# ---------------------------------------------------------------------------
echo "-- 6) Cambios en paralelo en archivos distintos --"
printf '{"diffs":{"wrap":"word"},"session":{"sidebar":"auto"},"extra":"A"}\n' > "$CFG_A/cli.json"
run_a "$REPO_A/sync.sh" push >/dev/null 2>&1
printf '# Instrucciones B\n' > "$CFG_B/AGENTS.md"
if run_b "$REPO_B/sync.sh" sync >"$TMP_ROOT/b-sync.log" 2>&1; then
    pass "sync B integra cambio remoto y sube el propio (archivos distintos)"
else
    fail "sync B falló"; sed -n '1,120p' "$TMP_ROOT/b-sync.log" >&2
fi
expect_file_contains "B: AGENTS.md conserva versión propia" "$CFG_B/AGENTS.md" '# Instrucciones B'
expect_file_contains "B: cli.json recibió cambio de A" "$CFG_B/cli.json" '"extra":"A"'
check "remoto contiene ambos cambios" bash -c "git -C '$REMOTE' show main:opencode/AGENTS.md | grep -Fq '# Instrucciones B' && git -C '$REMOTE' show main:opencode/cli.json | grep -Fq '\"extra\":\"A\"'"

# ---------------------------------------------------------------------------
# 7. Conflicto real mismo archivo -> aborta sin pisar y conserva backup
# ---------------------------------------------------------------------------
echo "-- 7) Conflicto en el mismo archivo --"
printf '{"diffs":{"wrap":"word"},"extra":"A2"}\n' > "$CFG_A/cli.json"
run_a "$REPO_A/sync.sh" push >/dev/null 2>&1
printf '{"diffs":{"wrap":"none"},"extra":"B-conflict"}\n' > "$CFG_B/cli.json"
run_b "$REPO_B/sync.sh" pull >/dev/null 2>&1 || true
if run_b "$REPO_B/sync.sh" push >"$TMP_ROOT/b-conflict.log" 2>&1; then
    fail "push B debía detectar conflicto de merge"
else
    pass "push B aborta ante conflicto de merge"
fi
expect_file_contains "B: archivo vivo conserva contenido local tras conflicto" "$CFG_B/cli.json" '"extra":"B-conflict"'
check "B: no quedó merge en curso" bash -c "! git -C '$REPO_B' rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1"
check "B: backup pre-merge creado" bash -c "ls -A '$HOME_B/.local/state/opencode-config-sync/backups' | grep -q -- '-pre-merge'"
expect_file_contains "log B registra conflicto" "$HOME_B/.local/state/opencode-config-sync/sync.log" 'Conflicto de merge'
# Resolver en B descartando el commit local en conflicto y quedándose con el remoto
git -C "$REPO_B" reset -q --hard origin/main
git -C "$REPO_B" fetch -q origin
git -C "$REPO_B" reset -q --hard origin/main
expect_file_contains "B: tras resolver, cli.json refleja remoto" "$CFG_B/cli.json" '"extra":"A2"'

# ---------------------------------------------------------------------------
# 8. Drift en rutas vivas: pull se rehúsa; push adopta con backup
# ---------------------------------------------------------------------------
echo "-- 8) Drift / symlink reemplazado por archivo real --"
rm "$CFG_A/cli.json"
printf '{"diffs":{"wrap":"word"},"extra":"A2"}  \n' > "$CFG_A/cli.json"   # archivo real distinto
printf '# Cambio remoto\n' > "$CFG_B/AGENTS.md"
run_b "$REPO_B/sync.sh" push >/dev/null 2>&1
if run_a "$REPO_A/sync.sh" pull >"$TMP_ROOT/a-pull-drift.log" 2>&1; then
    fail "pull A debía rehusarse por drift en cli.json"
else
    pass "pull A se rehúsa si hay drift en rutas vivas"
fi
expect_file_contains "pull A no pisa el archivo real local" "$CFG_A/cli.json" '"extra":"A2"}  '
check "pull A no integró el cambio remoto" bash -c "! git -C '$REPO_A' log -1 --format=%s | grep -Fq 'Cambio remoto'"
if run_a "$REPO_A/sync.sh" push >"$TMP_ROOT/a-push-drift.log" 2>&1; then
    pass "push A adopta el drift con backup y sube"
else
    fail "push A con drift falló"; sed -n '1,100p' "$TMP_ROOT/a-push-drift.log" >&2
fi
expect_link_to "A: cli.json vuelve a ser symlink" "$CFG_A/cli.json" "$REPO_A/opencode/cli.json"
expect_file_contains "A: contenido adoptado en repo" "$REPO_A/opencode/cli.json" '  '
check "A: recibió AGENTS.md remoto por merge+push" bash -c "git -C '$REPO_A' show HEAD:opencode/AGENTS.md | grep -Fq '# Cambio remoto'"

# ---------------------------------------------------------------------------
# 9. Backup manual y restore
# ---------------------------------------------------------------------------
echo "-- 9) Backup manual y restore --"
run_a "$REPO_A/sync.sh" backup >/dev/null 2>&1
# Simular un archivo real local que luego se restaura desde el backup.
rm "$CFG_A/AGENTS.md"
printf '# temporal para restore\n' > "$CFG_A/AGENTS.md"
run_a "$REPO_A/sync.sh" restore latest >/dev/null 2>&1 || true
# latest se resuelve antes de crear el backup 'pre-restore' de seguridad.
expect_file_contains "restore recupera AGENTS.md del backup" "$CFG_A/AGENTS.md" '# Cambio remoto'
check "restore deja AGENTS.md como archivo real (no symlink)" bash -c "[ -f '$CFG_A/AGENTS.md' ] && [ ! -L '$CFG_A/AGENTS.md' ]"
run_a "$REPO_A/install.sh" --force --skip-deps --skip-opencode-check >/dev/null 2>&1
expect_link_to "install --force re-enlaza tras restore" "$CFG_A/AGENTS.md" "$REPO_A/opencode/AGENTS.md"

# ---------------------------------------------------------------------------
# 10. update.sh y auto-sync dry-run/status
# ---------------------------------------------------------------------------
echo "-- 10) update.sh y auto-sync --"
if run_b "$REPO_B/update.sh" --no-pull --skip-deps --quiet >"$TMP_ROOT/b-update.log" 2>&1; then
    pass "update.sh --no-pull --skip-deps funciona"
else
    fail "update.sh falló"
fi
if run_a "$REPO_A/scripts/setup-autosync.sh" --enable --dry-run >"$TMP_ROOT/a-auto.log" 2>&1; then
    pass "setup-autosync.sh --enable --dry-run funciona"
else
    fail "setup-autosync.sh --dry-run falló"
fi
expect_file_contains "dry-run de auto-sync describe systemd/cron/launchd" "$TMP_ROOT/a-auto.log" 'dry-run'
echo "-- Resultado --"
echo "Pass: $PASS  Fail: $FAIL"
[ "$FAIL" -eq 0 ]
