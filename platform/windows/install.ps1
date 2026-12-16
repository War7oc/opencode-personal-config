[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$SkipDeps,
    [switch]$SkipOpenCodeCheck,
    [switch]$AutoSync,
    [switch]$DryRun,
    [switch]$Quiet,
    [string]$RepoUrl = '',
    [string]$RepoDir = ''
)

. (Join-Path $PSScriptRoot 'common.ps1')
if ($Quiet) { $script:OcQuiet = $true }
if ($DryRun) { $script:OcDryRun = $true }

# Optional clone of the private repo on a new machine.
if ($RepoUrl) {
    $dest = if ($RepoDir) { $RepoDir } else { Join-Path $HOME 'opencode-personal-config' }
    if (-not (Test-Path -LiteralPath (Join-Path $dest 'manifest.json'))) {
        $git = Get-Command git -ErrorAction SilentlyContinue
        if (-not $git) { Write-Error 'git es necesario para clonar.'; exit 1 }
        if ($DryRun) { Write-Host "[dry-run] clonaria $RepoUrl en $dest" }
        else {
            Write-Host "Clonando repositorio privado en $dest ..."
            $parent = Split-Path $dest -Parent
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
            $gh = Get-Command gh -ErrorAction SilentlyContinue
            $cloned = $false
            if ($gh) {
                & gh auth status *> $null
                if ($LASTEXITCODE -eq 0) {
                    & gh repo clone $RepoUrl $dest
                    if ($LASTEXITCODE -eq 0) { $cloned = $true }
                }
            }
            if (-not $cloned) {
                $env:GIT_TERMINAL_PROMPT = '0'
                & git clone $RepoUrl $dest
                if ($LASTEXITCODE -ne 0) {
                    Write-Error "No se pudo clonar el repo privado. Autentica con: gh auth login; gh auth setup-git (o SSH)."
                    exit 1
                }
            }
            $env:OC_CONFIG_REPO = $dest
            $forward = @{}
            if ($Force) { $forward['Force'] = $true }
            if ($SkipDeps) { $forward['SkipDeps'] = $true }
            if ($SkipOpenCodeCheck) { $forward['SkipOpenCodeCheck'] = $true }
            if ($AutoSync) { $forward['AutoSync'] = $true }
            if ($Quiet) { $forward['Quiet'] = $true }
            & (Join-Path $dest 'platform\windows\install.ps1') @forward
            exit $LASTEXITCODE
        }
    }
}

Initialize-OcEnvironment
if (-not (Test-Path -LiteralPath (Join-Path $script:OcRepoRoot '.git'))) {
    Write-Error "El directorio $script:OcRepoRoot no es un clon Git (falta .git)."
    exit 1
}

Write-Host "== opencode-personal-config :: instalacion (Windows) =="
Write-Host "Repo:    $script:OcRepoRoot"
Write-Host "Config:  $script:OcConfigDir"
Write-Host "Backups: $script:OcBackupRoot"
if ($DryRun) { Write-Host "Modo:    dry-run (no se modifica nada)" }
Write-Host ''

Write-Host '-- Comprobando dependencias --'
$gitCmd = Get-Command git -ErrorAction SilentlyContinue
if (-not $gitCmd) { Write-Error 'git no esta instalado.'; exit 1 }
Write-Host "  ok  git $(git --version)"
$py = Find-OcPython
if ($py) {
    $ver = & $py.Exe @($py.Prefix) --version 2>&1 | Select-Object -First 1
    Write-Host "  ok  $ver"
} else {
    Write-Warning 'Python 3 no encontrado: el hook pre-commit y el escaner de secretos no funcionaran.'
}
if (-not $SkipOpenCodeCheck) {
    $oc = Get-Command opencode -ErrorAction SilentlyContinue
    if ($oc) {
        $ocVer = (& opencode --version 2>$null | Select-Object -First 1)
        Write-Host "  ok  opencode $ocVer"
    } else {
        Write-Warning 'OpenCode no esta instalado. Instalalo con el metodo oficial y luego ejecuta update.ps1.'
    }
}
$ghCmd = Get-Command gh -ErrorAction SilentlyContinue
if ($ghCmd) {
    & gh auth status *> $null
    if ($LASTEXITCODE -eq 0) { Write-Host '  ok  GitHub CLI autenticado' }
    else { Write-Host "  --  gh sin autenticacion: ejecuta 'gh auth login' y 'gh auth setup-git'" }
} else {
    Write-Host '  --  gh no instalado (opcional)'
}
if (-not (Test-OcGitRemote)) { Write-Host "  --  remoto 'origin' sin configurar todavia" }
Write-Host ''

if (-not $DryRun) {
    foreach ($d in @('opencode\agents', 'opencode\skills', 'opencode\commands', 'opencode\plugins')) {
        $path = Join-Path $script:OcRepoRoot $d
        if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType Directory -Force -Path $path | Out-Null }
    }
}

Write-Host '-- Plan de instalacion --'
$conflicts = @(Test-OcInstallConflicts)
if ($conflicts.Count -gt 0 -and -not $Force) {
    Write-Host 'Instalacion detenida: conflictos entre la config local y el repo:' -ForegroundColor Red
    foreach ($c in $conflicts) { Write-Host "  CONFLICTO $c" -ForegroundColor Red }
    Write-Host 'No se modifico nada. Revisa los archivos y luego:'
    Write-Host '  .\install.ps1 -Force    # respalda lo local y aplica la version del repo'
    exit 3
}

# Adoptar solo archivos locales nuevos que no existan en el repo (sin pisar conflictos).
function Adopt-OcNewLocalFiles {
    $count = 0
    foreach ($m in Get-OcMappings) {
        $repoPath = Get-OcMappingSourcePath $m
        $livePath = Get-OcMappingLivePath $m
        if (-not (Test-Path -LiteralPath $livePath)) { continue }
        if ($m.kind -eq 'file') {
            if ((Test-Path -LiteralPath $livePath -PathType Leaf) -and -not (Test-Path -LiteralPath $repoPath -PathType Leaf)) {
                if ($DryRun) { Write-Host "[dry-run] adoptaria archivo local nuevo: $($m.target)" }
                else {
                    $parent = Split-Path $repoPath -Parent
                    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
                    Copy-Item -LiteralPath $livePath -Destination $repoPath -Force
                    Say-Oc "Adoptado archivo local nuevo en repo: $($m.source)"
                }
                $count++
            }
        } elseif ($m.kind -eq 'dir') {
            $liveFiles = Get-OcTreeFiles $livePath
            foreach ($rel in $liveFiles.Keys) {
                $dest = Join-Path $repoPath ($rel -replace '/', '\')
                if (-not (Test-Path -LiteralPath $dest -PathType Leaf)) {
                    if ($DryRun) { Write-Host "[dry-run] adoptaria archivo local nuevo: $($m.source)/$rel" }
                    else {
                        $parent = Split-Path $dest -Parent
                        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
                        Copy-Item -LiteralPath $liveFiles[$rel] -Destination $dest -Force
                        Say-Oc "Adoptado archivo local nuevo en repo: $($m.source)/$rel"
                    }
                    $count++
                }
            }
        }
    }
    return $count
}

[void](Adopt-OcNewLocalFiles)
$forceFlag = [bool]$Force
[void](Copy-OcRepoToLive -BackupLabel 'install' -Force:$forceFlag)
if (-not $DryRun) { Register-OcHooks; Write-Host '-- Hooks de Git activados (core.hooksPath=.githooks) --' }

if (-not $SkipDeps) {
    [void](Install-OcPluginDeps)
} else {
    Write-Host '-- Dependencias de plugins omitidas (-SkipDeps) --'
}

$authPath = Join-Path $HOME '.local\share\opencode\auth.json'
if (-not (Test-Path -LiteralPath $authPath)) {
    Write-Host ''
    Write-Host "Nota: no hay credenciales locales en $authPath."
    Write-Host "      En cada PC ejecuta 'opencode auth login' (recomendado). Plantillas en templates\."
}

if ($AutoSync) {
    Write-Host ''
    & (Join-Path $PSScriptRoot 'setup-autosync.ps1') -Enable
}

Write-OcLog 'INFO' "Instalacion completada: $script:OcRepoRoot -> $script:OcConfigDir"
if (-not $DryRun) {
    Write-Host ''
    Write-Host 'Listo. Proximos pasos:'
    Write-Host '  1) .\sync.ps1 status'
    Write-Host '  2) .\sync.ps1 push   (cuando el remoto este configurado)'
    if (-not $AutoSync) { Write-Host '  3) .\setup-autosync.ps1 -Enable   # sincronizacion periodica' }
}
exit 0
