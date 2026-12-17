#Requires -Version 7.0
<#
.SYNOPSIS
    Radarr and Sonarr (Arr) import functions for Stagearr
.DESCRIPTION
    Handles import/scan triggers for *arr applications (Radarr, Sonarr).
    Both applications share the same API structure, so generic functions
    handle both with app-specific configuration.
    
    Uses ManualImport API flow (Phase 3) for:
    - Pre-flight validation: Know rejection reasons before import attempt
    - Rich metadata: Title, year, ratings, poster URL from *arr (no OMDb needed)
    - Clear messaging: Distinguish between all rejected, partial rejection, and success
    - Email enrichment: ArrMetadata available for email notifications
    
    Exported functions:
    - Invoke-SAArrImport: Main import logic using ManualImport flow (generic)
    - Test-SAArrConnection: Connection test (generic)
    - Get-SAArrRecentErrors: Error log retrieval (generic)
    - Invoke-SAArrManualImportScan: Scan folder for importable files with metadata
    - Invoke-SAArrManualImportExecute: Execute import for specific files
    - Get-SAErrorTypeFromRejection: Map rejection reasons to error types
    
    Convenience wrappers (for semantic clarity):
    - Invoke-SARadarrImport, Invoke-SASonarrImport
    - Test-SARadarrConnection, Test-SASonarrConnection
    - Get-SARadarrRecentErrors, Get-SASonarrRecentErrors
    - Invoke-SARadarrManualImportScan, Invoke-SASonarrManualImportScan
    - Invoke-SARadarrManualImportExecute, Invoke-SASonarrManualImportExecute
    
    Internal helpers:
    - Invoke-SAImporterCommand: Send command to API
    - Wait-SAImporterCommand: Poll for command completion
    
    Dependencies:
    - Private/ImportUtility.ps1 (URL building, path translation)
    - Private/ImportResultParser.ps1 (error parsing, hints)
    - Private/ArrMetadata.ps1 (metadata extraction, filtering)
#>

#region Arr App Configuration

# Configuration lookup table for *arr applications (Radarr, Sonarr)
# This enables generic functions to handle both apps with minimal code duplication
# Note: Uses ManualImport API exclusively (legacy DownloadedMoviesScan/DownloadedEpisodesScan removed)
$script:ArrConfig = @{
    Radarr = @{
        Label                = 'Radarr'
        ApiVersion           = 'v3'
        CommandEndpoint      = '/api/v3/command'
        StatusEndpoint       = '/api/v3/system/status'
        LogEndpoint          = '/api/v3/log'
        ManualImportEndpoint = '/api/v3/manualimport'
    }
    Sonarr = @{
        Label                = 'Sonarr'
        ApiVersion           = 'v3'
        CommandEndpoint      = '/api/v3/command'
        StatusEndpoint       = '/api/v3/system/status'
        LogEndpoint          = '/api/v3/log'
        ManualImportEndpoint = '/api/v3/manualimport'
    }
}

#endregion

#region Generic Arr Functions

function Get-SAImportedEpisodeList {
    <#
    .SYNOPSIS
        Derives the list of imported (season, episode) pairs for a Sonarr import.
    .DESCRIPTION
        Pure function - no I/O. Walks the importable scan files (each carries an
        `.episodes` array with `id`, `seasonNumber`, `episodeNumber`) and returns the
        distinct season/episode pairs.

        When a verification result is supplied (Sonarr history of
        `downloadFolderImported` events, each carrying an `episodeId`), the list is
        filtered to only the episodes history confirms were imported. This makes the
        result precise for season packs and partial imports, where some episodes were
        already owned (filtered out before import) or silently skipped.

        When no verification is available (e.g. no DownloadId), all episodes from the
        importable files are returned as a best-effort fallback.
    .PARAMETER ImportableFiles
        Array of scan file objects that were sent for import.
    .PARAMETER Verification
        Optional verification result from Get-SAImportVerification (uses its .Records).
    .OUTPUTS
        Array of PSCustomObject with Season and Episode (int). May be empty.
    #>
    [CmdletBinding()]
    [OutputType([array])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$ImportableFiles,

        [Parameter()]
        [AllowNull()]
        [object]$Verification
    )

    $episodes = @()
    if ($null -eq $ImportableFiles) {
        return , $episodes
    }

    # Build the set of confirmed-imported episode IDs from verification history.
    # If history has no usable episodeIds, fall back to no filter (best-effort).
    $importedIds = $null
    if ($null -ne $Verification -and $null -ne $Verification.Records -and @($Verification.Records).Count -gt 0) {
        $importedIds = @{}
        foreach ($rec in @($Verification.Records)) {
            if ($null -ne $rec.episodeId) {
                $importedIds["$($rec.episodeId)"] = $true
            }
        }
        if ($importedIds.Count -eq 0) {
            $importedIds = $null
        }
    }

    $seen = @{}
    foreach ($file in @($ImportableFiles)) {
        if ($null -eq $file.episodes) {
            continue
        }
        foreach ($ep in @($file.episodes)) {
            if ($null -eq $ep.seasonNumber -or $null -eq $ep.episodeNumber) {
                continue
            }
            if ($null -ne $importedIds -and -not $importedIds.ContainsKey("$($ep.id)")) {
                continue
            }
            $key = "$($ep.seasonNumber):$($ep.episodeNumber)"
            if ($seen.ContainsKey($key)) {
                continue
            }
            $seen[$key] = $true
            $episodes += [PSCustomObject]@{
                Season  = [int]$ep.seasonNumber
                Episode = [int]$ep.episodeNumber
            }
        }
    }

    return , $episodes
}

function Test-SAArrShowFullyDownloaded {
    <#
    .SYNOPSIS
        Returns whether a Sonarr series has every aired, monitored episode on disk.
    .DESCRIPTION
        Queries GET /api/v3/series/{id} and compares the series statistics:
        fully downloaded = episodeCount > 0 AND episodeFileCount >= episodeCount.
        Sonarr's episodeCount already excludes unaired episodes and respects monitoring,
        so "complete" means "I have everything that is available to have."

        Best-effort: returns $false on any error (caller falls back to episode-level
        marking, which never over-claims).
    .PARAMETER AppType
        Must be 'Sonarr' (movies are single entities and do not use this).
    .PARAMETER Config
        Sonarr configuration hashtable (host, port, apiKey, ssl, urlRoot).
    .PARAMETER SeriesId
        Sonarr internal series id.
    .OUTPUTS
        [bool] $true when fully downloaded, else $false.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [object]$SeriesId
    )

    if ($AppType -ne 'Sonarr' -or $null -eq $SeriesId) {
        return $false
    }

    try {
        $urlInfo = Get-SAImporterBaseUrl -Config $Config
        $uri = "$($urlInfo.Url)/api/v3/series/$SeriesId"
        $headers = @{ 'X-Api-Key' = $Config.apiKey; 'Accept' = 'application/json' }
        if ($urlInfo.HostHeader) {
            $headers['Host'] = $urlInfo.HostHeader
        }

        $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSeconds 15 -MaxRetries 1
        if (-not $result.Success -or $null -eq $result.Data -or $null -eq $result.Data.statistics) {
            Write-SAVerbose -Text "Show completeness check failed for series $SeriesId"
            return $false
        }

        $stats = $result.Data.statistics
        $count = [int]$stats.episodeCount
        $fileCount = [int]$stats.episodeFileCount
        $complete = ($count -gt 0 -and $fileCount -ge $count)
        Write-SAVerbose -Text "Show completeness (series ${SeriesId}): $fileCount/$count downloaded -> $(if ($complete) { 'complete' } else { 'partial' })"
        return $complete
    } catch {
        Write-SAVerbose -Text "Show completeness check error for series ${SeriesId}: $($_.Exception.Message)"
        return $false
    }
}

function Invoke-SAArrImport {
    <#
    .SYNOPSIS
        Triggers a *arr application (Radarr/Sonarr) to scan and import media using ManualImport API.
    .DESCRIPTION
        Generic import function that handles both Radarr and Sonarr using ManualImport API flow:
        
        1. SCAN - Call ManualImport API to get files with metadata and rejections
        2. EXTRACT - Extract normalized metadata early (for email enrichment even on failure)
        3. FILTER - Identify importable files vs rejected files using pre-flight validation
        4. IMPORT - Execute ManualImport for filtered files only
        
        This approach provides significant benefits:
        - Pre-flight validation: Know rejection reasons before import attempt
        - Rich metadata: Title, year, ratings, poster URL from *arr (no OMDb needed)
        - Clear messaging: Distinguish between all rejected, partial rejection, and success
        - Email enrichment: ArrMetadata available for email notifications
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable (host, port, apiKey, importMode, etc.).
    .PARAMETER StagingPath
        Path to the staging folder containing the media.
    .PARAMETER StagingRoot
        Root staging folder for relative path calculation.
    .PARAMETER DownloadId
        Optional download client ID (torrent hash). Passed to ManualImport to associate the import with the download client history entry.
    .PARAMETER CachedQueueRecords
        Pre-fetched queue records from early pipeline lookup. When provided,
        passed to queue enrichment to avoid a duplicate API call.
    .OUTPUTS
        PSCustomObject with:
        - Success: Boolean indicating if import completed (or was intentionally skipped)
        - Message: Status message
        - Duration: Total time taken in seconds
        - ImportedFiles: Array of imported file paths
        - SkippedFiles: Array of rejected file paths
        - SkippedCount: Count of skipped files
        - ArrMetadata: Normalized metadata from scan (for email enrichment)
        - Skipped: $true if all files were intentionally skipped (not an error)
        - QualityRejected: $true if rejection was due to quality/upgrade
        - ErrorType: Categorized error type for hint generation
    .EXAMPLE
        $result = Invoke-SAArrImport -AppType 'Radarr' -Config $config.importers.radarr -StagingPath "C:\Staging\Movie\Film"
        if ($result.ArrMetadata) {
            # Use metadata for email enrichment
        }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$StagingPath,

        [Parameter()]
        [string]$StagingRoot,

        [Parameter()]
        [string]$DownloadId,

        [Parameter()]
        [array]$CachedQueueRecords,

        [Parameter()]
        [switch]$IsTbaRetry
    )

    $startTime = Get-Date

    # UTC cutoff for scoping import verification to this run. $startTime predates
    # the scan and the ManualImport command, so every import event from this run
    # is newer; stale events from earlier imports of the same hash are older. A
    # small skew buffer absorbs minor clock differences with the *arr host.
    $verifySince = $startTime.ToUniversalTime().AddSeconds(-60)

    # Get app-specific configuration
    $appConfig = $script:ArrConfig[$AppType]
    $label = $appConfig.Label
    
    # Build base URL (returns object with Url, DisplayUrl, and HostHeader)
    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    Write-SAVerbose -Text "$label server: $($urlInfo.DisplayUrl)"
    Write-SAVerbose -Text "Connecting to: $($urlInfo.Url)"
    
    # Helper to calculate duration
    $getDuration = { [int]((Get-Date) - $startTime).TotalSeconds }
    
    # Test API connection
    if (-not (Test-SAArrConnection -AppType $AppType -Config $Config)) {
        Write-SAOutcome -Level Error -Label $label -Text "Cannot connect to API" -Indent 1
        return [PSCustomObject]@{
            Success       = $false
            Message       = 'Connection failed'
            Duration      = (& $getDuration)
            ImportedFiles = @()
            SkippedFiles  = @()
            ArrMetadata   = $null
        }
    }
    
    # Handle remote path mapping
    $importPath = $StagingPath
    if (-not [string]::IsNullOrWhiteSpace($Config.remotePath)) {
        $importPath = Convert-SAToRemotePath -LocalPath $StagingPath -RemotePath $Config.remotePath -StagingRoot $StagingRoot
        if ($importPath -ne $StagingPath) {
            Write-SAVerbose -Text "Path translated: $StagingPath -> $importPath"
        }
    }
    
    # Keep backslashes for *arr apps on Windows - they reject forward slashes
    
    # ==========================================================================
    # STEP 1: SCAN - Get files with metadata and rejections
    # ==========================================================================
    Write-SAProgress -Label $label -Text "Scanning folder..." -Indent 1
    
    $scanResult = Invoke-SAArrManualImportScan -AppType $AppType -Config $Config -ScanPath $importPath
    
    if (-not $scanResult.Success) {
        Write-SAOutcome -Level Error -Label $label -Text "Scan failed: $($scanResult.ErrorMessage)" -Indent 1
        Add-SAEmailException -Message "${label}: Scan failed: $($scanResult.ErrorMessage)" -Type Error
        return [PSCustomObject]@{
            Success       = $false
            Message       = "Scan failed: $($scanResult.ErrorMessage)"
            Duration      = (& $getDuration)
            ImportedFiles = @()
            SkippedFiles  = @()
            ArrMetadata   = $null
        }
    }
    
    # Check for empty scan results
    if ($null -eq $scanResult.ScanResults -or $scanResult.ScanResults.Count -eq 0) {
        Write-SAOutcome -Level Warning -Label $label -Text "No files found in folder" -Indent 1
        Add-SAEmailException -Message "${label}: No files found in folder" -Type Warning
        return [PSCustomObject]@{
            Success       = $false
            Message       = 'No files found'
            Duration      = (& $getDuration)
            ImportedFiles = @()
            SkippedFiles  = @()
            ArrMetadata   = $null
        }
    }
    
    # ==========================================================================
    # STEP 2: ENRICH - Use queue data to fill missing series/movie info
    # ==========================================================================
    # Wrap in @() for PS5.1 single-element array safety
    $scanItems = @($scanResult.ScanResults)
    if ($scanItems.Count -eq 0) {
        Write-SAOutcome -Level Warning -Label $label -Text "Scan returned empty results" -Indent 1
        return [PSCustomObject]@{
            Success       = $false
            Message       = 'Empty scan results'
            Duration      = (& $getDuration)
            ImportedFiles = @()
            SkippedFiles  = @()
            ArrMetadata   = $null
        }
    }

    # When *arr grabs a torrent, it records which series/movie it belongs to.
    # If the scan couldn't match files (e.g., misspelled release name), we use
    # the queue to inject the correct identity before filtering.
    if (-not [string]::IsNullOrWhiteSpace($DownloadId)) {
        $enrichParams = @{
            AppType     = $AppType
            Config      = $Config
            ScanResults = $scanItems
            DownloadId  = $DownloadId
        }
        if ($null -ne $CachedQueueRecords -and @($CachedQueueRecords).Count -gt 0) {
            $enrichParams.CachedQueueRecords = $CachedQueueRecords
        }
        $scanItems = Invoke-SAArrQueueEnrichment @enrichParams
    }

    # ==========================================================================
    # STEP 3: EXTRACT - Get metadata early (available even on rejection/failure)
    # ==========================================================================
    $arrMetadata = ConvertTo-SAArrMetadata -ScanResult $scanItems[0] -AppType $AppType

    # TBA RETRY: Refresh series metadata before filtering
    # After 48h Sonarr accepts TBA titles anyway, but refreshing may pull in the real title
    if ($IsTbaRetry -and $AppType -eq 'Sonarr') {
        $retrySeriesId = $null
        if ($null -ne $scanItems[0].series -and $scanItems[0].series.id) {
            $retrySeriesId = $scanItems[0].series.id
        }

        if ($null -ne $retrySeriesId) {
            Write-SAProgress -Label $label -Text "TBA retry: refreshing series metadata..." -Indent 1
            $refreshResult = Invoke-SAArrSeriesRefresh -Config $Config -SeriesId $retrySeriesId

            if ($refreshResult.Success) {
                Write-SAOutcome -Level Success -Label $label -Text "Metadata refreshed, re-scanning..." -Indent 1

                $reScanResult = Invoke-SAArrManualImportScan -AppType $AppType -Config $Config -ScanPath $importPath
                if ($reScanResult.Success -and $null -ne $reScanResult.ScanResults -and $reScanResult.ScanResults.Count -gt 0) {
                    $scanItems = @($reScanResult.ScanResults)

                    if (-not [string]::IsNullOrWhiteSpace($DownloadId)) {
                        $enrichParams = @{
                            AppType     = $AppType
                            Config      = $Config
                            ScanResults = $scanItems
                            DownloadId  = $DownloadId
                        }
                        if ($null -ne $CachedQueueRecords -and @($CachedQueueRecords).Count -gt 0) {
                            $enrichParams.CachedQueueRecords = $CachedQueueRecords
                        }
                        $scanItems = Invoke-SAArrQueueEnrichment @enrichParams
                    }

                    $arrMetadata = ConvertTo-SAArrMetadata -ScanResult $scanItems[0] -AppType $AppType
                }
            } else {
                Write-SAVerbose -Text "TBA retry refresh failed: $($refreshResult.Message)"
            }
        }
    }

    # ==========================================================================
    # STEP 4: FILTER - Identify importable files vs rejected files
    # ==========================================================================
    $importableFiles = Get-SAImportableFiles -ScanResults $scanItems
    $rejectionSummary = Get-SARejectionSummary -ScanResults $scanItems
    
    Write-SAVerbose -Text "Filter results: $($importableFiles.Count) importable, $($rejectionSummary.RejectedCount) rejected"
    
    # Track skipped file paths for return object
    $skippedFilePaths = @()
    foreach ($file in $scanItems) {
        if ($null -ne $file.rejections -and $file.rejections.Count -gt 0) {
            $hasPermanent = $file.rejections | Where-Object { $_.type -eq 'permanent' }
            if ($null -ne $hasPermanent -and @($hasPermanent).Count -gt 0) {
                $skippedFilePaths += $file.path
            }
        }
    }
    
    # ==========================================================================
    # STEP 5: HANDLE REJECTIONS
    # ==========================================================================
    
    # Map rejection reasons to error types for hint compatibility
    $errorType = Get-SAErrorTypeFromRejection -PrimaryReason $rejectionSummary.PrimaryReason
    
    # All files rejected - check for TBA before returning
    if ($rejectionSummary.IsAllRejected) {

        # A TBA retry waits two days, so a better release of the same episodes
        # can be imported in the meantime. Sonarr then calls every staged file
        # "not an upgrade". That is the normal end of the retry: a rerun would be
        # rejected the same way, so it is reported without a warning or hint.
        if ($IsTbaRetry -and (Test-SATbaRetrySuperseded -RejectionSummary $rejectionSummary)) {
            $supersededText = 'Already in library at equal or better quality'
            Write-SAOutcome -Level Skip -Label $label -Text $supersededText -Duration (& $getDuration) -Indent 1

            return [PSCustomObject]@{
                Success         = $true
                Message         = $supersededText
                Duration        = (& $getDuration)
                ImportedFiles   = @()
                SkippedFiles    = $skippedFilePaths
                SkippedCount    = $rejectionSummary.RejectedCount
                ArrMetadata     = $arrMetadata
                Skipped         = $true
                QualityRejected = $true
                Superseded      = $true
                ErrorType       = $errorType
            }
        }

        $tbaResolved = $false

        # TBA rejection: attempt metadata refresh + re-scan (Sonarr only)
        if ($errorType -eq 'tba' -and $AppType -eq 'Sonarr') {
            $seriesId = $null
            if ($null -ne $scanItems[0].series -and $scanItems[0].series.id) {
                $seriesId = $scanItems[0].series.id
            }

            if ($null -ne $seriesId) {
                Write-SAProgress -Label $label -Text "Episode title is TBA, refreshing series metadata..." -Indent 1

                $refreshResult = Invoke-SAArrSeriesRefresh -Config $Config -SeriesId $seriesId

                if ($refreshResult.Success) {
                    Write-SAOutcome -Level Success -Label $label -Text "Metadata refreshed, re-scanning..." -Indent 1

                    # Re-scan
                    $reScanResult = Invoke-SAArrManualImportScan -AppType $AppType -Config $Config -ScanPath $importPath
                    if ($reScanResult.Success) {
                        $scanItems = @($reScanResult.ScanResults)

                        # Re-enrich
                        if (-not [string]::IsNullOrWhiteSpace($DownloadId)) {
                            $enrichParams = @{
                                AppType     = $AppType
                                Config      = $Config
                                ScanResults = $scanItems
                                DownloadId  = $DownloadId
                            }
                            if ($null -ne $CachedQueueRecords -and @($CachedQueueRecords).Count -gt 0) {
                                $enrichParams.CachedQueueRecords = $CachedQueueRecords
                            }
                            $scanItems = Invoke-SAArrQueueEnrichment @enrichParams
                        }

                        # Re-extract metadata
                        $arrMetadata = ConvertTo-SAArrMetadata -ScanResult $scanItems[0] -AppType $AppType

                        # Re-filter
                        $importableFiles = Get-SAImportableFiles -ScanResults $scanItems
                        $rejectionSummary = Get-SARejectionSummary -ScanResults $scanItems
                        $errorType = Get-SAErrorTypeFromRejection -PrimaryReason $rejectionSummary.PrimaryReason

                        Write-SAVerbose -Text "Re-scan results: $($importableFiles.Count) importable, $($rejectionSummary.RejectedCount) rejected"

                        # Update skipped file paths
                        $skippedFilePaths = @()
                        foreach ($file in $scanItems) {
                            if ($null -ne $file.rejections -and $file.rejections.Count -gt 0) {
                                $hasPermanent = $file.rejections | Where-Object { $_.type -eq 'permanent' }
                                if ($null -ne $hasPermanent -and @($hasPermanent).Count -gt 0) {
                                    $skippedFilePaths += $file.path
                                }
                            }
                        }

                        # If now importable, skip to Step 6 (import)
                        if (-not $rejectionSummary.IsAllRejected -and $importableFiles.Count -gt 0) {
                            if ($rejectionSummary.IsPartialRejected) {
                                Write-SAOutcome -Level Warning -Label $label -Text $rejectionSummary.Message -Indent 1
                                Add-SAEmailException -Message "${label}: $($rejectionSummary.Message)" -Type Warning
                            }
                            $tbaResolved = $true
                        }
                    }
                } else {
                    Write-SAVerbose -Text "RefreshSeries failed: $($refreshResult.Message)"
                }
            }
        }

        # Still all rejected after TBA refresh attempt (or non-TBA rejection)
        if (-not $tbaResolved) {
            Write-SAOutcome -Level Warning -Label $label -Text $rejectionSummary.Message -Duration (& $getDuration) -Indent 1
            Add-SAEmailException -Message "${label}: $($rejectionSummary.Message)" -Type Warning

            # Show hint for actionable rejections
            $hint = Get-SAImportHint -ErrorType $errorType -ImporterLabel $label
            if ($hint) {
                Write-SAProgress -Label "Hint" -Text $hint -Indent 2
            }

            $isQualityRejected = ($errorType -eq 'quality')

            return [PSCustomObject]@{
                Success          = $true  # Skip is not an error
                Message          = $rejectionSummary.Message
                Duration         = (& $getDuration)
                ImportedFiles    = @()
                SkippedFiles     = $skippedFilePaths
                SkippedCount     = $rejectionSummary.RejectedCount
                ArrMetadata      = $arrMetadata
                Skipped          = $true
                QualityRejected  = $isQualityRejected
                ErrorType        = $errorType
                # Sonarr's TBA window runs from the air date, so the retry is timed from it
                LatestAirDateUtc = Get-SALatestEpisodeAirDate -ScanResults $scanItems
            }
        }
    }
    
    # Partial rejection - log warning, continue with importable files
    if ($rejectionSummary.IsPartialRejected) {
        Write-SAOutcome -Level Warning -Label $label -Text $rejectionSummary.Message -Indent 1
        Add-SAEmailException -Message "${label}: $($rejectionSummary.Message)" -Type Warning
    }
    
    # ==========================================================================
    # STEP 6: IMPORT - Execute ManualImport for filtered files
    # ==========================================================================
    Write-SAProgress -Label $label -Text "Sending for import..." -Indent 1
    
    # Get import mode from config (default: move)
    $importMode = if ($Config.importMode) { $Config.importMode } else { 'move' }
    
    $importResult = Invoke-SAArrManualImportExecute -AppType $AppType -Config $Config -Files $importableFiles -ImportMode $importMode -DownloadId $DownloadId

    # ==========================================================================
    # STEP 7: BUILD RESULT
    # ==========================================================================

    if ($importResult.Success) {
        # Verify actual import count from history
        $successMsg = "Imported"
        $verification = $null
        $verifiedCount = $importableFiles.Count
        $shortfall = $null
        if (-not [string]::IsNullOrWhiteSpace($DownloadId)) {
            $verification = Get-SAImportVerification -AppType $AppType -Config $Config -DownloadId $DownloadId -ExpectedCount $importableFiles.Count -Since $verifySince
            if ($null -ne $verification) {
                $verifiedCount = $verification.ImportedCount
                if (-not $verification.IsComplete) {
                    $shortfall = Get-SAImportShortfall -ImportableFiles $importableFiles -AppType $AppType -Verification $verification
                    if ($shortfall.IsRepeat -and $verifiedCount -eq 0) {
                        $repeatMsg = "Already imported by an earlier run"
                        Write-SAOutcome -Level Success -Label $label -Text $repeatMsg -Duration $importResult.Duration -Indent 1
                        return [PSCustomObject]@{
                            Success         = $true
                            Message         = $repeatMsg
                            Duration        = $importResult.Duration
                            ImportedFiles   = @()
                            ImportedCount   = 0
                            SkippedFiles    = $skippedFilePaths
                            SkippedCount    = $rejectionSummary.RejectedCount
                            ArrMetadata     = $arrMetadata
                            Skipped         = $true
                            QualityRejected = $true
                            ErrorType       = $null
                        }
                    }
                    if (-not $shortfall.IsRepeat) {
                        Write-SAOutcome -Level Warning -Label $label -Text "Imported $verifiedCount of $($importableFiles.Count) files ($($shortfall.Reason))" -Duration $importResult.Duration -Indent 1
                    }
                }
            }
        }

        # Track imported file paths AFTER verification. When verification finds
        # fewer imports than attempted we cannot tell which specific files were
        # silently skipped, so leave the list empty to prevent JobProcessor from
        # emitting misleading per-file notes (e.g. "Imported 1 file" when zero
        # were verified). The count-based fallback path is then used instead.
        $importedFilePaths = @()
        $isRepeat = $null -ne $shortfall -and $shortfall.IsRepeat
        $isPartialVerification = $null -ne $verification -and -not $verification.IsComplete -and -not $isRepeat
        if (-not $isPartialVerification) {
            foreach ($file in $importableFiles) {
                $importedFilePaths += $file.path
            }
        }

        if (-not $isPartialVerification) {
            $successMsg = "Imported"
            if ($isRepeat) {
                $fileWord = Get-SAPluralForm -Count $verifiedCount -Singular 'file'
                $successMsg = "Imported $verifiedCount $fileWord, the rest by an earlier run"
            } elseif ($rejectionSummary.IsPartialRejected) {
                $fileWord = Get-SAPluralForm -Count $importableFiles.Count -Singular 'file'
                $successMsg = "Imported $($importableFiles.Count) $fileWord"
            }
            Write-SAOutcome -Level Success -Label $label -Text $successMsg -Duration $importResult.Duration -Indent 1
        }

        $silentlySkipped = if ($isPartialVerification) { $importableFiles.Count - $verifiedCount } else { 0 }

        # Imported episodes (Sonarr) for downstream collection sync (e.g. MDBList).
        # Precise even for season packs / partial imports via verification history.
        $importedEpisodes = if ($AppType -eq 'Sonarr') {
            Get-SAImportedEpisodeList -ImportableFiles $importableFiles -Verification $verification
        } else {
            @()
        }

        return [PSCustomObject]@{
            Success          = $true
            Status           = if ($isPartialVerification) { 'partial' } else { $null }
            Message          = if ($isPartialVerification) { "Imported $verifiedCount of $($importableFiles.Count) files" } else { $successMsg }
            Duration         = $importResult.Duration
            ImportedFiles    = $importedFilePaths
            ImportedCount    = $verifiedCount
            ImportedEpisodes = $importedEpisodes
            KodiTargets      = Get-SAKodiTargets -ImportableFiles $importableFiles -AppType $AppType -Verification $verification
            SkippedFiles     = $skippedFilePaths
            SkippedCount     = $rejectionSummary.RejectedCount
            AbortedFiles     = @()
            AbortedCount     = $silentlySkipped
            AbortReason      = if ($isPartialVerification) { $shortfall.Reason } else { '' }
            ArrMetadata      = $arrMetadata
            Skipped          = $false
            QualityRejected  = $false
            ErrorType        = $null
        }
    } else {
        # Import command failed - but check if import actually succeeded despite the error.
        # Both Radarr and Sonarr can throw NullReferenceException in the tracked download
        # post-import path even though the file was already imported successfully.
        if (-not [string]::IsNullOrWhiteSpace($DownloadId) -and $importResult.Message -match 'NullReferenceException') {
            $verification = Get-SAImportVerification -AppType $AppType -Config $Config -DownloadId $DownloadId -ExpectedCount $importableFiles.Count -Since $verifySince
            if ($null -ne $verification -and $verification.ImportedCount -gt 0) {
                $verifiedCount = $verification.ImportedCount
                Write-SAVerbose -Text "$label command failed with NullReferenceException but history shows $verifiedCount file(s) imported"

                # Only populate file paths when verification confirms ALL files imported.
                # On partial verification we cannot tell which specific files succeeded,
                # so leave the list empty (see note in success branch above).
                $importedFilePaths = @()
                if ($verifiedCount -ge $importableFiles.Count) {
                    foreach ($file in $importableFiles) {
                        $importedFilePaths += $file.path
                    }
                }

                if ($verifiedCount -ge $importableFiles.Count) {
                    $successMsg = "Imported"
                    if ($rejectionSummary.IsPartialRejected) {
                        $fileWord = Get-SAPluralForm -Count $importableFiles.Count -Singular 'file'
                        $successMsg = "Imported $($importableFiles.Count) $fileWord"
                    }
                    Write-SAOutcome -Level Success -Label $label -Text $successMsg -Duration $importResult.Duration -Indent 1
                } else {
                    $shortfall = Get-SAImportShortfall -ImportableFiles $importableFiles -AppType $AppType -Verification $verification
                    Write-SAOutcome -Level Warning -Label $label -Text "Imported $verifiedCount of $($importableFiles.Count) files ($($shortfall.Reason))" -Duration $importResult.Duration -Indent 1
                }

                $isPartialNre = $verifiedCount -lt $importableFiles.Count
                $silentlySkippedNre = $importableFiles.Count - $verifiedCount

                $importedEpisodesNre = if ($AppType -eq 'Sonarr') {
                    Get-SAImportedEpisodeList -ImportableFiles $importableFiles -Verification $verification
                } else {
                    @()
                }

                return [PSCustomObject]@{
                    Success          = $true
                    Status           = if ($isPartialNre) { 'partial' } else { $null }
                    Message          = "Imported ($verifiedCount verified via history)"
                    Duration         = $importResult.Duration
                    ImportedFiles    = $importedFilePaths
                    ImportedCount    = $verifiedCount
                    ImportedEpisodes = $importedEpisodesNre
                    KodiTargets      = Get-SAKodiTargets -ImportableFiles $importableFiles -AppType $AppType -Verification $verification
                    SkippedFiles     = $skippedFilePaths
                    SkippedCount     = $rejectionSummary.RejectedCount
                    AbortedFiles     = @()
                    AbortedCount     = if ($isPartialNre) { $silentlySkippedNre } else { 0 }
                    AbortReason      = if ($isPartialNre) { $shortfall.Reason } else { '' }
                    ArrMetadata      = $arrMetadata
                    Skipped          = $false
                    QualityRejected  = $false
                    ErrorType        = $null
                }
            }
        }

        # Import genuinely failed
        Write-SAOutcome -Level Error -Label $label -Text $importResult.Message -Duration $importResult.Duration -Indent 1

        # Show hint if we can identify the error type
        $hint = Get-SAImportHint -ErrorType 'unknown' -ImporterLabel $label
        if ($hint) {
            Write-SAProgress -Label "Hint" -Text $hint -Indent 2
        }

        Add-SAEmailException -Message "${label}: $($importResult.Message)" -Type Error

        return [PSCustomObject]@{
            Success         = $false
            Message         = $importResult.Message
            Duration        = $importResult.Duration
            ImportedFiles   = @()
            KodiTargets     = Get-SAKodiTargets -ImportableFiles $importableFiles -AppType $AppType
            SkippedFiles    = $skippedFilePaths
            SkippedCount    = $rejectionSummary.RejectedCount
            ArrMetadata     = $arrMetadata
            Skipped         = $false
            QualityRejected = $false
            ErrorType       = 'unknown'
        }
    }
}

function Test-SATbaRetrySuperseded {
    <#
    .SYNOPSIS
        Tests whether every staged file was rejected only as "not an upgrade".
    .DESCRIPTION
        Pure function - no I/O. On a TBA retry this means the library already holds
        these episodes at equal or better quality, so the retry has nothing left to do.
    .PARAMETER RejectionSummary
        Result of Get-SARejectionSummary.
    .OUTPUTS
        Boolean.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [object]$RejectionSummary
    )

    if (-not $RejectionSummary.IsAllRejected -or $RejectionSummary.RejectedCount -lt 1) {
        return $false
    }
    $reasons = @($RejectionSummary.Reasons.Keys)
    return ($reasons.Count -eq 1 -and $reasons[0] -eq 'Quality exists')
}

function Get-SAErrorTypeFromRejection {
    <#
    .SYNOPSIS
        Maps rejection reasons to error types for hint compatibility.
    .DESCRIPTION
        Converts simplified rejection reasons from Get-SARejectionSummary to error types
        that work with the existing Get-SAImportHint function.
    .PARAMETER PrimaryReason
        Primary rejection reason from Get-SARejectionSummary.
    .OUTPUTS
        Error type string compatible with Get-SAImportHint.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [string]$PrimaryReason
    )
    
    if ([string]::IsNullOrWhiteSpace($PrimaryReason)) {
        return 'unknown'
    }
    
    # Map simplified reasons to error types
    switch -Regex ($PrimaryReason.ToLowerInvariant()) {
        'quality exists'    { return 'quality' }
        'sample'            { return 'sample' }
        'cannot parse'      { return 'parse' }
        'unknown movie|unknown series' { return 'not-in-library' }
        'already imported'  { return 'already-exists' }
        'file locked'       { return 'permission' }
        'path not found'    { return 'path-not-found' }
        'episode title tba|missing absolute'  { return 'tba' }
        'not enough disk'   { return 'disk-space' }
        'scene mapping'     { return 'scene-mapping' }
        'no audio'          { return 'corrupt-file' }
        'full season'       { return 'full-season' }
        'partial season'    { return 'partial-season' }
        'unexpected episode|more episodes' { return 'episode-mismatch' }
        default             { return 'unknown' }
    }
}

function Test-SAArrConnection {
    <#
    .SYNOPSIS
        Tests connection to a *arr application API (Radarr/Sonarr).
    .DESCRIPTION
        Generic connection test that works with both Radarr and Sonarr
        using their shared API structure.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable.
    .OUTPUTS
        Boolean indicating connection success.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,
        
        [Parameter(Mandatory = $true)]
        [hashtable]$Config
    )
    
    $appConfig = $script:ArrConfig[$AppType]
    $label = $appConfig.Label
    
    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $uri = "$($urlInfo.Url)$($appConfig.StatusEndpoint)"
    
    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    
    # Add Host header for reverse proxy compatibility
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }
    
    Write-SAVerbose -Text "Testing $label connection..."
    
    # Use shorter timeout for connection test
    $timeout = $script:SAConstants.ConnectionTestTimeoutSeconds
    $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -MaxRetries 1 -TimeoutSeconds $timeout
    
    if ($result.Success) {
        Write-SAVerbose -Text "$label connection OK"
    } else {
        Write-SAVerbose -Text "$label connection failed: $($result.ErrorMessage)"
    }
    
    return $result.Success
}

function Get-SAArrRecentErrors {
    <#
    .SYNOPSIS
        Fetches recent error logs from a *arr application that match a staging path.
    .DESCRIPTION
        Queries the *arr log API for recent errors and filters for messages
        containing the staging path. Used to get detailed failure reasons.
        Works with both Radarr and Sonarr.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable.
    .PARAMETER StagingPath
        Path to filter log messages by.
    .PARAMETER MaxMinutesAgo
        Only look at logs from the last N minutes (default: 5).
    .OUTPUTS
        Array of error message strings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,
        
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [string]$StagingPath,
        
        [Parameter()]
        [int]$MaxMinutesAgo = 5
    )
    
    $appConfig = $script:ArrConfig[$AppType]
    $label = $appConfig.Label
    
    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $uri = "$($urlInfo.Url)$($appConfig.LogEndpoint)?pageSize=50&sortKey=time&sortDirection=descending"
    
    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }
    
    $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSeconds 10 -MaxRetries 1
    
    if (-not $result.Success) {
        Write-SAVerbose -Text "Failed to fetch $label logs: $($result.ErrorMessage)"
        return @()
    }
    
    $errors = @()
    # Use UTC for comparison since *arr apps return UTC timestamps
    $cutoffTime = (Get-Date).ToUniversalTime().AddMinutes(-$MaxMinutesAgo)
    
    # Use simple wildcard pattern for -like matching
    $pathPattern = "*$StagingPath*"
    
    foreach ($record in $result.Data.records) {
        # Check if log is recent enough
        # Parse using invariant culture (*arr apps return ISO 8601 format)
        try {
            $logTime = [datetime]::Parse($record.time, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
        } catch {
            Write-SAVerbose -Text "Failed to parse log time: $($record.time)"
            continue
        }
        if ($logTime -lt $cutoffTime) {
            continue
        }
        
        # Check if it's an error/warn level
        if ($record.level -notin @('error', 'warn', 'Error', 'Warn')) {
            continue
        }
        
        # Check if message contains our staging path (case-insensitive)
        if ($record.message -like $pathPattern) {
            $errors += $record.message
        }
    }
    
    # Return unique errors only
    return $errors | Select-Object -Unique
}

#endregion

#region ManualImport API Functions

function Invoke-SAArrManualImportScan {
    <#
    .SYNOPSIS
        Scans a folder using the *arr ManualImport API and returns importable files with metadata.
    .DESCRIPTION
        Uses GET /api/v3/manualimport to scan a folder and retrieve detailed information about
        files that can be imported, including:
        - Movie/Series metadata (title, year, IMDb ID, poster URL, ratings)
        - Quality information
        - Rejection reasons (permanent vs temporary)
        
        This enables pre-flight validation before import and rich metadata for email notifications
        without requiring a separate OMDb API call.
        
        Works with both Radarr and Sonarr using their shared API structure.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable (host, port, apiKey, etc.).
    .PARAMETER ScanPath
        Path to scan for importable files. Should be the remote/translated path if path mapping is used.
    .PARAMETER FilterExistingFiles
        Whether to filter out files that already exist in the library (default: true).
    .OUTPUTS
        PSCustomObject with:
        - Success: Boolean indicating if the scan completed
        - ScanResults: Array of file objects with movie/series metadata and rejections
        - ErrorMessage: Error message if scan failed
    .EXAMPLE
        $scan = Invoke-SAArrManualImportScan -AppType 'Radarr' -Config $config -ScanPath "\\server\downloads\Movie"
        if ($scan.Success) {
            $importable = $scan.ScanResults | Where-Object { $_.rejections.Count -eq 0 }
        }
    .NOTES
        Phase 1 of ManualImport Migration - adds API functions without changing existing flow.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,
        
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [string]$ScanPath,
        
        [Parameter()]
        [bool]$FilterExistingFiles = $true
    )

    $appConfig = $script:ArrConfig[$AppType]
    $label = $appConfig.Label

    # Build base URL
    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $baseUrl = $urlInfo.Url

    # URL-encode the path for query string
    $encodedPath = [System.Uri]::EscapeDataString($ScanPath)
    $filterParam = if ($FilterExistingFiles) { 'true' } else { 'false' }
    $uri = "$baseUrl/api/v3/manualimport?folder=$encodedPath&filterExistingFiles=$filterParam"
    
    Write-SAVerbose -Text "$label ManualImport scan: $ScanPath"
    Write-SAVerbose -Text "Request: GET $uri"
    
    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    
    # Add Host header for reverse proxy compatibility
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }
    
    # Use longer timeout for scan - folder scanning can take time for large directories
    $timeout = if ($Config.scanTimeoutSeconds) { $Config.scanTimeoutSeconds } else { 60 }
    
    $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSeconds $timeout
    
    if (-not $result.Success) {
        Write-SAVerbose -Text "$label ManualImport scan failed: $($result.ErrorMessage)"
        return [PSCustomObject]@{
            Success      = $false
            ScanResults  = @()
            ErrorMessage = $result.ErrorMessage
        }
    }
    
    # The API returns an array of file objects
    $scanResults = @()
    if ($null -ne $result.Data) {
        # Ensure we always have an array
        if ($result.Data -is [array]) {
            $scanResults = $result.Data
        } else {
            $scanResults = @($result.Data)
        }
    }
    
    # Verbose logging of scan results
    $totalFiles = $scanResults.Count
    $importableCount = ($scanResults | Where-Object { $null -eq $_.rejections -or $_.rejections.Count -eq 0 }).Count
    $rejectedCount = $totalFiles - $importableCount
    
    Write-SAVerbose -Text "$label ManualImport scan complete: $totalFiles files found"
    Write-SAVerbose -Text "  Importable: $importableCount, Rejected: $rejectedCount"
    
    # Log rejection details at verbose level
    foreach ($file in $scanResults) {
        if ($null -ne $file.rejections -and $file.rejections.Count -gt 0) {
            $fileName = Split-Path -Path $file.path -Leaf
            foreach ($rejection in $file.rejections) {
                $rejectionType = if ($rejection.type) { $rejection.type } else { 'unknown' }
                Write-SAVerbose -Text "  Rejection [$rejectionType]: $fileName - $($rejection.reason)"
            }
        }
    }
    
    # Log metadata availability for first file (helps debug)
    if ($scanResults.Count -gt 0) {
        $firstFile = $scanResults[0]
        $mediaObject = if ($AppType -eq 'Radarr') { $firstFile.movie } else { $firstFile.series }
        if ($null -ne $mediaObject) {
            $metaTitle = "$($mediaObject.title) ($($mediaObject.year))"
            $metaImdb = if ($mediaObject.imdbId) { " [$($mediaObject.imdbId)]" } else { '' }
            Write-SAVerbose -Text "  Metadata: $metaTitle$metaImdb"
        } else {
            Write-SAVerbose -Text "  No metadata attached to scan results"
        }
    }
    
    return [PSCustomObject]@{
        Success      = $true
        ScanResults  = $scanResults
        ErrorMessage = $null
    }
}

function Invoke-SAArrManualImportExecute {
    <#
    .SYNOPSIS
        Executes a ManualImport command for specific files in a *arr application.
    .DESCRIPTION
        Uses POST /api/v3/command with the ManualImport command to import specific files
        that were identified by a prior scan. This is the second step of the two-step
        ManualImport flow (Scan → Filter → Import).
        
        ManualImport provides fine-grained control over which files to import, unlike
        automatic scan commands. This enables pre-flight rejection detection and
        partial import handling.
        
        Works with both Radarr and Sonarr using their shared API structure.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable (host, port, apiKey, etc.).
    .PARAMETER Files
        Array of file objects from Invoke-SAArrManualImportScan. Each file must have:
        - path: Full path to the file
        - movieId (Radarr) or seriesId (Sonarr): ID of the matched media
        - quality: Quality object from scan
        - languages: Languages array from scan (Sonarr)
        - episodes: Episodes array (Sonarr only)
    .PARAMETER ImportMode
        How to handle the source files after import: 'move' or 'copy' (default: 'move').
    .PARAMETER DownloadId
        Optional download client ID (torrent hash) for tracked download association.
        Both Radarr and Sonarr expect this per-file on ManualImportFile.
    .OUTPUTS
        PSCustomObject with:
        - Success: Boolean indicating if the import completed successfully
        - Message: Status message
        - Duration: Time taken in seconds
        - CommandId: The command ID for reference
    .EXAMPLE
        $scan = Invoke-SAArrManualImportScan -AppType 'Radarr' -Config $config -ScanPath $path
        $importable = $scan.ScanResults | Where-Object { $_.rejections.Count -eq 0 }
        if ($importable.Count -gt 0) {
            $result = Invoke-SAArrManualImportExecute -AppType 'Radarr' -Config $config -Files $importable
        }
    .NOTES
        Phase 1 of ManualImport Migration - adds API functions without changing existing flow.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,
        
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [array]$Files,
        
        [Parameter()]
        [ValidateSet('move', 'copy')]
        [string]$ImportMode = 'move',

        [Parameter()]
        [string]$DownloadId
    )

    $appConfig = $script:ArrConfig[$AppType]
    $label = $appConfig.Label

    if ($Files.Count -eq 0) {
        Write-SAVerbose -Text "$label ManualImport: No files to import"
        return [PSCustomObject]@{
            Success   = $false
            Message   = 'No files to import'
            Duration  = 0
            CommandId = $null
        }
    }
    
    Write-SAVerbose -Text "$label ManualImport: Preparing $($Files.Count) files for import (mode: $ImportMode)"
    
    # Build the files array for the API request
    # Structure differs slightly between Radarr and Sonarr
    $importFiles = @()
    
    foreach ($file in $Files) {
        $importFile = @{
            path    = $file.path
            quality = $file.quality
        }
        
        if ($AppType -eq 'Radarr') {
            # Radarr uses movieId
            if ($null -ne $file.movie -and $file.movie.id) {
                $importFile.movieId = $file.movie.id
            } elseif ($file.movieId) {
                $importFile.movieId = $file.movieId
            }
            
            # Languages (if present)
            if ($null -ne $file.languages) {
                $importFile.languages = $file.languages
            }
        } else {
            # Sonarr uses seriesId and episodes
            if ($null -ne $file.series -and $file.series.id) {
                $importFile.seriesId = $file.series.id
            } elseif ($file.seriesId) {
                $importFile.seriesId = $file.seriesId
            }
            
            # Episode IDs are required for Sonarr (API expects episodeIds, not episodes)
            if ($null -ne $file.episodes -and @($file.episodes).Count -gt 0) {
                $importFile.episodeIds = @($file.episodes | ForEach-Object { $_.id })
            }

            # Languages (if present)
            if ($null -ne $file.languages) {
                $importFile.languages = $file.languages
            }

            # Season/Episode info (if present)
            if ($null -ne $file.seasonNumber) {
                $importFile.seasonNumber = $file.seasonNumber
            }

            # Skip files without required Sonarr fields
            if (-not $importFile.seriesId -or -not $importFile.episodeIds) {
                $fileName = Split-Path -Path $file.path -Leaf
                Write-SAVerbose -Text "  Skipping $fileName (missing seriesId or episodeIds)"
                continue
            }
        }

        # Folder name for better matching (optional but helpful)
        if ($null -ne $file.folderName) {
            $importFile.folderName = $file.folderName
        }

        # Release group for correct CF scoring and rename (from scan result)
        if (-not [string]::IsNullOrWhiteSpace($file.releaseGroup)) {
            $importFile.releaseGroup = $file.releaseGroup
        }

        # Indexer flags (freeleech, etc.) for CF matching
        if ($null -ne $file.indexerFlags) {
            $importFile.indexerFlags = $file.indexerFlags
        }

        # Release type (single episode, season pack, etc.)
        if ($null -ne $file.releaseType) {
            $importFile.releaseType = $file.releaseType
        }

        # Download ID for tracked download path (enables proper queue clearing
        # and correct downloadId on history records for post-import verification).
        # Both Radarr and Sonarr: ManualImportFile has a DownloadId property.
        if (-not [string]::IsNullOrWhiteSpace($DownloadId)) {
            $importFile.downloadId = $DownloadId
        }

        $importFiles += $importFile

        $fileName = Split-Path -Path $file.path -Leaf
        Write-SAVerbose -Text "  File: $fileName"
    }

    # Build command body
    $commandBody = @{
        name       = 'ManualImport'
        files      = $importFiles
        importMode = $ImportMode
    }

    Write-SAVerbose -Text "$label ManualImport: Sending command..."
    
    # Send command using existing helper
    $commandResult = Invoke-SAImporterCommand -Config $Config -Body $commandBody
    
    if (-not $commandResult.Success) {
        Write-SAVerbose -Text "$label ManualImport command failed: $($commandResult.Message)"
        return [PSCustomObject]@{
            Success   = $false
            Message   = $commandResult.Message
            Duration  = 0
            CommandId = $null
        }
    }
    
    Write-SAVerbose -Text "$label ManualImport command ID: $($commandResult.CommandId)"
    
    # Poll for completion using existing helper
    $timeout = if ($Config.timeoutMinutes) { $Config.timeoutMinutes } else { $script:SAConstants.DefaultImportTimeoutMinutes }
    $pollResult = Wait-SAImporterCommand -Config $Config -CommandId $commandResult.CommandId -TimeoutMinutes $timeout
    
    return [PSCustomObject]@{
        Success   = $pollResult.Success
        Message   = $pollResult.Message
        Duration  = $pollResult.Duration
        CommandId = $commandResult.CommandId
        Status    = $pollResult.Status
        Result    = $pollResult.Result
    }
}

#endregion

#region Series Metadata Refresh

function Invoke-SAArrSeriesRefresh {
    <#
    .SYNOPSIS
        Refreshes series metadata in Sonarr to resolve TBA episode titles.
    .DESCRIPTION
        Sends a RefreshSeries command to Sonarr and waits for completion.
        Used when ManualImport scan rejects files due to TBA episode titles.
        Sonarr will re-fetch episode metadata from TVDB/TMDB.
    .PARAMETER Config
        Sonarr configuration hashtable (host, port, apiKey, etc.).
    .PARAMETER SeriesId
        The Sonarr series ID to refresh.
    .OUTPUTS
        PSCustomObject with Success (bool) and Message (string).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [int]$SeriesId
    )

    $commandBody = @{
        name     = 'RefreshSeries'
        seriesId = $SeriesId
    }

    Write-SAVerbose -Text "Sending RefreshSeries command (seriesId: $SeriesId)"

    $commandResult = Invoke-SAImporterCommand -Config $Config -Body $commandBody

    if (-not $commandResult.Success) {
        Write-SAVerbose -Text "RefreshSeries command failed: $($commandResult.Message)"
        return [PSCustomObject]@{
            Success = $false
            Message = $commandResult.Message
        }
    }

    Write-SAVerbose -Text "RefreshSeries command ID: $($commandResult.CommandId)"

    $timeout = $script:SAConstants.TbaRefreshTimeoutMinutes
    $pollResult = Wait-SAImporterCommand -Config $Config -CommandId $commandResult.CommandId -TimeoutMinutes $timeout

    return [PSCustomObject]@{
        Success = $pollResult.Success
        Message = $pollResult.Message
    }
}

#endregion

#region Radarr Backward-Compatibility Wrappers

function Invoke-SARadarrImport {
    <#
    .SYNOPSIS
        Triggers Radarr to scan and import a downloaded movie using ManualImport API.
    .DESCRIPTION
        Convenience wrapper around Invoke-SAArrImport for Radarr.
        Uses ManualImport API for pre-flight validation and rich metadata extraction.
        
        The ManualImport flow provides:
        - Pre-flight rejection detection (quality exists, sample files, parse errors)
        - Rich metadata for email enrichment (title, year, ratings, poster URL)
        - Clear skip vs error distinction
    .PARAMETER Config
        Radarr configuration hashtable (host, port, apiKey, importMode, etc.).
    .PARAMETER StagingPath
        Path to the staging folder containing the movie.
    .PARAMETER StagingRoot
        Root staging folder for relative path calculation.
    .PARAMETER DownloadId
        Optional download client ID (torrent hash) for download history association.
    .PARAMETER CachedQueueRecords
        Pre-fetched queue records from early pipeline lookup.
    .OUTPUTS
        PSCustomObject with:
        - Success: Boolean (skips are considered success)
        - Message: Status message
        - Duration: Time taken in seconds
        - ImportedFiles: Array of imported file paths
        - SkippedFiles: Array of rejected file paths
        - SkippedCount: Count of skipped files
        - ArrMetadata: Normalized metadata for email enrichment
        - Skipped: $true if all files were skipped
        - QualityRejected: $true if rejection was due to quality
        - ErrorType: Categorized error type
    .EXAMPLE
        $result = Invoke-SARadarrImport -Config $config.importers.radarr -StagingPath "C:\Staging\Movie\Film" -StagingRoot "C:\Staging"
        if ($result.ArrMetadata) {
            # Use $result.ArrMetadata.Title, .Year, .ImdbRating for email
        }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$StagingPath,

        [Parameter()]
        [string]$StagingRoot,

        [Parameter()]
        [string]$DownloadId,

        [Parameter()]
        [array]$CachedQueueRecords
    )

    return Invoke-SAArrImport -AppType 'Radarr' -Config $Config -StagingPath $StagingPath `
        -StagingRoot $StagingRoot -DownloadId $DownloadId -CachedQueueRecords $CachedQueueRecords
}

function Test-SARadarrConnection {
    <#
    .SYNOPSIS
        Tests connection to Radarr API.
    .DESCRIPTION
        Convenience wrapper around Test-SAArrConnection for Radarr.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config
    )
    
    return Test-SAArrConnection -AppType 'Radarr' -Config $Config
}

function Get-SARadarrRecentErrors {
    <#
    .SYNOPSIS
        Fetches recent error logs from Radarr that match a staging path.
    .DESCRIPTION
        Convenience wrapper around Get-SAArrRecentErrors for Radarr.
    .PARAMETER Config
        Radarr configuration hashtable.
    .PARAMETER StagingPath
        Path to filter log messages by.
    .PARAMETER MaxMinutesAgo
        Only look at logs from the last N minutes (default: 5).
    .OUTPUTS
        Array of error message strings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [string]$StagingPath,
        
        [Parameter()]
        [int]$MaxMinutesAgo = 5
    )
    
    return Get-SAArrRecentErrors -AppType 'Radarr' -Config $Config -StagingPath $StagingPath -MaxMinutesAgo $MaxMinutesAgo
}

function Invoke-SARadarrManualImportScan {
    <#
    .SYNOPSIS
        Scans a folder using Radarr's ManualImport API.
    .DESCRIPTION
        Convenience wrapper around Invoke-SAArrManualImportScan for Radarr.
        Returns detailed file information including movie metadata, quality, and rejections.
    .PARAMETER Config
        Radarr configuration hashtable.
    .PARAMETER ScanPath
        Path to scan for importable files.
    .PARAMETER FilterExistingFiles
        Whether to filter out files that already exist in the library (default: true).
    .OUTPUTS
        PSCustomObject with Success, ScanResults array, and ErrorMessage.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$ScanPath,

        [Parameter()]
        [bool]$FilterExistingFiles = $true
    )

    return Invoke-SAArrManualImportScan -AppType 'Radarr' -Config $Config -ScanPath $ScanPath -FilterExistingFiles $FilterExistingFiles
}

function Invoke-SARadarrManualImportExecute {
    <#
    .SYNOPSIS
        Executes a ManualImport command in Radarr for specific files.
    .DESCRIPTION
        Convenience wrapper around Invoke-SAArrManualImportExecute for Radarr.
        Imports files identified by a prior scan.
    .PARAMETER Config
        Radarr configuration hashtable.
    .PARAMETER Files
        Array of file objects from Invoke-SARadarrManualImportScan.
    .PARAMETER ImportMode
        How to handle source files: 'move' or 'copy' (default: 'move').
    .PARAMETER DownloadId
        Optional download client ID (torrent hash) for tracked download association.
    .OUTPUTS
        PSCustomObject with Success, Message, Duration, and CommandId.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [array]$Files,

        [Parameter()]
        [ValidateSet('move', 'copy')]
        [string]$ImportMode = 'move',

        [Parameter()]
        [string]$DownloadId
    )

    return Invoke-SAArrManualImportExecute -AppType 'Radarr' -Config $Config -Files $Files -ImportMode $ImportMode -DownloadId $DownloadId
}

#endregion

#region Sonarr Backward-Compatibility Wrappers

function Invoke-SASonarrImport {
    <#
    .SYNOPSIS
        Triggers Sonarr to scan and import downloaded TV episodes using ManualImport API.
    .DESCRIPTION
        Convenience wrapper around Invoke-SAArrImport for Sonarr.
        Uses ManualImport API for pre-flight validation and rich metadata extraction.
        
        The ManualImport flow provides:
        - Pre-flight rejection detection (quality exists, sample files, parse errors)
        - Rich metadata for email enrichment (series title, year, ratings, poster URL)
        - Clear skip vs error distinction
        - Support for partial imports (some episodes rejected, others imported)
    .PARAMETER Config
        Sonarr configuration hashtable (host, port, apiKey, importMode, etc.).
    .PARAMETER StagingPath
        Path to the staging folder containing the episode(s).
    .PARAMETER StagingRoot
        Root staging folder for relative path calculation.
    .PARAMETER DownloadId
        Optional download client ID (torrent hash) for download history association.
    .PARAMETER CachedQueueRecords
        Pre-fetched queue records from early pipeline lookup.
    .OUTPUTS
        PSCustomObject with:
        - Success: Boolean (skips are considered success)
        - Message: Status message
        - Duration: Time taken in seconds
        - ImportedFiles: Array of imported file paths
        - SkippedFiles: Array of rejected file paths
        - SkippedCount: Count of skipped files
        - ArrMetadata: Normalized metadata for email enrichment
        - Skipped: $true if all files were skipped
        - QualityRejected: $true if rejection was due to quality
        - ErrorType: Categorized error type
    .EXAMPLE
        $result = Invoke-SASonarrImport -Config $config.importers.sonarr -StagingPath "C:\Staging\TV\Show" -StagingRoot "C:\Staging"
        if ($result.ArrMetadata) {
            # Use $result.ArrMetadata.Title, .Year, .ImdbRating for email
        }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$StagingPath,

        [Parameter()]
        [string]$StagingRoot,

        [Parameter()]
        [string]$DownloadId,

        [Parameter()]
        [array]$CachedQueueRecords,

        [Parameter()]
        [switch]$IsTbaRetry
    )

    return Invoke-SAArrImport -AppType 'Sonarr' -Config $Config -StagingPath $StagingPath `
        -StagingRoot $StagingRoot -DownloadId $DownloadId -CachedQueueRecords $CachedQueueRecords `
        -IsTbaRetry:$IsTbaRetry
}

function Test-SASonarrConnection {
    <#
    .SYNOPSIS
        Tests connection to Sonarr API.
    .DESCRIPTION
        Convenience wrapper around Test-SAArrConnection for Sonarr.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config
    )
    
    return Test-SAArrConnection -AppType 'Sonarr' -Config $Config
}

function Get-SASonarrRecentErrors {
    <#
    .SYNOPSIS
        Fetches recent error logs from Sonarr that match a staging path.
    .DESCRIPTION
        Convenience wrapper around Get-SAArrRecentErrors for Sonarr.
    .PARAMETER Config
        Sonarr configuration hashtable.
    .PARAMETER StagingPath
        Path to filter log messages by.
    .PARAMETER MaxMinutesAgo
        Only look at logs from the last N minutes (default: 5).
    .OUTPUTS
        Array of error message strings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [string]$StagingPath,
        
        [Parameter()]
        [int]$MaxMinutesAgo = 5
    )
    
    return Get-SAArrRecentErrors -AppType 'Sonarr' -Config $Config -StagingPath $StagingPath -MaxMinutesAgo $MaxMinutesAgo
}

function Invoke-SASonarrManualImportScan {
    <#
    .SYNOPSIS
        Scans a folder using Sonarr's ManualImport API.
    .DESCRIPTION
        Convenience wrapper around Invoke-SAArrManualImportScan for Sonarr.
        Returns detailed file information including series/episode metadata, quality, and rejections.
    .PARAMETER Config
        Sonarr configuration hashtable.
    .PARAMETER ScanPath
        Path to scan for importable files.
    .PARAMETER FilterExistingFiles
        Whether to filter out files that already exist in the library (default: true).
    .OUTPUTS
        PSCustomObject with Success, ScanResults array, and ErrorMessage.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$ScanPath,

        [Parameter()]
        [bool]$FilterExistingFiles = $true
    )

    return Invoke-SAArrManualImportScan -AppType 'Sonarr' -Config $Config -ScanPath $ScanPath -FilterExistingFiles $FilterExistingFiles
}

function Invoke-SASonarrManualImportExecute {
    <#
    .SYNOPSIS
        Executes a ManualImport command in Sonarr for specific files.
    .DESCRIPTION
        Convenience wrapper around Invoke-SAArrManualImportExecute for Sonarr.
        Imports files identified by a prior scan.
    .PARAMETER Config
        Sonarr configuration hashtable.
    .PARAMETER Files
        Array of file objects from Invoke-SASonarrManualImportScan.
    .PARAMETER ImportMode
        How to handle source files: 'move' or 'copy' (default: 'move').
    .PARAMETER DownloadId
        Optional download client ID (torrent hash) for tracked download association.
    .OUTPUTS
        PSCustomObject with Success, Message, Duration, and CommandId.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [array]$Files,

        [Parameter()]
        [ValidateSet('move', 'copy')]
        [string]$ImportMode = 'move',

        [Parameter()]
        [string]$DownloadId
    )

    return Invoke-SAArrManualImportExecute -AppType 'Sonarr' -Config $Config -Files $Files -ImportMode $ImportMode -DownloadId $DownloadId
}

#endregion

#region Internal Helper Functions

function Invoke-SAImporterCommand {
    <#
    .SYNOPSIS
        Sends a command to Radarr/Sonarr API.
    .DESCRIPTION
        Posts to /api/v3/command endpoint and returns command ID.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [hashtable]$Body
    )
    
    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $uri = "$($urlInfo.Url)/api/v3/command"
    
    $headers = @{
        'X-Api-Key'    = $Config.apiKey
        'Content-Type' = 'application/json'
        'Accept'       = 'application/json'
    }
    
    # Add Host header for reverse proxy compatibility
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }
    
    $result = Invoke-SAWebRequest -Uri $uri -Method POST -Headers $headers -Body $Body
    
    if ($result.Success -and $result.Data.id) {
        return [PSCustomObject]@{
            Success   = $true
            CommandId = $result.Data.id
            Status    = $result.Data.status
            Message   = $null
        }
    }
    
    return [PSCustomObject]@{
        Success   = $false
        CommandId = $null
        Status    = $null
        Message   = $result.ErrorMessage
    }
}

function Wait-SAImporterCommand {
    <#
    .SYNOPSIS
        Polls for command completion in Radarr/Sonarr.
    .DESCRIPTION
        Polls /api/v3/command/{id} until status is 'completed' or 'failed'.
        Uses Write-SAPollingStatus for consistent heartbeat pattern:
        - Shows immediately on state change
        - Shows heartbeat every ~15 seconds if state unchanged
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Config,
        
        [Parameter(Mandatory = $true)]
        [int]$CommandId,
        
        [Parameter()]
        [int]$TimeoutMinutes = 10,
        
        [Parameter()]
        [int]$PollIntervalSeconds = 5
    )
    
    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $uri = "$($urlInfo.Url)/api/v3/command/$CommandId"
    
    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    
    # Add Host header for reverse proxy compatibility
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }
    
    $startTime = Get-Date
    $timeoutTime = $startTime.AddMinutes($TimeoutMinutes)
    
    while ((Get-Date) -lt $timeoutTime) {
        Start-Sleep -Seconds $PollIntervalSeconds
        
        $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers
        
        if (-not $result.Success) {
            continue
        }
        
        $status = $result.Data.status
        $commandResult = $result.Data.result  # 'successful', 'unsuccessful', or 'unknown'
        $exception = $result.Data.exception
        $completionMessage = $result.Data.body.completionMessage
        $message = $result.Data.message
        $elapsed = [int]((Get-Date) - $startTime).TotalSeconds

        Write-SAVerbose -Text "Attempt: status=$status, result=$commandResult"

        # On terminal states, surface command-level details when present.
        # Sonarr/Radarr can complete a ManualImport silently even when individual
        # file imports threw exceptions internally (e.g. file lock during upgrade
        # of an existing episode). Those exceptions are caught inside Sonarr's
        # ImportApprovedEpisodes and never propagate to the command framework, so
        # the command shows status=completed/result=successful but no files moved.
        # Logging exception/message/completionMessage here helps diagnose those
        # silent failures that the post-import history check catches later.
        if ($status -in @('completed', 'failed', 'aborted', 'cancelled', 'orphaned')) {
            if (-not [string]::IsNullOrWhiteSpace($exception)) {
                Write-SAVerbose -Text "Command exception: $exception"
            }
            if (-not [string]::IsNullOrWhiteSpace($message)) {
                Write-SAVerbose -Text "Command message: $message"
            }
            if (-not [string]::IsNullOrWhiteSpace($completionMessage)) {
                Write-SAVerbose -Text "Command completion: $completionMessage"
            }
        }

        switch ($status) {
            'completed' {
                # Check the result field - status can be 'completed' but result 'unsuccessful'
                if ($commandResult -eq 'unsuccessful') {
                    # Build error message from available fields
                    $errorMsg = 'Command completed but no files imported'
                    if (-not [string]::IsNullOrWhiteSpace($exception)) {
                        $errorMsg = $exception
                    } elseif (-not [string]::IsNullOrWhiteSpace($completionMessage)) {
                        $errorMsg = $completionMessage
                    }
                    return [PSCustomObject]@{
                        Success  = $false
                        Status   = 'completed'
                        Result   = 'unsuccessful'
                        Message  = $errorMsg
                        Duration = $elapsed
                    }
                }
                return [PSCustomObject]@{
                    Success  = $true
                    Status   = 'completed'
                    Result   = 'successful'
                    Message  = 'Command completed successfully'
                    Duration = $elapsed
                }
            }
            'failed' {
                $errorMsg = if (-not [string]::IsNullOrWhiteSpace($exception)) { 
                    $exception 
                } elseif ($result.Data.message) { 
                    $result.Data.message 
                } else { 
                    'Command failed' 
                }
                return [PSCustomObject]@{
                    Success  = $false
                    Status   = 'failed'
                    Result   = $commandResult
                    Message  = $errorMsg
                    Duration = $elapsed
                }
            }
            { $_ -in @('aborted', 'cancelled', 'orphaned') } {
                # Terminal failure states - don't keep polling
                $errorMsg = if (-not [string]::IsNullOrWhiteSpace($exception)) {
                    $exception
                } else {
                    "Command $status"
                }
                return [PSCustomObject]@{
                    Success  = $false
                    Status   = $status
                    Result   = $commandResult
                    Message  = $errorMsg
                    Duration = $elapsed
                }
            }
            default {
                # Still running (queued, started, etc.)
                # Use centralized polling status with rate limiting
                # Defensive: skip polling status output if status is empty
                if (-not [string]::IsNullOrWhiteSpace($status)) {
                    # Normalize "started" to "Processing" for consistency with Medusa
                    $displayStatus = if ($status -eq 'started') { 
                        'Processing' 
                    } else { 
                        (Get-Culture).TextInfo.ToTitleCase($status) 
                    }
                    Write-SAPollingStatus -Status $displayStatus -ElapsedSeconds $elapsed
                }
            }
        }
    }
    
    # Timeout
    $duration = [int]((Get-Date) - $startTime).TotalSeconds
    return [PSCustomObject]@{
        Success  = $false
        Status   = 'timeout'
        Message  = "Command timed out after $TimeoutMinutes minutes"
        Duration = $duration
    }
}

#endregion
