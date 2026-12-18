#Requires -Version 7.0
<#
.SYNOPSIS
    OMDb API client for Stagearr
.DESCRIPTION
    Provides OMDb API integration for enriching email notifications with movie/TV metadata.
    Fetches poster images, ratings (IMDb, Rotten Tomatoes, Metacritic), genre, runtime, etc.
    
    Design principles:
    - Graceful failure: Returns $null on any error (timeout, not found, API error)
    - Verbose-only output: No console output, only verbose for troubleshooting
    - Short timeout: Optional enrichment shouldn't delay job completion
    - Pure helper function: ConvertTo-SAOmdbDisplayData is unit-testable
    
    API Reference: https://www.omdbapi.com/
#>

#region Constants

$script:SAOmdbBaseUrl = 'https://www.omdbapi.com/'

#endregion

#region Pure Helper Functions

function ConvertTo-SAOmdbDisplayData {
    <#
    .SYNOPSIS
        Normalizes OMDb API response into display-ready data.
    .DESCRIPTION
        Pure function - no I/O. Extracts and normalizes data from the raw OMDb API 
        response into a consistent hashtable for display in emails.
        
        Handles:
        - Extracting ratings from the Ratings array (IMDb, Rotten Tomatoes, Metacritic)
        - Normalizing "N/A" values to $null
        - Truncating plot to configured max length
        - Converting IMDb rating format (e.g., "7.4/10" to "7.4")
    .PARAMETER Response
        Raw response hashtable/object from OMDb API.
    .PARAMETER PlotMaxLength
        Maximum length for plot text (0 = no truncation).
    .OUTPUTS
        Hashtable with normalized display data, or $null if response is invalid.
    .EXAMPLE
        $displayData = ConvertTo-SAOmdbDisplayData -Response $apiResponse -PlotMaxLength 150
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [object]$Response,
        
        [Parameter()]
        [int]$PlotMaxLength = 0
    )
    
    # Validate response
    if ($null -eq $Response) {
        return $null
    }
    
    # Check for API error response
    if ($Response.Response -eq 'False') {
        return $null
    }
    
    # Helper to normalize N/A values
    $normalizeValue = {
        param([string]$Value)
        if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq 'N/A') {
            return $null
        }
        return $Value.Trim()
    }
    
    # Extract ratings from the Ratings array
    $imdbRating = $null
    $rottenTomatoes = $null
    $metacritic = $null
    
    # First try the Ratings array (more reliable)
    if ($Response.Ratings -and $Response.Ratings.Count -gt 0) {
        foreach ($rating in $Response.Ratings) {
            switch ($rating.Source) {
                'Internet Movie Database' {
                    # Format: "7.4/10" -> "7.4"
                    if ($rating.Value -match '^([\d.]+)/10$') {
                        $imdbRating = $Matches[1]
                    }
                }
                'Rotten Tomatoes' {
                    # Format: "85%" -> "85%"
                    $rottenTomatoes = $rating.Value
                }
                'Metacritic' {
                    # Format: "80/100" -> "80"
                    if ($rating.Value -match '^(\d+)/100$') {
                        $metacritic = $Matches[1]
                    }
                }
            }
        }
    }
    
    # Fallback to top-level fields if not in Ratings array
    if ($null -eq $imdbRating -and $Response.imdbRating) {
        $imdbRating = & $normalizeValue $Response.imdbRating
    }
    if ($null -eq $metacritic -and $Response.Metascore) {
        $metacritic = & $normalizeValue $Response.Metascore
    }
    
    # Process plot with optional truncation
    $plot = & $normalizeValue $Response.Plot
    if ($null -ne $plot -and $PlotMaxLength -gt 0 -and $plot.Length -gt $PlotMaxLength) {
        $plot = $plot.Substring(0, $PlotMaxLength - 3).TrimEnd() + '...'
    }
    
    # Build normalized result
    $result = @{
        Title          = & $normalizeValue $Response.Title
        Year           = & $normalizeValue $Response.Year
        ImdbId         = & $normalizeValue $Response.imdbID
        ImdbRating     = $imdbRating
        RottenTomatoes = $rottenTomatoes
        Metacritic     = $metacritic
        Genre          = & $normalizeValue $Response.Genre
        Runtime        = & $normalizeValue $Response.Runtime
        Plot           = $plot
        Poster         = & $normalizeValue $Response.Poster
        Type           = & $normalizeValue $Response.Type
        TotalSeasons   = & $normalizeValue $Response.totalSeasons
        Director       = & $normalizeValue $Response.Director
        Actors         = & $normalizeValue $Response.Actors
    }
    
    return $result
}

#endregion

#region HTTP Functions

function Invoke-SAOmdbRequest {
    <#
    .SYNOPSIS
        Makes an HTTP request to the OMDb API.
    .DESCRIPTION
        Lightweight HTTP wrapper specifically for OMDb requests.
        Unlike Invoke-SAWebRequest, this does NOT retry on failure - OMDb enrichment
        is optional and shouldn't delay job completion.
        
        Returns $null on any failure (timeout, network error, API error).
    .PARAMETER Uri
        Full request URI including query parameters.
    .PARAMETER TimeoutSeconds
        Request timeout (default: 5).
    .OUTPUTS
        PSCustomObject with API response, or $null on failure.
    .EXAMPLE
        $response = Invoke-SAOmdbRequest -Uri "https://www.omdbapi.com/?t=Inception&y=2010&apikey=xxx"
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri,
        
        [Parameter()]
        [int]$TimeoutSeconds = 5
    )
    
    try {
        $requestParams = @{
            Uri             = $Uri
            Method          = 'GET'
            TimeoutSec      = $TimeoutSeconds
            UseBasicParsing = $true
            ErrorAction     = 'Stop'
        }

        # Make request (suppress built-in verbose)
        $response = Invoke-WebRequest @requestParams -Verbose:$false

        if ($response.StatusCode -ne 200) {
            Write-SAVerbose -Label 'OMDb' -Text "HTTP $($response.StatusCode)"
            return $null
        }
        
        # Parse JSON response
        $data = $response.Content | ConvertFrom-Json
        
        # Check for OMDb error response
        if ($data.Response -eq 'False') {
            $errorMsg = if ($data.Error) { $data.Error } else { 'Unknown error' }
            Write-SAVerbose -Label 'OMDb' -Text "API error: $errorMsg"
            return $null
        }
        
        return $data
        
    } catch [System.Net.WebException] {
        $errorMsg = $_.Exception.Message
        if ($errorMsg -match 'timed out') {
            Write-SAVerbose -Label 'OMDb' -Text "Request timed out after $TimeoutSeconds seconds"
        } else {
            Write-SAVerbose -Label 'OMDb' -Text "Network error: $errorMsg"
        }
        return $null
        
    } catch {
        Write-SAVerbose -Label 'OMDb' -Text "Request failed: $($_.Exception.Message)"
        return $null
    }
}

function ConvertFrom-SAWebResponseBytes {
    <#
    .SYNOPSIS
        Returns the body of an Invoke-WebRequest response as bytes.
    .DESCRIPTION
        Content is a string for some content types, so the raw stream is read when present.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Response
    )

    if ($Response.RawContentStream) {
        $Response.RawContentStream.Position = 0
        $memStream = [System.IO.MemoryStream]::new()
        try {
            $Response.RawContentStream.CopyTo($memStream)
            return , $memStream.ToArray()
        } finally {
            $memStream.Dispose()
        }
    }
    if ($Response.Content -is [byte[]]) {
        return , $Response.Content
    }
    if ($Response.Content -is [string]) {
        return , [System.Text.Encoding]::Latin1.GetBytes($Response.Content)
    }
    return , [byte[]]@()
}

function Test-SAPosterImage {
    <#
    .SYNOPSIS
        Whether image bytes are a complete poster: clearly taller than wide. Pure function.
    .DESCRIPTION
        Reads the size from the JPEG frame header or the PNG header. A JPEG must also end
        with its end marker, which a transfer cut off midway lacks. Other formats fail.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [byte[]]$Bytes
    )

    $width = 0
    $height = 0
    if ($Bytes.Length -ge 24 -and $Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47) {
        $width = ([int]$Bytes[18] -shl 8) -bor $Bytes[19]
        $height = ([int]$Bytes[22] -shl 8) -bor $Bytes[23]
    } elseif ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8) {
        if ($Bytes[-2] -ne 0xFF -or $Bytes[-1] -ne 0xD9) {
            return $false
        }
        $i = 2
        while ($i + 8 -lt $Bytes.Length -and $Bytes[$i] -eq 0xFF) {
            $marker = $Bytes[$i + 1]
            # Start-of-frame markers carry the size; C4, C8 and CC are other segments
            if ($marker -ge 0xC0 -and $marker -le 0xCF -and $marker -notin 0xC4, 0xC8, 0xCC) {
                $height = ([int]$Bytes[$i + 5] -shl 8) -bor $Bytes[$i + 6]
                $width = ([int]$Bytes[$i + 7] -shl 8) -bor $Bytes[$i + 8]
                break
            }
            $i += 2 + (([int]$Bytes[$i + 2] -shl 8) -bor $Bytes[$i + 3])
        }
    }

    # Posters are 2:3; stills are wide and IMDb's thumbnails often square
    return $width -gt 0 -and $height -ge $width * $script:SAConstants.PosterMinAspectRatio
}

function New-SAPosterData {
    <#
    .SYNOPSIS
        Wraps poster bytes for an inline email attachment and the Pushover image.
    .DESCRIPTION
        Mailozaurr takes the Content-ID from the attachment's file name, so the ID carries
        the extension.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [byte[]]$Bytes,

        [Parameter()]
        [string]$MimeType = 'image/jpeg'
    )

    $ext = switch ($MimeType) {
        'image/png'  { '.png' }
        'image/gif'  { '.gif' }
        'image/webp' { '.webp' }
        default      { '.jpg' }
    }
    return @{
        Bytes     = $Bytes
        MimeType  = $MimeType
        ContentId = "poster-$([guid]::NewGuid().ToString('N').Substring(0, 8))$ext"
    }
}

function Get-SAOmdbPosterData {
    <#
    .SYNOPSIS
        Downloads a poster image and returns structured data for CID attachment.
    .DESCRIPTION
        Downloads the poster from the given URL and returns a hashtable with:
        - Bytes: Raw image bytes for attachment
        - MimeType: MIME type (image/jpeg, image/png, etc.)
        - ContentId: Unique CID for email attachment reference
        
        This data structure supports CID (Content-ID) inline attachments in HTML emails,
        which are the industry standard for displaying images in email clients.
        Gmail and most modern email clients block inline base64 images for security,
        but properly support CID-referenced attachments.
        
        Returns $null on any failure (timeout, 404, network error), and for an image that
        is not a poster (see Test-SAPosterImage).
    .PARAMETER PosterUrl
        URL to the poster image (typically from OMDb Poster field).
    .PARAMETER TimeoutSeconds
        Request timeout (default: 5).
    .OUTPUTS
        Hashtable with Bytes, MimeType, ContentId properties, or $null on failure.
    .EXAMPLE
        $posterData = Get-SAOmdbPosterData -PosterUrl "https://m.media-amazon.com/images/M/..."
        # Returns: @{ Bytes = [byte[]]; MimeType = 'image/jpeg'; ContentId = 'poster-abc123' }
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PosterUrl,
        
        [Parameter()]
        [int]$TimeoutSeconds = 5
    )
    
    # Validate URL
    if ([string]::IsNullOrWhiteSpace($PosterUrl) -or $PosterUrl -eq 'N/A') {
        return $null
    }
    
    try {
        $requestParams = @{
            Uri             = $PosterUrl
            Method          = 'GET'
            TimeoutSec      = $TimeoutSeconds
            UseBasicParsing = $true
            ErrorAction     = 'Stop'
        }

        # Make request (suppress built-in verbose)
        $response = Invoke-WebRequest @requestParams -Verbose:$false

        if ($response.StatusCode -ne 200) {
            Write-SAVerbose -Label 'OMDb' -Text "Poster download failed: HTTP $($response.StatusCode)"
            return $null
        }
        
        $imageBytes = ConvertFrom-SAWebResponseBytes -Response $response

        if ($null -eq $imageBytes -or $imageBytes.Length -eq 0) {
            Write-SAVerbose -Label 'OMDb' -Text 'Poster download returned empty content'
            return $null
        }

        # IMDb's main image for a new title is often a scene from it
        if (-not (Test-SAPosterImage -Bytes $imageBytes)) {
            Write-SAVerbose -Label 'OMDb' -Text 'Poster skipped: the image is not a poster (wider than tall, or incomplete)'
            return $null
        }
        
        # Determine MIME type from URL or default to JPEG
        $mimeType = 'image/jpeg'
        if ($PosterUrl -match '\.png($|\?)') {
            $mimeType = 'image/png'
        } elseif ($PosterUrl -match '\.gif($|\?)') {
            $mimeType = 'image/gif'
        } elseif ($PosterUrl -match '\.webp($|\?)') {
            $mimeType = 'image/webp'
        }
        
        $posterData = New-SAPosterData -Bytes $imageBytes -MimeType $mimeType
        $sizeKb = [math]::Round($imageBytes.Length / 1024, 0)
        Write-SAVerbose -Label 'OMDb' -Text "Poster downloaded ($sizeKb KB, CID: $($posterData.ContentId))"
        return $posterData
        
    } catch [System.Net.WebException] {
        $errorMsg = $_.Exception.Message
        if ($errorMsg -match 'timed out') {
            Write-SAVerbose -Label 'OMDb' -Text "Poster download timed out after $TimeoutSeconds seconds"
        } elseif ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) {
            Write-SAVerbose -Label 'OMDb' -Text 'Poster not found (404)'
        } else {
            Write-SAVerbose -Label 'OMDb' -Text "Poster download failed: $errorMsg"
        }
        return $null
        
    } catch {
        Write-SAVerbose -Label 'OMDb' -Text "Poster download failed: $($_.Exception.Message)"
        return $null
    }
}

#endregion

#region Main Entry Point

function Get-SAOmdbMetadata {
    <#
    .SYNOPSIS
        Fetches movie/TV metadata from OMDb API.
    .DESCRIPTION
        Main entry point for OMDb integration. Fetches metadata including ratings,
        genre, runtime, and optionally downloads the poster as base64.

        Lookup strategy (in priority order):
        1. If ImdbId provided: exact lookup by IMDB ID (most reliable)
        2. If Title provided: search by title + optional year
        3. If neither: return $null

        Returns $null on any failure - email renders normally without OMDb data.
    .PARAMETER ImdbId
        IMDB ID for exact lookup (e.g., "tt11737520"). Takes priority over Title.
    .PARAMETER Title
        Movie or TV show title to search for. Used when ImdbId is not available.
    .PARAMETER Year
        Release year (optional but recommended for accuracy with title search).
    .PARAMETER Type
        Content type: 'movie' or 'series' (default: movie).
    .PARAMETER Config
        OMDb configuration hashtable with:
        - apiKey: OMDb API key (required)
        - timeoutSeconds: Request timeout (default: 5)
        - poster.enabled: Whether to download poster (default: true)
        - display.plot: Whether to include plot (default: false)
        - display.plotMaxLength: Max plot length (default: 150)
    .PARAMETER IncludePlot
        Keep the plot even when display.plot is off, for a notification channel that
        shows it on its own terms. The caller then removes it from the email itself.
    .OUTPUTS
        Hashtable with metadata, or $null on failure.
    .EXAMPLE
        $omdb = Get-SAOmdbMetadata -ImdbId "tt11737520" -Type "series" -Config $config.omdb
    .EXAMPLE
        $omdb = Get-SAOmdbMetadata -Title "Inception" -Year "2010" -Config $config.omdb
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [string]$ImdbId,

        [Parameter()]
        [string]$Title,

        [Parameter()]
        [string]$Year,

        [Parameter()]
        [ValidateSet('movie', 'series')]
        [string]$Type = 'movie',

        [Parameter()]
        [hashtable]$Config,

        [Parameter()]
        [switch]$IncludePlot
    )
    
    # Validate config
    if ($null -eq $Config) {
        Write-SAVerbose -Label 'OMDb' -Text 'No configuration provided'
        return $null
    }
    
    if (-not $Config.enabled) {
        Write-SAVerbose -Label 'OMDb' -Text 'Feature disabled in configuration'
        return $null
    }
    
    $apiKey = $Config.apiKey
    if ([string]::IsNullOrWhiteSpace($apiKey)) {
        Write-SAVerbose -Label 'OMDb' -Text 'No API key configured'
        return $null
    }
    
    # Get configuration options with defaults
    $timeoutSeconds = if ($Config.timeoutSeconds -gt 0) { $Config.timeoutSeconds } else { 5 }
    $posterEnabled = if ($null -ne $Config.poster -and $null -ne $Config.poster.enabled) { $Config.poster.enabled } else { $true }
    $plotEnabled = if ($null -ne $Config.display -and $null -ne $Config.display.plot) { $Config.display.plot } else { $false }
    $plotEnabled = $plotEnabled -or $IncludePlot
    $plotMaxLength = if ($null -ne $Config.display -and $Config.display.plotMaxLength -gt 0) { $Config.display.plotMaxLength } else { 150 }
    
    # Validate: need at least ImdbId or Title
    $hasImdbId = -not [string]::IsNullOrWhiteSpace($ImdbId)
    $hasTitle = -not [string]::IsNullOrWhiteSpace($Title)

    if (-not $hasImdbId -and -not $hasTitle) {
        Write-SAVerbose -Label 'OMDb' -Text 'No IMDB ID or title provided'
        return $null
    }

    # Build request URL - IMDB ID lookup takes priority
    if ($hasImdbId) {
        # Ensure tt prefix
        $normalizedId = if ($ImdbId -match '^tt') { $ImdbId } else { "tt$ImdbId" }
        $url = "${script:SAOmdbBaseUrl}?apikey=$apiKey&i=$normalizedId&type=$Type"
        $searchDesc = "$normalizedId"
    } else {
        $encodedTitle = [System.Web.HttpUtility]::UrlEncode($Title)
        $url = "${script:SAOmdbBaseUrl}?apikey=$apiKey&t=$encodedTitle&type=$Type"
        if (-not [string]::IsNullOrWhiteSpace($Year)) {
            $url += "&y=$Year"
        }
        $searchDesc = if (-not [string]::IsNullOrWhiteSpace($Year)) { "`"$Title`" ($Year)" } else { "`"$Title`"" }
    }

    # Add plot if enabled
    if ($plotEnabled) {
        $url += '&plot=short'
    }

    # Log search with full query parameters
    $lookupMethod = if ($hasImdbId) { 'by IMDB ID' } else { 'by title' }
    Write-SAVerbose -Label 'OMDb' -Text "Fetching metadata ${lookupMethod}: $searchDesc (type=$Type)"

    # Make API request
    $response = Invoke-SAOmdbRequest -Uri $url -TimeoutSeconds $timeoutSeconds

    if ($null -eq $response) {
        Write-SAVerbose -Label 'OMDb' -Text "No match found for $searchDesc"
        return $null
    }
    
    # Convert to display data
    $plotMax = if ($plotEnabled) { $plotMaxLength } else { 0 }
    $displayData = ConvertTo-SAOmdbDisplayData -Response $response -PlotMaxLength $plotMax
    
    if ($null -eq $displayData) {
        Write-SAVerbose -Label 'OMDb' -Text 'Failed to parse API response'
        return $null
    }
    
    # Clear plot if not enabled (in case API returned it anyway)
    if (-not $plotEnabled) {
        $displayData.Plot = $null
    }
    
    # Log success with full details for troubleshooting mismatches
    $ratingInfo = if ($displayData.ImdbRating) { "IMDb $($displayData.ImdbRating)" } else { 'no rating' }
    $genreInfo = if ($displayData.Genre) { $displayData.Genre } else { 'unknown genre' }
    $returnedTitle = if ($displayData.Title) { $displayData.Title } else { '?' }
    $returnedYear = if ($displayData.Year) { $displayData.Year } else { '?' }
    $returnedImdb = if ($displayData.ImdbId) { $displayData.ImdbId } else { '?' }
    $returnedType = if ($displayData.Type) { $displayData.Type } else { '?' }
    Write-SAVerbose -Label 'OMDb' -Text "Found `"$returnedTitle`" ($returnedYear) [$returnedType] - $returnedImdb, $ratingInfo, $genreInfo"
    
    # Download poster if enabled
    if ($posterEnabled -and $displayData.Poster) {
        Write-SAVerbose -Label 'OMDb' -Text 'Downloading poster...'
        $posterData = Get-SAOmdbPosterData -PosterUrl $displayData.Poster -TimeoutSeconds $timeoutSeconds
        $displayData.PosterData = $posterData
    } else {
        $displayData.PosterData = $null
    }
    
    # Remove raw poster URL from output (we have PosterData now)
    $displayData.Remove('Poster')
    
    return $displayData
}

#endregion
