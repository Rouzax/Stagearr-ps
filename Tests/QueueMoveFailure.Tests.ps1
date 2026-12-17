BeforeAll {
    Import-Module "$PSScriptRoot/../Modules/Stagearr.Core/Stagearr.Core.psd1" -Force
}

Describe 'A job file that cannot be moved' {
    BeforeEach {
        $script:queue = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        foreach ($command in 'Write-SAOutcome', 'Write-SAProgress', 'Write-SAVerbose', 'Write-SAPhaseHeader', 'Start-Sleep', 'Unlock-SAGlobalLock', 'Reset-SAJobState', 'Initialize-SAContext', 'Save-SAFileLog') {
            Mock -ModuleName 'Stagearr.Core' $command {}
        }
        Mock -ModuleName 'Stagearr.Core' Get-SAGlobalLock { @{ Acquired = $true } }
        Mock -ModuleName 'Stagearr.Core' New-SAContext { @{ Flags = @{ TbaRetryScheduled = $false } } }
        Mock -ModuleName 'Stagearr.Core' Get-SAContextDuration { [timespan]::FromSeconds(1) }
        Mock -ModuleName 'Stagearr.Core' Get-SAContextLogPath { '' }

        InModuleScope 'Stagearr.Core' -Parameters @{ Q = $script:queue } {
            param($Q)
            $script:runs = 0
            $script:moveFailures = 0
            $script:blockedTarget = ''
            $null = Add-SAJob -QueueRoot $Q -DownloadPath 'C:\Downloads\Movie.2024' -DownloadLabel 'Movie'

            # Fails the way Windows does for a file in use: an error record that only stops
            # the caller when it asks for that. Defined here so it sees the module's variables.
            Mock Move-Item {
                $script:moveFailures--
                $message = 'The process cannot access the file because it is being used by another process.'
                if ($ErrorActionPreference -eq 'Stop' -or $PesterBoundParameters['ErrorAction'] -eq 'Stop') { throw $message }
            } -ParameterFilter {
                $script:moveFailures -gt 0 -and $LiteralPath -notlike '*.tmp.*' -and
                (Split-Path (Split-Path $Destination -Parent) -Leaf) -eq $script:blockedTarget
            }
        }
    }

    It 'runs the job once when the move to running fails briefly' {
        InModuleScope 'Stagearr.Core' -Parameters @{ Q = $script:queue } {
            param($Q)
            $script:blockedTarget = 'running'; $script:moveFailures = 1
            Start-SAWorker -QueueRoot $Q -Config @{} -MaxJobs 3 -ProcessJob { $script:runs++; $true }
            $script:runs | Should -Be 1
            @(Get-SAJobs -QueueRoot $Q -State completed).Count | Should -Be 1
            @(Get-SAJobs -QueueRoot $Q -State completed)[0].attempts | Should -Be 1
            @(Get-SAJobs -QueueRoot $Q -State pending).Count | Should -Be 0
        }
    }

    It 'leaves the job pending, without running it, when the move to running keeps failing' {
        InModuleScope 'Stagearr.Core' -Parameters @{ Q = $script:queue } {
            param($Q)
            $script:blockedTarget = 'running'; $script:moveFailures = 1000
            Start-SAWorker -QueueRoot $Q -Config @{} -MaxJobs 3 -ProcessJob { $script:runs++; $true }
            $script:runs | Should -Be 0
            @(Get-SAJobs -QueueRoot $Q -State pending).Count | Should -Be 1
            Should -Invoke Write-SAOutcome -ParameterFilter { $Level -eq 'Error' -and $Label -eq 'Queue' }
            Should -Invoke Unlock-SAGlobalLock -Times 1 -Exactly
        }
    }

    It 'does not rerun a finished job whose running file could not be moved' {
        InModuleScope 'Stagearr.Core' -Parameters @{ Q = $script:queue } {
            param($Q)
            $script:blockedTarget = 'completed'; $script:moveFailures = 1000
            Start-SAWorker -QueueRoot $Q -Config @{} -MaxJobs 3 -ProcessJob { $script:runs++; $true }
            @(Get-SAJobs -QueueRoot $Q -State completed).Count | Should -Be 1
            @(Get-SAJobs -QueueRoot $Q -State failed).Count | Should -Be 0 -Because 'the job itself succeeded'

            $script:moveFailures = 0
            Start-SAWorker -QueueRoot $Q -Config @{} -MaxJobs 3 -ProcessJob { $script:runs++; $true }
            $script:runs | Should -Be 1
            @(Get-SAJobs -QueueRoot $Q -State running).Count | Should -Be 0
        }
    }
}
