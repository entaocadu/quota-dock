[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$collectorScript = Join-Path $PSScriptRoot 'collect-antigravity-cli-quotas.ps1'
$taskScript = Join-Path $PSScriptRoot 'register-antigravity-quota-task.ps1'

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

$workRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('qd-test-' + [Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($workRoot)

try {
    $mockExe = Join-Path $workRoot 'mock-agy.exe'
    $mockSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

public static class MockAgy {
    public static int Main(string[] args) {
        string userProfile = Environment.GetEnvironmentVariable("USERPROFILE") ?? "";
        string home = Environment.GetEnvironmentVariable("HOME") ?? "";
        string geminiHome = Environment.GetEnvironmentVariable("GEMINI_HOME") ?? "";
        string forceFile = Environment.GetEnvironmentVariable("AGY_CLI_FORCE_FILE_TOKEN_STORAGE") ?? "";
        string disableUpdate = Environment.GetEnvironmentVariable("AGY_CLI_DISABLE_AUTO_UPDATE") ?? "";
        string ssh = Environment.GetEnvironmentVariable("SSH_CONNECTION") ?? "";
        string browser = Environment.GetEnvironmentVariable("BROWSER") ?? "";

        if (userProfile != home ||
            geminiHome != Path.Combine(userProfile, ".gemini") ||
            forceFile != "1" ||
            disableUpdate != "true" ||
            ssh != "127.0.0.1 0 127.0.0.1 0" ||
            browser != "false") {
            Console.Error.WriteLine("Invalid isolated environment variables");
            return 2;
        }

        string cliDir = Path.Combine(geminiHome, "antigravity-cli");
        if (!Directory.Exists(cliDir)) {
            Console.Error.WriteLine("Missing antigravity-cli junction");
            return 3;
        }

        // Verify stdin is closed (ReadToEnd must not block).
        string stdinData = Console.In.ReadToEnd();
        if (stdinData == null) stdinData = "";

        string invocationsLog = Path.Combine(cliDir, "invocations.log");
        File.AppendAllText(invocationsLog, string.Join(" ", args) + Environment.NewLine);

        string modePath = Path.Combine(cliDir, "mock-mode.txt");
        string mode = File.Exists(modePath) ? File.ReadAllText(modePath).Trim() : "ok";

        if (mode == "auth_error") {
            Console.Error.WriteLine("Error: unauthenticated session");
            return 1;
        }

        if (mode == "hang") {
            Process child = Process.Start(new ProcessStartInfo {
                FileName = "cmd.exe",
                Arguments = "/c ping -n 30 127.0.0.1 >nul",
                CreateNoWindow = true,
                UseShellExecute = false
            });
            if (child != null) {
                File.WriteAllText(Path.Combine(cliDir, "child-pid.txt"), child.Id.ToString());
            }
            Thread.Sleep(30000);
            return 0;
        }

        if (mode == "custom_single") {
            Console.WriteLine("{\"num_turns\":0,\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[{\"name\":\"Custom Tier\",\"buckets\":[{\"window\":\"24h\",\"remaining_fraction\":0.375,\"reset_time\":\"2026-12-01T10:00:00Z\"}]}]}}}");
            return 0;
        }

        Console.WriteLine("{\"num_turns\":0,\"command\":{\"name\":\"usage\",\"data\":{\"groups\":[{\"name\":\"Gemini Models\",\"buckets\":[{\"window\":\"weekly\",\"remaining_fraction\":0.55,\"reset_time\":\"2026-12-05T04:15:53Z\"},{\"window\":\"5h\",\"remaining_fraction\":0.9,\"reset_time\":\"2026-11-30T08:46:56Z\"}]},{\"name\":\"Claude and GPT models\",\"buckets\":[{\"window\":\"weekly\",\"remaining_fraction\":1,\"reset_time\":\"1970-01-01T00:00:00Z\"},{\"window\":\"5h\",\"remaining_fraction\":0.81,\"reset_time\":\"2026-11-30T13:00:00Z\"}]}]}}}");
        return 0;
    }
}
'@
    Add-Type -TypeDefinition $mockSource -OutputAssembly $mockExe -OutputType ConsoleApplication

    $t3Root = Join-Path $workRoot 't3-userdata'
    $sha = [System.Security.Cryptography.SHA256]::Create()
    function Get-MockProfileDir([string]$id) {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($id)
        $hex = ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join ''
        return (Join-Path $t3Root "providers\antigravity\$hex\antigravity-acp")
    }

    $p1Dir = Get-MockProfileDir 'acc_ok'
    $p2Dir = Get-MockProfileDir 'acc_custom'
    $p3Dir = Get-MockProfileDir 'acc_no_token'
    $p4Dir = Get-MockProfileDir 'acc_missing'

    [void][System.IO.Directory]::CreateDirectory($p1Dir)
    [void][System.IO.Directory]::CreateDirectory($p2Dir)
    [void][System.IO.Directory]::CreateDirectory($p3Dir)

    # Presence-only dummy files + sentinel file to prove junction cleanup never touches target.
    [System.IO.File]::WriteAllText((Join-Path $p1Dir 'antigravity-oauth-token'), 'dummy')
    [System.IO.File]::WriteAllText((Join-Path $p1Dir 'sentinel.txt'), 'keep-me')
    [System.IO.File]::WriteAllText((Join-Path $p1Dir 'mock-mode.txt'), 'ok')

    [System.IO.File]::WriteAllText((Join-Path $p2Dir 'antigravity-oauth-token'), 'dummy')
    [System.IO.File]::WriteAllText((Join-Path $p2Dir 'mock-mode.txt'), 'custom_single')

    # Note: p3Dir intentionally has no antigravity-oauth-token, and p4Dir does not exist.

    $configPath = Join-Path $workRoot 'accounts.json'
    $configContent = @'
{
  "accounts": [
    { "id": "acc_ok", "label": "Profile 1" },
    { "id": "acc_custom", "label": "Profile 2" },
    { "id": "acc_no_token", "label": "Profile 3" },
    { "id": "acc_missing", "label": "Profile 4" }
  ]
}
'@
    [System.IO.File]::WriteAllText($configPath, $configContent, (New-Object System.Text.UTF8Encoding ($false)))

    $outPath = Join-Path $workRoot 'out\antigravity-cli-quotas.json'

    # --- Test 1: Initial collection across ok, custom, auth_required, unavailable ---
    $summary1Raw = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $collectorScript `
        -OutputPath $outPath `
        -ConfigPath $configPath `
        -T3UserDataDir $t3Root `
        -AgyPath $mockExe `
        -PrintTimeoutSeconds 5 `
        -TimeoutSeconds 10
    Assert-True ($LASTEXITCODE -eq 0) "Initial collector run failed with exit code $LASTEXITCODE"

    $bytes = [System.IO.File]::ReadAllBytes($outPath)
    Assert-True ($bytes.Length -ge 3) 'Output JSON is unexpectedly short'
    Assert-True (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Output JSON must not have UTF-8 BOM'

    $jsonText = [System.Text.Encoding]::UTF8.GetString($bytes)
    $doc = $jsonText | ConvertFrom-Json

    $topKeys = @($doc.PSObject.Properties.Name)
    Assert-True ($topKeys.Count -eq 2 -and ($topKeys -contains 'version') -and ($topKeys -contains 'accounts')) 'Top-level JSON keys must strictly be version and accounts'
    Assert-True ($doc.version -eq 1) 'Schema version must be 1'
    Assert-True ($doc.accounts.Count -eq 4) 'Expected 4 accounts in snapshot'

    $a1 = $doc.accounts[0]
    Assert-True ($a1.id -eq 'acc_ok' -and $a1.label -eq 'Profile 1' -and $a1.state -eq 'ok') 'acc_ok state mismatch'
    Assert-True (-not [string]::IsNullOrWhiteSpace($a1.observed_at)) 'acc_ok observed_at must be set'
    Assert-True ($a1.windows.Count -eq 4) 'acc_ok expected 4 windows'
    Assert-True ($a1.windows[0].group -eq 'Gemini Models' -and $a1.windows[0].window -eq 'weekly') 'Exact CLI group/window names must be preserved'

    foreach ($acc in $doc.accounts) {
        $accKeys = @($acc.PSObject.Properties.Name)
        Assert-True ($accKeys.Count -eq 5) "Account $($acc.id) must have strictly 5 keys"
        foreach ($w in @($acc.windows)) {
            $wKeys = @($w.PSObject.Properties.Name)
            Assert-True ($wKeys.Count -eq 4) "Window on $($acc.id) must have strictly 4 keys"
        }
    }

    $a2 = $doc.accounts[1]
    Assert-True ($a2.state -eq 'ok' -and $a2.windows.Count -eq 1 -and $a2.windows[0].group -eq 'Custom Tier' -and $a2.windows[0].window -eq '24h') 'acc_custom failed'

    $a3 = $doc.accounts[2]
    Assert-True ($a3.state -eq 'auth_required' -and $null -eq $a3.observed_at -and $a3.windows.Count -eq 0) 'acc_no_token must be auth_required with null observed_at'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p3Dir 'invocations.log'))) 'agy must not be invoked when token file is missing'

    $a4 = $doc.accounts[3]
    Assert-True ($a4.state -eq 'unavailable' -and $null -eq $a4.observed_at -and $a4.windows.Count -eq 0) 'acc_missing must be unavailable with null observed_at'
    Assert-True (-not (Test-Path -LiteralPath $p4Dir)) 'Missing profile dir must not be created'

    # --- Test 2: Failure preserves prior observed_at & windows, kills hung tree, preserves target sentinel ---
    [System.IO.File]::WriteAllText((Join-Path $p1Dir 'mock-mode.txt'), 'hang')
    [System.IO.File]::WriteAllText((Join-Path $p2Dir 'mock-mode.txt'), 'auth_error')

    $summary2Raw = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $collectorScript `
        -OutputPath $outPath `
        -ConfigPath $configPath `
        -T3UserDataDir $t3Root `
        -AgyPath $mockExe `
        -PrintTimeoutSeconds 2 `
        -TimeoutSeconds 3
    Assert-True ($LASTEXITCODE -eq 0) "Failure-preservation collector run failed with exit code $LASTEXITCODE"

    $doc2 = ([System.IO.File]::ReadAllText($outPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    $b1 = $doc2.accounts[0]
    Assert-True ($b1.state -eq 'unavailable') 'Hung process must produce state=unavailable'
    Assert-True ($b1.observed_at -eq $a1.observed_at) 'Hung process failure must preserve prior observed_at'
    Assert-True ($b1.windows.Count -eq 4 -and $b1.windows[3].remaining_fraction -eq 0.81) 'Hung process failure must preserve prior valid windows'
    Assert-True ((Get-Content -LiteralPath (Join-Path $p1Dir 'sentinel.txt') -Raw).Trim() -eq 'keep-me') 'Junction cleanup must never touch target files'

    $childPidFile = Join-Path $p1Dir 'child-pid.txt'
    if (Test-Path -LiteralPath $childPidFile) {
        $childPid = [int](Get-Content -LiteralPath $childPidFile -Raw).Trim()
        $lingering = Get-Process -Id $childPid -ErrorAction SilentlyContinue
        Assert-True ($null -eq $lingering) "Child process $childPid should have been killed by process tree cleanup"
    }

    $b2 = $doc2.accounts[1]
    Assert-True ($b2.state -eq 'auth_required') 'auth_error must produce state=auth_required'
    Assert-True ($b2.observed_at -eq $a2.observed_at) 'auth_required failure must preserve prior observed_at'
    Assert-True ($b2.windows.Count -eq 1 -and $b2.windows[0].group -eq 'Custom Tier') 'auth_required failure must preserve prior valid windows'

    # --- Test 3: Single-account JSON array preservation in PS 5.1 ---
    $singleOut = Join-Path $workRoot 'out\single.json'
    & $collectorScript `
        -OutputPath $singleOut `
        -AccountsJson '[{"id":"acc_missing","label":"Single"}]' `
        -T3UserDataDir $t3Root `
        -AgyPath $mockExe `
        -Quiet
    Assert-True ($LASTEXITCODE -eq 0) 'Single-account collector run failed'
    $singleRaw = [System.IO.File]::ReadAllText($singleOut, [System.Text.Encoding]::UTF8)
    Assert-True ($singleRaw -match '"accounts"\s*:\s*\[') 'Single account must serialize as JSON array'
    Assert-True ($singleRaw -match '"windows"\s*:\s*\[') 'Empty windows must serialize as JSON array'

    # --- Test 4: Scheduled task XML validation & -WhatIf dry run (without installing or compiling) ---
    $testTaskName = 'QuotaDock-Test-NonExistent-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $testDryRunLauncher = Join-Path $workRoot 'dryrun\quotadock-quota-runner.exe'
    $xmlOutput = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $taskScript `
        -Action PrintXml `
        -TaskName $testTaskName `
        -LauncherPath $testDryRunLauncher `
        -OutputPath $outPath `
        -ConfigPath $configPath) -join "`n"
    Assert-True ($LASTEXITCODE -eq 0) 'Task PrintXml failed'
    Assert-True (-not (Test-Path -LiteralPath $testDryRunLauncher)) 'PrintXml must have no effect on disk (no launcher compilation)'

    [xml]$parsedTask = $xmlOutput
    Assert-True ($null -ne $parsedTask.Task.Triggers.LogonTrigger) 'Task must use LogonTrigger'
    Assert-True ($parsedTask.Task.Triggers.TimeTrigger.Repetition.Interval -eq 'PT5M') 'Task must repeat every five minutes without a new logon'
    Assert-True ($parsedTask.Task.Triggers.TimeTrigger.Repetition.StopAtDurationEnd -eq 'false') 'Task repetition must not stop at duration end'
    Assert-True ($parsedTask.Task.Settings.MultipleInstancesPolicy -eq 'IgnoreNew') 'Task must ignore concurrency (IgnoreNew)'
    Assert-True ($parsedTask.Task.Settings.Hidden -eq 'true') 'Task must be hidden'
    Assert-True ($parsedTask.Task.Principals.Principal.RunLevel -eq 'LeastPrivilege') 'Task must run unprivileged'
    Assert-True ($parsedTask.Task.Principals.Principal.LogonType -eq 'InteractiveToken') 'Task must use InteractiveToken'
    Assert-True ($parsedTask.Task.Actions.Exec.Command -eq $testDryRunLauncher) 'Task action command must invoke the launcher executable'
    Assert-True ($parsedTask.Task.Actions.Exec.Arguments -match '^-encodedArgs\s+[A-Za-z0-9+/=]+$') 'Task action must pass -encodedArgs with Base64 payload'
    Assert-True ($parsedTask.Task.Actions.Exec.Arguments -notmatch '-WindowStyle Hidden') 'Task action arguments must retire -WindowStyle Hidden'

    $argParts = $parsedTask.Task.Actions.Exec.Arguments -split '\s+'
    $decodedTaskArgs = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($argParts[1]))
    Assert-True ($decodedTaskArgs -notmatch '-WindowStyle Hidden') 'Decoded arguments must retire -WindowStyle Hidden'
    Assert-True ($decodedTaskArgs -match '-NoProfile' -and $decodedTaskArgs -match '-ExecutionPolicy Bypass' -and $decodedTaskArgs -match '-File\s+"?' -and $decodedTaskArgs -match '-Quiet') 'Decoded arguments must preserve core collector execution arguments'

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $taskScript `
        -Action Register `
        -TaskName $testTaskName `
        -LauncherPath $testDryRunLauncher `
        -OutputPath $outPath `
        -ConfigPath $configPath `
        -WhatIf | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) 'Task Register -WhatIf failed'
    Assert-True (-not (Test-Path -LiteralPath $testDryRunLauncher)) 'Register -WhatIf must not compile launcher to disk'
    $installed = Get-ScheduledTask -TaskName $testTaskName -ErrorAction SilentlyContinue
    Assert-True ($null -eq $installed) 'Dry-run must not install scheduled task'

    # --- Test 5: GUI Launcher compilation & PE Subsystem verification (IMAGE_SUBSYSTEM_WINDOWS_GUI = 2) ---
    $compiledLauncher = Join-Path $workRoot 'bin\quotadock-quota-runner.exe'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $taskScript `
        -Action CompileLauncher `
        -LauncherPath $compiledLauncher
    Assert-True ($LASTEXITCODE -eq 0) 'CompileLauncher failed'
    Assert-True (Test-Path -LiteralPath $compiledLauncher) 'Compiled launcher executable must exist'

    $peBytes = [System.IO.File]::ReadAllBytes($compiledLauncher)
    $peOffset = [System.BitConverter]::ToInt32($peBytes, 0x3C)
    $subsystem = [System.BitConverter]::ToUInt16($peBytes, $peOffset + 24 + 68)
    Assert-True ($subsystem -eq 2) "Launcher must be compiled with /target:winexe (IMAGE_SUBSYSTEM_WINDOWS_GUI == 2), got subsystem $subsystem"

    # --- Test 6: Fixture executed by GUI helper proving GetConsoleWindow()==0 and ExitCode propagation ---
    $probeScript = Join-Path $workRoot 'probe-console.ps1'
    $probeSource = @'
Add-Type -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();' -Name CTest -Namespace Win32
$hwnd = [Win32.CTest]::GetConsoleWindow().ToInt64()
if ($hwnd -eq 0) {
    exit 42
}
else {
    exit 7
}
'@
    [System.IO.File]::WriteAllText($probeScript, $probeSource, (New-Object System.Text.UTF8Encoding ($false)))

    $probeArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$probeScript`""
    $probeEncoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($probeArgs))

    $psiProbe = New-Object System.Diagnostics.ProcessStartInfo
    $psiProbe.FileName = $compiledLauncher
    $psiProbe.Arguments = "-encodedArgs $probeEncoded"
    $psiProbe.UseShellExecute = $false
    $procProbe = [System.Diagnostics.Process]::Start($psiProbe)
    Assert-True ($null -ne $procProbe) 'Failed to start GUI launcher probe process'
    [void]$procProbe.WaitForExit(10000)
    $probeExitCode = $procProbe.ExitCode
    $procProbe.Dispose()
    Assert-True ($probeExitCode -eq 42) "GUI helper must execute without console (GetConsoleWindow()==0) and propagate exit code 42 (got $probeExitCode)"

    # --- Test 7: Error exit code propagation through GUI helper ---
    $failArgs = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "exit 17"'
    $failEncoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($failArgs))
    $psiFail = New-Object System.Diagnostics.ProcessStartInfo
    $psiFail.FileName = $compiledLauncher
    $psiFail.Arguments = "-encodedArgs $failEncoded"
    $psiFail.UseShellExecute = $false
    $procFail = [System.Diagnostics.Process]::Start($psiFail)
    Assert-True ($null -ne $procFail) 'Failed to start GUI launcher error probe process'
    [void]$procFail.WaitForExit(10000)
    $failExitCode = $procFail.ExitCode
    $procFail.Dispose()
    Assert-True ($failExitCode -eq 17) "GUI helper must propagate error exit code 17 (got $failExitCode)"

    # --- Test 8: Invalid / empty argument handling in GUI helper ---
    $psiEmpty = New-Object System.Diagnostics.ProcessStartInfo
    $psiEmpty.FileName = $compiledLauncher
    $psiEmpty.Arguments = ""
    $psiEmpty.UseShellExecute = $false
    $procEmpty = [System.Diagnostics.Process]::Start($psiEmpty)
    Assert-True ($null -ne $procEmpty) 'Failed to start GUI launcher empty probe process'
    [void]$procEmpty.WaitForExit(5000)
    $emptyExitCode = $procEmpty.ExitCode
    $procEmpty.Dispose()
    Assert-True ($emptyExitCode -eq 1) "GUI helper with empty arguments must exit with code 1 (got $emptyExitCode)"

    Write-Output 'ALL_MOCK_AND_TASK_TESTS_PASSED'
}
finally {
    if ($null -ne $sha) { $sha.Dispose() }
    if ([System.IO.Directory]::Exists($workRoot)) {
        [System.IO.Directory]::Delete($workRoot, $true)
    }
}
