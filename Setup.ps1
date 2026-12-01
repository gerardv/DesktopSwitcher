<#
.SYNOPSIS
    Guided setup: picks the photo source (optionally walks you through getting an Unsplash key),
    then installs the scheduled tasks with administrator rights and shows the first download.

.DESCRIPTION
    Start it via Setup.cmd (double-click): that unblocks the downloaded files first and works
    whatever the PowerShell execution policy is. Runs as the normal user on purpose: that user's
    account is passed to the installer as -UserId, also when the admin prompt uses another account.

.PARAMETER SkipUnsplash
    Don't offer the Unsplash setup; use Wikimedia Commons (no account needed).
#>
[CmdletBinding()]
param(
    [switch]$SkipUnsplash
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

. (Join-Path $PSScriptRoot 'DesktopSwitcher.Common.ps1')

function Read-YesNo {
    param([string]$Question)
    $answer = "$(Read-Host "$Question [y/N]")".Trim()
    $answer -match '^(y|yes|j|ja)$'
}

function Test-UnsplashKey {
    # $null when the key works, else a message for the user
    param([string]$Key)
    try {
        Invoke-JsonApi -Uri 'https://api.unsplash.com/topics/nature' -Headers (Get-UnsplashHeaders -AccessKey $Key) | Out-Null
        $null
    } catch {
        $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        if ($status -eq 401) { 'Unsplash rejected this key. Is it the Secret Key? You need the Access Key, the one above it.' }
        else { "Could not check the key: $($_.Exception.Message)" }
    }
}

function Read-UnsplashKey {
    # Walks through account + app creation in the browser; returns a working key, or $null when skipped
    Write-Host ''
    Write-Host 'Step 1: log in to Unsplash, or create a free account. Opening the browser...'
    Start-Process 'https://unsplash.com/join'
    [void](Read-Host 'Press Enter once you are logged in')

    Write-Host ''
    Write-Host 'Step 2: create an "app" to get a key. Opening the developer page...'
    Write-Host '  - Click "Register as a developer" if asked (one time only)'
    Write-Host '  - Go to "Your apps" and click "New Application"'
    Write-Host '  - Tick all the boxes; name: DesktopSwitcher, description: Personal wallpaper'
    Write-Host '  - On the app page, scroll down to "Keys" and copy the ACCESS Key (not the Secret Key)'
    Start-Process 'https://unsplash.com/oauth/applications'

    while ($true) {
        Write-Host ''
        $secure = Read-Host 'Paste the Access Key here (it stays hidden; just Enter to skip)' -AsSecureString
        $bstr   = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try     { $key = "$([Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr))".Trim() }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        if (-not $key) { return $null }

        $problem = Test-UnsplashKey -Key $key
        if (-not $problem) { return $key }
        Write-Host $problem -ForegroundColor Yellow
    }
}

$userId = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Write-Host ''
Write-Host 'DesktopSwitcher setup' -ForegroundColor Cyan
Write-Host 'Puts a new photo on your desktop and lock screen every hour.'

# --- 1. Photo source --------------------------------------------------------------------------
$key = Get-UnsplashAccessKey -Optional
if ($key) {
    Write-Host ''
    Write-Host "Found an Unsplash access key ($($key.Substring(0, [Math]::Min(4, $key.Length)))...): photos come from Unsplash."
} elseif (-not $SkipUnsplash) {
    Write-Host ''
    Write-Host 'Photos come from Wikimedia Commons (featured pictures). No account needed.'
    Write-Host 'Optionally you can use Unsplash instead: that needs a free Unsplash account and a key,'
    Write-Host 'which this setup helps you create (takes about 3 minutes).'
    if (Read-YesNo 'Set up Unsplash?') {
        $key = Read-UnsplashKey
        if ($key) {
            $localFile = Join-Path $RepoRoot 'DesktopSwitcher.local.ps1'
            @(
                '# Written by Setup.ps1 - gitignored. Unsplash "Access Key" from https://unsplash.com/oauth/applications'
                "`$UnsplashAccessKey = '$($key -replace "'", "''")'"
            ) | Set-Content -Path $localFile -Encoding ASCII
            Write-Host "Key works and is saved in $localFile" -ForegroundColor Green
        } else {
            Write-Host 'Skipped: photos come from Wikimedia Commons.'
        }
    }
}

# --- 2. Scheduled tasks (needs admin) ---------------------------------------------------------
Write-Host ''
Write-Host 'Installing the scheduled tasks. Windows now asks for administrator rights...'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$installer  = Join-Path $PSScriptRoot 'Install-DesktopSwitcher.ps1'
$arguments  = '-NoProfile -ExecutionPolicy RemoteSigned -File "{0}" -UserId "{1}" -RunNow' -f $installer, $userId
$logStart   = if (Test-Path $LogFile) { (Get-Item $LogFile).Length } else { 0 }
try {
    $process = Start-Process -FilePath $powershell -ArgumentList $arguments -Verb RunAs -Wait -PassThru
} catch {
    Write-Host 'The administrator prompt was cancelled; nothing was installed. Run Setup.cmd again to retry.' -ForegroundColor Yellow
    exit 1
}
if ($process.ExitCode -ne 0) {
    Write-Host "The installer failed (exit code $($process.ExitCode)). Ask for help, or run Install-DesktopSwitcher.ps1 in an elevated PowerShell to see the error." -ForegroundColor Red
    exit 1
}
Write-Host "Installed for $userId." -ForegroundColor Green

# --- 3. Follow the first download in the log ------------------------------------------------
Write-Host ''
Write-Host 'Fetching the first photo...'
$deadline = (Get-Date).AddSeconds(90)
$done     = $false
while (-not $done -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 2
    if (-not (Test-Path $LogFile)) { continue }
    if ((Get-Item $LogFile).Length -lt $logStart) { $logStart = 0 }   # rotated meanwhile
    $stream = [IO.File]::Open($LogFile, 'Open', 'Read', 'ReadWrite')
    try {
        [void]$stream.Seek($logStart, 'Begin')
        $reader   = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)
        $new      = $reader.ReadToEnd()
        $logStart = $stream.Position
    } finally { $stream.Dispose() }
    foreach ($line in @($new -split '\r?\n' | Where-Object { $_ })) {
        Write-Host "  $line"
        if ($line -match 'PersonalizationCSP set to|\[ERROR\]|Rate limited') { $done = $true }
    }
}
Write-Host ''
if ($done) {
    Write-Host 'Done. Your desktop changes in a moment, and every hour from now on.' -ForegroundColor Green
} else {
    Write-Host "No download seen yet. It may still be running; see $LogFile" -ForegroundColor Yellow
}
Write-Host 'To remove: run Install-DesktopSwitcher.ps1 -Uninstall in an elevated PowerShell.'
