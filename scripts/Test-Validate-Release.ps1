[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../build/Invoke-NestedPwsh.ps1')
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$launchGuard = Join-Path $repositoryRoot 'build/Test-NestedPwshLaunch.ps1'
& $launchGuard -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'Nested PowerShell launch guard self-test failed.' }
& $launchGuard
if ($LASTEXITCODE -ne 0) { throw 'Nested PowerShell launch guard failed.' }

function Invoke-Validator([string]$Changelog, [string]$Tag = "v$version") {
    Set-Content -LiteralPath (Join-Path $testRoot 'CHANGELOG.md') -Value $Changelog -Encoding UTF8
    $outputLines = Invoke-NestedPwsh -NoProfile -File $validatorPath -Tag $Tag -RepositoryRoot $testRoot 2>&1
    $exitCode = $LASTEXITCODE
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output = ($outputLines | Out-String).Trim()
    }
}

function Assert-Pass([string]$Name, [pscustomobject]$Result) {
    if ($Result.ExitCode -ne 0) {
        throw "$Name should pass but exited $($Result.ExitCode): $($Result.Output)"
    }
}

function Assert-FailsWith([string]$Name, [pscustomobject]$Result, [string]$ExpectedText) {
    if ($Result.ExitCode -eq 0) {
        throw "$Name should fail closed but passed: $($Result.Output)"
    }
    foreach ($expectedToken in ($ExpectedText -split '\s+')) {
        if (-not $Result.Output.Contains($expectedToken)) {
            throw "$Name failed with unexpected output. Expected '$ExpectedText', got: $($Result.Output)"
        }
    }
}

$sourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$validatorPath = Join-Path $PSScriptRoot 'Validate-Release.ps1'
$temporaryParent = [IO.Path]::GetTempPath()
$testRoot = Join-Path $temporaryParent "shutdownspec-release-validator-$([Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force -Path $testRoot | Out-Null

try {
    New-Item -ItemType Directory -Path (Join-Path $testRoot 'src/KeelMatrix.ShutdownSpec') | Out-Null
    foreach ($relativePath in @(
        'Directory.Build.props',
        'Directory.Packages.props',
        'README.md',
        'src/KeelMatrix.ShutdownSpec/README.md',
        'src/KeelMatrix.ShutdownSpec/KeelMatrix.ShutdownSpec.csproj'
    )) {
        [IO.File]::Copy((Join-Path $sourceRoot $relativePath), (Join-Path $testRoot $relativePath))
    }

    $version = ([xml](Get-Content -Raw (Join-Path $testRoot 'Directory.Build.props'))).Project.PropertyGroup.Version
    $heading = "## [$version] - 2026-09-24"
    $added = "### Added`n`n- Provides shutdown contracts."
    $initial = "## [Unreleased]`n`n$heading`n`n$added"
    Assert-Pass 'initial release' (Invoke-Validator $initial)
    Assert-FailsWith 'initial release changes' (Invoke-Validator ($initial.Replace('### Added', '### Changed'))) 'must contain only an Added section'
    Assert-FailsWith 'remediation wording' (Invoke-Validator ($initial.Replace('Provides shutdown contracts.', 'Fixed a bug.'))) 'contains remediation-history wording'

    $previous = "## [0.0.1] - 2026-09-23`n`n$added"
    $changed = "### Changed`n`n- Raises the minimum hosting version."
    $patch = "## [Unreleased]`n`n$heading`n`n$changed`n`n$previous"
    Assert-Pass 'subsequent release' (Invoke-Validator $patch)
    $fixed = "### Fixed`n`n- Fixed **shutdown** reporting for hosted services."
    Assert-Pass 'subsequent fix' (Invoke-Validator ($patch.Replace($changed, $fixed)))
    Assert-Pass 'multiple categories' (Invoke-Validator ($patch.Replace($changed, "$changed`n`n$fixed")))
    foreach ($final in @($initial, $patch)) {
        Assert-FailsWith 'unreleased content' (Invoke-Validator ($final.Replace('[Unreleased]', "[Unreleased]`n`n- Pending note."))) 'requires an empty [Unreleased] section'
        Assert-FailsWith 'planned heading' (Invoke-Validator ($final.Replace($heading, "## [$version] - Planned"))) 'still contains pre-release wording in its heading'
    }
    Assert-FailsWith 'empty patch' (Invoke-Validator ($patch.Replace($changed, '### Changed'))) 'has no release notes'
    Assert-FailsWith 'wrong tag' (Invoke-Validator $patch -Tag v0.0.1) 'does not match tag version'
    Assert-FailsWith 'missing release entry' (Invoke-Validator $previous) 'must contain exactly one level-two release heading'

    foreach ($duplicate in @(
        "## [$version] - Planned", "## **[$version]** - 2026-09-24", "  ## _[$version]_ - 2026-09-24",
        "## [$version](https://example.com) - 2026-09-24", "## [v$version] - 2026-09-24"
    )) {
        $repeated = $patch.Replace($heading, "$heading`n`n$fixed`n`n$duplicate")
        Assert-FailsWith "duplicate $duplicate" (Invoke-Validator $repeated) 'must contain exactly one level-two release heading'
    }
    foreach ($date in @('', '2026-09-24 2026-09-25')) {
        Assert-FailsWith "date '$date'" (Invoke-Validator ($patch.Replace('2026-09-24', $date))) 'exactly one ISO release date'
    }
    Assert-FailsWith 'invalid date' (Invoke-Validator ($patch.Replace('2026-09-24', '2026-02-29'))) 'is invalid'
    Assert-FailsWith 'future date' (Invoke-Validator ($patch.Replace('2026-09-24', '9999-12-31'))) 'in the future'

    foreach ($empty in @(
        '-', '- ...', '- &nbsp;', '<!-- awaiting notes -->', "<!--`n- Hidden text.`n-->",
        '[ref]: https://example.com', '<span hidden>Hidden note</span>'
    )) {
        $notes = $patch.Replace($changed, "### Changed`n`n$empty")
        Assert-FailsWith "empty note '$empty'" (Invoke-Validator $notes) 'has no release notes'
    }
    foreach ($unfinished in @(
        '- Not yet released.', '- Not released.', '- Not yet published.', "- Not yet`npublished.",
        '- **Unre**leased', '- Not-yet-released', '- Do not publish.', '- TODO', '- TBD', '- None', '- **N/A**', '- No changes.'
    )) {
        $notes = $patch.Replace($changed, "### Changed`n`n$unfinished")
        Assert-FailsWith "unfinished note '$unfinished'" (Invoke-Validator $notes) 'contains pre-release wording'
    }
    foreach ($hold in @('**DO NOT RELEASE**', "**Do not**`n_publish_.", 'On hold', 'HOLD: awaiting approval', '- TODO: add details')) {
        $notes = $patch.Replace($changed, "$changed`n`n$hold")
        Assert-FailsWith "hold beside real notes '$hold'" (Invoke-Validator $notes) 'contains pre-release wording'
    }

    Write-Output 'Release validator regression self-test passed.'
}
finally {
    if (Test-Path -LiteralPath $testRoot -PathType Container) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
