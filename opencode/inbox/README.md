# Bandeja de entrada de aprendizajes (`inbox`)

Dejá aquí notas rápidas (`.md` o `.txt`) cuando quieras registrar algo sin preocuparte del formato.

Cada 10 minutos, el auto-sync ejecuta `scripts/auto-learn.sh`, que:

1. Lee los archivos nuevos de `inbox/`.
2. Les agrega frontmatter (fecha, categoría `inbox`, etiqueta `auto`).
3. Los mueve a `opencode/learnings/` con nombre `YYYY-MM-DD-<slug>.md`.
4. Los archive en `inbox/.procesados/` para no volver a procesarlos.
5. Commitea y sube al repositorio privado.

Ejemplo de nota rápida en `inbox/mi-nota.md`:

```
Hoy aprendí que OpenCode lee opencode.jsonc y no opencode.json si este último está vacío.
```

No hace falta que le agregues fecha ni formato: `auto-learn.sh` se encarga de todo.

## Seguridad

Nunca pongas API keys, passwords ni tokens reales aquí. El escáner de secretos y el hook `pre-commit` bloquearán el commit si detectan credenciales.
