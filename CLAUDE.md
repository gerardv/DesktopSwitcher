# DesktopSwitcher

Hourly Unsplash wallpaper for desktop + lock screen, via two scheduled tasks. User-facing overview and
setup: [README.md](README.md). This file holds the *why* and the gotchas.

## Architecture decisions

**Scheduled Task, not a Windows service (no NSSM).** The work is a few seconds per hour; Task
Scheduler gives catch-up of missed runs (`-StartWhenAvailable`), network/battery conditions and no
long-running process. NSSM is unmaintained since 2014.

**Two install modes (2026-12-01).** Colleagues without local admin rights need a way in, so besides
*machine mode* (below) there is *user mode* (`Install-DesktopSwitcher.ps1 -UserOnly`): one task
`\DesktopSwitcher\Switch-<user>` (`Get-UserTaskName`) as the user, `Switch-Wallpaper.ps1 -UserOnly` =
download, no CSP, then `& Set-UserWallpaper.ps1 -ImagePath`. Trade-off: the pre-logon sign-in screen
keeps its old image, and a company lock screen policy may refuse the WinRT call (desktop still works).
`Setup.ps1` picks machine mode for Administrators members, user mode otherwise (or `-UserOnly`, or
after a cancelled UAC prompt). Set-UserWallpaper no longer reads the CSP: without `-ImagePath` it takes
the newest `.jpg` in `wallpapers\`, identical in both modes.
- **The mode follows who runs `Switch-Wallpaper.ps1`, not a flag:** SYSTEM = machine mode (CSP +
  start Apply); any user = user mode (apply directly). A manual run carries no task arguments, so a
  flag-based mode made a manual run in user mode write the CSP and fail on the missing Apply task
  (2026-12-01). `-UserOnly` remains, only to force user mode under SYSTEM.
- **Don't mix modes:** leftover CSP values (`-Uninstall` keeps them, user's choice 2026-11-17) override
  user mode at every logon/policy refresh. A user-mode run therefore *updates* existing CSP values when
  it may (else WARN), and never creates them; `-UserOnly` install warns. Machine-mode install removes
  the user's `Switch-<user>` task (else two downloads per hour).
- **On the user's own laptop `BUILTIN\Users` has an explicit `WriteKey` on the PersonalizationCSP key**
  (not inherited, owner SYSTEM: set by device management, not by us). So there a non-elevated user can
  write and remove the values; don't assume that on colleagues' PCs. The user switched to user mode and
  had the leftover values removed (2026-12-01).
- **Non-elevated `-Uninstall` removes only `Switch-<user>`**, not `Apply`, although the user can see
  it — that would leave a machine-mode install half-working.
- Verified 2026-12-01: a non-elevated user *can* register, start and remove a task for itself in the
  `\DesktopSwitcher\` folder (folder creation included).

**Machine mode: two tasks, because of Session 0 isolation.**
- `\DesktopSwitcher\Download` runs as **SYSTEM**: HKLM `PersonalizationCSP` needs admin.
- `\DesktopSwitcher\Apply` runs as the **interactive user**: SYSTEM lives in Session 0 and cannot
  change the user's desktop. The CSP alone only takes effect at next logon / policy refresh.
- Download *starts* Apply at the end (`Start-ScheduledTask`) — one schedule, Apply never runs ahead of
  a download. Apply also has an at-logon trigger.

**Windows PowerShell 5.1 for both tasks.** The lock screen call (`Windows.System.UserProfile.LockScreen
.SetImageFileAsync`) is WinRT; PowerShell 7 (.NET 5+) dropped built-in WinRT projection
(would need shipping `Microsoft.Windows.SDK.NET.dll`). Download could run on 7 but shares
`DesktopSwitcher.Common.ps1`, so one runtime keeps it simple. Keep all scripts 5.1-compatible.

**PersonalizationCSP values** (`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP`):
`DesktopImagePath`, `DesktopImageUrl`, `DesktopImageStatus` (DWORD 1) and the same three for
`LockScreenImage*`. These are *values* under one key, not subkeys; without `Status = 1` nothing
happens. Once set, the user can't pick a background in Settings. `-Uninstall` deliberately removes
only the tasks, not these values (user's choice, 2026-11-17).

**Two providers, chosen by `Provider` (Auto/Unsplash/Commons).** Colleagues balked at creating an
Unsplash account + key, and neither can be scripted (no signup/app API; Unsplash wants the
guideline boxes ticked by hand). So Wikimedia Commons featured pictures (no key) was added, and `Auto`
uses it whenever `DesktopSwitcher.local.ps1` has no key (2026-12-01). `Get-UnsplashPhoto` and
`Get-CommonsPhoto` (Common) return the same object (`Id`, `ImageUrl`, `Title`, `Caption`,
`ReportUrl`/`ReportHeaders`, `Info` for the `.json`), so `Switch-Wallpaper.ps1` is provider-agnostic.
Bing image of the day / Spotlight were rejected (daily only, undocumented); Picsum has no subject filter.

**Commons.** One API call per run: `generator=search` with `incategory:"Featured pictures of X"`
(or `deepcat:` for a `'X*'` entry), `filew:>2559 filemime:image/jpeg`, `gsrsort=random`, 20 results,
then locally keep aspect 1.3–2.4 (no portraits, no panoramas). `iiurlwidth` gives a ready thumbnail URL.
- Broad categories with `deepcat:` drag in off-topic photos (a clam and a door under *landscapes*,
  studio geckos under *animals*), hence specific categories with `incategory:`; only `birds*` uses
  subcategories (tested: fine).
- Rate limits (new in 2026, per minute): **10/min per IP without a compliant User-Agent**, 200/min with
  one. Compliant = contact URL or email; `$UserAgent` in Common carries the public repo URL (user OK'd
  sending it, 2026-12-01). Tested without it: blocked after ~15 quick requests. HTTP 429 → WARN + keep
  current wallpaper (exit 0). Tasks fire at the minute of install, so colleagues behind one NAT IP are
  spread over the hour anyway; no RandomDelay needed.
- Title (`Get-CommonsTitle`): `ImageDescription` (HTML, `iiextmetadatalanguage=en`) → drop
  `(...)` asides, first sentence (abbreviation-aware: `St.`), cut at the last comma before 80 chars;
  fallback `ObjectName`. Credit line: `Photo: <Artist>, <licence>, Wikimedia Commons` (CC attribution:
  author, licence, source; the page URL is in the `.json`).

**Unsplash source selection.** Config has `Topics` (slugs) and `Collections` (IDs). Each run picks *one*
random source, then a random photo from it — every source weighs equally regardless of size.
`/photos/random` wants topic **IDs**, so the slug is resolved via `/topics/{slug}` each run.
Collections need IDs too (names don't work) — `Find-UnsplashCollection.ps1 -Query`/`-Id`/`-Topics`.
Avoid `illustration-*` topics (drawings, not photos). The user wants only nature and architecture
photos, so the sources are `nature`, `architecture-interior`, `travel` and `animals` (2026-11-30).
`wallpapers` was dropped: it is about the intended use, not the subject, and kept serving patterns
and abstract renders. `3d-renders`, `textures-patterns`, `patterns` and `experimental` are the same kind of
material. Topics are community-submitted, so even `nature` occasionally serves an abstract painting.
A keyword filter (request `count=10` and skip photos whose `alt_description`/`description` matches
"abstract", "pattern" and similar words, at no extra API cost) was proposed and deferred: add it
only if unwanted images keep turning up.

**Unsplash API.** Only the **Access Key** is used (`Authorization: Client-ID …`); the Secret Key is
for OAuth user flows. Both are 43 chars, so "OAuth error: The access token is invalid" with a
well-formed key = probably the Secret Key was filled in. API guidelines: call
`links.download_location` per used photo; attribution goes into the `.json` next to each image.
3 calls per run → hourly is far below the 50 req/h demo limit.

**All API calls go through `Invoke-JsonApi` (Common), never `Invoke-RestMethod`.** It also sends
`$UserAgent`, which Wikimedia requires (image downloads pass `-UserAgent $UserAgent` too). Unsplash
sends `application/json` without a charset; 5.1 then decodes it as ISO-8859-1, so `Gjógv` landed in
the `.json` as `GjÃ³gv` (fixed 2026-11-25). The helper decodes the raw bytes as UTF-8. Image downloads
(`-OutFile`) are binary and unaffected. Keep `.ps1` files ASCII-only — 5.1 reads BOM-less scripts as ANSI.

**Caption burned into the image** (`Add-PhotoCaption`, System.Drawing, in Download before the `.tmp` →
`.jpg` move), not a clickable link: Windows has no click action on the wallpaper, and Spotlight's
"Learn about this picture" icon can't be reused (user chose caption only, 2026-11-25).
- Placement is computed for *Fill* cropping: the area visible on both 16:9 and 16:10 screens, then
  2.5% from the right and 7% up (taskbar / lock screen icons). A fixed % of the full image would be
  cropped away on 4:3 and 3:2 photos. Font sizes scale with that visible width.
- Text: `location.name`, but `city, country` when the name contains a digit (it's sometimes a street
  address), else `alt_description`; line 2 is the Unsplash attribution format. Not `description` —
  that is the photographer's free text, often a paragraph with URLs.
- Any photo field can be null (seen: no location, alt text or description at all). Title falls back
  location → `city, country` → `alt_description` → first line of `description` (≤ 80 chars, no URL),
  else only the credit line; credit falls back to `user.username`. The title is logged and stored as
  `caption` in the `.json`.
- Grayscale JPEGs (black-and-white photos on Commons) load as `Format8bppIndexed`, and
  `Graphics.FromImage` refuses indexed images: `Add-PhotoCaption` redraws them onto a 24bpp copy
  first (2026-12-01). Unsplash never served one (imgix always delivers RGB).
- A caption failure logs WARN and keeps the plain image. GDI+ does no font fallback, so CJK place
  names would show as boxes (none seen yet).

## Files & secrets

- `DesktopSwitcher.local.ps1` (gitignored) holds `$UnsplashAccessKey`. Never print it; check it
  masked (length/prefix) only.
- `wallpapers\` and `logs\` are gitignored. File names start with a timestamp, so name sort = age;
  `KeepCount` (config) applies, the current image is never removed. Hourly → 20 ≈ last 20 hours.
- Log lines carry the account (`[SYSTEM]` vs. user) — the quickest way to see which task did what.

## Gotchas

- **5.1 execution policy is `Undefined` (= Restricted) on this machine**; only pwsh 7 has
  `RemoteSigned`. The tasks therefore pass `-ExecutionPolicy RemoteSigned` (process scope). From
  Claude Code, test 5.1 compatibility by parsing inline (`Parser]::ParseFile`) via
  `env -u PSModulePath powershell.exe -NoProfile -Command …`; run the scripts themselves with
  `pwsh -NoProfile -File …`. See `~/.claude/notes/powershell.md`.
- **A non-admin session can't see the SYSTEM task** (`Get-ScheduledTask` omits it, `schtasks` says
  "Access is denied"). The installer prints task/script/interval/next run at the end for that reason;
  otherwise verify via the log.
- **Colleagues install via `Setup.cmd`** → `Setup.ps1` (non-elevated, 5.1): optional guided Unsplash key
  (opens the pages, reads the key masked, validates it with one call: 401 = probably the Secret Key),
  then the installer — machine mode via `Start-Process -Verb RunAs` with *their* `-UserId -RunNow`, user
  mode in-process with `-UserOnly -RunNow` — then tails the log until `Desktop wallpaper applied`
  (logged by Set-UserWallpaper in both modes).
- **Admin detection: `whoami /groups /fo csv` contains `"S-1-5-32-544"`** (language-independent SID).
  Under UAC, `WindowsIdentity.Groups` and `IsInRole` both omit the *deny-only* Administrators group, so
  an admin looks like a normal user (verified on this machine).
  The `.cmd` runs `Unblock-File` first: a ZIP download carries Mark of the Web, and `RemoteSigned`
  (also the tasks' policy) refuses such files.
- **Installing needs elevation, and `!` runs bash.** Hand the user:
  `! pwsh -NoProfile -Command "Start-Process pwsh -Verb RunAs -ArgumentList '-NoProfile','-NoExit','-File','<repo>/Install-DesktopSwitcher.ps1'"`
  (`<repo>` = absolute repo path with forward slashes; add `'-UserId','DOMAIN\user'` if elevating with a separate admin account, else
  Apply binds to the admin).
- The Apply task launches via `conhost.exe --headless` so no console window flashes every hour.
- **5.1: `.Count` of a lone `[pscustomobject]` is `$null`** (fixed in pwsh 6.1, so pwsh tests miss
  it). A one-line caption drew an empty band without any error (2026-12-01). Wrap loop/pipeline
  results in `@(…)` before using `.Count` or a `for` over them.
- `foreach (…) { … } | Format-List` is a parse error — wrap the statement in `$( … )`.
- **Re-captioning the current wallpaper** (e.g. after a caption fix) needs no new download: take
  `DesktopImagePath` from the CSP key, rebuild the lines from its `.json` (`caption` + credit), run
  `Add-PhotoCaption` on the file in place, then `Set-UserWallpaper.ps1` (5.1, as the user). Windows shows
  a cached copy (`TranscodedWallpaper`), so the file isn't locked, and without the re-apply nothing changes.
- **Testing a provider without admin:** dot-source Common and call `Get-CommonsPhoto`/`Get-UnsplashPhoto`
  + `Add-PhotoCaption` on a scratch copy; `Switch-Wallpaper.ps1` itself needs admin for the HKLM CSP write.
