[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path $env:APPDATA 'QuotaDock\antigravity-cli-quotas.json'),
    [string]$ConfigPath = (Join-Path $env:APPDATA 'QuotaDock\antigravity-cli-accounts.json'),
    [object[]]$Accounts,
    [string]$AccountsJson,
    [string]$T3UserDataDir,
    [string]$AgyPath,
    [ValidateRange(1, 120)]
    [int]$PrintTimeoutSeconds = 10,
    [ValidateRange(2, 180)]
    [int]$TimeoutSeconds = 20,
    [ValidateRange(1, 16)]
    [int]$MaxConcurrency = 4,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if ($TimeoutSeconds -le $PrintTimeoutSeconds) {
    $TimeoutSeconds = $PrintTimeoutSeconds + 5
}

function Get-Sha256Hex {
    param([Parameter(Mandatory = $true)][string]$Value)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Value)
        $hash = $sha.ComputeHash($bytes)
        $sb = New-Object System.Text.StringBuilder ($hash.Length * 2)
        foreach ($b in $hash) {
            [void]$sb.Append($b.ToString('x2'))
        }
        return $sb.ToString()
    }
    finally {
        $sha.Dispose()
    }
}

function Resolve-AgyExecutable {
    param([string]$ExplicitPath)

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        $candidates.Add($ExplicitPath)
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:AGY_CLI_PATH)) {
        $candidates.Add($env:AGY_CLI_PATH)
    }
    else {
        if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            $candidates.Add((Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'))
        }
        foreach ($cmdName in @('agy.exe', 'agy')) {
            $cmd = Get-Command -Name $cmdName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($cmd -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) {
                $candidates.Add($cmd.Source)
            }
        }
    }

    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and [System.IO.File]::Exists($candidate)) {
            return [System.IO.Path]::GetFullPath($candidate)
        }
    }
    return $null
}

function Resolve-T3UserDataDirectory {
    param([string]$ExplicitDir)

    if (-not [string]::IsNullOrWhiteSpace($ExplicitDir)) {
        return $ExplicitDir
    }
    if (-not [string]::IsNullOrWhiteSpace($env:T3_USER_DATA_DIR)) {
        return $env:T3_USER_DATA_DIR
    }
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        return (Join-Path $env:USERPROFILE '.t3\userdata')
    }
    return $null
}

function ConvertTo-AccountListFromRaw {
    param([object]$Raw)

    $items = if ($null -ne $Raw -and $Raw.PSObject.Properties['accounts']) {
        @($Raw.accounts)
    }
    else {
        @($Raw)
    }

    $result = New-Object System.Collections.Generic.List[object]

    foreach ($item in $items) {
        if ($null -eq $item) { continue }
        $id = $null
        $label = $null

        if ($item -is [System.Collections.IDictionary]) {
            if ($item.Contains('id')) { $id = [string]$item['id'] }
            if ($item.Contains('label')) { $label = [string]$item['label'] }
        }
        else {
            if ($item.PSObject.Properties['id']) { $id = [string]$item.id }
            if ($item.PSObject.Properties['label']) { $label = [string]$item.label }
        }

        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $id = $id.Trim()

        if ([string]::IsNullOrWhiteSpace($label)) {
            $label = $id
        }
        else {
            $label = $label.Trim()
        }

        $result.Add([ordered]@{
            id    = $id
            label = $label
        })
    }

    return ,$result.ToArray()
}

function Resolve-ConfiguredAccounts {
    param(
        [object[]]$ExplicitAccounts,
        [string]$ExplicitAccountsJson,
        [string]$AccountsConfigPath
    )

    if ($ExplicitAccounts -and $ExplicitAccounts.Count -gt 0) {
        $parsed = ConvertTo-AccountListFromRaw -Raw $ExplicitAccounts
        if ($parsed.Count -gt 0) { return ,$parsed }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitAccountsJson)) {
        $raw = $ExplicitAccountsJson | ConvertFrom-Json
        $parsed = ConvertTo-AccountListFromRaw -Raw $raw
        if ($parsed.Count -gt 0) { return ,$parsed }
    }

    if (-not [string]::IsNullOrWhiteSpace($env:QUOTADOCK_ANTIGRAVITY_ACCOUNTS)) {
        $envVal = $env:QUOTADOCK_ANTIGRAVITY_ACCOUNTS.Trim()
        if ([System.IO.File]::Exists($envVal)) {
            $raw = ([System.IO.File]::ReadAllText($envVal, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
        }
        else {
            $raw = $envVal | ConvertFrom-Json
        }
        $parsed = ConvertTo-AccountListFromRaw -Raw $raw
        if ($parsed.Count -gt 0) { return ,$parsed }
    }

    if (-not [string]::IsNullOrWhiteSpace($AccountsConfigPath) -and [System.IO.File]::Exists($AccountsConfigPath)) {
        $raw = ([System.IO.File]::ReadAllText($AccountsConfigPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
        $parsed = ConvertTo-AccountListFromRaw -Raw $raw
        if ($parsed.Count -gt 0) { return ,$parsed }
    }

    return ,@([ordered]@{
        id    = 'antigravity'
        label = 'Antigravity'
    })
}

function Test-IsoTimestamp {
    param([object]$Value)

    if ($null -eq $Value) { return $null }
    $str = [string]$Value
    if ([string]::IsNullOrWhiteSpace($str)) { return $null }
    $str = $str.Trim()
    $dto = [System.DateTimeOffset]::MinValue
    if ([System.DateTimeOffset]::TryParse(
            $str,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeUniversal,
            [ref]$dto)) {
        return $str
    }
    return $null
}

function ConvertTo-SanitizedWindowList {
    param([object[]]$RawWindows)

    $windows = New-Object System.Collections.Generic.List[object]
    foreach ($w in @($RawWindows)) {
        if ($null -eq $w) { continue }

        $group = if ($w -is [System.Collections.IDictionary]) { [string]$w['group'] } elseif ($w.PSObject.Properties['group']) { [string]$w.group } else { $null }
        $window = if ($w -is [System.Collections.IDictionary]) { [string]$w['window'] } elseif ($w.PSObject.Properties['window']) { [string]$w.window } else { $null }
        $rawFraction = if ($w -is [System.Collections.IDictionary]) { $w['remaining_fraction'] } elseif ($w.PSObject.Properties['remaining_fraction']) { $w.remaining_fraction } else { $null }
        $rawReset = if ($w -is [System.Collections.IDictionary]) { $w['reset_at'] } elseif ($w.PSObject.Properties['reset_at']) { $w.reset_at } else { $null }

        if ([string]::IsNullOrWhiteSpace($group) -or [string]::IsNullOrWhiteSpace($window)) { continue }

        $fraction = $null
        if ($null -ne $rawFraction) {
            $parsedNum = 0.0
            if ([double]::TryParse(
                    [string]$rawFraction,
                    [System.Globalization.NumberStyles]::Float,
                    [System.Globalization.CultureInfo]::InvariantCulture,
                    [ref]$parsedNum)) {
                if (-not [double]::IsNaN($parsedNum) -and -not [double]::IsInfinity($parsedNum) -and $parsedNum -ge 0.0 -and $parsedNum -le 1.0) {
                    $fraction = $parsedNum
                }
            }
        }

        $resetAt = Test-IsoTimestamp -Value $rawReset

        $windows.Add([ordered]@{
            group              = $group.Trim()
            window             = $window.Trim()
            remaining_fraction = $fraction
            reset_at           = $resetAt
        })
    }

    return ,$windows.ToArray()
}

function Read-PreviousSnapshots {
    param([string]$Path)

    $map = New-Object System.Collections.Hashtable ([System.StringComparer]::Ordinal)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [System.IO.File]::Exists($Path)) {
        return $map
    }

    try {
        $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($text)) { return $map }
        $doc = $text | ConvertFrom-Json
        if ($null -eq $doc -or $doc.version -ne 1) { return $map }

        foreach ($acc in @($doc.accounts)) {
            if ($null -eq $acc -or -not $acc.PSObject.Properties['id']) { continue }
            $id = [string]$acc.id
            if ([string]::IsNullOrWhiteSpace($id)) { continue }

            $observedAt = if ($acc.PSObject.Properties['observed_at']) { Test-IsoTimestamp -Value $acc.observed_at } else { $null }
            $windows = if ($acc.PSObject.Properties['windows']) { ConvertTo-SanitizedWindowList -RawWindows @($acc.windows) } else { @() }

            $map[$id] = @{
                observed_at = $observedAt
                windows     = $windows
            }
        }
    }
    catch {
        # Corrupted previous file should not block fresh collection.
    }

    return $map
}

function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Process)

    if ($null -eq $Process) { return }
    try {
        if ($Process.HasExited) { return }
    }
    catch {
        return
    }

    try {
        $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
        if ([System.IO.File]::Exists($taskkill)) {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $taskkill
            $psi.Arguments = "/PID $($Process.Id) /T /F"
            $psi.CreateNoWindow = $true
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $killProc = [System.Diagnostics.Process]::Start($psi)
            if ($null -ne $killProc) {
                [void]$killProc.WaitForExit(3000)
                $killProc.Dispose()
            }
        }
    }
    catch {}

    try {
        if (-not $Process.HasExited) {
            $Process.Kill()
        }
    }
    catch {}

    try {
        [void]$Process.WaitForExit(3000)
    }
    catch {}
}

function Remove-JunctionSafely {
    param([string]$JunctionPath)

    if ([string]::IsNullOrWhiteSpace($JunctionPath)) { return }
    $item = Get-Item -LiteralPath $JunctionPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return }
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to remove non-reparse directory as junction: $JunctionPath"
    }

    # Directory.Delete(path, false) removes only the junction reparse point without following its target.
    [System.IO.Directory]::Delete($JunctionPath, $false)

    if ([System.IO.Directory]::Exists($JunctionPath)) {
        throw "Failed to remove junction before temp root cleanup: $JunctionPath"
    }
}

function Remove-TempProfileRootSafely {
    param([string]$TempRoot)

    if ([string]::IsNullOrWhiteSpace($TempRoot)) { return }
    $root = Get-Item -LiteralPath $TempRoot -Force -ErrorAction SilentlyContinue
    if ($null -eq $root) { return }

    $tempParent = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\')
    if ($root.Parent.FullName -ne $tempParent -or $root.Name -notmatch '^qd-agy-[a-f0-9]{32}$' -or
        ($root.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected temporary profile directory: $TempRoot"
    }
    [System.IO.Directory]::Delete($root.FullName, $true)
}

function Test-AuthFailureHint {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    return ($Text -match '(?i)\b(auth_required|unauthenticated|unauthorized|not logged in|login required|sign in|reauth|token expired|invalid_grant|missing credentials)\b')
}

function ConvertTo-AgyUsageResult {
    param(
        [string]$Stdout,
        [string]$Stderr,
        [int]$ExitCode
    )

    if ($ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($Stdout)) {
        $authHint = (Test-AuthFailureHint -Text $Stderr) -or (Test-AuthFailureHint -Text $Stdout)
        return @{
            state   = $(if ($authHint) { 'auth_required' } else { 'unavailable' })
            windows = @()
        }
    }

    $parsed = $null
    try {
        $parsed = $Stdout | ConvertFrom-Json
    }
    catch {
        return @{
            state   = $(if (Test-AuthFailureHint -Text $Stderr) { 'auth_required' } else { 'unavailable' })
            windows = @()
        }
    }

    if ($null -eq $parsed -or
        -not $parsed.PSObject.Properties['command'] -or
        $null -eq $parsed.command -or
        [string]$parsed.command.name -ne 'usage' -or
        -not $parsed.command.PSObject.Properties['data'] -or
        $null -eq $parsed.command.data -or
        -not $parsed.command.data.PSObject.Properties['groups']) {
        $statusText = if ($parsed -and $parsed.PSObject.Properties['status']) { [string]$parsed.status } else { '' }
        $respText = if ($parsed -and $parsed.PSObject.Properties['response']) { [string]$parsed.response } else { '' }
        $authHint = (Test-AuthFailureHint -Text $statusText) -or (Test-AuthFailureHint -Text $respText) -or (Test-AuthFailureHint -Text $Stderr)
        return @{
            state   = $(if ($authHint) { 'auth_required' } else { 'unavailable' })
            windows = @()
        }
    }

    $windows = New-Object System.Collections.Generic.List[object]
    foreach ($group in @($parsed.command.data.groups)) {
        if ($null -eq $group) { continue }
        $groupName = $null
        if ($group.PSObject.Properties['name'] -and -not [string]::IsNullOrWhiteSpace([string]$group.name)) {
            $groupName = [string]$group.name
        }
        elseif ($group.PSObject.Properties['display_name'] -and -not [string]::IsNullOrWhiteSpace([string]$group.display_name)) {
            $groupName = [string]$group.display_name
        }
        elseif ($group.PSObject.Properties['label'] -and -not [string]::IsNullOrWhiteSpace([string]$group.label)) {
            $groupName = [string]$group.label
        }
        if ([string]::IsNullOrWhiteSpace($groupName)) { continue }

        foreach ($bucket in @($group.buckets)) {
            if ($null -eq $bucket) { continue }
            $windowName = $null
            if ($bucket.PSObject.Properties['window'] -and -not [string]::IsNullOrWhiteSpace([string]$bucket.window)) {
                $windowName = [string]$bucket.window
            }
            elseif ($bucket.PSObject.Properties['id'] -and -not [string]::IsNullOrWhiteSpace([string]$bucket.id)) {
                $windowName = [string]$bucket.id
            }
            elseif ($bucket.PSObject.Properties['name'] -and -not [string]::IsNullOrWhiteSpace([string]$bucket.name)) {
                $windowName = [string]$bucket.name
            }
            if ([string]::IsNullOrWhiteSpace($windowName)) { continue }

            $fraction = $null
            if ($bucket.PSObject.Properties['remaining_fraction'] -and $null -ne $bucket.remaining_fraction) {
                $num = 0.0
                if ([double]::TryParse(
                        [string]$bucket.remaining_fraction,
                        [System.Globalization.NumberStyles]::Float,
                        [System.Globalization.CultureInfo]::InvariantCulture,
                        [ref]$num)) {
                    if (-not [double]::IsNaN($num) -and -not [double]::IsInfinity($num) -and $num -ge 0.0 -and $num -le 1.0) {
                        $fraction = $num
                    }
                }
            }

            $resetAt = if ($bucket.PSObject.Properties['reset_time']) {
                Test-IsoTimestamp -Value $bucket.reset_time
            }
            else {
                $null
            }

            $windows.Add([ordered]@{
                group              = $groupName.Trim()
                window             = $windowName.Trim()
                remaining_fraction = $fraction
                reset_at           = $resetAt
            })
        }
    }

    $hasValidQuota = $false
    foreach ($w in $windows) {
        if ($null -ne $w['remaining_fraction']) {
            $hasValidQuota = $true
            break
        }
    }

    if ($windows.Count -eq 0 -or -not $hasValidQuota) {
        return @{
            state   = 'unavailable'
            windows = @()
        }
    }

    return @{
        state   = 'ok'
        windows = $windows.ToArray()
    }
}

function Invoke-AgyUsageBatch {
    param(
        [Parameter(Mandatory = $true)][string]$AgyExecutable,
        [Parameter(Mandatory = $true)][object[]]$DistinctProfiles,
        [Parameter(Mandatory = $true)][int]$PrintTimeoutSecs,
        [Parameter(Mandatory = $true)][int]$ProcessTimeoutSecs,
        [int]$MaxConcurrency = 4
    )

    $results = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -eq $DistinctProfiles -or $DistinctProfiles.Count -eq 0) {
        return $results
    }

    if ($MaxConcurrency -lt 1) {
        $MaxConcurrency = 1
    }

    $pendingQueue = New-Object System.Collections.Generic.Queue[object]

    # Pre-check all profiles synchronously (0ms) without creating temp directories or processes
    foreach ($dp in $DistinctProfiles) {
        $profileDir = [string]$dp.ProfileAcpDir
        $key = [string]$dp.Key

        if (-not [System.IO.Directory]::Exists($profileDir)) {
            $results[$key] = @{ state = 'unavailable'; windows = @() }
            continue
        }

        $tokenPath = Join-Path $profileDir 'antigravity-oauth-token'
        if (-not [System.IO.File]::Exists($tokenPath)) {
            $results[$key] = @{ state = 'auth_required'; windows = @() }
            continue
        }

        $tokenInfo = New-Object System.IO.FileInfo ($tokenPath)
        if ($tokenInfo.Length -le 0) {
            $results[$key] = @{ state = 'auth_required'; windows = @() }
            continue
        }

        $pendingQueue.Enqueue($dp)
    }

    if ($pendingQueue.Count -eq 0) {
        return $results
    }

    $activeWorkers = New-Object System.Collections.Generic.List[object]
    $timeoutMs = $ProcessTimeoutSecs * 1000

    try {
        while ($pendingQueue.Count -gt 0 -or $activeWorkers.Count -gt 0) {
            # Start workers up to MaxConcurrency
            while ($activeWorkers.Count -lt $MaxConcurrency -and $pendingQueue.Count -gt 0) {
                $item = $pendingQueue.Dequeue()
                $itemKey = [string]$item.Key
                $itemDir = [string]$item.ProfileAcpDir

                $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('qd-agy-' + [Guid]::NewGuid().ToString('N'))
                $geminiDir = Join-Path $tempRoot '.gemini'
                $junctionPath = Join-Path $geminiDir 'antigravity-cli'

                $worker = [ordered]@{
                    Key          = $itemKey
                    ProfileDir   = $itemDir
                    TempRoot     = $tempRoot
                    JunctionPath = $junctionPath
                    Process      = $null
                    StdoutTask   = $null
                    StderrTask   = $null
                    Stopwatch    = $null
                }

                try {
                    [void][System.IO.Directory]::CreateDirectory($geminiDir)
                    [void](New-Item -ItemType Junction -Path $junctionPath -Target $itemDir)

                    $psi = New-Object System.Diagnostics.ProcessStartInfo
                    $psi.FileName = $AgyExecutable
                    $psi.Arguments = "--print /usage --output-format json --print-timeout ${PrintTimeoutSecs}s --log-file NUL"
                    $psi.WorkingDirectory = $tempRoot
                    $psi.UseShellExecute = $false
                    $psi.CreateNoWindow = $true
                    $psi.RedirectStandardInput = $true
                    $psi.RedirectStandardOutput = $true
                    $psi.RedirectStandardError = $true
                    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
                    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

                    $psi.EnvironmentVariables['USERPROFILE'] = $tempRoot
                    $psi.EnvironmentVariables['HOME'] = $tempRoot
                    $psi.EnvironmentVariables['GEMINI_HOME'] = $geminiDir
                    $psi.EnvironmentVariables['AGY_CLI_FORCE_FILE_TOKEN_STORAGE'] = '1'
                    $psi.EnvironmentVariables['AGY_CLI_DISABLE_AUTO_UPDATE'] = 'true'
                    $psi.EnvironmentVariables['SSH_CONNECTION'] = '127.0.0.1 0 127.0.0.1 0'
                    $psi.EnvironmentVariables['BROWSER'] = 'false'

                    $proc = [System.Diagnostics.Process]::Start($psi)
                    if ($null -eq $proc) {
                        Remove-JunctionSafely -JunctionPath $junctionPath
                        Remove-TempProfileRootSafely -TempRoot $tempRoot
                        $results[$itemKey] = @{ state = 'unavailable'; windows = @() }
                        continue
                    }

                    try {
                        $proc.StandardInput.Close()
                    }
                    catch {}

                    $worker.Process = $proc
                    $worker.StdoutTask = $proc.StandardOutput.ReadToEndAsync()
                    $worker.StderrTask = $proc.StandardError.ReadToEndAsync()
                    $worker.Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

                    $activeWorkers.Add($worker)
                }
                catch {
                    if ($null -ne $worker.Process) {
                        Stop-ProcessTree -Process $worker.Process
                        try { $worker.Process.Dispose() } catch {}
                    }
                    try { Remove-JunctionSafely -JunctionPath $junctionPath } catch {}
                    try { Remove-TempProfileRootSafely -TempRoot $tempRoot } catch {}
                    $results[$itemKey] = @{ state = 'unavailable'; windows = @() }
                }
            }

            if ($activeWorkers.Count -eq 0) {
                continue
            }

            $stillActive = New-Object System.Collections.Generic.List[object]

            foreach ($w in $activeWorkers) {
                $proc = $w.Process
                $sw = $w.Stopwatch
                $timedOut = ($sw.ElapsedMilliseconds -ge $timeoutMs)
                $hasExited = $false
                try {
                    $hasExited = $proc.HasExited
                }
                catch {
                    $hasExited = $true
                }

                if ($timedOut -and -not $hasExited) {
                    Stop-ProcessTree -Process $proc
                    $results[$w.Key] = @{ state = 'unavailable'; windows = @() }
                    try { $proc.Dispose() } catch {}
                    try { Remove-JunctionSafely -JunctionPath $w.JunctionPath } catch {}
                    try { Remove-TempProfileRootSafely -TempRoot $w.TempRoot } catch {}
                }
                elseif ($hasExited) {
                    $reads = [System.Threading.Tasks.Task[]]@($w.StdoutTask, $w.StderrTask)
                    $readOk = [System.Threading.Tasks.Task]::WaitAll($reads, 3000)
                    if ($readOk) {
                        $stdout = $w.StdoutTask.GetAwaiter().GetResult()
                        $stderr = $w.StderrTask.GetAwaiter().GetResult()
                        $exitCode = $proc.ExitCode
                        $results[$w.Key] = ConvertTo-AgyUsageResult -Stdout $stdout -Stderr $stderr -ExitCode $exitCode
                    }
                    else {
                        $results[$w.Key] = @{ state = 'unavailable'; windows = @() }
                    }

                    try { $proc.Dispose() } catch {}
                    try { Remove-JunctionSafely -JunctionPath $w.JunctionPath } catch {}
                    try { Remove-TempProfileRootSafely -TempRoot $w.TempRoot } catch {}
                }
                else {
                    $stillActive.Add($w)
                }
            }

            $activeWorkers = $stillActive

            if ($activeWorkers.Count -gt 0) {
                [System.Threading.Thread]::Sleep(20)
            }
        }
    }
    finally {
        foreach ($w in $activeWorkers) {
            if ($null -ne $w.Process) {
                try { Stop-ProcessTree -Process $w.Process } catch {}
                try { $w.Process.Dispose() } catch {}
            }
            try { Remove-JunctionSafely -JunctionPath $w.JunctionPath } catch {}
            try { Remove-TempProfileRootSafely -TempRoot $w.TempRoot } catch {}
        }
    }

    return $results
}

function Invoke-AgyUsageForProfile {
    param(
        [Parameter(Mandatory = $true)][string]$AgyExecutable,
        [Parameter(Mandatory = $true)][string]$ProfileAcpDir,
        [Parameter(Mandatory = $true)][int]$PrintTimeoutSecs,
        [Parameter(Mandatory = $true)][int]$ProcessTimeoutSecs
    )

    $batch = Invoke-AgyUsageBatch `
        -AgyExecutable $AgyExecutable `
        -DistinctProfiles @(@{ Key = 'single'; ProfileAcpDir = $ProfileAcpDir }) `
        -PrintTimeoutSecs $PrintTimeoutSecs `
        -ProcessTimeoutSecs $ProcessTimeoutSecs `
        -MaxConcurrency 1

    return $batch['single']
}

function Write-JsonAtomicUtf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [Parameter(Mandatory = $true)][string]$JsonContent
    )

    $fullTarget = [System.IO.Path]::GetFullPath($TargetPath)
    $parentDir = [System.IO.Path]::GetDirectoryName($fullTarget)
    if (-not [string]::IsNullOrWhiteSpace($parentDir)) {
        [void][System.IO.Directory]::CreateDirectory($parentDir)
    }

    $tempFile = Join-Path $parentDir ('.' + [System.IO.Path]::GetFileName($fullTarget) + '.' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $utf8NoBom = New-Object System.Text.UTF8Encoding ($false)

    try {
        [System.IO.File]::WriteAllText($tempFile, $JsonContent, $utf8NoBom)
        if ([System.IO.File]::Exists($fullTarget)) {
            [System.IO.File]::Replace($tempFile, $fullTarget, [NullString]::Value, $true)
        }
        else {
            try {
                [System.IO.File]::Move($tempFile, $fullTarget)
            }
            catch [System.IO.IOException] {
                if ([System.IO.File]::Exists($fullTarget)) {
                    [System.IO.File]::Replace($tempFile, $fullTarget, [NullString]::Value, $true)
                }
                else {
                    throw
                }
            }
        }
    }
    finally {
        if ([System.IO.File]::Exists($tempFile)) {
            [System.IO.File]::Delete($tempFile)
        }
    }
}

$resolvedAgy = Resolve-AgyExecutable -ExplicitPath $AgyPath
$resolvedT3UserData = Resolve-T3UserDataDirectory -ExplicitDir $T3UserDataDir
$configuredAccounts = Resolve-ConfiguredAccounts -ExplicitAccounts $Accounts -ExplicitAccountsJson $AccountsJson -AccountsConfigPath $ConfigPath
$previousById = Read-PreviousSnapshots -Path $OutputPath

$profileMap = [ordered]@{}
foreach ($account in $configuredAccounts) {
    $id = [string]$account['id']
    if (-not [string]::IsNullOrWhiteSpace($resolvedT3UserData)) {
        $hash = Get-Sha256Hex -Value $id
        $profileAcpDir = Join-Path $resolvedT3UserData "providers\antigravity\$hash\antigravity-acp"
        $profileKey = [System.IO.Path]::GetFullPath($profileAcpDir).ToLowerInvariant()
    }
    else {
        $profileAcpDir = $null
        $profileKey = $id.ToLowerInvariant()
    }

    if (-not $profileMap.Contains($profileKey)) {
        $profileMap[$profileKey] = @{
            Key           = $profileKey
            ProfileAcpDir = $profileAcpDir
        }
    }
}

$resultsByProfileKey = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
if ($resolvedAgy -and $resolvedT3UserData) {
    try {
        $resultsByProfileKey = Invoke-AgyUsageBatch `
            -AgyExecutable $resolvedAgy `
            -DistinctProfiles @($profileMap.Values) `
            -PrintTimeoutSecs $PrintTimeoutSeconds `
            -ProcessTimeoutSecs $TimeoutSeconds `
            -MaxConcurrency $MaxConcurrency
    }
    catch {
        # A batch error must not prevent recording fallback/unavailable states.
    }
}

$accountResults = New-Object System.Collections.Generic.List[object]
$okCount = 0
$unavailableCount = 0
$authRequiredCount = 0

foreach ($account in $configuredAccounts) {
    $id = [string]$account['id']
    $label = [string]$account['label']
    $prev = if ($previousById.ContainsKey($id)) { $previousById[$id] } else { $null }

    if (-not [string]::IsNullOrWhiteSpace($resolvedT3UserData)) {
        $hash = Get-Sha256Hex -Value $id
        $profileAcpDir = Join-Path $resolvedT3UserData "providers\antigravity\$hash\antigravity-acp"
        $profileKey = [System.IO.Path]::GetFullPath($profileAcpDir).ToLowerInvariant()
    }
    else {
        $profileKey = $id.ToLowerInvariant()
    }

    $collection = if ($resultsByProfileKey.ContainsKey($profileKey)) {
        $resultsByProfileKey[$profileKey]
    }
    else {
        @{ state = 'unavailable'; windows = @() }
    }

    $state = [string]$collection['state']
    if ($state -eq 'ok') {
        $okCount++
        $observedAt = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        $windows = @($collection['windows'])
    }
    else {
        if ($state -eq 'auth_required') {
            $authRequiredCount++
        }
        else {
            $unavailableCount++
        }
        $observedAt = if ($null -ne $prev) { $prev['observed_at'] } else { $null }
        $windows = if ($null -ne $prev -and $null -ne $prev['windows']) { @($prev['windows']) } else { @() }
    }

    $accountResults.Add([ordered]@{
        id          = $id
        label       = $label
        observed_at = $observedAt
        state       = $state
        windows     = @($windows)
    })
}

$snapshot = [ordered]@{
    version  = 1
    accounts = @($accountResults.ToArray())
}

$jsonText = ConvertTo-Json -InputObject $snapshot -Depth 10
Write-JsonAtomicUtf8NoBom -TargetPath $OutputPath -JsonContent ($jsonText + "`n")

if (-not $Quiet) {
    $summary = [ordered]@{
        total         = $accountResults.Count
        ok            = $okCount
        unavailable   = $unavailableCount
        auth_required = $authRequiredCount
        accounts      = @($accountResults | ForEach-Object {
            [ordered]@{
                id           = $_['id']
                label        = $_['label']
                state        = $_['state']
                window_count = @($_['windows']).Count
            }
        })
    }
    ConvertTo-Json -InputObject $summary -Depth 5 -Compress
}
