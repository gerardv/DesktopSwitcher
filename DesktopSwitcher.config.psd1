@{
    # Where photos come from:
    #   Auto     - Unsplash when DesktopSwitcher.local.ps1 has an access key, else Wikimedia Commons
    #   Unsplash - needs a free Unsplash account + access key (Setup.cmd walks you through it)
    #   Commons  - Wikimedia Commons "featured pictures": no account or key needed
    Provider    = 'Auto'

    # --- Wikimedia Commons ---
    # Each run picks ONE random category, then a random photo from it. 'mountains' means
    # 'Category:Featured pictures of mountains'; a trailing '*' includes its subcategories (wider,
    # but less strictly on topic). Browse: https://commons.wikimedia.org/wiki/Category:Featured_pictures_by_subject
    CommonsCategories = @(
        'mountains'
        'coasts'
        'forests'
        'bodies of water'
        'islands'
        'volcanoes'
        'clouds'
        'snow'
        'cityscapes'
        'buildings'
        'birds*'
    )

    # --- Unsplash ---
    # Each run picks ONE random source from Topics + Collections combined,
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

    # landscape | portrait | squarish (Unsplash; Commons always picks landscape)
    Orientation = 'landscape'

    # Download width in pixels (both providers scale server-side; never upscaled)
    Width       = 3840

    # JPEG quality 1-100 (Unsplash only)
    Quality     = 85

    # Print place/description + photographer credit bottom-right on the image
    Caption     = $true

    # Number of downloaded wallpapers to keep in .\wallpapers (current one is always kept)
    KeepCount   = 20
}
