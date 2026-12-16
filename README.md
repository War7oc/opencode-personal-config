# opencode-personal-config

Sistema personal para versionar y sincronizar la configuración de **OpenCode**
entre varias computadoras (Linux, macOS y Windows) usando un repositorio
**privado** de GitHub como fuente central.

> Estado de esta copia: auditoría, diseño e implementación local completados y
> probados en Linux. La creación del repositorio en GitHub y el primer `push`
> quedan pendientes de autenticación/autorización del dueño de la cuenta
> (ver [Publicación en GitHub](#publicación-en-github)).

## Qué sincroniza

| Archivo/directorio en `~/.config/opencode` | En el repo | Modo Linux/macOS | Modo Windows |
|---|---|---|---|
| `opencode.jsonc` | `opencode/opencode.jsonc` | symlink | copia |
| `cli.json` (preferencias CLI/TUI v2) | `opencode/cli.json` | symlink | copia |
| `package.json` / `package-lock.json` (dependencias de plugins) | `opencode/` | symlink | copia |
| `AGENTS.md` (instrucciones globales, si existe) | `opencode/AGENTS.md` | symlink | copia |
| `agents/*.md` (agentes personalizados) | `opencode/agents/` | symlink de directorio | copia |
| `skills/<id>/SKILL.md` (skills) | `opencode/skills/` | symlink de directorio | copia |
| `commands/*.md` (comandos) | `opencode/commands/` | symlink de directorio | copia |
| `plugins/` (plugins locales) | `opencode/plugins/` | symlink de directorio | copia |

Los archivos nuevos que crees en esas rutas caen automáticamente en el repo
(en Linux/macOS por symlink; en Windows `sync.ps1 push` los adopta).

### Qué NO se versiona (queda solo en cada máquina)

- `~/.local/share/opencode/auth.json` — API keys/OAuth de proveedores.
- `~/.config/opencode/service.json` — password del servicio local de OpenCode.
- `~/.config/opencode/opencode.json` — archivo vacío preexistente (0 bytes).
- `~/.config/opencode/node_modules` — dependencias locales (se reconstruyen con `npm ci`).
- `~/.local/share/opencode/opencode.db*`, `log/`, `shell/`, `repos/` — sesiones, mensajes, logs y salidas.
- `~/.local/state/opencode/` — `model.json`, `kv.json`, `prompt-history.jsonl`, `latest/`, `locks/`, `pty/`, `service.json`.
- `~/.cache/opencode/` — binarios y catálogo de modelos.
- Secretos, `.env`, claves privadas, certificados, bases KeePass, backups.
- El `.git` preexistente dentro de `~/.config/opencode` (se preserva intacto; no se usa).

El detalle completo de la auditoría está en [`docs/INVENTARIO.md`](docs/INVENTARIO.md).

## Arquitectura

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

- **Linux/macOS:** `install.sh` crea symlinks por archivo y por directorio de
  `agents/`, `skills/`, `commands/`, `plugins/` hacia el clon. Editar la config
  viva modifica direttamente el working tree del repo; `sync.sh push` commitea y sube.
  Si una app reemplaza el symlink por un archivo real, `sync.sh push/status` lo
  detecta y lo adopta (con backup previo).
- **Windows nativo:** `platform/windows/*.ps1` funciona en **modo copia** (sin
  requerir privilegios de symlink): `install` copia repo → `%USERPROFILE%\.config\opencode`,
  `push` adopta cambios locales → repo y `pull` aplica repo → local con backup.
- **Sincronización continua:** timer de `systemd --user` (Linux), `launchd`
  (macOS) o Programador de tareas (Windows) cada 10 minutos con lock para evitar
  ejecuciones simultáneas. **Syncthing no se usa** sobre estas carpetas ni sobre
  `.git` (ver [`docs/ARQUITECTURA.md`](docs/ARQUITECTURA.md)).
- **Conflictos:** nunca se hace `--force` ni se pisan cambios locales sin backup.
  Si el remoto y lo local divergen, se intenta merge; ante conflicto se aborta,
  se listan los archivos y se conserva el backup.

## Estructura del repositorio

```
opencode-personal-config/
├── README.md
├── manifest.json              # mapeos, exclusiones, plantillas y configuración de sync
├── install.sh / update.sh / sync.sh     # Linux y macOS (bash 3.2+)
├── .githooks/pre-commit       # bloquea secretos antes de cada commit
├── .gitignore                 # secretos, cachés, estado, backups
├── opencode/                  # configuración real de OpenCode
│   ├── opencode.jsonc
│   ├── cli.json
│   ├── package.json
│   ├── package-lock.json
│   ├── AGENTS.md              # (opcional; se crea/adopta cuando exista)
│   ├── agents/                # agentes personalizados
│   ├── skills/                # skills
│   ├── commands/              # comandos
│   └── plugins/               # plugins locales
├── templates/                 # plantillas para credenciales locales (sin secretos)
├── scripts/
│   ├── lib.sh                 # funciones comunes bash
│   ├── oc_tool.py             # manifiesto, backups, adopción de directorios
│   ├── secret_scan.py         # escáner de secretos (hook + sync + doctor)
│   └── setup-autosync.sh      # systemd/cron/launchd
├── platform/
│   ├── linux/                 # units systemd de referencia
│   ├── macos/                 # plantilla plist de referencia
│   └── windows/               # install/sync/update/setup-autosync en PowerShell
├── docs/
│   ├── INVENTARIO.md          # auditoría del entorno
│   ├── ARQUITECTURA.md        # decisiones y evaluación de alternativas
│   └── MANTENIMIENTO.md       # cómo agregar, excluir, recuperar
└── tests/smoke-test.sh        # prueba aislada en HOME temporal
```

## Requisitos

- **OpenCode 2.x** (auditado con `2.5.1`; mínimo declarado `2.0.0`).
- `git` y Python 3 (para escáner y utilidades). En Linux/macOS suele estar.
- `npm` (o `bun`) para dependencias de plugins (`@opencode-ai/plugin`).
- `gh` (GitHub CLI) recomendado para autenticación/clonado; también sirve SSH de Git.
- Opcional: `opencode` debe estar en `PATH` y autenticado con `opencode auth login`.

## Instalación en una PC nueva

### 1) Autenticación con GitHub (una vez por máquina)

```bash
# GitHub CLI (recomendado)
gh auth login
gh auth setup-git
gh auth status

# Alternativa sin gh: configurar clave SSH en GitHub
# git clone git@github.com:<TU_USUARIO>/opencode-personal-config.git ...
```

### 2) Linux / macOS

```bash
gh repo clone <TU_USUARIO>/opencode-personal-config ~/opencode-personal-config
cd ~/opencode-personal-config

./install.sh --dry-run       # ver el plan sin tocar nada
./install.sh                 # enlazar configs, hooks y dependencias de plugins
# (si hay archivos locales distintos y querés que gane el repo: ./install.sh --force,
#  siempre crea backup previo en ~/.local/state/opencode-config-sync/backups/)

opencode auth login          # credenciales locales por máquina (no viajan por Git)
./sync.sh status             # verificar enlaces y estado remoto
scripts/setup-autosync.sh --enable   # activar sync cada 10 minutos
```

Instalador con clonado integrado (si tenés el `install.sh` disponible):

```bash
./install.sh --repo-url https://github.com/<TU_USUARIO>/opencode-personal-config.git \
             --repo-dir ~/opencode-personal-config --auto-sync
```

### 3) Windows (PowerShell 5.1+)

```powershell
gh auth login
gh auth setup-git
gh repo clone <TU_USUARIO>/opencode-personal-config "$HOME\opencode-personal-config"
cd "$HOME\opencode-personal-config\platform\windows"

.\install.ps1 -DryRun
.\install.ps1 -AutoSync
opencode auth login
.\sync.ps1 status
```

También se puede clonar desde el instalador:

```powershell
.\install.ps1 -RepoUrl "https://github.com/<TU_USUARIO>/opencode-personal-config.git" `
              -RepoDir "$HOME\opencode-personal-config" -AutoSync
```

En Windows nativo se usa **modo copia** (no requiere symlinks). Si preferís el
modo symlink de Linux/macOS, usá WSL o Git Bash con `./install.sh`.

## Uso diario (Linux / macOS)

```bash
./sync.sh status            # SYNC STATUS: cambios locales, adelante/detrás, enlaces, conflictos
./sync.sh push              # SYNC PUSH: adopta cambios locales, commitea y sube
./sync.sh pull              # SYNC PULL: descarga e integra sin pisar cambios locales
./sync.sh sync              # SYNC completo seguro (adopta + commitea + integra + sube)
```

En Windows: `.\sync.ps1 status|push|pull|sync`.

Comportamiento seguro:

- **`push`** nunca hace force-push. Si el remoto avanzó, hace `fetch` + `merge`
  (con backup previo); si hay conflicto, `merge --abort`, informa los archivos y
  no sube nada.
- **`pull`** se rehúsa si hay cambios locales sin commitear o enlaces drift.
  Hace fast-forward cuando es posible y backup antes de actualizar archivos vivos.
- **`sync`** es el flujo completo recomendado para automatización. Usa lock
  para que dos ejecuciones no se pisen.
- **`status --offline`** evita consultar la red.
- Todos los comandos registran en `~/.local/state/opencode-config-sync/sync.log`
  (sin secretos).

### Backups y recuperación

```bash
./sync.sh backup              # backup manual de las rutas gestionadas
./sync.sh backups             # listar backups
./sync.sh restore <id|latest> # restaurar en las rutas vivas (crea backup de seguridad antes)
./sync.sh log --lines 120     # ver registro
./sync.sh doctor              # diagnóstico completo + escaneo de secretos versionados
```

Backups en: `~/.local/state/opencode-config-sync/backups/<UTC-timestamp>-<motivo>/`
(permisos `700`; retención por defecto: últimos 20, configurable con
`OC_SYNC_KEEP_BACKUPS`). Los backups incluyen contenido real (siguiendo symlinks)
para poder recuperar aunque el repo se rompa. `restore` deja las rutas como
archivos reales; después `./sync.sh push` las adopta o `./install.sh --force`
las reenlaza.

### Excluir rutas

```bash
./sync.sh ignore 'opencode/skills/privada/**'            # solo esta máquina (.git/info/exclude)
./sync.sh ignore --shared 'opencode/skills/privada/**'   # compartido (.gitignore; se commitea en push)
```

También podés editar `.gitignore` directamente. Lo ignorado no se commitea, no se
borra en pull y no se sincroniza. No pongas secretos en archivos gestionados
aunque estén ignorados: el escáner bloquea tokens reales.

## Plantillas y credenciales locales

Ver [`templates/README.md`](templates/README.md). Resumen:

- `templates/auth.json.example` — credenciales de proveedor (`auth.json` real nunca se versiona).
- `templates/service.json.example` — password local autogenerado por OpenCode.
- `templates/secrets.env.example` — variables de entorno locales.
- `templates/opencode.secrets.example.jsonc` — ejemplo de MCP/proveedor usando `{env:VARIABLE}`.

En `opencode/opencode.jsonc` usá `{env:MI_TOKEN}` y exportá `MI_TOKEN` localmente;
nunca escribas el valor real en el archivo versionado. El hook `pre-commit`
ejecuta `scripts/secret_scan.py` y bloquea:
claves privadas, tokens de GitHub/OpenAI/OpenRouter/Anthropic/AWS/Slack/Google/Stripe/npm/Telegram,
`Bearer` tokens, asignaciones genéricas de `password/token/api_key/secret`,
`.env`/`auth.json`/`service.json`/`.pem`/`.key`/bases `.db`, `node_modules`, logs,
y rutas absolutas específicas de usuario (`/root/...`, `/home/<usuario>/...`).

Si un secreto se filtró alguna vez: rotalo primero, luego quitarlo del working
tree y del historial (`git filter-repo`) antes de seguir.

## Registro automático de aprendizajes (Kodex)

El sistema incluye un mecanismo para registrar descubrimientos y notas sin preocuparse del formato:

- **Bandeja de entrada:** dejá notas rápidas en `~/.config/opencode/inbox/mi-nota.md` (cualquier texto, sin formato).
- **Registro automático:** cada 10 minutos (auto-sync) o al ejecutar `./sync.sh sync`, `scripts/auto-learn.sh` las mueve a `opencode/learnings/` con fecha, categoría y frontmatter, y las sube al repositorio privado.
- **Registro manual:** `./scripts/learn.sh "texto" --categoria X --etiqueta Y`.
- **Agente:** `@registrador-aprendizajes` te guía en el uso de este sistema.

⚠️ Nunca pongas secretos (API keys, passwords, tokens) en el inbox ni en learnings: el escáner de secretos bloqueará el commit.

## Agregar nuevas configuraciones en el futuro

- **Agentes:** creá `~/.config/opencode/agents/mi-agente.md` (frontmatter `description`, `mode`, etc.).
  En Linux/macOS aparece directo en `opencode/agents/` por el symlink.
- **Skills:** creá `~/.config/opencode/skills/mi-skill/SKILL.md` con frontmatter `name`/`description`.
- **Comandos:** creá `~/.config/opencode/commands/mi-comando.md` (el body es el template).
- **Instrucciones globales:** creá `~/.config/opencode/AGENTS.md`; se adopta y enlaza automáticamente.
- **Plugins:** agregalos con `opencode plugin add <paquete>` (actualiza `package.json`/lock
  a través del symlink) o poné archivos en `~/.config/opencode/plugins/`.
- **MCP:** agregá `mcp.servers` en `opencode/opencode.jsonc` (formato v2; ver plantilla).
- **Nuevo archivo de configuración:** agregá una entrada en `manifest.json` (`mappings`)
  y volvé a ejecutar `./install.sh` / `./update.sh`.
- En Windows, después de cambios locales ejecutá `.\sync.ps1 push` (o esperá el timer).

Después: `./sync.sh sync` (o automático en ≤10 min). Las demás PCs lo reciben
en su próximo `pull`/`sync` automático, o al instante si tienen symlink y corren
`./update.sh`/`./sync.sh pull`.

## Publicación en GitHub

Desde esta máquina faltan dos pasos que requieren tu acción (no hay `gh`
instalado ni sesión autenticada):

```bash
# 1) Instalar y autenticar gh (Debian/Ubuntu: apt-get install gh)
gh auth login
gh auth setup-git

# 2) Crear repo privado y subir (después de tu autorización explícita)
cd ~/opencode-personal-config
gh repo create opencode-personal-config --private --source=. --remote=origin --push

# 3) Activar sincronización continua
scripts/setup-autosync.sh --enable
```

## Documentación adicional

- [`docs/INVENTARIO.md`](docs/INVENTARIO.md) — qué se encontró en la auditoría y qué se hizo con cada cosa.
- [`docs/ARQUITECTURA.md`](docs/ARQUITECTURA.md) — evaluación de Git, automatización, hooks y Syncthing; manejo de conflictos.
- [`docs/MANTENIMIENTO.md`](docs/MANTENIMIENTO.md) — operaciones habituales, recuperación y troubleshooting.
- [`docs/IMPLEMENTACION.md`](docs/IMPLEMENTACION.md) — registro completo de todo lo implementado hasta ahora (sistema, scripts, auto-sync, agente Kodex, inbox/learnings).
- [`tests/smoke-test.sh`](tests/smoke-test.sh) — prueba de humo reproducible en un `HOME` temporal aislado.

## Notas de plataforma

- **macOS:** mismas rutas `~/.config/opencode`. `setup-autosync.sh` genera
  `~/Library/LaunchAgents/com.opencode-personal-config.sync.plist` y lo carga con `launchctl`.
- **Linux:** `systemd --user` es el método preferido; si no hay sesión systemd,
  hace fallback a `cron` (`*/10 * * * *`). En servidores sin sesión persistente:
  `loginctl enable-linger $USER`.
- **Windows:** `opencode`, `git`, `python` y `npm` deben estar en `PATH`.
  El hook `pre-commit` usa Git Bash (incluido con Git for Windows) + Python
  (el escáner y el hook requieren Python 3 en Windows). Los scripts PowerShell
  requieren PowerShell 5.1+; si `Register-ScheduledTask` da error de permisos,
  ejecutá `setup-autosync.ps1 -Enable` desde una consola elevada o creá la tarea
  manualmente con el Programador de tareas.
  El modo copia no elimina archivos locales extra al hacer pull; para archivos
  gestionados, `status` muestra diferencias y `push` las adopta.
- **Syncthing:** no configurado para estas carpetas ni `.git`. Si en el futuro
  querés sincronizar assets que no estén en Git, usá una carpeta separada y
  nunca mezcles Syncthing con los mismos archivos del repo.
