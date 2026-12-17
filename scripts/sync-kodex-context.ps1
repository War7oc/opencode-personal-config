# scripts/sync-kodex-context.ps1
#
# Script para Windows 11 que ayuda a Kodex a recordar el contexto en sesiones nuevas.
#
# Uso:
#   .\scripts\sync-kodex-context.ps1
#   .\scripts\sync-kodex-context.ps1 -Clipboard
#   .\scripts\sync-kodex-context.ps1 -Clipboard -ForceSync
#
# Qué hace:
# 1. (Opcional) Ejecuta .\sync.ps1 sync para traer el contexto más reciente desde GitHub.
# 2. Muestra en pantalla el contenido de docs/CONTEXTO-KODEX.md.
# 3. Opcional: copia el contenido al portapapeles.
#
# Requisitos: estar en la carpeta raíz del repositorio opencode-personal-config.

[CmdletBinding()]
param(
    [switch]$Clipboard,
    [switch]$ForceSync
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Get-Item (Join-Path $PSScriptRoot '..' -Resolve)).FullName
$contextFile = Join-Path $repoRoot 'docs\CONTEXTO-KODEX.md'
$syncScript = Join-Path $repoRoot 'platform\windows\sync.ps1'

Write-Host "== Kodex :: Sincronizar contexto para sesiones nuevas ==" -ForegroundColor Cyan
Write-Host "Repo: $repoRoot"
Write-Host ""

# 1) Sincronizar con GitHub para traer el contexto más reciente
if ($ForceSync) {
    if (Test-Path -LiteralPath $syncScript) {
        Write-Host "-- Ejecutando .\sync.ps1 sync para traer contexto reciente --" -ForegroundColor Yellow
        & $syncScript sync
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "El sync falló, pero igual se usará el contexto local si existe."
        }
    } else {
        Write-Warning "No se encontró $syncScript; se omite el sync."
    }
}

Write-Host ""

# 2) Mostrar el contexto
if (Test-Path -LiteralPath $contextFile) {
    $contenido = Get-Content -LiteralPath $contextFile -Raw -Encoding UTF8

    Write-Host "========================================================" -ForegroundColor Green
    Write-Host " CONTEXTO PARA KODEX - Copiá y pegalo al iniciar sesión" -ForegroundColor Green
    Write-Host "========================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host $contenido
    Write-Host ""
    Write-Host "========================================================" -ForegroundColor Green
    Write-Host " Fin del contexto. Pegalo arriba al empezar con Kodex.  " -ForegroundColor Green
    Write-Host "========================================================" -ForegroundColor Green

    # 3) Opcional: copiar al portapapeles
    if ($Clipboard) {
        try {
            $contenido | Set-Clipboard
            Write-Host "`n[Portapapeles] El contexto se copió al portapapeles. Ya podés pegarlo en tu sesión nueva." -ForegroundColor Cyan
        } catch {
            Write-Warning "No se pudo copiar al portapapeles: $($_.Exception.Message)"
        }
    }
} else {
    Write-Error "No se encontró el archivo de contexto: $contextFile"
    Write-Host "Ejecutá primero .\install.ps1 o cloná el repositorio nuevamente."
    exit 1
}

exit 0
