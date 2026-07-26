[CmdletBinding()]
param(
    [switch]$SkipDatabaseSetup
)

$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

if (-not (Test-Path ".env")) {
    Copy-Item ".env.example" ".env"
    Write-Host "Created .env from .env.example."
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker was not found. Install Docker Desktop and try again."
}

if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
    throw "npm was not found. Install Node.js 20 or newer and try again."
}

docker info *> $null
if ($LASTEXITCODE -ne 0) {
    $dockerDesktop = Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"
    if (-not (Test-Path $dockerDesktop)) {
        throw "Docker Desktop is not running and could not be found at '$dockerDesktop'."
    }

    Write-Host "Starting Docker Desktop..."
    Start-Process -FilePath $dockerDesktop

    $ready = $false
    for ($attempt = 1; $attempt -le 60; $attempt++) {
        Start-Sleep -Seconds 2
        docker info *> $null
        if ($LASTEXITCODE -eq 0) {
            $ready = $true
            break
        }
    }

    if (-not $ready) {
        throw "Docker Desktop did not become ready within 120 seconds."
    }
}

Write-Host "Starting PostgreSQL..."
& docker compose up -d postgres
if ($LASTEXITCODE -ne 0) {
    throw "PostgreSQL failed to start."
}

if (-not $SkipDatabaseSetup) {
    Write-Host "Generating the Prisma client..."
    & npm.cmd run db:generate
    if ($LASTEXITCODE -ne 0) { throw "Prisma client generation failed." }

    Write-Host "Applying database migrations..."
    & npm.cmd run db:migrate
    if ($LASTEXITCODE -ne 0) { throw "Database migration failed." }

    Write-Host "Seeding demo data..."
    & npm.cmd run db:seed
    if ($LASTEXITCODE -ne 0) { throw "Database seed failed." }
}

Write-Host "Starting the API at http://localhost:3333/api/v1"
Write-Host "Press Ctrl+C to stop the API. PostgreSQL will remain running."
& npm.cmd run serve
