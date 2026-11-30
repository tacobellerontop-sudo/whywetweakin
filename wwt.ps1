<#
.SYNOPSIS
    WhyWeTweakin (WWT): a lightweight Windows tweaks utility.

.DESCRIPTION
    Debloat Windows, apply performance and privacy tweaks (each with an undo),
    install apps with winget, and manage startup apps.

    Run it from an elevated PowerShell window:
        irm https://raw.githubusercontent.com/tacobellerontop-sudo/whywetweakin/main/wwt.ps1 | iex

    Or from a local copy:
        powershell -ExecutionPolicy Bypass -File .\wwt.ps1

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
    [switch]$EngineOnly
)

$script:WwtVersion = '0.1.0'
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
        'ShellExperienceHost', 'TextInputHost', 'powershell', 'pwsh', 'conhost',
        'Discord', 'TeamSpeak', 'ts3client_win64', 'Mumble', 'Guilded', 'Zoom', 'ms-teams', 'Teams', 'Spotify', 'foobar2000',
        'MusicBee', 'AIMP', 'vlc', 'TIDAL', 'AppleMusic', 'obs64', 'obs32', 'Medal', 'ShareX', 'nvcontainer', 'NVIDIA Share',
        'NVIDIA Overlay', 'nvsphelper64', 'RadeonSoftware', 'AMDRSServ', 'RTSS', 'RTSSHooksLoader64', 'MSIAfterburner',
        'steam', 'steamwebhelper', 'EpicGamesLauncher', 'EpicWebHelper', 'Battle.net', 'EADesktop', 'upc', 'GalaxyClient',
        'RiotClientServices', 'EasyAntiCheat', 'EasyAntiCheat_EOS', 'BEService', 'BEService_x64', 'vgc', 'vgtray', 'FACEIT',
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

    function Find-WwtGame {
        param([string[]]$Custom, [string[]]$Folders)
        $custom = @($Custom | ForEach-Object { ($_ -replace '\.exe$', '').Trim() } | Where-Object { $_ })
        $best = $null
        $mySession = (Get-Process -Id $PID).SessionId
        foreach ($p in Get-Process) {
            if ($p.Id -eq $PID -or $p.SessionId -ne $mySession) { continue }
            $isGame = $custom -contains $p.ProcessName
            if (-not $isGame -and $p.ProcessName -notmatch $script:WwtBoostSkipNames) {
                $path = $null
                try { $path = $p.Path } catch { }
                if ($path) { foreach ($f in $Folders) { if ($path.StartsWith($f, [StringComparison]::OrdinalIgnoreCase)) { $isGame = $true; break } } }
            }
            if ($isGame -and (-not $best -or $p.WorkingSet64 -gt $best.WorkingSet64)) { $best = $p }
        }
        return $best
    }

    function Start-WwtBoostSession {
        param($Game, $Options)
        $s = @{ Process = $Game; Name = $Game.ProcessName; Started = Get-Date; Lowered = @{}; PrevPriority = $null; PrevScheme = $null; Timer = $false; Dir = $null }
        # Helper processes in the game's own folder are left alone (never for games that live in the Windows folder).
        try {
            $dir = (Split-Path -Parent $Game.Path).TrimEnd('\') + '\'
            if (-not $dir.StartsWith($env:SystemRoot, [StringComparison]::OrdinalIgnoreCase)) { $s.Dir = $dir }
        } catch { }
        Write-WwtLog "Game Boost: $($s.Name) started."
        if ($Options.GamePriority) {
            try {
                $old = [string]$Game.PriorityClass
                if (@('Normal', 'BelowNormal', 'Idle') -contains $old) { $Game.PriorityClass = 'High'; $s.PrevPriority = $old; Write-WwtLog '  Game priority set to High.' }
            } catch { Write-WwtLog '  The game (or its anti-cheat) does not allow priority changes. Skipped.' }
        }
        if ($Options.PowerPlan) {
            $current = Get-WwtActivePowerScheme
            $list = powercfg /list | Out-String
            $target = $null
            foreach ($line in ($list -split "`r?`n")) { if ($line -match 'WhyWeTweakin Performance|Ultimate Performance') { $target = ([regex]::Match($line, $script:WwtGuidPattern)).Value; break } }
            if (-not $target) { $target = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' }
            if ($current -and $current -ne $target) {
                powercfg /setactive $target 2>$null | Out-Null
                if ((Get-WwtActivePowerScheme) -eq $target) { $s.PrevScheme = $current; Write-WwtLog '  Switched to a high-performance power plan.' }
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
        if ($Session.Timer) { $cur = [uint32]0; [void][WwtNative]::NtSetTimerResolution(5000, $false, [ref]$cur) }
        $mins = [int]((Get-Date) - $Session.Started).TotalMinutes
        Write-WwtLog "Game Boost: $($Session.Name) closed after $mins min. Power plan, timer and $n app priorities put back." 'OK'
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
            try {
                if ($Session.Dir -and $p.Path -and $p.Path.StartsWith($Session.Dir, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $old = [string]$p.PriorityClass
                if (@('Normal', 'AboveNormal') -contains $old) {
                    $p.PriorityClass = 'BelowNormal'
                    $Session.Lowered[$p.Id] = @{ Process = $p; Prev = $old; Name = $p.ProcessName }
                    Write-WwtLog ("  Lowered {0} ({1:0.#}% CPU)." -f $p.ProcessName, $pct)
                }
            } catch { }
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
                if ($active) {
                    if ($Options.LowerBackground) { Update-WwtBackgroundPriority -Session $active -LastCpu $lastCpu }
                    $mins = [int]((Get-Date) - $active.Started).TotalMinutes
                    $Sync.BoostStatus = "Boosting $($active.Name): $mins min, $($active.Lowered.Count) background apps lowered"
                }
                for ($i = 0; $i -lt 6 -and $Sync.BoostRun; $i++) { Start-Sleep -Milliseconds 500 }
            }
        } finally {
            if ($active) { Stop-WwtBoostSession $active }
            $Sync.BoostStatus = 'Off'
            Write-WwtLog 'Game Boost is off.'
        }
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
    $s = @{ GamePriority = $true; LowerBackground = $true; PowerPlan = $true; Timer = $true; ClearStandby = $false; CustomGames = @() }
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
        Title="WhyWeTweakin" Width="1120" Height="760" MinWidth="820" MinHeight="560"
        WindowStartupLocation="CenterScreen" Background="#15171C" Foreground="#E6E8EE"
        FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
    <SolidColorBrush x:Key="Panel" Color="#1E2128"/>
    <SolidColorBrush x:Key="Line" Color="#2C303A"/>
    <SolidColorBrush x:Key="Muted" Color="#9AA1AE"/>
    <SolidColorBrush x:Key="Accent" Color="#4F8CFF"/>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="#E6E8EE"/>
      <Setter Property="Background" Value="#2A2E37"/>
      <Setter Property="Padding" Value="12,6"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#4F8CFF"/>
      <Setter Property="Foreground" Value="White"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E6E8EE"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#22252D"/>
      <Setter Property="Foreground" Value="#E6E8EE"/>
      <Setter Property="BorderBrush" Value="#2C303A"/>
      <Setter Property="CaretBrush" Value="#E6E8EE"/>
      <Setter Property="Padding" Value="6,4"/>
    </Style>
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#E6E8EE"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="T" Padding="18,9" Margin="0,0,4,0" CornerRadius="6,6,0,0" Background="Transparent">
              <ContentPresenter x:Name="C" ContentSource="Header" TextElement.Foreground="#9AA1AE" TextElement.FontSize="14"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="T" Property="Background" Value="#1E2128"/>
                <Setter TargetName="C" Property="TextElement.Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <DockPanel Background="#15171C">
    <Border DockPanel.Dock="Top" Padding="20,14" BorderBrush="{StaticResource Line}" BorderThickness="0,0,0,1">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button Name="RestorePointBtn" Content="Create restore point"/>
          <Button Name="UndoAllBtn" Content="Undo everything" Margin="0"/>
        </StackPanel>
        <StackPanel>
          <TextBlock Text="WhyWeTweakin" FontSize="22" FontWeight="SemiBold"/>
          <TextBlock Name="SubTitle" Foreground="{StaticResource Muted}" Text="Debloat, tune and tidy Windows. Every tweak can be undone."/>
        </StackPanel>
      </DockPanel>
    </Border>

    <Border DockPanel.Dock="Bottom" Height="150" Background="#101216" BorderBrush="{StaticResource Line}" BorderThickness="0,1,0,0">
      <DockPanel>
        <DockPanel DockPanel.Dock="Top" Margin="14,6,14,0">
          <TextBlock Name="BusyText" DockPanel.Dock="Right" Foreground="#4F8CFF"/>
          <TextBlock Text="Activity" Foreground="{StaticResource Muted}"/>
        </DockPanel>
        <TextBox Name="LogBox" IsReadOnly="True" BorderThickness="0" Background="#101216" Foreground="#C5CAD3"
                 FontFamily="Consolas" FontSize="12" Margin="10,4,10,8" VerticalScrollBarVisibility="Auto" TextWrapping="Wrap"/>
      </DockPanel>
    </Border>

    <TabControl Name="Tabs" Background="#1E2128" Foreground="#E6E8EE" BorderThickness="0" Margin="16,12,16,0" Padding="0">
      <TabItem Header="Tweaks">
        <DockPanel Margin="16">
          <StackPanel DockPanel.Dock="Top">
            <WrapPanel Margin="0,0,0,10">
              <TextBox Name="TweakSearch" Width="240" Margin="0,0,12,0" ToolTip="Search tweaks"/>
              <ComboBox Name="CategoryFilter" Width="210" Margin="0,0,12,0"/>
              <CheckBox Name="ShowSafe" Content="Safe" IsChecked="True" Margin="0,0,12,0"/>
              <CheckBox Name="ShowModerate" Content="Moderate" IsChecked="True" Margin="0,0,12,0"/>
              <CheckBox Name="ShowAdvanced" Content="Advanced" IsChecked="True" Margin="0,0,12,0"/>
            </WrapPanel>
            <WrapPanel Margin="0,0,0,10">
              <Button Name="SelectRecommendedBtn" Content="Select recommended"/>
              <Button Name="ClearTweaksBtn" Content="Clear selection"/>
              <Button Name="ApplyTweaksBtn" Content="Apply selected" Style="{StaticResource Primary}"/>
              <Button Name="UndoTweaksBtn" Content="Undo selected"/>
              <TextBlock Name="TweakCount" VerticalAlignment="Center" Foreground="{StaticResource Muted}" Margin="8,0,0,0"/>
            </WrapPanel>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Name="TweakPanel"/></ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Debloat">
        <DockPanel Margin="16">
          <StackPanel DockPanel.Dock="Top">
            <TextBlock TextWrapping="Wrap" Foreground="{StaticResource Muted}" Margin="0,0,0,10"
                       Text="Remove built-in Microsoft Store apps. Greyed-out apps are not installed. Apps with a Store link can be put back with Reinstall."/>
            <WrapPanel Margin="0,0,0,10">
              <Button Name="RefreshAppxBtn" Content="Refresh"/>
              <Button Name="SelectSafeBloatBtn" Content="Select safe to remove"/>
              <Button Name="RemoveBloatBtn" Content="Remove selected" Style="{StaticResource Primary}"/>
              <Button Name="ReinstallBloatBtn" Content="Reinstall selected"/>
              <CheckBox Name="DeprovisionCheck" Content="Also remove for new user accounts" Margin="4,0,0,0"/>
            </WrapPanel>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Name="BloatPanel"/></ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Install apps">
        <DockPanel Margin="16">
          <StackPanel DockPanel.Dock="Top">
            <TextBlock Name="WingetNote" TextWrapping="Wrap" Foreground="{StaticResource Muted}" Margin="0,0,0,10"
                       Text="Installs the official packages with winget. Tick apps, then Install."/>
            <WrapPanel Margin="0,0,0,10">
              <TextBox Name="AppSearch" Width="240" Margin="0,0,12,0" ToolTip="Search apps"/>
              <Button Name="CheckInstalledBtn" Content="Check what's installed"/>
              <Button Name="InstallAppsBtn" Content="Install selected" Style="{StaticResource Primary}"/>
              <Button Name="UninstallAppsBtn" Content="Uninstall selected"/>
              <Button Name="UpgradeAllBtn" Content="Update all apps"/>
              <Button Name="ClearAppsBtn" Content="Clear selection"/>
            </WrapPanel>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Name="AppPanel"/></ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Game Boost">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="16">
            <TextBlock TextWrapping="Wrap" Foreground="{StaticResource Muted}"
                       Text="An automatic game mode. While it's on, WhyWeTweakin watches for a game to start (anything in your Steam, Epic, Xbox, EA, Ubisoft, GOG, Battle.net or Riot folders, plus games you add below), gives it the PC's attention while it runs, and puts everything back the moment you close it. Leave this window open or minimized while you play."/>
            <StackPanel Orientation="Horizontal" Margin="0,14,0,16">
              <Button Name="BoostToggleBtn" Content="Turn on Game Boost" Style="{StaticResource Primary}" Padding="18,8"/>
              <TextBlock Name="BoostStatus" Text="Off" FontSize="14" VerticalAlignment="Center" Margin="8,0,0,0"/>
            </StackPanel>
            <TextBlock Text="While a game is running" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,6"/>
            <CheckBox Name="BoostPriority" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Give the game High CPU priority (some anti-cheats don't allow this; it is skipped then)."/></CheckBox>
            <CheckBox Name="BoostBackground" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Lower apps that keep using the CPU in the background. Voice chat, music, recording, overlays, launchers and anti-cheat are never touched."/></CheckBox>
            <CheckBox Name="BoostPower" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Switch to a high-performance power plan, and back to yours afterwards."/></CheckBox>
            <CheckBox Name="BoostTimer" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Hold the system timer at 0.5 ms for steadier frame pacing. On Windows 11 also apply the 'Let timer requests apply system-wide' tweak (Gaming)."/></CheckBox>
            <CheckBox Name="BoostStandby" Margin="0,4"><TextBlock TextWrapping="Wrap" Text="Clear standby memory when a game starts. Helps PCs with 16 GB of RAM or less that stutter after long sessions."/></CheckBox>
            <TextBlock Text="Extra games" FontSize="15" FontWeight="SemiBold" Margin="0,16,0,4"/>
            <TextBlock TextWrapping="Wrap" Foreground="{StaticResource Muted}" Text="For games installed somewhere else, type their .exe names separated by commas, for example: javaw.exe, osu!.exe"/>
            <TextBox Name="BoostCustom" Margin="0,6,0,0" MaxWidth="640" HorizontalAlignment="Left" MinWidth="400"/>
          </StackPanel>
        </ScrollViewer>
      </TabItem>

      <TabItem Header="Startup apps">
        <DockPanel Margin="16">
          <StackPanel DockPanel.Dock="Top">
            <TextBlock TextWrapping="Wrap" Foreground="{StaticResource Muted}" Margin="0,0,0,10"
                       Text="Programs that start when you sign in. Disabling uses the same switch as Task Manager, so nothing is deleted and you can turn it back on any time."/>
            <WrapPanel Margin="0,0,0,10">
              <Button Name="RefreshStartupBtn" Content="Refresh"/>
              <Button Name="DisableStartupBtn" Content="Disable selected" Style="{StaticResource Primary}"/>
              <Button Name="EnableStartupBtn" Content="Enable selected"/>
              <Button Name="OpenStartupLocationBtn" Content="Open file location"/>
              <Button Name="TaskManagerBtn" Content="Open Task Manager"/>
            </WrapPanel>
          </StackPanel>
          <ListView Name="StartupList" Background="#1E2128" Foreground="#E6E8EE" BorderBrush="#2C303A" SelectionMode="Extended">
            <ListView.View>
              <GridView>
                <GridViewColumn Header="Name" Width="230" DisplayMemberBinding="{Binding Name}"/>
                <GridViewColumn Header="Status" Width="80" DisplayMemberBinding="{Binding Status}"/>
                <GridViewColumn Header="Type" Width="120" DisplayMemberBinding="{Binding Kind}"/>
                <GridViewColumn Header="Scope" Width="140" DisplayMemberBinding="{Binding Scope}"/>
                <GridViewColumn Header="Command" Width="440" DisplayMemberBinding="{Binding Command}"/>
              </GridView>
            </ListView.View>
          </ListView>
        </DockPanel>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@

function New-WwtBrush { param([string]$Hex) return (New-Object System.Windows.Media.BrushConverter).ConvertFromString($Hex) }

$script:RiskColors = @{ safe = '#2F7D52'; moderate = '#A0701A'; advanced = '#A63D3D' }
$script:RiskLabels = @{ safe = 'Safe'; moderate = 'Moderate'; advanced = 'Advanced' }
$script:RiskOrder = @{ safe = 0; moderate = 1; advanced = 2 }

function New-WwtPill {
    param([string]$Text, [string]$Color, [string]$Foreground = '#FFFFFF')
    $b = New-Object System.Windows.Controls.Border
    $b.Background = New-WwtBrush $Color
    $b.CornerRadius = New-Object System.Windows.CornerRadius 9
    $b.Padding = New-Object System.Windows.Thickness 8, 1, 8, 1
    $b.Margin = New-Object System.Windows.Thickness 8, 0, 0, 0
    $b.VerticalAlignment = 'Center'
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text; $tb.FontSize = 11; $tb.Foreground = New-WwtBrush $Foreground
    $b.Child = $tb
    return $b
}

function New-WwtRow {
    param([string]$Title, [string]$Description, [object[]]$Pills)
    $check = New-Object System.Windows.Controls.CheckBox
    $check.Margin = New-Object System.Windows.Thickness 0, 0, 0, 0
    $check.VerticalContentAlignment = 'Top'
    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Margin = New-Object System.Windows.Thickness 6, -2, 0, 0
    $head = New-Object System.Windows.Controls.WrapPanel
    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $Title; $name.FontWeight = 'SemiBold'; $name.FontSize = 13.5
    [void]$head.Children.Add($name)
    foreach ($p in $Pills) { if ($p) { [void]$head.Children.Add($p) } }
    $status = New-Object System.Windows.Controls.TextBlock
    $status.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
    $status.Foreground = New-WwtBrush '#5FD08A'; $status.FontSize = 12; $status.VerticalAlignment = 'Center'
    [void]$head.Children.Add($status)
    [void]$stack.Children.Add($head)
    if ($Description) {
        $desc = New-Object System.Windows.Controls.TextBlock
        $desc.Text = $Description; $desc.TextWrapping = 'Wrap'; $desc.Foreground = New-WwtBrush '#9AA1AE'
        $desc.Margin = New-Object System.Windows.Thickness 0, 2, 0, 0
        [void]$stack.Children.Add($desc)
    }
    $check.Content = $stack
    $border = New-Object System.Windows.Controls.Border
    $border.Padding = New-Object System.Windows.Thickness 10, 8, 10, 8
    $border.Margin = New-Object System.Windows.Thickness 0, 0, 0, 4
    $border.CornerRadius = New-Object System.Windows.CornerRadius 6
    $border.Background = New-WwtBrush '#23262E'
    $border.Child = $check
    return @{ Border = $border; Check = $check; Status = $status; Name = $name }
}

function New-WwtHeader {
    param([string]$Text, [string]$Sub)
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness 0, 14, 0, 6
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $Text; $tb.FontSize = 16; $tb.FontWeight = 'SemiBold'
    [void]$sp.Children.Add($tb)
    if ($Sub) {
        $s = New-Object System.Windows.Controls.TextBlock
        $s.Text = $Sub; $s.Foreground = New-WwtBrush '#9AA1AE'; $s.TextWrapping = 'Wrap'
        [void]$sp.Children.Add($s)
    }
    return $sp
}

function Show-WwtGui {
    [xml]$xml = $script:WwtXaml
    $window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xml))
    if ($env:WWT_APP_EXE -and (Test-Path -LiteralPath $env:WWT_APP_EXE)) {
        # Started from WhyWeTweakin.exe: use its icon for the window and taskbar.
        try {
            Add-Type -AssemblyName System.Drawing
            $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($env:WWT_APP_EXE)
            $window.Icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($ico.Handle, [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
        } catch { }
    }
    $script:ui = @{ Window = $window }
    foreach ($n in $xml.SelectNodes('//*[@Name]')) { $nm = $n.GetAttribute('Name'); $script:ui[$nm] = $window.FindName($nm) }
    $ui = $script:ui
    $ui.SubTitle.Text = "Version $script:WwtVersion. Debloat, tune and tidy Windows. Every tweak can be undone."

    $global:WwtSync = [hashtable]::Synchronized(@{ Log = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]' })
    $script:Job = $null
    $script:ActionButtons = @('RestorePointBtn', 'UndoAllBtn', 'ApplyTweaksBtn', 'UndoTweaksBtn', 'RefreshAppxBtn', 'RemoveBloatBtn',
        'ReinstallBloatBtn', 'CheckInstalledBtn', 'InstallAppsBtn', 'UninstallAppsBtn', 'UpgradeAllBtn', 'RefreshStartupBtn',
        'DisableStartupBtn', 'EnableStartupBtn') | ForEach-Object { $ui[$_] }

    # ------------------------------------------------------------ background jobs
    function script:Start-WwtJob {
        param([string]$Title, [scriptblock]$Work, [hashtable]$Arguments, [scriptblock]$OnDone)
        if ($script:Job) { [void][System.Windows.MessageBox]::Show('Please wait for the current task to finish.', 'WhyWeTweakin'); return }
        foreach ($b in $script:ActionButtons) { $b.IsEnabled = $false }
        $script:ui.BusyText.Text = "Working: $Title"
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'STA'
        $rs.Open()
        $rs.SessionStateProxy.SetVariable('WwtSync', $global:WwtSync)
        $rs.SessionStateProxy.SetVariable('WwtEngineText', $script:WwtEngine.ToString())
        $rs.SessionStateProxy.SetVariable('WwtArgs', $Arguments)
        $ps = [powershell]::Create()
        $ps.Runspace = $rs
        [void]$ps.AddScript(". ([scriptblock]::Create(`$WwtEngineText))`n" + $Work.ToString())
        $script:Job = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); OnDone = $OnDone }
    }

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $timer.Add_Tick({
        $line = $null
        $sb = New-Object System.Text.StringBuilder
        while ($global:WwtSync.Log.TryDequeue([ref]$line)) { [void]$sb.AppendLine($line) }
        if ($sb.Length) { $script:ui.LogBox.AppendText($sb.ToString()); $script:ui.LogBox.ScrollToEnd() }
        $job = $script:Job
        if ($job -and $job.Handle.IsCompleted) {
            $result = $null
            try { $result = $job.PS.EndInvoke($job.Handle) } catch { $global:WwtSync.Log.Enqueue("[error] $($_.Exception.Message)") }
            foreach ($e in $job.PS.Streams.Error) { $global:WwtSync.Log.Enqueue("[error] $e") }
            $job.PS.Dispose(); $job.RS.Close()
            $script:Job = $null
            foreach ($b in $script:ActionButtons) { $b.IsEnabled = $true }
            $script:ui.BusyText.Text = ''
            if ($job.OnDone) { try { & $job.OnDone $result } catch { $global:WwtSync.Log.Enqueue("[error] $($_.Exception.Message)") } }
        }
    })
    $timer.Start()

    # ------------------------------------------------------------ tweaks tab
    $script:TweakRows = @{}
    $script:CategoryHeaders = @{}
    $risks = $script:TweakConfig.risks
    [void]$ui.CategoryFilter.Items.Add('All categories')
    foreach ($cat in $script:TweakConfig.categories) {
        $items = @($script:AllTweaks | Where-Object { $_.category -eq $cat } | Sort-Object { $script:RiskOrder[$_.risk] }, name)
        if (-not $items) { continue }
        [void]$ui.CategoryFilter.Items.Add($cat)
        $h = New-WwtHeader -Text "$cat ($($items.Count))"
        $script:CategoryHeaders[$cat] = $h
        [void]$ui.TweakPanel.Children.Add($h)
        foreach ($t in $items) {
            $pills = @(New-WwtPill $script:RiskLabels[$t.risk] $script:RiskColors[$t.risk])
            if ($t.action) { $pills += New-WwtPill 'One-time' '#3A3F4B' }
            if ($t.reboot) { $pills += New-WwtPill 'Restart' '#3A3F4B' } elseif ($t.signOut) { $pills += New-WwtPill 'Sign out' '#3A3F4B' }
            if ($t.recommended) { $pills += New-WwtPill 'Recommended' '#24406E' }
            $row = New-WwtRow -Title $t.name -Description $t.description -Pills $pills
            $row.Border.ToolTip = "id: $($t.id)`nSource: $(@($t.source) -join ', ')`n$($risks.($t.risk))"
            $row.Tweak = $t
            $script:TweakRows[$t.id] = $row
            [void]$ui.TweakPanel.Children.Add($row.Border)
            $row.Check.Add_Checked({ Update-WwtTweakCount })
            $row.Check.Add_Unchecked({ Update-WwtTweakCount })
        }
    }
    $ui.CategoryFilter.SelectedIndex = 0

    function script:Update-WwtTweakCount {
        $n = @($script:TweakRows.Values | Where-Object { $_.Check.IsChecked }).Count
        $script:ui.TweakCount.Text = "$n selected"
    }

    function script:Update-WwtTweakFilter {
        $q = $script:ui.TweakSearch.Text.Trim()
        $cat = [string]$script:ui.CategoryFilter.SelectedItem
        $show = @{ safe = [bool]$script:ui.ShowSafe.IsChecked; moderate = [bool]$script:ui.ShowModerate.IsChecked; advanced = [bool]$script:ui.ShowAdvanced.IsChecked }
        $visibleCats = @{}
        foreach ($row in $script:TweakRows.Values) {
            $t = $row.Tweak
            $ok = $show[$t.risk] -and ($cat -eq 'All categories' -or -not $cat -or $t.category -eq $cat)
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
            $row.Status.Text = $s
            if ($s -eq 'Already set') { $row.Status.Foreground = New-WwtBrush '#8FB3FF' } else { $row.Status.Foreground = New-WwtBrush '#5FD08A' }
        }
    }

    $ui.TweakSearch.Add_TextChanged({ Update-WwtTweakFilter })
    $ui.CategoryFilter.Add_SelectionChanged({ Update-WwtTweakFilter })
    foreach ($c in 'ShowSafe', 'ShowModerate', 'ShowAdvanced') { $ui[$c].Add_Click({ Update-WwtTweakFilter }) }

    $ui.SelectRecommendedBtn.Add_Click({
        foreach ($row in $script:TweakRows.Values) { $row.Check.IsChecked = [bool]$row.Tweak.recommended }
    })
    $ui.ClearTweaksBtn.Add_Click({ foreach ($row in $script:TweakRows.Values) { $row.Check.IsChecked = $false } })

    $tweakWork = {
        if ($WwtArgs.Mode -eq 'UndoAll') { Invoke-WwtUndoAll -AllTweaks $WwtArgs.All }
        elseif ($WwtArgs.Mode -eq 'RestorePoint') { [void](New-WwtRestorePoint) }
        else { Invoke-WwtTweakBatch -Tweaks $WwtArgs.Tweaks -Mode $WwtArgs.Mode -RestorePoint:$WwtArgs.RestorePoint }
    }
    $script:TweakWork = $tweakWork

    $ui.ApplyTweaksBtn.Add_Click({
        $sel = @($script:TweakRows.Values | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Tweak })
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Tick the tweaks you want first.', 'WhyWeTweakin'); return }
        $adv = @($sel | Where-Object { $_.risk -eq 'advanced' })
        if ($adv) {
            $names = ($adv | ForEach-Object { " - $($_.name)" }) -join "`n"
            $r = [System.Windows.MessageBox]::Show("These advanced tweaks can break things:`n`n$names`n`nApply them anyway?", 'WhyWeTweakin', 'YesNo', 'Warning')
            if ($r -ne 'Yes') { return }
        }
        $rp = $false
        if (@($sel | Where-Object { $_.risk -ne 'safe' })) {
            $r = [System.Windows.MessageBox]::Show('Create a System Restore point first? (Recommended for moderate and advanced tweaks.)', 'WhyWeTweakin', 'YesNoCancel', 'Question')
            if ($r -eq 'Cancel') { return }
            $rp = ($r -eq 'Yes')
        }
        Start-WwtJob -Title 'Applying tweaks' -Work $script:TweakWork -Arguments @{ Mode = 'Apply'; Tweaks = $sel; RestorePoint = $rp } -OnDone { Update-WwtTweakStatus }
    })
    $ui.UndoTweaksBtn.Add_Click({
        $sel = @($script:TweakRows.Values | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Tweak })
        if (-not $sel) { [void][System.Windows.MessageBox]::Show('Tick the tweaks you want to undo first.', 'WhyWeTweakin'); return }
        Start-WwtJob -Title 'Undoing tweaks' -Work $script:TweakWork -Arguments @{ Mode = 'Undo'; Tweaks = $sel } -OnDone { Update-WwtTweakStatus }
    })
    $ui.UndoAllBtn.Add_Click({
        $r = [System.Windows.MessageBox]::Show('Undo every tweak WhyWeTweakin has applied on this PC?', 'WhyWeTweakin', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
        Start-WwtJob -Title 'Undoing everything' -Work $script:TweakWork -Arguments @{ Mode = 'UndoAll'; All = $script:AllTweaks } -OnDone { Update-WwtTweakStatus }
    })
    $ui.RestorePointBtn.Add_Click({
        Start-WwtJob -Title 'Creating restore point' -Work $script:TweakWork -Arguments @{ Mode = 'RestorePoint' } -OnDone { }
    })

    # ------------------------------------------------------------ debloat tab
    $script:BloatRows = @()
    $groups = @(
        @{ Risk = 'safe'; Title = 'Safe to remove'; Sub = 'Promotional and rarely used apps. Nothing else depends on them.' },
        @{ Risk = 'moderate'; Title = 'Remove if you don''t use them'; Sub = 'Useful to some people: media player, camera, Xbox, Phone Link.' },
        @{ Risk = 'advanced'; Title = 'Advanced'; Sub = 'Other parts of Windows or games rely on these.' }
    )
    foreach ($g in $groups) {
        [void]$ui.BloatPanel.Children.Add((New-WwtHeader -Text $g.Title -Sub $g.Sub))
        foreach ($p in @($script:DebloatConfig.packages | Where-Object { $_.risk -eq $g.Risk } | Sort-Object name)) {
            $pills = @(New-WwtPill $script:RiskLabels[$p.risk] $script:RiskColors[$p.risk])
            if (-not $p.storeId) { $pills += New-WwtPill 'No reinstall' '#3A3F4B' }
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
            $row.Status.Foreground = New-WwtBrush '#9AA1AE'
        }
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

    # ------------------------------------------------------------ apps tab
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
        $ui.WingetNote.Text = 'winget was not found. Install or update "App Installer" from the Microsoft Store to use this tab.'
        $ui.WingetNote.Foreground = New-WwtBrush '#E0A84F'
    }
    $ui.AppSearch.Add_TextChanged({
        $q = $script:ui.AppSearch.Text.Trim()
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

    # ------------------------------------------------------------ startup tab
    function script:Update-WwtStartupList {
        try { $script:ui.StartupList.ItemsSource = @(Get-WwtStartupItems) }
        catch { Write-WwtLog "Could not read startup apps: $($_.Exception.Message)" 'WARN' }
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

    # ------------------------------------------------------------ game boost tab
    $script:Boost = $null
    $bs = Get-WwtBoostSettings
    $ui.BoostPriority.IsChecked = [bool]$bs.GamePriority
    $ui.BoostBackground.IsChecked = [bool]$bs.LowerBackground
    $ui.BoostPower.IsChecked = [bool]$bs.PowerPlan
    $ui.BoostTimer.IsChecked = [bool]$bs.Timer
    $ui.BoostStandby.IsChecked = [bool]$bs.ClearStandby
    $ui.BoostCustom.Text = (@($bs.CustomGames) -join ', ')
    $script:BoostControls = 'BoostPriority', 'BoostBackground', 'BoostPower', 'BoostTimer', 'BoostStandby', 'BoostCustom' | ForEach-Object { $ui[$_] }

    function script:Start-WwtBoost {
        $u = $script:ui
        $opts = @{
            GamePriority = [bool]$u.BoostPriority.IsChecked; LowerBackground = [bool]$u.BoostBackground.IsChecked
            PowerPlan = [bool]$u.BoostPower.IsChecked; Timer = [bool]$u.BoostTimer.IsChecked; ClearStandby = [bool]$u.BoostStandby.IsChecked
            CustomGames = @($u.BoostCustom.Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        Save-WwtBoostSettings $opts
        $global:WwtSync.BoostRun = $true
        $global:WwtSync.BoostStatus = 'Starting'
        $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
        $rs.SessionStateProxy.SetVariable('WwtSync', $global:WwtSync)
        $rs.SessionStateProxy.SetVariable('WwtEngineText', $script:WwtEngine.ToString())
        $rs.SessionStateProxy.SetVariable('WwtArgs', $opts)
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        [void]$ps.AddScript(". ([scriptblock]::Create(`$WwtEngineText))`nInvoke-WwtGameBoostLoop -Sync `$WwtSync -Options `$WwtArgs")
        $script:Boost = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke() }
        $u.BoostToggleBtn.Content = 'Turn off Game Boost'
        foreach ($c in $script:BoostControls) { $c.IsEnabled = $false }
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
        try { [void]$b.PS.EndInvoke($b.Handle) } catch { $global:WwtSync.Log.Enqueue("[error] $($_.Exception.Message)") }
        foreach ($e in $b.PS.Streams.Error) { $global:WwtSync.Log.Enqueue("[error] $e") }
        $b.PS.Dispose(); $b.RS.Close()
        $script:Boost = $null
        $script:ui.BoostToggleBtn.Content = 'Turn on Game Boost'
        $script:ui.BoostToggleBtn.IsEnabled = $true
        foreach ($c in $script:BoostControls) { $c.IsEnabled = $true }
    }

    $ui.BoostToggleBtn.Add_Click({ if ($script:Boost) { Stop-WwtBoost } else { Start-WwtBoost } })
    $boostTimer = New-Object System.Windows.Threading.DispatcherTimer
    $boostTimer.Interval = [TimeSpan]::FromMilliseconds(500)
    $boostTimer.Add_Tick({
        if ($script:Boost) { $script:ui.BoostStatus.Text = [string]$global:WwtSync.BoostStatus; Complete-WwtBoost }
        else { $script:ui.BoostStatus.Text = 'Off' }
    })
    $boostTimer.Start()

    # ------------------------------------------------------------ first load
    $window.Add_ContentRendered({
        Write-WwtLog "WhyWeTweakin $script:WwtVersion ready. $($script:AllTweaks.Count) tweaks loaded."
        Write-WwtLog "Undo data and a log are kept in $(Get-WwtDataDir)"
        Update-WwtTweakStatus
        Update-WwtTweakCount
        Update-WwtStartupList
        Start-WwtJob -Title 'Checking installed apps' -Work $script:AppxWork -Arguments @{ Mode = 'List' } -OnDone { param($r) Update-WwtBloatRows @($r) }
    })
    if ($env:WWT_SCREENSHOT) {
        # CI only: render each tab to a PNG instead of showing the window.
        Update-WwtTweakStatus; Update-WwtTweakCount; Update-WwtStartupList
        foreach ($row in @($script:TweakRows.Values)) { $row.Check.IsChecked = [bool]$row.Tweak.recommended }
        $window.ShowActivated = $false
        $window.Show()
        for ($i = 0; $i -lt $ui.Tabs.Items.Count; $i++) {
            $ui.Tabs.SelectedIndex = $i
            $window.Dispatcher.Invoke([action] { }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
            $content = $window.Content
            $w = [int]$content.ActualWidth; $h = [int]$content.ActualHeight
            $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
            $bmp.Render($content)
            $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
            $fs = [IO.File]::Create("$env:WWT_SCREENSHOT-$i.png"); $enc.Save($fs); $fs.Close()
        }
        $window.Close()
        $boostTimer.Stop()
        $timer.Stop()
        return
    }
    $window.Add_Closing({
        param($s, $e)
        if ($script:Job) {
            $r = [System.Windows.MessageBox]::Show('A task is still running. Close anyway?', 'WhyWeTweakin', 'YesNo', 'Warning')
            if ($r -ne 'Yes') { $e.Cancel = $true; return }
        }
        if ($script:Boost) { Stop-WwtBoost -WaitMs 8000 }
    })
    [void]$window.ShowDialog()
    $timer.Stop(); $boostTimer.Stop()
}

Show-WwtGui
