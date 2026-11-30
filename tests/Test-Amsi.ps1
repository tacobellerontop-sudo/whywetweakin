<#
    Scans the built script and each tweak's script with the antivirus (AMSI), the same check
    Windows PowerShell runs before it executes a script. Fails if anything is flagged.
        powershell -ExecutionPolicy Bypass -File .\tests\Test-Amsi.ps1 [-Path dist\WhyWeTweakin.ps1]
#>
param([string]$Path)
$root = Split-Path -Parent $PSScriptRoot
if (-not $Path) { $Path = Join-Path $root 'dist\WhyWeTweakin.ps1' }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WwtAmsi {
    [DllImport("amsi.dll", CharSet = CharSet.Unicode)] static extern int AmsiInitialize(string app, out IntPtr ctx);
    [DllImport("amsi.dll")] static extern int AmsiOpenSession(IntPtr ctx, out IntPtr session);
    [DllImport("amsi.dll", CharSet = CharSet.Unicode)] static extern int AmsiScanString(IntPtr ctx, string text, string name, IntPtr session, out int result);
    static IntPtr ctx, session;
    public static int Scan(string text, string name) {
        if (ctx == IntPtr.Zero) { AmsiInitialize("PowerShell_C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe_10.0.19041.1", out ctx); AmsiOpenSession(ctx, out session); }
        int r; int hr = AmsiScanString(ctx, text, name, session, out r);
        if (hr != 0) return hr;
        return r;
    }
}
'@
if ($env:CI) {
    # Build machines usually have real-time protection off; turn it on and update signatures so AMSI scans like a normal PC.
    try { Set-MpPreference -DisableRealtimeMonitoring $false -ErrorAction Stop } catch { Write-Host "Could not turn on real-time protection: $($_.Exception.Message)" }
    try { Update-MpSignature -ErrorAction Stop } catch { Write-Host "Could not update signatures: $($_.Exception.Message)" }
    Start-Sleep -Seconds 5
}
$status = Get-MpComputerStatus -ErrorAction SilentlyContinue
Write-Host "Defender: AMServiceEnabled=$($status.AMServiceEnabled) RealTime=$($status.RealTimeProtectionEnabled) Engine=$($status.AMEngineVersion) Sigs=$($status.AntivirusSignatureVersion)"
$probe = 0
for ($i = 0; $i -lt 24; $i++) {
    $probe = [WwtAmsi]::Scan('AMSI Test Sample: 7e72c3ce-861b-4339-8740-0ac1484c1386', 'probe')
    if ($probe -ge 32768) { break }
    if ($i -eq 0 -and $env:CI) { & "$env:ProgramFiles\Windows Defender\MpCmdRun.exe" -SignatureUpdate | Out-Host }
    Start-Sleep -Seconds 5
}
Write-Host "AMSI test sample result: $probe (32768 or more means the scanner is working)"
if ($probe -lt 32768) {
    Write-Host 'AMSI is not active on this machine. Falling back to a Defender file scan.' -ForegroundColor Yellow
    $mp = "$env:ProgramFiles\Windows Defender\MpCmdRun.exe"
    $files = @($Path) + @($env:WWT_EXTRA_SCAN -split ';' | Where-Object { $_ })
    $bad = 0
    foreach ($f in $files) {
        if (-not (Test-Path $f)) { continue }
        $out = & $mp -Scan -ScanType 3 -File $f -DisableRemediation 2>&1 | Out-String
        Write-Host "--- $f`n$out"
        if ($out -match 'found \d+ threats' -and $out -notmatch 'found no threats') { $bad++ }
    }
    if ($bad) { exit 1 } else { exit 0 }
}

$flagged = 0
function Test-Text { param([string]$Text, [string]$Name)
    $r = [WwtAmsi]::Scan($Text, $Name)
    if ($r -ge 32768) { Write-Host "  FLAGGED $Name ($r)" -ForegroundColor Red; $script:flagged++; return $true }
    return $false
}
$files = @($Path, (Join-Path $root 'wwt.ps1'), (Join-Path $root 'install.ps1')) | Where-Object { Test-Path $_ }
foreach ($f in $files) {
    $text = [IO.File]::ReadAllText($f)
    if (Test-Text $text $f) {
        # Narrow it down: halve the flagged range until the smallest flagged block of lines is found.
        $lines = $text -split "`r?`n"
        $size = 400
        for ($i = 0; $i -lt $lines.Count; $i += 200) {
            $chunk = ($lines[$i..([math]::Min($lines.Count, $i + $size) - 1)]) -join "`n"
            if ([WwtAmsi]::Scan($chunk, "$f lines $($i+1)") -ge 32768) { Write-Host "    lines $($i+1)-$($i+$size) flagged" -ForegroundColor Red
                for ($j = $i; $j -lt [math]::Min($lines.Count, $i + $size); $j += 20) {
                    $c2 = ($lines[$j..([math]::Min($lines.Count, $j + 60) - 1)]) -join "`n"
                    if ([WwtAmsi]::Scan($c2, "x") -ge 32768) { Write-Host "      lines $($j+1)-$($j+60) flagged: $($lines[$j].Trim())" }
                }
            }
        }
    } else { Write-Host "  ok $f" -ForegroundColor Green }
}
$cfg = Get-Content (Join-Path $root 'config\tweaks.json') -Raw | ConvertFrom-Json
foreach ($t in $cfg.tweaks) {
    foreach ($k in 'apply', 'undo') { if ($t.$k) { [void](Test-Text $t.$k "$($t.id) $k") } }
}
if ($flagged) { Write-Host "$flagged item(s) flagged by the antivirus." -ForegroundColor Red; exit 1 }
Write-Host 'Nothing flagged by the antivirus.' -ForegroundColor Green
