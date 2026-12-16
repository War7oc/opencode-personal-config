# Resumen de implementación — opencode-personal-config

Este documento registra todo lo implementado en el repositorio privado
`https://github.com/War7oc/opencode-personal-config` hasta la fecha de
2026-12-16, a cargo del agente **Kodex** para el usuario **War7oc**.

---

## 1. Contexto y objetivo

Sistema personal para versionar y sincronizar la configuración de **OpenCode**
entre varias computadoras (Linux, macOS y Windows) usando un repositorio
**privado** de GitHub como fuente central.

El repositorio local se encuentra en `/root/opencode-personal-config` y está
publicado como repositorio privado en la cuenta de GitHub **War7oc**.

---

## 2. Identidad y autenticación

| Elemento | Valor |
|----------|-------|
| Usuario de GitHub | War7oc |
| Identidad de Git | War7oc <hperaltaatkinson.1884@gmail.com> |
| Repositorio remoto | https://github.com/War7oc/opencode-personal-config.git |
| Protocolo | HTTPS (vía `gh auth setup-git`) |
| Rama principal | `main` |

Pasos realizados:

```bash
apt-get install -y gh
gh auth login
gh auth setup-git
gh repo create opencode-personal-config --private --source=. --remote=origin --push
```

---

## 3. Arquitectura del sistema

```
GitHub privado (origin)
        │  fetch / push
        ▼
~/opencode-personal-config  (clon local; este repo)
        │  symlinks (Linux/macOS) o copia controlada (Windows)
        ▼
~/.config/opencode  ← lo lee OpenCode
        │
        └─ credenciales y estado local NO gestionados (auth.json, service.json, state, db)
```

- **Linux/macOS:** `install.sh` crea symlinks por archivo y por directorio de `agents/`, `skills/`, `commands/`, `plugins/`, `learnings/` e `inbox/` hacia el clon.
- **Windows nativo:** `platform/windows/*.ps1` funciona en **modo copia** (sin requerir privilegios de symlink).
- **Sincronización continua:** timer de `systemd --user` (Linux), `launchd` (macOS) o Programador de tareas (Windows) cada 10 minutos con lock para evitar ejecuciones simultáneas.
- **Syncthing:** descartado para estas rutas y `.git`.

---

## 4. Archivos y carpetas del repositorio

```
opencode-personal-config/
├── README.md
├── manifest.json              # mapeos, exclusiones, plantillas y configuración de sync
├── install.sh / update.sh / sync.sh     # Linux y macOS (bash 3.2+)
├── .githooks/pre-commit       # bloquea secretos antes de cada commit
├── .gitignore                 # secretos, cachés, estado, backups
├── opencode/
│   ├── opencode.jsonc         # configuración global principal de OpenCode (JSONC)
│   ├── cli.json               # preferencias de la interfaz CLI/TUI v2
│   ├── package.json           # dependencias de plugins/extensiones
│   ├── package-lock.json      # lockfile reproducible
│   ├── AGENTS.md              # (opcional; instrucciones globales)
│   ├── agents/                # agentes personalizados (incluye registrador-aprendizajes.md)
│   ├── skills/                # skills personales
│   ├── commands/              # comandos personalizados
│   ├── plugins/               # plugins locales
│   ├── learnings/             # notas y aprendizajes registrados (manual o automático)
│   └── inbox/                 # bandeja de entrada para notas rápidas (auto-learn)
├── templates/                 # plantillas para credenciales locales (sin secretos)
├── scripts/
│   ├── lib.sh                 # funciones comunes bash
│   ├── oc_tool.py             # manifiesto, backups, adopción de directorios
│   ├── secret_scan.py         # escáner de secretos (hook + sync + doctor)
│   ├── setup-autosync.sh      # systemd/cron/launchd
│   ├── learn.sh               # registro manual de aprendizajes
│   └── auto-learn.sh          # registro automático de notas desde inbox/
├── platform/
│   ├── linux/                 # units systemd de referencia
│   ├── macos/                 # plantilla plist de referencia
│   └── windows/               # install/sync/update/setup-autosync en PowerShell
├── docs/
│   ├── INVENTARIO.md          # auditoría del entorno
│   ├── ARQUITECTURA.md        # decisiones y evaluación de alternativas
│   ├── MANTENIMIENTO.md       # cómo agregar, excluir, recuperar
│   └── IMPLEMENTACION.md      # este documento
└── tests/smoke-test.sh        # prueba de humo aislada (62 pruebas, 62 OK)
```

---

## 5. Scripts principales

### `install.sh`
Instala/enlaza la configuración en la máquina actual. Opciones:
- `--dry-run`: muestra el plan sin modificar nada.
- `--force`: respalda lo local y aplica la versión del repo ante conflictos.
- `--skip-deps`: omite `npm ci/bun install`.
- `--skip-opencode-check`: omite verificación de OpenCode.
- `--auto-sync`: configura el timer/servicio de sincronización periódica.
- `--repo-url URL --repo-dir DIR`: clona el repositorio privado antes de instalar.

### `sync.sh`
Comandos: `status`, `push`, `pull`, `sync`, `backup`, `backups`, `restore`, `ignore`, `log`, `doctor`.
- `push`: adopta cambios de rutas vivas, escanea secretos, commitea, integra remoto y sube.
- `pull`: baja cambios remotos; se niega si hay cambios locales sin subir.
- `sync`: flujo completo seguro (adopta + commitea + integra + sube).
- Nunca hace force-push; ante conflicto de merge, aborta y conserva backup.

### `update.sh`
Ejecuta `sync.sh pull` y luego `install.sh --skip-opencode-check` para refrescar enlaces y dependencias.

### `scripts/learn.sh`
Registro manual de aprendizajes:
```bash
./scripts/learn.sh "texto del aprendizaje" --categoria opencode --etiqueta config
```
Crea `opencode/learnings/YYYY-MM-DD-<slug>.md` con frontmatter y, si hay remoto, lo sube a GitHub.

### `scripts/auto-learn.sh`
Registro **automático** desde la bandeja de entrada:
- Lee archivos `.md` y `.txt` nuevos de `opencode/inbox/` (salvo `README.md`).
- Agrega frontmatter (`fecha`, `categoria: inbox`, `etiquetas: auto`, `origen: opencode-personal-config`).
- Los guarda en `opencode/learnings/YYYY-MM-DD-<slug>.md`.
- Los archiva en `opencode/inbox/.procesados/`.
- Commitea y sube al repositorio privado.
Se ejecuta automáticamente antes de cada `sync.sh sync` y cada 10 minutos vía auto-sync.

### `scripts/setup-autosync.sh`
Configura la sincronización periódica:
- Linux: `systemd --user` (timer cada 10 min) con fallback a `cron`.
- macOS: `launchd` (LaunchAgent cada 10 min).
- Windows: Tarea Programada (cada 10 min).

---

## 6. Agentes y notas de aprendizaje

### Agente: `registrador-aprendizajes`
Ruta: `opencode/agents/registrador-aprendizajes.md`

Agente de OpenCode que ayuda al usuario a documentar descubrimientos, configuraciones y soluciones usando `scripts/learn.sh`. Incluye reglas de seguridad (no subir secretos) y flujo completo de registro.

### Sistema de inbox + learnings
- `opencode/inbox/`: banda de entrada para notas rápidas (sin formato requerido).
- `opencode/learnings/`: notas registradas formalmente con frontmatter.
- El auto-sync procesa el inbox automáticamente cada 10 minutos.

### Ejemplo de uso
```bash
# Nota rápida (inbox automático)
echo "Hoy aprendí que X se configura así" > ~/.config/opencode/inbox/mi-nota.md

# O registro manual
./scripts/learn.sh "Descubrí que el timer de systemd corre sync cada 10 min" --categoria autosync --etiqueta systemd
```

---

## 7. Seguridad

### Qué NO se versiona
- `~/.local/share/opencode/auth.json` — credenciales de proveedores (API keys/OAuth).
- `~/.config/opencode/service.json` — password del servicio local de OpenCode.
- `~/.config/opencode/opencode.json` — archivo vacío preexistente.
- `~/.config/opencode/node_modules` — dependencias instaladas localmente.
- `~/.local/share/opencode/opencode.db*`, `log/`, `shell/` — datos privados y grandes.
- `~/.local/state/opencode/` — estado local de la máquina.
- `~/.cache/opencode/` — caché de binarios y catálogo de modelos.
- El `.git` preexistente dentro de `~/.config/opencode`.

### Escáner de secretos
- `scripts/secret_scan.py`: detecta claves privadas, tokens de GitHub/OpenAI/OpenRouter/Anthropic/AWS/Slack/Google/Stripe/npm/Telegram, Bearer tokens, credenciales genéricas, rutas específicas de máquina, archivos sensibles (`.env`, `auth.json`, `service.json`, `.db`, `.log`, etc.).
- Se ejecuta en `.githooks/pre-commit` (contenido staged), `sync.sh push/sync` (cambios del working tree) y `sync.sh doctor` (archivos versionados).
- Nunca imprime valores secretos detectados.

### Plantillas
En `templates/`: `auth.json.example`, `service.json.example`, `secrets.env.example`, `opencode.secrets.example.jsonc`. Todas con placeholders, sin secretos reales.

En `opencode/opencode.jsonc` se usan referencias `{env:VARIABLE}` para credenciales de MCP/proveedores.

---

## 8. Estado actual del repositorio (commits)

```
2972473 chore(sync): actualizar configuración personal de OpenCode   (inbox + auto-learn)
f67a55b  chore(learn): registrar notas del inbox automáticamente    (prueba de funcionamiento)
09839d1  feat: agregar agente registrador-de-aprendizajes
55f1c47  feat: agregar registro de aprendizajes (scripts/learn.sh + opencode/learnings)
edbd6dd  chore: sistema de sincronización de configuración personal de OpenCode
```

El repositorio está al día con `origin/main`.

---

## 9. Auto-sincronización activada en esta máquina

- Método: `systemd --user` (timer `opencode-config-sync.timer` cada 10 minutos).
- Servicio: `opencode-config-sync.service` ejecuta `sync.sh sync --quiet`.
- Estado: activo (primer disparo ya programado).
- Logs: `/root/.local/state/opencode-config-sync/sync.log`.

Comando para verificar:
```bash
systemctl --user list-timers opencode-config-sync.timer
```

---

## 10. Pruebas realizadas

`tests/smoke-test.sh` en un `HOME` temporal aislado con remoto Git bare local: **62 pruebas, 62 OK**.

Cubrió:
- Instalación con conflictos, `--force`, backups y adopción de archivos/directorios.
- Bloqueo de secretos en commits (escáner).
- `push`/`pull`/`sync` con cambios en paralelo (archivos distintos y mismo archivo).
- Conflicto de merge: aborta sin pisar cambios locales y conserva backup.
- Drift (symlink reemplazado por archivo real): pull se niega, push adopta con backup.
- Backup manual y `restore`.
- `update.sh` y `setup-autosync.sh --enable --dry-run`.
- Registro automático de notas desde `inbox/` hacia `learnings/`.

---

## 11. Cómo usar en una PC nueva

### Linux / macOS
```bash
gh auth login
gh auth setup-git
gh repo clone War7oc/opencode-personal-config ~/opencode-personal-config
cd ~/opencode-personal-config
./install.sh --dry-run        # ver el plan
./install.sh                  # enlazar configs, hooks y dependencias
opencode auth login           # credenciales locales por máquina (no viajan por Git)
./sync.sh status              # verificar enlaces y estado remoto
scripts/setup-autosync.sh --enable   # activar sync cada 10 min
```

### Windows (PowerShell 5.1+)
```powershell
gh auth login
gh auth setup-git
gh repo clone War7oc/opencode-personal-config "$HOME\opencode-personal-config"
cd "$HOME\opencode-personal-config\platform\windows"
.\install.ps1 -AutoSync
opencode auth login
.\sync.ps1 status
```

---

## 12. Contacto y responsabilidades

- Usuario: **War7oc** <hperaltaatkinson.1884@gmail.com>
- Agente: **Kodex** (este asistente)
- Repositorio: `https://github.com/War7oc/opencode-personal-config` (privado)

---

*Documento generado automáticamente por Kodex el 2026-12-16 como registro de implementación del sistema de sincronización de configuración personal de OpenCode.*
