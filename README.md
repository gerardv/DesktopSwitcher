# DesktopSwitcher

Every hour (`Install-DesktopSwitcher.ps1 -IntervalHours <n>` to change), downloads a random wallpaper from Unsplash and sets it as the desktop and lock screen image.

## How it works

| Scheduled task | Runs as | When | What |
|---|---|---|---|
| `\DesktopSwitcher\Download` | SYSTEM | every hour (missed runs catch up) | `Switch-Wallpaper.ps1`: Unsplash download into `wallpapers\`, writes `PersonalizationCSP` values in HKLM, starts *Apply* |
| `\DesktopSwitcher\Apply` | you (interactive) | at logon + after each download | `Set-UserWallpaper.ps1`: refreshes desktop (`SystemParametersInfo`) and lock screen (WinRT) right away |

Two tasks, because SYSTEM runs in Session 0 and cannot touch your desktop, while HKLM needs admin.
The CSP values (`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP`):
`DesktopImagePath/Url/Status` and `LockScreenImagePath/Url/Status`.

Both tasks use Windows PowerShell 5.1 (`powershell.exe`): the lock screen API is WinRT, which PowerShell 7 cannot load.

## Setup

1. `Copy-Item DesktopSwitcher.local.ps1.example DesktopSwitcher.local.ps1` and fill in your Unsplash access key (file is gitignored).
   Only the **Access Key** is needed (sent as `Client-ID`); the Secret Key is for OAuth user flows.
2. Pick sources in `DesktopSwitcher.config.psd1`: topic slugs in `Topics`, collection IDs in `Collections`.
   Each run picks one random source, then a random photo from it.
   ```powershell
   .\Find-UnsplashCollection.ps1 -Topics
   .\Find-UnsplashCollection.ps1 -Query '4k wallpapers'
   .\Find-UnsplashCollection.ps1 -Id 'https://unsplash.com/collections/<id>/<slug>'
   ```
3. In an elevated PowerShell: `.\Install-DesktopSwitcher.ps1 -RunNow`
   (if you elevate with a separate admin account: add `-UserId DOMAIN\you`).

Remove with `.\Install-DesktopSwitcher.ps1 -Uninstall`.

## Files

- `wallpapers\` – downloaded images + a `.json` per image with photographer attribution (last `KeepCount` kept, gitignored)
- `logs\DesktopSwitcher.log` – log of both tasks (gitignored)
