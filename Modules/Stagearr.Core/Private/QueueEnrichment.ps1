#Requires -Version 7.0
<#
.SYNOPSIS
    Queue-based enrichment for ManualImport scan results.
.DESCRIPTION
    Queries the *arr queue API by download hash to retrieve series/movie identity,
    then injects that data into scan results where the filename parser failed.
#>

function Set-SAScanResultProperty {
    <#
    .SYNOPSIS
        Safely sets a property on a PSCustomObject (from JSON deserialization).
    .DESCRIPTION
        ManualImport scan results are PSCustomObjects where null JSON fields may
        not exist as properties. Direct assignment throws; this uses Add-Member.
    #>
    param($Object, [string]$Name, $Value)
    if ($Object.PSObject.Properties[$Name]) {
        $Object.$Name = $Value
    } else {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
    }
}

function Get-SAArrQueueRecords {
    <#
    .SYNOPSIS
        Queries the *arr queue API for records matching a download ID (torrent hash).
    .PARAMETER Config
        Application configuration hashtable (host, port, apiKey, etc.).
    .PARAMETER DownloadId
        Download client ID (torrent hash) to filter by.
    .OUTPUTS
        Array of queue record objects, or empty array on failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter()]
        [string]$DownloadId
    )

    if ([string]::IsNullOrWhiteSpace($DownloadId)) {
        return @()
    }

    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $baseUrl = $urlInfo.Url
    $includeParams = if ($AppType -eq 'Sonarr') {
        '&includeSeries=true&includeEpisode=true'
    } else {
        '&includeMovie=true'
    }
    $uri = "$baseUrl/api/v3/queue?downloadId=$DownloadId&pageSize=100$includeParams"

    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }

    Write-SAVerbose -Text "Queue lookup for download ID: $DownloadId"

    $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSeconds 15
    if (-not $result.Success) {
        Write-SAVerbose -Text "Queue lookup failed: $($result.ErrorMessage)"
        return @()
    }

    $records = @()
    if ($null -ne $result.Data) {
        if ($null -ne $result.Data.records) {
            $records = @($result.Data.records)
        } elseif ($result.Data -is [array]) {
            $records = @($result.Data)
        }
    }

    # Client-side filter: the queue API may return all records regardless of downloadId parameter
    if ($records.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($DownloadId)) {
        $filtered = @($records | Where-Object { $_.downloadId -eq $DownloadId })
        if ($filtered.Count -ne $records.Count) {
            Write-SAVerbose -Text "Queue lookup: $($records.Count) record(s) returned, $($filtered.Count) match download ID"
        }
        $records = $filtered
    }

    Write-SAVerbose -Text "Queue lookup: $($records.Count) record(s) found"
    return , $records
}

function Get-SAImportVerification {
    <#
    .SYNOPSIS
        Verifies how many files were actually imported by querying *arr history.
    .DESCRIPTION
        After a ManualImport command completes, queries the history API for
        downloadFolderImported events matching the downloadId to determine
        the actual import count. This catches silently skipped files that
        the command result doesn't report.

        The history API retains records indefinitely, so the same torrent hash
        re-imported on a later run (e.g. an upgrade or -Rerun) accumulates
        multiple downloadFolderImported events. Pass -Since to scope the count
        to the current run and avoid counting stale events from earlier runs.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable.
    .PARAMETER DownloadId
        Download client ID (torrent hash).
    .PARAMETER ExpectedCount
        Number of files we sent for import.
    .PARAMETER Since
        Optional UTC cutoff. When supplied, only history events dated at or
        after this time are counted, scoping verification to the current run.
        Records whose date cannot be parsed are kept (fail-open) so a real
        import is never silently dropped. Omit for all-time behavior.
    .OUTPUTS
        PSCustomObject with ImportedCount, ExpectedCount, IsComplete, Records and PriorRecords
        (imports of the same download from before Since), or $null on failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [string]$DownloadId,

        [Parameter(Mandatory = $true)]
        [int]$ExpectedCount,

        [Parameter()]
        [datetime]$Since
    )

    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $baseUrl = $urlInfo.Url
    $uri = "$baseUrl/api/v3/history?downloadId=$DownloadId&eventType=3&pageSize=200"

    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }

    Write-SAVerbose -Text "Import verification: querying history for download $DownloadId"

    $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSeconds 15 -MaxRetries 1
    if (-not $result.Success) {
        Write-SAVerbose -Text "Import verification: history query failed - $($result.ErrorMessage)"
        return $null
    }

    $applySince = $PSBoundParameters.ContainsKey('Since')
    $sinceUtc = if ($applySince) { $Since.ToUniversalTime() } else { $null }
    $priorRecords = [System.Collections.Generic.List[object]]::new()

    $records = @()
    if ($null -ne $result.Data -and $null -ne $result.Data.records) {
        $records = @($result.Data.records | Where-Object {
            $rec = $_
            if ($rec.eventType -ne 'downloadFolderImported' -or $rec.downloadId -ne $DownloadId) {
                $false
            } elseif (-not $applySince) {
                $true
            } else {
                # Scope to the current run. Keep records we cannot date (fail-open)
                # so a genuine import is never dropped over an unexpected format.
                #
                # ConvertFrom-Json (Http.ps1) auto-converts the ISO-8601 date to a
                # [datetime] (Kind=Utc), so $rec.date is usually already a [datetime].
                # Do NOT round-trip it through [string]: that drops the zone marker,
                # the re-parse yields Kind=Unspecified, and ToUniversalTime() then
                # shifts it backward by the host UTC offset, wrongly dropping the
                # current run's own import. Use the value as-is, only parsing when it
                # arrives as a raw string (assume UTC, matching how *arr stores dates).
                $keep = $true
                try {
                    $rawDate = $rec.date
                    if ($rawDate -is [datetime]) {
                        $recDate = ([datetime]$rawDate).ToUniversalTime()
                    } else {
                        # AssumeUniversal honors a trailing 'Z' and treats a zoneless
                        # string as UTC (matching how *arr stores dates); AdjustToUniversal
                        # normalizes to UTC. RoundtripKind cannot be combined with these.
                        $recDate = [datetime]::Parse(
                            [string]$rawDate,
                            [System.Globalization.CultureInfo]::InvariantCulture,
                            ([System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal)
                        ).ToUniversalTime()
                    }
                    $keep = $recDate -ge $sinceUtc
                    if (-not $keep) { $priorRecords.Add($rec) }
                } catch {
                    $keep = $true
                }
                $keep
            }
        })
    }

    $importedCount = $records.Count
    $isComplete = $importedCount -ge $ExpectedCount

    Write-SAVerbose -Text "Import verification: $importedCount of $ExpectedCount files confirmed imported"

    return [PSCustomObject]@{
        ImportedCount = $importedCount
        ExpectedCount = $ExpectedCount
        IsComplete    = $isComplete
        Records       = $records
        PriorRecords  = $priorRecords.ToArray()
    }
}

function Get-SAImportShortfall {
    <#
    .SYNOPSIS
        Explains why history confirms fewer imports than were sent. Pure function.
    .DESCRIPTION
        Radarr and Sonarr record nothing when they keep the file they have. Usually the same
        download was imported before, and the source folder of that import tells by whom:
        the same staged path means an earlier Stagearr run, so nothing is missing. Any other
        folder means something imported the unprocessed download, and the library may still
        have that version.
    .PARAMETER ImportableFiles
        Scan files sent for import, each carrying .path and .episodes or .movie.
    .PARAMETER AppType
        'Radarr' or 'Sonarr'.
    .PARAMETER Verification
        Incomplete result from Get-SAImportVerification.
    .OUTPUTS
        PSCustomObject with IsRepeat (every missing file came from an earlier Stagearr run)
        and Reason (for the log and email).
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$ImportableFiles,

        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [object]$Verification
    )

    $idField = if ($AppType -eq 'Sonarr') { 'episodeId' } else { 'movieId' }
    $importedIds = @($Verification.Records | ForEach-Object { $_.$idField } | Where-Object { $null -ne $_ })

    $repeats = 0
    $missing = 0
    $fromElsewhere = 0
    $episodeNames = @()
    foreach ($file in $ImportableFiles) {
        $ids = @(if ($AppType -eq 'Sonarr') { $file.episodes | ForEach-Object { $_.id } } else { $file.movie.id })
        if (@($ids | Where-Object { $_ -in $importedIds }).Count -gt 0) {
            continue
        }
        $missing++

        # The most recent import decides what the library has now
        $last = $Verification.PriorRecords | Where-Object { $null -ne $_ -and $_.$idField -in $ids } |
            Sort-Object -Property { $_.date } | Select-Object -Last 1
        if ($null -eq $last) {
            continue
        }
        if (-not [string]::IsNullOrWhiteSpace($file.path) -and $last.data.droppedPath -eq $file.path) {
            $repeats++
            continue
        }
        $fromElsewhere++
        foreach ($episode in @($file.episodes | Where-Object { $null -ne $_.episodeNumber })) {
            $episodeNames += 'S{0:D2}E{1:D2}' -f [int]$episode.seasonNumber, [int]$episode.episodeNumber
        }
    }

    $reason = if ($fromElsewhere -gt 0) {
        "$($episodeNames -join ', ') already imported from another folder; the library may have the unprocessed version".Trim()
    } else {
        "silently skipped by $AppType"
    }

    return [PSCustomObject]@{
        IsRepeat = $missing -gt 0 -and $repeats -eq $missing
        Reason   = $reason
    }
}

function Get-SAArrHistoryRecords {
    <#
    .SYNOPSIS
        Queries the *arr history API for the series/movie associated with a download ID.
    .DESCRIPTION
        Fallback for when Get-SAArrQueueRecords returns empty (torrent already finished
        and removed from queue). The history API retains records indefinitely.
        Returns the series or movie object from the first history record.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable (host, port, apiKey, etc.).
    .PARAMETER DownloadId
        Download client ID (torrent hash) to filter by.
    .OUTPUTS
        Series or movie object from history, or $null on failure/empty.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter()]
        [string]$DownloadId
    )

    if ([string]::IsNullOrWhiteSpace($DownloadId)) {
        return $null
    }

    $urlInfo = Get-SAImporterBaseUrl -Config $Config
    $baseUrl = $urlInfo.Url
    $includeParams = if ($AppType -eq 'Sonarr') {
        '&includeSeries=true&includeEpisode=true'
    } else {
        '&includeMovie=true'
    }
    $uri = "$baseUrl/api/v3/history?downloadId=$DownloadId&pageSize=50$includeParams"

    $headers = @{
        'X-Api-Key' = $Config.apiKey
        'Accept'    = 'application/json'
    }
    if ($urlInfo.HostHeader) {
        $headers['Host'] = $urlInfo.HostHeader
    }

    Write-SAVerbose -Text "History lookup for download ID: $DownloadId"

    $result = Invoke-SAWebRequest -Uri $uri -Method GET -Headers $headers -TimeoutSeconds 15
    if (-not $result.Success) {
        Write-SAVerbose -Text "History lookup failed: $($result.ErrorMessage)"
        return $null
    }

    $records = @()
    if ($null -ne $result.Data -and $null -ne $result.Data.records) {
        $records = @($result.Data.records)
    }

    if ($records.Count -eq 0) {
        Write-SAVerbose -Text "History lookup: no records found"
        return $null
    }

    # Return full history records (not just media object)
    # Each record has .series/.movie AND .episode data needed by enrichment
    $recordCount = $records.Count
    if ($AppType -eq 'Sonarr') {
        $title = if ($records[0].series.title) { $records[0].series.title } else { '?' }
    } else {
        $title = if ($records[0].movie.title) { $records[0].movie.title } else { '?' }
    }
    Write-SAVerbose -Text "History lookup: found `"$title`" ($recordCount records)"

    return , $records
}

function Invoke-SAArrQueueEnrichment {
    <#
    .SYNOPSIS
        Enriches ManualImport scan results with series/movie data from the *arr queue.
    .DESCRIPTION
        Queries the *arr queue API by download hash to find what series/movie the download
        belongs to. For any scan result missing that identity (e.g., due to misspelled
        release names), injects the correct data and removes "Unknown Series/Movie" rejections.
    .PARAMETER AppType
        The *arr application type: 'Radarr' or 'Sonarr'.
    .PARAMETER Config
        Application configuration hashtable (host, port, apiKey, etc.).
    .PARAMETER ScanResults
        Array of file objects from Invoke-SAArrManualImportScan.
    .PARAMETER DownloadId
        Download client ID (torrent hash).
    .PARAMETER CachedQueueRecords
        Pre-fetched queue records from early pipeline lookup. When provided,
        skips the queue API call to avoid duplicate requests.
    .OUTPUTS
        Array of enriched scan result objects.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Radarr', 'Sonarr')]
        [string]$AppType,

        [Parameter(Mandatory = $true)]
        [hashtable]$Config,

        [Parameter(Mandatory = $true)]
        [array]$ScanResults,

        [Parameter()]
        [string]$DownloadId,

        [Parameter()]
        [array]$CachedQueueRecords
    )

    # Use cached records if available, otherwise fetch from API
    if ($null -ne $CachedQueueRecords -and @($CachedQueueRecords).Count -gt 0) {
        Write-SAVerbose -Text "Queue enrichment: using cached queue data ($(@($CachedQueueRecords).Count) records)"
        $queueRecords = @($CachedQueueRecords)
    } else {
        if ([string]::IsNullOrWhiteSpace($DownloadId)) {
            return , $ScanResults
        }

        $queueRecords = Get-SAArrQueueRecords -AppType $AppType -Config $Config -DownloadId $DownloadId
        if ($null -eq $queueRecords -or @($queueRecords).Count -eq 0) {
            return , $ScanResults
        }

        $queueRecords = @($queueRecords)
    }

    if ($AppType -eq 'Sonarr') {
        return , (Update-SASonarrScanFromQueue -ScanResults $ScanResults -QueueRecords $queueRecords)
    } else {
        return , (Update-SARadarrScanFromQueue -ScanResults $ScanResults -QueueRecords $queueRecords)
    }
}

function Update-SASonarrScanFromQueue {
    <#
    .SYNOPSIS
        Injects series and episode data from queue records into Sonarr scan results.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [array]$ScanResults,

        [Parameter(Mandatory = $true)]
        [array]$QueueRecords
    )

    # Get series info from first queue record
    $seriesData = $QueueRecords[0].series

    # Build episode lookup: season:episode -> queue record
    $episodeLookup = @{}
    foreach ($qr in $QueueRecords) {
        $ep = $qr.episode
        if ($null -ne $ep) {
            $key = "$($ep.seasonNumber):$($ep.episodeNumber)"
            $episodeLookup[$key] = $qr
        }
    }

    $enrichedCount = 0
    foreach ($file in $ScanResults) {
        $needsSeries = ($null -eq $file.series -or $null -eq $file.series.id -or $file.series.id -eq 0)

        if ($needsSeries -and $null -ne $seriesData) {
            Set-SAScanResultProperty $file 'series' $seriesData
            $enrichedCount++

            # Match episodes by season/episode number from scan data
            if ($null -ne $file.episodes -and @($file.episodes).Count -gt 0) {
                foreach ($scanEp in @($file.episodes)) {
                    $key = "$($scanEp.seasonNumber):$($scanEp.episodeNumber)"
                    if ($episodeLookup.ContainsKey($key)) {
                        $scanEp.id = $episodeLookup[$key].episode.id
                    }
                }
            } else {
                # Scan returned no episodes (Unknown Series = no parsing).
                # Parse S01E01 from filename and match to queue episode data.
                $fileName = Split-Path -Path $file.path -Leaf
                if ($fileName -match '[Ss](\d+)[Ee](\d+)') {
                    $parsedSeason = [int]$Matches[1]
                    $parsedEpisode = [int]$Matches[2]
                    $key = "$($parsedSeason):$($parsedEpisode)"
                    if ($episodeLookup.ContainsKey($key)) {
                        $queueEp = $episodeLookup[$key].episode
                        Set-SAScanResultProperty $file 'episodes' @($queueEp)
                        Write-SAVerbose -Text "Queue enrichment: matched $fileName to S${parsedSeason}E${parsedEpisode}"
                    }
                }
            }

            # Remove "Unknown Series" rejections
            $filtered = @($file.rejections | Where-Object {
                $_.reason -notmatch 'Unknown Series'
            })
            Set-SAScanResultProperty $file 'rejections' $filtered
        }
    }

    if ($enrichedCount -gt 0) {
        Write-SAVerbose -Text "Queue enrichment: updated $enrichedCount file(s) with series data"
    }

    return , $ScanResults
}

function Update-SARadarrScanFromQueue {
    <#
    .SYNOPSIS
        Injects movie data from queue records into Radarr scan results.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [array]$ScanResults,

        [Parameter(Mandatory = $true)]
        [array]$QueueRecords
    )

    $movieData = $QueueRecords[0].movie
    $enrichedCount = 0

    foreach ($file in $ScanResults) {
        $needsMovie = ($null -eq $file.movie -or $null -eq $file.movie.id -or $file.movie.id -eq 0)

        if ($needsMovie -and $null -ne $movieData) {
            Set-SAScanResultProperty $file 'movie' $movieData
            $enrichedCount++

            # Remove "Unknown Movie" rejections
            $filtered = @($file.rejections | Where-Object {
                $_.reason -notmatch 'Unknown Movie'
            })
            Set-SAScanResultProperty $file 'rejections' $filtered
        }
    }

    if ($enrichedCount -gt 0) {
        Write-SAVerbose -Text "Queue enrichment: updated $enrichedCount file(s) with movie data"
    }

    return , $ScanResults
}
