# DesktopSwitcher

Every hour (`Install-DesktopSwitcher.ps1 -IntervalHours <n>` to change), downloads a random photo and sets it as the desktop and lock screen image.
Photos come from **Wikimedia Commons** featured pictures (no account needed), or from **Unsplash** if you have a free access key.

## Quick setup

Download or clone this repository to a folder that stays put (e.g. `C:\Tools\DesktopSwitcher`), then
**double-click `Setup.cmd`**. It:

1. asks whether you want Unsplash instead of Wikimedia Commons, and if so walks you through creating
   the account and key in your browser (just press Enter to skip);
2. installs the scheduled tasks; Windows asks for administrator rights;
3. shows the first download.

Remove with `.\Install-DesktopSwitcher.ps1 -Uninstall` in an elevated PowerShell.

## How it works

| Scheduled task | Runs as | When | What |
|---|---|---|---|
| `\DesktopSwitcher\Download` | SYSTEM | every hour (missed runs catch up) | `Switch-Wallpaper.ps1`: photo download into `wallpapers\`, writes `PersonalizationCSP` values in HKLM, starts *Apply* |
| `\DesktopSwitcher\Apply` | you (interactive) | at logon + after each download | `Set-UserWallpaper.ps1`: refreshes desktop (`SystemParametersInfo`) and lock screen (WinRT) right away |

Two tasks, because SYSTEM runs in Session 0 and cannot touch your desktop, while HKLM needs admin.
The CSP values (`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP`):
`DesktopImagePath/Url/Status` and `LockScreenImagePath/Url/Status`.

Both tasks use Windows PowerShell 5.1 (`powershell.exe`): the lock screen API is WinRT, which PowerShell 7 cannot load.

By default the image gets a caption bottom-right: the place or a short description, plus the
photographer credit (for Commons also the licence). Turn it off with `Caption = $false` in
`DesktopSwitcher.config.psd1`.

## Photo sources

`Provider` in `DesktopSwitcher.config.psd1`: `Auto` (default: Unsplash when a key is configured, else
Commons), `Unsplash` or `Commons`.

### Wikimedia Commons (no account)

Each run picks one random category from `CommonsCategories`, then a random landscape photo of at least
2560 px from it. `'mountains'` means *Category:Featured pictures of mountains*; a trailing `*`
(`'birds*'`) includes subcategories. Browse the categories at
[Featured pictures by subject](https://commons.wikimedia.org/wiki/Category:Featured_pictures_by_subject).

### Unsplash (free account + key)

`Setup.cmd` does this for you. By hand:

1. Create an account on [unsplash.com](https://unsplash.com/join) if you don't have one.
2. Go to [unsplash.com/developers](https://unsplash.com/developers) and click **Register as a developer**
   (one-time; until you do, you can't create applications).
3. Go to [Your apps](https://unsplash.com/oauth/applications) → **New Application**, accept the
   API guidelines and give it a name and description (e.g. "DesktopSwitcher – personal wallpaper").
4. On the app page, scroll to **Keys** and copy the **Access Key**. You don't need the Secret Key
   (that's for OAuth user flows); filling it in gives "OAuth error: The access token is invalid".
5. `Copy-Item DesktopSwitcher.local.ps1.example DesktopSwitcher.local.ps1` and paste the key
   into `$UnsplashAccessKey` (the file is gitignored).

The new app runs in *demo* mode (50 requests/hour). That's plenty: each run makes 3 calls, so
hourly switching uses 3/hour. No production approval needed for personal use.

Sources: topic slugs in `Topics`, collection IDs in `Collections`. Each run picks one random source,
then a random photo from it.
```powershell
.\Find-UnsplashCollection.ps1 -Topics
.\Find-UnsplashCollection.ps1 -Query '4k wallpapers'
.\Find-UnsplashCollection.ps1 -Id 'https://unsplash.com/collections/<id>/<slug>'
```

## Manual install

In an elevated PowerShell: `.\Install-DesktopSwitcher.ps1 -RunNow`
(if you elevate with a separate admin account: add `-UserId DOMAIN\you`).

## Files

- `wallpapers\` – downloaded images + a `.json` per image with attribution (photographer, licence, link; last `KeepCount` kept, gitignored)
- `logs\DesktopSwitcher.log` – log of both tasks (gitignored)
