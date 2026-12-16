# common.ps1 - shared helpers for native Windows (PowerShell 5.1+).
# Copy-mode sync: OpenCode reads ~/.config/opencode; repo files are copied to/from there.
Set-StrictMode -Version Latest

$script:OcWindowsDir = $PSScriptRoot
$script:OcRepoRoot = if ($env:OC_CONFIG_REPO) { $env:OC_CONFIG_REPO } else { Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
$script:OcConfigDir = if ($env:OC_CONFIG_DIR) { $env:OC_CONFIG_DIR } else { Join-Path $HOME '.config\opencode' }
$script:OcStateDir = if ($env:OC_SYNC_STATE_DIR) { $env:OC_SYNC_STATE_DIR } else { Join-Path $HOME '.local\state\opencode-config-sync' }
$script:OcBackupRoot = Join-Path $script:OcStateDir 'backups'
$script:OcLogFile = Join-Path $script:OcStateDir 'sync.log'
$script:OcLockFile = Join-Path $script:OcStateDir 'sync.lock'
$script:OcKeepBackups = if ($env:OC_SYNC_KEEP_BACKUPS) { [int]$env:OC_SYNC_KEEP_BACKUPS } else { 20 }
$script:OcQuiet = $false
$script:OcLockWriter = $null
$script:OcLockStream = $null
$script:OcDryRun = $false
$script:OcManifest = $null
$script:OcScanner = Join-Path $script:OcRepoRoot 'scripts\secret_scan.py'

function Initialize-OcEnvironment {
    $manifestPath = Join-Path $script:OcRepoRoot 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "No se encontro manifest.json en $script:OcRepoRoot" }
    $script:OcManifest = Get-Content -Raw -Encoding UTF8 $manifestPath | ConvertFrom-Json
}

function Ensure-OcStateDir {
    if ($script:OcDryRun) { return }
    New-Item -ItemType Directory -Force -Path $script:OcStateDir | Out-Null
    New-Item -ItemType Directory -Force -Path $script:OcBackupRoot | Out-Null
    if (-not (Test-Path -LiteralPath $script:OcLogFile)) { New-Item -ItemType File -Force -Path $script:OcLogFile | Out-Null }
}

function Write-OcLog([string]$Level, [string]$Message) {
    if ($script:OcDryRun) { return }
    Ensure-OcStateDir
    $line = "{0} [{1}] {2}" -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'), $Level, $Message
    Add-Content -LiteralPath $script:OcLogFile -Value $line -Encoding UTF8
}

function Say-Oc([string]$Message) {
    Write-OcLog 'INFO' $Message
    if (-not $script:OcQuiet) { Write-Host $Message }
}

function Warn-Oc([string]$Message) {
    Write-OcLog 'WARN' $Message
    Write-Warning $Message
}

function Redact-OcText([string]$Text) {
    if ($null -eq $Text) { return '' }
    return [regex]::Replace($Text, '(https?://)[^/@\s]+@', '$1<redacted>@')
}

function Get-OcMappings {
    return @($script:OcManifest.mappings)
}

function Get-OcMappingSourcePath($Mapping) {
    return Join-Path $script:OcRepoRoot ($Mapping.source -replace '/', '\')
}

function Get-OcMappingLivePath($Mapping) {
    return Join-Path $script:OcConfigDir ($Mapping.target -replace '/', '\')
}

function Get-OcManagedLiveTargets {
    $targets = New-Object System.Collections.ArrayList
    foreach ($m in Get-OcMappings) {
        [void]$targets.Add((Get-OcMappingLivePath $m))
    }
    return @($targets)
}

function Test-OcIgnoredName([string]$Name) {
    if ([string]::IsNullOrEmpty($Name)) { return $true }
    $lower = $Name.ToLowerInvariant()
    if (@('.git', 'node_modules', '.cache', '__pycache__', '.ds_store', 'thumbs.db', 'auth.json', 'service.json', 'known_hosts', 'authorized_keys') -contains $lower) { return $true }
    if ($lower -eq '.env') { return $true }
    if ($lower.StartsWith('.env.') -and -not ($lower.EndsWith('.example') -or $lower.EndsWith('.sample') -or $lower.EndsWith('.template'))) { return $true }
    if ($lower.StartsWith('id_rsa') -or $lower.StartsWith('id_ed25519')) { return $true }
    foreach ($suffix in @('.pem', '.key', '.p12', '.pfx', '.kdbx', '.db', '.db-shm', '.db-wal', '.log', '.swp', '.swo', '.tmp', '.bak')) {
        if ($lower.EndsWith($suffix)) { return $true }
    }
    return $false
}

function Get-OcFileHash([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Get-OcTreeFiles([string]$Root) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return $map }
    $rootFull = (Resolve-Path -LiteralPath $Root).Path
    $stack = New-Object System.Collections.Stack
    $stack.Push($rootFull)
    while ($stack.Count -gt 0) {
        $dir = [string]$stack.Pop()
        foreach ($entry in Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue) {
            if ($entry.PSIsContainer) {
                if (-not (Test-OcIgnoredName $entry.Name)) { $stack.Push($entry.FullName) }
            } else {
                if (Test-OcIgnoredName $entry.Name) { continue }
                $rel = $entry.FullName.Substring($rootFull.Length).TrimStart('\', '/') -replace '\\', '/'
                $map[$rel] = $entry.FullName
            }
        }
    }
    return $map
}

function Backup-OcTargets([string]$Label, [string[]]$Targets) {
    if ($script:OcDryRun) { return $null }
    $existing = @()
    foreach ($t in $Targets) {
        if ([string]::IsNullOrEmpty($t)) { continue }
        if (Test-Path -LiteralPath $t) { $existing += $t }
    }
    if ($existing.Count -eq 0) { return $null }
    Ensure-OcStateDir
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss-fff')
    $dir = Join-Path $script:OcBackupRoot ("{0}-{1}" -f $stamp, $Label)
    $n = 1
    while (Test-Path -LiteralPath $dir) { $n++; $dir = Join-Path $script:OcBackupRoot ("{0}-{1}-{2}" -f $stamp, $Label, $n) }
    $filesDir = Join-Path $dir 'files'
    New-Item -ItemType Directory -Force -Path $filesDir | Out-Null
    $entries = @()
    $homeFull = (Resolve-Path -LiteralPath $HOME).Path.TrimEnd('\', '/')
    foreach ($t in $existing) {
        $full = $t
        if (Test-Path -LiteralPath $t) { $full = (Resolve-Path -LiteralPath $t).Path }
        $rel = $null
        if ($full.ToLowerInvariant().StartsWith(($homeFull + '\').ToLowerInvariant())) {
            $rel = $full.Substring($homeFull.Length).TrimStart('\', '/')
        } else {
            $rel = Join-Path 'external' (Split-Path $full -Leaf)
        }
        $dest = Join-Path $filesDir $rel
        $parent = Split-Path $dest -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        if (Test-Path -LiteralPath $full -PathType Container) {
            Copy-Item -LiteralPath $full -Destination $dest -Recurse -Force
            $entries += [pscustomobject]@{ path = ($rel -replace '\\', '/'); type = 'dir' }
        } else {
            Copy-Item -LiteralPath $full -Destination $dest -Force
            $entries += [pscustomobject]@{ path = ($rel -replace '\\', '/'); type = 'file' }
        }
    }
    $meta = [pscustomobject]@{ created = (Get-Date).ToUniversalTime().ToString('o'); home = $HOME; entries = $entries }
    $meta | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $dir 'metadata.json') -Encoding UTF8
    # Prune old backups
    $all = @(Get-ChildItem -LiteralPath $script:OcBackupRoot -Directory | Sort-Object Name)
    if ($all.Count -gt $script:OcKeepBackups) {
        $all[0..($all.Count - $script:OcKeepBackups - 1)] | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Write-OcLog 'INFO' "Backup '$Label' creado en $dir"
    return $dir
}

function Backup-OcManaged([string]$Label) {
    $targets = Get-OcManagedLiveTargets
    return Backup-OcTargets $Label $targets
}

function Get-OcLiveChanges {
    # Compara live vs repo (solo archivos gestionados no ignorados).
    $changes = New-Object System.Collections.ArrayList
    foreach ($m in Get-OcMappings) {
        $repoPath = Get-OcMappingSourcePath $m
        $livePath = Get-OcMappingLivePath $m
        if ($m.kind -eq 'file') {
            $repoExists = Test-Path -LiteralPath $repoPath -PathType Leaf
            $liveExists = Test-Path -LiteralPath $livePath -PathType Leaf
            if ($liveExists -and -not $repoExists) {
                [void]$changes.Add("nuevo local: $($m.target)")
            } elseif ($liveExists -and $repoExists) {
                if ((Get-OcFileHash $livePath) -ne (Get-OcFileHash $repoPath)) {
                    [void]$changes.Add("modificado: $($m.target)")
                }
            } elseif ($repoExists -and -not $liveExists) {
                [void]$changes.Add("falta en live: $($m.target)")
            }
        } elseif ($m.kind -eq 'dir') {
            $repoFiles = Get-OcTreeFiles $repoPath
            $liveFiles = Get-OcTreeFiles $livePath
            foreach ($rel in $liveFiles.Keys) {
                if (-not $repoFiles.ContainsKey($rel)) {
                    [void]$changes.Add("nuevo local: $($m.target)/$rel")
                } elseif ((Get-OcFileHash $liveFiles[$rel]) -ne (Get-OcFileHash $repoFiles[$rel])) {
                    [void]$changes.Add("modificado: $($m.target)/$rel")
                }
            }
            foreach ($rel in $repoFiles.Keys) {
                if (-not $liveFiles.ContainsKey($rel)) {
                    [void]$changes.Add("falta en live: $($m.target)/$rel")
                }
            }
        }
    }
    return @($changes)
}

function Collect-OcLiveToRepo {
    # Adopta archivos locales nuevos/modificados dentro del repo (copy-mode).
    $adopted = 0
    foreach ($m in Get-OcMappings) {
        $repoPath = Get-OcMappingSourcePath $m
        $livePath = Get-OcMappingLivePath $m
        if (-not (Test-Path -LiteralPath $livePath)) { continue }
        if ($m.kind -eq 'file') {
            if (Test-Path -LiteralPath $livePath -PathType Leaf) {
                $repoHash = Get-OcFileHash $repoPath
                $liveHash = Get-OcFileHash $livePath
                if ($null -eq $repoHash -or $repoHash -ne $liveHash) {
                    $parent = Split-Path $repoPath -Parent
                    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
                    Copy-Item -LiteralPath $livePath -Destination $repoPath -Force
                    Write-OcLog 'INFO' "Adoptado archivo local: $($m.source)"
                    Say-Oc "Adoptado cambio local en repo: $($m.source)"
                    $adopted++
                }
            }
        } elseif ($m.kind -eq 'dir') {
            $liveFiles = Get-OcTreeFiles $livePath
            foreach ($rel in $liveFiles.Keys) {
                $dest = Join-Path $repoPath ($rel -replace '/', '\')
                $repoHash = Get-OcFileHash $dest
                $liveHash = Get-OcFileHash $liveFiles[$rel]
                if ($null -eq $repoHash -or $repoHash -ne $liveHash) {
                    $parent = Split-Path $dest -Parent
                    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
                    Copy-Item -LiteralPath $liveFiles[$rel] -Destination $dest -Force
                    Say-Oc "Adoptado cambio local en repo: $($m.source)/$rel"
                    $adopted++
                }
            }
        }
    }
    if ($adopted -gt 0) { Write-OcLog 'INFO' "Adoptados $adopted archivo(s) local(es) en el repo" }
    return $adopted
}

function Test-OcInstallConflicts {
    # Devuelve lista de conflictos (existen en ambos lados con contenido distinto).
    $conflicts = New-Object System.Collections.ArrayList
    foreach ($m in Get-OcMappings) {
        $repoPath = Get-OcMappingSourcePath $m
        $livePath = Get-OcMappingLivePath $m
        if (-not (Test-Path -LiteralPath $livePath)) { continue }
        if ($m.kind -eq 'file') {
            if ((Test-Path -LiteralPath $livePath -PathType Leaf) -and (Test-Path -LiteralPath $repoPath -PathType Leaf)) {
                if ((Get-OcFileHash $livePath) -ne (Get-OcFileHash $repoPath)) { [void]$conflicts.Add($m.target) }
            }
        } elseif ($m.kind -eq 'dir') {
            $repoFiles = Get-OcTreeFiles $repoPath
            $liveFiles = Get-OcTreeFiles $livePath
            foreach ($rel in $liveFiles.Keys) {
                if ($repoFiles.ContainsKey($rel)) {
                    if ((Get-OcFileHash $liveFiles[$rel]) -ne (Get-OcFileHash $repoFiles[$rel])) {
                        [void]$conflicts.Add("$($m.target)/$rel")
                    }
                }
            }
        }
    }
    return @($conflicts)
}

function Copy-OcRepoToLive([string]$BackupLabel, [switch]$Force) {
    # Aplica repo -> live. Ante diferencias locales, solo continua con -Force.
    $plan = New-Object System.Collections.ArrayList
    $conflicts = New-Object System.Collections.ArrayList
    foreach ($m in Get-OcMappings) {
        $repoPath = Get-OcMappingSourcePath $m
        $livePath = Get-OcMappingLivePath $m
        if ($m.kind -eq 'file') {
            if (-not (Test-Path -LiteralPath $repoPath -PathType Leaf)) { continue }
            $liveExists = Test-Path -LiteralPath $livePath -PathType Leaf
            if ($liveExists -and ((Get-OcFileHash $livePath) -eq (Get-OcFileHash $repoPath))) { continue }
            if ($liveExists) { [void]$conflicts.Add($m.target) }
            [void]$plan.Add([pscustomobject]@{ source = $repoPath; target = $livePath; label = $m.target })
        } elseif ($m.kind -eq 'dir') {
            $repoFiles = Get-OcTreeFiles $repoPath
            foreach ($rel in $repoFiles.Keys) {
                $dest = Join-Path $livePath ($rel -replace '/', '\')
                $liveExists = Test-Path -LiteralPath $dest -PathType Leaf
                if ($liveExists -and ((Get-OcFileHash $dest) -eq (Get-OcFileHash $repoFiles[$rel]))) { continue }
                if ($liveExists) { [void]$conflicts.Add("$($m.target)/$rel") }
                [void]$plan.Add([pscustomobject]@{ source = $repoFiles[$rel]; target = $dest; label = "$($m.target)/$rel" })
            }
        }
    }
    if ($conflicts.Count -gt 0 -and -not $Force) {
        throw ("Instalacion detenida: conflictos locales (usar -Force para respaldar y aplicar repo): " + ($conflicts -join ', '))
    }
    if ($plan.Count -eq 0) { return 0 }
    if ($script:OcDryRun) {
        foreach ($p in $plan) { Write-Host ("[dry-run] copiaria {0}" -f $p.label) }
        return $plan.Count
    }
    # Backup de los destinos existentes que se van a reemplazar.
    $backupTargets = @($plan | Where-Object { Test-Path -LiteralPath $_.target } | ForEach-Object { $_.target } | Select-Object -Unique)
    $backupDir = $null
    if ($backupTargets.Count -gt 0) { $backupDir = Backup-OcTargets $BackupLabel $backupTargets }
    if ($backupDir) { Say-Oc "Backup creado: $backupDir" }
    foreach ($p in $plan) {
        $parent = Split-Path $p.target -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        Copy-Item -LiteralPath $p.source -Destination $p.target -Force
        Write-OcLog 'INFO' "Aplicado a live: $($p.label)"
    }
    Say-Oc "Aplicados $($plan.Count) archivo(s) del repo a la configuracion local."
    return $plan.Count
}

function Invoke-OcGit {
    param([Parameter(Mandatory=$true)][string[]]$GitArgs)
    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = & git -C $script:OcRepoRoot @GitArgs 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $oldPref
    $text = Redact-OcText (($out | Out-String).Trim())
    return [pscustomobject]@{ ExitCode = $code; Output = $text }
}

function Test-OcGitRemote {
    $res = Invoke-OcGit -GitArgs @('remote', 'get-url', 'origin')
    return ($res.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($res.Output))
}

function Get-OcRemoteRedacted {
    $res = Invoke-OcGit -GitArgs @('remote', 'get-url', 'origin')
    if ($res.ExitCode -ne 0) { return '(sin origin)' }
    return (Redact-OcText $res.Output.Trim())
}

function Get-OcCurrentBranch {
    $res = Invoke-OcGit -GitArgs @('symbolic-ref', '--short', '-q', 'HEAD')
    if ($res.ExitCode -eq 0 -and $res.Output) { return $res.Output.Trim() }
    $res2 = Invoke-OcGit -GitArgs @('rev-parse', '--short', 'HEAD')
    if ($res2.ExitCode -eq 0) { return $res2.Output.Trim() }
    return 'main'
}

function Test-OcGitInProgress {
    $res = Invoke-OcGit -GitArgs @('rev-parse', '--git-dir')
    if ($res.ExitCode -ne 0) { return $false }
    $gd = $res.Output.Trim()
    if (-not [IO.Path]::IsPathRooted($gd)) { $gd = Join-Path $script:OcRepoRoot $gd }
    foreach ($name in @('rebase-merge', 'rebase-apply', 'MERGE_HEAD', 'CHERRY_PICK_HEAD')) {
        if (Test-Path -LiteralPath (Join-Path $gd $name)) { return $true }
    }
    return $false
}

function Get-OcAheadBehind([string]$Branch) {
    $res = Invoke-OcGit -GitArgs @('rev-list', '--left-right', '--count', "HEAD...origin/$Branch")
    if ($res.ExitCode -ne 0) { return [pscustomobject]@{ Ahead = 0; Behind = 0 } }
    $parts = ($res.Output.Trim() -split '\s+')
    if ($parts.Count -lt 2) { return [pscustomobject]@{ Ahead = 0; Behind = 0 } }
    return [pscustomobject]@{ Ahead = [int]$parts[0]; Behind = [int]$parts[1] }
}

function Test-OcRemoteBranch([string]$Branch) {
    $res = Invoke-OcGit -GitArgs @('show-ref', '--verify', '--quiet', "refs/remotes/origin/$Branch")
    return ($res.ExitCode -eq 0)
}

function Fetch-OcOrigin {
    $res = Invoke-OcGit -GitArgs @('fetch', 'origin', '--prune')
    if ($res.ExitCode -ne 0) {
        if ($res.Output) { Write-Host $res.Output -ForegroundColor DarkYellow }
        Warn-Oc "No se pudo consultar origin. Verifica red y autenticacion (gh auth login / gh auth setup-git o SSH)."
        return $false
    }
    return $true
}

function Find-OcPython {
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($cmd) { return @{ Exe = $cmd.Source; Prefix = @() } }
    $py = Get-Command py -ErrorAction SilentlyContinue
    if ($py) { return @{ Exe = $py.Source; Prefix = @('-3') } }
    return $null
}

function Invoke-OcSecretScan {
    param([switch]$Staged, [switch]$Worktree, [switch]$Tracked)
    if (-not (Test-Path -LiteralPath $script:OcScanner)) { Warn-Oc "Falta $script:OcScanner"; return $false }
    $py = Find-OcPython
    if ($null -eq $py) {
        Warn-Oc "Python 3 es necesario para el escaner de secretos."
        return $false
    }
    $scanArgs = @($py.Prefix) + @($script:OcScanner, '--repo', $script:OcRepoRoot)
    if ($Staged) { $scanArgs += '--staged' }
    if ($Worktree) { $scanArgs += '--worktree-changes' }
    if ($Tracked) { $scanArgs += '--tracked' }
    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & $py.Exe @scanArgs
    $code = $LASTEXITCODE
    $ErrorActionPreference = $oldPref
    return ($code -eq 0)
}

function Install-OcPluginDeps {
    if (-not (Test-Path -LiteralPath (Join-Path $script:OcConfigDir 'package.json') -PathType Leaf)) { return $true }
    $npm = Get-Command npm -ErrorAction SilentlyContinue
    if (-not $npm) { Warn-Oc 'npm no encontrado; no se instalaron dependencias de plugins.'; return $false }
    if ($script:OcDryRun) { Write-Host "[dry-run] ejecutaria npm ci en $script:OcConfigDir"; return $true }
    Push-Location $script:OcConfigDir
    try {
        & npm ci --no-audit --no-fund | Out-Null
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    if ($code -eq 0) { Say-Oc 'Dependencias de plugins instaladas (npm ci).'; return $true }
    Warn-Oc 'npm ci fallo; revisar red/permisos.'
    return $false
}

function Register-OcHooks {
    if ($script:OcDryRun) { return }
    [void](Invoke-OcGit -GitArgs @('config', 'core.hooksPath', '.githooks'))
    Write-OcLog 'INFO' 'Hooks de Git configurados (.githooks)'
}

function Enter-OcLock {
    if ($script:OcDryRun) { return }
    Ensure-OcStateDir
    try {
        $stream = [IO.File]::Open($script:OcLockFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $writer = New-Object IO.StreamWriter($stream)
        $writer.Write($PID)
        $writer.Flush()
        $script:OcLockStream = $stream
        $script:OcLockWriter = $writer
    } catch {
        throw "Ya hay otra sincronizacion/instalacion en curso (lock: $script:OcLockFile)."
    }
}

function Exit-OcLock {
    if ($null -ne $script:OcLockWriter) { try { $script:OcLockWriter.Dispose() } catch {} ; $script:OcLockWriter = $null }
    if ($null -ne $script:OcLockStream) { try { $script:OcLockStream.Dispose() } catch {} ; $script:OcLockStream = $null }
    if (Test-Path -LiteralPath $script:OcLockFile) { Remove-Item -LiteralPath $script:OcLockFile -Force -ErrorAction SilentlyContinue }
}
