BeforeAll {
    Import-Module "$PSScriptRoot/../Modules/Stagearr.Core/Stagearr.Core.psd1" -Force
}

Describe 'Invoke-SAArrImport when Sonarr records fewer imports than files sent' {
    BeforeEach {
        InModuleScope 'Stagearr.Core' {
            foreach ($command in 'Write-SAVerbose', 'Write-SAProgress', 'Write-SAOutcome', 'Add-SAEmailException') { Mock $command {} }
            Mock Get-SAImporterBaseUrl { @{ Url = 'http://localhost:8989'; DisplayUrl = 'http://localhost:8989'; HostHeader = $null } }
            Mock Test-SAArrConnection { $true }
            Mock Invoke-SAArrQueueEnrichment { $ScanResults }
            Mock ConvertTo-SAArrMetadata { @{ Title = 'Show'; Year = 2026 } }
            Mock Invoke-SAArrManualImportScan {
                [PSCustomObject]@{ Success = $true; ErrorMessage = $null; ScanResults = @(1, 2 | ForEach-Object {
                            [PSCustomObject]@{
                                path = "C:\Staging\Show\E0$_.mkv"; seriesId = 1; rejections = @()
                                quality = @{ quality = @{ id = 3 }; revision = @{ version = 1 } }; languages = @(@{ id = 1; name = 'English' })
                                series = [PSCustomObject]@{ id = 1; title = 'Show'; year = 2026; path = 'D:\TV\Show' }
                                episodes = @([PSCustomObject]@{ id = 100 + $_; seasonNumber = 1; episodeNumber = $_ })
                            }
                        })
                }
            }
            Mock Invoke-SAArrManualImportExecute { [PSCustomObject]@{ Success = $true; Message = 'Completed'; Duration = 5; Status = 'completed'; Result = 'successful' } }
            # Goes through JSON like the real response, so dates arrive as [datetime]
            Mock Invoke-SAWebRequest {
                $records = @($script:history | ForEach-Object {
                        @{ eventType = 'downloadFolderImported'; downloadId = 'HASH'; episodeId = 100 + $_.Episode
                            date = [datetime]::UtcNow.AddMinutes($_.Minutes).ToString('yyyy-MM-ddTHH:mm:ssZ'); data = @{ droppedPath = "$($_.Folder)\E0$($_.Episode).mkv" } }
                    })
                [PSCustomObject]@{ Success = $true; Data = (@{ records = $records } | ConvertTo-Json -Depth 5 | ConvertFrom-Json) }
            }
            function script:Invoke-TestImport {
                Invoke-SAArrImport -AppType 'Sonarr' -Config @{ apiKey = 'k'; host = 'localhost'; port = 8989 } -StagingPath 'C:\Staging\Show' -DownloadId 'HASH'
            }
        }
    }

    It 'warns with the episode when the raw download was imported from another folder' {
        InModuleScope 'Stagearr.Core' {
            $script:history = @(
                @{ Episode = 1; Minutes = -8; Folder = '\\SERVER\Downloads\Show' }, @{ Episode = 2; Minutes = -8; Folder = '\\SERVER\Downloads\Show' },
                @{ Episode = 2; Minutes = 1; Folder = 'C:\Staging\Show' })
            $result = Invoke-TestImport
            $result.Status | Should -Be 'partial'
            $result.ImportedCount | Should -Be 1
            $result.AbortReason | Should -Be 'S01E01 already imported from another folder; the library may have the unprocessed version'
            Should -Invoke Write-SAOutcome -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Text -like 'Imported 1 of 2 files (S01E01 already*' }
        }
    }

    It 'reports nothing new, without a warning, when an earlier run imported everything' {
        InModuleScope 'Stagearr.Core' {
            $script:history = @(@{ Episode = 1; Minutes = -8; Folder = 'C:\Staging\Show' }, @{ Episode = 2; Minutes = -8; Folder = 'C:\Staging\Show' })
            $result = Invoke-TestImport
            $result.Success | Should -BeTrue
            (Get-SAPushoverState -JobSuccess $true -ImportResult $result).State | Should -Be 'NothingNew'
            Get-SAEmailResultLevel -JobSuccess $true -ImportResult $result | Should -Be 'Success'
            Should -Invoke Write-SAOutcome -Times 0 -Exactly -ParameterFilter { $Level -in 'Warning', 'Error' }
            Should -Invoke Write-SAOutcome -Times 1 -Exactly -ParameterFilter { $Text -eq 'Already imported by an earlier run' }
        }
    }

    It 'counts only the new file when an earlier run imported the other' {
        InModuleScope 'Stagearr.Core' {
            $script:history = @(@{ Episode = 1; Minutes = -8; Folder = 'C:\Staging\Show' }, @{ Episode = 2; Minutes = 1; Folder = 'C:\Staging\Show' })
            $result = Invoke-TestImport
            $result.Status | Should -BeNullOrEmpty
            $result.ImportedCount | Should -Be 1
            Should -Invoke Write-SAOutcome -Times 0 -Exactly -ParameterFilter { $Level -eq 'Warning' }
        }
    }

    It 'keeps the generic warning when nothing explains the missing file' {
        InModuleScope 'Stagearr.Core' {
            $script:history = @(@{ Episode = 2; Minutes = 1; Folder = 'C:\Staging\Show' })
            (Invoke-TestImport).AbortReason | Should -Be 'silently skipped by Sonarr'
        }
    }
}
