param(
    [string]$ProjectRoot = "d:\Projects\gst-compliance",
    [string]$BackupRoot  = "D:\Backups\gst-compliance",
    [int]$RetainDays     = 30
)

$ErrorActionPreference = "Stop"
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$dest = Join-Path $BackupRoot $timestamp

New-Item -ItemType Directory -Path $dest -Force | Out-Null

# 1. Copy all Git-tracked SQL and docs
Copy-Item -Path (Join-Path $ProjectRoot "database") -Destination (Join-Path $dest "database") -Recurse -Force
Copy-Item -Path (Join-Path $ProjectRoot "docs") -Destination (Join-Path $dest "docs") -Recurse -Force

# 2. Optional full data dump if pg_dump + SUPABASE_DB_URL are configured
$pgDump = Get-Command pg_dump -ErrorAction SilentlyContinue
if ($pgDump -and $env:SUPABASE_DB_URL) {
    $dumpFile = Join-Path $dest "public_schema_dump.sql"
    & pg_dump $env:SUPABASE_DB_URL --schema=public --no-owner --no-privileges --file=$dumpFile
    if ($LASTEXITCODE -ne 0) {
        throw "pg_dump failed with exit code $LASTEXITCODE"
    }
    Write-Output "Database dump written to $dumpFile"
} else {
    $note = "pg_dump or SUPABASE_DB_URL not set; backed up SQL definitions and docs only."
    Set-Content -Path (Join-Path $dest "BACKUP_INFO.txt") -Value $note
    Write-Output $note
}

# 3. Prune backups older than RetainDays
$cutoff = (Get-Date).AddDays(-$RetainDays)
Get-ChildItem -Path $BackupRoot -Directory | Where-Object { $_.LastWriteTime -lt $cutoff } | ForEach-Object {
    Remove-Item -Path $_.FullName -Recurse -Force
    Write-Output "Pruned old backup: $($_.FullName)"
}

Write-Output "Backup complete: $dest"

