[CmdletBinding()]
param(
    [switch]$Enable,
    [switch]$Disable,
    [switch]$Status,
    [int]$IntervalMinutes = 0,
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot 'common.ps1')
Initialize-OcEnvironment
if ($DryRun) { $script:OcDryRun = $true }

$taskName = 'OpenCodePersonalConfigSync'
if ($IntervalMinutes -le 0) {
    $IntervalMinutes = 10
    if ($script:OcManifest.sync -and $script:OcManifest.sync.autosyncIntervalMinutes) {
        $IntervalMinutes = [int]$script:OcManifest.sync.autosyncIntervalMinutes
    }
}

if ($Status -or (-not $Enable -and -not $Disable)) {
    Write-Host '== opencode-personal-config :: auto-sync (Windows) =='
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        Write-Host "Auto-sync (Task Scheduler): instalado ($taskName)"
        $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
        if ($info) {
            Write-Host "  ultima ejecucion: $($info.LastRunTime)  resultado: $($info.LastTaskResult)"
            Write-Host "  proxima ejecucion: $($info.NextRunTime)"
        }
    } else {
        Write-Host 'Auto-sync (Task Scheduler): no instalado'
    }
    exit 0
}

if ($Disable) {
    if ($DryRun) { Write-Host "[dry-run] eliminaria la tarea programada $taskName"; exit 0 }
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-OcLog 'INFO' 'Auto-sync Task Scheduler deshabilitado'
        Write-Host "Auto-sync deshabilitado ($taskName)."
    } else {
        Write-Host "La tarea $taskName no existia."
    }
    exit 0
}

if ($Enable) {
    $syncScript = Join-Path $PSScriptRoot 'sync.ps1'
    $psExe = (Get-Process -Id $PID).Path
    $action = New-ScheduledTaskAction -Execute $psExe -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$syncScript`" sync -Quiet"
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    if ($DryRun) {
        Write-Host "[dry-run] registraria tarea programada $taskName cada $IntervalMinutes min: $syncScript sync -Quiet"
        exit 0
    }
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Description 'Sync personal OpenCode configuration with Git' -Force | Out-Null
    } catch {
        Write-Error "No se pudo registrar la tarea programada: $($_.Exception.Message). Proba ejecutar PowerShell como administrador o usar el Programador de tareas manualmente."
        exit 1
    }
    Write-OcLog 'INFO' "Auto-sync Task Scheduler habilitado cada $IntervalMinutes min"
    Write-Host "Auto-sync activado con Task Scheduler ($taskName, cada $IntervalMinutes min)."
    exit 0
}
