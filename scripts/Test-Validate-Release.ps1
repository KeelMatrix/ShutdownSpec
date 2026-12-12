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
    foreach ($final in @($initial, $patch)) {
        Assert-FailsWith 'unreleased content' (Invoke-Validator ($final.Replace('[Unreleased]', "[Unreleased]`n`n- Pending note."))) 'requires an empty [Unreleased] section'
        Assert-FailsWith 'planned heading' (Invoke-Validator ($final.Replace($heading, "## [$version] - Planned"))) 'still contains pre-release wording in its heading'
    }
    Assert-FailsWith 'empty patch' (Invoke-Validator ($patch.Replace($changed, '### Changed'))) 'has no release notes'
    Assert-FailsWith 'wrong tag' (Invoke-Validator $patch -Tag v0.0.1) 'does not match tag version'
    Assert-FailsWith 'missing release entry' (Invoke-Validator $previous) 'must contain exactly one level-two release heading'

    Write-Output 'Release validator regression self-test passed.'
}
finally {
    if (Test-Path -LiteralPath $testRoot -PathType Container) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
