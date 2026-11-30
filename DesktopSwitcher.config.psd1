@{
    # Photo sources. Each run picks ONE random source from Topics + Collections combined,
    # then a random photo from that source (so every source weighs equally, whatever its size).

    # Unsplash topic slugs (curated by Unsplash). List them with:
    #   .\Find-UnsplashCollection.ps1 -Topics
    Topics      = @(
        'nature'
        'architecture-interior'
        'travel'
        'animals'
    )

    # Unsplash collection IDs (not names). Find IDs with:
    #   .\Find-UnsplashCollection.ps1 -Query '4k wallpapers'
    Collections = @(
    )

    # landscape | portrait | squarish
    Orientation = 'landscape'

    # Download width in pixels (Unsplash scales the raw image server-side)
    Width       = 3840

    # JPEG quality 1-100
    Quality     = 85

    # Print location/description + "Photo by ... on Unsplash" bottom-right on the image
    Caption     = $true

    # Number of downloaded wallpapers to keep in .\wallpapers (current one is always kept)
    KeepCount   = 20
}
