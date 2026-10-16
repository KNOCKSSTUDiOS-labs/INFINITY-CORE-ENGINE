#!/usr/bin/env pwsh
<#
scan-secrets.ps1

Recursively scan a repo (or directory) for CNAMEs, hostnames, IPs, nameservers,
emails and common secret patterns. Writes results into ./scan-results by default.

Usage:
  pwsh ./scan-secrets.ps1
  pwsh ./scan-secrets.ps1 -Path "C:\path\to\repo" -OutDir "C:\results"

Requirements:
  - PowerShell (Windows PowerShell or PowerShell Core)
  - Optional: ripgrep (rg) for faster searching. Falls back to native Select-String if rg missing.
#>

param(
  [string]$Path = ".",
  [string]$OutDir = ".\scan-results"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Patterns (use single-quoted strings to avoid quoting issues)
$patterns = @(
  'hollywoodimaging\.studio',
  '\bCNAME\b',
  '47\.33\.68\.128',
  'lara\.ns\.cloudfare\.com',
  'rick\.ns\.cloudfare\.com',
  'VITE_[A-Z0-9_]+',
  'SESSION_SECRET',
  'BEGIN RSA PRIVATE KEY',
  '-----BEGIN PRIVATE KEY-----',
  'aws_secret_access_key',
  'aws_access_key_id',
  'ssh-rsa',
  'gitlab-ci-token',
  'vercel(\.app)?',
  'cname\.vercel-dns\.com',
  '[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}',
  'http[s]?://[^\s<>]+',
  '(?i)password\s*[:=]\s*[^,\s]+',
  '(?i)secret\s*[:=]\s*[^,\s]+',
  '(?i)token\s*[:=]\s*[^,\s]+'
)

# Directories to exclude from scanning
$excludeDirs = @('node_modules','dist','.git','target','out','.next','vendor')

# Resolve paths
$root = (Resolve-Path -LiteralPath $Path).Path
if (-not (Test-Path -LiteralPath $OutDir)) {
  New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}
$OutDirFull = (Resolve-Path -LiteralPath $OutDir).Path

# Detect ripgrep
$rgCmd = Get-Command rg -ErrorAction SilentlyContinue
$useRg = $null -ne $rgCmd

Write-Host "Scanning: $root"
Write-Host "Results:  $OutDirFull"
Write-Host "Using rg: $useRg"
Write-Host ""

function Build-RgExcludeArgs {
  param([string[]]$excludes)
  $args = @()
  foreach ($d in $excludes) {
    $args += '--glob'
    $args += "!$d/**"
  }
  return $args
}

# Main search loop
foreach ($pattern in $patterns) {
  $safeName = ($pattern -replace '[^A-Za-z0-9\-_\.]','_').Trim('_')
  $outFile = Join-Path $OutDirFull ("pattern_{0}.matches.txt" -f $safeName)
  ("---- PATTERN: {0} ----`nScanned at: {1}`n" -f $pattern, (Get-Date -Format o)) | Out-File -FilePath $outFile -Encoding utf8

  if ($useRg) {
    $rgArgs = @('--hidden','--no-ignore-vcs','--line-number','--no-heading','--color','never','-S','-e',$pattern,$root)
    $rgArgs += Build-RgExcludeArgs -excludes $excludeDirs
    try {
      & rg @rgArgs 2>&1 | Out-File -Append -FilePath $outFile -Encoding utf8
    } catch {
      ("rg failed: {0}" -f $_) | Out-File -Append -FilePath $outFile -Encoding utf8
    }
  } else {
    # PowerShell fallback: enumerate files and use Select-String
    $gciParams = @{
      Path = $root
      Recurse = $true
      File = $true
      ErrorAction = 'SilentlyContinue'
    }
    $allFiles = Get-ChildItem @gciParams | Where-Object {
      foreach ($ex in $excludeDirs) { if ($_.FullName -like "*\$ex*") { return $false } }
      return $true
    }

    foreach ($f in $allFiles) {
      try {
        $matches = Select-String -Pattern $pattern -Path $f.FullName -AllMatches -ErrorAction SilentlyContinue
        if ($matches) {
          foreach ($m in $matches) {
            ("{0}:{1}: {2}" -f $m.Path, $m.LineNumber, $m.Line.Trim()) | Out-File -Append -FilePath $outFile -Encoding utf8
          }
        }
      } catch {
        # ignore errors reading binary files
        continue
      }
    }
  }

  Write-Host "Pattern '$pattern' -> saved to $outFile"
}

# List files named CNAME and capture their contents (first 200 lines)
$cnameOut = Join-Path $OutDirFull 'CNAME_files.txt'
"---- FILES NAMED 'CNAME' ----`nScanned at: $(Get-Date -Format o)`n" | Out-File -FilePath $cnameOut -Encoding utf8
$cnameFiles = Get-ChildItem -Path $root -Recurse -File -Filter 'CNAME' -ErrorAction SilentlyContinue | Where-Object {
  foreach ($ex in $excludeDirs) { if ($_.FullName -like "*\$ex*") { return $false } }; return $true
}
if ($cnameFiles) {
  foreach ($cf in $cnameFiles) {
    $cf.FullName | Out-File -Append -FilePath $cnameOut -Encoding utf8
    "----- content of $($cf.FullName) -----" | Out-File -Append -FilePath $cnameOut -Encoding utf8
    try {
      Get-Content -Path $cf.FullName -TotalCount 200 | Out-File -Append -FilePath $cnameOut -Encoding utf8
    } catch { }
    "" | Out-File -Append -FilePath $cnameOut -Encoding utf8
  }
} else {
  "No CNAME files found." | Out-File -Append -FilePath $cnameOut -Encoding utf8
}
Write-Host "CNAME report -> $cnameOut"

# Summary: count approximate matches per pattern file
$summaryFile = Join-Path $OutDirFull 'summary.txt'
"Scan summary generated at: $(Get-Date -Format o)" | Out-File -FilePath $summaryFile -Encoding utf8
Get-ChildItem -Path $OutDirFull -Filter 'pattern_*.matches.txt' -File -ErrorAction SilentlyContinue | ForEach-Object {
  $count = (Select-String -Pattern ':[0-9]+' -Path $_.FullName -ErrorAction SilentlyContinue | Measure-Object).Count
  ("{0} -> approx matches: {1}" -f $_.Name, $count) | Out-File -Append -FilePath $summaryFile -Encoding utf8
}
Write-Host ""
Write-Host "Scan complete. Results: $OutDirFull"
Write-Host "Summary: $summaryFile"
Write-Host "If you find sensitive items: rotate keys, remove secrets from repo, then commit & push fixes."
