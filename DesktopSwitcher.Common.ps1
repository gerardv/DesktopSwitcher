# Shared settings and helpers, dot-sourced by the other scripts.

$script:RepoRoot         = $PSScriptRoot
$script:WallpaperDir     = Join-Path $RepoRoot 'wallpapers'
$script:LogDir           = Join-Path $RepoRoot 'logs'
$script:LogFile          = Join-Path $LogDir 'DesktopSwitcher.log'
$script:CspKey           = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP'
$script:TaskPath         = '\DesktopSwitcher\'
$script:DownloadTaskName = 'Download'   # runs as SYSTEM: Unsplash download + CSP registry
$script:ApplyTaskName    = 'Apply'      # runs as the user: immediate desktop + lock screen refresh

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] [{2}] {3}' -f (Get-Date), $Level, [Environment]::UserName, $Message
    Write-Host $line
    try {
        if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
        # Simple rotation: keep one previous log of ~1 MB
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 1MB) {
            Move-Item -Path $LogFile -Destination "$LogFile.old" -Force
        }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    } catch {
        # Logging must never break the actual work
    }
}

function Get-DesktopSwitcherConfig {
    Import-PowerShellDataFile -Path (Join-Path $RepoRoot 'DesktopSwitcher.config.psd1')
}

function Get-UnsplashAccessKey {
    $localFile = Join-Path $RepoRoot 'DesktopSwitcher.local.ps1'
    if (-not (Test-Path $localFile)) {
        throw "Missing $localFile - copy DesktopSwitcher.local.ps1.example and fill in your Unsplash access key."
    }
    . $localFile
    if ([string]::IsNullOrWhiteSpace($UnsplashAccessKey) -or $UnsplashAccessKey -like '<*>') {
        throw "`$UnsplashAccessKey is not set in $localFile"
    }
    $UnsplashAccessKey
}

function Get-UnsplashHeaders {
    @{
        Authorization    = "Client-ID $(Get-UnsplashAccessKey)"
        'Accept-Version' = 'v1'
    }
}

function Invoke-UnsplashApi {
    # GET an Unsplash API endpoint and return the parsed JSON.
    # Not Invoke-RestMethod: Unsplash sends 'application/json' without a charset, and Windows
    # PowerShell 5.1 then decodes the body as ISO-8859-1 (an o-acute shows up as 'A-tilde + superscript 3'). Decoding the raw
    # bytes as UTF-8 ourselves avoids that.
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][hashtable]$Headers,
        [hashtable]$Body
    )
    $params = @{ Method = 'Get'; Uri = $Uri; Headers = $Headers; UseBasicParsing = $true }
    if ($Body) { $params.Body = $Body }
    $response = Invoke-WebRequest @params
    $result   = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray()) | ConvertFrom-Json
    $result   # via a variable, so a JSON array is enumerated (5.1's ConvertFrom-Json emits it as one object)
}
