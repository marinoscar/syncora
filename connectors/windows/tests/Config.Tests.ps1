BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function Get-ConfigError {
        # Runs Get-SyncoraConfig and returns the typed error info (or $null).
        param([string]$Path, [string]$Mode = 'sync', [System.Collections.IDictionary]$Overrides = @{})
        try {
            $null = Get-SyncoraConfig -Path $Path -Mode $Mode -Overrides $Overrides
            return $null
        }
        catch {
            return (Get-SyncoraErrorInfo -ErrorRecord $_)
        }
    }

    function Set-ConfigValue {
        # Sets a dotted path in a nested ordered hashtable, creating objects.
        param($Config, [string]$Path, $Value)
        $segments = $Path.Split('.')
        $node = $Config
        for ($i = 0; $i -lt $segments.Count - 1; $i++) {
            if (-not $node.Contains($segments[$i])) { $node[$segments[$i]] = [ordered]@{} }
            $node = $node[$segments[$i]]
        }
        $node[$segments[-1]] = $Value
    }
}

AfterAll {
    Restore-SyncoraTestEnvironment
}

Describe 'Defaults' {
    It 'match the documented defaults' {
        $d = Get-SyncoraConfigDefault
        $d['version'] | Should -Be 1
        $d['server']['url'] | Should -BeNullOrEmpty
        $d['server']['timeoutSeconds'] | Should -Be 60
        $d['server']['retries'] | Should -Be 3
        $d['server']['proxy'] | Should -BeNullOrEmpty
        $d['window']['fromServer'] | Should -BeTrue
        $d['window']['pastDays'] | Should -Be 7
        $d['window']['futureDays'] | Should -Be 60
        @($d['outlook']['calendars']) | Should -Be @('default')
        $d['outlook']['includeAllDay'] | Should -BeTrue
        @($d['outlook']['includeAvailability']).Count | Should -Be 5
        $d['privacy']['subject'] | Should -Be 'send'
        $d['privacy']['location'] | Should -Be 'omit'
        $d['privacy']['privateEvents'] | Should -Be 'availabilityOnly'
        $d['privacy']['stripLinksFromLocation'] | Should -BeTrue
        @($d['filters']['excludeCategories']).Count | Should -Be 0
        @($d['filters']['excludeSubjectPatterns']).Count | Should -Be 0
        $d['limits']['maxEvents'] | Should -Be 3000
        $d['logging']['level'] | Should -Be 'info'
        $d['logging']['directory'] | Should -BeNullOrEmpty
        $d['logging']['retentionDays'] | Should -Be 14
        $d['logging']['maxFileMB'] | Should -Be 10
        $d['logging']['console'] | Should -Be 'auto'
        $d['token']['warnDaysBeforeExpiry'] | Should -Be 14
        $d.Contains('$schema') | Should -BeFalse
    }

    It 'are a fresh copy each time' {
        $a = Get-SyncoraConfigDefault
        $a['outlook']['calendars'][0] = 'changed'
        (Get-SyncoraConfigDefault)['outlook']['calendars'][0] | Should -Be 'default'
    }
}

Describe 'Loading a file' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
    }

    It 'fills every missing key with its default' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "server": { "url": "https://syncora.example.test" }, "sourceId": "3F2504E0-4F89-11D3-9A0C-0305E82C3301", "logging": { "retentionDays": 30 } }'
        $c = Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode sync
        $c['server']['url'] | Should -Be 'https://syncora.example.test'
        $c['server']['timeoutSeconds'] | Should -Be 60
        $c['logging']['retentionDays'] | Should -Be 30
        $c['logging']['level'] | Should -Be 'info'
        $c['sourceId'] | Should -Be '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
        $c | Should -BeOfType [System.Collections.Specialized.OrderedDictionary]
    }

    It 'loads config.example.json in test mode, equal to the defaults but the server' {
        $c = Get-SyncoraConfig -Path (Join-Path $ConnectorRoot 'config.example.json') -Mode test
        $d = Get-SyncoraConfigDefault
        $d['server']['url'] = $c['server']['url']
        $d['sourceId'] = $c['sourceId']
        (ConvertTo-SyncoraJson -Value $c) | Should -Be (ConvertTo-SyncoraJson -Value $d)
    }

    It 'reads config.example.json as "source not configured" in sync mode (exit 2)' {
        $info = Get-ConfigError -Path (Join-Path $ConnectorRoot 'config.example.json') -Mode sync
        $info.Code | Should -Be 'SOURCE_NOT_CONFIGURED'
        $info.ExitCode | Should -Be 2
        $info.Message | Should -Match 'sourceId'
    }

    It 'does not need sourceId or server.url in test or reset_token mode' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{}'
        { Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode test } | Should -Not -Throw
        { Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode reset_token } | Should -Not -Throw
        (Get-ConfigError -Path $envInfo.ConfigPath -Mode sync).Message | Should -Match 'server\.url'
        (Get-ConfigError -Path $envInfo.ConfigPath -Mode set_token).ExitCode | Should -Be 2
    }

    It 'reads a UTF-8 file with a byte order mark and non-ASCII text' {
        $text = '{ "outlook": { "calendars": ["Kalender ' + [char]0x00E9 + '"] } }'
        [IO.File]::WriteAllText($envInfo.ConfigPath, $text, (New-Object System.Text.UTF8Encoding $true))
        $c = Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode test
        $c['outlook']['calendars'][0] | Should -Be ('Kalender ' + [char]0x00E9)
    }

    It 'keeps a one-item list a list' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "outlook": { "includeAvailability": ["busy"] }, "filters": { "excludeCategories": [] } }'
        $c = Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode test
        , $c['outlook']['includeAvailability'] | Should -BeOfType [object[]]
        $c['outlook']['includeAvailability'].Count | Should -Be 1
        , $c['filters']['excludeCategories'] | Should -BeOfType [object[]]
        $c['filters']['excludeCategories'].Count | Should -Be 0
    }

    It 'expands environment variables in logging.directory' {
        [Environment]::SetEnvironmentVariable('SYNCORA_TEST_DIR', $envInfo.Base)
        try {
            $dir = '%SYNCORA_TEST_DIR%' + [IO.Path]::DirectorySeparatorChar + 'logs'
            Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text (ConvertTo-Json @{ logging = @{ directory = $dir } })
            $c = Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode test
            $c['logging']['directory'] | Should -Be ([IO.Path]::Combine($envInfo.Base, 'logs'))
        }
        finally {
            [Environment]::SetEnvironmentVariable('SYNCORA_TEST_DIR', $null)
        }
    }

    It 'accepts http only for localhost and 127.0.0.1' {
        foreach ($url in @('http://localhost:3000', 'http://127.0.0.1:8080/', 'https://syncora.example.test/base')) {
            $cfg = New-SyncoraTestConfig
            $cfg['server']['url'] = $url
            Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
            (Get-SyncoraConfig -Path $envInfo.ConfigPath -Mode sync)['server']['url'] | Should -Be $url
        }
    }

    It 'reports a missing file with its path and the copy hint (exit 2)' {
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Code | Should -Be 'CONFIG_MISSING'
        $info.ExitCode | Should -Be 2
        $info.Message | Should -BeLike ('*' + $envInfo.ConfigPath + '*')
        $info.Message | Should -Match 'config\.example\.json'
    }

    It 'reports invalid JSON with the file but not its content' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "server": { "url": "SUBJECT-MARKER-7f3a" '
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Code | Should -Be 'CONFIG_INVALID'
        $info.ExitCode | Should -Be 2
        $info.Message | Should -BeLike ('*' + $envInfo.ConfigPath + '*')
        $info.Message | Should -Not -Match 'MARKER'
    }

    It 'rejects an empty file and a JSON value that is not an object' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '   '
        (Get-ConfigError -Path $envInfo.ConfigPath).Code | Should -Be 'CONFIG_INVALID'
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '[1, 2]'
        (Get-ConfigError -Path $envInfo.ConfigPath).Code | Should -Be 'CONFIG_INVALID'
    }
}

Describe 'Strict validation' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
    }

    It 'rejects unknown key <Key> with its path and the file' -TestCases @(
        @{ Key = 'colour'; Expected = 'colour: unknown key' }
        @{ Key = 'server.port'; Expected = 'server.port: unknown key' }
        @{ Key = 'privacy.attendees'; Expected = 'privacy.attendees: unknown key' }
        @{ Key = 'logging.Level'; Expected = 'logging.Level: unknown key' }
    ) {
        $cfg = New-SyncoraTestConfig
        Set-ConfigValue -Config $cfg -Path $Key -Value 'x'
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Code | Should -Be 'CONFIG_INVALID'
        $info.ExitCode | Should -Be 2
        $info.Message | Should -BeLike ('*' + $envInfo.ConfigPath + ': ' + $Expected + '*')
    }

    It 'suggests the right case for a key' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "Server": {} }'
        (Get-ConfigError -Path $envInfo.ConfigPath -Mode test).Message | Should -Match 'Did you mean "server"'
    }

    It 'rejects <Path> = <Shown> naming the path and the expected value' -TestCases @(
        @{ Path = 'version'; Value = 2; Shown = '2'; Expected = 'the number 1' }
        @{ Path = 'server.url'; Value = 'http://syncora.example.test'; Shown = 'http to a remote host'; Expected = 'https://' }
        @{ Path = 'server.url'; Value = 'ftp://syncora.example.test'; Shown = 'ftp'; Expected = 'https://' }
        @{ Path = 'server.url'; Value = 'https://user:pw@syncora.example.test'; Shown = 'user info'; Expected = 'without user name' }
        @{ Path = 'server.url'; Value = 'https://syncora.example.test/?q=1'; Shown = 'a query'; Expected = 'query' }
        @{ Path = 'server.url'; Value = 'syncora.example.test'; Shown = 'no scheme'; Expected = 'https://' }
        @{ Path = 'server.timeoutSeconds'; Value = 4; Shown = '4'; Expected = 'from 5 to 600' }
        @{ Path = 'server.timeoutSeconds'; Value = 601; Shown = '601'; Expected = 'from 5 to 600' }
        @{ Path = 'server.timeoutSeconds'; Value = 7.5; Shown = '7.5'; Expected = 'whole number' }
        @{ Path = 'server.retries'; Value = 11; Shown = '11'; Expected = 'from 0 to 10' }
        @{ Path = 'server.retries'; Value = '3'; Shown = 'a string'; Expected = 'from 0 to 10' }
        @{ Path = 'server.proxy'; Value = 'socks5://proxy.example.test'; Shown = 'socks'; Expected = 'proxy URL' }
        @{ Path = 'sourceId'; Value = 'not-a-guid'; Shown = 'not a GUID'; Expected = 'a GUID' }
        @{ Path = 'window.fromServer'; Value = 'yes'; Shown = 'a string'; Expected = 'true or false' }
        @{ Path = 'window.pastDays'; Value = -1; Shown = '-1'; Expected = 'from 0 to 365' }
        @{ Path = 'window.pastDays'; Value = 366; Shown = '366'; Expected = 'from 0 to 365' }
        @{ Path = 'window.futureDays'; Value = 0; Shown = '0'; Expected = 'from 1 to 365' }
        @{ Path = 'outlook.calendars'; Value = @(); Shown = 'empty'; Expected = 'a list of 1 to 50' }
        @{ Path = 'outlook.calendars'; Value = 'default'; Shown = 'not a list'; Expected = 'a list of 1 to 50' }
        @{ Path = 'outlook.includeAllDay'; Value = 1; Shown = '1'; Expected = 'true or false' }
        @{ Path = 'outlook.includeAvailability'; Value = @('busy', 'away'); Shown = 'away'; Expected = 'outlook.includeAvailability[1]: expected one of "free"' }
        @{ Path = 'outlook.includeAvailability'; Value = @('busy', 'busy'); Shown = 'a duplicate'; Expected = 'no duplicate' }
        @{ Path = 'privacy.subject'; Value = 'generic'; Shown = 'generic'; Expected = 'one of "send", "omit"' }
        @{ Path = 'privacy.location'; Value = 'Send'; Shown = 'wrong case'; Expected = 'one of "send", "omit"' }
        @{ Path = 'privacy.privateEvents'; Value = 'hide'; Shown = 'hide'; Expected = '"availabilityOnly", "applyPolicy"' }
        @{ Path = 'privacy.stripLinksFromLocation'; Value = 'true'; Shown = 'a string'; Expected = 'true or false' }
        @{ Path = 'filters.excludeCategories'; Value = @(''); Shown = 'an empty name'; Expected = 'filters.excludeCategories[0]' }
        @{ Path = 'filters.excludeSubjectPatterns'; Value = @('ok', '(unclosed'); Shown = 'a bad regex'; Expected = 'filters.excludeSubjectPatterns[1]: expected a valid .NET regular expression' }
        @{ Path = 'limits.maxEvents'; Value = 0; Shown = '0'; Expected = 'from 1 to 3000' }
        @{ Path = 'limits.maxEvents'; Value = 3001; Shown = '3001'; Expected = 'from 1 to 3000' }
        @{ Path = 'logging.level'; Value = 'trace'; Shown = 'trace'; Expected = '"debug", "info", "warn", "error"' }
        @{ Path = 'logging.directory'; Value = 'relative-logs'; Shown = 'relative'; Expected = 'absolute directory' }
        @{ Path = 'logging.retentionDays'; Value = 0; Shown = '0'; Expected = 'from 1 to 365' }
        @{ Path = 'logging.maxFileMB'; Value = 101; Shown = '101'; Expected = 'from 1 to 100' }
        @{ Path = 'logging.console'; Value = 'sometimes'; Shown = 'sometimes'; Expected = '"auto", "always", "never"' }
        @{ Path = 'token.warnDaysBeforeExpiry'; Value = 91; Shown = '91'; Expected = 'from 0 to 90' }
        @{ Path = 'server'; Value = 'https://syncora.example.test'; Shown = 'not an object'; Expected = 'an object' }
    ) {
        $cfg = New-SyncoraTestConfig
        Set-ConfigValue -Config $cfg -Path $Path -Value $Value
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Code | Should -Be 'CONFIG_INVALID'
        $info.ExitCode | Should -Be 2
        $info.Message | Should -BeLike ('*' + $envInfo.ConfigPath + ': ' + $Path + '*')
        $info.Message.Contains($Expected) | Should -BeTrue -Because $info.Message
    }

    It 'limits pastDays + futureDays to 400' {
        $cfg = New-SyncoraTestConfig
        $cfg['window'] = [ordered]@{ pastDays = 200; futureDays = 201 }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Message | Should -Match 'window: expected pastDays \+ futureDays to be at most 400 \(found 401\)'
        $cfg['window'] = [ordered]@{ pastDays = 200; futureDays = 200 }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        { Get-SyncoraConfig -Path $envInfo.ConfigPath } | Should -Not -Throw
    }

    It 'reports every problem at once' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "server": { "url": "https://syncora.example.test", "retries": 99 }, "sourceId": "3f2504e0-4f89-11d3-9a0c-0305e82c3301", "privacy": { "location": "x" }, "extra": 1 }'
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Message | Should -Match '3 problem'
        $info.Message | Should -Match 'server\.retries'
        $info.Message | Should -Match 'privacy\.location'
        $info.Message | Should -Match 'extra: unknown key'
    }

    It 'never repeats a string value from the file' {
        $cfg = New-SyncoraTestConfig
        $cfg['privacy'] = [ordered]@{ location = 'LOCATION-MARKER-9c2e' }
        $cfg['filters'] = [ordered]@{ excludeSubjectPatterns = @('(SUBJECT-MARKER-7f3a') }
        $cfg['pat_TOKENMARKER0000'] = 'pat_TOKENMARKER0000'
        $cfg['server']['url'] = 'https://example.test/?t=pat_TOKENMARKER0000'
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Code | Should -Be 'CONFIG_INVALID'
        foreach ($marker in $PrivacyMarkers) { $info.Message | Should -Not -Match $marker }
        $info.Message | Should -Match 'privacy\.location'
        $info.Message | Should -Match 'filters\.excludeSubjectPatterns\[0\]'
    }

    It 'Test-SyncoraConfig returns the messages and accepts the defaults' {
        (Test-SyncoraConfig -Config (Get-SyncoraConfigDefault)).Count | Should -Be 0
        $bad = Get-SyncoraConfigDefault
        $bad['logging']['level'] = 'loud'
        $errors = Test-SyncoraConfig -Config $bad -Origin 'test'
        $errors.Count | Should -Be 1
        $errors[0] | Should -BeLike 'test: logging.level: expected one of*'
    }
}

Describe 'Precedence: parameters > environment > file > defaults' {
    BeforeEach {
        $envInfo = New-SyncoraTestEnvironment -Root $TestDrive
    }

    It 'resolves logging.level: file <File>, environment <Env>, parameter <Param> -> <Expected>' -TestCases @(
        @{ File = $null; Env = $null; Param = $null; Expected = 'info' }
        @{ File = 'warn'; Env = $null; Param = $null; Expected = 'warn' }
        @{ File = 'warn'; Env = 'error'; Param = $null; Expected = 'error' }
        @{ File = 'warn'; Env = 'error'; Param = 'debug'; Expected = 'debug' }
        @{ File = $null; Env = $null; Param = 'debug'; Expected = 'debug' }
    ) {
        $cfg = New-SyncoraTestConfig
        if ($File) { $cfg['logging'] = [ordered]@{ level = $File } }
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config $cfg
        [Environment]::SetEnvironmentVariable('SYNCORA_LOG_LEVEL', $Env)
        $overrides = @{}
        if ($Param) { $overrides['logging.level'] = $Param }
        (Get-SyncoraConfig -Path $envInfo.ConfigPath -Overrides $overrides)['logging']['level'] | Should -Be $Expected
    }

    It 'takes server.url and sourceId from the environment' {
        Write-SyncoraTestFile -Path $envInfo.ConfigPath -Text '{ "server": { "url": "https://file.example.test" }, "sourceId": "00000000-0000-0000-0000-000000000000" }'
        [Environment]::SetEnvironmentVariable('SYNCORA_SERVER_URL', 'https://env.example.test')
        [Environment]::SetEnvironmentVariable('SYNCORA_SOURCE_ID', 'a1b2c3d4-0000-4000-8000-000000000001')
        $c = Get-SyncoraConfig -Path $envInfo.ConfigPath
        $c['server']['url'] | Should -Be 'https://env.example.test'
        $c['sourceId'] | Should -Be 'a1b2c3d4-0000-4000-8000-000000000001'
    }

    It 'names the environment variable when its value is invalid' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        [Environment]::SetEnvironmentVariable('SYNCORA_LOG_LEVEL', 'loud')
        $info = Get-ConfigError -Path $envInfo.ConfigPath
        $info.Code | Should -Be 'CONFIG_INVALID'
        $info.Message | Should -Match 'environment variable SYNCORA_LOG_LEVEL: logging\.level: expected one of'
    }

    It 'names the parameter when an override is invalid' {
        Write-SyncoraTestConfig -Path $envInfo.ConfigPath -Config (New-SyncoraTestConfig)
        $info = Get-ConfigError -Path $envInfo.ConfigPath -Overrides @{ 'logging.level' = 'loud' }
        $info.Message | Should -Match 'parameter: logging\.level'
    }

    It 'resolves the file: -ConfigPath, then SYNCORA_CONFIG, then %APPDATA%\Syncora\config.json' {
        Resolve-SyncoraConfigPath -Path $null | Should -Be $envInfo.ConfigPath
        $fromEnv = [IO.Path]::Combine($envInfo.Base, 'env.json')
        [Environment]::SetEnvironmentVariable('SYNCORA_CONFIG', $fromEnv)
        Resolve-SyncoraConfigPath -Path $null | Should -Be $fromEnv
        $fromParam = [IO.Path]::Combine($envInfo.Base, 'param.json')
        Resolve-SyncoraConfigPath -Path $fromParam | Should -Be $fromParam
    }
}

Describe 'ConvertTo-SyncoraHashtable' {
    It 'converts a ConvertFrom-Json tree to ordered hashtables and arrays' {
        $json = '{ "b": 1, "a": { "list": [1, { "x": true }], "one": ["only"], "none": [], "nil": null } }'
        $h = ConvertTo-SyncoraHashtable -InputObject (ConvertFrom-Json -InputObject $json)
        $h | Should -BeOfType [System.Collections.Specialized.OrderedDictionary]
        @($h.Keys) | Should -Be @('b', 'a')
        $h['a']['list'][1]['x'] | Should -BeTrue
        , $h['a']['one'] | Should -BeOfType [object[]]
        $h['a']['one'].Count | Should -Be 1
        , $h['a']['none'] | Should -BeOfType [object[]]
        $h['a']['none'].Count | Should -Be 0
        $h['a']['nil'] | Should -BeNullOrEmpty
    }
}

Describe 'config.schema.json mirrors the validator' {
    BeforeAll {
        $schema = ConvertTo-SyncoraHashtable -InputObject (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $ConnectorRoot 'config.schema.json'))))

        function Compare-SpecNode {
            param($Spec, $Schema, [string]$Path)
            $problems = New-Object System.Collections.ArrayList
            switch ($Spec.Type) {
                'object' {
                    if ($Schema['additionalProperties'] -ne $false) { [void]$problems.Add("$Path additionalProperties") }
                    $specKeys = @($Spec.Properties.Keys)
                    $schemaKeys = @($Schema['properties'].Keys)
                    if (($specKeys -join ',') -cne ($schemaKeys -join ',')) { [void]$problems.Add("$Path keys: $($specKeys -join ',') vs $($schemaKeys -join ',')") }
                    foreach ($k in $specKeys) {
                        if ($Schema['properties'].Contains($k)) {
                            foreach ($p in (Compare-SpecNode -Spec $Spec.Properties[$k] -Schema $Schema['properties'][$k] -Path "$Path.$k")) { [void]$problems.Add($p) }
                        }
                    }
                }
                'integer' {
                    if ($Schema['type'] -ne 'integer' -or $Schema['minimum'] -ne $Spec.Minimum -or $Schema['maximum'] -ne $Spec.Maximum -or $Schema['default'] -ne $Spec.Default) { [void]$problems.Add("$Path integer") }
                }
                'boolean' {
                    if ($Schema['type'] -ne 'boolean' -or $Schema['default'] -ne $Spec.Default) { [void]$problems.Add("$Path boolean") }
                }
                'enum' {
                    if ((@($Schema['enum']) -join ',') -cne (@($Spec.Values) -join ',')) { [void]$problems.Add("$Path enum") }
                    if ($Spec.Contains('Default') -and $Schema['default'] -cne $Spec.Default) { [void]$problems.Add("$Path enum default") }
                }
                'const' {
                    if ($Schema['const'] -ne $Spec.Value) { [void]$problems.Add("$Path const") }
                }
                'string' {
                    $types = @($Schema['type'])
                    if ($types -notcontains 'string') { [void]$problems.Add("$Path string") }
                    $nullable = $Spec.Contains('Nullable') -and $Spec.Nullable
                    if ($nullable -ne ($types -contains 'null')) { [void]$problems.Add("$Path nullable") }
                    if ($Schema['minLength'] -ne $Spec.MinLength -or $Schema['maxLength'] -ne $Spec.MaxLength) { [void]$problems.Add("$Path length") }
                }
                'array' {
                    if ($Schema['type'] -ne 'array' -or $Schema['minItems'] -ne $Spec.MinItems -or $Schema['maxItems'] -ne $Spec.MaxItems) { [void]$problems.Add("$Path array") }
                    if ([bool]$Schema['uniqueItems'] -ne [bool]$Spec.Unique) { [void]$problems.Add("$Path uniqueItems") }
                    if ((@($Schema['default']) -join ',') -cne (@($Spec.Default) -join ',')) { [void]$problems.Add("$Path array default") }
                    foreach ($p in (Compare-SpecNode -Spec $Spec.Items -Schema $Schema['items'] -Path "$Path[]")) { [void]$problems.Add($p) }
                }
            }
            return , $problems.ToArray()
        }
    }

    It 'has the same keys, types, ranges, enums and defaults' {
        $problems = Compare-SpecNode -Spec $script:SyncoraConfigSpec -Schema $schema -Path '(root)'
        $problems | Should -BeNullOrEmpty
    }

    It 'is draft 2020-12' {
        $schema['$schema'] | Should -Be 'https://json-schema.org/draft/2020-12/schema'
    }
}
