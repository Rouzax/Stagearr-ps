BeforeAll {
    Import-Module "$PSScriptRoot/../Modules/Stagearr.Core/Stagearr.Core.psd1" -Force
}

Describe 'Get-SAEmailTimeoutSeconds' {
    It 'uses the default when the setting is absent' {
        InModuleScope 'Stagearr.Core' { Get-SAEmailTimeoutSeconds -Config @{} | Should -Be $script:SAConstants.EmailSendTimeoutSeconds }
    }

    It 'uses a configured whole number (<Value>)' -ForEach @(@{ Value = 1 }, @{ Value = 90 }, @{ Value = [long]120 }) {
        InModuleScope 'Stagearr.Core' -Parameters @{ V = $Value } { param($V) Get-SAEmailTimeoutSeconds -Config @{ timeoutSeconds = $V } | Should -Be $V }
    }

    It 'falls back to the default for an unusable value (<Value>)' -ForEach @(@{ Value = 0 }, @{ Value = -5 }, @{ Value = 'abc' }, @{ Value = 1.5 }, @{ Value = [long]::MaxValue }) {
        InModuleScope 'Stagearr.Core' -Parameters @{ V = $Value } { param($V) Get-SAEmailTimeoutSeconds -Config @{ timeoutSeconds = $V } | Should -Be $script:SAConstants.EmailSendTimeoutSeconds }
    }

    It 'has the same default in the constants, the config defaults and the sample config' {
        InModuleScope 'Stagearr.Core' -Parameters @{ Sample = "$PSScriptRoot/../config-sample.toml" } {
            param($Sample)
            $script:SAConfigDefaults.notifications.email.timeoutSeconds | Should -Be $script:SAConstants.EmailSendTimeoutSeconds
            $section = ((Get-Content -Path $Sample -Raw) -split '(?m)^\[notifications\.email\]\s*$')[1] -split '(?m)^\[' | Select-Object -First 1
            $section | Should -Match "(?m)^timeoutSeconds = $($script:SAConstants.EmailSendTimeoutSeconds)\b"
        }
    }
}

Describe 'Sending email to a server that never answers' {
    BeforeAll {
        # Accepts connections through the listen backlog and never sends an SMTP greeting
        $script:listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $script:listener.Start()
        $script:mail = @{
            enabled = $true; to = 'you@example.com'; from = 'stagearr@example.com'; timeoutSeconds = 4
            smtp    = @{ server = '127.0.0.1'; port = $script:listener.LocalEndpoint.Port; user = ''; password = '' }
        }
    }

    AfterAll { $script:listener.Stop() }

    It 'gives up at the configured limit, stops the send, and reports a warning' {
        Mock -ModuleName 'Stagearr.Core' Write-SAOutcome {}
        Mock -ModuleName 'Stagearr.Core' Write-SAProgress {}
        Mock -ModuleName 'Stagearr.Core' Write-SAVerbose {}
        Mock -ModuleName 'Stagearr.Core' Get-Module { $null } -ParameterFilter { $Name -eq 'Mailozaurr' }

        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $sent = InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:mail } { param($C) Send-SAEmail -Config $C -Subject 's' -Body 'b' }
        $watch.Stop()

        $sent | Should -BeFalse
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 20 -Because 'a hung send must not hold the queue past its limit'
        Should -Invoke -ModuleName 'Stagearr.Core' Write-SAOutcome -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Text -match 'timed out after 4 seconds' }
        Should -Invoke -ModuleName 'Stagearr.Core' Write-SAOutcome -Times 0 -Exactly -ParameterFilter { $Level -eq 'Error' }
    }
}

Describe 'Sending email through Mailozaurr' {
    BeforeAll {
        # Stand-in module on PSModulePath: the send runs in a child process, out of reach of mocks
        $moduleDir = Join-Path $TestDrive 'modules/Mailozaurr'
        $null = New-Item -ItemType Directory -Path $moduleDir -Force
        Set-Content -Path (Join-Path $moduleDir 'Mailozaurr.psm1') -Value @'
Add-Type 'namespace MailKit.Security { public enum SecureSocketOptions { SslOnConnect, StartTls, StartTlsWhenAvailable } }'
function Send-EmailMessage {
    [CmdletBinding()]
    param($From, $To, $Subject, $HTML, $Server, $Port, $Priority, $SecureSocketOptions, [string[]]$InlineAttachment, [int]$Timeout)
    [ordered]@{ pid = $PID; timeout = $Timeout; subject = $Subject; images = @($InlineAttachment).Count } | ConvertTo-Json | Set-Content -Path $env:SA_TEST_MAIL_OUT
    if ($Subject -eq 'hang') { [System.Threading.Thread]::Sleep(60000) }
    if ($Subject -eq 'fail') { throw ('S' + [char]0xE9 + 'rver said no') }
}
'@
        New-ModuleManifest -Path (Join-Path $moduleDir 'Mailozaurr.psd1') -RootModule 'Mailozaurr.psm1' -ModuleVersion '2.0.1' -FunctionsToExport 'Send-EmailMessage'
        $script:oldModulePath = $env:PSModulePath
        $env:PSModulePath = (Join-Path $TestDrive 'modules') + [System.IO.Path]::PathSeparator + $env:PSModulePath
        $env:SA_TEST_MAIL_OUT = Join-Path $TestDrive 'mail.txt'
        $script:mail = @{
            enabled = $true; to = 'you@example.com'; from = 'stagearr@example.com'; timeoutSeconds = 45
            smtp    = @{ server = 'smtp.example.com'; port = 587; user = ''; password = '' }
        }
    }

    AfterAll {
        $env:PSModulePath = $script:oldModulePath
        Remove-Item Env:SA_TEST_MAIL_OUT -ErrorAction SilentlyContinue
    }

    BeforeEach {
        Mock -ModuleName 'Stagearr.Core' Write-SAOutcome {}
        Mock -ModuleName 'Stagearr.Core' Write-SAProgress {}
    }

    It 'passes the limit on in milliseconds, replacing the 12-second default of Mailozaurr' {
        $subject = 'Am' + [char]0xE9 + 'lie'
        $sent = InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:mail; S = $subject } { param($C, $S) Send-SAEmail -Config $C -Subject $S -Body 'b' }
        $sent | Should -BeTrue
        $seen = Get-Content $env:SA_TEST_MAIL_OUT -Raw | ConvertFrom-Json
        $seen.timeout | Should -Be 45000
        $seen.subject | Should -Be $subject -Because 'text must survive the trip to the send process'
    }

    It 'still sends through a Mailozaurr without a Timeout parameter' {
        $module = Join-Path $TestDrive 'modules/Mailozaurr/Mailozaurr.psm1'
        $original = Get-Content $module -Raw
        try {
            $original.Replace(', [int]$Timeout)', ')') | Set-Content $module
            $sent = InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:mail } { param($C) Send-SAEmail -Config $C -Subject 's' -Body 'b' }
            $sent | Should -BeTrue
        } finally {
            Set-Content $module -Value $original
        }
    }

    It 'reports the reason when the send fails' {
        $sent = InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:mail } { param($C) Send-SAEmail -Config $C -Subject 'fail' -Body 'b' }
        $sent | Should -BeFalse
        Should -Invoke -ModuleName 'Stagearr.Core' Write-SAOutcome -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Text -eq ('Failed: S' + [char]0xE9 + 'rver said no') }
    }

    It 'kills a hung send and removes its temporary poster file' {
        $script:mail.timeoutSeconds = 6
        $contentId = "poster-$([guid]::NewGuid().ToString('N')).jpg"
        $image = @{ ContentId = $contentId; Bytes = [byte[]]::new(300000); MimeType = 'image/jpeg' }
        $sent = InModuleScope 'Stagearr.Core' -Parameters @{ C = $script:mail; I = $image } { param($C, $I) Send-SAEmail -Config $C -Subject 'hang' -Body 'b' -InlineImages @($I) }
        $sent | Should -BeFalse
        $seen = Get-Content $env:SA_TEST_MAIL_OUT -Raw | ConvertFrom-Json
        $seen.subject | Should -Be 'hang'
        $seen.images | Should -Be 1
        Get-Process -Id $seen.pid -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Join-Path ([System.IO.Path]::GetTempPath()) $contentId | Should -Not -Exist
    }
}

Describe 'The job log after a failed email' {
    It 'ends with a warning result, not a failed one' {
        InModuleScope 'Stagearr.Core' {
            Mock Get-SAOutputEvents { @([pscustomobject]@{ Level = 'Success' }, [pscustomobject]@{ Level = 'Warning' }) }
            (Get-SAFileLogFooter) -join "`n" | Should -Match 'Result:   Completed with warnings'
        }
    }
}
