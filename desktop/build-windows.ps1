[CmdletBinding()]
param(
  [string]$SourceDir = (Join-Path $PSScriptRoot '..\..\dsh-upstream'),
  [string]$UpstreamTag = 'dsh-v0.3.0-rc.2'
)

$ErrorActionPreference = 'Stop'
$expectedCommit = '3c8592f5417a5cb74e52832ac656260f3a3b58ee'
$repoUrl = 'https://github.com/deepseek-ai/deepseek-harness.git'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$artifactDir = Join-Path $repoRoot 'desktop\artifacts'
$node24 = 'C:\Users\admin\.cache\codex-runtimes\codex-primary-runtime\dependencies\node\bin'

if (-not (Test-Path (Join-Path $node24 'node.exe'))) {
  $node24 = $null
}
if ($node24) { $env:Path = "$node24;$env:Path" }

if (-not (Test-Path (Join-Path $SourceDir '.git'))) {
  git clone --branch $UpstreamTag --depth 1 $repoUrl $SourceDir
}
Push-Location $SourceDir
try {
  $actual = (git rev-parse HEAD).Trim()
  if ($actual -ne $expectedCommit) { throw "Unexpected upstream commit: $actual" }
  if ((node --version) -notmatch '^v24\.') { throw 'Node 24 is required by the official desktop build.' }

  pnpm install --frozen-lockfile
  $env:DSH_DESKTOP_UNSIGNED = '1'
  pnpm run package:desktop:win:x64:unsigned

  $unsigned = Join-Path $SourceDir 'apps\desktop\.desktop-build\targets\win-x64\unsigned-artifacts'
  if (-not (Test-Path $unsigned)) { throw "Build output not found: $unsigned" }
  New-Item -ItemType Directory -Force $artifactDir | Out-Null
  Copy-Item (Join-Path $unsigned '*') $artifactDir -Force -Recurse
  Get-ChildItem $artifactDir -File | ForEach-Object {
    (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $_.Name |
      Set-Content ($_.FullName + '.sha256') -Encoding ascii
  }
  Write-Host "Artifacts written to $artifactDir"
}
finally { Pop-Location }
