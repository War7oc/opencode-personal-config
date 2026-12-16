# Arquitectura y decisiones de diseño

## Objetivo

Que la configuración personal de OpenCode viva en un repo **privado** de GitHub
y que cualquier PC (Linux, macOS, Windows) pueda reproducirla, actualizarla y
sincronizar cambios sin perder información ni filtrar credenciales.

## Evaluación de alternativas de sincronización

| Alternativa | Ventajas | Riesgos / límites | Decisión |
|---|---|---|---|
| **Git manual** (`commit`/`push`/`pull`) | Historial, diffs, auditoría, rollback, backups reales; un solo origen de verdad | Depende de acordarse de ejecutar comandos; conflictos si dos PCs editan lo mismo | **Base del sistema** |
| **Git + automatización periódica** (timer/cron/launchd/Task Scheduler) + lock | Sin intervención manual; lock evita carreras; `sync` adopta, integra y sube; logs | Necesita auth Git no interactiva (gh/SSH); conflictos reales requieren revisión humana (se abortan y avisan) | **Elegida** (cada 10 min, configurable) |
| **Git hooks** | Garantizan calidad/seguridad en cada commit/push | No reemplazan la sincronización entre máquinas; hooks no se clonan por defecto | **Complemento**: `pre-commit` bloquea secretos; `core.hooksPath=.githooks` se activa en install/update |
| **Syncthing sobre la misma carpeta** | Sincronización casi instantánea, P2P | Puede sincronizar `.git` y archivos de estado a la vez que Git → corrupción de repo/índices, conflictos binarios, loops; sin historial de config; credenciales y DB se replican entre PCs | **Descartada para estas rutas y `.git`** |
| **File watcher + push inmediato** | Latencia mínima | Más procesos, más carreras y commits por cada tecleo; difícil de portar a Windows/macOS | No necesaria; el timer de 10 min + `sync` manual cubre el objetivo |

### Syncthing

No se configura Syncthing para `~/.config/opencode`, `~/opencode-personal-config`
ni ningún `.git`. Si en el futuro se quiere Syncthing para archivos que **no**
estén en Git (por ejemplo, assets pesados o backups locales), debe usarse una
carpeta separada y nunca solaparse con las rutas gestionadas por Git.

## Flujo de datos

### Linux / macOS — enlaces simbólicos

`install.sh` enlaza los archivos del repo dentro de `~/.config/opencode`:

- `opencode.jsonc`, `cli.json`, `package.json`, `package-lock.json` → symlink por archivo.
- `agents/`, `skills/`, `commands/`, `plugins/` → symlink de directorio completo.
- `AGENTS.md` → symlink si existe en el repo (se adopta si aparece localmente).

Ventajas: un archivo nuevo en `~/.config/opencode/agents/foo.md` ya está en el
repo; cualquier `git pull` actualiza la config viva al instante. Si una
aplicación reemplaza un symlink por un archivo real (escritura atómica), las
rutinas `status`/`push`/`sync` detectan el drift y lo adoptan con backup previo.

### Windows — modo copia

PowerShell no requiere privilegios de symlink:

- `install.ps1` / `update.ps1` copian repo → `%USERPROFILE%\.config\opencode`
  (con backup previo de lo reemplazado y detección de conflictos).
- `sync.ps1 push` adopta archivos locales nuevos/modificados en el repo y sube.
- `sync.ps1 pull` se niega si hay cambios locales sin subir; luego baja e integra
  y vuelve a aplicar repo → local.
- Archivos ignorados (`.env`, `auth.json`, `node_modules`, etc.) no se tocan.

## Comandos y garantías

| Comando | Qué hace | Garantía anti-pérdida |
|---|---|---|
| `status` | Muestra working tree, remoto (adelante/detrás), enlaces/diferencias live↔repo, conflictos y conflictos potenciales | Solo lectura; `--offline` no consulta red |
| `push` | Adopta cambios de rutas vivas, escanea secretos, commitea, integra remoto y sube | Escaneo bloquea secretos; fetch+merge con backup; conflicto → `merge --abort`; nunca force-push |
| `pull` | Baja y aplica cambios remotos | Se detiene si hay cambios locales sin commitear/drift; backup antes de tocar archivos vivos; conflicto → abort + backup |
| `sync` | `push` completo (que ya integra remoto) con lock | Lock; si falla el escáner no commitea; conflictos no se resuelven a ciegas |
| `backup`/`restore` | Snapshots locales de rutas gestionadas | `restore` hace backup de seguridad antes; permisos 700; retención configurable |
| `doctor` | Diagnóstico de entorno/repo/hooks/remoto + escaneo de secretos versionados | Reporta sin modificar |

### Lock

`sync.sh`/`install.sh`/`update.sh` usan `flock` si existe (Linux) o lock por
directorio con PID (macOS/bash 3.2). En Windows `sync.ps1` usa creación
exclusiva de archivo. Si otra ejecución está en curso, sale con código 4 sin
tocar nada.

### Manejo de conflictos

1. **Cambios locales sin commitear + `pull`:** se aborta; no se descarga nada.
2. **Local y remoto divergen en archivos distintos:** merge automático en `push`/`sync`; backup previo; luego push.
3. **Conflicto en el mismo archivo:** `git merge` falla → se listan rutas → `git merge --abort` → backup permanece → no se sube. El usuario resuelve manualmente (ver `MANTENIMIENTO.md`).
4. **Rutas vivas divergentes en `push`:** se adoptan como fuente de verdad local, con backup.
5. **Rutas vivas divergentes en `install`:** por defecto se aborta y lista conflictos; `--force` respalda y aplica repo; archivos locales nuevos se adoptan automáticamente.
6. **`status`:** además de conflictos activos, calcula intersección entre archivos tocados localmente y archivos cambiados en remoto para avisar antes de sincronizar.

### Backups

Ubicación: `~/.local/state/opencode-config-sync/backups/<UTC>-<motivo>/files/...`
+ `metadata.json`. Se respalda el contenido real (siguiendo symlinks) con permisos
`700`. Se crean antes de: instalar sobre archivos existentes, merge/pull,
restore, y en `sync.sh backup` manual. Retención: últimos 20 por defecto.

## Seguridad

- Repo **privado** en GitHub (paso pendiente de auth).
- **Nunca** se versionan: `auth.json`, `service.json`, `.env*`, claves,
  certificados, `*.db*`, logs, historial de prompts, `node_modules`, cachés.
- `scripts/secret_scan.py` corre en:
  - `.githooks/pre-commit` sobre el índice staged;
  - `sync.sh push/sync` sobre cambios del working tree antes de `git add`;
  - `sync.sh doctor` sobre todos los archivos versionados.
- El escáner no imprime valores secretos; solo ruta, línea y tipo de hallazgo.
- Los templates usan placeholders; en `opencode.jsonc` se usan referencias
  `{env:VARIABLE}` para MCP/proveedores.
- Las URLs de remoto se muestran redactadas si contuvieran credenciales.
- Logs de sync no contienen contenido de configuración ni tokens.

## Auto-sincronización

- Intervalo por defecto: 10 minutos (`manifest.json` → `sync.autosyncIntervalMinutes`).
- Linux: `systemd --user` (`opencode-config-sync.timer` con `OnBootSec=2min`,
  `OnUnitActiveSec=10min`, `RandomizedDelaySec=60`, `Persistent=true`) y fallback cron.
- macOS: LaunchAgent `com.opencode-personal-config.sync` con `StartInterval=600`.
- Windows: tarea programada `OpenCodePersonalConfigSync` cada 10 min
  (`powershell -File platform\windows\sync.ps1 sync -Quiet`).
- Cada ejecución adquiere lock, ejecuta `sync` (adopta+commitea+integra+sube) y
  escribe en log. Si no hay remoto configurado, commitea local y avisa sin fallar.

## Estructura de datos del repo

- `manifest.json`: fuente de verdad de mapeos, exclusiones, plantillas y parámetros.
- `opencode/`: árbol espejo de `~/.config/opencode` (solo partes personales).
- `templates/`: ejemplos sin secretos.
- `scripts/`: lógica compartida y escáner.
- `platform/`: unidades systemd/launchd y scripts PowerShell.
- `docs/`: inventario, arquitectura y mantenimiento.
- `tests/smoke-test.sh`: prueba de humo en `HOME` temporal + remoto bare local.
