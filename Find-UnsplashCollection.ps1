<#
.SYNOPSIS
    Looks up Unsplash topic slugs and collection IDs for DesktopSwitcher.config.psd1.

.EXAMPLE
    .\Find-UnsplashCollection.ps1 -Topics
    Lists all Unsplash topics (use the Slug in Topics).

.EXAMPLE
    .\Find-UnsplashCollection.ps1 -Query '4k wallpapers'
    Searches collections (use the Id in Collections).

.EXAMPLE
    .\Find-UnsplashCollection.ps1 -Id 'https://unsplash.com/collections/<id>/<slug>'
    Shows the details of one collection (accepts an ID or a full URL).
#>
[CmdletBinding(DefaultParameterSetName = 'Search')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Search', Position = 0)][string]$Query,
    [Parameter(ParameterSetName = 'Search')][ValidateRange(1, 30)][int]$Count = 10,
    [Parameter(Mandatory, ParameterSetName = 'Id')][string]$Id,
    [Parameter(Mandatory, ParameterSetName = 'Topics')][switch]$Topics
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
. (Join-Path $PSScriptRoot 'DesktopSwitcher.Common.ps1')

$headers = Get-UnsplashHeaders

function Format-Collection($c) {
    [pscustomobject]@{
        Id     = $c.id
        Title  = $c.title
        Photos = $c.total_photos
        Owner  = $c.user.username
        Url    = $c.links.html
    }
}

switch ($PSCmdlet.ParameterSetName) {
    'Topics' {
        $page = 1
        $all  = do {
            $batch = @(Invoke-UnsplashApi -Uri 'https://api.unsplash.com/topics' -Headers $headers -Body @{ per_page = 30; page = $page })
            $batch
            $page++
        } while ($batch.Count -eq 30 -and $page -le 10)
        $all | Sort-Object title | ForEach-Object {
            [pscustomobject]@{ Slug = $_.slug; Title = $_.title; Photos = $_.total_photos }
        } | Format-Table -AutoSize
    }
    'Id' {
        if ($Id -match '/collections/([^/?#]+)') { $Id = $Matches[1] }
        Format-Collection (Invoke-UnsplashApi -Uri "https://api.unsplash.com/collections/$Id" -Headers $headers)
    }
    'Search' {
        $result = Invoke-UnsplashApi -Uri 'https://api.unsplash.com/search/collections' -Headers $headers -Body @{
            query    = $Query
            per_page = $Count
        }
        $result.results | ForEach-Object { Format-Collection $_ } | Format-Table -AutoSize
    }
}
