# scripts/kodex-remember.ps1
#
# Agregá esto a tu perfil de PowerShell ($PROFILE) para que Kodex te recuerde
# el contexto al abrir cada sesión nueva.
#
# Cómo instalar:
#   1. Abrí PowerShell y ejecutá: notepad $PROFILE
#   2. Agregá al final del archivo:
#          & (Join-Path $env:USERPROFILE 'opencode-personal-config\scripts\kodex-remember.ps1')
#   3. Guardá y cerrá. La próxima vez que abras PowerShell, verás el resumen.
#
# Requiere que el repositorio esté clonado en $env:USERPROFILE\opencode-personal-config.

param([switch]$Silent)

$repoRoot = Join-Path $env:USERPROFILE 'opencode-personal-config'
# Nota: esta ruta usa $env:USERPROFILE, no una ruta hardcodeada de usuario.
$contextFile = Join-Path $repoRoot 'docs\CONTEXTO-KODEX.md'

if (-not (Test-Path -LiteralPath $contextFile)) {
    if (-not $Silent) {
        Write-Warning "Kodex: no se encontró CONTEXTO-KODEX.md en $repoRoot"
        Write-Host "   Ejecutá primero .\install.ps1 o cloná el repositorio privado."
    }
    exit 0
}

if (-not $Silent) {
    Write-Host "`n== Kodex recuerda: War7oc, sistema de sincronización de OpenCode ==" -ForegroundColor Cyan
    Write-Host "Repo: $repoRoot"
    Write-Host "Contexto: docs\CONTEXTO-KODEX.md"
    Write-Host "Para ver el contexto completo: .\scripts\sync-kodex-context.ps1 -Clipboard"
    Write-Host ""
}
