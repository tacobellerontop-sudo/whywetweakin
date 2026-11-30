<#
    Checks the release build: run after "python tools/build.py --require-exe" on Windows.
        powershell -ExecutionPolicy Bypass -File .\tests\Test-Release.ps1
    It starts WhyWeTweakin.exe in screenshot mode, runs the built script from a folder with no config,
    and installs and uninstalls with install.ps1 into a temp folder.
#>
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
$script:Failures = 0
function Assert {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { Write-Host "  ok   $Message" -ForegroundColor Green }
    else { Write-Host "  FAIL $Message" -ForegroundColor Red; $script:Failures++ }
}

$work = Join-Path $env:TEMP ("wwt-release-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$exe = Join-Path $dist 'WhyWeTweakin.exe'
$version = ([regex]::Match((Get-Content -Raw (Join-Path $root 'wwt.ps1')), "WwtVersion = '([^']+)'")).Groups[1].Value

Write-Host 'Built files' -ForegroundColor Cyan
Assert (Test-Path $exe) 'WhyWeTweakin.exe built'
Assert ((Get-Item $exe).VersionInfo.ProductVersion -eq $version) "exe version is $version"
Assert (Test-Path (Join-Path $dist "WhyWeTweakin-v$version.zip")) 'zip built'

Write-Host 'Self-contained script' -ForegroundColor Cyan
Copy-Item (Join-Path $dist 'WhyWeTweakin.ps1') $work
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $work 'WhyWeTweakin.ps1') -List 2>&1 | Out-String
Assert ($out -match 'disable-telemetry') 'built script lists tweaks from its embedded config'

Write-Host 'WhyWeTweakin.exe' -ForegroundColor Cyan
$env:WWT_DATA = Join-Path $work 'data'
$env:WWT_SCREENSHOT = Join-Path $work 'exe'
$p = Start-Process -FilePath $exe -Wait -PassThru
Assert ($p.ExitCode -eq 0) "exe exits cleanly (code $($p.ExitCode))"
Assert (Test-Path (Join-Path $env:WWT_DATA 'app\WhyWeTweakin.ps1')) 'exe unpacked its script'
$shots = @(Get-ChildItem "$env:WWT_SCREENSHOT-*.png" -ErrorAction SilentlyContinue)
Assert ($shots.Count -ge 5) "exe opened the window ($($shots.Count) tabs rendered)"
Remove-Item Env:\WWT_SCREENSHOT

Write-Host 'Open without the admin prompt' -ForegroundColor Cyan
$protected = Join-Path $env:ProgramFiles 'WhyWeTweakin\WhyWeTweakin.exe'
Assert (Test-Path $protected) 'elevated start copied the exe to Program Files'
Assert ((Get-FileHash $protected).Hash -eq (Get-FileHash $exe).Hash) 'the Program Files copy matches'
$task = Get-ScheduledTask -TaskPath '\WhyWeTweakin\' -TaskName 'Open' -ErrorAction SilentlyContinue
Assert ([bool]$task) 'scheduled task \WhyWeTweakin\Open registered'
if ($task) {
    Assert ($task.Principal.RunLevel -eq 'Highest') 'the task runs with highest privileges'
    Assert ($task.Actions[0].Execute -eq $protected) 'the task starts the Program Files copy'
    $acl = (Get-Acl (Split-Path -Parent $protected)).Access | Where-Object { $_.IdentityReference -match 'Users$|Authenticated Users' -and $_.FileSystemRights -match 'Write|Modify|FullControl' -and $_.AccessControlType -eq 'Allow' }
    Assert (-not $acl) 'ordinary users cannot change the Program Files copy'
}

Write-Host 'Start in the system tray' -ForegroundColor Cyan
$env:WWT_EXIT_AFTER = '15'
$p = Start-Process -FilePath $exe -ArgumentList '-Minimized' -Wait -PassThru
Remove-Item Env:\WWT_EXIT_AFTER
$log = Get-Content (Join-Path $env:WWT_DATA 'wwt.log') -Raw -ErrorAction SilentlyContinue
Assert ($p.ExitCode -eq 0) "tray run exits cleanly (code $($p.ExitCode))"
Assert ($log -match 'Running in the system tray') 'started hidden in the system tray'
Assert ($log -notmatch 'ERROR:') 'no errors in the log'
if ($log -match 'ERROR:') { Write-Host $log }

Write-Host 'install.ps1' -ForegroundColor Cyan
$env:WWT_INSTALL_FROM = $exe
$env:WWT_INSTALL_DIR = Join-Path $work 'install'
$env:WWT_INSTALL_NOLAUNCH = '1'
$installer = Join-Path $root 'install.ps1'
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-Content -Raw '$installer' | Invoke-Expression" 2>&1 | Out-String
Write-Host $out
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\WhyWeTweakin'
$startLnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'WhyWeTweakin.lnk'
$deskLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'WhyWeTweakin.lnk'
Assert (Test-Path (Join-Path $env:WWT_INSTALL_DIR 'WhyWeTweakin.exe')) 'app installed'
Assert (Test-Path $startLnk) 'Start menu shortcut'
Assert (Test-Path $deskLnk) 'desktop shortcut'
$entry = Get-ItemProperty $key -ErrorAction SilentlyContinue
Assert ($entry -and $entry.DisplayVersion -eq $version) "listed in Settings > Apps as version $($entry.DisplayVersion)"
# Installing again (an update) must work while the old copy is in place.
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-Content -Raw '$installer' | Invoke-Expression" 2>&1 | Out-String
Assert ($out -match 'Installed WhyWeTweakin') 'reinstall over an existing copy'

$cmd = $entry.UninstallString
& cmd.exe /c $cmd
Start-Sleep -Seconds 3
Assert (-not (Test-Path $env:WWT_INSTALL_DIR)) 'uninstall removes the app folder'
Assert (-not (Test-Path $startLnk) -and -not (Test-Path $deskLnk)) 'uninstall removes the shortcuts'
Assert (-not (Test-Path $key)) 'uninstall removes the Settings > Apps entry'
Assert (-not (Test-Path (Split-Path -Parent $protected))) 'uninstall removes the Program Files copy'
Assert (-not (Get-ScheduledTask -TaskPath '\WhyWeTweakin\' -ErrorAction SilentlyContinue)) 'uninstall removes the scheduled tasks'

Remove-Item Env:\WWT_INSTALL_FROM, Env:\WWT_INSTALL_DIR, Env:\WWT_INSTALL_NOLAUNCH, Env:\WWT_DATA
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($script:Failures) { Write-Host "$script:Failures check(s) failed." -ForegroundColor Red; exit 1 }
Write-Host 'All release checks passed.' -ForegroundColor Green
