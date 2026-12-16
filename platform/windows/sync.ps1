[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Action = 'status',
    [Parameter(Position = 1)]
    [string]$Arg1 = '',
    [switch]$Quiet,
    [switch]$Offline,
    [switch]$Shared,
    [int]$Lines = 80,
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-OcEnvironment
if ($Quiet) { $script:OcQuiet = $true }
if ($DryRun) { $script:OcDryRun = $true }

function Show-OcUsage {
    @'
Uso: .\sync.ps1 <comando> [opciones]
Comandos (Windows nativo, modo copia):
  status [--offline]      Muestra cambios locales, estado remoto y diferencias live/repo.
  push                    Adopta cambios live en el repo, commitea y sube.
  pull                    Descarga e integra cambios remotos sin pisar cambios locales.
  sync                    Sincronizacion completa: adopta, commitea, integra y sube.
  backup                  Backup local de las rutas gestionadas.
  backups                 Lista backups.
  restore <id|latest>     Restaura un backup (hace backup de seguridad antes).
  ignore [--shared] PAT   Excluye patron en .git/info/exclude o .gitignore.
  log [-Lines N]          Ultimas lineas del registro.
  doctor                  Diagnostico completo.
Opciones: -Quiet -Offline -Shared -Lines N -DryRun
'@
}

function Invoke-OcFetch {
    if (-not (Test-OcGitRemote)) { return $false }
    $res = Invoke-OcGit -GitArgs @('fetch', 'origin', '--prune')
    if ($res.ExitCode -ne 0) {
        if ($res.Output) { Write-Host $res.Output -ForegroundColor DarkYellow }
        Warn-Oc "No se pudo consultar origin. Verifica red y autenticacion."
        return $false
    }
    return $true
}

function Merge-OcRemote([string]$Branch, [string]$BackupLabel) {
    $backup = Backup-OcManaged $BackupLabel
    if ($backup) { Say-Oc "Backup creado: $backup" }
    $oldRes = Invoke-OcGit -GitArgs @('rev-parse', 'HEAD')
    $old = if ($oldRes.ExitCode -eq 0) { $oldRes.Output.Trim() } else { '' }
    $merge = Invoke-OcGit -GitArgs @('merge', '--no-edit', "origin/$Branch")
    if ($merge.ExitCode -ne 0) {
        $conf = Invoke-OcGit -GitArgs @('diff', '--name-only', '--diff-filter=U')
        if ($conf.Output) { Warn-Oc ("Conflicto de merge en: " + ($conf.Output -replace '\s+', ' ')) }
        [void](Invoke-OcGit -GitArgs @('merge', '--abort'))
        Write-OcLog 'ERROR' "Conflicto de merge con origin/$Branch; abortado"
        Write-Error "Merge abortado. No se sobrescribieron cambios locales."
        return 2
    }
    $newRes = Invoke-OcGit -GitArgs @('rev-parse', 'HEAD')
    $new = $newRes.Output.Trim()
    if ($old -ne $new) {
        Say-Oc "Repo actualizado con origin/$Branch ($($old.Substring(0,7)) -> $($new.Substring(0,7)))."
        Write-OcLog 'INFO' "Integrado origin/$Branch : $old -> $new"
        [void](Copy-OcRepoToLive -BackupLabel 'post-merge' -Force)
        $diff = Invoke-OcGit -GitArgs @('diff', '--name-only', $old, $new)
        if ($diff.ExitCode -eq 0 -and ($diff.Output -split "`n") -contains 'opencode/package-lock.json') {
            [void](Install-OcPluginDeps)
        }
    }
    return 0
}

function Publish-OcConfig {
    [void](Collect-OcLiveToRepo)
    if (-not (Invoke-OcSecretScan -Worktree)) {
        Write-OcLog 'ERROR' 'Escaneo de secretos bloqueo el commit'
        Write-Error "Escaneo de secretos bloqueo el commit. No se commiteo nada."
        return 1
    }
    [void](Invoke-OcGit -GitArgs @('add', '-A'))
    $st = Invoke-OcGit -GitArgs @('status', '--porcelain')
    if (-not [string]::IsNullOrWhiteSpace($st.Output)) {
        $commit = Invoke-OcGit -GitArgs @('commit', '-m', 'chore(sync): update personal OpenCode configuration')
        if ($commit.ExitCode -ne 0) {
            if ($commit.Output) { Write-Host $commit.Output -ForegroundColor DarkYellow }
            [void](Invoke-OcGit -GitArgs @('reset', '-q'))
            Write-OcLog 'ERROR' 'Commit rechazado (hook/secretos o config de git)'
            Write-Error "Commit rechazado. Cambios quedan sin commitear."
            return 1
        }
        Say-Oc "Commit creado: $(Get-OcCurrentBranch) $(($commit.Output -split "`n")[0])"
    }
    if (-not (Test-OcGitRemote)) {
        Warn-Oc "No hay remoto 'origin' configurado; los cambios quedaron commiteados solo en local."
        return 0
    }
    $branch = Get-OcCurrentBranch
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if (-not (Invoke-OcFetch)) { return 1 }
        if (Test-OcRemoteBranch $branch) {
            $ab = Get-OcAheadBehind $branch
            if ($ab.Behind -gt 0) {
                $mr = Merge-OcRemote $branch 'pre-merge'
                if ($mr -ne 0) { return $mr }
            }
        }
        $push = Invoke-OcGit -GitArgs @('push', '-u', 'origin', $branch)
        if ($push.ExitCode -eq 0) {
            Say-Oc "Push completado: origin/$branch."
            return 0
        }
        if ($push.Output -match 'non-fast-forward|fetch first|rejected' -and $attempt -lt 3) {
            Warn-Oc "Push rechazado porque el remoto avanzo; reintentando ($attempt/3)..."
            continue
        }
        if ($push.Output) { Write-Host $push.Output -ForegroundColor DarkYellow }
        Write-OcLog 'ERROR' "Push fallido a origin/$branch"
        Write-Error "Push fallido. Revisa autenticacion/permisos."
        return 1
    }
    return 1
}

function Pull-OcConfig {
    if (Test-OcGitInProgress) {
        Write-Error "Hay una operacion de Git en curso (merge/rebase)."
        return 2
    }
    $st = Invoke-OcGit -GitArgs @('status', '--porcelain')
    if (-not [string]::IsNullOrWhiteSpace($st.Output)) {
        Write-Error "Hay cambios locales sin commitear. No se descarga nada para no pisarlos."
        return 1
    }
    $live = @(Get-OcLiveChanges | Where-Object { $_ -notlike 'falta en live:*' })
    if ($live.Count -gt 0) {
        Write-Error "Hay cambios en la configuracion local sin subir al repo. Ejecuta 'sync.ps1 push' o 'sync.ps1 sync'."
        return 1
    }
    if (-not (Test-OcGitRemote)) { Say-Oc "Sin remoto 'origin'; nada para descargar."; return 0 }
    if (-not (Invoke-OcFetch)) { return 1 }
    $branch = Get-OcCurrentBranch
    if (-not (Test-OcRemoteBranch $branch)) { Say-Oc "La rama origin/$branch todavia no existe; ejecuta push."; return 0 }
    $ab = Get-OcAheadBehind $branch
    if ($ab.Behind -eq 0) {
        if ($ab.Ahead -gt 0) { Say-Oc "Al dia con el remoto; tenes $($ab.Ahead) commit(s) locales para subir." }
        else { Say-Oc "Al dia con origin/$branch. No hay cambios remotos." }
        return 0
    }
    $mr = Merge-OcRemote $branch 'pre-pull'
    if ($mr -ne 0) { return $mr }
    if ($ab.Ahead -gt 0) { Say-Oc "Integracion lista. Ejecuta 'sync.ps1 push' para subir." }
    return 0
}

function Show-OcStatus {
    Write-Host "== opencode-personal-config :: estado (Windows) =="
    Write-Host "Repo:    $script:OcRepoRoot"
    Write-Host "Config:  $script:OcConfigDir"
    $branch = Get-OcCurrentBranch
    Write-Host "Rama:    $branch"
    Write-Host "Remoto:  $(Get-OcRemoteRedacted)"
    $log = Invoke-OcGit -GitArgs @('log', '-1', '--format=%h %cs %s')
    if ($log.ExitCode -eq 0 -and $log.Output) { Write-Host "Commit:  $($log.Output)" }
    if (Test-OcGitInProgress) {
        Write-Host "CONFLICTO/OPERACION EN CURSO: merge/rebase pendiente." -ForegroundColor Red
        $conf = Invoke-OcGit -GitArgs @('diff', '--name-only', '--diff-filter=U')
        if ($conf.Output) { Write-Host ("  conflicto: " + ($conf.Output -replace '\s+', ', ')) }
    }
    $changed = Invoke-OcGit -GitArgs @('status', '--porcelain=v1')
    Write-Host ''
    if ($changed.Output) {
        Write-Host "Cambios locales sin commitear:"
        Write-Host ($changed.Output -split "`n" | ForEach-Object { "  $_" } | Out-String).TrimEnd()
    } else {
        Write-Host "Working tree de Git: limpio."
    }
    Write-Host ''
    if (-not (Test-OcGitRemote)) {
        Write-Host "Sincronizacion remota: sin remoto (solo local)."
    } elseif ($Offline) {
        Write-Host "Sincronizacion remota: no consultada (-Offline)."
    } elseif (Invoke-OcFetch) {
        if (Test-OcRemoteBranch $branch) {
            $ab = Get-OcAheadBehind $branch
            if ($ab.Ahead -eq 0 -and $ab.Behind -eq 0) { Write-Host "Sincronizacion remota: AL DIA con origin/$branch." }
            elseif ($ab.Behind -eq 0) { Write-Host "Sincronizacion remota: $($ab.Ahead) commit(s) ADELANTE sin subir." }
            elseif ($ab.Ahead -eq 0) { Write-Host "Sincronizacion remota: DESACTUALIZADO, $($ab.Behind) commit(s) DETRAS de origin/$branch." }
            else { Write-Host "Sincronizacion remota: DIVERGIDO ($($ab.Ahead) adelante, $($ab.Behind) detras)." }
            if ($ab.Behind -gt 0) {
                $remoteFiles = Invoke-OcGit -GitArgs @('diff', '--name-only', "HEAD..origin/$branch")
                $localFiles = New-Object System.Collections.ArrayList
                foreach ($cmd in @(@('diff', '--name-only', 'HEAD'), @('diff', '--cached', '--name-only'), @('ls-files', '--others', '--exclude-standard'))) {
                    $r = Invoke-OcGit -GitArgs $cmd
                    if ($r.ExitCode -eq 0 -and $r.Output) { foreach ($l in ($r.Output -split "`n")) { if ($l.Trim()) { [void]$localFiles.Add($l.Trim()) } } }
                }
                $rNames = @()
                if ($remoteFiles.Output) { $rNames = @($remoteFiles.Output -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
                $overlap = @($localFiles | Select-Object -Unique | Where-Object { $rNames -contains $_ })
                if ($overlap.Count -gt 0) {
                    Write-Host "  CONFLICTO POTENCIAL (tocados local y remotamente):"
                    foreach ($o in $overlap) { Write-Host "    $o" }
                }
            }
        } else {
            Write-Host "Sincronizacion remota: origin/$branch todavia no existe (primer push pendiente)."
        }
    } else {
        Write-Host "Sincronizacion remota: no se pudo consultar origin (red/auth)."
    }
    Write-Host ''
    $liveChanges = @(Get-OcLiveChanges)
    if ($liveChanges.Count -gt 0) {
        Write-Host "Diferencias entre config local y repo (modo copia):"
        foreach ($c in $liveChanges) { Write-Host "  $c" }
    } else {
        Write-Host "Config local y repo: sincronizados (sin diferencias en archivos gestionados)."
    }
    $backups = @()
    if (Test-Path -LiteralPath $script:OcBackupRoot) { $backups = @(Get-ChildItem -LiteralPath $script:OcBackupRoot -Directory) }
    Write-Host ''
    Write-Host "Backups: $($backups.Count) disponible(s) en $script:OcBackupRoot"
    Write-Host "Log:     $script:OcLogFile"
}

function Show-OcDoctor {
    $rc = 0
    Write-Host "== opencode-personal-config :: doctor (Windows) =="
    foreach ($c in @('git', 'python', 'node', 'npm', 'opencode', 'gh')) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if ($cmd) {
            $ver = ''
            try { $ver = (& $c --version 2>$null | Select-Object -First 1) } catch { $ver = '' }
            Write-Host "  ok  $c $ver"
        } else {
            Write-Host "  --  $c no instalado (opcional o requerido segun el caso)"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $script:OcRepoRoot '.git')) { Write-Host "  ok  repo Git" } else { Write-Host "  ERROR falta repo Git"; $rc = 1 }
    $hooks = Invoke-OcGit -GitArgs @('config', '--get', 'core.hooksPath')
    if ($hooks.Output -eq '.githooks') { Write-Host "  ok  hook pre-commit activo (.githooks)" } else { Write-Host "  ERROR hook pre-commit no activo"; $rc = 1 }
    if (Test-OcGitRemote) { Write-Host "  ok  remoto origin: $(Get-OcRemoteRedacted)" } else { Write-Host "  --  remoto origin sin configurar" }
    Write-Host ''
    Write-Host "-- Escaneo de secretos sobre archivos versionados --"
    if (Invoke-OcSecretScan -Tracked) { Write-Host "  ok  sin secretos detectados" } else { Write-Host "  ERROR secretos detectados"; $rc = 1 }
    Write-Host ''
    Show-OcStatus
    return $rc
}

function Restore-OcBackup([string]$Id) {
    if ([string]::IsNullOrWhiteSpace($Id)) {
        Write-Host "Backups disponibles:"
        if (Test-Path -LiteralPath $script:OcBackupRoot) {
            Get-ChildItem -LiteralPath $script:OcBackupRoot -Directory | Sort-Object Name | ForEach-Object { Write-Host "  $($_.Name)" }
        }
        Write-Host "Uso: .\sync.ps1 restore <id|latest>"
        return 2
    }
    $dir = $null
    if ($Id -eq 'latest') {
        $dir = Get-ChildItem -LiteralPath $script:OcBackupRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
        if ($dir) { $dir = $dir.FullName }
    } elseif (Test-Path -LiteralPath $Id) {
        $dir = (Resolve-Path -LiteralPath $Id).Path
    } else {
        $candidate = Join-Path $script:OcBackupRoot $Id
        if (Test-Path -LiteralPath $candidate) { $dir = $candidate }
    }
    if (-not $dir -or -not (Test-Path -LiteralPath (Join-Path $dir 'files'))) { Write-Error "Backup no encontrado: $Id"; return 1 }
    $safety = Backup-OcManaged 'pre-restore'
    if ($safety) { Say-Oc "Backup de seguridad: $safety" }
    $filesRoot = (Resolve-Path -LiteralPath (Join-Path $dir 'files')).Path
    $homeFull = (Resolve-Path -LiteralPath $HOME).Path
    $count = 0
    foreach ($file in Get-ChildItem -LiteralPath $filesRoot -Recurse -File) {
        $rel = $file.FullName.Substring($filesRoot.Length).TrimStart('\', '/')
        $dest = Join-Path $homeFull $rel
        $parent = Split-Path $dest -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        Copy-Item -LiteralPath $file.FullName -Destination $dest -Force
        $count++
    }
    Write-OcLog 'WARN' "Backup restaurado: $dir"
    Say-Oc "Backup restaurado ($count archivo(s)): $(Split-Path $dir -Leaf)"
    Write-Host "Nota: en Windows modo copia, ejecuta 'sync.ps1 push' para adoptar lo restaurado al repo."
    return 0
}

function Set-OcIgnore([string]$Pattern) {
    if ([string]::IsNullOrWhiteSpace($Pattern)) { Write-Error "Falta patron. Uso: .\sync.ps1 ignore [-Shared] PATRON"; return 2 }
    if ($Shared) {
        $file = Join-Path $script:OcRepoRoot '.gitignore'
        Say-Oc "Modo compartido: se agrega a .gitignore (se versiona al hacer push)."
    } else {
        $file = Join-Path $script:OcRepoRoot '.git\info\exclude'
        $dir = Split-Path $file -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Say-Oc "Modo local: se agrega a .git\info\exclude (no se comparte)."
    }
    $existing = @()
    if (Test-Path -LiteralPath $file) { $existing = @(Get-Content -LiteralPath $file) }
    if ($existing -contains $Pattern) { Say-Oc "Ya estaba excluido: $Pattern" }
    else { Add-Content -LiteralPath $file -Value $Pattern -Encoding UTF8; Write-OcLog 'INFO' "Patron de exclusion agregado a $file"; Say-Oc "Excluido: $Pattern" }
    return 0
}

try {
    if (-not (Test-Path -LiteralPath (Join-Path $script:OcRepoRoot '.git'))) { throw "No es un repositorio Git: $script:OcRepoRoot" }
    switch ($Action.ToLowerInvariant()) {
        'status' { Show-OcStatus; exit 0 }
        'push' {
            Enter-OcLock
            try { $rc = Publish-OcConfig } finally { Exit-OcLock }
            exit $rc
        }
        'pull' {
            Enter-OcLock
            try { $rc = Pull-OcConfig } finally { Exit-OcLock }
            exit $rc
        }
        'sync' {
            Enter-OcLock
            try {
                $rc = Publish-OcConfig
                if ($rc -eq 0) { Write-OcLog 'INFO' 'Sync completo finalizado correctamente' } else { Write-OcLog 'ERROR' "Sync completo finalizo con codigo $rc" }
            } finally { Exit-OcLock }
            exit $rc
        }
        'backup' {
            Enter-OcLock
            try {
                $b = Backup-OcManaged 'manual'
                if ($b) { Say-Oc "Backup creado en: $b" } else { Say-Oc 'No habia archivos gestionados para respaldar.' }
            } finally { Exit-OcLock }
            exit 0
        }
        'backups' {
            if (Test-Path -LiteralPath $script:OcBackupRoot) {
                Get-ChildItem -LiteralPath $script:OcBackupRoot -Directory | Sort-Object Name | ForEach-Object { $_.Name }
            }
            exit 0
        }
        'restore' {
            Enter-OcLock
            try { $rc = Restore-OcBackup $Arg1 } finally { Exit-OcLock }
            exit $rc
        }
        'ignore' {
            $rc = Set-OcIgnore $Arg1
            exit $rc
        }
        'log' {
            if (Test-Path -LiteralPath $script:OcLogFile) { Get-Content -LiteralPath $script:OcLogFile -Tail $Lines } else { Write-Host "Todavia no hay registro." }
            exit 0
        }
        'doctor' {
            $rc = Show-OcDoctor
            exit $rc
        }
        default { Show-OcUsage; exit 0 }
    }
} catch {
    Write-OcLog 'ERROR' $_.Exception.Message
    Write-Error $_.Exception.Message
    exit 1
}
