# Plantillas de configuración local

Estas plantillas documentan cómo reconstruir en cada máquina los archivos que
**no** se versionan porque contienen credenciales o estado local.

Regla de oro: los secretos viven solo en la máquina local. El repositorio
privado puede contener únicamente ejemplos, placeholders `<...>` o referencias
`{env:VARIABLE}`.

| Archivo local | Plantilla | Cómo se prepara en cada máquina |
|---|---|---|
| `~/.local/share/opencode/auth.json` | `auth.json.example` | Preferentemente `opencode auth login`. Si se edita a mano, copiar la plantilla a la ruta real con permisos `600`. |
| `~/.config/opencode/service.json` | `service.json.example` | Lo autogenera OpenCode al iniciar el servicio; no copiarlo entre máquinas. |
| Variables de entorno (`secrets.env`) | `secrets.env.example` | Copiar fuera del repo, completar localmente y exportar en el perfil de la máquina. |
| `opencode/opencode.jsonc` (fragmentos con secretos) | `opencode.secrets.example.jsonc` | Usar referencias `{env:VAR}` en el archivo versionado; los valores reales quedan en el entorno local. |

## Ejemplo de credenciales de proveedor

1. En cada PC ejecutar `opencode auth login` y elegir OpenRouter (o el proveedor
   que uses). Eso escribe `auth.json` localmente.
2. La configuración no secreta (modelo por defecto, proveedores, headers no
   sensibles, MCP, agentes, skills) sí viaja por Git.

## Ejemplo de MCP con credenciales

En `opencode/opencode.jsonc` (versionado):

```jsonc
"mcp": {
  "servers": {
    "mi-mcp": {
      "type": "remote",
      "url": "https://mcp.ejemplo.com/mcp",
      "headers": { "Authorization": "Bearer {env:MI_MCP_TOKEN}" }
    }
  }
}
```

En la máquina local se exporta `MI_MCP_TOKEN` (por ejemplo desde
`~/.config/opencode/secrets.env`, que está en `.gitignore`) o se usa
`opencode mcp auth` si el servidor soporta OAuth. El hook `pre-commit` y el
escáner de secretos bloquean cualquier intento de commit con tokens reales.
