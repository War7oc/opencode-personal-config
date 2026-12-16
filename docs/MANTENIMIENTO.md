# Guía de mantenimiento y operación

## Comandos principales (Linux / macOS)

```bash
cd ~/opencode-personal-config

./sync.sh status            # ver estado (agregar --offline para no consultar red)
./sync.sh sync              # sincronización completa segura
./sync.sh push              # subir cambios locales
./sync.sh pull              # bajar cambios remotos
./sync.sh backup            # backup manual
./sync.sh backups           # listar backups
./sync.sh restore latest    # restaurar último backup (hace backup de seguridad antes)
./sync.sh log --lines 100   # ver registro
./sync.sh doctor            # diagnóstico + escaneo de secretos
./update.sh                 # pull + refrescar enlaces/dependencias
```

Windows (PowerShell, desde `platform\windows\`):

```powershell
.\sync.ps1 status
.\sync.ps1 sync
.\sync.ps1 push
.\sync.ps1 pull
.\sync.ps1 backup
.\sync.ps1 restore latest
.\sync.ps1 doctor
.\update.ps1
```

## Agregar un agente, skill o comando

Linux/macOS (con symlinks ya instalados):

```bash
# Agente
nano ~/.config/opencode/agents/revisor.md
# Skill
mkdir -p ~/.config/opencode/skills/mi-skill
nano ~/.config/opencode/skills/mi-skill/SKILL.md
# Comando
nano ~/.config/opencode/commands/revisar.md
# Instrucciones globales
nano ~/.config/opencode/AGENTS.md

./sync.sh status   # aparece como cambio en el repo
./sync.sh push
```

En la otra PC: el timer lo baja en ≤10 min, o `./sync.sh pull` / `./update.sh`.
Si la PC nueva tiene symlinks, el archivo aparece directo en `~/.config/opencode`.

En Windows:

```powershell
notepad "$HOME\.config\opencode\agents\revisor.md"
cd "$HOME\opencode-personal-config\platform\windows"
.\sync.ps1 push
```

## Agregar un plugin

```bash
opencode plugin add <paquete>
# actualiza package.json/package-lock.json a través del symlink (o en Windows en la copia local)
./sync.sh status
./sync.sh push
```

En otra PC, al recibir el cambio de `package-lock.json`, `sync`/`pull` ejecuta
`npm ci` automáticamente; si no, `./update.sh` o `npm ci` en `~/.config/opencode`.

Plugins locales (archivos `.ts`/`.js`): colocalos en `~/.config/opencode/plugins/`
(se sincronizan por symlink) o en el repo `opencode/plugins/` y hacé push.
Los `node_modules` internos y `.env` de plugins quedan ignorados.

## Configurar MCP o providers con secretos

En `opencode/opencode.jsonc` (versionado):

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "mi-mcp": {
        "type": "remote",
        "url": "https://mcp.ejemplo.com/mcp",
        "headers": { "Authorization": "Bearer {env:MI_MCP_TOKEN}" }
      }
    }
  }
}
```

En cada máquina, exportar `MI_MCP_TOKEN` en el entorno (por ejemplo desde un
archivo local `~/.config/opencode/secrets.env`, que está en `.gitignore`, o en el
perfil de shell). Para proveedores, preferir `opencode auth login`, que guarda
las credenciales en `~/.local/share/opencode/auth.json` fuera del repo.

Plantillas: `templates/README.md`, `templates/secrets.env.example`,
`templates/opencode.secrets.example.jsonc`.

## Excluir archivos o carpetas específicas

```bash
# Solo esta máquina (no se versiona el patrón)
./sync.sh ignore 'opencode/skills/experimento-privado/**'

# Compartido entre PCs (modifica .gitignore; se sube con el próximo push)
./sync.sh ignore --shared 'opencode/plugins/local-sin-versionar/'
```

Notas:

- En Linux/macOS, los archivos ignorados que estén dentro de un directorio
  enlazado siguen existiendo físicamente en el repo local pero Git no los toca;
  no se borran en `pull` y no se envían.
- No guardes secretos reales en archivos gestionados aunque estén ignorados:
  el escáner bloquea tokens con formato conocido en el momento del commit.
- `tests/` y `docs/` están permitidos para ejemplos; el escáner no marca rutas
  de ejemplo como `/home/user/...` en documentación.

## Agregar un nuevo archivo de configuración gestionado

Editá `manifest.json` → `mappings`, agregando por ejemplo:

```json
{
  "source": "opencode/mi-config.json",
  "target": "mi-config.json",
  "kind": "file",
  "required": false,
  "description": "Descripción"
}
```

Luego:

```bash
./install.sh --dry-run
./install.sh
./sync.sh push
```

Si el archivo ya existe localmente con contenido distinto al repo, `install.sh`
se detiene con conflicto (usá `--force` para respaldar y aplicar repo, o copiá
manualmente el contenido al repo y volvé a ejecutar).

## Auto-sincronización

```bash
scripts/setup-autosync.sh --status
scripts/setup-autosync.sh --enable
scripts/setup-autosync.sh --disable

# Opciones
scripts/setup-autosync.sh --enable --interval 5
scripts/setup-autosync.sh --enable --method cron   # Linux sin systemd --user
```

- Linux: unidades en `~/.config/systemd/user/opencode-config-sync.{service,timer}`.
  Ver: `systemctl --user list-timers opencode-config-sync.timer`,
  `journalctl --user -u opencode-config-sync.service`.
  Fallback cron agrega una línea marcada `# opencode-config-sync` en `crontab -l`.
- macOS: `~/Library/LaunchAgents/com.opencode-personal-config.sync.plist`.
  Ver: `launchctl print gui/$(id -u)/com.opencode-personal-config.sync`.
- Windows: `.\setup-autosync.ps1 -Enable` / `-Disable` / `-Status`
  (tarea `OpenCodePersonalConfigSync`).
- Log de auto-sync: `~/.local/state/opencode-config-sync/sync.log`
  (y `autosync.log` para salida de cron/launchd).
- El timer ejecuta `sync.sh sync --quiet` (o `sync.ps1 sync -Quiet`). Si no hay
  remoto configurado, hace commit local y avisa en el log sin fallar.

## Backups y recuperación

- Ubicación: `~/.local/state/opencode-config-sync/backups/`.
- Retención: últimas 20 carpetas (ajustable con `OC_SYNC_KEEP_BACKUPS`).
- `./sync.sh restore <id>` restaura los archivos de `files/` en las rutas vivas
  originales bajo `$HOME`. Antes crea un backup `pre-restore`.
- Tras un restore en Linux/macOS, las rutas restauradas quedan como archivos
  reales (no symlinks): `./sync.sh push` las adopta al repo (y vuelve a enlazar)
  o `./install.sh --force` respalda y reenlaza la versión del repo.
- Restauración manual: copiar desde
  `~/.local/state/opencode-config-sync/backups/<id>/files/` a `$HOME` respetando
  rutas relativas (por ejemplo `files/.config/opencode/cli.json` → `~/.config/opencode/cli.json`).

## Escenarios de error y resolución

### Conflicto de merge en `pull`/`push`/`sync`

Síntoma: `Conflicto de merge en: ...` y el comando sale con código 2; no se
subió nada y el merge fue abortado.

Resolución recomendada:

```bash
./sync.sh status                  # ver archivos en conflicto/potenciales
./sync.sh backup
# Opción A: quiero los cambios remotos para ese archivo
git -C ~/opencode-personal-config fetch origin
git -C ~/opencode-personal-config checkout origin/main -- opencode/archivo
./sync.sh push

# Opción B: quiero conservar mi versión local (ya está en working tree)
./sync.sh sync                    # vuelve a intentar; si el remoto sigue en conflicto,
                                  # resolvé manualmente con merge y luego push
```

Si preferís resolver con Git a mano:

```bash
cd ~/opencode-personal-config
git fetch origin
git merge origin/main             # editar archivos en conflicto
git add <archivos> && git commit
./sync.sh push
```

Nunca uses `git push --force` ni `git reset --hard` sin backup.

### El escáner bloquea un commit

Síntoma: `BLOQUEADO <archivo>:<línea>: posible ...` y `commit abortado`.

1. Sacá el secreto del archivo; usá `{env:VAR}` o una plantilla.
2. Si es un archivo que no debe versionarse: `./sync.sh ignore '<patrón>'`
   (o `--shared` si aplica a todas las PCs), o borralo del repo.
3. Volvé a ejecutar `./sync.sh push`.

Si el secreto ya llegó a GitHub: **rotalo inmediatamente**, luego purgá el
historial con `git filter-repo` y forzá la actualización coordinada de todos
los clones (procedimiento excepcional, con backup).

### Symlink reemplazado por archivo real

`sync.sh status` muestra `DRIFT` o `REAL=`. `sync.sh push`/`sync` respalda el
archivo, lo copia al repo y recrea el symlink. Si querés descartar el cambio
local y volver al repo: `./install.sh --force` (hace backup primero).

### Enlace faltante o roto

`./sync.sh status` muestra `FALTA`. Soluciones: `./update.sh` (pull + install)
o `./install.sh`. `sync` también recrea faltantes.

### Error de autenticación/red en `pull`/`push`

Síntoma: `No se pudo consultar el remoto origin` o `Push falló`.

```bash
gh auth status
gh auth login
gh auth setup-git
git -C ~/opencode-personal-config ls-remote origin
```

Sin `gh`: configurar clave SSH en GitHub y usar URL `git@github.com:...`.

### `npm ci` falla

La configuración ya quedó sincronizada; las dependencias de plugins dependen de
red/permisos. Reintentar:

```bash
cd ~/.config/opencode && npm ci --no-audit --no-fund
```

O `./update.sh` cuando haya red.

### La app OpenCode no toma cambios

Verificar desde `opencode debug config` que la ruta esté cargada
(`~/.config/opencode/opencode.jsonc`), y si es necesario reiniciar el servicio:
`opencode service restart` o reiniciar OpenCode. `cli.json` puede requerir
reiniciar la TUI. `sync.sh doctor` verifica enlaces.

### Log de sincronización

```bash
tail -n 100 ~/.local/state/opencode-config-sync/sync.log
```

Es seguro truncarlo si crece demasiado (no contiene tokens):
`: > ~/.local/state/opencode-config-sync/sync.log`.

## Mantenimiento del repo

- Commits automáticos usan el mensaje
  `chore(sync): actualizar configuración personal de OpenCode` (o en inglés en
  Windows). Podés editar el repo y commitear a mano; el hook `pre-commit`
  protege igual.
- Antes de actualizar OpenCode mayor de versión, revisar si cambiaron rutas o
  formato de configuración (`opencode debug paths`, `opencode debug config`,
  documentación oficial) y ajustar `manifest.json`/plantillas si hace falta.
- `./sync.sh doctor` antes de sumar una PC nueva y después de cambios grandes.
- Ejecutar `tests/smoke-test.sh` después de modificar scripts (usa un `HOME`
  temporal aislado y un remoto bare local; no toca la config real).
