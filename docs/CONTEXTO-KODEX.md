# Contexto para Kodex — Usuario: War7oc

> Este archivo permite que Kodex se ponga al día al inicio de cada sesión nueva.
> Copiá su contenido y pegalo al inicio de una conversación nueva conmigo.

## Usuario
- **Nombre:** War7oc
- **Email:** hperaltaatkinson.1884@gmail.com
- **Repositorio privado:** https://github.com/War7oc/opencode-personal-config
- **Idioma:** español

## Máquinas configuradas (sincronizadas con el repo privado)

| Sistema | Ruta del repo | Ruta de config OpenCode | Auto-sync |
|---------|--------------|------------------------|-----------|
| Linux (root) | `/root/opencode-personal-config` | `~/.config/opencode` | systemd --user (10 min) |
| Notebook Windows 11 | `C:\Users\War7oc\opencode-personal-config` | `C:\Users\War7oc\.config\opencode` | Task Scheduler (10 min) |
| Escritorio Windows 11 | `C:\Users\War7oc\opencode-personal-config` | `C:\Users\War7oc\.config\opencode` | Task Scheduler (10 min) |

## Sistema implementado

Sincronización de configuración personal de OpenCode entre múltiples PCs mediante repositorio privado de GitHub.

### Scripts principales
- `install.sh` / `install.ps1` — instalación y enlazado (symlinks en Linux, copia en Windows)
- `sync.sh` / `sync.ps1` — `status`, `push`, `pull`, `sync`, `backup`, `restore`, `doctor`
- `update.sh` / `update.ps1` — pull + refrescar enlaces y dependencias
- `scripts/learn.sh` — registro manual de aprendizajes
- `scripts/auto-learn.sh` — registro automático desde `inbox/` hacia `learnings/`
- `scripts/setup-autosync.sh` / `setup-autosync.ps1` — configurar auto-sync periódico
- `scripts/secret_scan.py` — escáner de secretos (pre-commit, push, doctor)
- `scripts/oc_tool.py` — manifiesto, backups, adopción de directorios
- `scripts/lib.sh` — funciones comunes bash

### Carpetas del repositorio
- `opencode/` — configuración versionable de OpenCode
  - `opencode.jsonc`, `cli.json`, `package.json`, `package-lock.json`
  - `agents/` — agentes personalizados (incluye `registrador-aprendizajes.md`)
  - `skills/`, `commands/`, `plugins/`
  - `learnings/` — notas registradas de aprendizajes
  - `inbox/` — bandeja de entrada para notas rápidas (auto-learn)
- `templates/` — plantillas sin secretos (auth, service, secrets.env, opencode.secrets)
- `platform/windows/` — scripts PowerShell para Windows 11
- `platform/linux/` — units systemd de referencia
- `platform/macos/` — plantilla plist de referencia
- `docs/` — INVENTARIO.md, ARQUITECTURA.md, MANTENIMIENTO.md, IMPLEMENTACION.md
- `tests/` — smoke-test.sh (62 pruebas, 62 OK)

## Estado actual (último commit)

```
a99ea8c docs: documentar implementación completa del sistema de sincronización
```

El repositorio está al día con `origin/main`.

## Reglas de seguridad

- **Nunca** subir API keys, passwords, tokens ni credenciales al repositorio.
- `auth.json`, `service.json`, `.env*`, `*.db*`, logs, `node_modules` están excluidos.
- En `opencode.jsonc` usar referencias `{env:VARIABLE}` para credenciales.
- El hook `pre-commit` y `secret_scan.py` bloquean commits con secretos detectados.

## Cómo usar este archivo en una sesión nueva

Cuando abras una conversación nueva conmigo (Kodex), copiá todo el contenido de este archivo y pegalo al inicio. Así sabré quién sos, qué estamos haciendo y en qué estado está el sistema, sin tener que empezar de cero.

---

*Generado por Kodex para War7oc — 2026-12-16*
