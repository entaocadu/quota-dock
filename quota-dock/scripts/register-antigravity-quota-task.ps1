[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Register', 'Unregister', 'PrintXml', 'CompileLauncher')]
    [string]$Action = 'Register',
    [string]$TaskName = 'QuotaDock-Antigravity-CLI-Quotas',
    [string]$TaskPath = '\',
    [ValidateRange(1, 1440)]
    [int]$IntervalMinutes = 5,
    [string]$CollectorScriptPath,
    [string]$LauncherPath,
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

function Build-LauncherArguments {
    param([Parameter(Mandatory = $true)][string]$PsArguments)

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($PsArguments)
    $b64 = [System.Convert]::ToBase64String($bytes)
    return "-encodedArgs $b64"
}

function Get-CscCompilerPath {
    $candidates = @(
        (Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    foreach ($cand in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($cand) -and [System.IO.File]::Exists($cand)) {
            return $cand
        }
    }
    return $null
}

function Get-LauncherSourceCode {
    return @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;

public static class Program {
    public static int Main(string[] args) {
        try {
            string psArgs = null;
            if (args != null && args.Length >= 2 &&
                (string.Equals(args[0], "-encodedArgs", StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(args[0], "/encodedArgs", StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(args[0], "-base64", StringComparison.OrdinalIgnoreCase) ||
                 string.Equals(args[0], "/base64", StringComparison.OrdinalIgnoreCase))) {
                byte[] raw = Convert.FromBase64String(args[1]);
                psArgs = Encoding.UTF8.GetString(raw);
            }
            else if (args != null && args.Length == 1 &&
                     (args[0].StartsWith("-encodedArgs:", StringComparison.OrdinalIgnoreCase) ||
                      args[0].StartsWith("/encodedArgs:", StringComparison.OrdinalIgnoreCase) ||
                      args[0].StartsWith("-base64:", StringComparison.OrdinalIgnoreCase) ||
                      args[0].StartsWith("/base64:", StringComparison.OrdinalIgnoreCase))) {
                int colon = args[0].IndexOf(':');
                byte[] raw = Convert.FromBase64String(args[0].Substring(colon + 1));
                psArgs = Encoding.UTF8.GetString(raw);
            }
            else if (args != null && args.Length > 0) {
                psArgs = string.Join(" ", args);
            }

            if (string.IsNullOrEmpty(psArgs)) {
                return 1;
            }

            string sysDir = Environment.GetFolderPath(Environment.SpecialFolder.System);
            string psPath = Path.Combine(sysDir, @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(psPath)) {
                psPath = "powershell.exe";
            }

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = psPath;
            psi.Arguments = psArgs;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;

            using (Process process = Process.Start(psi)) {
                if (process == null) {
                    return 1;
                }
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch {
            return 1;
        }
    }
}
'@
}

function Compile-LauncherExecutable {
    param(
        [Parameter(Mandatory = $true)][string]$OutputExecutablePath
    )

    $parentDir = [System.IO.Path]::GetDirectoryName($OutputExecutablePath)
    if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not [System.IO.Directory]::Exists($parentDir)) {
        [void][System.IO.Directory]::CreateDirectory($parentDir)
    }

    $source = Get-LauncherSourceCode
    $csc = Get-CscCompilerPath

    if (-not [string]::IsNullOrWhiteSpace($csc)) {
        $tempCs = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), ('qd-launcher-' + [Guid]::NewGuid().ToString('N') + '.cs'))
        try {
            [System.IO.File]::WriteAllText($tempCs, $source, [System.Text.Encoding]::UTF8)

            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $csc
            $psi.Arguments = "/nologo /target:winexe /optimize+ /out:`"$OutputExecutablePath`" `"$tempCs`""
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true

            $proc = [System.Diagnostics.Process]::Start($psi)
            if ($null -eq $proc) {
                throw "Failed to start C# compiler: $csc"
            }
            $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
            $stderrTask = $proc.StandardError.ReadToEndAsync()
            $proc.WaitForExit()
            $outStr = $stdoutTask.GetAwaiter().GetResult()
            $errStr = $stderrTask.GetAwaiter().GetResult()
            $exitCode = $proc.ExitCode
            $proc.Dispose()

            if ($exitCode -ne 0 -or -not [System.IO.File]::Exists($OutputExecutablePath)) {
                throw "C# compiler failed with exit code $exitCode`n$outStr`n$errStr"
            }
            return
        }
        finally {
            if ([System.IO.File]::Exists($tempCs)) {
                try { [System.IO.File]::Delete($tempCs) } catch {}
            }
        }
    }

    # Fallback to Add-Type in Windows PowerShell 5.1
    Add-Type -TypeDefinition $source -OutputAssembly $OutputExecutablePath -OutputType WindowsApplication
    if (-not [System.IO.File]::Exists($OutputExecutablePath)) {
        throw "Failed to compile launcher assembly at $OutputExecutablePath"
    }
}

function New-CollectorTaskXml {
    param(
        [Parameter(Mandatory = $true)][string]$CurrentUser,
        [Parameter(Mandatory = $true)][int]$EveryMinutes,
        [Parameter(Mandatory = $true)][string]$LauncherExecutable,
        [Parameter(Mandatory = $true)][string]$TaskArguments
    )

    $logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $CurrentUser
    $periodicTrigger = New-ScheduledTaskTrigger -Once `
        -At (Get-Date).AddMinutes($EveryMinutes) `
        -RepetitionInterval (New-TimeSpan -Minutes $EveryMinutes)
    $periodicTrigger.Repetition.StopAtDurationEnd = $false

    $taskAction = New-ScheduledTaskAction -Execute $LauncherExecutable -Argument $TaskArguments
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

$collectorDir = [System.IO.Path]::GetDirectoryName($resolvedCollector)
if ([string]::IsNullOrWhiteSpace($LauncherPath)) {
    $LauncherPath = Join-Path $collectorDir 'quotadock-quota-runner.exe'
}
$resolvedLauncher = [System.IO.Path]::GetFullPath($LauncherPath)

$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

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

if ($Action -eq 'CompileLauncher') {
    $targetLabel = $resolvedLauncher
    if ($PSCmdlet.ShouldProcess($targetLabel, 'Compile QuotaDock launcher executable')) {
        Compile-LauncherExecutable -OutputExecutablePath $resolvedLauncher
    }
    return
}

$collectorPsArgs = Build-CollectorArguments `
    -ScriptPath $resolvedCollector `
    -OutPath $OutputPath `
    -CfgPath $ConfigPath `
    -AccJson $AccountsJson `
    -T3Dir $T3UserDataDir `
    -AgyExe $AgyPath

$taskArgs = Build-LauncherArguments -PsArguments $collectorPsArgs

$taskXml = New-CollectorTaskXml `
    -CurrentUser $currentUser `
    -EveryMinutes $IntervalMinutes `
    -LauncherExecutable $resolvedLauncher `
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
    Compile-LauncherExecutable -OutputExecutablePath $resolvedLauncher
    Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Xml $taskXml -Force | Out-Null

    if (-not $SkipImmediateRun) {
        Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
    }
}
