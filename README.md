# WhyWeTweakin

A lightweight Windows 10/11 tweaks utility. One PowerShell script, no install.

![Home page](docs/screenshots/home.png)

![Home page in dark mode](docs/screenshots/home-dark.png)

- **Home**: live CPU, memory, GPU and network graphs, your hardware, free space on each drive, and the busiest apps right now.
- **Tweaks**: a switch on each of 191 performance, privacy, gaming, network and interface tweaks, grouped by what they do and labelled Safe, Moderate or Advanced, each with a one-line explanation. Flip a switch to turn a tweak on and flip it back to undo it, or turn on the recommended set in one click.
- **Debloat**: remove built-in Store apps (Xbox, Clipchamp, News, Solitaire and so on), and reinstall them from the Store later.
- **Install apps**: pick from about 80 common apps and install, update or uninstall them with winget.
- **Game Boost**: an automatic game mode. It spots a game starting, gives it High priority, lowers busy background apps (never voice chat, music, recording or anti-cheat), switches to a performance power plan, holds a 0.5 ms timer, and puts everything back when the game closes. It learns which apps got in the way of each game and moves them aside straight away next time, and keeps a history of your sessions. It can turn itself on when the app opens, and the app can open minimized when you sign in.
- **Startup apps**: see everything that starts when you sign in and turn entries off or on.
- **Cleaner**: scan and clean temp files, Windows Update and Delivery Optimization caches, error reports and crash dumps, old logs, the thumbnail cache, the Recycle Bin, browser and app caches (never passwords, history or sign-ins) and shader caches. It only deletes files inside those folders, skips files in use, and never follows links out of them. Cleaning can't be undone, so it asks first.
- **Diagnostics**: a read-only health check (Windows Update, pending restart, free space, drive health and wear, drivers, battery wear, blue screens, unexpected shutdowns, app crashes, antivirus, firewall, UAC, Secure Boot, TPM, restore points, internet and DNS) that says what to do about anything it finds, with a saved report and shortcuts to System File Checker, DISM, chkdsk, the memory test, the battery report and reliability history.
- **Undo**: every tweak records the exact values it changes and puts them back on undo. There's also a one-click "Undo everything" and a restore point button.
- **System tray**: closing or minimizing the window keeps WhyWeTweakin in the tray, where it pauses the live graphs and uses almost nothing. Game Boost keeps working there. Right-click the icon to exit, or turn this off in Settings.
- **Updates**: the app checks for a new version when it opens and asks before updating. You can skip a version or turn the check off in Settings.

![Tweaks page](docs/screenshots/tweaks.png)

![Cleaner page](docs/screenshots/cleaner.png)

![Diagnostics page](docs/screenshots/diagnostics.png)

![Game Boost page](docs/screenshots/game-boost.png)

## Install

Open PowerShell (no need for administrator) and run:

```powershell
irm https://raw.githubusercontent.com/tacobellerontop-sudo/whywetweakin/main/install.ps1 | iex
```

This downloads the [latest release](https://github.com/tacobellerontop-sudo/whywetweakin/releases/latest), installs it for your account in `%LOCALAPPDATA%\Programs\WhyWeTweakin`, adds Start menu and desktop shortcuts, and opens it. The app needs administrator rights because tweaks change system settings, but Windows only asks the first time: with that approval it keeps a copy in `%ProgramFiles%\WhyWeTweakin` (which only administrators can change) and a scheduled task that opens it, so later starts don't prompt. The app also tells you when there's a new version and can update itself. To remove it, uninstall **WhyWeTweakin** from Settings > Apps; Windows asks once more so it can remove the Program Files copy and the task (the tweaks you applied stay, and so does their undo data).

Prefer not to install? Download **WhyWeTweakin.exe** from the [releases page](https://github.com/tacobellerontop-sudo/whywetweakin/releases/latest) and double-click it.

To run the current development version without installing, open PowerShell as administrator and run:

```powershell
irm https://raw.githubusercontent.com/tacobellerontop-sudo/whywetweakin/main/wwt.ps1 | iex
```

## Risk levels

| Level | Meaning |
|---|---|
| **Safe** | Comfort and privacy settings. Nothing stops working, and undo puts it back exactly. |
| **Moderate** | Turns off a feature some people use (search indexing, printing, Xbox, sleep options). Read the description first. |
| **Advanced** | Can break hardware, updates, networking or security. Create a restore point and only use it if you know why you need it. |

"Turn on recommended" switches on 36 safe tweaks that suit nearly everyone. The app asks before applying anything Advanced and offers a restore point before anything that isn't Safe.

The full list, with descriptions and where each tweak came from, is in [docs/TWEAKS.md](docs/TWEAKS.md).

## How undo works

Before a tweak changes anything, WhyWeTweakin saves what was there: the registry value (or the fact it didn't exist), the service start type, whether a scheduled task was enabled, and the power plan index. Undo writes those saved values back, so you return to *your* previous setting, not a guessed Windows default.

If two tweaks change the same value, undoing one leaves the value alone until the other is undone too. Script-based tweaks (for example the power plan or DNS ones) save what they need in the same way.

Undo data and a log live in `%LOCALAPPDATA%\WhyWeTweakin`. The few one-time actions (deleting temp files, deep disk cleanup) are labelled "One-time" and have nothing to undo.

## Command line

```powershell
.\wwt.ps1 -List                                  # show every tweak id
.\wwt.ps1 -Preset recommended -RestorePoint      # apply the recommended set
.\wwt.ps1 -Apply disable-telemetry,dark-mode     # apply specific tweaks
.\wwt.ps1 -Undo dark-mode                        # undo specific tweaks
.\wwt.ps1 -UndoAll                               # undo everything WhyWeTweakin applied
.\wwt.ps1 -GameBoost                            # run Game Boost in the console (Ctrl+C stops it)
```

## Project layout

| Path | What it is |
|---|---|
| `wwt.ps1` | The whole app: engine, window and command line. |
| `config/tweaks.json` | Every tweak: category, risk, description, and the registry values, services, tasks, power settings or scripts it changes. |
| `config/debloat.json` | Store apps the Debloat tab can remove, with their risk and Store ID for reinstalling. |
| `config/apps.json` | Apps the Install tab offers, by winget ID. |
| `install.ps1` | The one-line installer: downloads the latest release, adds shortcuts and an uninstall entry. |
| `tools/launcher/` | Source of `WhyWeTweakin.exe`, a small C# launcher that runs the embedded script without a console window. |
| `tools/build.py` | Builds the release files into `dist/`. The `.exe` is built on Windows only. |
| `tests/Invoke-Tests.ps1` | Applies and undoes real tweaks on a Windows machine and checks everything is restored. CI runs it on every pull request. |
| `tests/Test-Release.ps1` | Starts the built `.exe`, and installs and uninstalls with `install.ps1`. |
| `tools/check_config.py` | Validates the JSON files and regenerates `docs/TWEAKS.md`. |

Adding a tweak usually means adding one JSON entry. Run `python3 tools/check_config.py` afterwards.

## Releasing

Bump `$script:WwtVersion` in `wwt.ps1`, merge to `main`, then push a matching tag (`git tag v0.2.0 && git push origin v0.2.0`). The Release workflow builds the `.exe`, checks it on Windows, and publishes the release. The installer always picks up the newest one.

## Notes

- Requires Windows 10 or 11 and administrator rights. It runs in Windows PowerShell 5.1, which every Windows PC has; if you start it from PowerShell 7 it reopens itself in 5.1.
- Tweaks that change your user settings (`HKCU`) apply to the account that runs the elevated window. If you elevate with a different admin account, run it while signed in as that account.
- Game Boost only runs while WhyWeTweakin is open (minimized is fine). It finds games in the usual Steam, Epic, Xbox, EA, Ubisoft, GOG, Battle.net and Riot folders on every drive; add others by .exe name.
- The app list uses winget. If the Install tab says winget is missing, install or update **App Installer** from the Microsoft Store.

## Credits

The tweak list was gathered from Chris Titus Tech's [WinUtil](https://github.com/ChrisTitusTech/winutil) (MIT licensed) and [FrozenTweaks](https://frozentweaks.com/tweaks), then deduplicated and re-sorted. WhyWeTweakin is an independent project and not affiliated with either.
