# scripts/kodex-remember.ps1
#
# Se ejecuta al abrir cada sesión de PowerShell (agregalo a tu $PROFILE).
# Lee docs/CONTEXTO-KODEX.md y lo muestra en pantalla para que lo copies y pegues
# al iniciar una sesión nueva con Kodex.
#
# Cómo instalar:
#   1. Abrí PowerShell y ejecutá: notepad $PROFILE
#   2. Agregá al final del archivo:
#          & (Join-Path $env:USERPROFILE 'opencode-personal-config\scripts\kodex-remember.ps1')
#   3. Guardá y cerrá.
#
# Requiere que el repositorio esté clonado en $env:USERPROFILE\opencode-personal-config.

param([switch]$Silent, [switch]$ForceSync)

$repoRoot = Join-Path $env:USERPROFILE 'opencode-personal-config'
$contextFile = Join-Path $repoRoot 'docs\CONTEXTO-KODEX.md'
$syncScript = Join-Path $repoRoot 'platform\windows\sync.ps1'

# Opcional: sincronizar antes de mostrar (trae el contexto más reciente de GitHub)
if ($ForceSync -and (Test-Path -LiteralPath $syncScript)) {
    & $syncScript sync
}

if (-not (Test-Path -LiteralPath $contextFile)) {
    if (-not $Silent) {
        Write-Warning "Kodex: no se encontró CONTEXTO-KODEX.md en $repoRoot"
        Write-Host "   Ejecutá primero .\install.ps1 o cloná el repositorio privado."
    }
    exit 0
}

$contenido = Get-Content -LiteralPath $contextFile -Raw -Encoding UTF8

if (-not $Silent) {
    Write-Host "`n========================================================================" -ForegroundColor Cyan
    Write-Host " KODEX RECUERDA: War7oc - Sistema de sincronización de OpenCode" -ForegroundColor Cyan
    Write-Host "========================================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host $contenido
    Write-Host ""
    Write-Host " Para iniciar sesión conmigo, copiá y pegá el bloque de arriba." -ForegroundColor Gray
    Write-Host " O ejecutá: .\scripts\sync-kodex-context.ps1 -Clipboard" -ForegroundColor Gray
    Write-Host "========================================================================\n" -ForegroundColor Cyan
}
