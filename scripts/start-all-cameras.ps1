[CmdletBinding()]
param(
    [string]$ConfigPath
)

$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot "cameras.json"
} elseif (-not [System.IO.Path]::IsPathRooted($ConfigPath)) {
    $ConfigPath = Join-Path $projectRoot $ConfigPath
}

function Import-DotEnv {
    param([string]$Path)

    if (-not (Test-Path $Path)) {
        throw "Environment file not found: $Path"
    }

    foreach ($line in Get-Content $Path) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith("#")) { continue }

        $parts = $trimmed.Split("=", 2)
        if ($parts.Count -eq 2) {
            [Environment]::SetEnvironmentVariable(
                $parts[0].Trim(),
                $parts[1].Trim(),
                "Process"
            )
        }
    }
}

Import-DotEnv (Join-Path $projectRoot ".env")

if (-not (Test-Path $ConfigPath)) {
    throw "Camera configuration not found: $ConfigPath"
}

$pythonPath = Join-Path $projectRoot ".venv\Scripts\python.exe"
if (-not (Test-Path $pythonPath)) {
    throw "Python virtual environment not found. Run: python -m venv .venv"
}

$cameras = @(Get-Content $ConfigPath -Raw | ConvertFrom-Json)
if ($cameras.Count -eq 0) {
    throw "No cameras are configured in $ConfigPath"
}

$apiBaseUrl = if ($env:VISION_API_URL) {
    $env:VISION_API_URL.TrimEnd("/")
} else {
    "http://localhost:3333/api/v1"
}

if (-not $env:CAMERA_API_KEY -or $env:CAMERA_API_KEY.Length -lt 16) {
    throw "CAMERA_API_KEY must be set in .env and contain at least 16 characters."
}

try {
    Invoke-RestMethod -Uri "$apiBaseUrl/health" -TimeoutSec 5 | Out-Null
} catch {
    throw "The API is not reachable at $apiBaseUrl. Run scripts\start-backend.ps1 first."
}

foreach ($camera in $cameras) {
    if ($null -eq $camera.index -or -not $camera.cameraId -or -not $camera.storeId) {
        throw "Every camera requires index, cameraId, and storeId values."
    }

    try {
        Invoke-RestMethod `
            -Uri "$apiBaseUrl/cameras/$($camera.cameraId)" `
            -TimeoutSec 5 | Out-Null
    } catch {
        if ($_.Exception.Response.StatusCode.value__ -ne 404) {
            throw
        }

        $cameraBody = @{
            cameraId = $camera.cameraId
            storeId = $camera.storeId
            name = if ($camera.name) { $camera.name } else { $camera.cameraId }
            location = if ($camera.location) { $camera.location } else { "Camera $($camera.index)" }
            directionMode = if ($camera.directionMode) {
                $camera.directionMode
            } else {
                "TOP_TO_BOTTOM_ENTRY"
            }
            apiKey = $env:CAMERA_API_KEY
        } | ConvertTo-Json

        Write-Host "Registering camera $($camera.cameraId)..."
        Invoke-RestMethod `
            -Method Post `
            -Uri "$apiBaseUrl/cameras" `
            -ContentType "application/json" `
            -Body $cameraBody | Out-Null
    }

    [Environment]::SetEnvironmentVariable(
        "CAMERA_INDEX",
        [string]$camera.index,
        "Process"
    )
    [Environment]::SetEnvironmentVariable(
        "CAMERA_ID",
        [string]$camera.cameraId,
        "Process"
    )
    [Environment]::SetEnvironmentVariable(
        "STORE_ID",
        [string]$camera.storeId,
        "Process"
    )
    [Environment]::SetEnvironmentVariable(
        "VISION_API_URL",
        $apiBaseUrl,
        "Process"
    )

    Write-Host "Starting camera $($camera.cameraId) on device index $($camera.index)..."
    Start-Process `
        -FilePath $pythonPath `
        -ArgumentList "people_counter.py" `
        -WorkingDirectory $projectRoot
}

Write-Host "Started $($cameras.Count) camera process(es)."
