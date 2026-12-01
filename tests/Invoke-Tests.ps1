<#
    WhyWeTweakin tests. Run from an elevated Windows PowerShell 5.1 prompt on a
    throwaway machine (CI uses a GitHub-hosted Windows runner):

        powershell -ExecutionPolicy Bypass -File .\tests\Invoke-Tests.ps1

    It applies and then undoes real tweaks, and checks that every value it
    touched ends up exactly as it was before.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$script:Failures = 0

function Assert {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { Write-Host "  ok   $Message" -ForegroundColor Green }
    else { Write-Host "  FAIL $Message" -ForegroundColor Red; $script:Failures++ }
}

# -------------------------------------------------------------------- parse
Write-Host 'Parsing scripts' -ForegroundColor Cyan
$tokens = $null; $errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'wwt.ps1'), [ref]$tokens, [ref]$errors)
Assert ($errors.Count -eq 0) "wwt.ps1 parses ($(@($errors | ForEach-Object { "$($_.Extent.StartLineNumber): $($_.Message)" }) -join '; '))"

$config = Get-Content (Join-Path $root 'config\tweaks.json') -Raw | ConvertFrom-Json
foreach ($t in $config.tweaks) {
    foreach ($field in 'apply', 'undo') {
        if (-not $t.$field) { continue }
        $e = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput("param(`$State)`n" + $t.$field, [ref]$null, [ref]$e)
        if ($e.Count) { Assert $false "$($t.id).$field parses: $($e[0].Message)" }
    }
}
Assert $true 'all tweak scripts parsed'

# -------------------------------------------------------------------- config
Write-Host 'Checking config' -ForegroundColor Cyan
$ids = @($config.tweaks | ForEach-Object { $_.id })
Assert ($ids.Count -eq @($ids | Select-Object -Unique).Count) 'tweak ids are unique'
Assert (@($config.tweaks | Where-Object { @('safe', 'moderate', 'advanced') -notcontains $_.risk }).Count -eq 0) 'every tweak has a valid risk'
Assert (@($config.tweaks | Where-Object { $config.categories -notcontains $_.category }).Count -eq 0) 'every tweak has a known category'
$apps = Get-Content (Join-Path $root 'config\apps.json') -Raw | ConvertFrom-Json
Assert ($apps.apps.Count -gt 20) "apps.json loads ($($apps.apps.Count) apps)"
$bloat = Get-Content (Join-Path $root 'config\debloat.json') -Raw | ConvertFrom-Json
Assert ($bloat.packages.Count -gt 20) "debloat.json loads ($($bloat.packages.Count) packages)"

# -------------------------------------------------------------------- xaml
Write-Host 'Loading the window layout' -ForegroundColor Cyan
$text = Get-Content (Join-Path $root 'wwt.ps1') -Raw
$m = [regex]::Match($text, "(?s)\`$script:WwtXaml = @'\r?\n(.*?)\r?\n'@")
Assert $m.Success 'found the XAML block'
try {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    [xml]$xml = $m.Groups[1].Value
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xml))
    $names = @($xml.SelectNodes('//*[@Name]') | ForEach-Object { $_.GetAttribute('Name') })
    $missing = @($names | Where-Object { -not $w.FindName($_) })
    Assert ($missing.Count -eq 0) "XAML loads and all $($names.Count) named controls exist"
    $used = [regex]::Matches($text, '\$ui\.([A-Za-z]+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
    $unknown = @($used | Where-Object { $names -notcontains $_ -and $_ -ne 'Window' })
    Assert ($unknown.Count -eq 0) "every `$ui.<name> in the script exists in the XAML ($($unknown -join ', '))"
} catch {
    $ex = $_.Exception; $chain = @()
    while ($ex) { $chain += $ex.Message; $ex = $ex.InnerException }
    Assert $false "XAML loads: $($chain -join ' -> ')"
}

# -------------------------------------------------------------------- engine round trip
Write-Host 'Apply and undo round trip' -ForegroundColor Cyan
# Native tools (sc.exe, powercfg) write to stderr on harmless misses; don't turn that into exceptions.
$ErrorActionPreference = 'Continue'
$env:WWT_DATA = Join-Path $env:TEMP ("wwt-test-" + [guid]::NewGuid())
. (Join-Path $root 'wwt.ps1') -EngineOnly

function Get-Snapshot {
    param($Tweak)
    $snap = @{}
    foreach ($r in @($Tweak.registry)) { if ($r) { $snap["reg:$($r.path)|$($r.name)"] = (Get-WwtRegValue -Path $r.path -Name $r.name) } }
    foreach ($s in @($Tweak.services)) { if ($s) { $snap["svc:$($s.name)"] = (Get-WwtServiceSnapshot -Name $s.name) } }
    foreach ($t in @($Tweak.tasks)) { if ($t) { $snap["task:$t"] = (Get-WwtTaskSnapshot -Full $t) } }
    return $snap
}
function Format-Snap { param($S) if ($null -eq $S) { return 'missing' }; if ($S.ContainsKey('Exists')) { if (-not $S.Exists) { return 'absent' }; return "$($S.Type)=$(@($S.Value) -join ',')" }; if ($S.ContainsKey('Start')) { return "start=$($S.Start)" }; return "enabled=$($S.Enabled)" }

# Registry-only tweaks are all safe to run on a CI machine. Service and task
# tweaks are limited to ones that can't cut the runner off the network.
$serviceAllow = 'disable-telemetry', 'services-manual', 'disable-sysmain', 'disable-search-indexing', 'disable-print-spooler',
    'disable-error-reporting', 'disable-xbox-services', 'disable-link-tracking', 'disable-retail-demo', 'disable-ceip-tasks',
    'disable-language-autoinstall', 'disable-media-sharing', 'disable-insider-service'
$candidates = @($config.tweaks | Where-Object {
    -not $_.apply -and -not $_.power -and -not $_.action -and
    ((-not $_.services -and -not $_.tasks) -or ($serviceAllow -contains $_.id))
})
Write-Host "  testing $($candidates.Count) tweaks"

$before = @{}
foreach ($t in $candidates) { $before[$t.id] = Get-Snapshot $t }

foreach ($t in $candidates) { [void](Invoke-WwtTweakApply -Tweak $t) }
$store = Get-WwtStore
foreach ($t in $candidates) {
    Assert ($store.applied.ContainsKey($t.id)) "$($t.id) recorded as applied"
    foreach ($r in @($t.registry)) {
        if (-not $r) { continue }
        # Later tweaks may set the same value differently; only check values no later tweak touches.
        $later = @($candidates | Where-Object { $_.id -ne $t.id } | ForEach-Object { $_.registry } | Where-Object { $_ -and $_.path -eq $r.path -and $_.name -eq $r.name })
        if ($later.Count) { continue }
        Assert (Test-WwtRegMatch $r) "$($t.id): $($r.name) set"
    }
}

[array]::Reverse($candidates)
foreach ($t in $candidates) { [void](Invoke-WwtTweakUndo -Id $t.id -Tweak $t) }

foreach ($t in $candidates) {
    $after = Get-Snapshot $t
    foreach ($k in $before[$t.id].Keys) {
        $b = Format-Snap $before[$t.id][$k]; $a = Format-Snap $after[$k]
        if ($b -ne $a) { Assert $false "$($t.id) restored $k (before $b, after $a)" }
    }
}
$store = Get-WwtStore
Assert ($store.applied.Count -eq 0) 'nothing left marked as applied'
Assert ($store.originals.Count -eq 0) 'no leftover snapshots'

# -------------------------------------------------------------------- shared values
Write-Host 'Two tweaks sharing a value' -ForegroundColor Cyan
$p = 'HKCU:\Software\WhyWeTweakinTest'
Remove-WwtRegValue -Path $p -Name 'Shared'
$a = [pscustomobject]@{ id = 'test-a'; name = 'A'; registry = @([pscustomobject]@{ path = $p; name = 'Shared'; type = 'DWord'; value = 1 }) }
$b = [pscustomobject]@{ id = 'test-b'; name = 'B'; registry = @([pscustomobject]@{ path = $p; name = 'Shared'; type = 'DWord'; value = 2 }) }
[void](Invoke-WwtTweakApply -Tweak $a); [void](Invoke-WwtTweakApply -Tweak $b)
[void](Invoke-WwtTweakUndo -Id 'test-a' -Tweak $a)
Assert ((Get-WwtRegValue -Path $p -Name 'Shared').Value -eq 2) 'undoing one tweak keeps a value the other still uses'
[void](Invoke-WwtTweakUndo -Id 'test-b' -Tweak $b)
Assert (-not (Get-WwtRegValue -Path $p -Name 'Shared').Exists) 'undoing both restores the original (absent) value'

# -------------------------------------------------------------------- big DWORD + binary
Set-WwtRegValue -Path $p -Name 'Big' -Type DWord -Value 4294967295
Assert ((ConvertTo-WwtInt32 (Get-WwtRegValue -Path $p -Name 'Big').Value) -eq -1) '0xFFFFFFFF DWORD round-trips'
Set-WwtRegValue -Path $p -Name 'Bin' -Type Binary -Value @(144, 18, 3, 128)
Assert ((@((Get-WwtRegValue -Path $p -Name 'Bin').Value) -join ',') -eq '144,18,3,128') 'binary value round-trips'

# -------------------------------------------------------------------- scripted tweaks
Write-Host 'Scripted tweaks' -ForegroundColor Cyan
$ctx = $config.tweaks | Where-Object id -eq 'classic-context-menu'
$ctxKey = 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
$had = Test-Path $ctxKey
[void](Invoke-WwtTweakApply -Tweak $ctx)
Assert (Test-Path $ctxKey) 'classic context menu key created'
[void](Invoke-WwtTweakUndo -Id $ctx.id -Tweak $ctx)
Assert ((Test-Path $ctxKey) -eq $had) 'classic context menu key removed again'

$plan = $config.tweaks | Where-Object id -eq 'high-performance-plan'
$oldScheme = Get-WwtActivePowerScheme
if ($oldScheme) {
    [void](Invoke-WwtTweakApply -Tweak $plan)
    $newScheme = Get-WwtActivePowerScheme
    Assert ($newScheme -and $newScheme -ne $oldScheme) "performance plan activated ($newScheme)"
    [void](Invoke-WwtTweakUndo -Id $plan.id -Tweak $plan)
    Assert ((Get-WwtActivePowerScheme) -eq $oldScheme) 'previous power plan restored'
    Assert (-not ((powercfg /list | Out-String) -match [regex]::Escape($newScheme))) 'created plan deleted'

    $usb = $config.tweaks | Where-Object id -eq 'disable-usb-suspend'
    $p0 = $usb.power[0]
    $orig = Get-WwtPowerIndex -Scheme $oldScheme -Subgroup $p0.subgroup -Setting $p0.setting
    if ($orig) {
        [void](Invoke-WwtTweakApply -Tweak $usb)
        $now = Get-WwtPowerIndex -Scheme $oldScheme -Subgroup $p0.subgroup -Setting $p0.setting
        Assert ($now.AC -eq 0 -and $now.DC -eq 0) 'USB selective suspend set to 0'
        [void](Invoke-WwtTweakUndo -Id $usb.id -Tweak $usb)
        $back = Get-WwtPowerIndex -Scheme $oldScheme -Subgroup $p0.subgroup -Setting $p0.setting
        Assert ($back.AC -eq $orig.AC -and $back.DC -eq $orig.DC) "USB selective suspend restored ($($orig.AC)/$($orig.DC))"
    } else { Write-Host '  skip USB suspend: setting not on this machine' }
} else { Write-Host '  skip power plan tests: powercfg has no active scheme' }

# -------------------------------------------------------------------- startup manager
Write-Host 'Startup manager' -ForegroundColor Cyan
$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
Set-WwtRegValue -Path $run -Name 'WwtTestEntry' -Type String -Value 'C:\Windows\System32\notepad.exe'
$item = Get-WwtStartupItems | Where-Object Name -eq 'WwtTestEntry'
Assert ($null -ne $item -and $item.Enabled) 'test startup entry found and enabled'
Set-WwtStartupItem -Item $item -Enabled $false
$item = Get-WwtStartupItems | Where-Object Name -eq 'WwtTestEntry'
Assert (-not $item.Enabled) 'startup entry disabled'
Set-WwtStartupItem -Item $item -Enabled $true
$item = Get-WwtStartupItems | Where-Object Name -eq 'WwtTestEntry'
Assert ($item.Enabled) 'startup entry enabled again'
Remove-WwtRegValue -Path $run -Name 'WwtTestEntry'
Remove-WwtRegValue -Path $item.Approved -Name 'WwtTestEntry'
Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue

# -------------------------------------------------------------------- game boost
Write-Host 'Game Boost' -ForegroundColor Cyan
Assert (Test-WwtKnownGameName 'VALORANT-Win64-Shipping') 'VALORANT is recognised by name'
Assert (Test-WwtKnownGameName 'SomeGame-Win64-Shipping') 'Unreal games are recognised by name'
Assert (-not (Test-WwtKnownGameName 'RiotClientServices')) 'the Riot Client is not a game'
$schemeBefore = Get-WwtActivePowerScheme
$game = Start-Process notepad.exe -PassThru
$burner = Start-Process cmd.exe -ArgumentList '/c for /l %i in (0,0,1) do rem' -WindowStyle Hidden -PassThru
# CI runners start child processes below normal priority; make them look like a normal desktop.
Start-Sleep -Seconds 2
foreach ($p in $game, $burner) { (Get-Process -Id $p.Id).PriorityClass = 'Normal' }
$sync = [hashtable]::Synchronized(@{ BoostRun = $true; BoostStatus = ''; Log = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]' })
$opts = @{ GamePriority = $true; LowerBackground = $true; PowerPlan = $true; Timer = $true; ClearStandby = $true; CustomGames = @('notepad.exe') }
$rs = [runspacefactory]::CreateRunspace(); $rs.Open()
$rs.SessionStateProxy.SetVariable('sync', $sync)
$rs.SessionStateProxy.SetVariable('WwtSync', $sync)
$rs.SessionStateProxy.SetVariable('opts', $opts)
$rs.SessionStateProxy.SetVariable('wwt', (Join-Path $root 'wwt.ps1'))
$bps = [powershell]::Create(); $bps.Runspace = $rs
[void]$bps.AddScript('. $wwt -EngineOnly; Invoke-WwtGameBoostLoop -Sync $sync -Options $opts')
$handle = $bps.BeginInvoke()
Start-Sleep -Seconds 12
Assert ($sync.BoostStatus -like 'Boosting *' -and $sync.BoostDetail) "game detected ($($sync.BoostStatus))"
Assert ([string](Get-Process -Id $game.Id).PriorityClass -eq 'High') 'game raised to High priority'
Assert ([string](Get-Process -Id $burner.Id).PriorityClass -eq 'BelowNormal') 'busy background app lowered'
$tmax = [uint32]0; $tmin = [uint32]0; $tcur = [uint32]0
[void][WwtNative]::NtQueryTimerResolution([ref]$tmax, [ref]$tmin, [ref]$tcur)
Assert ($tcur -le 5000) "timer resolution held ($($tcur / 10000) ms)"
Stop-Process -Id $game.Id -Force
Start-Sleep -Seconds 5
Assert ($sync.BoostStatus -eq 'Waiting for a game') "back to waiting after the game closed ($($sync.BoostStatus))"
Assert ([string](Get-Process -Id $burner.Id).PriorityClass -eq 'Normal') 'background app priority put back'
Assert ((Get-WwtActivePowerScheme) -eq $schemeBefore) 'power plan put back'
$sync.BoostRun = $false
[void]$handle.AsyncWaitHandle.WaitOne(10000)
Assert ($handle.IsCompleted -and $sync.BoostStatus -eq 'Off') 'Game Boost stops cleanly'
foreach ($e in $bps.Streams.Error) { Assert $false "Game Boost error: $e" }
$line = $null; while ($sync.Log.TryDequeue([ref]$line)) { Write-Host "    $line" }
$bps.Dispose(); $rs.Close()
Stop-Process -Id $burner.Id -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "ParentProcessId=$($burner.Id)" -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

# -------------------------------------------------------------------- display settings follow the power plan switch
Write-Host 'Power plan switch keeps screen brightness' -ForegroundColor Cyan
$active = Get-WwtActivePowerScheme
$hp = ([regex]::Match((powercfg /duplicatescheme $active | Out-String), $script:WwtGuidPattern)).Value
$sub = '7516b95f-f776-4464-8c53-06167f40cc99'; $bright = 'aded5e82-b909-4619-9949-f5d71dac0bcb'
if ($hp) {
    Set-WwtPowerIndex $hp $sub $bright 100 100
    $orig = Get-WwtPowerIndex $hp $sub $bright
    $before = Get-WwtPowerIndex $active $sub $bright
    Set-WwtPowerIndex $active $sub $bright 37 41
    $saved = Copy-WwtDisplaySettings -From $active -To $hp
    $now = Get-WwtPowerIndex $hp $sub $bright
    Assert ($now.AC -eq 37 -and $now.DC -eq 41) "brightness copied to the performance plan ($($now.AC)/$($now.DC))"
    Restore-WwtDisplaySettings -Scheme $hp -Saved $saved
    $back = Get-WwtPowerIndex $hp $sub $bright
    Assert ($back.AC -eq $orig.AC -and $back.DC -eq $orig.DC) "performance plan brightness put back ($($back.AC)/$($back.DC))"
    Set-WwtPowerIndex $active $sub $bright $before.AC $before.DC
    powercfg /delete $hp | Out-Null
} else { Write-Host '  (skipped: could not create a test power plan)' }

# -------------------------------------------------------------------- cleaner
Write-Host 'Cleaner' -ForegroundColor Cyan
$cr = Join-Path $env:TEMP ("wwt-clean-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$outside = "$cr-outside"
New-Item -ItemType Directory -Path "$cr\sub\deeper", "$cr\fresh", $outside -Force | Out-Null
'old' | Set-Content "$cr\old.tmp"; 'old' | Set-Content "$cr\sub\deeper\old2.tmp"; 'new' | Set-Content "$cr\fresh\new.tmp"
'keep' | Set-Content "$outside\keep.txt"
foreach ($f in "$cr\old.tmp", "$cr\sub\deeper\old2.tmp") { (Get-Item $f).LastWriteTime = (Get-Date).AddDays(-3) }
cmd /c mklink /J "$cr\link" "$outside" | Out-Null
$target = @{ Id = 'test'; Name = 'test'; Paths = @(@{ Path = $cr; MinAgeHours = 24 }) }
$m = Measure-WwtCleanTarget $target
Assert ($m.Files -eq 2) "scan counts only old files and skips the junction ($($m.Files) files)"
$c = Clear-WwtCleanTarget $target
Assert ($c.Files -eq 2 -and -not (Test-Path "$cr\old.tmp") -and -not (Test-Path "$cr\sub\deeper\old2.tmp")) 'clean deletes the old files'
Assert (-not (Test-Path "$cr\sub")) 'clean removes folders it emptied'
Assert ((Test-Path "$cr\fresh\new.tmp") -and (Test-Path $cr)) 'clean keeps recent files and the folder itself'
Assert (Test-Path "$outside\keep.txt") 'clean never follows a junction out of the folder'
cmd /c rmdir "$cr\link" | Out-Null
Remove-Item $cr, $outside -Recurse -Force -ErrorAction SilentlyContinue
$targets = @(Get-WwtCleanTargets)
Assert ($targets.Count -ge 10 -and @($targets | Where-Object { -not $_.Id -or -not $_.Name -or -not $_.Description }).Count -eq 0) "$($targets.Count) cleaner targets, all described"
$bad = @(foreach ($t in $targets) { foreach ($p in $t.Paths) { if (-not $p.Path -or $p.Path.Length -lt 8 -or $p.Path -match '^[A-Za-z]:\\?$') { $p.Path } } })
Assert ($bad.Count -eq 0) "no cleaner path is empty or a drive root ($($bad -join ', '))"
$sw = [Diagnostics.Stopwatch]::StartNew()
foreach ($t in $targets) { [void](Measure-WwtCleanTarget $t) }
Write-Host "  (full scan took $([int]$sw.Elapsed.TotalSeconds) s)"

# -------------------------------------------------------------------- diagnostics
Write-Host 'Diagnostics' -ForegroundColor Cyan
$sw = [Diagnostics.Stopwatch]::StartNew()
$checks = @(Get-WwtDiagnostics)
Assert ($checks.Count -ge 8) "diagnostics ran $($checks.Count) checks in $([int]$sw.Elapsed.TotalSeconds) s"
Assert (@($checks | Where-Object { @('ok', 'warn', 'bad', 'info') -notcontains $_.State -or -not $_.Detail }).Count -eq 0) 'every check has a state and a detail'
foreach ($c in $checks) { Write-Host ("  [{0}] {1}: {2}" -f $c.State, $c.Name, $c.Detail) }

# -------------------------------------------------------------------- command line
Write-Host 'Command line' -ForegroundColor Cyan
$listOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'wwt.ps1') -List 2>&1 | Out-String
Assert ($listOut -match 'disable-telemetry') '-List prints tweaks'

Write-Host ''
if ($script:Failures) { Write-Host "$script:Failures check(s) failed." -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed.' -ForegroundColor Green
