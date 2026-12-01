<#
.SYNOPSIS
    WhyWeTweakin (WWT): a lightweight Windows tweaks utility.

.DESCRIPTION
    Debloat Windows, apply performance and privacy tweaks (each with an undo),
    install apps with winget, and manage startup apps.

    Install it with the command in README.md, or run a local copy from an elevated PowerShell window:
        .\wwt.ps1

.PARAMETER List
    Print every tweak (id, risk, category, name) and exit.

.PARAMETER Apply
    Comma-separated tweak ids to apply without opening the window.

.PARAMETER Undo
    Comma-separated tweak ids to undo without opening the window.

.PARAMETER UndoAll
    Undo every tweak WhyWeTweakin has applied on this PC.

.PARAMETER Preset
    'recommended' applies the recommended set of safe tweaks.

.PARAMETER RestorePoint
    Create a System Restore point before applying.

.PARAMETER ConfigPath
    Folder that holds tweaks.json, debloat.json and apps.json (defaults to .\config,
    or the copy on GitHub when the script was piped into iex).

.PARAMETER GameBoost
    Run Game Boost in this console without the window. Ctrl+C stops it and puts everything back.

.PARAMETER Minimized
    Open the window minimized (used when WhyWeTweakin opens at sign-in).

.PARAMETER EngineOnly
    Load the functions and stop. Used by the tests: . .\wwt.ps1 -EngineOnly
#>
[CmdletBinding()]
param(
    [switch]$List,
    [string[]]$Apply,
    [string[]]$Undo,
    [switch]$UndoAll,
    [ValidateSet('recommended')]
    [string]$Preset,
    [switch]$RestorePoint,
    [string]$ConfigPath,
    [switch]$GameBoost,
    [switch]$Minimized,
    [switch]$EngineOnly
)

$script:WwtVersion = '0.7.0'
# Release builds (tools/build.py) replace the next line with the config files, so the script works offline.
$script:WwtEmbeddedConfig = $null
$script:WwtRawBase = 'https://raw.githubusercontent.com/tacobellerontop-sudo/whywetweakin/main'

# =============================================================================
# Engine. Kept in one script block so background runspaces can load it too.
# =============================================================================
$script:WwtEngine = {

    function Get-WwtDataDir {
        $dir = $env:WWT_DATA
        if (-not $dir) { $dir = Join-Path $env:LOCALAPPDATA 'WhyWeTweakin' }
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        return $dir
    }

    function Write-WwtLog {
        param([string]$Message, [string]$Level = 'INFO')
        $time = Get-Date -Format 'HH:mm:ss'
        if ($Level -eq 'INFO') { $line = "[$time] $Message" } else { $line = "[$time] ${Level}: $Message" }
        try { Add-Content -LiteralPath (Join-Path (Get-WwtDataDir) 'wwt.log') -Value $line -ErrorAction SilentlyContinue } catch { }
        if ($global:WwtSync -and $global:WwtSync.Log) {
            $global:WwtSync.Log.Enqueue($line)
        } else {
            $color = 'Gray'
            if ($Level -eq 'WARN') { $color = 'Yellow' } elseif ($Level -eq 'ERROR') { $color = 'Red' } elseif ($Level -eq 'OK') { $color = 'Green' }
            Write-Host $line -ForegroundColor $color
        }
    }

    function ConvertTo-WwtHashtable {
        param($InputObject)
        if ($null -eq $InputObject) { return $null }
        if ($InputObject -is [string]) { return $InputObject }
        if ($InputObject -is [System.Collections.IDictionary]) {
            $h = @{}
            foreach ($k in @($InputObject.Keys)) { $h[[string]$k] = ConvertTo-WwtHashtable $InputObject[$k] }
            return $h
        }
        if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
            $h = @{}
            foreach ($p in $InputObject.PSObject.Properties) { $h[$p.Name] = ConvertTo-WwtHashtable $p.Value }
            return $h
        }
        if ($InputObject -is [System.Collections.IEnumerable]) {
            $list = New-Object System.Collections.ArrayList
            foreach ($i in $InputObject) { [void]$list.Add((ConvertTo-WwtHashtable $i)) }
            return , $list.ToArray()
        }
        return $InputObject
    }

    # ---------------------------------------------------------------- registry
    function ConvertTo-WwtInt32 {
        param($Value)
        $v = [int64]$Value
        if ($v -gt [int32]::MaxValue) { $v = $v - 4294967296 }
        return [int32]$v
    }

    function Open-WwtRegKey {
        param([string]$Path, [switch]$Create, [switch]$Writable)
        if ($Path -notmatch '^(HKLM|HKCU|HKU|HKCR):\\(.+)$') { throw "Unsupported registry path: $Path" }
        $hive = switch ($Matches[1]) {
            'HKLM' { [Microsoft.Win32.RegistryHive]::LocalMachine }
            'HKCU' { [Microsoft.Win32.RegistryHive]::CurrentUser }
            'HKU'  { [Microsoft.Win32.RegistryHive]::Users }
            'HKCR' { [Microsoft.Win32.RegistryHive]::ClassesRoot }
        }
        $sub = $Matches[2].TrimEnd('\')
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, [Microsoft.Win32.RegistryView]::Registry64)
        if ($Create) { return $base.CreateSubKey($sub) }
        return $base.OpenSubKey($sub, [bool]$Writable)
    }

    function Get-WwtRegValue {
        param([string]$Path, [string]$Name)
        $key = Open-WwtRegKey -Path $Path
        if ($null -eq $key) { return @{ Exists = $false } }
        try {
            if (@($key.GetValueNames()) -notcontains $Name) { return @{ Exists = $false } }
            $kind = $key.GetValueKind($Name)
            $value = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($value -is [byte[]]) { $value = [int[]]$value }
            return @{ Exists = $true; Type = [string]$kind; Value = $value }
        } finally { $key.Close() }
    }

    function Set-WwtRegValue {
        param([string]$Path, [string]$Name, [string]$Type, $Value)
        $key = Open-WwtRegKey -Path $Path -Create
        if ($null -eq $key) { throw "Cannot open or create $Path" }
        try {
            $kind = [Microsoft.Win32.RegistryValueKind]$Type
            if ($Type -eq 'DWord') { $data = ConvertTo-WwtInt32 $Value }
            elseif ($Type -eq 'QWord') { $data = [int64]$Value }
            elseif ($Type -eq 'Binary') { $data = [byte[]]@(@($Value) | ForEach-Object { [byte]$_ }) }
            elseif ($Type -eq 'MultiString') { $data = [string[]]@($Value) }
            else { $data = [string]$Value }
            $key.SetValue($Name, $data, $kind)
        } finally { $key.Close() }
    }

    function Remove-WwtRegValue {
        param([string]$Path, [string]$Name)
        $key = Open-WwtRegKey -Path $Path -Writable
        if ($null -eq $key) { return }
        try { $key.DeleteValue($Name, $false) } finally { $key.Close() }
    }

    function Test-WwtRegMatch {
        param($Entry)
        $cur = Get-WwtRegValue -Path $Entry.path -Name $Entry.name
        if ($Entry.delete) { return (-not $cur.Exists) }
        if (-not $cur.Exists) { return $false }
        if ($Entry.type -eq 'Binary') { return ((@($cur.Value) -join ',') -eq (@($Entry.value) -join ',')) }
        if ($Entry.type -eq 'DWord') { return ((ConvertTo-WwtInt32 $cur.Value) -eq (ConvertTo-WwtInt32 $Entry.value)) }
        return ([string]$cur.Value -eq [string]$Entry.value)
    }

    # ---------------------------------------------------------------- services
    $script:WwtStartNames = @{ Automatic = 'auto'; AutomaticDelayed = 'delayed-auto'; Manual = 'demand'; Disabled = 'disabled' }
    $script:WwtStartValues = @{ Automatic = 2; AutomaticDelayed = 2; Manual = 3; Disabled = 4 }

    function Get-WwtServiceSnapshot {
        param([string]$Name)
        $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
        $start = Get-WwtRegValue -Path $path -Name 'Start'
        if (-not $start.Exists) { return $null }
        $delayed = Get-WwtRegValue -Path $path -Name 'DelayedAutostart'
        $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
        $d = $null
        if ($delayed.Exists) { $d = [int]$delayed.Value }
        return @{ Start = [int]$start.Value; Delayed = $d; Running = [bool]($svc -and $svc.Status -eq 'Running') }
    }

    function Set-WwtServiceStart {
        param([string]$Name, [string]$Startup, [switch]$NoStop)
        $null = & sc.exe config "$Name" start= $script:WwtStartNames[$Startup] 2>&1
        if ($LASTEXITCODE -ne 0) {
            # Per-user service templates and some protected services refuse sc.exe; the registry still works after a reboot.
            $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
            Set-WwtRegValue -Path $path -Name 'Start' -Type DWord -Value $script:WwtStartValues[$Startup]
            if ($Startup -eq 'AutomaticDelayed') { Set-WwtRegValue -Path $path -Name 'DelayedAutostart' -Type DWord -Value 1 }
            elseif ($Startup -eq 'Automatic') { Set-WwtRegValue -Path $path -Name 'DelayedAutostart' -Type DWord -Value 0 }
        }
        if ($Startup -eq 'Disabled' -and -not $NoStop) {
            Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
        }
    }

    function Restore-WwtService {
        param([string]$Name, $Snapshot)
        $startup = $null
        switch ([int]$Snapshot.Start) {
            2 { if ($Snapshot.Delayed -eq 1) { $startup = 'AutomaticDelayed' } else { $startup = 'Automatic' } }
            3 { $startup = 'Manual' }
            4 { $startup = 'Disabled' }
        }
        if ($startup) { Set-WwtServiceStart -Name $Name -Startup $startup -NoStop }
        else { Set-WwtRegValue -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -Name 'Start' -Type DWord -Value ([int]$Snapshot.Start) }
        if ($Snapshot.Running) { Start-Service -Name $Name -ErrorAction SilentlyContinue -WarningAction SilentlyContinue }
    }

    # ---------------------------------------------------------------- scheduled tasks
    function Split-WwtTaskPath {
        param([string]$Full)
        $i = $Full.LastIndexOf('\')
        return @{ Path = $Full.Substring(0, $i + 1); Name = $Full.Substring($i + 1) }
    }

    function Get-WwtTaskSnapshot {
        param([string]$Full)
        $p = Split-WwtTaskPath $Full
        $task = Get-ScheduledTask -TaskPath $p.Path -TaskName $p.Name -ErrorAction SilentlyContinue
        if (-not $task) { return $null }
        return @{ Enabled = ([string]$task.State -ne 'Disabled') }
    }

    function Set-WwtTaskEnabled {
        param([string]$Full, [bool]$Enabled)
        $p = Split-WwtTaskPath $Full
        if ($Enabled) { Enable-ScheduledTask -TaskPath $p.Path -TaskName $p.Name -ErrorAction Stop | Out-Null }
        else { Disable-ScheduledTask -TaskPath $p.Path -TaskName $p.Name -ErrorAction Stop | Out-Null }
    }

    # ---------------------------------------------------------------- power settings
    $script:WwtGuidPattern = '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}'

    function Get-WwtActivePowerScheme {
        $out = powercfg /getactivescheme | Out-String
        return ([regex]::Match($out, $script:WwtGuidPattern)).Value
    }

    function Get-WwtPowerIndex {
        param([string]$Scheme, [string]$Subgroup, [string]$Setting)
        # The AC and DC indexes are always the last two hex values, whatever the display language.
        foreach ($flag in '/qh', '/q') {
            $out = powercfg $flag $Scheme $Subgroup $Setting 2>$null | Out-String
            $m = [regex]::Matches($out, '0x[0-9a-fA-F]{8}')
            if ($m.Count -ge 2) {
                return @{ AC = [Convert]::ToInt64($m[$m.Count - 2].Value, 16); DC = [Convert]::ToInt64($m[$m.Count - 1].Value, 16) }
            }
        }
        return $null
    }

    function Set-WwtPowerIndex {
        param([string]$Scheme, [string]$Subgroup, [string]$Setting, $AC, $DC)
        if ($null -ne $AC) { powercfg /setacvalueindex $Scheme $Subgroup $Setting ([int64]$AC) | Out-Null }
        if ($null -ne $DC) { powercfg /setdcvalueindex $Scheme $Subgroup $Setting ([int64]$DC) | Out-Null }
        if ($Scheme -eq (Get-WwtActivePowerScheme)) { powercfg /setactive $Scheme | Out-Null }
    }

    # Each power plan keeps its own screen brightness, dimming and screen-off settings, so switching plans can
    # suddenly change a laptop's built-in screen. Copy the current plan's display settings onto the target
    # plan first. Returns the target's old values so they can be put back.
    $script:WwtDisplaySettings = @(
        'aded5e82-b909-4619-9949-f5d71dac0bcb',  # display brightness
        'f1fbfde2-a960-4165-9f88-50667911ce96',  # dimmed display brightness
        'fbd9aa66-9553-4097-ba44-ed6e9d65eab8',  # adaptive brightness
        '17aaa29b-8b43-4b94-aafe-35f64daaf1ee',  # dim display after
        '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e'   # turn off display after
    )
    function Copy-WwtDisplaySettings {
        param([string]$From, [string]$To)
        $saved = @()
        if (-not $From -or -not $To -or $From -eq $To) { return $saved }
        $sub = '7516b95f-f776-4464-8c53-06167f40cc99'
        foreach ($set in $script:WwtDisplaySettings) {
            $src = Get-WwtPowerIndex $From $sub $set
            $dst = Get-WwtPowerIndex $To $sub $set
            if (-not $src -or -not $dst) { continue }
            if ($src.AC -eq $dst.AC -and $src.DC -eq $dst.DC) { continue }
            $saved += @{ Setting = $set; AC = $dst.AC; DC = $dst.DC }
            Set-WwtPowerIndex $To $sub $set $src.AC $src.DC
        }
        return $saved
    }
    function Restore-WwtDisplaySettings {
        param([string]$Scheme, $Saved)
        foreach ($v in @($Saved)) { if ($v) { Set-WwtPowerIndex $Scheme '7516b95f-f776-4464-8c53-06167f40cc99' $v.Setting $v.AC $v.DC } }
    }

    # ---------------------------------------------------------------- state store
    function Get-WwtStore {
        $file = Join-Path (Get-WwtDataDir) 'state.json'
        $store = $null
        if (Test-Path -LiteralPath $file) {
            try { $store = ConvertTo-WwtHashtable ([IO.File]::ReadAllText($file) | ConvertFrom-Json) } catch {
                Write-WwtLog "Could not read $file ($($_.Exception.Message)). Starting a new one." 'WARN'
                Copy-Item -LiteralPath $file -Destination "$file.broken" -Force -ErrorAction SilentlyContinue
            }
        }
        if (-not $store) { $store = @{} }
        if (-not $store.originals) { $store.originals = @{} }
        if (-not $store.applied) { $store.applied = @{} }
        return $store
    }

    function Save-WwtStore {
        param($Store)
        $file = Join-Path (Get-WwtDataDir) 'state.json'
        $json = $Store | ConvertTo-Json -Depth 12
        [IO.File]::WriteAllText($file, $json)
    }

    function Restore-WwtKey {
        param([string]$Key, $Snapshot)
        if ($Key.StartsWith('reg:')) {
            $rest = $Key.Substring(4); $i = $rest.IndexOf('|')
            $path = $rest.Substring(0, $i); $name = $rest.Substring($i + 1)
            if ($Snapshot.Exists) {
                if (@('Unknown', 'None') -contains $Snapshot.Type) { Write-WwtLog "  Can't restore $path\$name (type $($Snapshot.Type))." 'WARN'; return }
                Set-WwtRegValue -Path $path -Name $name -Type $Snapshot.Type -Value $Snapshot.Value
            } else {
                Remove-WwtRegValue -Path $path -Name $name
            }
        } elseif ($Key.StartsWith('svc:')) {
            Restore-WwtService -Name $Key.Substring(4) -Snapshot $Snapshot
        } elseif ($Key.StartsWith('task:')) {
            Set-WwtTaskEnabled -Full $Key.Substring(5) -Enabled ([bool]$Snapshot.Enabled)
        } elseif ($Key.StartsWith('power:')) {
            $parts = $Key.Substring(6).Split('|')
            Set-WwtPowerIndex -Scheme $parts[0] -Subgroup $parts[1] -Setting $parts[2] -AC $Snapshot.AC -DC $Snapshot.DC
        }
    }

    # ---------------------------------------------------------------- tweaks
    function Invoke-WwtScript {
        param([string]$Code, [hashtable]$State)
        $sb = [scriptblock]::Create("param(`$State)`n$Code")
        & $sb $State
    }

    function Invoke-WwtTweakApply {
        param($Tweak)
        $store = Get-WwtStore
        $id = $Tweak.id
        $already = $store.applied.ContainsKey($id)
        $keys = New-Object System.Collections.ArrayList
        if ($already) { foreach ($k in @($store.applied[$id].changed)) { if ($k) { [void]$keys.Add($k) } } }
        $ok = $true
        Write-WwtLog "Applying: $($Tweak.name)"

        foreach ($r in @($Tweak.registry)) {
            if (-not $r) { continue }
            $key = "reg:$($r.path)|$($r.name)"
            try {
                if (-not $store.originals.ContainsKey($key)) { $store.originals[$key] = Get-WwtRegValue -Path $r.path -Name $r.name }
                if ($r.delete) { Remove-WwtRegValue -Path $r.path -Name $r.name }
                else { Set-WwtRegValue -Path $r.path -Name $r.name -Type $r.type -Value $r.value }
                if (-not $keys.Contains($key)) { [void]$keys.Add($key) }
            } catch { $ok = $false; Write-WwtLog "  $($r.path)\$($r.name): $($_.Exception.Message)" 'WARN' }
        }

        foreach ($s in @($Tweak.services)) {
            if (-not $s) { continue }
            $key = "svc:$($s.name)"
            try {
                $snap = $store.originals[$key]
                if (-not $snap) { $snap = Get-WwtServiceSnapshot -Name $s.name }
                if (-not $snap) { Write-WwtLog "  Service $($s.name) isn't on this PC, skipped."; continue }
                if (-not $store.originals.ContainsKey($key)) { $store.originals[$key] = $snap }
                Set-WwtServiceStart -Name $s.name -Startup $s.startup
                if (-not $keys.Contains($key)) { [void]$keys.Add($key) }
            } catch { $ok = $false; Write-WwtLog "  Service $($s.name): $($_.Exception.Message)" 'WARN' }
        }

        foreach ($t in @($Tweak.tasks)) {
            if (-not $t) { continue }
            $key = "task:$t"
            try {
                $snap = $store.originals[$key]
                if (-not $snap) { $snap = Get-WwtTaskSnapshot -Full $t }
                if (-not $snap) { Write-WwtLog "  Task $t isn't on this PC, skipped."; continue }
                if (-not $store.originals.ContainsKey($key)) { $store.originals[$key] = $snap }
                Set-WwtTaskEnabled -Full $t -Enabled $false
                if (-not $keys.Contains($key)) { [void]$keys.Add($key) }
            } catch { $ok = $false; Write-WwtLog "  Task ${t}: $($_.Exception.Message)" 'WARN' }
        }

        if (@($Tweak.power | Where-Object { $_ }).Count -gt 0) {
            $scheme = Get-WwtActivePowerScheme
            foreach ($p in @($Tweak.power)) {
                if (-not $p) { continue }
                $key = "power:$scheme|$($p.subgroup)|$($p.setting)"
                try {
                    if (-not $store.originals.ContainsKey($key)) {
                        $snap = Get-WwtPowerIndex -Scheme $scheme -Subgroup $p.subgroup -Setting $p.setting
                        if (-not $snap) { Write-WwtLog "  Power setting $($p.setting) isn't available on this PC, skipped."; continue }
                        $store.originals[$key] = $snap
                    }
                    Set-WwtPowerIndex -Scheme $scheme -Subgroup $p.subgroup -Setting $p.setting -AC $p.ac -DC $p.dc
                    if (-not $keys.Contains($key)) { [void]$keys.Add($key) }
                } catch { $ok = $false; Write-WwtLog "  Power setting $($p.setting): $($_.Exception.Message)" 'WARN' }
            }
        }

        $state = @{}
        if ($already -and $store.applied[$id].state) { $state = $store.applied[$id].state }
        if ($Tweak.apply) {
            if ($already -and -not $Tweak.action) {
                Write-WwtLog '  Already applied, script step skipped.'
            } else {
                try { Invoke-WwtScript -Code $Tweak.apply -State $state | Out-Null }
                catch { $ok = $false; Write-WwtLog "  $($_.Exception.Message)" 'ERROR' }
            }
        }

        if (-not $Tweak.action) {
            $store.applied[$id] = @{ changed = @($keys); state = $state; at = (Get-Date).ToString('s') }
        }
        Save-WwtStore $store
        if ($ok) { Write-WwtLog '  Done.' 'OK' }
        return $ok
    }

    function Invoke-WwtTweakUndo {
        param([string]$Id, $Tweak)
        $store = Get-WwtStore
        if (-not $store.applied.ContainsKey($Id)) {
            $label = $Id; if ($Tweak) { $label = $Tweak.name }
            Write-WwtLog "Not applied by WhyWeTweakin, nothing to undo: $label"
            return $true
        }
        $entry = $store.applied[$Id]
        $ok = $true
        $label = $Id; if ($Tweak) { $label = $Tweak.name }
        Write-WwtLog "Undoing: $label"

        if ($Tweak -and $Tweak.undo) {
            $state = $entry.state; if (-not $state) { $state = @{} }
            try { Invoke-WwtScript -Code $Tweak.undo -State $state | Out-Null }
            catch { $ok = $false; Write-WwtLog "  $($_.Exception.Message)" 'ERROR' }
        }

        $others = @{}
        foreach ($otherId in @($store.applied.Keys)) {
            if ($otherId -eq $Id) { continue }
            foreach ($k in @($store.applied[$otherId].changed)) { if ($k) { $others[$k] = $otherId } }
        }
        foreach ($k in @($entry.changed)) {
            if (-not $k) { continue }
            if ($others.ContainsKey($k)) { Write-WwtLog "  Kept $k (also used by $($others[$k]))."; continue }
            $snap = $store.originals[$k]
            if ($null -eq $snap) { continue }
            try { Restore-WwtKey -Key $k -Snapshot $snap; $store.originals.Remove($k) }
            catch { $ok = $false; Write-WwtLog "  ${k}: $($_.Exception.Message)" 'WARN' }
        }
        $store.applied.Remove($Id)
        Save-WwtStore $store
        if ($ok) { Write-WwtLog '  Restored.' 'OK' }
        return $ok
    }

    function Restart-WwtExplorer {
        Write-WwtLog 'Restarting File Explorer to apply changes.'
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    }

    function New-WwtRestorePoint {
        Write-WwtLog 'Creating a System Restore point...'
        $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
        $old = Get-WwtRegValue -Path $key -Name 'SystemRestorePointCreationFrequency'
        try {
            Set-WwtRegValue -Path $key -Name 'SystemRestorePointCreationFrequency' -Type DWord -Value 0
            Invoke-CimMethod -Namespace root/default -ClassName SystemRestore -MethodName Enable -Arguments @{ Drive = "$env:SystemDrive\" } -ErrorAction SilentlyContinue | Out-Null
            $r = Invoke-CimMethod -Namespace root/default -ClassName SystemRestore -MethodName CreateRestorePoint -Arguments @{
                Description = 'WhyWeTweakin'; RestorePointType = [uint32]12; EventType = [uint32]100 } -ErrorAction Stop
            if ($r.ReturnValue -ne 0) { throw "System Restore returned $($r.ReturnValue)" }
            Write-WwtLog 'Restore point created.' 'OK'
            return $true
        } catch {
            Write-WwtLog "Could not create a restore point: $($_.Exception.Message)" 'WARN'
            return $false
        } finally {
            if ($old.Exists) { Set-WwtRegValue -Path $key -Name 'SystemRestorePointCreationFrequency' -Type $old.Type -Value $old.Value }
            else { Remove-WwtRegValue -Path $key -Name 'SystemRestorePointCreationFrequency' }
        }
    }

    function Invoke-WwtTweakBatch {
        param([object[]]$Tweaks, [ValidateSet('Apply', 'Undo')][string]$Mode, [switch]$RestorePoint, [object[]]$AllTweaks)
        if ($RestorePoint) { [void](New-WwtRestorePoint) }
        $explorer = $false; $reboot = $false; $signOut = $false; $failed = 0
        foreach ($t in $Tweaks) {
            if ($Mode -eq 'Apply') { $ok = Invoke-WwtTweakApply -Tweak $t } else { $ok = Invoke-WwtTweakUndo -Id $t.id -Tweak $t }
            if (-not $ok) { $failed++ }
            if ($t.restartExplorer) { $explorer = $true }
            if ($t.reboot) { $reboot = $true }
            if ($t.signOut) { $signOut = $true }
        }
        if ($explorer) { Restart-WwtExplorer }
        $verb = 'applied'; if ($Mode -eq 'Undo') { $verb = 'undone' }
        $n = @($Tweaks).Count
        if ($failed) { Write-WwtLog "$($n - $failed) of $n tweaks $verb. $failed had problems, see the lines above." 'WARN' }
        else { Write-WwtLog "$n tweaks $verb." 'OK' }
        if ($reboot) { Write-WwtLog 'Restart your PC to finish.' 'WARN' }
        elseif ($signOut) { Write-WwtLog 'Sign out and back in to finish.' 'WARN' }
    }

    function Invoke-WwtUndoAll {
        param([object[]]$AllTweaks)
        $store = Get-WwtStore
        $byId = @{}; foreach ($t in $AllTweaks) { $byId[$t.id] = $t }
        $ids = @($store.applied.Keys | Sort-Object { $store.applied[$_].at } -Descending)
        if (-not $ids) { Write-WwtLog 'Nothing to undo.'; return }
        $tweaks = foreach ($id in $ids) { if ($byId[$id]) { $byId[$id] } else { [pscustomobject]@{ id = $id; name = $id } } }
        Invoke-WwtTweakBatch -Tweaks $tweaks -Mode Undo
    }

    function Get-WwtTweakStatus {
        param($Tweak, $Store)
        if ($Store.applied.ContainsKey($Tweak.id)) { return 'Applied' }
        if ($Tweak.apply -or $Tweak.tasks -or $Tweak.power -or $Tweak.action) { return '' }
        try {
            foreach ($r in @($Tweak.registry)) { if ($r -and -not (Test-WwtRegMatch $r)) { return '' } }
            foreach ($s in @($Tweak.services)) {
                if (-not $s) { continue }
                $snap = Get-WwtServiceSnapshot -Name $s.name
                if ($snap -and $snap.Start -ne $script:WwtStartValues[$s.startup]) { return '' }
            }
            return 'Already set'
        } catch { return '' }
    }

    # ---------------------------------------------------------------- debloat
    function Get-WwtInstalledAppx {
        return @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name -Unique)
    }

    function Remove-WwtAppx {
        param([object[]]$Packages, [switch]$Deprovision)
        $provisioned = @()
        if ($Deprovision) { $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue) }
        foreach ($p in $Packages) {
            Write-WwtLog "Removing: $($p.name)"
            $found = @(Get-AppxPackage -AllUsers -Name $p.package -ErrorAction SilentlyContinue)
            if (-not $found) { Write-WwtLog '  Not installed.' }
            foreach ($f in $found) {
                try { Remove-AppxPackage -Package $f.PackageFullName -AllUsers -ErrorAction Stop; Write-WwtLog "  Removed $($f.Name)." 'OK' }
                catch {
                    try { Remove-AppxPackage -Package $f.PackageFullName -ErrorAction Stop; Write-WwtLog "  Removed $($f.Name) for this user." 'OK' }
                    catch { Write-WwtLog "  $($f.Name): $($_.Exception.Message)" 'WARN' }
                }
            }
            foreach ($pp in @($provisioned | Where-Object { $_.DisplayName -like $p.package })) {
                try { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -AllUsers -ErrorAction Stop | Out-Null; Write-WwtLog '  Removed for new users too.' }
                catch { Write-WwtLog "  Deprovision: $($_.Exception.Message)" 'WARN' }
            }
        }
        Write-WwtLog 'Debloat finished.' 'OK'
    }

    # ---------------------------------------------------------------- winget
    function Test-WwtWinget { return [bool](Get-Command winget.exe -ErrorAction SilentlyContinue) }

    function Invoke-WwtWinget {
        param([string[]]$Arguments)
        $out = & winget.exe @Arguments 2>&1 | Out-String
        $code = $LASTEXITCODE
        $lines = @($out -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '[A-Za-z]{3}' -and $_ -notmatch '^[\-\\|/ ]+$' -and $_ -notmatch '[\u2580-\u259F]' })
        foreach ($l in ($lines | Select-Object -Last 2)) { Write-WwtLog "  $l" }
        return $code
    }

    function Install-WwtApps {
        param([object[]]$Apps, [ValidateSet('install', 'uninstall')][string]$Mode = 'install')
        if (-not (Test-WwtWinget)) { Write-WwtLog 'winget is missing. Install "App Installer" from the Microsoft Store, then try again.' 'ERROR'; return }
        foreach ($a in $Apps) {
            $source = 'winget'; if ($a.source) { $source = $a.source }
            if ($Mode -eq 'install') {
                Write-WwtLog "Installing: $($a.name)"
                $code = Invoke-WwtWinget @('install', '--id', $a.id, '-e', '--source', $source, '--silent', '--accept-source-agreements', '--accept-package-agreements')
            } else {
                Write-WwtLog "Uninstalling: $($a.name)"
                $code = Invoke-WwtWinget @('uninstall', '--id', $a.id, '-e', '--silent', '--accept-source-agreements')
            }
            if ($code -eq 0) { Write-WwtLog '  Done.' 'OK' }
            elseif ($code -eq -1978335189) { Write-WwtLog '  Already installed and up to date.' 'OK' }
            else { Write-WwtLog "  winget exit code $code." 'WARN' }
        }
    }

    function Get-WwtWingetInstalledIds {
        if (-not (Test-WwtWinget)) { return @() }
        $tmp = Join-Path $env:TEMP ("wwt-export-{0}.json" -f [guid]::NewGuid())
        try {
            & winget.exe export -o $tmp --accept-source-agreements 2>&1 | Out-Null
            if (-not (Test-Path $tmp)) { return @() }
            $j = [IO.File]::ReadAllText($tmp) | ConvertFrom-Json
            return @($j.Sources | ForEach-Object { $_.Packages } | ForEach-Object { $_.PackageIdentifier })
        } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
    }

    # ---------------------------------------------------------------- startup apps
    $script:WwtStartupLocations = @(
        @{ Scope = 'This user'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
        @{ Scope = 'All users'; Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' },
        @{ Scope = 'All users (32-bit)'; Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
    )

    function Get-WwtApprovedEnabled {
        param([string]$Approved, [string]$Name)
        $v = Get-WwtRegValue -Path $Approved -Name $Name
        if (-not $v.Exists -or $v.Type -ne 'Binary') { return $true }
        return ((@($v.Value)[0] -band 1) -eq 0)
    }

    function Get-WwtStartupItems {
        $items = New-Object System.Collections.ArrayList
        foreach ($loc in $script:WwtStartupLocations) {
            $key = Open-WwtRegKey -Path $loc.Path
            if (-not $key) { continue }
            try {
                foreach ($n in $key.GetValueNames()) {
                    if (-not $n) { continue }
                    [void]$items.Add([pscustomobject]@{
                        Name = $n; Enabled = (Get-WwtApprovedEnabled $loc.Approved $n); Status = ''
                        Scope = $loc.Scope; Kind = 'Registry'; Command = [string]$key.GetValue($n)
                        Approved = $loc.Approved; ApprovedName = $n
                    })
                }
            } finally { $key.Close() }
        }
        $folders = @(
            @{ Scope = 'This user'; Dir = [Environment]::GetFolderPath('Startup'); Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' },
            @{ Scope = 'All users'; Dir = [Environment]::GetFolderPath('CommonStartup'); Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
        )
        foreach ($f in $folders) {
            if (-not $f.Dir -or -not (Test-Path -LiteralPath $f.Dir)) { continue }
            foreach ($file in Get-ChildItem -LiteralPath $f.Dir -File -ErrorAction SilentlyContinue) {
                if ($file.Name -eq 'desktop.ini') { continue }
                [void]$items.Add([pscustomobject]@{
                    Name = $file.BaseName; Enabled = (Get-WwtApprovedEnabled $f.Approved $file.Name); Status = ''
                    Scope = $f.Scope; Kind = 'Startup folder'; Command = $file.FullName
                    Approved = $f.Approved; ApprovedName = $file.Name
                })
            }
        }
        foreach ($t in Get-ScheduledTask -ErrorAction SilentlyContinue) {
            if ($t.TaskPath -like '\Microsoft\*') { continue }
            $logon = @($t.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' })
            if (-not $logon) { continue }
            $cmd = (@($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)".Trim() }) -join '; ')
            [void]$items.Add([pscustomobject]@{
                Name = $t.TaskName; Enabled = ([string]$t.State -ne 'Disabled'); Status = ''
                Scope = $t.TaskPath; Kind = 'Scheduled task'; Command = $cmd
                Approved = $null; ApprovedName = ($t.TaskPath + $t.TaskName)
            })
        }
        foreach ($i in $items) { if ($i.Enabled) { $i.Status = 'Enabled' } else { $i.Status = 'Disabled' } }
        return @($items | Sort-Object Name)
    }

    function Set-WwtStartupItem {
        param($Item, [bool]$Enabled)
        if ($Item.Kind -eq 'Scheduled task') {
            Set-WwtTaskEnabled -Full $Item.ApprovedName -Enabled $Enabled
        } else {
            # Same flag Task Manager uses: first byte 2 = enabled, 3 = disabled, then a FILETIME.
            if ($Enabled) { $bytes = @(2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
            else { $bytes = @(3, 0, 0, 0) + @([BitConverter]::GetBytes([DateTime]::Now.ToFileTime()) | ForEach-Object { [int]$_ }) }
            Set-WwtRegValue -Path $Item.Approved -Name $Item.ApprovedName -Type Binary -Value $bytes
        }
        $verb = 'Disabled'; if ($Enabled) { $verb = 'Enabled' }
        Write-WwtLog "$verb at startup: $($Item.Name)" 'OK'
    }

    # ---------------------------------------------------------------- game boost
    function Initialize-WwtNative {
        if ('WwtNative' -as [type]) { return }
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WwtNative {
    [DllImport("ntdll.dll")] public static extern int NtSetTimerResolution(uint desired, bool set, out uint current);
    [DllImport("ntdll.dll")] public static extern int NtQueryTimerResolution(out uint maximum, out uint minimum, out uint current);
    [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int infoClass, ref int info, int length);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out long luid);
    [StructLayout(LayoutKind.Sequential, Pack = 4)] struct TokenPrivilege { public int Count; public long Luid; public int Attributes; }
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TokenPrivilege state, int length, IntPtr previous, IntPtr returned);

    public static bool EnablePrivilege(string name) {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return false;
        try {
            TokenPrivilege tp = new TokenPrivilege();
            tp.Count = 1; tp.Attributes = 2;
            if (!LookupPrivilegeValue(null, name, out tp.Luid)) return false;
            if (!AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero)) return false;
            return Marshal.GetLastWin32Error() == 0;
        } finally { CloseHandle(token); }
    }

    // Empties the standby list (cached file pages), the same request RAMMap's "Empty Standby List" makes.
    public static int PurgeStandbyList() {
        if (!EnablePrivilege("SeProfileSingleProcessPrivilege")) return -1;
        int command = 4;
        return NtSetSystemInformation(80, ref command, 4);
    }
}
'@
    }

    # Never lowered: Windows itself, voice chat, music, capture, overlays, launchers and anti-cheat.
    $script:WwtBoostExclude = @(
        'System', 'Idle', 'Registry', 'smss', 'csrss', 'wininit', 'winlogon', 'services', 'lsass', 'svchost', 'dwm', 'explorer',
        'sihost', 'ctfmon', 'fontdrvhost', 'audiodg', 'MsMpEng', 'SecurityHealthService', 'SearchHost', 'StartMenuExperienceHost',
        'ShellExperienceHost', 'TextInputHost', 'powershell', 'pwsh', 'conhost', 'ShellHost', 'LockApp', 'RuntimeBroker',
        'ApplicationFrameHost', 'SystemSettings', 'dllhost', 'WmiPrvSE', 'taskhostw', 'WhyWeTweakin',
        'Discord', 'TeamSpeak', 'ts3client_win64', 'Mumble', 'Guilded', 'Zoom', 'ms-teams', 'Teams', 'Spotify', 'foobar2000',
        'MusicBee', 'AIMP', 'vlc', 'TIDAL', 'AppleMusic', 'obs64', 'obs32', 'Medal', 'ShareX', 'nvcontainer', 'NVIDIA Share',
        'NVIDIA Overlay', 'nvsphelper64', 'RadeonSoftware', 'AMDRSServ', 'RTSS', 'RTSSHooksLoader64', 'MSIAfterburner',
        'steam', 'steamwebhelper', 'EpicGamesLauncher', 'EpicWebHelper', 'Battle.net', 'EADesktop', 'upc', 'GalaxyClient',
        'RiotClientServices', 'RiotClientUx', 'RiotClientUxRender', 'RiotClientCrashHandler', 'Riot Client', 'LeagueClient',
        'LeagueClientUx', 'LeagueClientUxRender', 'EpicOnlineServicesHost', 'EpicOnlineServicesUserHelper', 'Origin', 'EABackgroundService',
        'UbisoftConnect', 'UplayWebCore', 'Agent', 'XboxPcApp', 'GameBar', 'gamingservices', 'EasyAntiCheat', 'EasyAntiCheat_EOS', 'BEService', 'BEService_x64', 'vgc', 'vgtray', 'FACEIT',
        'faceitservice', 'mhyprot', 'GameGuard', 'xigncode', 'EAAntiCheat.GameServiceLauncher'
    )
    $script:WwtBoostSkipNames = 'crash|report|launcher|setup|unins|redist|helper|update|install|anticheat|BEService|cefprocess|webhelper|overlay|server'

    function Get-WwtGameFolders {
        $dirs = New-Object System.Collections.ArrayList
        $subs = 'SteamLibrary\steamapps\common', 'Program Files (x86)\Steam\steamapps\common', 'Program Files\Steam\steamapps\common',
            'Program Files\Epic Games', 'Epic Games', 'XboxGames', 'Riot Games', 'Games', 'Program Files\EA Games',
            'Program Files (x86)\Ubisoft\Ubisoft Game Launcher\games', 'Program Files (x86)\GOG Galaxy\Games', 'GOG Games',
            'Program Files\ModifiableWindowsApps', 'Battle.net', 'Program Files (x86)\Battle.net'
        foreach ($d in [IO.DriveInfo]::GetDrives()) {
            if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady) { continue }
            foreach ($s in $subs) {
                $p = Join-Path $d.RootDirectory.FullName $s
                if (Test-Path -LiteralPath $p) { [void]$dirs.Add($p.TrimEnd('\') + '\') }
            }
        }
        $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -Name SteamPath -ErrorAction SilentlyContinue).SteamPath
        if ($steam) {
            $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
            if (Test-Path -LiteralPath $vdf) {
                foreach ($m in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw), '"path"\s+"([^"]+)"')) {
                    $p = Join-Path ($m.Groups[1].Value -replace '\\\\', '\') 'steamapps\common'
                    if (Test-Path -LiteralPath $p) { [void]$dirs.Add($p.TrimEnd('\') + '\') }
                }
            }
        }
        return @($dirs | Select-Object -Unique)
    }

    function Test-WwtProcessAlive {
        param($Process)
        try { return (-not $Process.HasExited) } catch { return [bool](Get-Process -Id $Process.Id -ErrorAction SilentlyContinue) }
    }

    # Games whose anti-cheat hides the .exe location, so they are recognised by name instead of by folder.
    $script:WwtKnownGames = @{
        'VALORANT-Win64-Shipping' = 'VALORANT'; 'FortniteClient-Win64-Shipping' = 'Fortnite'; 'cs2' = 'Counter-Strike 2'
        'r5apex' = 'Apex Legends'; 'r5apex_dx12' = 'Apex Legends'; 'League of Legends' = 'League of Legends'
        'RocketLeague' = 'Rocket League'; 'GTA5' = 'GTA V'; 'GTA5_Enhanced' = 'GTA V'; 'RDR2' = 'Red Dead Redemption 2'
        'Overwatch' = 'Overwatch 2'; 'cod' = 'Call of Duty'; 'RainbowSix' = 'Rainbow Six Siege'; 'RainbowSix_Vulkan' = 'Rainbow Six Siege'
        'RainbowSix_BE' = 'Rainbow Six Siege'; 'dota2' = 'Dota 2'; 'TslGame' = 'PUBG'; 'destiny2' = 'Destiny 2'
        'EscapeFromTarkov' = 'Escape from Tarkov'; 'eldenring' = 'Elden Ring'; 'RobloxPlayerBeta' = 'Roblox'
        'Minecraft.Windows' = 'Minecraft'; 'Warframe.x64' = 'Warframe'; 'osu!' = 'osu!'; 'Discovery' = 'The Finals'
        'bf2042' = 'Battlefield 2042'; 'bf6' = 'Battlefield 6'; 'deadlock' = 'Deadlock'; 'project8' = 'Deadlock'
        'Marvel-Win64-Shipping' = 'Marvel Rivals'; 'FragPunk' = 'FragPunk'; 'Spectre' = 'Spectre Divide'
    }

    function Test-WwtKnownGameName {
        param([string]$Name)
        # Unreal Engine games ship as <Name>-Win64-Shipping.exe.
        return ($script:WwtKnownGames.ContainsKey($Name) -or $Name -match '-Win(64|GDK)-Shipping$')
    }

    function Find-WwtGame {
        param([string[]]$Custom, [string[]]$Folders)
        $custom = @($Custom | ForEach-Object { ($_ -replace '\.exe$', '').Trim() } | Where-Object { $_ })
        $best = $null
        $mySession = (Get-Process -Id $PID).SessionId
        foreach ($p in Get-Process) {
            if ($p.Id -eq $PID -or $p.SessionId -ne $mySession) { continue }
            $isGame = ($custom -contains $p.ProcessName) -or (Test-WwtKnownGameName $p.ProcessName)
            if (-not $isGame -and $p.ProcessName -notmatch $script:WwtBoostSkipNames -and $script:WwtBoostExclude -notcontains $p.ProcessName) {
                $path = $null
                try { $path = $p.Path } catch { }
                # Launchers live next to the games (Riot Client in Riot Games, and so on); they are never the game.
                if ($path -and $path -notmatch '\\(Riot Client|Launcher|Battle\.net|EA Desktop|Ubisoft Game Launcher|GOG Galaxy|Steam)\\[^\\]*$') {
                    foreach ($f in $Folders) { if ($path.StartsWith($f, [StringComparison]::OrdinalIgnoreCase)) { $isGame = $true; break } }
                }
            }
            if ($isGame -and (-not $best -or $p.WorkingSet64 -gt $best.WorkingSet64)) { $best = $p }
        }
        return $best
    }

    function Read-WwtDataJson {
        param([string]$Name)
        $file = Join-Path (Get-WwtDataDir) $Name
        if (-not (Test-Path -LiteralPath $file)) { return $null }
        try { return ([IO.File]::ReadAllText($file) | ConvertFrom-Json) } catch { return $null }
    }

    function Write-WwtDataJson {
        param([string]$Name, $Value)
        try { [IO.File]::WriteAllText((Join-Path (Get-WwtDataDir) $Name), (ConvertTo-Json -InputObject $Value -Depth 5)) } catch { }
    }

    # Apps that Game Boost had to lower during earlier sessions of each game.
    function Get-WwtBoostLearned {
        $h = @{}
        $raw = Read-WwtDataJson 'gameboost-learned.json'
        if ($raw) { foreach ($p in $raw.PSObject.Properties) { $h[$p.Name] = @($p.Value | Where-Object { $_ }) } }
        return $h
    }

    function Get-WwtBoostHistory { return @(Read-WwtDataJson 'gameboost-history.json' | Where-Object { $_ }) }

    function Set-WwtLowPriority {
        param($Session, $Process, [string]$Why)
        try {
            if ($Session.Dir -and $Process.Path -and $Process.Path.StartsWith($Session.Dir, [StringComparison]::OrdinalIgnoreCase)) { return $false }
            $old = [string]$Process.PriorityClass
            if (@('Normal', 'AboveNormal') -contains $old) {
                $Process.PriorityClass = 'BelowNormal'
                $Session.Lowered[$Process.Id] = @{ Process = $Process; Prev = $old; Name = $Process.ProcessName }
                Write-WwtLog "  Lowered $($Process.ProcessName) ($Why)."
                return $true
            }
        } catch { }
        return $false
    }

    function Get-WwtGameTitle {
        param($Game)
        if ($script:WwtKnownGames.ContainsKey($Game.ProcessName)) { return $script:WwtKnownGames[$Game.ProcessName] }
        try {
            $d = $Game.MainModule.FileVersionInfo
            foreach ($t in @($d.FileDescription, $d.ProductName)) {
                if ($t -and $t.Trim().Length -le 40 -and $t -notmatch 'Operating System|Shipping|Unreal|Win64|Launcher') { return $t.Trim() }
            }
        } catch { }
        return ($Game.ProcessName -replace '-Win(64|GDK)-Shipping$', '')
    }

    function Set-WwtGamePriority {
        param($Session, $Options)
        if (-not $Options.GamePriority) { return }
        try {
            $old = [string]$Session.Process.PriorityClass
            if (@('Normal', 'BelowNormal', 'Idle') -contains $old) { $Session.Process.PriorityClass = 'High'; $Session.PrevPriority = $old; Write-WwtLog '  Game priority set to High.' }
        } catch { Write-WwtLog '  The game (or its anti-cheat) does not allow priority changes. Skipped.' }
    }

    # Some games start through a small bootstrap .exe and then launch the real game (VALORANT, many Unreal games).
    # When a much bigger game process appears, move the boost over to it.
    function Switch-WwtBoostGame {
        param($Session, $Game, $Options)
        if ($Session.PrevPriority -and (Test-WwtProcessAlive $Session.Process)) { try { $Session.Process.PriorityClass = $Session.PrevPriority } catch { } }
        $Session.PrevPriority = $null
        $Session.Process = $Game
        $Session.Name = $Game.ProcessName
        $Session.Title = Get-WwtGameTitle $Game
        Write-WwtLog "Game Boost: now following $($Session.Title) ($($Session.Name))."
        Set-WwtGamePriority -Session $Session -Options $Options
    }

    function Start-WwtBoostSession {
        param($Game, $Options)
        $s = @{ Process = $Game; Name = $Game.ProcessName; Started = Get-Date; Lowered = @{}; PrevPriority = $null; PrevScheme = $null; Timer = $false; Dir = $null; Learn = [bool]$Options.Learn }
        # Helper processes in the game's own folder are left alone (never for games that live in the Windows folder).
        try {
            $dir = (Split-Path -Parent $Game.Path).TrimEnd('\') + '\'
            if (-not $dir.StartsWith($env:SystemRoot, [StringComparison]::OrdinalIgnoreCase)) { $s.Dir = $dir }
        } catch { }
        $s.Title = Get-WwtGameTitle $Game
        Write-WwtLog "Game Boost: $($s.Title) ($($s.Name)) started."
        Set-WwtGamePriority -Session $s -Options $Options
        if ($Options.PowerPlan) {
            $current = Get-WwtActivePowerScheme
            $list = powercfg /list | Out-String
            $target = $null
            foreach ($line in ($list -split "`r?`n")) { if ($line -match 'WhyWeTweakin Performance|Ultimate Performance') { $target = ([regex]::Match($line, $script:WwtGuidPattern)).Value; break } }
            if (-not $target) { $target = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' }
            if ($current -and $current -ne $target) {
                $s.TargetScheme = $target
                $s.TargetDisplay = Copy-WwtDisplaySettings -From $current -To $target
                powercfg /setactive $target 2>$null | Out-Null
                if ((Get-WwtActivePowerScheme) -eq $target) { $s.PrevScheme = $current; Write-WwtLog '  Switched to a high-performance power plan (screen brightness kept as it was).' }
                else { Write-WwtLog '  No high-performance power plan on this PC. Apply "Use a high-performance power plan" in Tweaks to add one.' }
            }
        }
        if ($Options.Timer) {
            Initialize-WwtNative
            $cur = [uint32]0
            if ([WwtNative]::NtSetTimerResolution(5000, $true, [ref]$cur) -eq 0) { $s.Timer = $true; Write-WwtLog ("  System timer held at {0:0.###} ms." -f ($cur / 10000)) }
        }
        if ($Options.ClearStandby) {
            Initialize-WwtNative
            if ([WwtNative]::PurgeStandbyList() -eq 0) { Write-WwtLog '  Standby memory cleared.' } else { Write-WwtLog '  Could not clear standby memory.' 'WARN' }
        }
        if ($Options.Learn -and $Options.LowerBackground) {
            $known = @((Get-WwtBoostLearned)[$s.Name])
            if ($known.Count) {
                $mySession = (Get-Process -Id $PID).SessionId
                foreach ($p in Get-Process) {
                    if ($p.Id -eq $Game.Id -or $p.SessionId -ne $mySession -or $known -notcontains $p.ProcessName) { continue }
                    if ($script:WwtBoostExclude -contains $p.ProcessName) { continue }
                    [void](Set-WwtLowPriority -Session $s -Process $p -Why 'it slowed this game down before')
                }
            }
        }
        return $s
    }

    function Stop-WwtBoostSession {
        param($Session)
        $n = 0
        foreach ($l in $Session.Lowered.Values) {
            if (Test-WwtProcessAlive $l.Process) {
                try { $l.Process.PriorityClass = $l.Prev; $n++ } catch { Write-WwtLog "  Could not put back $($l.Name): $($_.Exception.Message)" 'WARN' }
            }
        }
        if ($Session.PrevPriority -and (Test-WwtProcessAlive $Session.Process)) { try { $Session.Process.PriorityClass = $Session.PrevPriority } catch { } }
        if ($Session.PrevScheme) { powercfg /setactive $Session.PrevScheme 2>$null | Out-Null }
        if ($Session.TargetScheme) { Restore-WwtDisplaySettings -Scheme $Session.TargetScheme -Saved $Session.TargetDisplay }
        if ($Session.Timer) { $cur = [uint32]0; [void][WwtNative]::NtSetTimerResolution(5000, $false, [ref]$cur) }
        $mins = [int]((Get-Date) - $Session.Started).TotalMinutes
        Write-WwtLog "Game Boost: $($Session.Name) closed after $mins min. Power plan, timer and $n app priorities put back." 'OK'
        $names = @($Session.Lowered.Values | ForEach-Object { $_.Name } | Select-Object -Unique)
        $history = @(Get-WwtBoostHistory)
        $entry = [ordered]@{ game = $Session.Title; started = $Session.Started.ToString('s'); minutes = $mins; lowered = $names }
        Write-WwtDataJson 'gameboost-history.json' (@($entry) + @($history | Select-Object -First 29))
        if ($Session.Learn -and $names.Count) {
            $learned = Get-WwtBoostLearned
            $learned[$Session.Name] = @(@($names) + @($learned[$Session.Name]) | Where-Object { $_ } | Select-Object -Unique -First 20)
            Write-WwtDataJson 'gameboost-learned.json' $learned
        }
    }

    function Update-WwtBackgroundPriority {
        param($Session, [hashtable]$LastCpu)
        $now = Get-Date
        $cores = [Environment]::ProcessorCount
        $seen = @{}
        $mySession = (Get-Process -Id $PID).SessionId
        foreach ($p in Get-Process) {
            $seen[$p.Id] = $true
            if ($p.Id -eq $Session.Process.Id -or $p.Id -eq $PID -or $p.SessionId -ne $mySession) { continue }
            if ($Session.Lowered.ContainsKey($p.Id) -or $script:WwtBoostExclude -contains $p.ProcessName) { continue }
            $cpu = $null
            try { $cpu = $p.TotalProcessorTime.TotalMilliseconds } catch { continue }
            $prev = $LastCpu[$p.Id]
            $LastCpu[$p.Id] = @{ T = $cpu; At = $now }
            if (-not $prev) { continue }
            $elapsed = ($now - $prev.At).TotalMilliseconds
            if ($elapsed -le 0) { continue }
            $pct = ($cpu - $prev.T) / $elapsed / $cores * 100
            if ($pct -lt 3) { continue }
            [void](Set-WwtLowPriority -Session $Session -Process $p -Why ('{0:0.#}% CPU' -f $pct))
        }
        foreach ($id in @($LastCpu.Keys)) { if (-not $seen[$id]) { $LastCpu.Remove($id) } }
    }

    function Invoke-WwtGameBoostLoop {
        param($Sync, $Options)
        $folders = Get-WwtGameFolders
        Write-WwtLog "Game Boost is on. Watching $($folders.Count) game folders$(if (@($Options.CustomGames).Count) { " and $(@($Options.CustomGames).Count) extra games" })."
        $active = $null
        $lastCpu = @{}
        $Sync.BoostStatus = 'Waiting for a game'
        try {
            while ($Sync.BoostRun) {
                if ($active -and -not (Test-WwtProcessAlive $active.Process)) {
                    Stop-WwtBoostSession $active; $active = $null; $Sync.BoostStatus = 'Waiting for a game'
                }
                if (-not $active) {
                    $game = Find-WwtGame -Custom $Options.CustomGames -Folders $folders
                    if ($game) { $active = Start-WwtBoostSession -Game $game -Options $Options; $lastCpu = @{} }
                }
                elseif ($active) {
                    $other = Find-WwtGame -Custom $Options.CustomGames -Folders $folders
                    if ($other -and $other.Id -ne $active.Process.Id) {
                        try { $active.Process.Refresh() } catch { }
                        if ($other.WorkingSet64 -gt 2 * $active.Process.WorkingSet64) { Switch-WwtBoostGame -Session $active -Game $other -Options $Options }
                    }
                }
                if ($active) {
                    if ($Options.LowerBackground) { Update-WwtBackgroundPriority -Session $active -LastCpu $lastCpu }
                    $mins = [int]((Get-Date) - $active.Started).TotalMinutes
                    $Sync.BoostStatus = "Boosting $($active.Title): $mins min, $($active.Lowered.Count) background apps lowered"
                    $Sync.BoostDetail = @{
                        Game = $active.Title; Started = $active.Started; Power = [bool]$active.PrevScheme; Timer = $active.Timer
                        Lowered = @($active.Lowered.Values | ForEach-Object { $_.Name } | Select-Object -Unique)
                    }
                } else { $Sync.BoostDetail = $null }
                for ($i = 0; $i -lt 6 -and $Sync.BoostRun; $i++) { Start-Sleep -Milliseconds 500 }
            }
        } finally {
            if ($active) { Stop-WwtBoostSession $active }
            $Sync.BoostDetail = $null
            $Sync.BoostStatus = 'Off'
            Write-WwtLog 'Game Boost is off.'
        }
    }

    # ------------------------------------------------------------ file cleaner
    # Each target is a fixed list of folders. Only files are deleted (then empty subfolders); files in use
    # are skipped, and links/junctions are never followed, so nothing outside these folders is touched.
    function Get-WwtCleanTargets {
        $la = $env:LOCALAPPDATA; $ad = $env:APPDATA; $win = $env:windir; $pd = $env:ProgramData
        $browsers = @(
            @{ Name = 'Google Chrome'; Root = "$la\Google\Chrome\User Data" },
            @{ Name = 'Microsoft Edge'; Root = "$la\Microsoft\Edge\User Data" },
            @{ Name = 'Brave'; Root = "$la\BraveSoftware\Brave-Browser\User Data" },
            @{ Name = 'Opera GX'; Root = "$ad\Opera Software\Opera GX Stable" },
            @{ Name = 'Opera'; Root = "$ad\Opera Software\Opera Stable" }
        )
        $browserPaths = @()
        foreach ($b in $browsers) {
            if (-not (Test-Path -LiteralPath $b.Root)) { continue }
            $profiles = @($b.Root) + @(Get-ChildItem -LiteralPath $b.Root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' } | ForEach-Object { $_.FullName })
            foreach ($p in $profiles) { foreach ($c in 'Cache', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage') { $browserPaths += @{ Path = Join-Path $p $c } } }
        }
        foreach ($p in @(Get-ChildItem -LiteralPath "$la\Mozilla\Firefox\Profiles" -Directory -ErrorAction SilentlyContinue)) { $browserPaths += @{ Path = Join-Path $p.FullName 'cache2' } }
        $appPaths = @()
        foreach ($app in "$ad\discord", "$ad\Microsoft\Teams", "$ad\Spotify", "$la\Spotify") {
            foreach ($c in 'Cache', 'Code Cache', 'GPUCache', 'Data', 'Storage') {
                if ($c -in 'Data', 'Storage' -and $app -notlike '*Spotify') { continue }
                $appPaths += @{ Path = Join-Path $app $c }
            }
        }
        $appPaths += @{ Path = "$la\Steam\htmlcache" }
        return @(
            @{ Id = 'user-temp'; Group = 'Windows'; Name = 'Your temporary files'; Default = $true
               Description = 'Leftovers that apps and installers put in your Temp folder. Files changed in the last day are kept.'
               Paths = @(@{ Path = $env:TEMP; MinAgeHours = 24 }) },
            @{ Id = 'windows-temp'; Group = 'Windows'; Name = 'Windows temporary files'; Default = $true
               Description = 'The shared Temp folder in Windows. Files changed in the last day are kept.'
               Paths = @(@{ Path = "$win\Temp"; MinAgeHours = 24 }) },
            @{ Id = 'update-cache'; Group = 'Windows'; Name = 'Windows Update downloads'; Default = $true
               Description = 'Update files Windows already installed. Windows downloads them again if it needs them.'
               Paths = @(@{ Path = "$win\SoftwareDistribution\Download"; MinAgeHours = 72 }) },
            @{ Id = 'delivery-optimization'; Group = 'Windows'; Name = 'Delivery Optimization cache'; Default = $true
               Description = 'Update pieces kept to share with other PCs.'
               Paths = @(@{ Path = "$win\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache" }) },
            @{ Id = 'error-reports'; Group = 'Windows'; Name = 'Error reports and app crash dumps'; Default = $true
               Description = 'Reports Windows saved after apps crashed. They are only useful if you send them to a developer.'
               Paths = @(@{ Path = "$pd\Microsoft\Windows\WER\ReportArchive" }, @{ Path = "$pd\Microsoft\Windows\WER\ReportQueue" }, @{ Path = "$la\Microsoft\Windows\WER" }, @{ Path = "$la\CrashDumps" }) },
            @{ Id = 'windows-logs'; Group = 'Windows'; Name = 'Old Windows logs'; Default = $false
               Description = 'Setup and servicing logs older than a week.'
               Paths = @(@{ Path = "$win\Logs"; MinAgeHours = 168; Filter = @('*.log', '*.cab', '*.etl', '*.txt') }, @{ Path = "$win\Panther"; MinAgeHours = 168; Filter = @('*.log', '*.etl') }) },
            @{ Id = 'memory-dumps'; Group = 'Windows'; Name = 'Blue screen memory dumps'; Default = $false
               Description = 'Saved after a blue screen. Keep them if you are still tracking down a crash.'
               Paths = @(@{ Path = "$win\Minidump" }, @{ Path = $win; Filter = @('MEMORY.DMP'); NoRecurse = $true }, @{ Path = "$win\LiveKernelReports"; Filter = @('*.dmp') }) },
            @{ Id = 'thumbnails'; Group = 'Windows'; Name = 'Thumbnail cache'; Default = $false
               Description = 'Picture and video previews in File Explorer. Explorer rebuilds them, slowly at first.'
               Paths = @(@{ Path = "$la\Microsoft\Windows\Explorer"; Filter = @('thumbcache_*.db'); NoRecurse = $true }) },
            @{ Id = 'recycle-bin'; Group = 'Windows'; Name = 'Recycle Bin'; Default = $false; RecycleBin = $true
               Description = 'Files you deleted. Emptying it removes them for good.'
               Paths = @() },
            @{ Id = 'browser-cache'; Group = 'Browsers and apps'; Name = 'Browser caches'; Default = $true
               Description = 'Cached pages and images in Chrome, Edge, Brave, Opera and Firefox. Passwords, history, cookies and sign-ins are not touched. Close the browser first to clean more.'
               Paths = $browserPaths },
            @{ Id = 'app-cache'; Group = 'Browsers and apps'; Name = 'App caches'; Default = $true
               Description = 'Cached files from Discord, Teams, Spotify and the Steam store pages. Sign-ins and settings are not touched.'
               Paths = $appPaths },
            @{ Id = 'shader-cache'; Group = 'Games'; Name = 'Shader caches'; Default = $false
               Description = 'DirectX, NVIDIA and AMD shader caches. Clean these after a driver update or if a game glitches; games stutter briefly while they rebuild them.'
               Paths = @(@{ Path = "$la\D3DSCache" }, @{ Path = "$la\NVIDIA\DXCache" }, @{ Path = "$la\NVIDIA\GLCache" }, @{ Path = "$la\AMD\DxCache" }, @{ Path = "$la\AMD\DxcCache" }, @{ Path = "$la\AMD\GLCache" }) }
        )
    }

    function Get-WwtCleanFiles {
        # Files under one target path that match its filter and age. Never follows links or junctions.
        param([hashtable]$Spec)
        $root = $Spec.Path
        if (-not $root -or $root.Length -lt 4 -or -not [IO.Directory]::Exists($root)) { return }
        $cutoff = [DateTime]::Now.AddHours(-[double]$Spec.MinAgeHours)
        $filters = @($Spec.Filter); if (-not $Spec.Filter) { $filters = @('*') }
        $stack = New-Object System.Collections.Stack
        $stack.Push((New-Object IO.DirectoryInfo $root))
        while ($stack.Count) {
            $dir = $stack.Pop()
            foreach ($f in $filters) {
                try { $files = $dir.GetFiles($f) } catch { $files = @() }
                foreach ($file in $files) {
                    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.LastWriteTime -gt $cutoff) { continue }
                    $file
                }
            }
            if ($Spec.NoRecurse) { continue }
            try { $subs = $dir.GetDirectories() } catch { $subs = @() }
            foreach ($s in $subs) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $stack.Push($s) } }
        }
    }

    function Get-WwtRecycleBinSize {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $bytes = 0.0; $count = 0
        foreach ($d in [IO.DriveInfo]::GetDrives()) {
            if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady) { continue }
            foreach ($f in @(Get-WwtCleanFiles @{ Path = (Join-Path $d.RootDirectory.FullName "`$Recycle.Bin\$sid") })) {
                if ($f.Name -like '$I*') { continue }
                $bytes += $f.Length; $count++
            }
        }
        return @{ Bytes = $bytes; Files = $count }
    }

    function Measure-WwtCleanTarget {
        param([hashtable]$Target)
        if ($Target.RecycleBin) { return (Get-WwtRecycleBinSize) }
        $bytes = 0.0; $count = 0
        foreach ($p in $Target.Paths) { foreach ($f in @(Get-WwtCleanFiles $p)) { $bytes += $f.Length; $count++ } }
        return @{ Bytes = $bytes; Files = $count }
    }

    function Clear-WwtCleanTarget {
        param([hashtable]$Target)
        if ($Target.RecycleBin) {
            $before = Get-WwtRecycleBinSize
            try { Clear-RecycleBin -Force -ErrorAction Stop } catch { }
            $after = Get-WwtRecycleBinSize
            return @{ Bytes = [math]::Max(0, $before.Bytes - $after.Bytes); Files = [math]::Max(0, $before.Files - $after.Files); Skipped = $after.Files }
        }
        $bytes = 0.0; $count = 0; $skipped = 0
        foreach ($p in $Target.Paths) {
            foreach ($f in @(Get-WwtCleanFiles $p)) {
                try {
                    $len = $f.Length
                    if ($f.IsReadOnly) { $f.IsReadOnly = $false }
                    $f.Delete()
                    $bytes += $len; $count++
                } catch { $skipped++ }
            }
            # Remove folders the cleaning left empty (never the target folder itself).
            if (-not $p.NoRecurse -and [IO.Directory]::Exists($p.Path)) {
                $dirs = New-Object System.Collections.ArrayList
                $stack = New-Object System.Collections.Stack
                $stack.Push((New-Object IO.DirectoryInfo $p.Path))
                while ($stack.Count) {
                    $dir = $stack.Pop()
                    try { $subs = $dir.GetDirectories() } catch { $subs = @() }
                    foreach ($s in $subs) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { [void]$dirs.Add($s); $stack.Push($s) } }
                }
                # Deepest first, so a folder that only held empty folders goes too.
                foreach ($d in @($dirs | Sort-Object { $_.FullName.Length } -Descending)) {
                    try { if (-not $d.EnumerateFileSystemInfos().GetEnumerator().MoveNext()) { $d.Delete() } } catch { }
                }
            }
        }
        return @{ Bytes = $bytes; Files = $count; Skipped = $skipped }
    }

    # ------------------------------------------------------------ diagnostics
    function New-WwtCheck {
        param([string]$Group, [string]$Name, [string]$State, [string]$Detail, [string]$Fix = '')
        return @{ Group = $Group; Name = $Name; State = $State; Detail = $Detail; Fix = $Fix }
    }

    function Get-WwtDiagnostics {
        # Read-only health checks. State is ok, warn, bad or info. Each check stands alone, so one failure
        # (for example a missing cmdlet on Windows Server) doesn't stop the rest.
        $out = New-Object System.Collections.ArrayList
        function Add-Check { param($c) [void]$out.Add($c) }
        $os = $null
        try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch { }

        # System
        try {
            $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
            $name = $os.Caption -replace '^Microsoft ', ''
            Add-Check (New-WwtCheck 'System' 'Windows version' 'info' "$name $($cv.DisplayVersion) (build $($cv.CurrentBuild).$($cv.UBR))")
        } catch { }
        try {
            $lic = @(Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL AND ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f'" -ErrorAction Stop)
            if (@($lic | Where-Object { $_.LicenseStatus -eq 1 }).Count) { Add-Check (New-WwtCheck 'System' 'Activation' 'ok' 'Windows is activated.') }
            else { Add-Check (New-WwtCheck 'System' 'Activation' 'warn' 'Windows is not activated.' 'Open Settings > System > Activation.') }
        } catch { }
        if ($os) {
            $up = (Get-Date) - $os.LastBootUpTime
            $txt = "Running for $([int]$up.TotalDays) days, $($up.Hours) h since the last restart."
            if ($up.TotalDays -ge 7) { Add-Check (New-WwtCheck 'System' 'Uptime' 'warn' $txt 'Restart now and then: it finishes updates and clears slowdowns that build up. Fast Startup does not count as a restart.') }
            else { Add-Check (New-WwtCheck 'System' 'Uptime' 'ok' $txt) }
        }
        $pending = @()
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pending += 'Windows components' }
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pending += 'Windows Update' }
        if ($pending) { Add-Check (New-WwtCheck 'System' 'Restart needed' 'warn' "A restart is waiting to finish: $($pending -join ', ')." 'Restart your PC.') }
        else { Add-Check (New-WwtCheck 'System' 'Restart needed' 'ok' 'No restart is waiting.') }
        try {
            $last = Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
            if ($last) {
                $days = [int]((Get-Date) - $last.InstalledOn).TotalDays
                $txt = "Last update installed $days days ago ($($last.HotFixID))."
                if ($days -gt 60) { Add-Check (New-WwtCheck 'System' 'Windows Update' 'warn' $txt 'Open Settings > Windows Update and check for updates.') }
                else { Add-Check (New-WwtCheck 'System' 'Windows Update' 'ok' $txt) }
            }
        } catch { }

        # Storage
        foreach ($d in [IO.DriveInfo]::GetDrives()) {
            if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady -or $d.TotalSize -le 0) { continue }
            $pct = [math]::Round(100 * $d.AvailableFreeSpace / $d.TotalSize)
            $txt = "{0:N1} GB free of {1:N0} GB ({2}%)." -f ($d.AvailableFreeSpace / 1GB), ($d.TotalSize / 1GB), $pct
            $label = "Free space on $($d.Name.TrimEnd('\'))"
            if ($pct -lt 10) { Add-Check (New-WwtCheck 'Storage' $label 'bad' $txt 'Run the cleaner, or move big files off this drive. Windows slows down when a drive is nearly full.') }
            elseif ($pct -lt 20) { Add-Check (New-WwtCheck 'Storage' $label 'warn' $txt 'Run the cleaner to free some space.') }
            else { Add-Check (New-WwtCheck 'Storage' $label 'ok' $txt) }
        }
        try {
            foreach ($disk in @(Get-PhysicalDisk -ErrorAction Stop)) {
                $label = "Drive health: $($disk.FriendlyName)"
                $rel = $null
                try { $rel = $disk | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
                $bits = @(("$($disk.MediaType) $($disk.BusType)" -replace 'Unspecified', '').Trim())
                if ($rel -and $rel.Wear -ne $null -and $rel.Wear -gt 0) { $bits += "$($rel.Wear)% worn" }
                if ($rel -and $rel.Temperature) { $bits += "$($rel.Temperature) C" }
                $txt = "$($disk.HealthStatus). $($bits -join ', ')".Trim(' ', ',')
                if ("$($disk.HealthStatus)" -ne 'Healthy') { Add-Check (New-WwtCheck 'Storage' $label 'bad' $txt 'Back up your files now. Windows reports this drive may be failing.') }
                elseif ($rel -and $rel.Wear -ge 80) { Add-Check (New-WwtCheck 'Storage' $label 'warn' $txt 'This SSD is near the end of its rated life. Keep backups.') }
                elseif ($rel -and $rel.Temperature -ge 75) { Add-Check (New-WwtCheck 'Storage' $label 'warn' $txt 'The drive runs hot. Check its cooling.') }
                else { Add-Check (New-WwtCheck 'Storage' $label 'ok' $txt) }
            }
        } catch { }

        # Hardware
        if ($os) {
            $total = $os.TotalVisibleMemorySize * 1KB; $free = $os.FreePhysicalMemory * 1KB
            $pct = [math]::Round(100 * ($total - $free) / $total)
            $txt = "{0:N1} GB installed, {1}% in use." -f ($total / 1GB), $pct
            if ($pct -ge 90) { Add-Check (New-WwtCheck 'Hardware' 'Memory' 'warn' $txt 'Close apps you are not using, or check Startup apps.') }
            else { Add-Check (New-WwtCheck 'Hardware' 'Memory' 'ok' $txt) }
        }
        try {
            $bad = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -ErrorAction Stop | Where-Object { $_.ConfigManagerErrorCode -ne 22 -and $_.Present -ne $false })
            if ($bad.Count) {
                $names = ($bad | Select-Object -First 4 | ForEach-Object { if ($_.Name) { $_.Name } else { $_.DeviceID } }) -join '; '
                Add-Check (New-WwtCheck 'Hardware' 'Devices and drivers' 'warn' "$($bad.Count) device(s) have a problem: $names." 'Open Device Manager, or install the driver from your PC or part maker.')
            } else { Add-Check (New-WwtCheck 'Hardware' 'Devices and drivers' 'ok' 'Every device has a working driver.') }
        } catch { }
        try {
            $bat = @(Get-CimInstance Win32_Battery -ErrorAction Stop)
            if ($bat.Count) {
                $design = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction Stop)[0].DesignedCapacity
                $full = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop)[0].FullChargedCapacity
                if ($design -gt 0 -and $full -gt 0) {
                    $h = [math]::Min(100, [math]::Round(100 * $full / $design))
                    $txt = "Holds $h% of its original charge ($full of $design mWh)."
                    if ($h -lt 60) { Add-Check (New-WwtCheck 'Hardware' 'Battery' 'bad' $txt 'The battery is worn. A replacement brings back the runtime.') }
                    elseif ($h -lt 80) { Add-Check (New-WwtCheck 'Hardware' 'Battery' 'warn' $txt 'The battery has worn some. Create a battery report for details.') }
                    else { Add-Check (New-WwtCheck 'Hardware' 'Battery' 'ok' $txt) }
                }
            }
        } catch { }

        # Stability
        $since = (Get-Date).AddDays(-30)
        try {
            $bsod = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $since } -ErrorAction Stop)
        } catch { $bsod = @() }
        try { $power = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since } -ErrorAction Stop) } catch { $power = @() }
        if ($bsod.Count) { Add-Check (New-WwtCheck 'Stability' 'Blue screens' 'bad' "$($bsod.Count) blue screen(s) in the last 30 days, the latest on $($bsod[0].TimeCreated.ToString('d MMM'))." 'Update your graphics, chipset and storage drivers, then run the memory test and Check system files.') }
        else { Add-Check (New-WwtCheck 'Stability' 'Blue screens' 'ok' 'None in the last 30 days.') }
        if ($power.Count) { Add-Check (New-WwtCheck 'Stability' 'Unexpected shutdowns' 'warn' "$($power.Count) time(s) in the last 30 days the PC turned off without shutting down (power loss, a hard reset or a freeze)." 'If you did not hold the power button, check the power supply and temperatures.') }
        else { Add-Check (New-WwtCheck 'Stability' 'Unexpected shutdowns' 'ok' 'None in the last 30 days.') }
        try {
            $crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000; StartTime = (Get-Date).AddDays(-7) } -ErrorAction Stop)
            $byApp = $crashes | Group-Object { $_.Properties[0].Value } | Sort-Object Count -Descending | Select-Object -First 3
            $top = ($byApp | ForEach-Object { "$($_.Name) ($($_.Count))" }) -join ', '
            if ($crashes.Count -ge 5) { Add-Check (New-WwtCheck 'Stability' 'App crashes' 'warn' "$($crashes.Count) in the last 7 days. Most: $top." 'Update or reinstall the apps that crash most.') }
            elseif ($crashes.Count) { Add-Check (New-WwtCheck 'Stability' 'App crashes' 'ok' "$($crashes.Count) in the last 7 days: $top.") }
            else { Add-Check (New-WwtCheck 'Stability' 'App crashes' 'ok' 'None in the last 7 days.') }
        } catch { Add-Check (New-WwtCheck 'Stability' 'App crashes' 'ok' 'None in the last 7 days.') }

        # Security
        $avDone = $false
        try {
            $av = @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop)
            if ($av.Count) {
                $on = @($av | Where-Object { ($_.productState -band 0x1000) -ne 0 })
                $stale = @($on | Where-Object { ($_.productState -band 0x10) -ne 0 })
                if (-not $on.Count) { Add-Check (New-WwtCheck 'Security' 'Antivirus' 'bad' "Installed but turned off: $(($av | ForEach-Object displayName) -join ', ')." 'Turn real-time protection back on in Windows Security.') }
                elseif ($stale.Count) { Add-Check (New-WwtCheck 'Security' 'Antivirus' 'warn' "$($stale[0].displayName) is on but out of date." 'Update its virus definitions.') }
                else { Add-Check (New-WwtCheck 'Security' 'Antivirus' 'ok' "$(($on | ForEach-Object displayName) -join ', ') is on and up to date.") }
                $avDone = $true
            }
        } catch { }
        if (-not $avDone) {
            try {
                $mp = Get-MpComputerStatus -ErrorAction Stop
                if (-not $mp.RealTimeProtectionEnabled) { Add-Check (New-WwtCheck 'Security' 'Antivirus' 'bad' 'Microsoft Defender real-time protection is off.' 'Turn it back on in Windows Security.') }
                elseif ($mp.AntivirusSignatureAge -gt 7) { Add-Check (New-WwtCheck 'Security' 'Antivirus' 'warn' "Microsoft Defender definitions are $($mp.AntivirusSignatureAge) days old." 'Check for updates in Windows Security.') }
                else { Add-Check (New-WwtCheck 'Security' 'Antivirus' 'ok' 'Microsoft Defender is on and up to date.') }
            } catch { }
        }
        try {
            $off = @(Get-NetFirewallProfile -ErrorAction Stop | Where-Object { -not $_.Enabled } | ForEach-Object { $_.Name })
            if ($off.Count) { Add-Check (New-WwtCheck 'Security' 'Firewall' 'warn' "Off for: $($off -join ', ')." 'Turn it on in Windows Security > Firewall, unless another firewall app handles it.') }
            else { Add-Check (New-WwtCheck 'Security' 'Firewall' 'ok' 'On for every network type.') }
        } catch { }
        try {
            $lua = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name EnableLUA -ErrorAction Stop).EnableLUA
            if ($lua -eq 0) { Add-Check (New-WwtCheck 'Security' 'User Account Control' 'bad' 'UAC is turned off, so every app runs with full rights.' 'Turn it back on in Control Panel > User Accounts.') }
            else { Add-Check (New-WwtCheck 'Security' 'User Account Control' 'ok' 'On.') }
        } catch { }
        try {
            if (Confirm-SecureBootUEFI -ErrorAction Stop) { Add-Check (New-WwtCheck 'Security' 'Secure Boot' 'ok' 'On.') }
            else { Add-Check (New-WwtCheck 'Security' 'Secure Boot' 'info' 'Off. Some games with anti-cheat (for example VALORANT on Windows 11) need it on.' 'Turn it on in your BIOS/UEFI settings if a game asks for it.') }
        } catch { Add-Check (New-WwtCheck 'Security' 'Secure Boot' 'info' 'Not supported (the PC starts in legacy BIOS mode).') }
        try {
            $tpm = Get-Tpm -ErrorAction Stop
            if ($tpm.TpmPresent -and $tpm.TpmReady) { Add-Check (New-WwtCheck 'Security' 'TPM' 'ok' 'Present and ready.') }
            elseif ($tpm.TpmPresent) { Add-Check (New-WwtCheck 'Security' 'TPM' 'info' 'Present but not ready.') }
            else { Add-Check (New-WwtCheck 'Security' 'TPM' 'info' 'Not found, or turned off in the BIOS/UEFI.') }
        } catch { }
        try {
            $rp = @(Get-ComputerRestorePoint -ErrorAction Stop) | Sort-Object SequenceNumber -Descending | Select-Object -First 1
            if ($rp) {
                $when = [Management.ManagementDateTimeConverter]::ToDateTime($rp.CreationTime)
                Add-Check (New-WwtCheck 'Security' 'Restore points' 'ok' "Latest: $($when.ToString('d MMM yyyy')), $($rp.Description).")
            } else { Add-Check (New-WwtCheck 'Security' 'Restore points' 'warn' 'No restore points yet.' 'Use Create restore point in the sidebar before big changes.') }
        } catch { }

        # Network
        try {
            $ping = New-Object System.Net.NetworkInformation.Ping
            $times = @()
            foreach ($i in 1..3) { $r = $ping.Send('1.1.1.1', 1500); if ($r.Status -eq 'Success') { $times += $r.RoundtripTime } }
            if (-not $times.Count) {
                # Some networks block ping; try opening a web connection instead.
                $tcp = New-Object System.Net.Sockets.TcpClient
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $okTcp = $false
                try { $okTcp = $tcp.ConnectAsync('1.1.1.1', 443).Wait(3000) -and $tcp.Connected } catch { } finally { $tcp.Close() }
                if ($okTcp) { Add-Check (New-WwtCheck 'Network' 'Internet' 'ok' "Connected. $($sw.ElapsedMilliseconds) ms to Cloudflare (this network blocks ping).") }
                else { Add-Check (New-WwtCheck 'Network' 'Internet' 'bad' 'No reply from the internet.' 'Check your cable or Wi-Fi, then restart the router.') }
            }
            else {
                $avg = [int](($times | Measure-Object -Average).Average)
                $lost = 3 - $times.Count
                $txt = "Connected. $avg ms to Cloudflare DNS (1.1.1.1)"
                if ($lost) { $txt += ", $lost of 3 replies lost" }
                if ($lost -or $avg -gt 80) { Add-Check (New-WwtCheck 'Network' 'Internet' 'warn' "$txt." 'High or unstable ping: try a cable instead of Wi-Fi, or restart the router.') }
                else { Add-Check (New-WwtCheck 'Network' 'Internet' 'ok' "$txt.") }
            }
        } catch { }
        try {
            [void][Net.Dns]::GetHostAddresses('www.microsoft.com')
            Add-Check (New-WwtCheck 'Network' 'DNS' 'ok' 'Names resolve.')
        } catch { Add-Check (New-WwtCheck 'Network' 'DNS' 'bad' 'Names do not resolve.' 'Restart the router, or set a public DNS server.') }

        # Performance
        try {
            $plan = (powercfg /getactivescheme 2>$null | Out-String).Trim()
            if ($plan -match '\(([^)]+)\)') { Add-Check (New-WwtCheck 'Performance' 'Power plan' 'info' $Matches[1]) }
        } catch { }
        try {
            $on = @(Get-WwtStartupItems | Where-Object { $_.Enabled })
            if ($on.Count -gt 15) { Add-Check (New-WwtCheck 'Performance' 'Startup apps' 'warn' "$($on.Count) apps start when you sign in." 'Turn off the ones you do not need on the Startup page.') }
            else { Add-Check (New-WwtCheck 'Performance' 'Startup apps' 'ok' "$($on.Count) apps start when you sign in.") }
        } catch { }
        return $out.ToArray()
    }

    function Invoke-WwtRepairTool {
        # Runs a Windows repair tool and copies its output to the log, without the progress lines.
        param([string]$Tool)
        $sys = [Environment]::SystemDirectory
        switch ($Tool) {
            'sfc' { $exe = Join-Path $sys 'sfc.exe'; $arg = '/scannow'; $title = 'System File Checker' }
            'dism' { $exe = Join-Path $sys 'dism.exe'; $arg = '/Online /Cleanup-Image /RestoreHealth'; $title = 'DISM' }
            'chkdsk' { $exe = Join-Path $sys 'chkdsk.exe'; $arg = "$($env:SystemDrive) /scan"; $title = 'Check Disk' }
            default { throw "Unknown tool $Tool" }
        }
        Write-WwtLog "Running $title. This can take 10 to 30 minutes; you can keep using the PC."
        $psi = New-Object System.Diagnostics.ProcessStartInfo $exe, $arg
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        if ($Tool -eq 'sfc') { $psi.StandardOutputEncoding = [Text.Encoding]::Unicode }
        $p = [Diagnostics.Process]::Start($psi)
        $err = $p.StandardError.ReadToEndAsync()
        $lastLine = ''
        while (($line = $p.StandardOutput.ReadLine()) -ne $null) {
            foreach ($part in ($line -replace "`0", '') -split "`r") {
                $t = $part.Trim()
                if (-not $t -or $t -match '\d+(\.\d+)?\s*%|^\[=*' -or $t -eq $lastLine) { continue }
                Write-WwtLog "  $t"; $lastLine = $t
            }
        }
        $p.WaitForExit()
        if ($err.Result) { Write-WwtLog "  $($err.Result.Trim())" }
        if ($p.ExitCode -eq 0) { Write-WwtLog "$title finished." 'OK' }
        else { Write-WwtLog "$title finished with code $($p.ExitCode). See the lines above." 'WARN' }
        return $p.ExitCode
    }
}

. $script:WwtEngine

# =============================================================================
# Config
# =============================================================================
function Get-WwtConfig {
    param([string]$Name)
    $local = $null
    if ($ConfigPath) { $local = Join-Path $ConfigPath "$Name.json" }
    elseif ($PSScriptRoot) { $local = Join-Path $PSScriptRoot "config\$Name.json" }
    if ($local -and (Test-Path -LiteralPath $local)) {
        $text = [IO.File]::ReadAllText($local)
    } elseif ($script:WwtEmbeddedConfig) {
        $text = $script:WwtEmbeddedConfig[$Name]
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $wc = New-Object System.Net.WebClient
        $wc.Encoding = [Text.Encoding]::UTF8
        $text = $wc.DownloadString("$script:WwtRawBase/config/$Name.json")
    }
    return ($text | ConvertFrom-Json)
}

if ($EngineOnly) { return }

# =============================================================================
# Startup checks: Windows PowerShell 5.1, elevated
# =============================================================================
function Test-WwtAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) { Write-Host 'WhyWeTweakin only runs on Windows.' -ForegroundColor Red; return }

if (-not (Test-WwtAdmin) -or $PSVersionTable.PSEdition -eq 'Core') {
    # Relaunch in Windows PowerShell as administrator. Appx and WPF work best there.
    $file = $PSCommandPath
    if (-not $file) {
        $file = Join-Path $env:TEMP 'wwt.ps1'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        (New-Object System.Net.WebClient).DownloadFile("$script:WwtRawBase/wwt.ps1", $file)
    }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$file`"")
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [System.Management.Automation.SwitchParameter]) { if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" } }
        else { $argList += "-$($kv.Key)"; $argList += "`"$(@($kv.Value) -join ',')`"" }
    }
    $verb = 'RunAs'
    Write-Host 'WhyWeTweakin needs administrator rights. Opening an elevated window...' -ForegroundColor Cyan
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList ($argList -join ' ') -Verb $verb | Out-Null }
    catch { Write-Host "Could not start an elevated window: $($_.Exception.Message)" -ForegroundColor Red }
    return
}

try {
    $script:TweakConfig = Get-WwtConfig 'tweaks'
    $script:DebloatConfig = Get-WwtConfig 'debloat'
    $script:AppConfig = Get-WwtConfig 'apps'
} catch {
    Write-Host "Could not load the tweak lists: $($_.Exception.Message)" -ForegroundColor Red
    return
}
$script:AllTweaks = @($script:TweakConfig.tweaks)

function Get-WwtBoostSettings {
    $s = @{ GamePriority = $true; LowerBackground = $true; PowerPlan = $true; Timer = $true; ClearStandby = $false; Learn = $true; AutoOn = $false; CustomGames = @() }
    $file = Join-Path (Get-WwtDataDir) 'gameboost.json'
    if (Test-Path -LiteralPath $file) {
        try {
            $saved = ConvertTo-WwtHashtable ([IO.File]::ReadAllText($file) | ConvertFrom-Json)
            foreach ($k in @($saved.Keys)) { $s[$k] = $saved[$k] }
        } catch { }
    }
    $s.CustomGames = @($s.CustomGames | Where-Object { $_ })
    return $s
}

function Save-WwtBoostSettings {
    param([hashtable]$Settings)
    [IO.File]::WriteAllText((Join-Path (Get-WwtDataDir) 'gameboost.json'), ($Settings | ConvertTo-Json))
}

function Resolve-WwtTweakIds {
    param([string[]]$Ids)
    $wanted = @($Ids | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $found = @()
    foreach ($id in $wanted) {
        $t = $script:AllTweaks | Where-Object { $_.id -eq $id } | Select-Object -First 1
        if ($t) { $found += $t } else { Write-WwtLog "Unknown tweak id: $id (use -List to see them)" 'WARN' }
    }
    return $found
}

# =============================================================================
# Command line mode
# =============================================================================
if ($GameBoost) {
    Write-Host 'Game Boost is running. Start a game; press Ctrl+C here to stop.' -ForegroundColor Cyan
    Invoke-WwtGameBoostLoop -Sync @{ BoostRun = $true; BoostStatus = '' } -Options (Get-WwtBoostSettings)
    return
}

if ($List -or $Apply -or $Undo -or $UndoAll -or $Preset) {
    if ($List) {
        $script:AllTweaks | Sort-Object category, risk, id | Format-Table id, risk, category, name -AutoSize | Out-String -Width 220 | Write-Host
        return
    }
    if ($UndoAll) { Invoke-WwtUndoAll -AllTweaks $script:AllTweaks; return }
    if ($Undo) { Invoke-WwtTweakBatch -Tweaks (Resolve-WwtTweakIds $Undo) -Mode Undo; return }
    $todo = @()
    if ($Preset -eq 'recommended') { $todo += @($script:AllTweaks | Where-Object { $_.recommended }) }
    if ($Apply) { $todo += @(Resolve-WwtTweakIds $Apply) }
    Invoke-WwtTweakBatch -Tweaks $todo -Mode Apply -RestorePoint:$RestorePoint
    return
}

# =============================================================================
# Window
# =============================================================================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$script:WwtXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WhyWeTweakin" Width="1240" Height="820" MinWidth="1000" MinHeight="640"
        WindowStartupLocation="CenterScreen" Background="#F3F3F0" Foreground="#111111"
        FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13" UseLayoutRounding="True" TextOptions.TextFormattingMode="Display"
        WindowStyle="None" ResizeMode="CanResize">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="38" ResizeBorderThickness="6" GlassFrameThickness="0" CornerRadius="0" UseAeroCaptionButtons="False"/>
  </WindowChrome.WindowChrome>
  <Window.Resources>
    <Style x:Key="Caption" TargetType="Button">
      <Setter Property="Width" Value="46"/>
      <Setter Property="Height" Value="38"/>
      <Setter Property="Foreground" Value="#3A3A37"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="10"/>
      <Setter Property="WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" Background="{TemplateBinding Background}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="B" Property="Background" Value="#E6E6E2"/>
                <Setter Property="Foreground" Value="#111111"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="CaptionClose" TargetType="Button" BasedOn="{StaticResource Caption}">
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True"><Setter Property="Background" Value="#C42B1C"/><Setter Property="Foreground" Value="#FFFFFF"/></Trigger>
      </Style.Triggers>
    </Style>
    <SolidColorBrush x:Key="Line" Color="#E2E2DE"/>
    <SolidColorBrush x:Key="Muted" Color="#6B6B66"/>
    <SolidColorBrush x:Key="Accent" Color="#111111"/>
    <LinearGradientBrush x:Key="AccentGradient" StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#111111" Offset="0"/>
      <GradientStop Color="#2E2E2B" Offset="1"/>
    </LinearGradientBrush>

    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#111111"/>
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="BorderBrush" Value="#D5D5D0"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="16,7"/>
      <Setter Property="Margin" Value="0,0,8,8"/>
      <Setter Property="FontFamily" Value="Cascadia Mono, Consolas"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="17" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.7"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#111111"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Foreground" Value="#FEFEFE"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>

    <Style x:Key="Switch" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Border x:Name="Track" Width="42" Height="24" CornerRadius="12" Background="#E4E4E0" BorderBrush="#D0D0CB" BorderThickness="1">
              <Ellipse x:Name="Knob" Width="16" Height="16" Fill="#6B6B66" HorizontalAlignment="Left" Margin="4,0,0,0"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Track" Property="BorderBrush" Value="#B5B5B0"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Track" Property="Background" Value="{StaticResource AccentGradient}"/>
                <Setter TargetName="Track" Property="BorderBrush" Value="Transparent"/>
                <Setter TargetName="Knob" Property="Fill" Value="#FEFEFE"/>
                <Setter TargetName="Knob" Property="HorizontalAlignment" Value="Right"/>
                <Setter TargetName="Knob" Property="Margin" Value="0,0,4,0"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Side" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Foreground" Value="#3A3A37"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Padding" Value="12,8"/>
      <Setter Property="Margin" Value="0,1"/>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#111111"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Border x:Name="Box" Width="18" Height="18" CornerRadius="5" BorderThickness="1.5" BorderBrush="#B5B5B0"
                      Background="Transparent" VerticalAlignment="Top" Margin="0,1,0,0">
                <Path x:Name="Mark" Data="M 3 7.5 L 6.2 10.7 L 12 4.6" Stroke="#FEFEFE" StrokeThickness="2"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Grid.Column="1" Margin="10,0,0,0" VerticalAlignment="Top"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="#111111"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="#111111"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="#111111"/>
                <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#3A3A37"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="GroupName" Value="Nav"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="Bg" CornerRadius="19" Padding="14,9" Margin="0,2" Background="Transparent">
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="30"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <TextBlock x:Name="Icon" Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}" FontFamily="Segoe MDL2 Assets" FontSize="15" VerticalAlignment="Center" Foreground="#6B6B66"/>
                <TextBlock x:Name="Label" Grid.Column="1" Text="{Binding Content, RelativeSource={RelativeSource TemplatedParent}}" FontSize="13" FontFamily="Cascadia Mono, Consolas" VerticalAlignment="Center" Foreground="#3A3A37"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Background" Value="#EDEDEA"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Bg" Property="Background" Value="#111111"/>
                <Setter TargetName="Icon" Property="Foreground" Value="#FEFEFE"/>
                <Setter TargetName="Label" Property="Foreground" Value="#FEFEFE"/>
                <Setter TargetName="Label" Property="FontWeight" Value="SemiBold"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Chip" TargetType="RadioButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="GroupName" Value="Category"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="C" CornerRadius="14" Padding="12,5" Margin="0,0,6,6" Background="#EDEDEA" BorderBrush="#DADAD5" BorderThickness="1">
              <TextBlock x:Name="T" Text="{Binding Content, RelativeSource={RelativeSource TemplatedParent}}" Foreground="#3A3A37" FontSize="12"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="BorderBrush" Value="#B5B5B0"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="C" Property="Background" Value="#111111"/>
                <Setter TargetName="C" Property="BorderBrush" Value="#111111"/>
                <Setter TargetName="T" Property="Foreground" Value="#FEFEFE"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#111111"/>
      <Setter Property="BorderBrush" Value="#DADAD5"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CaretBrush" Value="#111111"/>
      <Setter Property="Padding" Value="8,6"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8">
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#111111"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#E6FFFFFF"/>
      <Setter Property="BorderBrush" Value="#E2E2DE"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="18,16"/>
      <Setter Property="Margin" Value="0,0,0,14"/>
    </Style>
    <Style x:Key="Tile" TargetType="Border" BasedOn="{StaticResource Card}">
      <Setter Property="Margin" Value="0,0,14,14"/>
    </Style>
    <Style x:Key="Row" TargetType="Border">
      <Setter Property="Background" Value="#F0FFFFFF"/>
      <Setter Property="BorderBrush" Value="#E6E6E2"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Padding" Value="14,11"/>
      <Setter Property="Margin" Value="0,0,0,6"/>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Background" Value="#FFFFFF"/>
          <Setter Property="BorderBrush" Value="#C8C8C3"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="CardTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontFamily" Value="Cascadia Mono, Consolas"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,0,0,10"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#6B6B66"/>
      <Setter Property="FontSize" Value="12"/>
    </Style>
    <Style x:Key="Big" TargetType="TextBlock">
      <Setter Property="FontSize" Value="28"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,4,0,0"/>
    </Style>

    <Style x:Key="Meter" TargetType="ProgressBar">
      <Setter Property="Height" Value="6"/>
      <Setter Property="Maximum" Value="100"/>
      <Setter Property="Foreground" Value="{StaticResource AccentGradient}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border x:Name="PART_Track" CornerRadius="3" Background="#ECECE8"/>
              <Border x:Name="PART_Indicator" CornerRadius="3" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TabItem"><Setter Property="Visibility" Value="Collapsed"/><Setter Property="Foreground" Value="#111111"/></Style>
    <Style TargetType="TabControl">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabControl"><ContentPresenter ContentSource="SelectedContent"/></ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/>
      <Setter Property="MinWidth" Value="10"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True">
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb"><Border CornerRadius="4" Background="#C8C8C3" Margin="2"/></ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Width" Value="Auto"/>
          <Setter Property="MinWidth" Value="0"/>
          <Setter Property="Height" Value="10"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="ScrollBar">
                <Track x:Name="PART_Track" IsDirectionReversed="False">
                  <Track.Thumb>
                    <Thumb>
                      <Thumb.Template>
                        <ControlTemplate TargetType="Thumb"><Border CornerRadius="4" Background="#C8C8C3" Margin="2"/></ControlTemplate>
                      </Thumb.Template>
                    </Thumb>
                  </Track.Thumb>
                </Track>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Trigger>
      </Style.Triggers>
    </Style>

    <Style TargetType="GridViewColumnHeader">
      <Setter Property="Foreground" Value="#6B6B66"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="GridViewColumnHeader">
            <Border Background="#FFFFFF" BorderBrush="#E2E2DE" BorderThickness="0,0,0,1" Padding="10,8">
              <ContentPresenter HorizontalAlignment="Left"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ListViewItem">
      <Setter Property="Foreground" Value="#111111"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListViewItem">
            <Border x:Name="B" Background="Transparent" Padding="4,7" BorderBrush="#EDEDEA" BorderThickness="0,0,0,1">
              <GridViewRowPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="#FFFFFF"/></Trigger>
              <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="#111111"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Border Name="WindowFrame" BorderBrush="#D5D5D0" BorderThickness="1" Background="#F3F3F0">
  <Grid>
    <Grid.Background>
      <DrawingBrush TileMode="Tile" Viewport="0,0,22,22" ViewportUnits="Absolute">
        <DrawingBrush.Drawing>
          <DrawingGroup>
            <GeometryDrawing Brush="#F3F3F0"><GeometryDrawing.Geometry><RectangleGeometry Rect="0,0,22,22"/></GeometryDrawing.Geometry></GeometryDrawing>
            <GeometryDrawing Brush="#D9D9D4"><GeometryDrawing.Geometry><EllipseGeometry Center="11,11" RadiusX="1" RadiusY="1"/></GeometryDrawing.Geometry></GeometryDrawing>
          </DrawingGroup>
        </DrawingBrush.Drawing>
      </DrawingBrush>
    </Grid.Background>
    <Grid.ColumnDefinitions><ColumnDefinition Width="248"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

    <!-- Sidebar -->
    <Border Background="#FFFFFF" BorderBrush="#E2E2DE" BorderThickness="1" CornerRadius="20" Margin="12,12,0,12">
      <Border.Effect><DropShadowEffect Color="#000000" BlurRadius="24" ShadowDepth="4" Direction="270" Opacity="0.08"/></Border.Effect>
      <DockPanel Margin="12,0">
        <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="8,18,0,26">
          <Border Width="38" Height="38" CornerRadius="10" Background="{StaticResource AccentGradient}">
            <Canvas Width="22" Height="18">
              <Rectangle Canvas.Top="1" Width="22" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#66FEFEFE"/>
              <Rectangle Canvas.Top="1" Width="14" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#FEFEFE"/>
              <Rectangle Canvas.Top="8" Width="22" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#66FEFEFE"/>
              <Rectangle Canvas.Top="8" Width="6" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#FEFEFE"/>
              <Rectangle Canvas.Top="15" Width="22" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#66FEFEFE"/>
              <Rectangle Canvas.Top="15" Width="11" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#FEFEFE"/>
            </Canvas>
          </Border>
          <StackPanel Margin="12,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="WhyWeTweakin" FontSize="15" FontWeight="Bold" FontFamily="Cascadia Mono, Consolas"/>
            <TextBlock Name="VersionText" Style="{StaticResource Label}" FontSize="11"/>
          </StackPanel>
        </StackPanel>
        <StackPanel DockPanel.Dock="Bottom" Margin="0,0,0,16">
          <Border Height="1" Background="#E2E2DE" Margin="4,0,4,10"/>
          <Button Name="RestorePointBtn" Style="{StaticResource Side}">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE81C;" FontFamily="Segoe MDL2 Assets" Width="30" VerticalAlignment="Center"/><TextBlock Text="Create restore point"/></StackPanel>
          </Button>
          <Button Name="UndoAllBtn" Style="{StaticResource Side}">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE7A7;" FontFamily="Segoe MDL2 Assets" Width="30" VerticalAlignment="Center"/><TextBlock Text="Undo everything"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel>
          <RadioButton Name="NavHome" Style="{StaticResource Nav}" Tag="&#xE80F;" Content="HOME" IsChecked="True"/>
          <RadioButton Name="NavTweaks" Style="{StaticResource Nav}" Tag="&#xE945;" Content="TWEAKS"/>
          <RadioButton Name="NavDebloat" Style="{StaticResource Nav}" Tag="&#xE74D;" Content="DEBLOAT"/>
          <RadioButton Name="NavApps" Style="{StaticResource Nav}" Tag="&#xE896;" Content="APPS"/>
          <RadioButton Name="NavBoost" Style="{StaticResource Nav}" Tag="&#xE7FC;" Content="GAME BOOST"/>
          <RadioButton Name="NavStartup" Style="{StaticResource Nav}" Tag="&#xE7E8;" Content="STARTUP"/>
          <RadioButton Name="NavCleaner" Style="{StaticResource Nav}" Tag="&#xEA99;" Content="CLEANER"/>
          <RadioButton Name="NavDiag" Style="{StaticResource Nav}" Tag="&#xE9D9;" Content="DIAGNOSTICS"/>
          <RadioButton Name="NavSettings" Style="{StaticResource Nav}" Tag="&#xE713;" Content="SETTINGS"/>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Main -->
    <Grid Grid.Column="1">
      <Grid.RowDefinitions>
        <RowDefinition Height="38"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <!-- Title bar: drag anywhere in this strip; double-click maximizes -->
      <DockPanel Grid.Row="0">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top" HorizontalAlignment="Right">
          <Button Name="MinBtn" Style="{StaticResource Caption}" Content="&#xE921;" ToolTip="Minimize"/>
          <Button Name="MaxBtn" Style="{StaticResource Caption}" Content="&#xE922;" ToolTip="Maximize"/>
          <Button Name="CloseBtn" Style="{StaticResource CaptionClose}" Content="&#xE8BB;" ToolTip="Close"/>
        </StackPanel>
      </DockPanel>

      <DockPanel Grid.Row="1" Margin="32,6,32,16">
        <Border DockPanel.Dock="Right" Name="BusyPill" Visibility="Collapsed" CornerRadius="14" Background="#111111" Padding="12,5" VerticalAlignment="Center">
          <StackPanel Orientation="Horizontal">
            <Ellipse Width="8" Height="8" Fill="#22C55E" VerticalAlignment="Center" Margin="0,0,8,0"/>
            <TextBlock Name="BusyText" Foreground="#FEFEFE"/>
          </StackPanel>
        </Border>
        <StackPanel>
          <TextBlock Name="PageTitle" Text="Home" FontSize="26" FontWeight="Bold" FontFamily="Cascadia Mono, Consolas"/>
          <TextBlock Name="PageSub" Style="{StaticResource Label}" FontSize="13" Margin="0,2,0,0" TextWrapping="Wrap"/>
        </StackPanel>
      </DockPanel>

      <Border Grid.Row="2" Name="UpdateBanner" Visibility="Collapsed" Margin="32,0,32,14" CornerRadius="10" Background="#FFFFFF" BorderBrush="#111111" BorderThickness="1" Padding="16,10">
        <DockPanel>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
            <Button Name="UpdateNowBtn" Content="Update now" Style="{StaticResource Primary}" Margin="0,0,8,0"/>
            <Button Name="UpdateNotesBtn" Content="What's new" Margin="0,0,8,0"/>
            <Button Name="UpdateSkipBtn" Content="Skip this version" Margin="0,0,8,0"/>
            <Button Name="UpdateLaterBtn" Content="Not now" Margin="0"/>
          </StackPanel>
          <TextBlock Name="UpdateText" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
        </DockPanel>
      </Border>

      <TabControl Grid.Row="3" Name="Tabs" Margin="32,0,18,0" Foreground="#111111">
        <!-- 0 Home -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0">
            <StackPanel>
              <Border Style="{StaticResource Card}" Padding="22,20">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock Name="PcName" FontSize="22" FontWeight="SemiBold"/>
                    <TextBlock Name="OsText" Style="{StaticResource Label}" FontSize="13" Margin="0,4,12,0" TextWrapping="Wrap"/>
                    <TextBlock Name="UptimeText" Style="{StaticResource Label}" FontSize="13" Margin="0,2,0,0"/>
                  </StackPanel>
                  <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                    <StackPanel Margin="24,0,0,0"><TextBlock Name="HomeTweaks" Text="-" FontSize="24" FontWeight="SemiBold"/><TextBlock Text="tweaks applied" Style="{StaticResource Label}"/></StackPanel>
                    <StackPanel Margin="28,0,0,0"><TextBlock Name="HomeStartup" Text="-" FontSize="24" FontWeight="SemiBold"/><TextBlock Text="startup apps on" Style="{StaticResource Label}"/></StackPanel>
                    <StackPanel Margin="28,0,0,0"><TextBlock Name="HomeBloat" Text="-" FontSize="24" FontWeight="SemiBold"/><TextBlock Text="bloat apps installed" Style="{StaticResource Label}"/></StackPanel>
                    <StackPanel Margin="28,0,4,0"><TextBlock Name="HomeBoost" Text="Off" FontSize="24" FontWeight="SemiBold"/><TextBlock Text="Game Boost" Style="{StaticResource Label}"/></StackPanel>
                  </StackPanel>
                </Grid>
              </Border>

              <UniformGrid Name="TileGrid" Columns="4" Margin="0,0,-14,0">
                <Border Style="{StaticResource Tile}">
                  <StackPanel>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                      <Grid Width="68" Height="68">
                        <Ellipse Stroke="#E6E6E2" StrokeThickness="6"/>
                        <Path Name="CpuRing" Stroke="#2F6BFF" StrokeThickness="6" StrokeStartLineCap="Round" StrokeEndLineCap="Round">
                        </Path>
                        <TextBlock Name="CpuValue" Text="-" FontSize="16" FontWeight="SemiBold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Grid>
                      <StackPanel Grid.Column="1" Margin="14,0,0,0" VerticalAlignment="Center">
                        <TextBlock Text="Processor" FontSize="14" FontWeight="SemiBold"/>
                        <TextBlock Name="CpuSub" Style="{StaticResource Label}" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
                      </StackPanel>
                    </Grid>
                    <Canvas Name="CpuChart" Height="40" Margin="0,14,0,0" ClipToBounds="True"><Polyline Name="CpuLine" Stroke="#2F6BFF" StrokeThickness="1.6" StrokeLineJoin="Round"/></Canvas>
                  </StackPanel>
                </Border>
                <Border Style="{StaticResource Tile}">
                  <StackPanel>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                      <Grid Width="68" Height="68">
                        <Ellipse Stroke="#E6E6E2" StrokeThickness="6"/>
                        <Path Name="MemRing" Stroke="#8B5CF6" StrokeThickness="6" StrokeStartLineCap="Round" StrokeEndLineCap="Round">
                        </Path>
                        <TextBlock Name="MemValue" Text="-" FontSize="16" FontWeight="SemiBold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Grid>
                      <StackPanel Grid.Column="1" Margin="14,0,0,0" VerticalAlignment="Center">
                        <TextBlock Text="Memory" FontSize="14" FontWeight="SemiBold"/>
                        <TextBlock Name="MemSub" Style="{StaticResource Label}" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
                      </StackPanel>
                    </Grid>
                    <Canvas Name="MemChart" Height="40" Margin="0,14,0,0" ClipToBounds="True"><Polyline Name="MemLine" Stroke="#8B5CF6" StrokeThickness="1.6" StrokeLineJoin="Round"/></Canvas>
                  </StackPanel>
                </Border>
                <Border Style="{StaticResource Tile}">
                  <StackPanel>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                      <Grid Width="68" Height="68">
                        <Ellipse Stroke="#E6E6E2" StrokeThickness="6"/>
                        <Path Name="GpuRing" Stroke="#16A34A" StrokeThickness="6" StrokeStartLineCap="Round" StrokeEndLineCap="Round">
                        </Path>
                        <TextBlock Name="GpuValue" Text="-" FontSize="16" FontWeight="SemiBold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Grid>
                      <StackPanel Grid.Column="1" Margin="14,0,0,0" VerticalAlignment="Center">
                        <TextBlock Text="Graphics" FontSize="14" FontWeight="SemiBold"/>
                        <TextBlock Name="GpuSub" Style="{StaticResource Label}" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
                      </StackPanel>
                    </Grid>
                    <Canvas Name="GpuChart" Height="40" Margin="0,14,0,0" ClipToBounds="True"><Polyline Name="GpuLine" Stroke="#16A34A" StrokeThickness="1.6" StrokeLineJoin="Round"/></Canvas>
                  </StackPanel>
                </Border>
                <Border Style="{StaticResource Tile}">
                  <StackPanel>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                      <Border Width="68" Height="68" CornerRadius="34" Background="#FFF3D6">
                        <TextBlock Text="&#xE774;" FontFamily="Segoe MDL2 Assets" FontSize="24" Foreground="#F5A524" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Border>
                      <StackPanel Grid.Column="1" Margin="14,0,0,0" VerticalAlignment="Center">
                        <TextBlock Text="Network" FontSize="14" FontWeight="SemiBold"/>
                        <TextBlock Name="NetValue" Text="-" FontSize="16" FontWeight="SemiBold" Margin="0,3,0,0"/>
                        <TextBlock Name="NetSub" Style="{StaticResource Label}" TextTrimming="CharacterEllipsis"/>
                      </StackPanel>
                    </Grid>
                    <Canvas Name="NetChart" Height="40" Margin="0,14,0,0" ClipToBounds="True"><Polyline Name="NetLine" Stroke="#F5A524" StrokeThickness="1.6"/></Canvas>
                  </StackPanel>
                </Border>
              </UniformGrid>

              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="3*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="2*"/></Grid.ColumnDefinitions>
                <StackPanel>
                  <Border Style="{StaticResource Card}">
                    <StackPanel><TextBlock Text="Your hardware" Style="{StaticResource CardTitle}"/><StackPanel Name="HwPanel"><TextBlock Text="Reading hardware details..." Style="{StaticResource Label}"/></StackPanel></StackPanel>
                  </Border>
                  <Border Style="{StaticResource Card}">
                    <StackPanel>
                      <TextBlock Text="Quick actions" Style="{StaticResource CardTitle}"/>
                      <WrapPanel>
                        <Button Name="QuickRecommendedBtn" Content="Turn on recommended tweaks" Style="{StaticResource Primary}"/>
                        <Button Name="QuickBoostBtn" Content="Turn on Game Boost"/>
                        <Button Name="QuickCleanBtn" Content="Clean junk files"/>
                        <Button Name="QuickRestoreBtn" Content="Create restore point"/>
                      </WrapPanel>
                    </StackPanel>
                  </Border>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <Border Style="{StaticResource Card}">
                    <StackPanel><TextBlock Text="Storage" Style="{StaticResource CardTitle}"/><StackPanel Name="DrivesPanel"/></StackPanel>
                  </Border>
                  <Border Style="{StaticResource Card}">
                    <StackPanel><TextBlock Text="Busiest apps right now" Style="{StaticResource CardTitle}"/><StackPanel Name="TopPanel"><TextBlock Text="Measuring..." Style="{StaticResource Label}"/></StackPanel></StackPanel>
                  </Border>
                </StackPanel>
              </Grid>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 1 Tweaks -->
        <TabItem>
          <DockPanel>
            <StackPanel DockPanel.Dock="Top" Margin="0,0,14,6">
              <DockPanel Margin="0,0,0,10">
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                  <CheckBox Name="ShowSafe" Content="Safe" IsChecked="True" Margin="16,0,0,0"/>
                  <CheckBox Name="ShowModerate" Content="Moderate" IsChecked="True" Margin="16,0,0,0"/>
                  <CheckBox Name="ShowAdvanced" Content="Advanced" IsChecked="True" Margin="16,0,0,0"/>
                </StackPanel>
                <Grid HorizontalAlignment="Left" Width="380" VerticalAlignment="Center">
                  <TextBox Name="TweakSearch" Height="34" VerticalContentAlignment="Center"/>
                  <TextBlock Name="TweakSearchHint" Text="Search tweaks" Foreground="#9A9A95" Margin="12,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
                </Grid>
              </DockPanel>
              <WrapPanel Name="CategoryChips" Margin="0,0,0,6"/>
              <WrapPanel>
                <Button Name="ApplyRecommendedBtn" Content="Turn on recommended" Style="{StaticResource Primary}"/>
                <TextBlock Name="TweakCount" VerticalAlignment="Center" Style="{StaticResource Label}" FontSize="13" Margin="6,0,0,8"
                           Text="Flip a switch to turn a tweak on. Flip it back to undo it."/>
              </WrapPanel>
            </StackPanel>
            <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0"><StackPanel Name="TweakPanel"/></ScrollViewer>
          </DockPanel>
        </TabItem>

        <!-- 2 Debloat -->
        <TabItem>
          <DockPanel>
            <WrapPanel DockPanel.Dock="Top" Margin="0,0,14,6">
              <Button Name="RefreshAppxBtn" Content="Refresh"/>
              <Button Name="SelectSafeBloatBtn" Content="Select safe to remove"/>
              <Button Name="RemoveBloatBtn" Content="Remove selected" Style="{StaticResource Primary}"/>
              <Button Name="ReinstallBloatBtn" Content="Reinstall selected"/>
              <CheckBox Name="DeprovisionCheck" Content="Also remove for new user accounts" Margin="8,8,0,8"/>
            </WrapPanel>
            <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0"><StackPanel Name="BloatPanel"/></ScrollViewer>
          </DockPanel>
        </TabItem>

        <!-- 3 Apps -->
        <TabItem>
          <DockPanel>
            <StackPanel DockPanel.Dock="Top" Margin="0,0,14,6">
              <TextBlock Name="WingetNote" TextWrapping="Wrap" Style="{StaticResource Label}" FontSize="13" Margin="0,0,0,10" Visibility="Collapsed"/>
              <Grid Width="380" HorizontalAlignment="Left" Margin="0,0,0,10">
                <TextBox Name="AppSearch" Height="34" VerticalContentAlignment="Center"/>
                <TextBlock Name="AppSearchHint" Text="Search apps" Foreground="#9A9A95" Margin="12,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
              </Grid>
              <WrapPanel>
                <Button Name="CheckInstalledBtn" Content="Check what's installed"/>
                <Button Name="InstallAppsBtn" Content="Install selected" Style="{StaticResource Primary}"/>
                <Button Name="UninstallAppsBtn" Content="Uninstall selected"/>
                <Button Name="UpgradeAllBtn" Content="Update all apps"/>
                <Button Name="ClearAppsBtn" Content="Clear selection"/>
              </WrapPanel>
            </StackPanel>
            <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0"><StackPanel Name="AppPanel"/></ScrollViewer>
          </DockPanel>
        </TabItem>

        <!-- 4 Game Boost -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0">
            <StackPanel>
              <Border Name="BoostHero" Style="{StaticResource Card}" Padding="22,20" BorderBrush="#E2E2DE">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <Border Name="BoostBadge" Width="56" Height="56" CornerRadius="28" Background="#EDEDEA" VerticalAlignment="Center">
                    <TextBlock Name="BoostBadgeIcon" Text="&#xE7FC;" FontFamily="Segoe MDL2 Assets" FontSize="24" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                  </Border>
                  <StackPanel Grid.Column="1" Margin="18,0,12,0" VerticalAlignment="Center">
                    <TextBlock Name="BoostStatus" Text="Off" FontSize="20" FontWeight="SemiBold"/>
                    <TextBlock Name="BoostSub" Style="{StaticResource Label}" FontSize="13" TextWrapping="Wrap" Margin="0,3,0,0"
                               Text="Turn it on and leave WhyWeTweakin open (minimized is fine). It spots your game, gives it the PC's attention, and puts everything back when you close it."/>
                  </StackPanel>
                  <Button Grid.Column="2" Name="BoostToggleBtn" Content="Turn on" Style="{StaticResource Primary}" Padding="26,11" FontSize="14" Margin="0" VerticalAlignment="Center"/>
                </Grid>
              </Border>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel>
                  <Border Style="{StaticResource Card}">
                    <StackPanel>
                      <TextBlock Text="Right now" Style="{StaticResource CardTitle}"/>
                      <StackPanel Name="BoostNowPanel"/>
                    </StackPanel>
                  </Border>
                  <Border Style="{StaticResource Card}">
                    <StackPanel>
                      <DockPanel Margin="0,0,0,10">
                        <Button DockPanel.Dock="Right" Name="BoostForgetBtn" Content="Forget" Padding="10,4" Margin="0"/>
                        <TextBlock Text="What it has learned" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                      </DockPanel>
                      <TextBlock Name="BoostLearnedText" Style="{StaticResource Label}" FontSize="13" TextWrapping="Wrap"/>
                    </StackPanel>
                  </Border>
                  <Border Style="{StaticResource Card}">
                    <StackPanel>
                      <TextBlock Text="Recent sessions" Style="{StaticResource CardTitle}"/>
                      <StackPanel Name="BoostHistoryPanel"/>
                    </StackPanel>
                  </Border>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <Border Style="{StaticResource Card}">
                    <StackPanel>
                      <TextBlock Text="While a game is running" Style="{StaticResource CardTitle}"/>
                      <CheckBox Name="BoostPriority" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Give the game High CPU priority (skipped when its anti-cheat doesn't allow it)."/></CheckBox>
                      <CheckBox Name="BoostBackground" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Lower apps that keep using the CPU in the background. Voice chat, music, recording, overlays, launchers and anti-cheat are never touched."/></CheckBox>
                      <CheckBox Name="BoostLearn" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Learn which apps slow each game down, and lower them the moment that game starts next time."/></CheckBox>
                      <CheckBox Name="BoostPower" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Switch to a high-performance power plan, and back to yours afterwards."/></CheckBox>
                      <CheckBox Name="BoostTimer" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Hold the system timer at 0.5 ms for steadier frame pacing."/></CheckBox>
                      <CheckBox Name="BoostStandby" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Clear standby memory when a game starts. Helps PCs with 16 GB of RAM or less."/></CheckBox>
                      <TextBlock Text="Extra games" FontSize="14" FontWeight="SemiBold" Margin="0,14,0,4"/>
                      <TextBlock TextWrapping="Wrap" Style="{StaticResource Label}" Text="Games are found in your Steam, Epic, Xbox, EA, Ubisoft, GOG, Battle.net and Riot folders. For others, type their .exe names separated by commas, for example: javaw.exe, osu!.exe"/>
                      <TextBox Name="BoostCustom" Margin="0,8,0,0"/>
                    </StackPanel>
                  </Border>
                  <Border Style="{StaticResource Card}">
                    <StackPanel>
                      <TextBlock Text="Autopilot" Style="{StaticResource CardTitle}"/>
                      <CheckBox Name="BoostAutoOn" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Turn Game Boost on by itself whenever WhyWeTweakin opens."/></CheckBox>
                      <CheckBox Name="BoostSignIn" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Start WhyWeTweakin in the system tray when I sign in to Windows, without an admin prompt."/></CheckBox>
                      <TextBlock Name="BoostSignInNote" Style="{StaticResource Label}" TextWrapping="Wrap" Margin="28,2,0,0"/>
                    </StackPanel>
                  </Border>
                </StackPanel>
              </Grid>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 5 Startup -->
        <TabItem>
          <DockPanel Margin="0,0,14,14">
            <WrapPanel DockPanel.Dock="Top" Margin="0,0,0,6">
              <Button Name="RefreshStartupBtn" Content="Refresh"/>
              <Button Name="DisableStartupBtn" Content="Disable selected" Style="{StaticResource Primary}"/>
              <Button Name="EnableStartupBtn" Content="Enable selected"/>
              <Button Name="OpenStartupLocationBtn" Content="Open file location"/>
              <Button Name="TaskManagerBtn" Content="Open Task Manager"/>
            </WrapPanel>
            <Border CornerRadius="12" Background="#FFFFFF" BorderBrush="#E2E2DE" BorderThickness="1" Padding="2">
              <ListView Name="StartupList" Background="Transparent" Foreground="#111111" BorderThickness="0" SelectionMode="Extended">
                <ListView.View>
                  <GridView>
                    <GridViewColumn Header="Name" Width="230" DisplayMemberBinding="{Binding Name}"/>
                    <GridViewColumn Header="Status" Width="90" DisplayMemberBinding="{Binding Status}"/>
                    <GridViewColumn Header="Type" Width="120" DisplayMemberBinding="{Binding Kind}"/>
                    <GridViewColumn Header="Scope" Width="130" DisplayMemberBinding="{Binding Scope}"/>
                    <GridViewColumn Header="Command" Width="460" DisplayMemberBinding="{Binding Command}"/>
                  </GridView>
                </ListView.View>
              </ListView>
            </Border>
          </DockPanel>
        </TabItem>

        <!-- 6 Settings -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0">
            <StackPanel MaxWidth="820" HorizontalAlignment="Left">
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="Updates" Style="{StaticResource CardTitle}"/>
                  <CheckBox Name="SettingCheckUpdates" Margin="0,2,0,12"><TextBlock TextWrapping="Wrap" Text="Check for a new version when WhyWeTweakin opens. You always choose whether to update."/></CheckBox>
                  <WrapPanel>
                    <Button Name="CheckUpdatesBtn" Content="Check now"/>
                    <TextBlock Name="UpdateStatusText" Style="{StaticResource Label}" FontSize="13" VerticalAlignment="Center" Margin="6,0,0,8"/>
                  </WrapPanel>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="Appearance" Style="{StaticResource CardTitle}"/>
                  <WrapPanel Margin="0,2,0,4">
                    <RadioButton Name="ThemeSystem" Style="{StaticResource Chip}" GroupName="Theme" Content="Follow Windows"/>
                    <RadioButton Name="ThemeLight" Style="{StaticResource Chip}" GroupName="Theme" Content="Light"/>
                    <RadioButton Name="ThemeDark" Style="{StaticResource Chip}" GroupName="Theme" Content="Dark"/>
                  </WrapPanel>
                  <TextBlock Name="ThemeNote" Style="{StaticResource Label}" FontSize="12.5" TextWrapping="Wrap" Text="WhyWeTweakin reopens to switch the theme."/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="System tray" Style="{StaticResource CardTitle}"/>
                  <CheckBox Name="SettingTray" Margin="0,2,0,4"><TextBlock TextWrapping="Wrap" Text="Keep WhyWeTweakin in the system tray when I close or minimize the window. In the tray it pauses the live graphs and uses almost no CPU, and Game Boost keeps working. Right-click the tray icon to exit."/></CheckBox>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="Your data" Style="{StaticResource CardTitle}"/>
                  <TextBlock Name="DataDirText" Style="{StaticResource Label}" FontSize="13" TextWrapping="Wrap" Margin="0,0,0,10"/>
                  <WrapPanel>
                    <Button Name="OpenDataBtn" Content="Open folder"/>
                    <Button Name="ToggleLogBtn" Content="Show activity log"/>
                  </WrapPanel>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="About" Style="{StaticResource CardTitle}"/>
                  <TextBlock Name="AboutText" Style="{StaticResource Label}" FontSize="13" TextWrapping="Wrap" Margin="0,0,0,10"/>
                  <WrapPanel><Button Name="OpenRepoBtn" Content="Project page"/><Button Name="OpenTweakListBtn" Content="Full tweak list"/></WrapPanel>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 7 Cleaner -->
        <TabItem>
          <DockPanel>
            <Border DockPanel.Dock="Top" Style="{StaticResource Card}" Margin="0,0,14,6">
              <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                  <Button Name="CleanScanBtn" Content="Scan again" Margin="0,0,8,0"/>
                  <Button Name="CleanRunBtn" Content="Clean selected" Style="{StaticResource Primary}" Margin="0"/>
                </StackPanel>
                <StackPanel VerticalAlignment="Center">
                  <TextBlock Name="CleanTotal" Text="--" FontSize="28" FontWeight="Bold" FontFamily="Cascadia Mono, Consolas"/>
                  <TextBlock Name="CleanSummary" Style="{StaticResource Label}" FontSize="13" TextWrapping="Wrap" Text="Scanning shows how much space each item takes."/>
                </StackPanel>
              </DockPanel>
            </Border>
            <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0"><StackPanel Name="CleanPanel"/></ScrollViewer>
          </DockPanel>
        </TabItem>

        <!-- 8 Diagnostics -->
        <TabItem>
          <DockPanel>
            <Border DockPanel.Dock="Top" Style="{StaticResource Card}" Margin="0,0,14,6">
              <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                  <Button Name="DiagSaveBtn" Content="Save report" Margin="0,0,8,0" IsEnabled="False"/>
                  <Button Name="DiagRunBtn" Content="Run checks" Style="{StaticResource Primary}" Margin="0"/>
                </StackPanel>
                <StackPanel VerticalAlignment="Center">
                  <TextBlock Name="DiagHeadline" Text="Not checked yet" FontSize="22" FontWeight="Bold" FontFamily="Cascadia Mono, Consolas"/>
                  <TextBlock Name="DiagSummary" Style="{StaticResource Label}" FontSize="13" TextWrapping="Wrap" Text="Checks drives, drivers, crashes, updates, security and network. Nothing is changed."/>
                </StackPanel>
              </DockPanel>
            </Border>
            <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,14,0">
              <StackPanel>
                <StackPanel Name="DiagPanel"/>
                <Border Style="{StaticResource Card}" Margin="0,16,0,14">
                  <StackPanel>
                    <TextBlock Text="Repair tools" Style="{StaticResource CardTitle}"/>
                    <TextBlock Style="{StaticResource Label}" FontSize="12.5" TextWrapping="Wrap" Margin="0,0,0,10"
                               Text="Tools built into Windows. The first three run in the background and write their progress to the activity log; you can keep using the PC."/>
                    <WrapPanel>
                      <Button Name="ToolSfcBtn" Content="Check system files" ToolTip="sfc /scannow: finds and repairs damaged Windows files."/>
                      <Button Name="ToolDismBtn" Content="Repair Windows image" ToolTip="DISM /RestoreHealth: repairs the store that system file checks repair from. Run it if Check system files can't fix something."/>
                      <Button Name="ToolChkdskBtn" Content="Scan drive for errors" ToolTip="chkdsk /scan: checks the Windows drive's file system while you work."/>
                      <Button Name="ToolMemBtn" Content="Memory test" ToolTip="Windows Memory Diagnostic: tests your RAM after a restart."/>
                      <Button Name="ToolBatteryBtn" Content="Battery report" ToolTip="powercfg /batteryreport: battery wear and usage history."/>
                      <Button Name="ToolReliabilityBtn" Content="Reliability history" ToolTip="Windows' timeline of crashes, failed updates and installs."/>
                    </WrapPanel>
                  </StackPanel>
                </Border>
              </StackPanel>
            </ScrollViewer>
          </DockPanel>
        </TabItem>
      </TabControl>

      <Border Grid.Row="4" Background="#FFFFFF" BorderBrush="#E2E2DE" BorderThickness="0,1,0,0">
        <DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="32,7,32,7">
            <Button DockPanel.Dock="Right" Name="ActivityToggle" Content="Show activity" Style="{StaticResource Side}" Padding="10,3" Margin="0"/>
            <TextBlock Text="&#xE9D9;" FontFamily="Segoe MDL2 Assets" Foreground="#9A9A95" VerticalAlignment="Center" Margin="0,0,10,0"/>
            <TextBlock Name="LastLogText" Foreground="#6B6B66" FontSize="12" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
          <TextBox Name="LogBox" Visibility="Collapsed" Height="160" IsReadOnly="True" BorderThickness="0" Background="#F3F3F0" Foreground="#333333"
                   FontFamily="Consolas" FontSize="12" Margin="24,0,24,10" VerticalScrollBarVisibility="Auto" TextWrapping="Wrap"/>
        </DockPanel>
      </Border>
    </Grid>
  </Grid>
  </Border>
</Window>
'@

# Colour themes. The window is designed in light colours; dark mode swaps each colour for its partner here.
# #FEFEFE marks text and icons drawn on the black accent, so they turn dark when the accent turns light.
$script:WwtDarkColors = @{
    '#111111' = '#F2F2EF'; '#FEFEFE' = '#111111'; '#FFFFFF' = '#1B1B1F'; '#E6FFFFFF' = '#E61B1B1F'; '#F0FFFFFF' = '#F01F1F24'
    '#F3F3F0' = '#0F0F11'; '#D9D9D4' = '#2A2A2F'; '#6B6B66' = '#9C9C97'; '#9A9A95' = '#6E6E69'; '#3A3A37' = '#CFCFCA'; '#333333' = '#D0D0CB'
    '#E2E2DE' = '#2C2C31'; '#EDEDEA' = '#2A2A2F'; '#ECECE8' = '#26262B'; '#E6E6E2' = '#2D2D32'; '#E4E4E0' = '#323237'
    '#C8C8C3' = '#4A4A50'; '#B5B5B0' = '#5C5C62'; '#DADAD5' = '#36363C'; '#D5D5D0' = '#38383E'; '#D0D0CB' = '#3E3E44'
    '#2E2E2B' = '#D6D6D1'; '#66FEFEFE' = '#66111111'; '#FFF3D6' = '#3A2E12'
    '#DCF3E3' = '#14301F'; '#15803D' = '#4ADE80'; '#FBEFD3' = '#36290E'; '#A16207' = '#FBBF24'; '#FBE1DE' = '#3B1714'; '#B42318' = '#F87171'
    '#16A34A' = '#22C55E'; '#2F6BFF' = '#6B95FF'; '#8B5CF6' = '#A78BFA'
}
$script:WwtDark = $false

function Get-WwtSystemDark {
    try { return ((Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) } catch { return $false }
}

function Set-WwtTheme {
    # Theme is 'System' (follow Windows), 'Light' or 'Dark'. WWT_THEME overrides it (used by the tests).
    param([string]$Theme)
    if ($env:WWT_THEME) { $Theme = $env:WWT_THEME }
    if ($Theme -eq 'Dark') { $script:WwtDark = $true }
    elseif ($Theme -eq 'Light') { $script:WwtDark = $false }
    else { $script:WwtDark = Get-WwtSystemDark }
}

function Convert-WwtThemeText {
    param([string]$Text)
    if (-not $script:WwtDark) { return $Text }
    $map = $script:WwtDarkColors
    return [regex]::Replace($Text, '#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?\b', { param($m) $k = $m.Value.ToUpperInvariant(); if ($map.ContainsKey($k)) { $map[$k] } else { $m.Value } })
}

function New-WwtBrush { param([string]$Hex) return (New-Object System.Windows.Media.BrushConverter).ConvertFromString((Convert-WwtThemeText $Hex)) }

$script:RiskColors = @{ safe = '#DCF3E3'; moderate = '#FBEFD3'; advanced = '#FBE1DE' }
$script:RiskText = @{ safe = '#15803D'; moderate = '#A16207'; advanced = '#B42318' }
$script:RiskLabels = @{ safe = 'Safe'; moderate = 'Moderate'; advanced = 'Advanced' }
$script:RiskOrder = @{ safe = 0; moderate = 1; advanced = 2 }
$script:PageInfo = @(
    @{ Nav = 'NavHome'; Title = 'Home'; Sub = 'How your PC is doing right now.' },
    @{ Nav = 'NavTweaks'; Title = 'Tweaks'; Sub = 'Performance, privacy, gaming and interface settings. Every one can be undone.' },
    @{ Nav = 'NavDebloat'; Title = 'Debloat'; Sub = 'Remove built-in Store apps. Apps with a Store link can be put back with Reinstall.' },
    @{ Nav = 'NavApps'; Title = 'Install apps'; Sub = 'Install, update or remove common apps with winget, using the official packages.' },
    @{ Nav = 'NavBoost'; Title = 'Game Boost'; Sub = 'An automatic game mode that learns what slows your games down.' },
    @{ Nav = 'NavStartup'; Title = 'Startup apps'; Sub = 'Programs that start when you sign in. Disabling uses the same switch as Task Manager.' },
    @{ Nav = 'NavSettings'; Title = 'Settings'; Sub = 'Updates, your data, and about.' },
    @{ Nav = 'NavCleaner'; Title = 'Cleaner'; Sub = 'Free up space: temporary files, caches, crash dumps and more. Tick what to clean.' },
    @{ Nav = 'NavDiag'; Title = 'Diagnostics'; Sub = 'A health check of your PC, with what to do about anything it finds.' }
)

function New-WwtPill {
    param([string]$Text, [string]$Color, [string]$Foreground = '#3A3A37')
    $b = New-Object System.Windows.Controls.Border
    $b.Background = New-WwtBrush $Color
    $b.CornerRadius = New-Object System.Windows.CornerRadius 9
    $b.Padding = New-Object System.Windows.Thickness 8, 1, 8, 2
    $b.Margin = New-Object System.Windows.Thickness 8, 0, 0, 0
    $b.VerticalAlignment = 'Center'
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text; $tb.FontSize = 11; $tb.Foreground = New-WwtBrush $Foreground
    $b.Child = $tb
    return $b
}

function New-WwtRiskPill { param([string]$Risk) return (New-WwtPill $script:RiskLabels[$Risk] $script:RiskColors[$Risk] $script:RiskText[$Risk]) }

function New-WwtText {
    param([string]$Text, [string]$Color = '#111111', [double]$Size = 13, [string]$Weight = 'Normal')
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text; $tb.Foreground = New-WwtBrush $Color; $tb.FontSize = $Size; $tb.FontWeight = $Weight
    $tb.TextWrapping = 'Wrap'
    return $tb
}

function New-WwtRow {
    param([string]$Title, [string]$Description, [object[]]$Pills)
    $check = New-Object System.Windows.Controls.CheckBox
    $stack = New-Object System.Windows.Controls.StackPanel
    $head = New-Object System.Windows.Controls.WrapPanel
    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $Title; $name.FontWeight = 'SemiBold'; $name.FontSize = 13.5
    [void]$head.Children.Add($name)
    foreach ($p in $Pills) { if ($p) { [void]$head.Children.Add($p) } }
    $status = New-Object System.Windows.Controls.TextBlock
    $status.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
    $status.Foreground = New-WwtBrush '#15803D'; $status.FontSize = 12; $status.VerticalAlignment = 'Center'
    [void]$head.Children.Add($status)
    [void]$stack.Children.Add($head)
    if ($Description) {
        $desc = New-WwtText $Description '#6B6B66' 12.5
        $desc.Margin = New-Object System.Windows.Thickness 0, 3, 0, 0
        [void]$stack.Children.Add($desc)
    }
    $check.Content = $stack
    $border = New-Object System.Windows.Controls.Border
    $border.Style = $script:ui.Window.FindResource('Row')
    $border.Child = $check
    return @{ Border = $border; Check = $check; Status = $status; Name = $name }
}

function New-WwtTweakRow {
    param([string]$Title, [string]$Description, [object[]]$Pills, [switch]$Action)
    $grid = New-Object System.Windows.Controls.Grid
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
    $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)
    $stack = New-Object System.Windows.Controls.StackPanel
    $head = New-Object System.Windows.Controls.WrapPanel
    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $Title; $name.FontWeight = 'SemiBold'; $name.FontSize = 13.5
    [void]$head.Children.Add($name)
    foreach ($p in $Pills) { if ($p) { [void]$head.Children.Add($p) } }
    $status = New-Object System.Windows.Controls.TextBlock
    $status.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
    $status.Foreground = New-WwtBrush '#2F6BFF'; $status.FontSize = 12; $status.VerticalAlignment = 'Center'
    [void]$head.Children.Add($status)
    [void]$stack.Children.Add($head)
    if ($Description) {
        $desc = New-WwtText $Description '#6B6B66' 12.5
        $desc.Margin = New-Object System.Windows.Thickness 0, 3, 0, 0
        [void]$stack.Children.Add($desc)
    }
    [void]$grid.Children.Add($stack)
    if ($Action) {
        $ctl = New-Object System.Windows.Controls.Button
        $ctl.Content = 'Run'
        $ctl.Padding = New-Object System.Windows.Thickness 16, 5, 16, 5
        $ctl.Margin = New-Object System.Windows.Thickness 16, 0, 0, 0
        $ctl.VerticalAlignment = 'Center'
    } else {
        $ctl = New-Object System.Windows.Controls.CheckBox
        $ctl.Style = $script:ui.Window.FindResource('Switch')
        $ctl.Margin = New-Object System.Windows.Thickness 16, 0, 0, 0
    }
    [System.Windows.Controls.Grid]::SetColumn($ctl, 1)
    [void]$grid.Children.Add($ctl)
    $border = New-Object System.Windows.Controls.Border
    $border.Style = $script:ui.Window.FindResource('Row')
    $border.Child = $grid
    return @{ Border = $border; Control = $ctl; StatusText = $status; Status = '' }
}

function New-WwtHeader {
    param([string]$Text, [string]$Sub)
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness 2, 16, 0, 8
    $h = New-WwtText $Text '#111111' 15 'Bold'
    $h.FontFamily = New-Object System.Windows.Media.FontFamily 'Cascadia Mono, Consolas'
    [void]$sp.Children.Add($h)
    if ($Sub) { [void]$sp.Children.Add((New-WwtText $Sub '#6B6B66' 12.5)) }
    return $sp
}

function New-WwtKeyValue {
    param([string]$Key, [string]$Value)
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = New-Object System.Windows.Thickness 0, 0, 0, 8
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength 120
    $c2 = New-Object System.Windows.Controls.ColumnDefinition
    $g.ColumnDefinitions.Add($c1); $g.ColumnDefinitions.Add($c2)
    $k = New-WwtText $Key '#6B6B66' 13
    $v = New-WwtText $Value '#111111' 13
    [System.Windows.Controls.Grid]::SetColumn($v, 1)
    [void]$g.Children.Add($k); [void]$g.Children.Add($v)
    return $g
}

function New-WwtMeter {
    param([double]$Value, [string]$Color)
    $bar = New-Object System.Windows.Controls.ProgressBar
    $bar.Style = $script:ui.Window.FindResource('Meter')
    $bar.Value = $Value
    if ($Color) { $bar.Foreground = New-WwtBrush $Color }
    return $bar
}

function Format-WwtBytes {
    param([double]$Bytes, [int]$Digits = 1)
    $units = 'B', 'KB', 'MB', 'GB', 'TB'
    $i = 0
    while ($Bytes -ge 1024 -and $i -lt $units.Count - 1) { $Bytes /= 1024; $i++ }
    if ($i -eq 0) { return "$([int]$Bytes) B" }
    return ("{0:N$Digits} {1}" -f $Bytes, $units[$i])
}

# ---------------------------------------------------------------- system stats
function Initialize-WwtStats {
    if ('WwtStats' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WwtStats {
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    [StructLayout(LayoutKind.Sequential)]
    class MemoryStatus {
        public uint Length; public uint Load; public ulong TotalPhys; public ulong AvailPhys; public ulong TotalPage;
        public ulong AvailPage; public ulong TotalVirtual; public ulong AvailVirtual; public ulong AvailExtended;
        public MemoryStatus() { Length = (uint)Marshal.SizeOf(typeof(MemoryStatus)); }
    }
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx([In, Out] MemoryStatus status);
    [DllImport("kernel32.dll")] public static extern ulong GetTickCount64();
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
    public static int SetWindowAttribute(IntPtr hwnd, int attribute, int value) { return DwmSetWindowAttribute(hwnd, attribute, ref value, 4); }
    [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr process);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    // Hands unused memory back to Windows while the window is hidden.
    public static bool TrimMemory() { return EmptyWorkingSet(GetCurrentProcess()); }
    static long lastIdle, lastKernel, lastUser;

    // Percent of CPU time used since the previous call (-1 on the first call).
    public static double Cpu() {
        long idle, kernel, user;
        if (!GetSystemTimes(out idle, out kernel, out user)) return -1;
        long di = idle - lastIdle, total = (kernel - lastKernel) + (user - lastUser);
        bool first = lastKernel == 0;
        lastIdle = idle; lastKernel = kernel; lastUser = user;
        if (first || total <= 0) return -1;
        return Math.Max(0, Math.Min(100, (total - di) * 100.0 / total));
    }

    // Total and available physical memory in bytes.
    public static ulong[] Memory() {
        MemoryStatus m = new MemoryStatus();
        if (!GlobalMemoryStatusEx(m)) return new ulong[] { 0, 0 };
        return new ulong[] { m.TotalPhys, m.AvailPhys };
    }
}
'@
}

# Hardware details. Runs in the background once, because the CIM queries take a second or two.
$script:HardwareWork = {
    $r = @{}
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        $caption = ($os.Caption -replace '^Microsoft\s+', '').Trim()
        if ([int]$os.BuildNumber -ge 22000) { $caption = $caption -replace 'Windows 10', 'Windows 11' }
        $r.Os = "$caption $($cv.DisplayVersion) (build $($os.BuildNumber).$($cv.UBR))"
    } catch { }
    try {
        $cpu = @(Get-CimInstance Win32_Processor)[0]
        $r.Cpu = ($cpu.Name -replace '\s+', ' ').Trim()
        $r.CpuCores = "$($cpu.NumberOfCores) cores, $($cpu.NumberOfLogicalProcessors) threads, up to $([math]::Round($cpu.MaxClockSpeed / 1000, 2)) GHz"
    } catch { }
    try {
        $sticks = @(Get-CimInstance Win32_PhysicalMemory)
        $total = ($sticks | Measure-Object Capacity -Sum).Sum
        $speed = ($sticks | ForEach-Object { if ($_.ConfiguredClockSpeed) { $_.ConfiguredClockSpeed } else { $_.Speed } } | Measure-Object -Maximum).Maximum
        $r.Ram = "$([math]::Round($total / 1GB)) GB ($($sticks.Count) module$(if ($sticks.Count -ne 1) { 's' }))$(if ($speed) { ", $speed MT/s" })"
    } catch { }
    try {
        $vram = @{}
        foreach ($k in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p -or -not $p.DriverDesc) { continue }
            $size = $p.'HardwareInformation.qwMemorySize'
            if (-not $size) { $m = $p.'HardwareInformation.MemorySize'; if ($m -is [byte[]]) { $size = [BitConverter]::ToUInt32($m, 0) } elseif ($m) { $size = [uint32]$m } }
            if ($size) { $vram[$p.DriverDesc] = [double]$size }
        }
        $r.Gpus = @(Get-CimInstance Win32_VideoController | ForEach-Object {
            $line = $_.Name
            if ($vram[$_.Name]) { $line += ", $([math]::Round($vram[$_.Name] / 1GB, 1)) GB" }
            $line
        })
        $r.Displays = @(Get-CimInstance Win32_VideoController | Where-Object { $_.CurrentHorizontalResolution } | ForEach-Object {
            "$($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution) at $($_.CurrentRefreshRate) Hz"
        })
    } catch { }
    try { $b = Get-CimInstance Win32_BaseBoard; $r.Board = "$($b.Manufacturer) $($b.Product)".Trim() } catch { }
    try {
        $r.Disks = @(Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId | ForEach-Object {
            $kind = [string]$_.MediaType
            if ($kind -eq 'Unspecified' -or -not $kind) { $kind = '' }
            "$($_.FriendlyName), $([math]::Round($_.Size / 1GB)) GB$(if ($kind) { " $kind" }) ($($_.BusType))"
        })
    } catch { }
    $r
}

# GPU load and the busiest processes, sampled every 2 seconds in the background.
$script:StatsWork = {
    $prevGpu = @{}
    $prevCpu = @{}
    $prevAt = $null
    $cores = [Environment]::ProcessorCount
    while ($WwtSync.StatsRun) {
        $out = @{}
        try {
            $engines = @{}
            foreach ($e in Get-CimInstance Win32_PerfRawData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop) {
                $old = $prevGpu[$e.Name]
                $prevGpu[$e.Name] = @($e.UtilizationPercentage, $e.Timestamp_Sys100NS)
                if (-not $old) { continue }
                $dt = [double]$e.Timestamp_Sys100NS - [double]$old[1]
                if ($dt -le 0) { continue }
                $key = $e.Name -replace '^pid_\d+_', ''
                $engines[$key] = [double]$engines[$key] + ([double]$e.UtilizationPercentage - [double]$old[0]) / $dt * 100
            }
            if ($engines.Count) { $out.Gpu = [math]::Min(100, [math]::Max(0, ($engines.Values | Measure-Object -Maximum).Maximum)) }
        } catch { $out.Gpu = $null }
        $now = Get-Date
        $rows = New-Object System.Collections.ArrayList
        $seen = @{}
        foreach ($p in Get-Process) {
            if ($p.Id -eq 0) { continue }
            $t = $null
            try { $t = $p.TotalProcessorTime.TotalMilliseconds } catch { continue }
            $seen[$p.Id] = $true
            $old = $prevCpu[$p.Id]
            $prevCpu[$p.Id] = $t
            if ($null -ne $old -and $prevAt) {
                $pct = ($t - $old) / ($now - $prevAt).TotalMilliseconds / $cores * 100
                [void]$rows.Add(@{ Name = $p.ProcessName; Cpu = $pct; Mem = $p.WorkingSet64 })
            }
        }
        foreach ($id in @($prevCpu.Keys)) { if (-not $seen[$id]) { $prevCpu.Remove($id) } }
        if ($prevAt) {
            $grouped = $rows | Group-Object { $_.Name } | ForEach-Object {
                @{ Name = $_.Name; Count = $_.Count; Cpu = ($_.Group | ForEach-Object { $_.Cpu } | Measure-Object -Sum).Sum; Mem = ($_.Group | ForEach-Object { $_.Mem } | Measure-Object -Sum).Sum }
            }
            $out.Top = @($grouped | Sort-Object { $_.Cpu }, { $_.Mem } -Descending | Select-Object -First 6)
        }
        $prevAt = $now
        $WwtSync.Stats = $out
        for ($i = 0; $i -lt 4 -and $WwtSync.StatsRun; $i++) { Start-Sleep -Milliseconds 500 }
    }
}

# ---------------------------------------------------------------- app settings, updates, sign-in task
function Get-WwtAppSettings {
    $s = @{ CheckUpdates = $true; SkipVersion = ''; Tray = $true; TrayTipShown = $false; Theme = 'System' }
    $file = Join-Path (Get-WwtDataDir) 'settings.json'
    if (Test-Path -LiteralPath $file) {
        try { $saved = ConvertTo-WwtHashtable ([IO.File]::ReadAllText($file) | ConvertFrom-Json); foreach ($k in @($saved.Keys)) { $s[$k] = $saved[$k] } } catch { }
    }
    return $s
}

function Save-WwtAppSettings {
    param([hashtable]$Settings)
    [IO.File]::WriteAllText((Join-Path (Get-WwtDataDir) 'settings.json'), ($Settings | ConvertTo-Json))
}

$script:WwtRepo = 'tacobellerontop-sudo/whywetweakin'
$script:UpdateWork = {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try {
        $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$($WwtArgs.Repo)/releases/latest" -Headers @{ 'User-Agent' = 'WhyWeTweakin'; Accept = 'application/vnd.github+json' } -TimeoutSec 15
        $exe = @($r.assets | Where-Object { $_.name -eq 'WhyWeTweakin.exe' })[0]
        @{ Tag = [string]$r.tag_name; Url = [string]$r.html_url; Download = [string]$exe.browser_download_url }
    } catch { @{ Error = $_.Exception.Message } }
}

# Downloads the new WhyWeTweakin.exe next to the running one. The swap happens in the window after this returns.
$script:UpdateDownloadWork = {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try {
        $target = "$($WwtArgs.Exe).download"
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', 'WhyWeTweakin')
        $wc.DownloadFile($WwtArgs.Url, $target)
        $bytes = [IO.File]::ReadAllBytes($target)
        if ($bytes.Length -lt 1024 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw 'The download is not a Windows program.' }
        @{ File = $target }
    } catch { @{ Error = $_.Exception.Message } }
}

$script:CleanWork = {
    $targets = Get-WwtCleanTargets
    if ($WwtArgs.Mode -eq 'Scan') {
        foreach ($t in $targets) { $m = Measure-WwtCleanTarget $t; @{ Id = $t.Id; Bytes = $m.Bytes; Files = $m.Files } }
        return
    }
    $total = 0.0
    foreach ($t in @($targets | Where-Object { $WwtArgs.Ids -contains $_.Id })) {
        $r = Clear-WwtCleanTarget $t
        $total += $r.Bytes
        $note = ''; if ($r.Skipped) { $note = ", $($r.Skipped) in use and skipped" }
        Write-WwtLog ("Cleaned {0}: {1:N1} MB, {2} files{3}." -f $t.Name, ($r.Bytes / 1MB), $r.Files, $note) 'OK'
        @{ Id = $t.Id; Bytes = $r.Bytes; Files = $r.Files }
    }
    Write-WwtLog ("Freed {0:N1} MB in total." -f ($total / 1MB)) 'OK'
}
$script:DiagWork = {
    Write-WwtLog 'Running diagnostics.'
    Get-WwtDiagnostics
}
$script:ToolWork = { [void](Invoke-WwtRepairTool $WwtArgs.Tool) }

function Test-WwtNewerVersion {
    param([string]$Tag)
    try { return ([version]($Tag.TrimStart('v', 'V')) -gt [version]$script:WwtVersion) } catch { return $false }
}

$script:SignInTaskPath = '\WhyWeTweakin\'
$script:SignInTaskName = 'Open at sign-in'

function Get-WwtLaunchCommand {
    # Only the installed app (WhyWeTweakin.exe) can open at sign-in. Prefer the copy in Program Files,
    # which only administrators can change, because the task runs it with administrator rights.
    if ($env:WWT_PROTECTED_EXE -and (Test-Path -LiteralPath $env:WWT_PROTECTED_EXE)) { return @{ Exe = $env:WWT_PROTECTED_EXE; Args = '-Minimized' } }
    if ($env:WWT_APP_EXE -and (Test-Path -LiteralPath $env:WWT_APP_EXE)) { return @{ Exe = $env:WWT_APP_EXE; Args = '-Minimized' } }
    return $null
}

function Test-WwtSignInTask {
    return [bool](Get-ScheduledTask -TaskPath $script:SignInTaskPath -TaskName $script:SignInTaskName -ErrorAction SilentlyContinue)
}

function Set-WwtSignInTask {
    param([bool]$Enabled)
    if (-not $Enabled) {
        Unregister-ScheduledTask -TaskPath $script:SignInTaskPath -TaskName $script:SignInTaskName -Confirm:$false -ErrorAction SilentlyContinue
        Write-WwtLog 'WhyWeTweakin will no longer open at sign-in.'
        return $true
    }
    $cmd = Get-WwtLaunchCommand
    if (-not $cmd) { Write-WwtLog 'Install WhyWeTweakin (or run it from a saved file) to open it at sign-in.' 'WARN'; return $false }
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute $cmd.Exe -Argument $cmd.Args
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskPath $script:SignInTaskPath -TaskName $script:SignInTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Write-WwtLog 'WhyWeTweakin will open minimized when you sign in.' 'OK'
    return $true
}

function Restart-WwtApp {
    # Opens a fresh copy (already elevated, so there is no prompt) and closes this one.
    if ($env:WWT_APP_EXE -and (Test-Path -LiteralPath $env:WWT_APP_EXE)) {
        Start-Process -FilePath $env:WWT_APP_EXE -WorkingDirectory (Split-Path -Parent $env:WWT_APP_EXE)
    } elseif ($PSCommandPath) {
        Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$PSCommandPath`"")
    } else { return }
    $script:ReallyExit = $true
    $script:ui.Window.Close()
}

function Show-WwtGui {
    $script:AppSettings = Get-WwtAppSettings
    Set-WwtTheme $script:AppSettings.Theme
    [xml]$xml = Convert-WwtThemeText $script:WwtXaml
    $window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xml))
    if ($env:WWT_APP_EXE -and (Test-Path -LiteralPath $env:WWT_APP_EXE)) {
        # Started from WhyWeTweakin.exe: use its icon for the window and taskbar.
        try {
            Add-Type -AssemblyName System.Drawing
            $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($env:WWT_APP_EXE)
            $window.Icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($ico.Handle, [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
        } catch { }
    }
    if ($Minimized) { $window.WindowState = 'Minimized' }
    $script:ui = @{ Window = $window }
    foreach ($n in $xml.SelectNodes('//*[@Name]')) { $nm = $n.GetAttribute('Name'); $script:ui[$nm] = $window.FindName($nm) }
    $ui = $script:ui

    # Two rows of gauges when the window is narrow
    $window.Add_SizeChanged({ if ($script:ui.Window.ActualWidth -lt 1180) { $script:ui.TileGrid.Columns = 2 } else { $script:ui.TileGrid.Columns = 4 } })

    # Custom title bar
    $ui.MinBtn.Add_Click({ $script:ui.Window.WindowState = 'Minimized' })
    $ui.MaxBtn.Add_Click({ if ($script:ui.Window.WindowState -eq 'Maximized') { $script:ui.Window.WindowState = 'Normal' } else { $script:ui.Window.WindowState = 'Maximized' } })
    $ui.CloseBtn.Add_Click({ $script:ui.Window.Close() })
    $window.Add_StateChanged({
        $u = $script:ui
        if ($u.Window.WindowState -eq 'Maximized') {
            # A borderless window covers the screen edge by the resize border when maximized; pad it back in.
            $u.WindowFrame.BorderThickness = New-Object System.Windows.Thickness 0
            $u.WindowFrame.Margin = New-Object System.Windows.Thickness 7
            $u.MaxBtn.Content = [string][char]0xE923; $u.MaxBtn.ToolTip = 'Restore'
        } else {
            $u.WindowFrame.BorderThickness = New-Object System.Windows.Thickness 1
            $u.WindowFrame.Margin = New-Object System.Windows.Thickness 0
            $u.MaxBtn.Content = [string][char]0xE922; $u.MaxBtn.ToolTip = 'Maximize'
        }
    })
    $window.Add_SourceInitialized({
        # Windows 11: rounded corners and a dark frame for the borderless window. Ignored on Windows 10.
        try {
            $h = (New-Object System.Windows.Interop.WindowInteropHelper $script:ui.Window).Handle
            [void][WwtStats]::SetWindowAttribute($h, 33, 2)
            [void][WwtStats]::SetWindowAttribute($h, 20, [int]$script:WwtDark)
        } catch { }
    })
    $ui.VersionText.Text = "Version $script:WwtVersion"
    $ui.DataDirText.Text = "Undo data, settings and a log are kept in $(Get-WwtDataDir). Keep this folder: it is how WhyWeTweakin puts your settings back."
    $ui.AboutText.Text = "WhyWeTweakin $script:WwtVersion. $($script:AllTweaks.Count) tweaks, $(@($script:DebloatConfig.packages).Count) removable Store apps and $(@($script:AppConfig.apps).Count) apps to install. The tweak list was gathered from Chris Titus Tech's WinUtil and FrozenTweaks. WhyWeTweakin is independent and not affiliated with either."

    $global:WwtSync = [hashtable]::Synchronized(@{ Log = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'; StatsRun = $true })
    $script:Job = $null
    $script:Background = New-Object System.Collections.ArrayList
    $script:ActionButtons = @('RestorePointBtn', 'UndoAllBtn', 'ApplyRecommendedBtn', 'QuickRecommendedBtn', 'RefreshAppxBtn', 'RemoveBloatBtn',
        'ReinstallBloatBtn', 'CheckInstalledBtn', 'InstallAppsBtn', 'UninstallAppsBtn', 'UpgradeAllBtn', 'RefreshStartupBtn',
        'DisableStartupBtn', 'EnableStartupBtn', 'QuickCleanBtn', 'QuickRestoreBtn',
        'CleanScanBtn', 'CleanRunBtn', 'DiagRunBtn', 'ToolSfcBtn', 'ToolDismBtn', 'ToolChkdskBtn') | ForEach-Object { $ui[$_] }

    # ------------------------------------------------------------ navigation
    function script:Set-WwtPage {
        param([int]$Index)
        $info = $script:PageInfo[$Index]
        $script:ui.Tabs.SelectedIndex = $Index
        $script:ui.PageTitle.Text = $info.Title
        $script:ui.PageSub.Text = $info.Sub
        if (-not $script:ui[$info.Nav].IsChecked) { $script:ui[$info.Nav].IsChecked = $true }
        # The cleaner and diagnostics pages scan the first time you open them.
        if (-not $env:WWT_SCREENSHOT -and -not $script:Job) {
            if ($Index -eq 7 -and -not $script:CleanScanned) { Start-WwtCleanScan }
            elseif ($Index -eq 8 -and -not @($script:DiagResults).Count) { Start-WwtDiagnostics }
        }
    }
    for ($i = 0; $i -lt $script:PageInfo.Count; $i++) {
        $nav = $ui[$script:PageInfo[$i].Nav]
        $nav.Add_Checked({ param($s, $e) for ($j = 0; $j -lt $script:PageInfo.Count; $j++) { if ($script:ui[$script:PageInfo[$j].Nav] -eq $s) { Set-WwtPage $j } } })
    }
    Set-WwtPage 0

    function script:Set-WwtLogVisible {
        param([bool]$Visible)
        if ($Visible) { $script:ui.LogBox.Visibility = 'Visible'; $script:ui.ActivityToggle.Content = 'Hide activity'; $script:ui.ToggleLogBtn.Content = 'Hide activity log' }
        else { $script:ui.LogBox.Visibility = 'Collapsed'; $script:ui.ActivityToggle.Content = 'Show activity'; $script:ui.ToggleLogBtn.Content = 'Show activity log' }
    }
    $ui.ActivityToggle.Add_Click({ Set-WwtLogVisible ($script:ui.LogBox.Visibility -ne 'Visible') })
    $ui.ToggleLogBtn.Add_Click({ Set-WwtLogVisible ($script:ui.LogBox.Visibility -ne 'Visible') })

    # ------------------------------------------------------------ background jobs
    function script:New-WwtRunspace {
        param([scriptblock]$Work, [hashtable]$Arguments, [switch]$Engine)
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'STA'
        $rs.Open()
        $rs.SessionStateProxy.SetVariable('WwtSync', $global:WwtSync)
        $rs.SessionStateProxy.SetVariable('WwtEngineText', $script:WwtEngine.ToString())
        $rs.SessionStateProxy.SetVariable('WwtArgs', $Arguments)
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        $text = $Work.ToString()
        if ($Engine) { $text = ". ([scriptblock]::Create(`$WwtEngineText))`n" + $text }
        [void]$ps.AddScript($text)
        return @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke() }
    }

    # One task at a time for anything that changes the PC; the buttons are disabled meanwhile.
    function script:Start-WwtJob {
        param([string]$Title, [scriptblock]$Work, [hashtable]$Arguments, [scriptblock]$OnDone)
        if ($script:Job) { [void][System.Windows.MessageBox]::Show('Please wait for the current task to finish.', 'WhyWeTweakin'); return }
        foreach ($b in @($script:ActionButtons) + @($script:TweakToggles)) { $b.IsEnabled = $false }
        $script:ui.BusyText.Text = $Title
        $script:ui.BusyPill.Visibility = 'Visible'
        $script:Job = New-WwtRunspace -Work $Work -Arguments $Arguments -Engine
        $script:Job.OnDone = $OnDone
    }

    # Read-only work (hardware details, update check) that can run alongside anything else.
    function script:Start-WwtBackground {
        param([scriptblock]$Work, [hashtable]$Arguments, [scriptblock]$OnDone)
        $b = New-WwtRunspace -Work $Work -Arguments $Arguments
        $b.OnDone = $OnDone
        [void]$script:Background.Add($b)
    }

    function script:Complete-WwtRunspace {
        param($Item)
        $result = $null
        try { $result = $Item.PS.EndInvoke($Item.Handle) } catch { Write-WwtLog $_.Exception.Message 'ERROR' }
        foreach ($e in $Item.PS.Streams.Error) { Write-WwtLog "$e" 'ERROR' }
        $Item.PS.Dispose(); $Item.RS.Close()
        if ($Item.OnDone) { try { & $Item.OnDone $result } catch { $global:WwtSync.Log.Enqueue("[error] $($_.Exception.Message)") } }
    }

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $timer.Add_Tick({
        $line = $null
        $last = $null
        $sb = New-Object System.Text.StringBuilder
        while ($global:WwtSync.Log.TryDequeue([ref]$line)) { [void]$sb.AppendLine($line); $last = $line }
        if ($sb.Length) { $script:ui.LogBox.AppendText($sb.ToString()); $script:ui.LogBox.ScrollToEnd(); $script:ui.LastLogText.Text = $last }
        $job = $script:Job
        if ($job -and $job.Handle.IsCompleted) {
            $script:Job = $null
            foreach ($b in @($script:ActionButtons) + @($script:TweakToggles)) { $b.IsEnabled = $true }
            $script:ui.BusyPill.Visibility = 'Collapsed'
            Complete-WwtRunspace $job
        }
        foreach ($b in @($script:Background)) {
            if ($b.Handle.IsCompleted) { $script:Background.Remove($b); Complete-WwtRunspace $b }
        }
    })
    $timer.Start()

    # ------------------------------------------------------------ home: live stats
    Initialize-WwtStats
    $script:History = @{ Cpu = New-Object System.Collections.ArrayList; Mem = New-Object System.Collections.ArrayList; Gpu = New-Object System.Collections.ArrayList; Net = New-Object System.Collections.ArrayList }
    $script:NetPrev = $null
    $ui.PcName.Text = $env:COMPUTERNAME
    $ui.CpuSub.Text = "$([Environment]::ProcessorCount) threads"

    function script:Add-WwtSample {
        param([string]$Key, [double]$Value)
        $list = $script:History[$Key]
        [void]$list.Add($Value)
        while ($list.Count -gt 60) { $list.RemoveAt(0) }
    }

    function script:Update-WwtChart {
        param([string]$Key, $Canvas, $Line, [double]$Max = 100)
        $w = $Canvas.ActualWidth; $h = $Canvas.ActualHeight
        if ($w -le 0) { return }
        $vals = $script:History[$Key]
        $pts = New-Object System.Windows.Media.PointCollection
        $step = $w / 59
        $x = $w - ($vals.Count - 1) * $step
        foreach ($v in $vals) {
            $y = $h - 2 - [math]::Min(1, $v / $Max) * ($h - 4)
            $pts.Add((New-Object System.Windows.Point $x, $y))
            $x += $step
        }
        $Line.Points = $pts
    }

    function script:Get-WwtNetBytes {
        $rx = 0.0; $tx = 0.0
        foreach ($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($n.OperationalStatus -ne 'Up' -or $n.NetworkInterfaceType -eq 'Loopback' -or $n.NetworkInterfaceType -eq 'Tunnel') { continue }
            try { $st = $n.GetIPStatistics(); $rx += $st.BytesReceived; $tx += $st.BytesSent } catch { }
        }
        return @{ Rx = $rx; Tx = $tx; At = Get-Date }
    }

    function script:Set-WwtRing {
        param($Path, [double]$Percent)
        # Arc around a 68 px gauge (radius 31, starting at 12 o'clock).
        $p = [math]::Max(0.001, [math]::Min(0.999, $Percent / 100))
        $a = $p * 2 * [math]::PI
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $x = (34 + 31 * [math]::Sin($a)).ToString('0.##', $inv)
        $y = (34 - 31 * [math]::Cos($a)).ToString('0.##', $inv)
        $large = [int]($p -gt 0.5)
        $Path.Data = [System.Windows.Media.Geometry]::Parse("M 34,3 A 31,31 0 $large 1 $x,$y")
    }

    function script:Update-WwtLiveStats {
        $u = $script:ui
        $cpu = [WwtStats]::Cpu()
        if ($cpu -ge 0) { $u.CpuValue.Text = ('{0:0}%' -f $cpu); Add-WwtSample Cpu $cpu; Set-WwtRing $u.CpuRing $cpu }
        $mem = [WwtStats]::Memory()
        if ($mem[0] -gt 0) {
            $used = [double]$mem[0] - [double]$mem[1]
            $pct = $used / [double]$mem[0] * 100
            $u.MemValue.Text = ('{0:0}%' -f $pct)
            Set-WwtRing $u.MemRing $pct
            $u.MemSub.Text = "$(Format-WwtBytes $used) of $(Format-WwtBytes ([double]$mem[0]) 0) in use"
            Add-WwtSample Mem $pct
        }
        $stats = $global:WwtSync.Stats
        if ($stats -and $null -ne $stats.Gpu) { $u.GpuValue.Text = ('{0:0}%' -f $stats.Gpu); Add-WwtSample Gpu $stats.Gpu; Set-WwtRing $u.GpuRing $stats.Gpu }
        $net = Get-WwtNetBytes
        if ($script:NetPrev) {
            $secs = ($net.At - $script:NetPrev.At).TotalSeconds
            if ($secs -gt 0) {
                $down = [math]::Max(0, ($net.Rx - $script:NetPrev.Rx) / $secs)
                $up = [math]::Max(0, ($net.Tx - $script:NetPrev.Tx) / $secs)
                $u.NetValue.Text = "$(Format-WwtBytes $down)/s"
                $u.NetSub.Text = "Download. Upload $(Format-WwtBytes $up)/s"
                Add-WwtSample Net ($down + $up)
            }
        }
        $script:NetPrev = $net
        $uptime = [TimeSpan]::FromMilliseconds([WwtStats]::GetTickCount64())
        $u.UptimeText.Text = "Up for $(if ($uptime.Days) { "$($uptime.Days) d " })$($uptime.Hours) h $($uptime.Minutes) min"
        if ($u.Tabs.SelectedIndex -eq 0) {
            Update-WwtChart Cpu $u.CpuChart $u.CpuLine
            Update-WwtChart Mem $u.MemChart $u.MemLine
            Update-WwtChart Gpu $u.GpuChart $u.GpuLine
            $netMax = [math]::Max(64KB, (@($script:History.Net) + 0 | Measure-Object -Maximum).Maximum * 1.2)
            Update-WwtChart Net $u.NetChart $u.NetLine $netMax
            if ($stats -and $stats.Top) {
                $u.TopPanel.Children.Clear()
                foreach ($p in $stats.Top) {
                    $g = New-WwtKeyValue $p.Name ''
                    $g.Children[0].Foreground = New-WwtBrush '#111111'
                    $g.Children[0].TextTrimming = 'CharacterEllipsis'; $g.Children[0].TextWrapping = 'NoWrap'
                    $g.ColumnDefinitions[0].Width = New-Object System.Windows.GridLength 1, 'Star'
                    $g.ColumnDefinitions[1].Width = New-Object System.Windows.GridLength 150
                    $g.Children[1].Text = ('{0,5:0.0}% CPU   {1}' -f $p.Cpu, (Format-WwtBytes $p.Mem 0))
                    $g.Children[1].Foreground = New-WwtBrush '#6B6B66'
                    $g.Children[1].TextAlignment = 'Right'
                    [void]$u.TopPanel.Children.Add($g)
                }
            }
        }
    }

    function script:Update-WwtDrives {
        $panel = $script:ui.DrivesPanel
        $panel.Children.Clear()
        foreach ($d in [IO.DriveInfo]::GetDrives()) {
            if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady) { continue }
            $used = $d.TotalSize - $d.TotalFreeSpace
            $pct = $used / [double]$d.TotalSize * 100
            $label = $d.Name.TrimEnd('\')
            if ($d.VolumeLabel) { $label += "  $($d.VolumeLabel)" }
            $g = New-WwtKeyValue $label "$(Format-WwtBytes $d.TotalFreeSpace 0) free of $(Format-WwtBytes $d.TotalSize 0)"
            $g.Margin = New-Object System.Windows.Thickness 0, 0, 0, 6
            $g.Children[0].Foreground = New-WwtBrush '#111111'
            $g.ColumnDefinitions[0].Width = New-Object System.Windows.GridLength 1, 'Star'
            $g.ColumnDefinitions[1].Width = [System.Windows.GridLength]::Auto
            $g.Children[1].Foreground = New-WwtBrush '#6B6B66'
            [void]$panel.Children.Add($g)
            $color = '#111111'
            if ($pct -ge 90) { $color = '#DC2626' } elseif ($pct -ge 75) { $color = '#F5A524' }
            $m = New-WwtMeter $pct $color
            $m.Margin = New-Object System.Windows.Thickness 0, 0, 0, 14
            [void]$panel.Children.Add($m)
        }
    }

    function script:Show-WwtHardware {
        param($Hw)
        if ($Hw -is [System.Collections.IList]) { $Hw = @($Hw)[0] }
        $panel = $script:ui.HwPanel
        $panel.Children.Clear()
        if (-not $Hw) { [void]$panel.Children.Add((New-WwtText 'Could not read hardware details.' '#6B6B66')); return }
        if ($Hw.Os) { $script:ui.OsText.Text = $Hw.Os }
        if ($Hw.Cpu) { [void]$panel.Children.Add((New-WwtKeyValue 'Processor' "$($Hw.Cpu)`n$($Hw.CpuCores)")); $script:ui.CpuSub.Text = $Hw.Cpu }
        foreach ($g in @($Hw.Gpus)) { if ($g) { [void]$panel.Children.Add((New-WwtKeyValue 'Graphics' $g)) } }
        if (@($Hw.Gpus).Count) { $script:ui.GpuSub.Text = @($Hw.Gpus)[0] }
        if ($Hw.Ram) { [void]$panel.Children.Add((New-WwtKeyValue 'Memory' $Hw.Ram)) }
        if ($Hw.Board) { [void]$panel.Children.Add((New-WwtKeyValue 'Motherboard' $Hw.Board)) }
        if (@($Hw.Displays).Count) { [void]$panel.Children.Add((New-WwtKeyValue 'Display' (@($Hw.Displays) -join "`n"))) }
        if (@($Hw.Disks).Count) { [void]$panel.Children.Add((New-WwtKeyValue 'Disks' (@($Hw.Disks) -join "`n"))) }
        if ($Hw.Os) { [void]$panel.Children.Add((New-WwtKeyValue 'Windows' $Hw.Os)) }
    }

    function script:Update-WwtHomeCounts {
        $script:ui.HomeTweaks.Text = [string]@((Get-WwtStore).applied.Keys).Count
        try { $script:ui.HomeStartup.Text = [string]@(Get-WwtStartupItems | Where-Object { $_.Enabled }).Count } catch { }
        $inst = @($script:BloatRows | Where-Object { $_.Package.installed -and $_.Package.risk -eq 'safe' })
        if ($script:BloatChecked) { $script:ui.HomeBloat.Text = [string]$inst.Count }
    }

    $ui.QuickRecommendedBtn.Add_Click({ Set-WwtPage 1; Invoke-WwtApplyRecommended })
    $ui.QuickBoostBtn.Add_Click({ if ($script:Boost) { Stop-WwtBoost } else { Start-WwtBoost } })
    $ui.QuickRestoreBtn.Add_Click({ Start-WwtJob -Title 'Creating restore point' -Work $script:TweakWork -Arguments @{ Mode = 'RestorePoint' } -OnDone { } })
    $ui.QuickCleanBtn.Add_Click({ Set-WwtPage 7 })

    # ------------------------------------------------------------ cleaner page
    $script:CleanRows = @{}
    $script:CleanSizes = @{}
    $script:CleanScanned = $false
    $group = ''
    foreach ($t in Get-WwtCleanTargets) {
        if ($t.Group -ne $group) { $group = $t.Group; [void]$ui.CleanPanel.Children.Add((New-WwtHeader $group)) }
        $pills = @(); if ($t.Default) { $pills += New-WwtPill 'Recommended' '#111111' '#FEFEFE' }
        $row = New-WwtRow $t.Name $t.Description $pills
        $row.Check.IsChecked = [bool]$t.Default
        $row.Check.Add_Click({ Update-WwtCleanTotal })
        [void]$ui.CleanPanel.Children.Add($row.Border)
        $script:CleanRows[$t.Id] = $row
    }

    function script:Update-WwtCleanTotal {
        if (-not $script:CleanScanned) { return }
        $sel = 0.0; $all = 0.0; $n = 0
        foreach ($id in $script:CleanRows.Keys) {
            $s = $script:CleanSizes[$id]; if (-not $s) { continue }
            $all += $s.Bytes
            if ($script:CleanRows[$id].Check.IsChecked) { $sel += $s.Bytes; $n++ }
        }
        $script:ui.CleanTotal.Text = Format-WwtBytes $sel
        $script:ui.CleanSummary.Text = "Selected to clean, from $n of $($script:CleanRows.Count) items. $(Format-WwtBytes $all) found in total."
    }

    function script:Show-WwtCleanScan {
        param($Results)
        $script:CleanSizes = @{}
        foreach ($r in @($Results)) { if ($r -and $r.Id) { $script:CleanSizes[$r.Id] = $r } }
        foreach ($id in $script:CleanRows.Keys) {
            $s = $script:CleanSizes[$id]
            if ($s -and $s.Bytes -gt 0) { $script:CleanRows[$id].Status.Text = "$(Format-WwtBytes $s.Bytes), $($s.Files) files" }
            else { $script:CleanRows[$id].Status.Text = 'Nothing to clean' }
        }
        $script:CleanScanned = $true
        Update-WwtCleanTotal
    }

    function script:Start-WwtCleanScan {
        $script:ui.CleanSummary.Text = 'Scanning...'
        Start-WwtJob -Title 'Scanning for junk files' -Work $script:CleanWork -Arguments @{ Mode = 'Scan' } -OnDone { param($r) Show-WwtCleanScan $r }
    }

    $ui.CleanScanBtn.Add_Click({ Start-WwtCleanScan })
    $ui.CleanRunBtn.Add_Click({
        $ids = @($script:CleanRows.Keys | Where-Object { $script:CleanRows[$_].Check.IsChecked })
        if (-not $ids.Count) { [void][System.Windows.MessageBox]::Show('Tick at least one item to clean.', 'WhyWeTweakin'); return }
        $msg = "Delete the files in the $($ids.Count) selected item(s)?`n`nDeleted files can't be brought back (unlike tweaks, cleaning has no undo). Files that are in use are skipped."
        if ([System.Windows.MessageBox]::Show($msg, 'WhyWeTweakin', 'YesNo', 'Question') -ne 'Yes') { return }
        Start-WwtJob -Title 'Cleaning junk files' -Work $script:CleanWork -Arguments @{ Mode = 'Clean'; Ids = $ids } -OnDone {
            param($r)
            $freed = 0.0; foreach ($x in @($r)) { if ($x -and $x.Bytes) { $freed += $x.Bytes } }
            Update-WwtDrives
            Start-WwtCleanScan
            $script:ui.CleanSummary.Text = "Freed $(Format-WwtBytes $freed). Scanning again..."
        }
    })

    # ------------------------------------------------------------ diagnostics page
    $script:DiagResults = @()
    $script:DiagStates = @{
        ok = @{ Text = 'OK'; Bg = '#DCF3E3'; Fg = '#15803D' }; warn = @{ Text = 'Check'; Bg = '#FBEFD3'; Fg = '#A16207' }
        bad = @{ Text = 'Problem'; Bg = '#FBE1DE'; Fg = '#B42318' }; info = @{ Text = 'Info'; Bg = '#EDEDEA'; Fg = '#3A3A37' }
    }
    function script:Show-WwtDiagResults {
        param($Results)
        $list = @(@($Results) | Where-Object { $_ -and $_.Name })
        $script:DiagResults = $list
        $p = $script:ui.DiagPanel
        $p.Children.Clear()
        $group = ''
        foreach ($c in $list) {
            if ($c.Group -ne $group) { $group = $c.Group; [void]$p.Children.Add((New-WwtHeader $group)) }
            $st = $script:DiagStates[$c.State]; if (-not $st) { $st = $script:DiagStates.info }
            $grid = New-Object System.Windows.Controls.Grid
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength 84
            $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
            $pill = New-WwtPill $st.Text $st.Bg $st.Fg
            $pill.Margin = New-Object System.Windows.Thickness 0, 1, 0, 0
            $pill.VerticalAlignment = 'Top'; $pill.HorizontalAlignment = 'Left'
            [void]$grid.Children.Add($pill)
            $stack = New-Object System.Windows.Controls.StackPanel
            [System.Windows.Controls.Grid]::SetColumn($stack, 1)
            [void]$stack.Children.Add((New-WwtText $c.Name '#111111' 13.5 'SemiBold'))
            $d = New-WwtText $c.Detail '#3A3A37' 12.5; $d.Margin = New-Object System.Windows.Thickness 0, 2, 0, 0
            [void]$stack.Children.Add($d)
            if ($c.Fix -and $c.State -ne 'ok') {
                $f = New-WwtText $c.Fix '#6B6B66' 12.5; $f.Margin = New-Object System.Windows.Thickness 0, 3, 0, 0; $f.FontStyle = 'Italic'
                [void]$stack.Children.Add($f)
            }
            [void]$grid.Children.Add($stack)
            $border = New-Object System.Windows.Controls.Border
            $border.Style = $script:ui.Window.FindResource('Row')
            $border.Child = $grid
            [void]$p.Children.Add($border)
        }
        $bad = @($list | Where-Object { $_.State -eq 'bad' }).Count
        $warn = @($list | Where-Object { $_.State -eq 'warn' }).Count
        $ok = @($list | Where-Object { $_.State -eq 'ok' }).Count
        if ($bad -eq 1) { $script:ui.DiagHeadline.Text = '1 problem found' }
        elseif ($bad) { $script:ui.DiagHeadline.Text = "$bad problems found" }
        elseif ($warn -eq 1) { $script:ui.DiagHeadline.Text = '1 thing to check' }
        elseif ($warn) { $script:ui.DiagHeadline.Text = "$warn things to check" }
        else { $script:ui.DiagHeadline.Text = 'All good' }
        $script:ui.DiagSummary.Text = "Checked at $(Get-Date -Format 'HH:mm'). $($list.Count) checks: $ok OK, $warn to check, $bad with a problem."
        $script:ui.DiagSaveBtn.IsEnabled = $list.Count -gt 0
    }
    function script:Start-WwtDiagnostics {
        $script:ui.DiagSummary.Text = 'Checking... this takes about 15 seconds.'
        Start-WwtJob -Title 'Running diagnostics' -Work $script:DiagWork -Arguments @{} -OnDone { param($r) Show-WwtDiagResults $r }
    }
    $ui.DiagRunBtn.Add_Click({ Start-WwtDiagnostics })
    $ui.DiagSaveBtn.Add_Click({
        $lines = @("WhyWeTweakin $script:WwtVersion diagnostics, $(Get-Date -Format 'yyyy-MM-dd HH:mm')", "Computer: $env:COMPUTERNAME", '')
        $group = ''
        foreach ($c in $script:DiagResults) {
            if ($c.Group -ne $group) { $group = $c.Group; $lines += ''; $lines += "== $group ==" }
            $lines += ('[{0,-7}] {1}: {2}' -f $script:DiagStates[$c.State].Text, $c.Name, $c.Detail)
            if ($c.Fix -and $c.State -ne 'ok') { $lines += "          What to do: $($c.Fix)" }
        }
        $file = Join-Path (Get-WwtDataDir) "diagnostics-$(Get-Date -Format 'yyyyMMdd-HHmm').txt"
        [IO.File]::WriteAllLines($file, [string[]]$lines)
        Write-WwtLog "Saved the diagnostics report to $file" 'OK'
        Start-Process notepad.exe -ArgumentList "`"$file`""
    })
    foreach ($pair in @(@('ToolSfcBtn', 'sfc', 'Checking system files'), @('ToolDismBtn', 'dism', 'Repairing the Windows image'), @('ToolChkdskBtn', 'chkdsk', 'Scanning the drive for errors'))) {
        $btn = $ui[$pair[0]]
        $btn.Tag = $pair
        $btn.Add_Click({
            param($s, $e)
            $info = $s.Tag
            $msg = "$($info[2]) usually takes 10 to 30 minutes and runs in the background. Its progress shows in the activity log.`n`nStart now?"
            if ([System.Windows.MessageBox]::Show($msg, 'WhyWeTweakin', 'YesNo', 'Question') -ne 'Yes') { return }
            Set-WwtLogVisible $true
            Start-WwtJob -Title $info[2] -Work $script:ToolWork -Arguments @{ Tool = $info[1] } -OnDone { }
        })
    }
    $ui.ToolMemBtn.Add_Click({ Start-Process (Join-Path ([Environment]::SystemDirectory) 'mdsched.exe') })
    $ui.ToolReliabilityBtn.Add_Click({ Start-Process (Join-Path ([Environment]::SystemDirectory) 'perfmon.exe') -ArgumentList '/rel' })
    $ui.ToolBatteryBtn.Add_Click({
        if (-not @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue).Count) { [void][System.Windows.MessageBox]::Show('This PC has no battery.', 'WhyWeTweakin'); return }
        $file = Join-Path (Get-WwtDataDir) 'battery-report.html'
        & powercfg.exe /batteryreport /output "$file" | Out-Null
        if (Test-Path -LiteralPath $file) { Start-Process $file; Write-WwtLog "Saved the battery report to $file" 'OK' }
        else { Write-WwtLog 'Windows could not create a battery report.' 'WARN' }
    })

    $statsTimer = New-Object System.Windows.Threading.DispatcherTimer
    $statsTimer.Interval = [TimeSpan]::FromSeconds(1)
    $statsTimer.Add_Tick({ try { Update-WwtLiveStats } catch { } })

    # ------------------------------------------------------------ tweaks page
    $script:TweakRows = @{}
    $script:CategoryHeaders = @{}
    $script:TweakCategory = ''
    $risks = $script:TweakConfig.risks
    $chips = @('All') + @($script:TweakConfig.categories | Where-Object { $c = $_; @($script:AllTweaks | Where-Object { $_.category -eq $c }).Count })
    foreach ($c in $chips) {
        $rb = New-Object System.Windows.Controls.RadioButton
        $rb.Style = $window.FindResource('Chip')
        $rb.Content = $c
        if ($c -eq 'All') { $rb.IsChecked = $true }
        $rb.Add_Checked({ param($s, $e) if ($s.Content -eq 'All') { $script:TweakCategory = '' } else { $script:TweakCategory = [string]$s.Content }; Update-WwtTweakFilter })
        [void]$ui.CategoryChips.Children.Add($rb)
    }
    $script:TweakToggles = New-Object System.Collections.ArrayList
    foreach ($cat in $script:TweakConfig.categories) {
        $items = @($script:AllTweaks | Where-Object { $_.category -eq $cat } | Sort-Object { $script:RiskOrder[$_.risk] }, name)
        if (-not $items) { continue }
        $h = New-WwtHeader -Text "$cat ($($items.Count))"
        $script:CategoryHeaders[$cat] = $h
        [void]$ui.TweakPanel.Children.Add($h)
        foreach ($t in $items) {
            $pills = @(New-WwtRiskPill $t.risk)
            if ($t.action) { $pills += New-WwtPill 'One-time' '#ECECE8' }
            if ($t.reboot) { $pills += New-WwtPill 'Restart' '#ECECE8' } elseif ($t.signOut) { $pills += New-WwtPill 'Sign out' '#ECECE8' }
            if ($t.recommended) { $pills += New-WwtPill 'Recommended' '#111111' '#FEFEFE' }
            $row = New-WwtTweakRow -Title $t.name -Description $t.description -Pills $pills -Action:([bool]$t.action)
            $row.Border.ToolTip = "id: $($t.id)`nSource: $(@($t.source) -join ', ')`n$($risks.($t.risk))"
            $row.Tweak = $t
            $script:TweakRows[$t.id] = $row
            [void]$ui.TweakPanel.Children.Add($row.Border)
            $row.Control.Tag = $t.id
            [void]$script:TweakToggles.Add($row.Control)
            if ($t.action) { $row.Control.Add_Click({ param($s, $e) Invoke-WwtTweakToggle -Id $s.Tag -On $true }) }
            else { $row.Control.Add_Click({ param($s, $e) Invoke-WwtTweakToggle -Id $s.Tag -On ([bool]$s.IsChecked) }) }
        }
    }

    function script:Update-WwtTweakCount {
        $on = @($script:TweakRows.Values | Where-Object { -not $_.Tweak.action -and $_.Control.IsChecked }).Count
        $total = @($script:TweakRows.Values | Where-Object { -not $_.Tweak.action }).Count
        $script:ui.TweakCount.Text = "$on of $total on. Flip a switch to turn a tweak on, and flip it back to undo it."
    }

    function script:Update-WwtTweakFilter {
        $q = $script:ui.TweakSearch.Text.Trim()
        if ($q) { $script:ui.TweakSearchHint.Visibility = 'Collapsed' } else { $script:ui.TweakSearchHint.Visibility = 'Visible' }
        $cat = $script:TweakCategory
        $show = @{ safe = [bool]$script:ui.ShowSafe.IsChecked; moderate = [bool]$script:ui.ShowModerate.IsChecked; advanced = [bool]$script:ui.ShowAdvanced.IsChecked }
        $visibleCats = @{}
        foreach ($row in $script:TweakRows.Values) {
            $t = $row.Tweak
            $ok = $show[$t.risk] -and (-not $cat -or $t.category -eq $cat)
            if ($ok -and $q) { $ok = ($t.name -like "*$q*") -or ($t.description -like "*$q*") -or ($t.id -like "*$q*") }
            if ($ok) { $row.Border.Visibility = 'Visible'; $visibleCats[$t.category] = $true } else { $row.Border.Visibility = 'Collapsed' }
        }
        foreach ($c in $script:CategoryHeaders.Keys) {
            if ($visibleCats[$c]) { $script:CategoryHeaders[$c].Visibility = 'Visible' } else { $script:CategoryHeaders[$c].Visibility = 'Collapsed' }
        }
    }

    function script:Update-WwtTweakStatus {
        $store = Get-WwtStore
        foreach ($row in $script:TweakRows.Values) {
            $s = Get-WwtTweakStatus -Tweak $row.Tweak -Store $store
            $row.Status = $s
            if ($row.Tweak.action) { continue }
            $row.Control.IsChecked = [bool]$s
            if ($s -eq 'Already set') { $row.StatusText.Text = 'Already set in Windows' } else { $row.StatusText.Text = '' }
        }
        $script:ui.HomeTweaks.Text = [string]@($store.applied.Keys).Count
        Update-WwtTweakCount
    }

    $ui.TweakSearch.Add_TextChanged({ Update-WwtTweakFilter })
    foreach ($c in 'ShowSafe', 'ShowModerate', 'ShowAdvanced') { $ui[$c].Add_Click({ Update-WwtTweakFilter }) }

    $script:TweakWork = {
        if ($WwtArgs.Mode -eq 'UndoAll') { Invoke-WwtUndoAll -AllTweaks $WwtArgs.All }
        elseif ($WwtArgs.Mode -eq 'RestorePoint') { [void](New-WwtRestorePoint) }
        else { Invoke-WwtTweakBatch -Tweaks $WwtArgs.Tweaks -Mode $WwtArgs.Mode -RestorePoint:$WwtArgs.RestorePoint }
    }

    # Asks the questions that come before applying (advanced warning, restore point). Returns $null when cancelled.
    function script:Confirm-WwtApply {
        param([object[]]$Tweaks)
        $adv = @($Tweaks | Where-Object { $_.risk -eq 'advanced' })
        if ($adv) {
            $names = ($adv | ForEach-Object { " - $($_.name)" }) -join "`n"
            $r = [System.Windows.MessageBox]::Show("This can break things:`n`n$names`n`nTurn it on anyway?", 'WhyWeTweakin', 'YesNo', 'Warning')
            if ($r -ne 'Yes') { return $null }
        }
        $rp = $false
        if (@($Tweaks | Where-Object { $_.risk -ne 'safe' })) {
            $r = [System.Windows.MessageBox]::Show('Create a System Restore point first? (Recommended for moderate and advanced tweaks.)', 'WhyWeTweakin', 'YesNoCancel', 'Question')
            if ($r -eq 'Cancel') { return $null }
            $rp = ($r -eq 'Yes')
        }
        return @{ RestorePoint = $rp }
    }

    function script:Invoke-WwtTweakToggle {
        param([string]$Id, [bool]$On)
        $row = $script:TweakRows[$Id]
        $t = $row.Tweak
        if ($script:Job) { [void][System.Windows.MessageBox]::Show('Please wait for the current task to finish.', 'WhyWeTweakin'); Update-WwtTweakStatus; return }
        if ($On) {
            $c = Confirm-WwtApply @($t)
            if (-not $c) { Update-WwtTweakStatus; return }
            $title = "Turning on $($t.name)"
            if ($t.action) { $title = "Running $($t.name)" }
            Start-WwtJob -Title $title -Work $script:TweakWork -Arguments @{ Mode = 'Apply'; Tweaks = @($t); RestorePoint = $c.RestorePoint } -OnDone { Update-WwtTweakStatus; Update-WwtDrives }
        } else {
            if ($row.Status -eq 'Already set') {
                [void][System.Windows.MessageBox]::Show("Windows already had this setting before WhyWeTweakin changed anything, so there is nothing to undo.", 'WhyWeTweakin')
                Update-WwtTweakStatus; return
            }
            Start-WwtJob -Title "Undoing $($t.name)" -Work $script:TweakWork -Arguments @{ Mode = 'Undo'; Tweaks = @($t) } -OnDone { Update-WwtTweakStatus }
        }
    }

    function script:Invoke-WwtApplyRecommended {
        $todo = @($script:TweakRows.Values | Where-Object { $_.Tweak.recommended -and -not $_.Tweak.action -and -not $_.Status } | ForEach-Object { $_.Tweak })
        if (-not $todo) { [void][System.Windows.MessageBox]::Show('All the recommended tweaks are already on.', 'WhyWeTweakin'); return }
        $r = [System.Windows.MessageBox]::Show("Turn on $($todo.Count) recommended tweaks? They are all Safe, and each one can be undone.", 'WhyWeTweakin', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
        Start-WwtJob -Title 'Turning on recommended tweaks' -Work $script:TweakWork -Arguments @{ Mode = 'Apply'; Tweaks = $todo } -OnDone { Update-WwtTweakStatus }
    }
    $ui.ApplyRecommendedBtn.Add_Click({ Invoke-WwtApplyRecommended })

    $ui.UndoAllBtn.Add_Click({
        $r = [System.Windows.MessageBox]::Show('Undo every tweak WhyWeTweakin has applied on this PC?', 'WhyWeTweakin', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
        Start-WwtJob -Title 'Undoing everything' -Work $script:TweakWork -Arguments @{ Mode = 'UndoAll'; All = $script:AllTweaks } -OnDone { Update-WwtTweakStatus }
    })
    $ui.RestorePointBtn.Add_Click({
        Start-WwtJob -Title 'Creating restore point' -Work $script:TweakWork -Arguments @{ Mode = 'RestorePoint' } -OnDone { }
    })

    # ------------------------------------------------------------ debloat page
    $script:BloatRows = @()
    $script:BloatChecked = $false
    $groups = @(
        @{ Risk = 'safe'; Title = 'Safe to remove'; Sub = 'Promotional and rarely used apps. Nothing else depends on them.' },
        @{ Risk = 'moderate'; Title = 'Remove if you don''t use them'; Sub = 'Useful to some people: media player, camera, Xbox, Phone Link.' },
        @{ Risk = 'advanced'; Title = 'Advanced'; Sub = 'Other parts of Windows or games rely on these.' }
    )
    foreach ($g in $groups) {
        [void]$ui.BloatPanel.Children.Add((New-WwtHeader -Text $g.Title -Sub $g.Sub))
        foreach ($p in @($script:DebloatConfig.packages | Where-Object { $_.risk -eq $g.Risk } | Sort-Object name)) {
            $pills = @(New-WwtRiskPill $p.risk)
            if (-not $p.storeId) { $pills += New-WwtPill 'No reinstall' '#ECECE8' }
            $row = New-WwtRow -Title $p.name -Description $p.description -Pills $pills
            $row.Border.ToolTip = "Package: $($p.package)"
            $row.Package = $p
            $script:BloatRows += $row
            [void]$ui.BloatPanel.Children.Add($row.Border)
        }
    }

    $script:AppxWork = {
        if ($WwtArgs.Mode -eq 'Remove') { Remove-WwtAppx -Packages $WwtArgs.Packages -Deprovision:$WwtArgs.Deprovision }
        elseif ($WwtArgs.Mode -eq 'Reinstall') {
            $apps = @($WwtArgs.Packages | ForEach-Object { [pscustomobject]@{ id = $_.storeId; name = $_.name; source = 'msstore' } })
            Install-WwtApps -Apps $apps -Mode install
        }
        Get-WwtInstalledAppx
    }

    function script:Update-WwtBloatRows {
        param([string[]]$Installed)
        foreach ($row in $script:BloatRows) {
            $pattern = $row.Package.package
            $has = [bool]@($Installed | Where-Object { $_ -like $pattern }).Count
            $row.Package | Add-Member -NotePropertyName installed -NotePropertyValue $has -Force
            if ($has) { $row.Border.Opacity = 1; $row.Status.Text = 'Installed' } else { $row.Border.Opacity = 0.5; $row.Status.Text = 'Not installed' }
            $row.Status.Foreground = New-WwtBrush '#6B6B66'
        }
        $script:BloatChecked = $true
        Update-WwtHomeCounts
    }

    $ui.RefreshAppxBtn.Add_Click({ Start-WwtJob -Title 'Checking installed apps' -Work $script:AppxWork -Arguments @{ Mode = 'List' } -OnDone { param($r) Update-WwtBloatRows @($r) } })
    $ui.SelectSafeBloatBtn.Add_Click({ foreach ($row in $script:BloatRows) { $row.Check.IsChecked = ($row.Package.risk -eq 'safe' -and $row.Package.installed -ne $false) } })
    $ui.RemoveBloatBtn.Add_Click({
        $sel = @($script:BloatRows | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Package })
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Tick the apps you want to remove first.', 'WhyWeTweakin'); return }
        $noBack = @($sel | Where-Object { -not $_.storeId } | ForEach-Object { " - $($_.name)" })
        $msg = "Remove $($sel.Count) app(s)?"
        if ($noBack) { $msg += "`n`nThese can't be reinstalled from here:`n" + ($noBack -join "`n") }
        if ([System.Windows.MessageBox]::Show($msg, 'WhyWeTweakin', 'YesNo', 'Question') -ne 'Yes') { return }
        Start-WwtJob -Title 'Removing apps' -Work $script:AppxWork -Arguments @{ Mode = 'Remove'; Packages = $sel; Deprovision = [bool]$script:ui.DeprovisionCheck.IsChecked } -OnDone { param($r) Update-WwtBloatRows @($r) }
    })
    $ui.ReinstallBloatBtn.Add_Click({
        $sel = @($script:BloatRows | Where-Object { $_.Check.IsChecked -and $_.Package.storeId } | ForEach-Object { $_.Package })
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Tick apps that have a Store link (no "No reinstall" label).', 'WhyWeTweakin'); return }
        Start-WwtJob -Title 'Reinstalling apps' -Work $script:AppxWork -Arguments @{ Mode = 'Reinstall'; Packages = $sel } -OnDone { param($r) Update-WwtBloatRows @($r) }
    })

    # ------------------------------------------------------------ apps page
    $script:AppRows = @()
    $script:AppHeaders = @{}
    foreach ($cat in @($script:AppConfig.apps | ForEach-Object { $_.category } | Select-Object -Unique)) {
        $h = New-WwtHeader -Text $cat
        $script:AppHeaders[$cat] = $h
        [void]$ui.AppPanel.Children.Add($h)
        foreach ($a in @($script:AppConfig.apps | Where-Object { $_.category -eq $cat } | Sort-Object name)) {
            $row = New-WwtRow -Title $a.name -Description $a.description -Pills @()
            $row.Border.ToolTip = "winget id: $($a.id)"
            $row.App = $a
            $script:AppRows += $row
            [void]$ui.AppPanel.Children.Add($row.Border)
        }
    }
    if (-not (Test-WwtWinget)) {
        $ui.WingetNote.Text = 'winget was not found. Install or update "App Installer" from the Microsoft Store to use this page.'
        $ui.WingetNote.Foreground = New-WwtBrush '#A16207'
        $ui.WingetNote.Visibility = 'Visible'
    }
    $ui.AppSearch.Add_TextChanged({
        $q = $script:ui.AppSearch.Text.Trim()
        if ($q) { $script:ui.AppSearchHint.Visibility = 'Collapsed' } else { $script:ui.AppSearchHint.Visibility = 'Visible' }
        $vis = @{}
        foreach ($row in $script:AppRows) {
            $ok = (-not $q) -or ($row.App.name -like "*$q*") -or ($row.App.description -like "*$q*") -or ($row.App.id -like "*$q*")
            if ($ok) { $row.Border.Visibility = 'Visible'; $vis[$row.App.category] = $true } else { $row.Border.Visibility = 'Collapsed' }
        }
        foreach ($c in $script:AppHeaders.Keys) { if ($vis[$c]) { $script:AppHeaders[$c].Visibility = 'Visible' } else { $script:AppHeaders[$c].Visibility = 'Collapsed' } }
    })

    $script:AppWork = {
        if ($WwtArgs.Mode -eq 'install' -or $WwtArgs.Mode -eq 'uninstall') { Install-WwtApps -Apps $WwtArgs.Apps -Mode $WwtArgs.Mode }
        elseif ($WwtArgs.Mode -eq 'upgrade') {
            if (Test-WwtWinget) {
                Write-WwtLog 'Updating all apps winget knows about. This can take a while...'
                $code = Invoke-WwtWinget @('upgrade', '--all', '--silent', '--accept-source-agreements', '--accept-package-agreements')
                Write-WwtLog "Update finished (exit code $code)." 'OK'
            }
        }
        Get-WwtWingetInstalledIds
    }
    function script:Update-WwtAppRows {
        param([string[]]$Ids)
        foreach ($row in $script:AppRows) {
            if (@($Ids) -contains $row.App.id) { $row.Status.Text = 'Installed' } else { $row.Status.Text = '' }
        }
    }
    $ui.CheckInstalledBtn.Add_Click({ Start-WwtJob -Title 'Checking installed apps' -Work $script:AppWork -Arguments @{ Mode = 'list' } -OnDone { param($r) Update-WwtAppRows @($r) } })
    $ui.InstallAppsBtn.Add_Click({
        $sel = @($script:AppRows | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.App })
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Tick the apps you want first.', 'WhyWeTweakin'); return }
        Start-WwtJob -Title 'Installing apps' -Work $script:AppWork -Arguments @{ Mode = 'install'; Apps = $sel } -OnDone { param($r) Update-WwtAppRows @($r) }
    })
    $ui.UninstallAppsBtn.Add_Click({
        $sel = @($script:AppRows | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.App })
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Tick the apps you want to uninstall first.', 'WhyWeTweakin'); return }
        if ([System.Windows.MessageBox]::Show("Uninstall $($sel.Count) app(s)?", 'WhyWeTweakin', 'YesNo', 'Question') -ne 'Yes') { return }
        Start-WwtJob -Title 'Uninstalling apps' -Work $script:AppWork -Arguments @{ Mode = 'uninstall'; Apps = $sel } -OnDone { param($r) Update-WwtAppRows @($r) }
    })
    $ui.UpgradeAllBtn.Add_Click({ Start-WwtJob -Title 'Updating apps' -Work $script:AppWork -Arguments @{ Mode = 'upgrade' } -OnDone { param($r) Update-WwtAppRows @($r) } })
    $ui.ClearAppsBtn.Add_Click({ foreach ($row in $script:AppRows) { $row.Check.IsChecked = $false } })

    # ------------------------------------------------------------ startup page
    function script:Update-WwtStartupList {
        try {
            $items = @(Get-WwtStartupItems)
            $script:ui.StartupList.ItemsSource = $items
            $script:ui.HomeStartup.Text = [string]@($items | Where-Object { $_.Enabled }).Count
        } catch { Write-WwtLog "Could not read startup apps: $($_.Exception.Message)" 'WARN' }
    }
    function script:Set-WwtSelectedStartup {
        param([bool]$Enabled)
        $sel = @($script:ui.StartupList.SelectedItems)
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Select one or more startup apps first (Ctrl+click for several).', 'WhyWeTweakin'); return }
        foreach ($i in $sel) {
            try { Set-WwtStartupItem -Item $i -Enabled $Enabled } catch { Write-WwtLog "$($i.Name): $($_.Exception.Message)" 'WARN' }
        }
        Update-WwtStartupList
    }
    $ui.RefreshStartupBtn.Add_Click({ Update-WwtStartupList })
    $ui.DisableStartupBtn.Add_Click({ Set-WwtSelectedStartup -Enabled $false })
    $ui.EnableStartupBtn.Add_Click({ Set-WwtSelectedStartup -Enabled $true })
    $ui.TaskManagerBtn.Add_Click({ Start-Process taskmgr.exe -ArgumentList '/0 /startup' })
    $ui.OpenStartupLocationBtn.Add_Click({
        $i = $script:ui.StartupList.SelectedItem
        if (-not $i) { return }
        $path = $null
        if ($i.Kind -eq 'Startup folder') { $path = $i.Command }
        elseif ($i.Command -match '^\s*"([^"]+)"') { $path = $Matches[1] }
        elseif ($i.Command -match '^\s*(\S+\.exe)') { $path = $Matches[1] }
        if ($path) { $path = [Environment]::ExpandEnvironmentVariables($path) }
        if ($path -and (Test-Path -LiteralPath $path)) { Start-Process explorer.exe -ArgumentList "/select,`"$path`"" }
        else { [void][System.Windows.MessageBox]::Show("Couldn't find the file for $($i.Name).", 'WhyWeTweakin') }
    })

    # ------------------------------------------------------------ game boost page
    $script:Boost = $null
    $script:BoostWasActive = $false
    $bs = Get-WwtBoostSettings
    $ui.BoostPriority.IsChecked = [bool]$bs.GamePriority
    $ui.BoostBackground.IsChecked = [bool]$bs.LowerBackground
    $ui.BoostLearn.IsChecked = [bool]$bs.Learn
    $ui.BoostPower.IsChecked = [bool]$bs.PowerPlan
    $ui.BoostTimer.IsChecked = [bool]$bs.Timer
    $ui.BoostStandby.IsChecked = [bool]$bs.ClearStandby
    $ui.BoostAutoOn.IsChecked = [bool]$bs.AutoOn
    $ui.BoostCustom.Text = (@($bs.CustomGames) -join ', ')
    $script:BoostControls = 'BoostPriority', 'BoostBackground', 'BoostLearn', 'BoostPower', 'BoostTimer', 'BoostStandby', 'BoostCustom' | ForEach-Object { $ui[$_] }

    function script:Get-WwtBoostOptions {
        $u = $script:ui
        return @{
            GamePriority = [bool]$u.BoostPriority.IsChecked; LowerBackground = [bool]$u.BoostBackground.IsChecked; Learn = [bool]$u.BoostLearn.IsChecked
            PowerPlan = [bool]$u.BoostPower.IsChecked; Timer = [bool]$u.BoostTimer.IsChecked; ClearStandby = [bool]$u.BoostStandby.IsChecked
            AutoOn = [bool]$u.BoostAutoOn.IsChecked
            CustomGames = @($u.BoostCustom.Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    }
    $ui.BoostAutoOn.Add_Click({ Save-WwtBoostSettings (Get-WwtBoostOptions) })

    function script:Start-WwtBoost {
        $opts = Get-WwtBoostOptions
        Save-WwtBoostSettings $opts
        $global:WwtSync.BoostRun = $true
        $global:WwtSync.BoostStatus = 'Starting'
        $script:Boost = New-WwtRunspace -Work { Invoke-WwtGameBoostLoop -Sync $WwtSync -Options $WwtArgs } -Arguments $opts -Engine
        foreach ($c in $script:BoostControls) { $c.IsEnabled = $false }
        Update-WwtBoostView
    }

    function script:Stop-WwtBoost {
        param([int]$WaitMs = 0)
        if (-not $script:Boost) { return }
        $global:WwtSync.BoostRun = $false
        $script:ui.BoostToggleBtn.IsEnabled = $false
        $script:ui.BoostToggleBtn.Content = 'Stopping...'
        if ($WaitMs) { [void]$script:Boost.Handle.AsyncWaitHandle.WaitOne($WaitMs) }
    }

    function script:Complete-WwtBoost {
        $b = $script:Boost
        if (-not $b -or -not $b.Handle.IsCompleted) { return }
        $script:Boost = $null
        Complete-WwtRunspace $b
        $script:ui.BoostToggleBtn.IsEnabled = $true
        foreach ($c in $script:BoostControls) { $c.IsEnabled = $true }
        Update-WwtBoostView
    }

    function script:Update-WwtBoostHistory {
        $u = $script:ui
        $learned = Get-WwtBoostLearned
        if ($learned.Count) {
            $apps = @($learned.Values | ForEach-Object { $_ } | Select-Object -Unique)
            $lines = @($learned.Keys | Sort-Object | Select-Object -First 4 | ForEach-Object { "$($_): $(@($learned[$_]) -join ', ')" })
            $u.BoostLearnedText.Text = "$($apps.Count) app$(if ($apps.Count -ne 1) { 's' }) across $($learned.Count) game$(if ($learned.Count -ne 1) { 's' }). These are lowered as soon as the game starts.`n`n" + ($lines -join "`n")
            $u.BoostForgetBtn.IsEnabled = $true
        } else {
            $u.BoostLearnedText.Text = 'Nothing yet. After each game, Game Boost remembers which background apps got in the way, so next time it can move them aside straight away.'
            $u.BoostForgetBtn.IsEnabled = $false
        }
        $u.BoostHistoryPanel.Children.Clear()
        $hist = @(Get-WwtBoostHistory | Select-Object -First 8)
        if (-not $hist.Count) { [void]$u.BoostHistoryPanel.Children.Add((New-WwtText 'No games boosted yet.' '#6B6B66')); return }
        foreach ($h in $hist) {
            $when = ''
            try { $when = ([datetime]$h.started).ToString('ddd d MMM, HH:mm') } catch { }
            $n = @($h.lowered).Count
            $g = New-WwtKeyValue ([string]$h.game) "$when  -  $($h.minutes) min, $n app$(if ($n -ne 1) { 's' }) lowered"
            $g.Children[0].Foreground = New-WwtBrush '#111111'
            $g.ColumnDefinitions[0].Width = New-Object System.Windows.GridLength 1, 'Star'
            $g.ColumnDefinitions[1].Width = [System.Windows.GridLength]::Auto
            $g.Children[1].Foreground = New-WwtBrush '#6B6B66'
            [void]$u.BoostHistoryPanel.Children.Add($g)
        }
    }
    $ui.BoostForgetBtn.Add_Click({
        if ([System.Windows.MessageBox]::Show('Forget which apps slowed your games down?', 'WhyWeTweakin', 'YesNo', 'Question') -ne 'Yes') { return }
        Remove-Item -LiteralPath (Join-Path (Get-WwtDataDir) 'gameboost-learned.json') -Force -ErrorAction SilentlyContinue
        Update-WwtBoostHistory
    })

    function script:Update-WwtBoostView {
        $u = $script:ui
        $detail = $global:WwtSync.BoostDetail
        if ($script:Boost) {
            $u.BoostStatus.Text = [string]$global:WwtSync.BoostStatus
            if ($u.BoostToggleBtn.IsEnabled) { $u.BoostToggleBtn.Content = 'Turn off' }
            $u.QuickBoostBtn.Content = 'Turn off Game Boost'
            $u.BoostHero.BorderBrush = New-WwtBrush '#111111'
            $u.BoostBadge.Background = $u.Window.FindResource('AccentGradient')
            $u.BoostBadgeIcon.Foreground = New-WwtBrush '#FEFEFE'
            if ($detail) { $u.HomeBoost.Text = 'Boosting' } else { $u.HomeBoost.Text = 'On' }
        } else {
            $u.BoostStatus.Text = 'Off'
            $u.BoostToggleBtn.Content = 'Turn on'
            $u.QuickBoostBtn.Content = 'Turn on Game Boost'
            $u.BoostHero.BorderBrush = New-WwtBrush '#E2E2DE'
            $u.BoostBadge.Background = New-WwtBrush '#EDEDEA'
            $u.BoostBadgeIcon.Foreground = New-WwtBrush '#111111'
            $u.HomeBoost.Text = 'Off'
        }
        $p = $u.BoostNowPanel
        $p.Children.Clear()
        if ($detail) {
            [void]$p.Children.Add((New-WwtText $detail.Game '#111111' 18 'SemiBold'))
            $mins = [int]((Get-Date) - $detail.Started).TotalMinutes
            $sub = New-WwtText "Playing for $mins min" '#6B6B66' 13
            $sub.Margin = New-Object System.Windows.Thickness 0, 0, 0, 10
            [void]$p.Children.Add($sub)
            $facts = @()
            if ($detail.Power) { $facts += 'High-performance power plan' }
            if ($detail.Timer) { $facts += '0.5 ms system timer' }
            foreach ($f in $facts) { [void]$p.Children.Add((New-WwtKeyValue 'On' $f)) }
            $low = @($detail.Lowered)
            if ($low.Count) { [void]$p.Children.Add((New-WwtKeyValue 'Lowered' ($low -join ', '))) }
            else { [void]$p.Children.Add((New-WwtKeyValue 'Lowered' 'Nothing is in the way so far.')) }
        } elseif ($script:Boost) {
            [void]$p.Children.Add((New-WwtText 'Watching for a game. Start one and Game Boost takes over.' '#6B6B66' 13))
        } else {
            [void]$p.Children.Add((New-WwtText 'Game Boost is off. Turn it on, then start a game.' '#6B6B66' 13))
        }
        if ($script:BoostWasActive -and -not $detail) { Update-WwtBoostHistory }
        $script:BoostWasActive = [bool]$detail
    }

    $ui.BoostToggleBtn.Add_Click({ if ($script:Boost) { Stop-WwtBoost } else { Start-WwtBoost } })
    $boostTimer = New-Object System.Windows.Threading.DispatcherTimer
    $boostTimer.Interval = [TimeSpan]::FromSeconds(1)
    $boostTimer.Add_Tick({
        Complete-WwtBoost
        if ($script:InTray) { Update-WwtTrayText } elseif ($script:Boost) { Update-WwtBoostView }
    })

    # Open at sign-in (a scheduled task with highest privileges, so there is no admin prompt).
    if (Get-WwtLaunchCommand) {
        $ui.BoostSignIn.IsChecked = Test-WwtSignInTask
    } else {
        $ui.BoostSignIn.IsEnabled = $false
        $ui.BoostSignInNote.Text = 'Available once WhyWeTweakin is installed (see the install command on the project page).'
    }
    $ui.BoostSignIn.Add_Click({
        $want = [bool]$script:ui.BoostSignIn.IsChecked
        $ok = $false
        try { $ok = Set-WwtSignInTask -Enabled $want } catch { Write-WwtLog "Could not change the sign-in task: $($_.Exception.Message)" 'WARN' }
        if (-not $ok) { $script:ui.BoostSignIn.IsChecked = -not $want }
        elseif ($want -and -not $script:ui.BoostAutoOn.IsChecked) { $script:ui.BoostAutoOn.IsChecked = $true; Save-WwtBoostSettings (Get-WwtBoostOptions) }
    })

    # ------------------------------------------------------------ settings page and updates
    $ui.SettingCheckUpdates.IsChecked = [bool]$script:AppSettings.CheckUpdates
    $ui.SettingCheckUpdates.Add_Click({ $script:AppSettings.CheckUpdates = [bool]$script:ui.SettingCheckUpdates.IsChecked; Save-WwtAppSettings $script:AppSettings })
    switch ([string]$script:AppSettings.Theme) { 'Light' { $ui.ThemeLight.IsChecked = $true } 'Dark' { $ui.ThemeDark.IsChecked = $true } default { $ui.ThemeSystem.IsChecked = $true } }
    $themeClick = {
        param($sender, $e)
        $want = @{ ThemeSystem = 'System'; ThemeLight = 'Light'; ThemeDark = 'Dark' }[$sender.Name]
        $was = [string]$script:AppSettings.Theme
        if (-not $was) { $was = 'System' }
        if ($want -eq $was) { return }
        $script:AppSettings.Theme = $want
        Save-WwtAppSettings $script:AppSettings
        $dark = $want -eq 'Dark' -or ($want -eq 'System' -and (Get-WwtSystemDark))
        if ($dark -eq $script:WwtDark) { return }
        if ($script:Job) { $script:ui.ThemeNote.Text = 'The new theme is used next time WhyWeTweakin opens.'; return }
        Restart-WwtApp
    }
    foreach ($n in 'ThemeSystem', 'ThemeLight', 'ThemeDark') { $ui[$n].Add_Click($themeClick) }
    $ui.OpenDataBtn.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$(Get-WwtDataDir)`"" })
    $ui.OpenRepoBtn.Add_Click({ Start-Process "https://github.com/$script:WwtRepo" })
    $ui.OpenTweakListBtn.Add_Click({ Start-Process "https://github.com/$script:WwtRepo/blob/main/docs/TWEAKS.md" })

    function script:Invoke-WwtUpdateCheck {
        param([switch]$Manual)
        $script:UpdateManual = [bool]$Manual
        $script:ui.UpdateStatusText.Text = 'Checking...'
        $script:ui.CheckUpdatesBtn.IsEnabled = $false
        Start-WwtBackground -Work $script:UpdateWork -Arguments @{ Repo = $script:WwtRepo } -OnDone {
            param($r)
            $r = @($r)[0]
            $u = $script:ui
            $u.CheckUpdatesBtn.IsEnabled = $true
            if (-not $r -or $r.Error) { $u.UpdateStatusText.Text = "Couldn't reach GitHub to check for updates."; return }
            if (Test-WwtNewerVersion $r.Tag) {
                $script:UpdateInfo = $r
                $u.UpdateStatusText.Text = "$($r.Tag) is available."
                if ($script:UpdateManual -or $script:AppSettings.SkipVersion -ne $r.Tag) {
                    $u.UpdateText.Text = "WhyWeTweakin $($r.Tag) is available. You have $script:WwtVersion."
                    $u.UpdateBanner.Visibility = 'Visible'
                }
                Write-WwtLog "WhyWeTweakin $($r.Tag) is available."
            } else {
                $u.UpdateStatusText.Text = "You have the latest version ($script:WwtVersion)."
            }
        }
    }
    $ui.CheckUpdatesBtn.Add_Click({ Invoke-WwtUpdateCheck -Manual })
    $ui.UpdateLaterBtn.Add_Click({ $script:ui.UpdateBanner.Visibility = 'Collapsed' })
    $ui.UpdateSkipBtn.Add_Click({
        $script:AppSettings.SkipVersion = $script:UpdateInfo.Tag
        Save-WwtAppSettings $script:AppSettings
        $script:ui.UpdateBanner.Visibility = 'Collapsed'
    })
    $ui.UpdateNotesBtn.Add_Click({ if ($script:UpdateInfo.Url) { Start-Process $script:UpdateInfo.Url } })
    $ui.UpdateNowBtn.Add_Click({
        $tag = $script:UpdateInfo.Tag
        $exe = $env:WWT_APP_EXE
        if (-not $exe -or -not (Test-Path -LiteralPath $exe) -or -not $script:UpdateInfo.Download) {
            # Running the script directly: point to the download instead.
            if ($script:UpdateInfo.Url) { Start-Process $script:UpdateInfo.Url }
            return
        }
        $msg = "Update to WhyWeTweakin $($tag)?`n`nWhyWeTweakin downloads the new version from its GitHub releases, closes, and opens again. Your applied tweaks and undo data are kept."
        if ([System.Windows.MessageBox]::Show($msg, 'WhyWeTweakin', 'YesNo', 'Question') -ne 'Yes') { return }
        if ($script:Job) { [void][System.Windows.MessageBox]::Show('Please wait for the current task to finish first.', 'WhyWeTweakin'); return }
        $script:ui.UpdateNowBtn.IsEnabled = $false
        $script:ui.UpdateText.Text = "Downloading WhyWeTweakin $tag..."
        Start-WwtBackground -Work $script:UpdateDownloadWork -Arguments @{ Url = $script:UpdateInfo.Download; Exe = $exe } -OnDone {
            param($r)
            $r = @($r)[0]
            $u = $script:ui
            $exe = $env:WWT_APP_EXE
            try {
                if (-not $r -or $r.Error) { throw $r.Error }
                # A running .exe can't be overwritten, but it can be renamed out of the way.
                $old = "$exe.old"
                if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
                Move-Item -LiteralPath $exe -Destination $old -Force
                try { Move-Item -LiteralPath $r.File -Destination $exe -Force } catch { Move-Item -LiteralPath $old -Destination $exe -Force; throw }
                $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\WhyWeTweakin'
                # Keep the other copy (Program Files, or the per-user install) on the same version.
                $copies = @($env:WWT_PROTECTED_EXE)
                $loc = (Get-ItemProperty $key -Name InstallLocation -ErrorAction SilentlyContinue).InstallLocation
                if ($loc) { $copies += (Join-Path $loc 'WhyWeTweakin.exe') }
                foreach ($c in $copies) {
                    if (-not $c -or -not (Test-Path -LiteralPath $c) -or $c -eq $exe) { continue }
                    try {
                        Copy-Item -LiteralPath $exe -Destination "$c.new" -Force
                        if (Test-Path -LiteralPath "$c.old") { Remove-Item -LiteralPath "$c.old" -Force -ErrorAction SilentlyContinue }
                        Move-Item -LiteralPath $c -Destination "$c.old" -Force
                        Move-Item -LiteralPath "$c.new" -Destination $c -Force
                        Remove-Item -LiteralPath "$c.old" -Force -ErrorAction SilentlyContinue
                    } catch { Write-WwtLog "Could not update $($c): $($_.Exception.Message)" 'WARN' }
                }
                if (Test-Path $key) { Set-ItemProperty -Path $key -Name DisplayVersion -Value ($script:UpdateInfo.Tag.TrimStart('v')) -ErrorAction SilentlyContinue }
                Write-WwtLog "Updated to $($script:UpdateInfo.Tag). Restarting." 'OK'
                Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe)
                $script:ReallyExit = $true
                $u.Window.Close()
            } catch {
                $u.UpdateNowBtn.IsEnabled = $true
                $u.UpdateText.Text = "The update didn't finish: $($_.Exception.Message)"
                Remove-Item -LiteralPath "$exe.download" -Force -ErrorAction SilentlyContinue
            }
        }
    })

    # ------------------------------------------------------------ first load
    function script:Start-WwtStatsSampler {
        $global:WwtSync.StatsRun = $true
        $script:StatsJob = New-WwtRunspace -Work $script:StatsWork -Arguments @{}
    }
    Update-WwtBoostHistory
    Update-WwtBoostView

    $window.Add_ContentRendered({
        if ($env:WWT_APP_EXE) { Remove-Item -LiteralPath "$($env:WWT_APP_EXE).old" -Force -ErrorAction SilentlyContinue }
        Write-WwtLog "WhyWeTweakin $script:WwtVersion ready. $($script:AllTweaks.Count) tweaks loaded."
        Update-WwtTweakStatus
        Update-WwtTweakCount
        Update-WwtStartupList
        Update-WwtDrives
        Update-WwtLiveStats
        Start-WwtStatsSampler
        $statsTimer.Start()
        $boostTimer.Start()
        Start-WwtBackground -Work $script:HardwareWork -Arguments @{} -OnDone { param($r) Show-WwtHardware $r }
        Start-WwtJob -Title 'Checking installed apps' -Work $script:AppxWork -Arguments @{ Mode = 'List' } -OnDone { param($r) Update-WwtBloatRows @($r) }
        if ($script:AppSettings.CheckUpdates) { Invoke-WwtUpdateCheck }
        if ($script:ui.BoostAutoOn.IsChecked) { Start-WwtBoost }
    })

    if ($env:WWT_SCREENSHOT) {
        # CI only: render each page to a PNG instead of showing the window.
        Update-WwtTweakStatus; Update-WwtTweakCount; Update-WwtStartupList; Update-WwtDrives
        Show-WwtHardware (& $script:HardwareWork)
        $WwtArgs = @{ Mode = 'Scan' }
        Show-WwtCleanScan (& $script:CleanWork)
        Show-WwtDiagResults (Get-WwtDiagnostics)
        $window.ShowActivated = $false
        $window.Show()
        Start-WwtStatsSampler
        for ($k = 0; $k -lt 8; $k++) {
            Start-Sleep -Milliseconds 700
            Update-WwtLiveStats
            $window.Dispatcher.Invoke([action] { }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
        }
        for ($i = 0; $i -lt $ui.Tabs.Items.Count; $i++) {
            Set-WwtPage $i
            $window.Dispatcher.Invoke([action] { }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
            if ($i -eq 0) { Update-WwtLiveStats; $window.Dispatcher.Invoke([action] { }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle) }
            $content = $window.Content
            $w = [int]$content.ActualWidth; $h = [int]$content.ActualHeight
            $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
            $bmp.Render($content)
            $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
            $fs = [IO.File]::Create("$env:WWT_SCREENSHOT-$i.png"); $enc.Save($fs); $fs.Close()
        }
        $global:WwtSync.StatsRun = $false
        $window.Close()
        $timer.Stop()
        return
    }

    # ------------------------------------------------------------ system tray
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $script:InTray = $false
    $script:ReallyExit = $false
    $ui.SettingTray.IsChecked = [bool]$script:AppSettings.Tray
    $ui.SettingTray.Add_Click({ $script:AppSettings.Tray = [bool]$script:ui.SettingTray.IsChecked; Save-WwtAppSettings $script:AppSettings })

    $tray = New-Object System.Windows.Forms.NotifyIcon
    $trayIcon = $null
    if ($env:WWT_APP_EXE -and (Test-Path -LiteralPath $env:WWT_APP_EXE)) { try { $trayIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($env:WWT_APP_EXE) } catch { } }
    if (-not $trayIcon) { $trayIcon = [System.Drawing.SystemIcons]::Application }
    $tray.Icon = $trayIcon
    $tray.Text = 'WhyWeTweakin'
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $openItem = $menu.Items.Add('Open WhyWeTweakin')
    $openItem.Font = New-Object System.Drawing.Font($openItem.Font, [System.Drawing.FontStyle]::Bold)
    $script:TrayBoostItem = $menu.Items.Add('Turn on Game Boost')
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $exitItem = $menu.Items.Add('Exit')
    $tray.ContextMenuStrip = $menu
    $script:Tray = $tray
    $openItem.Add_Click({ Show-WwtFromTray })
    $script:TrayBoostItem.Add_Click({ if ($script:Boost) { Stop-WwtBoost } else { Start-WwtBoost } })
    $exitItem.Add_Click({ $script:ReallyExit = $true; $script:ui.Window.Close() })
    $tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-WwtFromTray } })
    $menu.Add_Opening({ if ($script:Boost) { $script:TrayBoostItem.Text = 'Turn off Game Boost' } else { $script:TrayBoostItem.Text = 'Turn on Game Boost' } })

    function script:Update-WwtTrayText {
        $t = 'WhyWeTweakin'
        if ($script:Boost) { $t += " - Game Boost: $([string]$global:WwtSync.BoostStatus)" }
        if ($t.Length -gt 63) { $t = $t.Substring(0, 60) + '...' }
        $script:Tray.Text = $t
    }

    function script:Hide-WwtToTray {
        $u = $script:ui
        $script:InTray = $true
        $script:Tray.Visible = $true
        Write-WwtLog 'Running in the system tray.'
        Update-WwtTrayText
        $u.Window.Hide()
        # Nothing on screen to update, so stop the live graphs and the background sampler.
        $statsTimer.Stop()
        $global:WwtSync.StatsRun = $false
        $timer.Interval = [TimeSpan]::FromSeconds(2)
        if (-not $script:AppSettings.TrayTipShown) {
            $script:Tray.ShowBalloonTip(4000, 'WhyWeTweakin is still running', 'It is in the system tray. Right-click the icon to exit.', [System.Windows.Forms.ToolTipIcon]::Info)
            $script:AppSettings.TrayTipShown = $true
            Save-WwtAppSettings $script:AppSettings
        }
        [System.GC]::Collect()
        [void][WwtStats]::TrimMemory()
    }

    function script:Show-WwtFromTray {
        $u = $script:ui
        if (-not $script:InTray) { $u.Window.Activate(); return }
        $script:InTray = $false
        $script:Tray.Visible = $false
        if ($script:Offscreen) {
            # Started hidden at sign-in: bring the window to the middle of the screen the first time.
            $script:Offscreen = $false
            $wa = [System.Windows.SystemParameters]::WorkArea
            $u.Window.Left = $wa.Left + [math]::Max(0, ($wa.Width - $u.Window.Width) / 2)
            $u.Window.Top = $wa.Top + [math]::Max(0, ($wa.Height - $u.Window.Height) / 2)
        }
        $u.Window.Show()
        if ($u.Window.WindowState -eq 'Minimized') { $u.Window.WindowState = 'Normal' }
        $u.Window.Activate()
        $timer.Interval = [TimeSpan]::FromMilliseconds(200)
        $script:NetPrev = $null
        Start-WwtStatsSampler
        $statsTimer.Start()
        Update-WwtBoostView
    }

    $window.Add_StateChanged({ if ($script:ui.Window.WindowState -eq 'Minimized' -and $script:AppSettings.Tray -and -not $script:InTray) { Hide-WwtToTray } })
    $window.Add_Closed({
        $script:Tray.Visible = $false
        $script:Tray.Dispose()
        $script:ui.Window.Dispatcher.InvokeShutdown()
    })

    $window.Add_Closing({
        param($s, $e)
        if (-not $script:ReallyExit -and $script:AppSettings.Tray) { $e.Cancel = $true; Hide-WwtToTray; return }
        if ($script:Job) {
            $r = [System.Windows.MessageBox]::Show('A task is still running. Close anyway?', 'WhyWeTweakin', 'YesNo', 'Warning')
            if ($r -ne 'Yes') { $e.Cancel = $true; $script:ReallyExit = $false; return }
        }
        if ($script:Boost) { Stop-WwtBoost -WaitMs 8000 }
        $global:WwtSync.StatsRun = $false
    })
    if ($Minimized -and $script:AppSettings.Tray) {
        # Opened at sign-in: go straight to the tray.
        $window.WindowState = 'Normal'
        $window.WindowStartupLocation = 'Manual'
        $window.Left = -32000; $window.Top = -32000
        $window.ShowActivated = $false
        $script:Offscreen = $true
        $window.Add_ContentRendered({ if ($script:StartInTray) { $script:StartInTray = $false; Hide-WwtToTray } })
        $script:StartInTray = $true
    }
    if ($env:WWT_EXIT_AFTER) {
        # Tests only: exit by itself after this many seconds.
        $exitTimer = New-Object System.Windows.Threading.DispatcherTimer
        $exitTimer.Interval = [TimeSpan]::FromSeconds([int]$env:WWT_EXIT_AFTER)
        $exitTimer.Add_Tick({ $script:ReallyExit = $true; $script:ui.Window.Close() })
        $exitTimer.Start()
    }
    $window.Show()
    [System.Windows.Threading.Dispatcher]::Run()
    $timer.Stop(); $boostTimer.Stop(); $statsTimer.Stop()
}

Show-WwtGui
