# Notas y aprendizajes personales

Este directorio guarda notas de aprendizaje registradas con
`scripts/learn.sh`. Cada archivo es un Markdown con frontmatter:

```markdown
---
fecha: 2026-12-16T13:00:00Z
categoria: general
etiquetas: opencode, sincronizacion
origen: opencode-personal-config
---

Texto del aprendizaje...
```

## Cómo registrar un aprendizaje

```bash
# Desde la raíz del repo
./scripts/learn.sh "Hoy aprendí que X se configura así" --categoria opencode --etiqueta config
```

El script crea un archivo `opencode/learnings/YYYY-MM-DD-<slug>.md` y, si hay
remoto configurado, ejecuta `./sync.sh push` para subirlo a GitHub.

El auto-sync (timer cada 10 min) también lo subirá automáticamente si ya está
en el working tree y no hay conflictos.

## Seguridad

Nunca pongas API keys, passwords ni tokens reales aquí: el hook `pre-commit`
y el escáner de secretos (`scripts/secret_scan.py`) bloquearán el commit.
Usa referencias `{env:VARIABLE}` si necesitas documentar credenciales.
