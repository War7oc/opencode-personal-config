[CmdletBinding()]
param(
    [switch]$NoPull,
    [switch]$SkipDeps,
    [switch]$Force,
    [switch]$Quiet
)

. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-OcEnvironment
if ($Quiet) { $script:OcQuiet = $true }

Write-Host '== opencode-personal-config :: update (Windows) =='
if (-not $NoPull) {
    if (Test-OcGitRemote) {
        Write-Host '-- Descargando cambios remotos (sync.ps1 pull) --'
        $pullArgs = @{}
        if ($Quiet) { $pullArgs['Quiet'] = $true }
        & (Join-Path $PSScriptRoot 'sync.ps1') pull @pullArgs
        $rc = $LASTEXITCODE
        if ($rc -ne 0) {
            Write-Error "No se pudo actualizar desde el remoto (codigo $rc). No se modifico la configuracion local."
            exit $rc
        }
    } else {
        Say-Oc 'Sin remoto origin; se omite pull (solo se refrescan archivos locales).'
    }
} else {
    Say-Oc 'Pull omitido (-NoPull).'
}

Write-Host ''
Write-Host '-- Re-aplicando archivos y dependencias (install.ps1) --'
$installArgs = @{ SkipOpenCodeCheck = $true }
if ($Force) { $installArgs['Force'] = $true }
if ($SkipDeps) { $installArgs['SkipDeps'] = $true }
if ($Quiet) { $installArgs['Quiet'] = $true }
& (Join-Path $PSScriptRoot 'install.ps1') @installArgs
exit $LASTEXITCODE
