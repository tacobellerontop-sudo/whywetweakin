# Tweak list

Generated from `config/tweaks.json` by `tools/check_config.py`. Don't edit by hand.

191 tweaks. Sources: [WinUtil](https://github.com/ChrisTitusTech/winutil) and [FrozenTweaks](https://frozentweaks.com/tweaks); tweaks both had are merged into one entry.

## Risk levels

- **Safe** (83): Comfort and privacy settings. Nothing stops working, and undo puts it back exactly.
- **Moderate** (68): Turns off a feature some people use (search indexing, printing, Xbox, sleep options). Read the description first.
- **Advanced** (40): Can break hardware, updates, networking or security. Create a restore point and only use if you know why you need it.

Every tweak except the one-time cleanup actions can be undone. WhyWeTweakin records the exact value of every registry entry, service, scheduled task and power setting before changing it, and puts that value back on undo.

## Privacy & Telemetry

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Block app diagnostics access `block-app-diagnostics` _(recommended)_ | Safe | Stops Store apps from reading information about the other apps you are running. | FrozenTweaks |
| Opt out of PowerShell and .NET telemetry `devtools-telemetry-optout` _(recommended, sign out)_ | Safe | Sets the official opt-out variables so PowerShell 7 and the .NET SDK stop sending usage data, for all users. | WinUtil + FrozenTweaks |
| Stop typing and inking data collection `disable-typing-inking-data` _(recommended)_ | Safe | Stops Windows learning from what you type and write to build a personal dictionary, and stops harvesting contacts for it. | WinUtil + FrozenTweaks |
| Turn off activity history `disable-activity-history` _(recommended)_ | Safe | Stops Windows from recording and uploading what you do (the old Timeline). Clipboard history keeps working. | WinUtil + FrozenTweaks |
| Turn off advertising ID `disable-advertising-id` _(recommended)_ | Safe | Stops apps from using your advertising ID and turns off ads tailored from your diagnostic data. | WinUtil + FrozenTweaks |
| Turn off app launch tracking `disable-app-launch-tracking` _(recommended)_ | Safe | Stops Windows recording which apps you open. The Start menu's most-used list will be empty. | WinUtil + FrozenTweaks |
| Turn off cloud search `disable-cloud-search` _(recommended)_ | Safe | Stops Windows Search looking in your Microsoft or work account and keeping a search history. | FrozenTweaks |
| Turn off compatibility and CEIP telemetry `disable-ceip-tasks` _(recommended)_ | Safe | Turns off the Customer Experience Improvement Program, the app compatibility inventory, and the scheduled tasks that collect and send that data. | FrozenTweaks |
| Turn off feedback prompts `disable-feedback-prompts` _(recommended)_ | Safe | Stops Windows asking you to rate it or give feedback. | WinUtil + FrozenTweaks |
| Turn off Office telemetry `disable-office-telemetry` _(recommended)_ | Safe | Sets Microsoft Office policies that stop usage and diagnostic data being sent. | FrozenTweaks |
| Turn off online speech recognition `disable-online-speech` _(recommended)_ | Safe | Keeps voice input on your PC instead of sending it to Microsoft's cloud speech service. | WinUtil + FrozenTweaks |
| Turn off telemetry `disable-telemetry` _(recommended)_ | Safe | Sets diagnostic data to the minimum and turns off the Connected User Experiences (DiagTrack) service that uploads it. | WinUtil + FrozenTweaks |
| Turn off Windows Error Reporting `disable-error-reporting` _(recommended)_ | Safe | Stops crash reports from being sent to Microsoft and the popups that ask about them. | WinUtil + FrozenTweaks |
| Turn off Windows Recall `disable-recall` _(recommended)_ | Safe | Blocks Recall from taking snapshots of your screen (Copilot+ PCs only; does nothing elsewhere). | WinUtil + FrozenTweaks |
| Stop Defender sending file samples `disable-defender-sample-submission` | Moderate | Stops Microsoft Defender from uploading suspicious files for cloud analysis. Protection still runs, but new threats may be caught later. | WinUtil |
| Turn off clipboard history and sync `disable-clipboard-sync` | Moderate | Turns off Win+V clipboard history and syncing your clipboard to other devices. | FrozenTweaks |
| Turn off Copilot `disable-copilot` | Moderate | Hides and blocks Windows Copilot and turns off the AI features in Notepad. Windows may show these settings as managed by your organization. | WinUtil + FrozenTweaks |
| Turn off Find My Device `disable-find-my-device` | Moderate | Stops sending this PC's location to your Microsoft account. You will not be able to locate it if it is lost or stolen. | FrozenTweaks |
| Turn off location tracking `disable-location` | Moderate | Blocks location access for Windows and all apps. Maps, weather and Find My Device will no longer know where you are. | WinUtil + FrozenTweaks |
| Turn off telemetry trace loggers `disable-telemetry-autologgers` _(restart)_ | Moderate | Turns off the background event loggers that feed telemetry. Can make some diagnostics harder later. | FrozenTweaks |
| Turn off the diagnostics hub collector `disable-diagnostics-hub` | Moderate | Disables the standard collector service used for diagnostics tracing. Visual Studio profiling needs it. | FrozenTweaks |
| Turn off WAP push message routing `disable-wap-push` | Moderate | Disables dmwappushservice, a channel used for telemetry and some device management. Leave on if your PC is managed by work or school. | FrozenTweaks |

## Ads & Suggestions

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Hide Meet Now `hide-meet-now` | Safe | Removes the Meet Now icon from the Windows 10 taskbar. | FrozenTweaks |
| Hide the Teams Chat icon `hide-chat-icon` | Safe | Removes the Chat (Teams) button from the Windows 11 taskbar. | FrozenTweaks |
| Keep classic Outlook `keep-classic-outlook` | Safe | Stops Office from switching you to the new Outlook app and hides the 'try the new Outlook' toggle. | WinUtil |
| Stop device companion app installs `prevent-device-companion-apps` _(recommended)_ | Safe | Stops Windows downloading extra vendor apps and ads when you plug in devices like monitors or mice. Drivers still install. | WinUtil |
| Stop promoted app installs `disable-consumer-features` _(recommended)_ | Safe | Stops Windows silently installing promoted apps and games (like Candy Crush) and reduces Store suggestions. | WinUtil + FrozenTweaks |
| Turn off 'finish setting up' reminders `disable-setup-reminders` _(recommended)_ | Safe | Stops the full-screen 'let's finish setting up your device' nags and Microsoft account reminders. | FrozenTweaks |
| Turn off Bing results in Start search `disable-web-search` _(recommended, sign out)_ | Safe | Start menu search only searches your PC, with no Bing or web suggestions. | WinUtil + FrozenTweaks |
| Turn off Cortana `disable-cortana` _(recommended)_ | Safe | Turns off Cortana in Windows Search and its background hooks. | FrozenTweaks |
| Turn off File Explorer ads `disable-explorer-ads` _(recommended)_ | Safe | Stops OneDrive and Microsoft 365 promotions inside File Explorer. | FrozenTweaks |
| Turn off Mixed Reality first-run `disable-mixed-reality` | Safe | Marks Windows Mixed Reality as not set up so its portal does not run in the background. | FrozenTweaks |
| Turn off search highlights `disable-search-highlights` _(recommended)_ | Safe | Removes the daily illustrations and trending content from the search box. | FrozenTweaks |
| Turn off suggested actions `disable-suggested-actions` _(recommended)_ | Safe | Stops the popup offering actions when you copy a date or phone number (Windows 11). | FrozenTweaks |
| Turn off tips and suggestions `disable-tips-suggestions` _(recommended)_ | Safe | Turns off tips, tricks, suggested content in Settings and Start, and the 'get even more out of Windows' notifications. | FrozenTweaks |
| Turn off Widgets and News `disable-widgets` | Safe | Turns off the Widgets board, the weather and news on the taskbar, and Windows 10 News and Interests. The app stays installed. | WinUtil + FrozenTweaks |
| Turn off Windows Ink Workspace `disable-ink-workspace` | Safe | Turns off the pen workspace and its suggested apps. Pens still work. | FrozenTweaks |
| Turn off Windows Spotlight `disable-spotlight` | Safe | Stops rotating lock screen pictures, the 'fun facts' on them, and the downloads behind them. | FrozenTweaks |
| Hide Microsoft Store results in search `disable-store-search-results` | Moderate | Stops Start search suggesting Store apps you don't have, by locking the Store's local search database. | WinUtil |
| Hide Start menu recommendations `disable-start-recommendations` | Moderate | Hides the Recommended section in the Windows 11 Start menu. Uses an education-edition flag, which also turns off Spotlight on the desktop. | WinUtil + FrozenTweaks |

## Background Apps & Services

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Set rarely used services to start on demand `services-manual` _(recommended)_ | Safe | Stops the Maps manager, Storage service, Internet Connection Sharing and Offline Files from starting with Windows. They still start when something needs them (Offline Files and ICS are switched off). | WinUtil + FrozenTweaks |
| Turn off Distributed Link Tracking `disable-link-tracking` | Safe | Stops tracking shortcuts to files moved across network drives. | FrozenTweaks |
| Turn off Parental Controls service `disable-parental-controls` | Safe | Disables the Microsoft Family monitoring service. Leave on if this PC uses Family Safety. | FrozenTweaks |
| Turn off Retail Demo service `disable-retail-demo` | Safe | Disables the store-display demo mode service. | FrozenTweaks |
| Turn off Spatial Data service `disable-spatial-data` | Safe | Disables the service used by mixed reality headsets. | FrozenTweaks |
| Turn off Windows Insider service `disable-insider-service` | Safe | Disables the Insider program service. Leave on if you use Insider builds. | FrozenTweaks |
| Turn off AMD background services `disable-amd-services` | Moderate | Disables AMD External Events and Crash Defender, if installed. Some Radeon software features (like FreeSync hotkeys) may stop working. | FrozenTweaks |
| Turn off background apps `disable-background-apps` | Moderate | Stops Microsoft Store apps running in the background. Saves memory and battery, but those apps may not send notifications until opened. | WinUtil + FrozenTweaks |
| Turn off Connected Devices Platform `disable-connected-devices` _(restart)_ | Moderate | Disables the services behind Nearby Sharing, Phone Link and 'continue on PC'. | FrozenTweaks |
| Turn off Device Setup Manager `disable-device-setup-manager` | Moderate | Stops background download of device info and apps when you connect hardware. New devices may need drivers installed manually. | FrozenTweaks |
| Turn off GameInput service `disable-gameinput` | Moderate | Disables the GameInput service. Some newer games use it for controllers. | FrozenTweaks |
| Turn off NVIDIA telemetry `disable-nvidia-telemetry` | Moderate | Disables NVIDIA's telemetry service and its scheduled report tasks, if installed. Games and the driver are not affected. | FrozenTweaks |
| Turn off printing `disable-print-spooler` | Moderate | Disables the Print Spooler. You cannot print, including to PDF, until this is undone. | FrozenTweaks |
| Turn off Program Compatibility Assistant `disable-pca` | Moderate | Stops Windows watching old programs and offering compatibility fixes. | FrozenTweaks |
| Turn off search indexing `disable-search-indexing` | Moderate | Stops the Windows Search indexer. Less background disk use, but searching files and Outlook mail becomes slower. | WinUtil + FrozenTweaks |
| Turn off sensor and geolocation services `disable-sensors` | Moderate | Disables sensor services. On laptops and tablets this breaks auto-rotate and automatic brightness. | FrozenTweaks |
| Turn off SysMain (Superfetch) `disable-sysmain` | Moderate | Stops preloading apps into memory. Helps on low-RAM or busy-disk PCs; on hard drives apps may open a little slower. | FrozenTweaks |
| Turn off Windows Biometric service `disable-biometrics` | Moderate | Disables fingerprint and face sign-in (Windows Hello). Only for PCs without those sensors. | FrozenTweaks |
| Turn off Xbox services `disable-xbox-services` | Moderate | Disables Xbox sign-in, cloud saves and accessory services. Xbox app and Game Pass games need these. | FrozenTweaks |
| Turn off app (AppX) deployment `disable-appx-deployment` _(restart)_ | Advanced | Stops Store and modern app installs and updates. Store apps, including some Windows parts, cannot be installed or updated. | FrozenTweaks |
| Turn off Bluetooth services `disable-bluetooth` | Advanced | Disables the Bluetooth stack. Bluetooth mice, headphones and controllers stop working. | FrozenTweaks |
| Turn off Camera Frame Server `disable-camera-frame-server` | Advanced | Disables the service that shares a webcam between apps. Many camera and video call apps will stop working. | FrozenTweaks |
| Turn off device pairing brokers `disable-device-association` _(restart)_ | Advanced | Disables the pairing services behind Phone Link and some Bluetooth pairing. New devices may fail to pair. | FrozenTweaks |
| Turn off Time Broker `disable-time-broker` _(restart)_ | Advanced | Stops the service that wakes Store apps on a schedule. Can break notifications and background sync for many apps. | FrozenTweaks |
| Turn off touch keyboard and ink services `disable-touch-services` _(restart)_ | Advanced | Disables the touch keyboard and handwriting service. On Windows 11 this can break typing in some modern apps and the emoji panel. | FrozenTweaks |

## Performance

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Open folders in a separate process `separate-process-folders` _(sign out)_ | Safe | Runs folder windows in their own process, so a stuck folder doesn't freeze the taskbar. Uses a little more memory. | FrozenTweaks |
| Reduce visual effects `reduce-visual-effects` _(sign out)_ | Safe | Turns off animations, shadows, transparency and Aero Peek for a snappier feel. Windows looks plainer. | WinUtil + FrozenTweaks |
| Remove menu delay `menu-show-delay` _(recommended, sign out)_ | Safe | Cuts the delay before menus open from 400 ms to 20 ms. | WinUtil + FrozenTweaks |
| Remove startup app delay `disable-startup-delay` _(recommended)_ | Safe | Removes the hidden delay before your startup apps launch after sign-in. | FrozenTweaks |
| Stop automatic language feature installs `disable-language-autoinstall` | Safe | Stops Windows downloading speech and handwriting packs for your languages in the background. | FrozenTweaks |
| Turn off folder type discovery `disable-folder-discovery` _(recommended)_ | Safe | Stops File Explorer scanning big folders to guess a view (Pictures, Music), which makes them open faster. | WinUtil + FrozenTweaks |
| Faster shutdown `faster-shutdown` _(sign out)_ | Moderate | Closes apps that hang at shutdown after a few seconds. Unsaved work in a frozen app can be lost. | FrozenTweaks |
| Turn off automatic maintenance `disable-auto-maintenance` | Moderate | Stops Windows running maintenance (scans, optimisation, diagnostics) while the PC is idle or during games. You can still run it manually. | FrozenTweaks |
| Turn off File Explorer thumbnails `disable-thumbnails` | Moderate | Shows icons instead of picture and video previews, which avoids lag in big media folders. | FrozenTweaks |
| Turn off memory compression `disable-memory-compression` _(restart)_ | Moderate | Stops Windows compressing memory. Saves some CPU on PCs with 16 GB or more; on low-RAM PCs it makes things slower. | FrozenTweaks |
| Turn off NTFS last-access times and short names `ntfs-lean` _(restart)_ | Moderate | Stops NTFS updating a 'last opened' time on every read and creating old 8.3 short file names. Old installers and backup tools may rely on them. | FrozenTweaks |
| Turn off prefetch `disable-prefetcher` _(restart)_ | Moderate | Stops Windows recording app launch traces to preload them later. Useful on fast SSDs; on hard drives apps can open slower. | FrozenTweaks |
| Group service host processes `svchost-splitting` _(restart)_ | Advanced | Runs Windows services in fewer svchost.exe processes to save a little memory. A crash in one service can then take others down with it. | WinUtil |
| Keep the kernel in RAM `disable-paging-executive` _(restart)_ | Advanced | Stops Windows paging kernel and driver code to disk. Only for PCs with 16 GB or more. | FrozenTweaks |
| Use a large file system cache `large-system-cache` _(restart)_ | Advanced | Gives more RAM to caching files. Only for PCs with 16 GB or more; can starve apps of memory. | FrozenTweaks |

## Gaming

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Optimize windowed games `windowed-game-optimizations` | Safe | Lets borderless and windowed DirectX 10/11 games use the faster flip presentation model. Replaces other per-PC DirectX graphics settings. | FrozenTweaks |
| Stop the Xbox button opening Game Bar `disable-gamebar-controller` | Safe | Pressing the Xbox button on a controller no longer opens Game Bar. | FrozenTweaks |
| Turn off Game DVR and Game Bar capture `disable-game-dvr` _(recommended)_ | Safe | Stops background game recording and its overhead. Win+G clips and screenshots no longer work. | FrozenTweaks |
| Turn off mouse acceleration `disable-mouse-acceleration` _(sign out)_ | Safe | Turns off 'Enhance pointer precision' so the cursor moves the same distance however fast you move the mouse. | WinUtil + FrozenTweaks |
| Give the GPU driver more time before reset `gpu-tdr-delay` _(restart)_ | Moderate | Raises the graphics driver timeout from 2 to 10 seconds, which avoids 'display driver stopped responding' crashes under heavy load. | FrozenTweaks |
| Prioritize games in the multimedia scheduler `mmcss-games` _(restart)_ | Moderate | Reserves less CPU for background tasks and gives games a higher scheduling and GPU priority. | FrozenTweaks |
| Turn off fullscreen optimizations `disable-fullscreen-optimizations` | Moderate | Forces real exclusive fullscreen in games instead of Windows' borderless hybrid. Can lower input lag in older games; can make alt-tab slower. | FrozenTweaks |
| Turn off Game Mode `disable-game-mode` | Moderate | Turns off Windows Game Mode. Game Mode helps most PCs; turn it off only if a game stutters with it on. | WinUtil + FrozenTweaks |
| Turn off multiplane overlay (MPO) `disable-mpo` _(restart)_ | Moderate | Fixes flicker and black screens some NVIDIA and AMD cards have with multiplane overlay. | WinUtil + FrozenTweaks |
| Turn on hardware GPU scheduling `enable-hags` _(restart)_ | Moderate | Lets the graphics card manage its own memory scheduling (HAGS). Needed for DLSS frame generation; occasionally causes stutter on older cards. | FrozenTweaks |
| Let timer requests apply system-wide `global-timer-resolution` _(restart)_ | Advanced | On Windows 11, makes a high-resolution timer requested by one app (like Game Boost's 0.5 ms timer) apply to every app again, as on Windows 10. Uses a little more power. | FrozenTweaks |
| Skip Defender scans in game folders `defender-game-exclusions` | Advanced | Adds Microsoft Defender exclusions for C:\Games and the Steam, Epic and Riot install folders that exist on this PC. Faster loading, but files there are not scanned. | FrozenTweaks |
| Turn off dynamic tick `disable-dynamic-tick` _(restart)_ | Advanced | Makes the system timer tick at a steady rate, which can smooth frame times. Uses more power; not for laptops. | FrozenTweaks |
| Turn off the HPET device `disable-hpet` _(restart)_ | Advanced | Disables the High Precision Event Timer device so Windows uses the CPU's faster timer. Results vary by PC; test your games before and after. | FrozenTweaks |
| Use message-signaled interrupts (MSI) `msi-mode` _(restart)_ | Advanced | Switches the GPU, USB, NVMe and audio controllers to MSI mode where the device supports it, which can lower latency. A bad driver can fail to boot; create a restore point first. | FrozenTweaks |

## Power

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Turn off Fast Startup `disable-fast-startup` _(recommended)_ | Safe | Makes Shut down a full shutdown. Fixes many driver and dual-boot problems; boot takes a few seconds longer. | FrozenTweaks |
| Turn off CPU core parking (on AC power) `disable-core-parking` | Moderate | Keeps all CPU cores awake while plugged in, for steadier frame times. Uses more power. Applies to the active power plan. | FrozenTweaks |
| Turn off hibernation `disable-hibernation` | Moderate | Deletes hiberfil.sys, freeing several GB of disk. Laptops lose the Hibernate option and Fast Startup. | WinUtil + FrozenTweaks |
| Turn off network during sleep `disable-standby-network` | Moderate | Stops laptops with Modern Standby using Wi-Fi while asleep. Saves battery; email and updates won't arrive while asleep. | WinUtil + FrozenTweaks |
| Turn off PCIe link power saving (on AC power) `disable-pcie-aspm` | Moderate | Keeps PCI Express links (GPU, NVMe) at full power while plugged in, avoiding wake-up latency. | FrozenTweaks |
| Turn off power throttling `disable-power-throttling` _(restart)_ | Moderate | Stops Windows slowing down background apps to save power. Uses more battery on laptops. | FrozenTweaks |
| Turn off USB selective suspend `disable-usb-suspend` | Moderate | Stops Windows putting USB devices to sleep, which fixes mice, headsets and controllers dropping out. Uses more battery. | FrozenTweaks |
| Use a high-performance power plan `high-performance-plan` | Moderate | Creates and switches to the Ultimate Performance plan (or High Performance where it isn't available). Undo switches back to your old plan and deletes the new one. Not recommended on laptops running on battery. | WinUtil + FrozenTweaks |
| Turn off NVMe idle power states (on AC power) `disable-nvme-idle` | Advanced | Stops NVMe SSDs dropping into low-power states while plugged in. The drive runs warmer. | FrozenTweaks |
| Turn off SATA link power management (on AC power) `disable-ahci-lpm` | Advanced | Keeps SATA drives' links fully awake while plugged in, avoiding small stalls. Uses more power. | FrozenTweaks |
| Use classic S3 sleep instead of Modern Standby `disable-modern-standby` _(restart)_ | Advanced | Turns off Modern Standby (S0) so sleep fully powers down like older PCs. Only works if the firmware supports S3; otherwise Sleep may disappear. | WinUtil + FrozenTweaks |

## Network

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Turn off LLMNR `disable-llmnr` _(recommended)_ | Safe | Turns off legacy multicast name lookup, which attackers on public Wi-Fi can abuse. | FrozenTweaks |
| Turn off media network sharing `disable-media-sharing` | Safe | Disables Windows Media Player's library sharing service. | FrozenTweaks |
| Turn off peer networking services `disable-peer-networking` | Safe | Disables old peer-to-peer name resolution services almost nothing uses. | FrozenTweaks |
| Turn off update sharing (Delivery Optimization) `disable-delivery-optimization` _(recommended)_ | Safe | Stops Windows uploading updates to other PCs on the internet or your network. | WinUtil + FrozenTweaks |
| Turn off Windows Connect Now `disable-wcn` | Safe | Disables WPS push-button Wi-Fi setup. | FrozenTweaks |
| Low-latency TCP (turn off Nagle) `nagle-off` _(restart)_ | Moderate | Sends small packets immediately on every network adapter and turns off receive segment coalescing. Can lower ping in some online games. | FrozenTweaks |
| Prefer IPv4 over IPv6 `prefer-ipv4` _(restart)_ | Moderate | Uses IPv4 first when a site supports both, without turning IPv6 off. Can lower latency on networks with poor IPv6. | WinUtil + FrozenTweaks |
| Set DNS to Cloudflare (1.1.1.1) `dns-cloudflare` | Moderate | Uses Cloudflare DNS on your connected network adapters. Pick only one DNS option. Undo goes back to your previous (usually automatic) DNS. | WinUtil |
| Set DNS to Google (8.8.8.8) `dns-google` | Moderate | Uses Google DNS on your connected network adapters. Pick only one DNS option. Undo goes back to your previous (usually automatic) DNS. | WinUtil |
| Set DNS to Quad9 (9.9.9.9) `dns-quad9` | Moderate | Uses Quad9 DNS on your connected network adapters. Pick only one DNS option. Undo goes back to your previous (usually automatic) DNS. | WinUtil |
| Turn off IPv6 tunnels (Teredo, ISATAP, 6to4) `disable-ipv6-tunnels` | Moderate | Turns off old IPv6 tunnelling. Some Xbox Live party and NAT features use Teredo. | WinUtil + FrozenTweaks |
| Turn off multimedia network throttling `disable-network-throttling` _(restart)_ | Moderate | Removes the cap Windows puts on network traffic while audio or video plays. | FrozenTweaks |
| Turn off NetBIOS over TCP/IP `disable-netbios` | Moderate | Stops old NetBIOS name broadcasts on every adapter. Very old network shares and printers may stop being found by name. | FrozenTweaks |
| Turn off Network Data Usage monitor `disable-ndu` _(restart)_ | Moderate | Disables the driver that counts data use per app. The data usage page in Settings stops updating. | FrozenTweaks |
| Turn off UPnP and SSDP discovery `disable-upnp` | Moderate | Stops your PC announcing itself and finding media devices on the network. Casting to some TVs may stop working. | FrozenTweaks |
| Turn off Wi-Fi Direct services `disable-wifi-direct` | Moderate | Disables Wi-Fi Direct discovery. Miracast wireless display and some printers stop working. | FrozenTweaks |
| Turn off adapter interrupt moderation and Energy Efficient Ethernet `nic-low-latency` | Advanced | Changes network driver settings so packets are handled immediately and the link never sleeps. Raises CPU use; not every adapter supports it. | FrozenTweaks |
| Turn off Background Intelligent Transfer (BITS) `disable-bits` | Advanced | Disables the background download service. Windows Update, the Store and some apps cannot download updates. | FrozenTweaks |
| Turn off IP Helper `disable-ip-helper` | Advanced | Disables IPv6 transition and tunnel helpers. Some VPNs and Xbox networking need it. | FrozenTweaks |
| Turn off IPv6 `disable-ipv6` _(restart)_ | Advanced | Turns IPv6 off on every adapter. Can break Xbox networking, some VPNs and IPv6-only networks. Don't combine with 'Prefer IPv4'. | WinUtil |
| Turn off TCP receive autotuning `disable-tcp-autotuning` | Advanced | Fixes buffer bloat on a few broken routers, but usually lowers download speed on fast connections. Only use if you know you need it. | FrozenTweaks |
| Turn off Wi-Fi (WLAN AutoConfig) `disable-wlan` | Advanced | Disables the Wi-Fi service to stop periodic scanning. Only for desktop PCs on Ethernet; Wi-Fi stops working. | FrozenTweaks |

## Windows Update

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Ask before downloading updates `update-notify-only` | Moderate | Windows tells you when updates are available instead of downloading and installing them on its own. Remember to install them. | FrozenTweaks |
| Keep Windows Update from replacing drivers `no-driver-updates` | Moderate | Stops Windows Update installing drivers, so your GPU or other drivers aren't swapped for older ones. You update drivers yourself. | FrozenTweaks |
| Turn off the Update Orchestrator `disable-update-orchestrator` _(restart)_ | Advanced | Disables the service that schedules update scans and installs. Updates stop entirely, including security fixes. | FrozenTweaks |
| Turn off Windows Update Medic `disable-update-medic` _(restart)_ | Advanced | Disables the service that repairs Windows Update when it's turned off. Windows protects this service, so it may refuse. | FrozenTweaks |

## Interface & Explorer

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Add End task to taskbar right-click `end-task-taskbar` _(recommended)_ | Safe | Right-click an app on the taskbar to force-close it (Windows 11). | WinUtil + FrozenTweaks |
| Align taskbar icons to the left `taskbar-left` | Safe | Moves Windows 11 taskbar icons and Start to the left, like Windows 10. | WinUtil |
| Allow long file paths `long-paths` | Safe | Lets apps that support it use paths longer than 260 characters. Helps with deep project folders. | WinUtil + FrozenTweaks |
| Always show scrollbars `scrollbars-visible` | Safe | Scrollbars stay visible instead of shrinking when you're not using them. | WinUtil |
| Fastest keyboard repeat `fast-keyboard-repeat` _(sign out)_ | Safe | Shortest delay and fastest repeat rate when you hold a key down. | WinUtil + FrozenTweaks |
| Hide recent files in Quick Access `hide-recent-files` | Safe | Stops File Explorer listing recently opened files and frequent folders. | FrozenTweaks |
| Hide the Settings Home page `hide-settings-home` | Safe | Settings opens on System instead of the Home page with account and OneDrive promotions. | WinUtil |
| Hide the Task View button `hide-task-view` | Safe | Removes Task View from the taskbar. Win+Tab still opens it. | WinUtil + FrozenTweaks |
| Hide the taskbar search box `hide-search-box` | Safe | Removes the search box from the taskbar. Press the Windows key and type to search. | WinUtil + FrozenTweaks |
| Show battery percentage `battery-percentage` | Safe | Shows the battery percentage next to the taskbar battery icon (Windows 11, laptops). | WinUtil |
| Show details during sign-in and shutdown `verbose-logon` | Safe | Shows what Windows is doing ('Applying settings...') during startup and shutdown. | WinUtil |
| Show details on blue screens `verbose-bsod` | Safe | Blue screens show technical details instead of a sad face, which helps find the cause. | WinUtil |
| Show file extensions `show-file-extensions` _(recommended)_ | Safe | Shows endings like .exe and .pdf in File Explorer, which makes disguised files easier to spot. | WinUtil + FrozenTweaks |
| Show hidden files `show-hidden-files` | Safe | Shows hidden files and folders in File Explorer. | WinUtil |
| Turn off AutoPlay `disable-autoplay` _(recommended)_ | Safe | USB drives and discs no longer open or run anything automatically when plugged in. | FrozenTweaks |
| Turn off shake to minimize `disable-aero-shake` | Safe | Shaking a window no longer minimizes all the others. | FrozenTweaks |
| Turn off sign-in screen blur `disable-logon-blur` | Safe | Shows the sign-in background sharp instead of blurred. | WinUtil |
| Turn off the startup sound `disable-startup-sound` | Safe | Windows no longer plays a sound when it starts. | FrozenTweaks |
| Turn off the Sticky Keys popup `disable-sticky-keys` _(recommended)_ | Safe | Pressing Shift five times (or holding keys) during games no longer pops up accessibility prompts. | WinUtil + FrozenTweaks |
| Turn on Num Lock at startup `numlock-on` _(sign out)_ | Safe | Num Lock is on when you sign in. | WinUtil |
| Use dark mode `dark-mode` | Safe | Switches Windows and apps to the dark theme. | WinUtil |
| Use the classic right-click menu `classic-context-menu` | Safe | Brings back the full Windows 10 right-click menu on Windows 11, without 'Show more options'. | WinUtil + FrozenTweaks |
| Hide Home and Gallery in File Explorer `hide-home-gallery` | Moderate | Removes Home and Gallery from the File Explorer sidebar and opens Explorer to This PC. | WinUtil |
| Skip the lock screen `disable-lock-screen` | Moderate | Goes straight to the sign-in screen, skipping the picture and clock lock screen. Your password or PIN is still required. | WinUtil |
| Turn off notification popups `disable-notifications` | Moderate | Stops app notification banners. You can still open the notification list. | WinUtil + FrozenTweaks |
| Turn off window snapping `disable-snap` _(sign out)_ | Moderate | Dragging a window to a screen edge no longer resizes it, and the snap layouts popup goes away. | WinUtil |
| Use the previous Start menu layout `old-start-menu` _(restart)_ | Moderate | Brings back the Start menu from before the 2025 redesign, on builds that still include it. | WinUtil |
| Remove notification center and calendar flyout `disable-notification-center` | Advanced | Removes the notification center and the clock's calendar flyout completely. | WinUtil |
| Store the hardware clock in UTC `utc-clock` _(restart)_ | Advanced | Fixes the wrong clock when dual-booting with Linux. Don't use on PCs that only run Windows. | WinUtil |

## Browsers

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Stop Chrome running in the background `chrome-no-background` | Safe | Chrome closes fully when you close its last window. Chrome will say it is managed. | FrozenTweaks |
| Stop Edge running in the background `edge-no-background` _(recommended)_ | Safe | Turns off Edge startup boost and stops it staying in memory after you close it. | FrozenTweaks |
| Trim Brave `brave-debloat` | Safe | Turns off Brave Rewards, Wallet, VPN, Leo AI, News, Talk and usage pings. | WinUtil |
| Trim Microsoft Edge `edge-debloat` | Safe | Turns off Edge's sidebar, shopping assistant, Rewards, first-run pages, recommendations and diagnostic data. Edge will say it is managed by your organization. | WinUtil + FrozenTweaks |
| Turn off Chrome usage reporting `chrome-no-reporting` | Safe | Stops Chrome sending usage statistics and crash reports. Chrome will say it is managed. | FrozenTweaks |
| Turn off Firefox telemetry `firefox-no-telemetry` | Safe | Firefox policy that turns off telemetry and the default-browser agent. | FrozenTweaks |
| Turn off Edge and WebView2 auto-updates `disable-webview2-updates` | Advanced | Stops Edge and WebView2 updating themselves. Many apps use WebView2, so you miss browser security fixes until you undo this. | FrozenTweaks |

## Security Trade-offs

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Turn off Remote Assistance and Remote Registry `disable-remote-assistance` | Safe | Blocks Remote Assistance invitations and the Remote Registry service. Makes the PC harder to reach remotely. | FrozenTweaks |
| Block firmware-installed software (WPBT) `disable-wpbt` _(restart)_ | Moderate | Stops your motherboard's firmware from installing vendor software into Windows at boot (like ASUS Armoury Crate). Anti-theft software that uses it won't work. | WinUtil + FrozenTweaks |
| Block Logitech Download Assistant `block-logitech-assistant` | Moderate | Stops Windows Update reinstalling the Logitech Download Assistant popup with Logitech drivers. | WinUtil |
| Block Razer software auto-install `block-razer-installs` | Moderate | Stops Windows installing Razer Synapse when you plug in a Razer device, and stops driver co-installers. Hardware still works. | WinUtil |
| Lighten Defender scheduled scans `tame-defender-scans` | Moderate | Turns off the weekly scheduled Defender scan and caps scan CPU use at 10%. Real-time protection stays on. | FrozenTweaks |
| Turn off Remote Desktop services `disable-remote-desktop` | Moderate | Disables the Remote Desktop host services. You can't connect to this PC with Remote Desktop. | FrozenTweaks |
| Block Adobe activation and telemetry servers `block-adobe-telemetry` | Advanced | Adds a community block list of Adobe servers to your hosts file. Can break Adobe sign-in and Creative Cloud features. | WinUtil |
| Turn off BitLocker on the system drive `disable-bitlocker` | Advanced | Decrypts drive C:. Slightly faster disk on some PCs, but anyone with the drive can read your files. Undo re-encrypts with the TPM. | WinUtil |
| Turn off Memory Integrity (VBS/HVCI) `disable-vbs` _(restart)_ | Advanced | Turns off virtualization-based security, which can raise game performance a few percent. Lowers protection against kernel malware; some anti-cheats (FACEIT, Vanguard) need it on. | FrozenTweaks |
| Turn off SmartScreen `disable-smartscreen` | Advanced | Stops SmartScreen checking downloaded apps and websites. You lose a layer of protection against malware. | FrozenTweaks |
| Turn off Spectre and Meltdown protections `disable-cpu-mitigations` _(restart)_ | Advanced | Removes CPU vulnerability protections for a small speed gain on older CPUs. Lets malicious code read memory it shouldn't. Not recommended. | FrozenTweaks |
| Turn off the Hyper-V hypervisor `disable-hypervisor` _(restart)_ | Advanced | Stops the hypervisor launching at boot. Breaks WSL2, Docker, Windows Sandbox and Memory Integrity; some anti-cheats need it. | FrozenTweaks |
| Turn off unsigned RDP file warnings `allow-unsigned-rdp` | Advanced | Stops the warning when opening .rdp files that aren't signed. The warning protects against phishing RDP files. | WinUtil |

## App Removal

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Block OneDrive sync `onedrive-policy` _(sign out)_ | Moderate | Stops OneDrive syncing and hides it from File Explorer, without uninstalling it. Files already on your PC stay. | FrozenTweaks |
| Uninstall Copilot and Windows AI components `remove-copilot-ai` _(restart)_ | Advanced | Removes the Copilot app and Windows AI packages, disables the Recall feature, and hides AI settings. Undo reinstalls Copilot only; other AI parts come back with Windows updates. | WinUtil |
| Uninstall Microsoft Edge `remove-edge` | Advanced | Uninstalls Edge using its own uninstaller. WebView2 stays, so apps that need it keep working. Some Windows links may open in another browser or not at all. Undo reinstalls it with winget. | WinUtil + FrozenTweaks |
| Uninstall OneDrive `remove-onedrive` | Advanced | Uninstalls OneDrive and removes its leftovers. Your files in the OneDrive folder are protected while it runs. Undo reinstalls it with winget. | WinUtil + FrozenTweaks |
| Uninstall Widgets `remove-widgets` | Advanced | Removes the Widgets app and its web runtime completely. Undo reinstalls it from the Microsoft Store. | WinUtil |

## Cleanup

| Tweak | Risk | What it does | Source |
|---|---|---|---|
| Delete temporary files `delete-temp-files` _(one-time)_ | Safe | Empties your user and Windows temp folders. Files in use are skipped. This is a one-time cleanup with nothing to undo. | WinUtil |
| Turn off Storage Sense `disable-storage-sense` | Safe | Stops Windows deleting temp files and old Downloads automatically. | WinUtil |
| Deep disk cleanup `disk-cleanup` _(one-time)_ | Moderate | Runs Disk Cleanup and removes superseded Windows Update files. Frees space, but you can no longer uninstall the updates already installed. One-time, no undo. | WinUtil |
| Turn off reserved storage `disable-reserved-storage` | Moderate | Frees the 7 GB Windows holds back for updates. Only for small drives; big updates may then fail if the disk is full. | WinUtil |
| Turn off scheduled optimization (defrag and TRIM) `disable-scheduled-defrag` | Advanced | Stops the weekly drive optimization and Storage Sense tasks. SSDs then never receive TRIM automatically, which slows them over time. | FrozenTweaks |

## Debloat (Store apps)

| App | Risk | Package | Reinstall |
|---|---|---|---|
| 3D Viewer | Safe | `Microsoft.Microsoft3DViewer` | no |
| Amazon Prime Video | Safe | `AmazonVideo.PrimeVideo` | no |
| Bing Search | Safe | `Microsoft.BingSearch` | no |
| Candy Crush and King games | Safe | `king.com.*` | no |
| Clipchamp | Safe | `Clipchamp.Clipchamp` | Store |
| Cortana (legacy app) | Safe | `Microsoft.549981C3F5F10` | no |
| Dev Home | Safe | `Microsoft.Windows.DevHome` | Store |
| Disney+ | Safe | `Disney.*` | no |
| Facebook / Instagram | Safe | `Facebook.*` | no |
| Feedback Hub | Safe | `Microsoft.WindowsFeedbackHub` | Store |
| Get Help | Safe | `Microsoft.GetHelp` | Store |
| LinkedIn | Safe | `7EE7776C.LinkedInforWindows` | no |
| Mail and Calendar | Safe | `microsoft.windowscommunicationsapps` | no |
| Maps | Safe | `Microsoft.WindowsMaps` | Store |
| Microsoft 365 (Office hub) | Safe | `Microsoft.MicrosoftOfficeHub` | Store |
| Microsoft Family | Safe | `MicrosoftCorporationII.MicrosoftFamily` | Store |
| Microsoft Journal | Safe | `Microsoft.MicrosoftJournal` | Store |
| Microsoft News | Safe | `Microsoft.BingNews` | Store |
| Microsoft To Do | Safe | `Microsoft.Todos` | Store |
| Mixed Reality Portal | Safe | `Microsoft.MixedReality.Portal` | no |
| Movies & TV | Safe | `Microsoft.ZuneVideo` | Store |
| Paint 3D | Safe | `Microsoft.MSPaint` | no |
| People | Safe | `Microsoft.People` | no |
| Power Automate | Safe | `Microsoft.PowerAutomateDesktop` | Store |
| Print 3D | Safe | `Microsoft.Print3D` | no |
| Skype | Safe | `Microsoft.SkypeApp` | no |
| Solitaire Collection | Safe | `Microsoft.MicrosoftSolitaireCollection` | Store |
| Spotify (preinstalled) | Safe | `SpotifyAB.SpotifyMusic` | no |
| Teams (old personal) | Safe | `MicrosoftTeams` | no |
| TikTok | Safe | `BytedancePte.Ltd.TikTok` | no |
| Tips | Safe | `Microsoft.Getstarted` | no |
| Weather | Safe | `Microsoft.BingWeather` | Store |
| Alarms & Clock | Moderate | `Microsoft.WindowsAlarms` | Store |
| Camera | Moderate | `Microsoft.WindowsCamera` | Store |
| Copilot | Moderate | `Microsoft.Copilot` | Store |
| Game Bar | Moderate | `Microsoft.XboxGamingOverlay` | Store |
| Media Player | Moderate | `Microsoft.ZuneMusic` | Store |
| OneNote (Store) | Moderate | `Microsoft.Office.OneNote` | Store |
| Outlook (new) | Moderate | `Microsoft.OutlookForWindows` | Store |
| Phone Link | Moderate | `Microsoft.YourPhone` | Store |
| Quick Assist | Moderate | `MicrosoftCorporationII.QuickAssist` | Store |
| Sound Recorder | Moderate | `Microsoft.WindowsSoundRecorder` | Store |
| Sticky Notes | Moderate | `Microsoft.MicrosoftStickyNotes` | Store |
| Teams (personal) | Moderate | `MSTeams` | Store |
| Xbox (old app) | Moderate | `Microsoft.XboxApp` | no |
| Xbox app | Moderate | `Microsoft.GamingApp` | Store |
| Xbox Game Overlay | Moderate | `Microsoft.XboxGameOverlay` | no |
| Xbox speech-to-text | Moderate | `Microsoft.XboxSpeechToTextOverlay` | no |
| Photos | Advanced | `Microsoft.Windows.Photos` | Store |
| Xbox Identity Provider | Advanced | `Microsoft.XboxIdentityProvider` | Store |
| Xbox TCUI | Advanced | `Microsoft.Xbox.TCUI` | no |
