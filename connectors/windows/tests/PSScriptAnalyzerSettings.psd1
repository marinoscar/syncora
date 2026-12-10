# PSScriptAnalyzer settings for the Pester tests (the connector's own scripts
# use ../PSScriptAnalyzerSettings.psd1, with no exclusion).
@{
    Severity     = @('Error', 'Warning', 'Information')
    ExcludeRules = @(
        # Variables set in BeforeAll/BeforeEach and read in It blocks are
        # reported as unused: a known false positive with Pester's scoping.
        'PSUseDeclaredVarsMoreThanAssignments',
        # Test helpers (New-TestRun, Start-SyncoraMutexHolder ...) build fixtures
        # in temporary folders; -WhatIf has no meaning for them.
        'PSUseShouldProcessForStateChangingFunctions'
    )
}
