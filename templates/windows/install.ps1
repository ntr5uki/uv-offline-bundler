[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$RootDir = $PSScriptRoot

function Read-BundleEnvironment {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "bundle.env not found: $Path"
    }

    $values = @{}
    foreach ($line in Get-Content -LiteralPath $Path) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split "=", 2
        if ($parts.Count -eq 2) {
            $values[$parts[0]] = $parts[1]
        }
    }
    return $values
}

function Assert-LastExitCode {
    param([Parameter(Mandatory = $true)][string]$Operation)
    if ($LASTEXITCODE -ne 0) {
        throw "$Operation failed with exit code $LASTEXITCODE"
    }
}

function Test-BundleHashes {
    param(
        [Parameter(Mandatory = $true)][string]$BaseDirectory,
        [Parameter(Mandatory = $true)][string]$ManifestPath
    )

    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw "SHA256SUMS not found: $ManifestPath"
    }

    foreach ($line in Get-Content -LiteralPath $ManifestPath) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -notmatch '^([0-9a-fA-F]{64})  (.+)$') {
            throw "Invalid SHA256SUMS line: $line"
        }
        $expected = $Matches[1].ToLowerInvariant()
        $relative = $Matches[2] -replace '^\./', ''
        $relative = $relative -replace '/', [IO.Path]::DirectorySeparatorChar
        $path = Join-Path -Path $BaseDirectory -ChildPath $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Bundle file is missing: $relative"
        }
        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            throw "SHA-256 mismatch: $relative"
        }
    }
}

$bundle = Read-BundleEnvironment -Path (Join-Path $RootDir "bundle.env")
$UvVersion = $bundle["UV_VERSION"]
$PythonVersion = $bundle["PYTHON_VERSION"]
$Target = $bundle["TARGET"]

if ($Target -ne "windows-x64") {
    throw "This bundle is not for Windows x64."
}
if ($UvVersion -notmatch '^\d+\.\d+\.\d+') {
    throw "Invalid uv version in bundle.env: $UvVersion"
}
if ($PythonVersion -notmatch '^\d+\.\d+\.\d+$') {
    throw "Invalid Python version in bundle.env: $PythonVersion"
}
if (-not [Environment]::Is64BitOperatingSystem) {
    throw "This bundle requires 64-bit Windows."
}

Write-Host "[1/5] Verifying bundle files..."
Test-BundleHashes -BaseDirectory $RootDir -ManifestPath (Join-Path $RootDir "SHA256SUMS")

$BinDir = Join-Path $env:USERPROFILE ".local\bin"
$PayloadUv = Join-Path $RootDir "payload\uv"
New-Item -Path $BinDir -ItemType Directory -Force | Out-Null

Write-Host "[2/5] Installing uv $UvVersion into $BinDir..."
$backupDir = $null
foreach ($source in Get-ChildItem -LiteralPath $PayloadUv -Filter "*.exe" -File) {
    $destination = Join-Path $BinDir $source.Name
    if (Test-Path -LiteralPath $destination -PathType Leaf) {
        $oldHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
        $newHash = (Get-FileHash -LiteralPath $source.FullName -Algorithm SHA256).Hash
        if ($oldHash -ne $newHash) {
            if ($null -eq $backupDir) {
                $backupDir = Join-Path $BinDir (".uv-offline-backup-" + (Get-Date -Format "yyyyMMddHHmmss"))
                New-Item -Path $backupDir -ItemType Directory -Force | Out-Null
            }
            Copy-Item -LiteralPath $destination -Destination (Join-Path $backupDir $source.Name) -Force
        }
    }
    Copy-Item -LiteralPath $source.FullName -Destination $destination -Force
}

$UvBin = Join-Path $BinDir "uv.exe"
if (-not (Test-Path -LiteralPath $UvBin -PathType Leaf)) {
    throw "uv.exe was not installed."
}

$uvVersionOutput = & $UvBin --version
Assert-LastExitCode -Operation "uv version check"
$actualUvVersion = ($uvVersionOutput | Select-Object -First 1) -replace '^uv\s+', '' -replace '\s+\(.*$', ''
if ($actualUvVersion -ne $UvVersion) {
    throw "Installed uv version is $actualUvVersion, expected $UvVersion"
}

$MirrorDir = Join-Path $RootDir "payload\python-build-standalone\releases\download"
if (-not (Test-Path -LiteralPath $MirrorDir -PathType Container)) {
    throw "Python mirror directory is missing: $MirrorDir"
}
$MirrorUrl = ([Uri]$MirrorDir).AbsoluteUri.TrimEnd('/')

Write-Host "[3/5] Installing uv-managed CPython $PythonVersion from the local bundle..."
& $UvBin python install $PythonVersion --mirror $MirrorUrl
Assert-LastExitCode -Operation "uv python install"

Write-Host "[4/5] Updating the user shell PATH..."
& $UvBin python update-shell
if ($LASTEXITCODE -ne 0) {
    Write-Warning "Could not update PATH automatically. Add $BinDir to the user PATH manually."
}
$env:PATH = "$BinDir;$env:PATH"

Write-Host "[5/5] Verifying the managed Python installation..."
$pythonFindOutput = & $UvBin python find $PythonVersion --managed-python
Assert-LastExitCode -Operation "uv python find"
$PythonBin = $pythonFindOutput | Select-Object -First 1
if (-not (Test-Path -LiteralPath $PythonBin -PathType Leaf)) {
    throw "uv could not find the installed managed Python: $PythonBin"
}
$pythonVersionOutput = & $PythonBin -c "import platform; print(platform.python_version())"
Assert-LastExitCode -Operation "Python version check"
$actualPythonVersion = $pythonVersionOutput | Select-Object -First 1
if ($actualPythonVersion -ne $PythonVersion) {
    throw "Installed Python version is $actualPythonVersion, expected $PythonVersion"
}

Write-Host ""
Write-Host "Installation completed successfully." -ForegroundColor Green
Write-Host "uv: uv $actualUvVersion"
Write-Host "Python: $actualPythonVersion ($PythonBin)"
Write-Host "Open a new terminal, then run: uv --version"
if ($null -ne $backupDir) {
    Write-Host "Previous uv executables were backed up to: $backupDir"
}
