# Daily backup of the hosted FinPilot database to files on this computer.
# Writes three dated dumps (schema, data of public, data of auth) to a folder OUTSIDE the repository and keeps the
# newest 14 sets. The files hold real financial data: never put them in git or share them.
# Needs: the project linked (npx supabase link) and the database password, either in the environment variable
# SUPABASE_DB_PASSWORD or in an encrypted file (only this Windows user on this computer can read it), created once with:
#   Read-Host 'Database password' -AsSecureString | Export-Clixml $env:USERPROFILE\.finpilot-db-secret.xml
# Usage: powershell -ExecutionPolicy Bypass -File scripts\backup-hosted.ps1 [-Folder <path>] [-Keep 14]
param(
  [string]$Folder = (Join-Path $env:USERPROFILE 'finpilot-backups'),
  [int]$Keep = 14
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$secretFile = Join-Path $env:USERPROFILE '.finpilot-db-secret.xml'
if (-not $env:SUPABASE_DB_PASSWORD -and (Test-Path $secretFile)) {
  $env:SUPABASE_DB_PASSWORD = [System.Net.NetworkCredential]::new('', (Import-Clixml $secretFile)).Password
}
if (-not $env:SUPABASE_DB_PASSWORD) { throw 'No database password: set SUPABASE_DB_PASSWORD or create the encrypted secret file (see the top of this script).' }
New-Item -ItemType Directory -Force $Folder | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$log = Join-Path $Folder 'backup.log'
Push-Location $repo
try {
  $parts = @(
    @{ name = 'schema'; args = @() },
    @{ name = 'data-public'; args = @('--data-only', '--use-copy', '-s', 'public') },
    @{ name = 'data-auth'; args = @('--data-only', '--use-copy', '-s', 'auth') }
  )
  foreach ($p in $parts) {
    $file = Join-Path $Folder "finpilot-$stamp-$($p.name).sql"
    & npx supabase db dump --remote -f $file @($p.args)
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $file) -or (Get-Item $file).Length -lt 200) {
      Remove-Item $file -ErrorAction SilentlyContinue
      throw "dump '$($p.name)' failed"
    }
  }
  Add-Content $log "$(Get-Date -Format s) ok $stamp"
} catch {
  Add-Content $log "$(Get-Date -Format s) FAILED $stamp $($_.Exception.Message)"
  throw
} finally { Pop-Location }

# Keep only the newest $Keep sets (a set shares one timestamp).
$stamps = Get-ChildItem $Folder -Filter 'finpilot-*-schema.sql' | Sort-Object Name -Descending |
  ForEach-Object { $_.Name -replace '^finpilot-(\d{8}-\d{6})-schema\.sql$', '$1' }
foreach ($old in ($stamps | Select-Object -Skip $Keep)) {
  Get-ChildItem $Folder -Filter "finpilot-$old-*.sql" | Remove-Item
}
Write-Output "Backup $stamp written to $Folder"
