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

1. Get an Unsplash access key (free):
   1. Create an account on [unsplash.com](https://unsplash.com/join) if you don't have one.
   2. Go to [unsplash.com/developers](https://unsplash.com/developers) and click **Register as a developer**
      (one-time; until you do, you can't create applications).
   3. Go to [Your apps](https://unsplash.com/oauth/applications) → **New Application**, accept the
      API guidelines and give it a name and description (e.g. "DesktopSwitcher – personal wallpaper").
   4. On the app page, scroll to **Keys** and copy the **Access Key**. You don't need the Secret Key
      (that's for OAuth user flows); filling it in gives "OAuth error: The access token is invalid".

   The new app runs in *demo* mode (50 requests/hour). That's plenty: each run makes 3 calls, so
   hourly switching uses 3/hour. No production approval needed for personal use.

   Then `Copy-Item DesktopSwitcher.local.ps1.example DesktopSwitcher.local.ps1` and paste the key
   into `$UnsplashAccessKey` (the file is gitignored).
2. Pick sources in `DesktopSwitcher.config.psd1`: topic slugs in `Topics`, collection IDs in `Collections`.
   Each run picks one random source, then a random photo from it. By default the image gets a
   caption bottom-right (place or short description when Unsplash has one, + "Photo by … on Unsplash");
   turn it off with `Caption = $false`.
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
