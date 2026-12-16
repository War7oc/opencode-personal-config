# Inventario de la instalación de OpenCode

Fecha de auditoría: 2026-12-15
Sistema auditado: Linux x86_64 (instalación de usuario `root`, `HOME` estándar)
OpenCode: `v2.5.1` (`/usr/local/bin/opencode` → paquete npm global `@opencode/cli@2.5.1`)

> No se incluyen tokens, passwords, claves ni nombres de host en este documento.
> Las credenciales encontradas se describen solo por tipo y ubicación.

## Rutas reales detectadas

Obtenidas con `opencode debug paths` y verificación del sistema de archivos:

| Rol | Ruta real | Contenido relevante |
|---|---|---|
| Config | `~/.config/opencode` | `opencode.jsonc`, `opencode.json`, `cli.json`, `service.json`, `package.json`, `package-lock.json`, `.gitignore`, `node_modules/`, `.git/` |
| Datos | `~/.local/share/opencode` | `auth.json`, `opencode.db` (+ `-shm`/`-wal`), `log/`, `shell/`, `repos/` |
| Estado | `~/.local/state/opencode` | `model.json`, `kv.json`, `prompt-history.jsonl`, `service.json`, `latest/`, `locks/`, `pty/` |
| Caché | `~/.cache/opencode` | `models.json`, binarios `rg` y `opencode-pty` |
| Temporal | `/tmp/opencode` | temporal |
| Logs | `~/.local/share/opencode/log/opencode.log` | log de ejecución |
| Repos | `~/.local/share/opencode/repos` | vacío |
| DB | `~/.local/share/opencode/opencode.db` | ~15 MB con WAL |
| Config sistema | `/etc/opencode` | no existe en esta máquina |

También se revisaron las ubicaciones de compatibilidad que OpenCode descubre
(`~/.claude/`, `~/.agents/`, `~/.claude/CLAUDE.md`, `~/.claude/skills`,
`~/.agents/skills`) y `.opencode/` en el home: no existen en esta instalación.

## Inventario detallado

| Elemento | Ubicación | Estado | Contenido / hallazgo | Decisión |
|---|---|---|---|---|
| Config principal JSONC | `~/.config/opencode/opencode.jsonc` | Existe | Solo `{"$schema": "https://opencode.ai/config.json"}`; sin preferencias ni providers | **Sincronizado** como `opencode/opencode.jsonc` |
| Config JSON | `~/.config/opencode/opencode.json` | Existe, vacío (0 bytes) | Artefacto local; no aporta configuración | **No gestionado**, se deja intacto |
| Preferencias CLI/TUI v2 | `~/.config/opencode/cli.json` | Existe | `diffs.wrap=word`, `session.sidebar=auto`, `session.scrollbar=false`, `session.thinking=hide`, `animations=true` | **Sincronizado** como `opencode/cli.json` |
| Dependencias de plugins | `~/.config/opencode/package.json` y `package-lock.json` | Existen | `@opencode-ai/plugin@1.18.5` | **Sincronizados**; `node_modules` excluido y reproducible con `npm ci` |
| Dependencias instaladas | `~/.config/opencode/node_modules/` | Existe | ~63 MB con el árbol npm | **Excluido** (se reconstruye con `npm ci`) |
| Password servicio local | `~/.config/opencode/service.json` | Existe (permisos 600) | Password del servidor local en segundo plano | **Excluido**; plantilla `templates/service.json.example` |
| Git local preexistente | `~/.config/opencode/.git/` | Existe | Repo local con 1 commit (`Initial opencode config`), sin remoto; rastrea `opencode.jsonc`, `package.json`, `package-lock.json`, `.gitignore` | **Preservado intacto**; no se usa para la nueva sincronización |
| `.gitignore` local | `~/.config/opencode/.gitignore` | Existe | `node_modules/`, `*.log`, `.env`, `.env.*` | Se preserva; el repo nuevo tiene su propio `.gitignore` más completo |
| Credenciales de proveedor | `~/.local/share/opencode/auth.json` | Existe (permisos 600) | Una API key de OpenRouter (tipo `api`) | **Excluido**; plantilla `templates/auth.json.example`; se recomienda `opencode auth login` por máquina |
| Base de sesiones | `~/.local/share/opencode/opencode.db*` | Existe | ~15 MB con sesiones/mensajes (WAL activo) | **Excluido** (datos privados, específico de máquina) |
| Logs de ejecución | `~/.local/share/opencode/log/opencode.log` | Existe | ~711 KB | **Excluido** |
| Salidas de shell | `~/.local/share/opencode/shell/` | Existe | Múltiples `.out` de herramientas | **Excluido** |
| Repos de datos | `~/.local/share/opencode/repos/` | Vacío | — | **Excluido** |
| Estado de modelos | `~/.local/state/opencode/model.json` | Existe | `recent` (modelos usados), `favorite: []`, `variant` por modelo | **Excluido** (estado volátil/local; la selección por defecto se puede versionar en `opencode.jsonc`) |
| Preferencias runtime UI | `~/.local/state/opencode/kv.json` | Existe | Espejo runtime de preferencias (sidebar, thinking, scrollbar, diff wrap, etc.) | **Excluido** (se deriva de `cli.json`/estado local) |
| Historial de prompts | `~/.local/state/opencode/prompt-history.jsonl` | Existe (~25 KB) | Prompts del usuario; potencialmente sensible | **Excluido** |
| Estado UI | `~/.local/state/opencode/latest/`, `locks/`, `pty/` | Existen | Tabs, highlights, tema del sistema, locks, pty | **Excluido** |
| Password servicio runtime | `~/.local/state/opencode/service.json` | Existe (600) | Password/URL/PID del servicio activo | **Excluido** |
| Caché | `~/.cache/opencode/` | Existe (~21 MB) | `models.json`, binarios | **Excluido** |
| Instrucciones globales | `~/.config/opencode/AGENTS.md` | **No existe** | Tampoco `~/.claude/CLAUDE.md` ni `AGENTS.md` en el home | Ruta soportada por `manifest.json` (`AGENTS.md`); se adopta y enlaza si se crea |
| Agentes personalizados | `~/.config/opencode/agents/` | **No existe** | Solo agentes built-in (`build`, `plan`, `explore`, `general`, `summary`, `title`, `compaction`) | Ruta soportada; directorio creado localmente y enlazado al instalar |
| Skills | `~/.config/opencode/skills/`, `~/.claude/skills`, `~/.agents/skills` | **No existen** | Ninguna skill personalizada detectada | Ruta soportada (`opencode/skills/`) |
| Comandos | `~/.config/opencode/commands/` | **No existe** | Ningún comando personalizado | Ruta soportada (`opencode/commands/`) |
| Plugins | `~/.config/opencode/plugins/` | **No existe** | `opencode plugin list` → `No plugins found` | Ruta soportada (`opencode/plugins/`); dependencia `@opencode-ai/plugin` versionada en package files |
| Servidores MCP | `~/.config/opencode/opencode.jsonc` / `opencode mcp list` | Sin MCP | `No MCP servers configured` | Sin MCP actualmente; soporte y plantilla con `{env:VAR}` listos |
| Providers/modelos configurados | `opencode/opencode.jsonc` | Sin providers | La única preferencia de proveedor es la credencial OpenRouter local | Se versiona configuración no secreta; credenciales locales con plantilla |
| Prompts/plantillas personales | — | No se encontraron archivos propios de OpenCode | Solo `~/.local/state/opencode/prompt-history.jsonl` (excluido) | No aplica |
| Scripts/automatizaciones de OpenCode | — | No se encontraron | Existe otro repo personal `~/dotfiles` (bash/dotfiles, systemd) independiente y sin remoto | No se duplica; este sistema cubre solo OpenCode |
| Config sistema/empresa | `/etc/opencode` | No existe | — | No gestionado (requiere privilegios/gestión central) |

## Resumen de seguridad de la auditoría

- **Secretos detectados y excluidos:**
  - API key de OpenRouter en `~/.local/share/opencode/auth.json`.
  - Password del servicio local en `~/.config/opencode/service.json` y `~/.local/state/opencode/service.json`.
  - Datos privados de conversaciones en `opencode.db*`, logs, salidas de shell e historial de prompts.
- **Sin secretos detectados en los archivos versionados:** `opencode.jsonc`, `cli.json`,
  `package.json`, `package-lock.json`.
- **Riesgo preexistente:** `~/.config/opencode/.git` rastrea archivos de configuración
  pero no tiene remoto; se dejó intacto para no destruir historial. El nuevo repo
  `~/opencode-personal-config` es independiente y el instalador no toca ese `.git`.
- **Archivo vacío preexistente:** `~/.config/opencode/opencode.json` (0 bytes) se dejó
  como estaba; no se versiona para no crear configuración vacía/duplicada.

## Acciones realizadas a partir de la auditoría

1. Se creó el repo local `~/opencode-personal-config` con `manifest.json`, scripts,
   documentación, plantillas y los cuatro archivos versionables encontrados.
2. Se implementaron backups previos, hook `pre-commit` con escáner de secretos,
   `sync.sh status|push|pull|sync`, `install.sh`, `update.sh`, auto-sync por
   systemd/cron/launchd/Windows Task Scheduler, y variante PowerShell para Windows.
3. Se instaló localmente el sistema en esta máquina (enlaces simbólicos + backups
   de los originales) — ver [`MANTENIMIENTO.md`](MANTENIMIENTO.md).
4. **Pendiente:** autenticación con GitHub y creación del repo privado remoto
   `opencode-personal-config`, más el primer push (requiere autorización).
