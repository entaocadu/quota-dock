[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Register', 'Unregister', 'PrintXml')]
    [string]$Action = 'Register',
    [string]$TaskName = 'QuotaDock-Antigravity-CLI-Quotas',
    [string]$TaskPath = '\',
    [ValidateRange(1, 1440)]
    [int]$IntervalMinutes = 5,
    [string]$CollectorScriptPath,
    [string]$OutputPath,
    [string]$ConfigPath,
    [string]$AccountsJson,
    [string]$T3UserDataDir,
    [string]$AgyPath,
    [switch]$SkipImmediateRun
)

$ErrorActionPreference = 'Stop'

function Format-PsArgumentValue {
    param([Parameter(Mandatory = $true)][string]$Value)

    # Escape embedded double quotes for CommandLine argument parsing.
    $escaped = $Value.Replace('"', '\"')
    return '"' + $escaped + '"'
}

function Build-CollectorArguments {
    param(
        [string]$ScriptPath,
        [string]$OutPath,
        [string]$CfgPath,
        [string]$AccJson,
        [string]$T3Dir,
        [string]$AgyExe
    )

    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add('-NoProfile')
    $parts.Add('-NonInteractive')
    $parts.Add('-WindowStyle Hidden')
    $parts.Add('-ExecutionPolicy Bypass')
    $parts.Add('-File ' + (Format-PsArgumentValue -Value $ScriptPath))
    $parts.Add('-Quiet')

    if (-not [string]::IsNullOrWhiteSpace($OutPath)) {
        $parts.Add('-OutputPath ' + (Format-PsArgumentValue -Value $OutPath))
    }
    if (-not [string]::IsNullOrWhiteSpace($CfgPath)) {
        $parts.Add('-ConfigPath ' + (Format-PsArgumentValue -Value $CfgPath))
    }
    if (-not [string]::IsNullOrWhiteSpace($AccJson)) {
        $parts.Add('-AccountsJson ' + (Format-PsArgumentValue -Value $AccJson))
    }
    if (-not [string]::IsNullOrWhiteSpace($T3Dir)) {
        $parts.Add('-T3UserDataDir ' + (Format-PsArgumentValue -Value $T3Dir))
    }
    if (-not [string]::IsNullOrWhiteSpace($AgyExe)) {
        $parts.Add('-AgyPath ' + (Format-PsArgumentValue -Value $AgyExe))
    }

    return ($parts.ToArray() -join ' ')
}

function New-CollectorTaskXml {
    param(
        [Parameter(Mandatory = $true)][string]$CurrentUser,
        [Parameter(Mandatory = $true)][int]$EveryMinutes,
        [Parameter(Mandatory = $true)][string]$PsExecutable,
        [Parameter(Mandatory = $true)][string]$TaskArguments
    )

    $logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $CurrentUser
    $periodicTrigger = New-ScheduledTaskTrigger -Once `
        -At (Get-Date).AddMinutes($EveryMinutes) `
        -RepetitionInterval (New-TimeSpan -Minutes $EveryMinutes)
    $periodicTrigger.Repetition.StopAtDurationEnd = $false

    $taskAction = New-ScheduledTaskAction -Execute $PsExecutable -Argument $TaskArguments
    $taskSettings = New-ScheduledTaskSettingsSet `
        -Hidden `
        -MultipleInstances IgnoreNew `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 3)
    $taskPrincipal = New-ScheduledTaskPrincipal `
        -UserId $CurrentUser `
        -LogonType Interactive `
        -RunLevel Limited

    $taskObj = New-ScheduledTask `
        -Action $taskAction `
        -Trigger @($logonTrigger, $periodicTrigger) `
        -Settings $taskSettings `
        -Principal $taskPrincipal `
        -Description 'QuotaDock Antigravity CLI local quota snapshot collector'

    return (Export-ScheduledTask -InputObject $taskObj)
}

if ([string]::IsNullOrWhiteSpace($CollectorScriptPath)) {
    $CollectorScriptPath = Join-Path $PSScriptRoot 'collect-antigravity-cli-quotas.ps1'
}

$resolvedCollector = [System.IO.Path]::GetFullPath($CollectorScriptPath)
if (-not [System.IO.File]::Exists($resolvedCollector)) {
    throw "Collector script not found: $resolvedCollector"
}

$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$psExe = Join-Path $PSHOME 'powershell.exe'

if ($Action -eq 'Unregister') {
    $fullTaskId = "$TaskPath$TaskName"
    if ($PSCmdlet.ShouldProcess($fullTaskId, 'Unregister scheduled task')) {
        $existing = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction SilentlyContinue
        if ($null -ne $existing) {
            Unregister-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Confirm:$false
        }
    }
    return
}

$taskArgs = Build-CollectorArguments `
    -ScriptPath $resolvedCollector `
    -OutPath $OutputPath `
    -CfgPath $ConfigPath `
    -AccJson $AccountsJson `
    -T3Dir $T3UserDataDir `
    -AgyExe $AgyPath

$taskXml = New-CollectorTaskXml `
    -CurrentUser $currentUser `
    -EveryMinutes $IntervalMinutes `
    -PsExecutable $psExe `
    -TaskArguments $taskArgs

if ($Action -eq 'PrintXml') {
    # Validate offline via Task Scheduler COM parser without installing.
    $scheduleService = New-Object -ComObject 'Schedule.Service'
    $taskDef = $scheduleService.NewTask(0)
    $taskDef.XmlText = $taskXml
    $taskXml
    return
}

$targetLabel = "$TaskPath$TaskName"
if ($PSCmdlet.ShouldProcess($targetLabel, 'Register scheduled task')) {
    Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Xml $taskXml -Force | Out-Null

    if (-not $SkipImmediateRun) {
        Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
    }
}
