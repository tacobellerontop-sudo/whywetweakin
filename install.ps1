<#
.SYNOPSIS
    Installs the latest release of WhyWeTweakin for the current user.

.DESCRIPTION
    Run it from any PowerShell window (administrator rights are not needed to install):
        irm https://raw.githubusercontent.com/tacobellerontop-sudo/whywetweakin/main/install.ps1 | iex

    It downloads WhyWeTweakin.exe from the latest GitHub release into
    %LOCALAPPDATA%\Programs\WhyWeTweakin, adds Start menu and desktop shortcuts and an
    entry in Settings > Apps so it can be uninstalled, then starts the app.
    The first start asks for administrator rights once. The app then keeps a copy in
    %ProgramFiles%\WhyWeTweakin and a scheduled task, so later starts don't ask again.
    Running it again updates to the newest release.

    Environment variables (mostly for testing):
        WWT_INSTALL_FROM       install this local .exe instead of downloading
        WWT_INSTALL_DIR        install folder (default %LOCALAPPDATA%\Programs\WhyWeTweakin)
        WWT_INSTALL_NOLAUNCH   set to 1 to skip starting the app afterwards
        WWT_INSTALL_NODESKTOP  set to 1 to skip the desktop shortcut
#>
& {
    $ErrorActionPreference = 'Stop'
    $repo = 'tacobellerontop-sudo/whywetweakin'
    $name = 'WhyWeTweakin'

    $dir = $env:WWT_INSTALL_DIR
    if (-not $dir) { $dir = Join-Path $env:LOCALAPPDATA "Programs\$name" }
    $exe = Join-Path $dir "$name.exe"
    $startMenu = Join-Path ([Environment]::GetFolderPath('Programs')) "$name.lnk"
    $desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) "$name.lnk"
    $uninstallKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$name"

    try {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $tmp = Join-Path $dir "$name.exe.download"
        if ($env:WWT_INSTALL_FROM) {
            Write-Host "Installing $name from $env:WWT_INSTALL_FROM"
            Copy-Item -LiteralPath $env:WWT_INSTALL_FROM -Destination $tmp -Force
        } else {
            $url = "https://github.com/$repo/releases/latest/download/$name.exe"
            Write-Host "Downloading the latest $name release..." -ForegroundColor Cyan
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            (New-Object System.Net.WebClient).DownloadFile($url, $tmp)
        }
        $bytes = [IO.File]::ReadAllBytes($tmp)
        if ($bytes.Length -lt 1024 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw 'The download is not a Windows program. Try again later.' }

        # A running .exe can't be overwritten, but it can be renamed out of the way.
        $old = "$exe.old"
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $exe) { Move-Item -LiteralPath $exe -Destination $old -Force }
        Move-Item -LiteralPath $tmp -Destination $exe -Force
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
        $version = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion

        $shell = New-Object -ComObject WScript.Shell
        $links = @($startMenu)
        if ($env:WWT_INSTALL_NODESKTOP -ne '1') { $links += $desktop }
        foreach ($path in $links) {
            $lnk = $shell.CreateShortcut($path)
            $lnk.TargetPath = $exe
            $lnk.WorkingDirectory = $dir
            $lnk.IconLocation = "$exe,0"
            $lnk.Description = 'Windows tweaks, debloat, apps, Game Boost and startup apps'
            $lnk.Save()
        }

        $uninstaller = Join-Path $dir 'uninstall.ps1'
        $uninstallText = @'
# Removes the WhyWeTweakin app. Tweaks you applied stay applied, and the undo data in
# %LOCALAPPDATA%\WhyWeTweakin is kept so a later install can still undo them.
$ErrorActionPreference = 'SilentlyContinue'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
# The copy in Program Files and the scheduled tasks need administrator rights to remove, so Windows asks once.
$exe = Join-Path $dir 'WhyWeTweakin.exe'
$elevated = (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'WhyWeTweakin')) -or [bool](Get-ScheduledTask -TaskPath '\WhyWeTweakin\' -ErrorAction SilentlyContinue)
if ($elevated -and (Test-Path -LiteralPath $exe)) { Start-Process -FilePath $exe -ArgumentList '--remove-elevation' -Verb RunAs -Wait }
Get-Process -Name 'WhyWeTweakin' | Where-Object { $_.Path -like "$dir\*" } | Stop-Process -Force
Remove-Item -LiteralPath '__STARTMENU__' -Force
Remove-Item -LiteralPath '__DESKTOP__' -Force
Remove-Item -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\WhyWeTweakin' -Recurse -Force
Set-Location $env:TEMP
Start-Sleep -Milliseconds 500
Remove-Item -LiteralPath $dir -Recurse -Force
'@
        $uninstallText = $uninstallText.Replace('__STARTMENU__', $startMenu.Replace("'", "''")).Replace('__DESKTOP__', $desktop.Replace("'", "''"))
        [IO.File]::WriteAllText($uninstaller, $uninstallText)

        New-Item -Path $uninstallKey -Force | Out-Null
        $values = @{
            DisplayName = $name; DisplayVersion = "$version"; Publisher = $name; DisplayIcon = "$exe,0"
            InstallLocation = $dir; URLInfoAbout = "https://github.com/$repo"
            UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$uninstaller`""
        }
        foreach ($k in $values.Keys) { Set-ItemProperty -Path $uninstallKey -Name $k -Value $values[$k] }
        Set-ItemProperty -Path $uninstallKey -Name NoModify -Value 1 -Type DWord
        Set-ItemProperty -Path $uninstallKey -Name NoRepair -Value 1 -Type DWord
        Set-ItemProperty -Path $uninstallKey -Name EstimatedSize -Value ([int]($bytes.Length / 1KB)) -Type DWord

        Write-Host "Installed $name $version to $dir" -ForegroundColor Green
        Write-Host 'Open it any time from the Start menu or the desktop shortcut.'
        if ($env:WWT_INSTALL_NOLAUNCH -ne '1') {
            Write-Host 'Starting it now. Windows asks for administrator rights the first time only.'
            try { Start-Process -FilePath $exe -WorkingDirectory $dir }
            catch { Write-Host 'Not started (administrator rights were declined). Open it from the Start menu when you are ready.' -ForegroundColor Yellow }
        }
    } catch {
        Write-Host "Install failed: $($_.Exception.Message)" -ForegroundColor Red
        if (Test-Path -LiteralPath (Join-Path $dir "$name.exe.download")) { Remove-Item -LiteralPath (Join-Path $dir "$name.exe.download") -Force -ErrorAction SilentlyContinue }
    }
}
