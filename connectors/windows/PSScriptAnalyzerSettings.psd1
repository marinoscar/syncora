# PSScriptAnalyzer settings for the Syncora Windows connector.
# Default rules; CI fails on any Error. Nothing is excluded: a justified
# exception is a SuppressMessageAttribute on the one function it concerns.
@{
    Severity     = @('Error', 'Warning', 'Information')
    ExcludeRules = @()
}
