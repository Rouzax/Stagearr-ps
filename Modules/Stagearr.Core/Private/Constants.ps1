#Requires -Version 7.0
<#
.SYNOPSIS
    Centralized constants for Stagearr
.DESCRIPTION
    Contains all magic numbers and default values used throughout the codebase.
    Centralizing these values:
    - Makes behavior discoverable
    - Enables consistent defaults across modules
    - Simplifies future tuning
    
    Usage: Access via $script:SAConstants.PropertyName
    
    Note: These are defaults. Many can be overridden via configuration.
#>

$script:SAConstants = @{
    #region HTTP / API Defaults
    
    # Default retry count for HTTP requests
    DefaultMaxRetries = 3
    
    # Delay between retry attempts (seconds)
    DefaultRetryDelaySeconds = 2
    
    # Default HTTP request timeout (seconds)
    DefaultTimeoutSeconds = 30
    
    # Connection test timeout - shorter for quick checks (seconds)
    ConnectionTestTimeoutSeconds = 10
    
    #endregion
    
    #region Import Defaults
    
    # How long to wait for import completion (minutes)
    DefaultImportTimeoutMinutes = 10
    
    # How often to poll for import status (seconds)
    ImportPollIntervalSeconds = 5

    # How long to wait for series metadata refresh before giving up (minutes)
    TbaRefreshTimeoutMinutes = 2

    # How long to wait before retrying a TBA-rejected import (hours). Sonarr accepts a TBA
    # title once the episode aired more than 48h ago, so the retry is timed from the air date;
    # 49 leaves an hour of margin. Without an air date it is timed from now.
    TbaRetryDelayHours = 49

    # Upper bound on that wait (days), so a far-future air date in Sonarr cannot hold the
    # staged files for months
    TbaRetryMaxDelayDays = 7

    #endregion
    
    #region Poster

    # Smallest height-to-width ratio accepted as a poster (posters are 1.5)
    PosterMinAspectRatio = 1.2

    # Size of the poster Radarr and Sonarr serve from their own cache
    ArrPosterFile = 'poster-500.jpg'

    ArrPosterTimeoutSeconds = 10

    #endregion

    #region Queue Defaults

    # A job file can be in use for a moment (virus scanner, network share), so moving it
    # between queue folders is retried before giving up
    QueueMoveAttempts = 5
    QueueMoveRetryDelaySeconds = 1

    #endregion

    #region Lock Defaults
    
    # Default timeout waiting for lock acquisition (seconds)
    LockWaitTimeoutSeconds = 60
    
    # How often to retry lock acquisition (seconds)
    LockRetryIntervalSeconds = 5
    
    # Tolerance for process start time comparison (seconds)
    # Accounts for clock precision differences
    ProcessStartTimeTolerance = 2
    
    #endregion
    
    #region OpenSubtitles Defaults
    
    # Token validity period (hours) - OpenSubtitles tokens last 24h, we refresh at 23h
    TokenExpiryHours = 23
    
    # Delay between download requests to respect rate limits (seconds)
    OpenSubtitlesRateLimitDelay = 5

    # XML-RPC endpoint for uploads (REST API doesn't support upload yet)
    OpenSubtitlesXmlRpcUrl = 'https://api.opensubtitles.org:443/xml-rpc'

    # Delay between upload requests (milliseconds)
    OpenSubtitlesUploadDelayMs = 1500

    # Delay between API calls (search, existence checks) to respect rate limits (milliseconds)
    # OpenSubtitles allows 40 requests/10 seconds = 250ms minimum spacing
    OpenSubtitlesApiDelayMs = 250

    # Filenames too generic for OpenSubtitles upload (case-insensitive, matched against base name without extension)
    OpenSubtitlesUploadBlockedNames = @('_unpack', 'video', 'output', 'movie', 'film')

    #endregion

    #region MDBList Defaults

    # MDBList REST API base URL (collection sync after import)
    MDBListApiUrl = 'https://api.mdblist.com'

    # Default request timeout for MDBList calls (seconds) - best-effort, keep short
    MDBListTimeoutSeconds = 10

    #endregion

    #region Pushover Defaults

    PushoverApiUrl = 'https://api.pushover.net/1/messages.json'

    # Limits from https://pushover.net/api; longer values are rejected by the API
    PushoverMessageMaxLength   = 1024
    PushoverUrlTitleMaxLength  = 100
    PushoverAttachmentMaxBytes = 5242880
    # Not an API limit: caps the name line so it always fits in the message with the Status line
    PushoverNameMaxLength      = 250

    # Time one job may spend on all its Pushover sends together, so several recipients
    # behind an unreachable API cannot hold up the queue
    PushoverTotalBudgetSeconds = 30

    #endregion

    #region Kodi Defaults

    # Timeout for one JSON-RPC call (seconds). A sleeping host must fail fast: one worker
    # drains the queue, so every wait here delays the jobs behind it.
    KodiRequestTimeoutSeconds = 3
    KodiListTimeoutSeconds = 30

    # Time one job may spend on Kodi: base + per item + per extra title, capped. The base
    # and the per-title share cover the library clean <cleanonupdate> adds to every scan.
    KodiBudgetBaseSeconds     = 120
    KodiBudgetPerItemSeconds  = 5
    KodiBudgetPerTitleSeconds = 30
    KodiBudgetMaxSeconds      = 600

    # Interval between idle and library checks (seconds)
    KodiPollSeconds = 2

    # How long a missing item is re-checked after Kodi goes idle (seconds)
    KodiVerifyGraceSeconds = 10

    # Days a title stays on the Kodi pending list before Stagearr gives up on it
    KodiPendingMaxAgeDays = 7

    #endregion

    #region SubtitleEdit Defaults
    
    # Base timeout for SubtitleEdit processing (seconds)
    SubtitleEditBaseTimeout = 60
    
    # Additional time per file for SubtitleEdit (seconds)
    SubtitleEditPerFileTimeout = 10
    
    #endregion
    
    #region Email Defaults
    
    # Default for notifications.email.timeoutSeconds. Covers the whole send, including
    # starting a separate PowerShell process and loading Mailozaurr.
    EmailSendTimeoutSeconds = 60
    
    #endregion
    
    #region Console Output

    # Progress heartbeat interval for long operations (seconds)
    HeartbeatIntervalSeconds = 15

    #endregion

    #region File Extensions

    # Video file extensions recognized throughout the pipeline
    VideoExtensions = @('.mkv', '.mp4', '.avi', '.m4v', '.mov', '.wmv', '.ts')

    # Regex pattern for video extensions (without dots, for pattern matching)
    VideoExtensionsPattern = 'mkv|mp4|avi|m4v|mov|wmv|ts'

    # Executable/script extensions that should never appear in media downloads
    # Used by TV/Movie safety check (passthrough jobs are excluded)
    DangerousExtensions = @(
        '.exe', '.msi', '.bat', '.cmd', '.scr', '.com', '.pif',
        '.vbs', '.vbe', '.js', '.jse', '.wsf', '.wsh', '.lnk'
    )

    # RAR filename patterns for non-content archives (proof images, samples, nfo)
    # Case-insensitive match against filename without extension
    NonContentRarPatterns = @('proof', 'sample', 'nfo')

    #endregion

    #region DNS Cache

    # Hostname resolution cache TTL (minutes)
    HostnameCacheTtlMinutes = 30

    #endregion

    #region Update Defaults

    # GitHub repository for update checks
    UpdateGitHubRepo = 'Rouzax/Stagearr-ps'

    # Default hours between update checks
    DefaultUpdateCheckIntervalHours = 24

    # Update check timeout (seconds) - keep short to not delay processing
    UpdateCheckTimeoutSeconds = 10

    # Timestamp file name
    UpdateTimestampFile = 'lastUpdateCheck.json'

    # Expected release asset filename pattern
    UpdateAssetPattern = 'Stagearr-v*.zip'

    # Checksum filename in release assets
    UpdateChecksumFile = 'checksums.txt'

    # Top-level entries shipped inside the release ZIP. Used by the ZIP update
    # path to prune orphaned files: any entry listed here that is absent from a
    # new release is removed on update, so renamed/removed module files do not
    # linger. Entries NOT listed here (config.toml, queueRoot/, logArchive/,
    # stagingRoot/, .git, etc.) are user data and never touched.
    # Keep in sync with the ZIP allowlist in .github/workflows/release.yml.
    UpdateManagedEntries = @('Stagearr.ps1', 'Modules', 'config-sample.toml', 'LICENSE', 'README.md', 'Assets')

    #endregion
}

# Make constants read-only after initialization
# (PowerShell doesn't have true immutability, but this signals intent)
Set-Variable -Name 'TSConstants' -Scope Script -Option ReadOnly -Force -ErrorAction SilentlyContinue
