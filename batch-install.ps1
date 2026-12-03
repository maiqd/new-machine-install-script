#Requires -RunAsAdministrator
param(
    [ValidateSet('Winget', 'Chocolatey')]
    [string]$Manager = 'Winget',
    [switch]$InstallChocolatey,
    [bool]$installChoco = $false,
    [switch]$SkipPrompt
)

$ErrorActionPreference = 'Continue'
$failed = [System.Collections.Generic.List[string]]::new()
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$catalogPath = Join-Path $scriptDir 'apps.json'

if ($installChoco) {
    $Manager = 'Chocolatey'
    $InstallChocolatey = $true
}

function Write-Step {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Cyan
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Import-ChocolateyProfile {
    $profilePath = Join-Path $env:ChocolateyInstall 'helpers\chocolateyProfile.psm1'
    if (-not (Test-Path $profilePath)) {
        $profilePath = 'C:\ProgramData\chocolatey\helpers\chocolateyProfile.psm1'
    }
    if (-not (Test-Path $profilePath)) {
        return $false
    }

    Import-Module $profilePath -Force
    return $true
}

function Install-ChocolateyBootstrap {
    Write-Step 'Installing Chocolatey...'
    Set-ExecutionPolicy Bypass -Scope Process -Force
    [System.Net.ServicePointManager]::SecurityProtocol =
        [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
    Invoke-Expression ((New-Object System.Net.WebClient).DownloadString(
        'https://community.chocolatey.org/install.ps1'))

    if (-not (Import-ChocolateyProfile)) {
        throw 'Chocolatey installed but chocolateyProfile.psm1 was not found.'
    }

    refreshenv | Out-Null
    Write-Step 'Finished installing Chocolatey.'
}

function Get-CatalogApps {
    if (-not (Test-Path $catalogPath)) {
        throw "Catalog not found: $catalogPath"
    }

    $catalog = Get-Content -Raw -Path $catalogPath | ConvertFrom-Json
    if (-not $catalog.apps) {
        throw 'Catalog apps list is empty.'
    }

    return @($catalog.apps)
}

function Get-PlatformApps {
    param(
        [object[]]$Apps,
        [string]$PackageManager
    )

    if ($PackageManager -eq 'Chocolatey') {
        return @($Apps | Where-Object { $_.choco -or $_.run })
    }

    return @($Apps | Where-Object { $_.winget -or $_.run })
}

function Select-AppsInteractively {
    param([object[]]$Apps)

    if ($Apps.Count -eq 0) {
        return @()
    }

    $selected = [bool[]]::new($Apps.Count)
    for ($i = 0; $i -lt $Apps.Count; $i++) {
        $selected[$i] = $true
    }
    $index = 0
    $windowTop = 0
    $headerLines = 4
    $cancelled = $false
    $confirmed = $false

    [Console]::CursorVisible = $false
    try {
        while (-not $confirmed -and -not $cancelled) {
            $windowHeight = [Math]::Max(5, [Console]::WindowHeight - $headerLines - 2)
            if ($index -lt $windowTop) {
                $windowTop = $index
            }
            if ($index -ge ($windowTop + $windowHeight)) {
                $windowTop = $index - $windowHeight + 1
            }

            Clear-Host
            Write-Host 'Select apps to install'
            Write-Host 'Up/Down move  Space toggle  A all  N none  Enter confirm  Q cancel'
            Write-Host ''

            $windowBottom = [Math]::Min($Apps.Count - 1, $windowTop + $windowHeight - 1)
            for ($i = $windowTop; $i -le $windowBottom; $i++) {
                $marker = if ($selected[$i]) { '[x]' } else { '[ ]' }
                $cursor = if ($i -eq $index) { '>' } else { ' ' }
                $line = "{0} {1} {2}" -f $cursor, $marker, $Apps[$i].name
                if ($i -eq $index) {
                    Write-Host $line -ForegroundColor Cyan
                }
                else {
                    Write-Host $line
                }
            }

            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                ([ConsoleKey]::UpArrow) {
                    if ($index -gt 0) { $index-- }
                }
                ([ConsoleKey]::DownArrow) {
                    if ($index -lt ($Apps.Count - 1)) { $index++ }
                }
                ([ConsoleKey]::Spacebar) {
                    $selected[$index] = -not $selected[$index]
                }
                ([ConsoleKey]::A) {
                    for ($i = 0; $i -lt $selected.Length; $i++) { $selected[$i] = $true }
                }
                ([ConsoleKey]::N) {
                    for ($i = 0; $i -lt $selected.Length; $i++) { $selected[$i] = $false }
                }
                ([ConsoleKey]::Enter) {
                    $confirmed = $true
                }
                ([ConsoleKey]::Q) {
                    $cancelled = $true
                }
                ([ConsoleKey]::Escape) {
                    $cancelled = $true
                }
            }
        }
    }
    finally {
        [Console]::CursorVisible = $true
        Clear-Host
    }

    if ($cancelled) {
        return $null
    }

    $result = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $Apps.Count; $i++) {
        if ($selected[$i]) {
            $result.Add($Apps[$i])
        }
    }

    return , $result.ToArray()
}

function Invoke-RunStep {
    param($App)

    Write-Step "Running: $($App.name) ($($App.run))"
    $parts = @($App.run -split '\s+')
    $exe = $parts[0]
    $argList = @()
    if ($parts.Count -gt 1) {
        $argList = $parts[1..($parts.Count - 1)]
    }

    & $exe @argList

    if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
        $failed.Add($App.name)
        Write-Host "Failed: $($App.name)" -ForegroundColor Red
        return
    }

    if ($App.name -eq 'WSL') {
        Write-Host 'WSL install started. A reboot may be required before Docker Desktop works.' -ForegroundColor Yellow
    }
}

function Install-WingetPackages {
    param([object[]]$Packages)

    if ($Packages.Count -eq 0) {
        return
    }

    $importPackages = @()
    foreach ($pkg in $Packages) {
        if (-not $pkg.winget) {
            Write-Host "Skipping $($pkg.name): no winget id." -ForegroundColor Yellow
            continue
        }

        $entry = [ordered]@{ PackageIdentifier = [string]$pkg.winget }
        if ($pkg.wingetCustom) {
            $entry.InitialCustomSwitches = [string]$pkg.wingetCustom
        }
        $importPackages += [pscustomobject]$entry
    }

    if ($importPackages.Count -eq 0) {
        return
    }

    $importObject = [ordered]@{
        '$schema' = 'https://aka.ms/winget-packages.schema.2.0.json'
        Sources   = @(
            [ordered]@{
                SourceDetails = [ordered]@{
                    Argument   = 'https://cdn.winget.microsoft.com/cache'
                    Identifier = 'Microsoft.Winget.Source_8wekyb3d8bbwe'
                    Name       = 'winget'
                    Type       = 'Microsoft.PreIndexed.Package'
                }
                Packages = $importPackages
            }
        )
    }

    $tempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winget-import-{0}.json" -f [guid]::NewGuid())
    ($importObject | ConvertTo-Json -Depth 8) | Set-Content -Path $tempFile -Encoding UTF8

    Write-Step ("Installing {0} package(s) with winget import..." -f $importPackages.Count)
    & winget import `
        --import-file $tempFile `
        --ignore-unavailable `
        --ignore-versions `
        --no-upgrade `
        --accept-package-agreements `
        --accept-source-agreements `
        --disable-interactivity
    $importExit = $LASTEXITCODE
    Remove-Item -Path $tempFile -Force -ErrorAction SilentlyContinue

    if ($importExit -eq 0) {
        return
    }

    Write-Host 'winget import reported failures. Checking packages individually...' -ForegroundColor Yellow
    foreach ($pkg in $Packages) {
        if (-not $pkg.winget) {
            continue
        }

        $args = @(
            'install',
            '--id', [string]$pkg.winget,
            '--exact',
            '--accept-package-agreements',
            '--accept-source-agreements',
            '--disable-interactivity',
            '--no-upgrade'
        )
        if ($pkg.wingetCustom) {
            $args += @('--custom', [string]$pkg.wingetCustom)
        }

        Write-Step "winget install $($pkg.name) ($($pkg.winget))"
        & winget @args
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
            $failed.Add($pkg.name)
            Write-Host "Failed: $($pkg.name)" -ForegroundColor Red
        }
    }
}

function Install-ChocolateyPackages {
    param([object[]]$Packages)

    if ($Packages.Count -eq 0) {
        return
    }

    $chocoPackages = @($Packages | Where-Object { $_.choco })
    if ($chocoPackages.Count -eq 0) {
        return
    }

    $hasParams = @($chocoPackages | Where-Object { $_.chocoParams }).Count -gt 0
    if ($hasParams) {
        $configPath = Join-Path ([System.IO.Path]::GetTempPath()) ("choco-packages-{0}.config" -f [guid]::NewGuid())
        $sb = [System.Text.StringBuilder]::new()
        [void]$sb.AppendLine('<?xml version="1.0" encoding="utf-8"?>')
        [void]$sb.AppendLine('<packages>')
        foreach ($pkg in $chocoPackages) {
            if ($pkg.chocoParams) {
                $paramsXml = [System.Security.SecurityElement]::Escape([string]$pkg.chocoParams)
                [void]$sb.AppendLine(("  <package id=`"{0}`" packageParameters=`"{1}`" />" -f $pkg.choco, $paramsXml))
            }
            else {
                [void]$sb.AppendLine(("  <package id=`"{0}`" />" -f $pkg.choco))
            }
        }
        [void]$sb.AppendLine('</packages>')
        Set-Content -Path $configPath -Value $sb.ToString() -Encoding UTF8

        Write-Step ("Installing {0} package(s) with Chocolatey packages.config..." -f $chocoPackages.Count)
        & choco install $configPath -y
        $exitCode = $LASTEXITCODE
        Remove-Item -Path $configPath -Force -ErrorAction SilentlyContinue

        if ($exitCode -eq 0) {
            return
        }

        Write-Host 'Chocolatey batch install reported failures. Checking packages individually...' -ForegroundColor Yellow
        foreach ($pkg in $chocoPackages) {
            Write-Step "choco install $($pkg.name) ($($pkg.choco))"
            if ($pkg.chocoParams) {
                & choco install $pkg.choco --params $pkg.chocoParams -y
            }
            else {
                & choco install $pkg.choco -y
            }

            if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
                $failed.Add($pkg.name)
                Write-Host "Failed: $($pkg.name)" -ForegroundColor Red
            }
        }
        return
    }

    $ids = @($chocoPackages | ForEach-Object { [string]$_.choco })
    Write-Step ("Installing {0} package(s) with Chocolatey..." -f $ids.Count)
    & choco install @ids -y
    if ($LASTEXITCODE -eq 0) {
        return
    }

    Write-Host 'Chocolatey batch install reported failures. Checking packages individually...' -ForegroundColor Yellow
    foreach ($pkg in $chocoPackages) {
        Write-Step "choco install $($pkg.name) ($($pkg.choco))"
        & choco install $pkg.choco -y
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
            $failed.Add($pkg.name)
            Write-Host "Failed: $($pkg.name)" -ForegroundColor Red
        }
    }
}

function Invoke-PackageSegment {
    param([object[]]$Packages)

    if ($Manager -eq 'Winget') {
        Install-WingetPackages -Packages $Packages
        return
    }

    Install-ChocolateyPackages -Packages $Packages
}

if (-not (Test-IsAdmin)) {
    Write-Error 'Run this script in an elevated (Administrator) PowerShell session.'
    exit 1
}

$apps = Get-CatalogApps

if ($Manager -eq 'Chocolatey') {
    if ($InstallChocolatey) {
        Install-ChocolateyBootstrap
    }

    if (-not (Get-Command choco -ErrorAction SilentlyContinue)) {
        if (-not (Import-ChocolateyProfile)) {
            Write-Error 'Chocolatey is not available. Re-run with -Manager Chocolatey -InstallChocolatey.'
            exit 1
        }
    }

    if (-not (Get-Command choco -ErrorAction SilentlyContinue)) {
        Write-Error 'Chocolatey is not available. Re-run with -Manager Chocolatey -InstallChocolatey.'
        exit 1
    }

    $chocoVersion = & choco --version
    Write-Host "Using Chocolatey version: $chocoVersion"
}
else {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Error 'winget is not available. Install App Installer from the Microsoft Store, or use -Manager Chocolatey.'
        exit 1
    }

    $wingetVersion = (& winget --version) 2>$null
    Write-Host "Using winget version: $wingetVersion"
}

$apps = Get-PlatformApps -Apps $apps -PackageManager $Manager
if ($apps.Count -eq 0) {
    Write-Host 'No apps available for this package manager.'
    exit 0
}

if (-not $SkipPrompt) {
    $apps = Select-AppsInteractively -Apps $apps
    if ($null -eq $apps) {
        Write-Host 'Cancelled. No apps installed.'
        exit 0
    }

    if ($apps.Count -eq 0) {
        Write-Host 'No apps selected. Nothing to install.'
        exit 0
    }
}

Write-Host ("Installing {0} selected app(s)..." -f $apps.Count)

$segment = [System.Collections.Generic.List[object]]::new()
foreach ($app in $apps) {
    if ($app.run) {
        Invoke-PackageSegment -Packages $segment.ToArray()
        $segment.Clear()
        Invoke-RunStep -App $app
        continue
    }

    $segment.Add($app)
}

Invoke-PackageSegment -Packages $segment.ToArray()

if ($Manager -eq 'Chocolatey' -and (Get-Command refreshenv -ErrorAction SilentlyContinue)) {
    Write-Step 'Refreshing environment variables...'
    refreshenv | Out-Null
}

if ($failed.Count -gt 0) {
    Write-Host ''
    Write-Host 'Failed installs:' -ForegroundColor Red
    $failed | Sort-Object -Unique | ForEach-Object { Write-Host " - $_" -ForegroundColor Red }
    exit 1
}

Write-Host ''
Write-Host 'All installs completed.' -ForegroundColor Green
exit 0
