# Values passed to InModuleScope are read inside Mock and ParameterFilter scriptblocks
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used inside nested scriptblocks')]
param()

BeforeAll {
    Import-Module "$PSScriptRoot/../Modules/Stagearr.Core/Stagearr.Core.psd1" -Force

    # Smallest byte layouts the size check reads: a JPEG frame header, a PNG header chunk
    function script:New-TestJpeg([int]$Width, [int]$Height, [switch]$Truncated) {
        $bytes = [System.Collections.Generic.List[byte]]::new()
        $bytes.AddRange([byte[]](0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00))
        $bytes.AddRange([byte[]](0xFF, 0xC0, 0x00, 0x11, 0x08, [byte]($Height -shr 8), [byte]($Height -band 255), [byte]($Width -shr 8), [byte]($Width -band 255)))
        $bytes.AddRange([byte[]]::new(12))
        if (-not $Truncated) { $bytes.AddRange([byte[]](0xFF, 0xD9)) }
        return , $bytes.ToArray()
    }
    function script:New-TestPng([int]$Width, [int]$Height) {
        $bytes = [System.Collections.Generic.List[byte]]::new()
        $bytes.AddRange([byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52))
        $bytes.AddRange([byte[]](0, 0, [byte]($Width -shr 8), [byte]($Width -band 255), 0, 0, [byte]($Height -shr 8), [byte]($Height -band 255)))
        return , $bytes.ToArray()
    }
}

Describe 'Test-SAPosterImage' {
    It 'accepts a complete portrait image (<Name>)' -ForEach @(
        @{ Name = 'JPEG 380x562'; Make = { New-TestJpeg 380 562 } }
        @{ Name = 'PNG 680x1000'; Make = { New-TestPng 680 1000 } }
    ) {
        $b = & $Make
        InModuleScope 'Stagearr.Core' -Parameters @{ B = $b } { param($B) Test-SAPosterImage -Bytes $B | Should -BeTrue }
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'a wide still'; Make = { New-TestJpeg 300 111 } }
        @{ Name = 'a square image'; Make = { New-TestJpeg 280 280 } }
        @{ Name = 'a JPEG cut off in transfer'; Make = { New-TestJpeg 380 562 -Truncated } }
        @{ Name = 'bytes that are not an image'; Make = { [byte[]](1, 2, 3, 4, 5, 6, 7, 8, 9, 10) } }
    ) {
        $b = & $Make
        InModuleScope 'Stagearr.Core' -Parameters @{ B = $b } { param($B) Test-SAPosterImage -Bytes $B | Should -BeFalse }
    }
}

Describe 'Get-SAOmdbPosterData' {
    It 'skips an image that is not a poster' {
        $still = New-TestJpeg 300 169
        InModuleScope 'Stagearr.Core' -Parameters @{ B = $still } {
            param($B)
            Mock Write-SAVerbose {}
            Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200; Content = $B } }
            Get-SAOmdbPosterData -PosterUrl 'https://example.com/still.jpg' | Should -BeNullOrEmpty
            Should -Invoke Write-SAVerbose -ParameterFilter { $Text -like '*not a poster*' }
        }
    }
}

Describe 'Get-SAArrPosterData' {
    BeforeEach {
        InModuleScope 'Stagearr.Core' {
            Mock Write-SAVerbose {}
            Mock Get-SAImporterBaseUrl { @{ Url = 'http://arr:7878'; HostHeader = $null } }
        }
    }

    It 'downloads the poster Radarr keeps for the title' {
        $poster = New-TestJpeg 333 500
        InModuleScope 'Stagearr.Core' -Parameters @{ B = $poster } {
            param($B)
            Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200; Content = $B } }
            $result = Get-SAArrPosterData -Config @{ apiKey = 'k' } -ArrId 42
            $result.Bytes.Length | Should -Be $B.Length
            $result.MimeType | Should -Be 'image/jpeg'
            $result.ContentId | Should -Match '^poster-[0-9a-f]{8}\.jpg$'
            Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                $Uri -eq 'http://arr:7878/api/v3/mediacover/42/poster-500.jpg' -and $Headers['X-Api-Key'] -eq 'k'
            }
        }
    }

    It 'returns nothing for <Name>' -ForEach @(
        @{ Name = 'a download cut off in transfer'; Make = { New-TestJpeg 333 500 -Truncated } }
        @{ Name = 'an image that is not a poster'; Make = { New-TestJpeg 500 281 } }
    ) {
        $b = & $Make
        InModuleScope 'Stagearr.Core' -Parameters @{ B = $b } {
            param($B)
            Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = 200; Content = $B } }
            Get-SAArrPosterData -Config @{ apiKey = 'k' } -ArrId 42 | Should -BeNullOrEmpty
        }
    }

    It 'returns nothing when the server fails' {
        InModuleScope 'Stagearr.Core' {
            Mock Invoke-WebRequest { throw 'Response status code does not indicate success: 404 (Not Found).' }
            Get-SAArrPosterData -Config @{ apiKey = 'k' } -ArrId 42 | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-SANotificationPoster' {
    BeforeEach {
        $script:config = @{ importers = @{ radarr = @{ enabled = $true; apiKey = 'r' }; sonarr = @{ enabled = $true; apiKey = 's' } } }
        InModuleScope 'Stagearr.Core' { Mock Write-SAVerbose {} }
    }

    It 'prefers the poster from Radarr or Sonarr (<Type>)' -ForEach @(@{ Type = 'movie'; Key = 'r' }, @{ Type = 'series'; Key = 's' }) {
        InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:config; T = $Type; K = $Key } {
            param($C, $T, $K)
            Mock Get-SAArrPosterData { @{ ContentId = 'arr.jpg' } }
            $p = Get-SANotificationPoster -Config $C -ArrMetadata @{ Type = $T; ArrId = 7 } -OmdbData @{ PosterData = @{ ContentId = 'omdb.jpg' } }
            $p.ContentId | Should -Be 'arr.jpg'
            Should -Invoke Get-SAArrPosterData -Times 1 -Exactly -ParameterFilter { $Config.apiKey -eq $K -and $ArrId -eq 7 }
        }
    }

    It 'falls back to the OMDb poster when Radarr has none' {
        InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:config } {
            param($C)
            Mock Get-SAArrPosterData { $null }
            (Get-SANotificationPoster -Config $C -ArrMetadata @{ Type = 'movie'; ArrId = 7 } -OmdbData @{ PosterData = @{ ContentId = 'omdb.jpg' } }).ContentId | Should -Be 'omdb.jpg'
        }
    }

    It 'uses OMDb without asking Radarr when the title has no Radarr id' {
        InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:config } {
            param($C)
            Mock Get-SAArrPosterData {}
            (Get-SANotificationPoster -Config $C -ArrMetadata $null -OmdbData @{ PosterData = @{ ContentId = 'omdb.jpg' } }).ContentId | Should -Be 'omdb.jpg'
            Should -Invoke Get-SAArrPosterData -Times 0 -Exactly
        }
    }

    It 'returns nothing when neither source has a poster' {
        InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:config } {
            param($C)
            Mock Get-SAArrPosterData { $null }
            Get-SANotificationPoster -Config $C -ArrMetadata @{ Type = 'movie'; ArrId = 7 } -OmdbData $null | Should -BeNullOrEmpty
        }
    }
}
