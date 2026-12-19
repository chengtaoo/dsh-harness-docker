#requires -Version 7.3
[CmdletBinding()]
param(
  [string]$SourceDir = (Join-Path $PSScriptRoot '..\..\dsh-upstream-rc4'),
  [string]$OutputDir = (Join-Path $PSScriptRoot 'artifacts')
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$pin = Get-Content "$PSScriptRoot/SOURCE.json" -Raw | ConvertFrom-Json
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') { throw 'Requires Windows x64' }
if ([version](node -p 'process.versions.node') -lt [version]'24.22.3') { throw 'Use Node 24.22.3 or later in the 24.x line' }
dotnet --list-sdks
$OutputDir = [IO.Path]::GetFullPath($OutputDir)
if (Test-Path $OutputDir) { throw "Select a new output directory: $OutputDir" }
if (!(Test-Path "$SourceDir/.git")) {
  git -c core.longpaths=true clone --depth 1 --branch $pin.tag $pin.upstream $SourceDir
}
Push-Location $SourceDir
try {
  if ((git rev-parse HEAD) -ne $pin.commit) { throw 'Wrong source commit' }
  $patch = @("$PSScriptRoot/offline.patch","$PSScriptRoot/windows-json.patch")
  if (!(git status --porcelain)) {
    git apply --check @patch
    git apply @patch
  } else {
    git apply --reverse --check @patch
    if ((git status --porcelain | Measure-Object).Count -ne 8) { throw 'Use a dedicated source checkout' }
  }
  $version = (Get-Content apps/desktop/package.json -Raw | ConvertFrom-Json).version
  if ("dsh-v$version" -ne $pin.tag) { throw 'Version mismatch' }
  corepack pnpm install --frozen-lockfile --reporter=append-only
  node node_modules/pnpm/bin/pnpm.cjs run package:desktop:win:x64:unsigned
  $base = Resolve-Path 'apps/desktop/.desktop-build/targets/win-x64/unsigned-artifacts'
  $installer = Get-Item "$base/deepseek-harness-$version-win-x64-unsigned.exe"
  $desktop = Get-Item "$base/win-unpacked/DeepSeek Harness.exe"
  $null = Get-Item "$base/win-unpacked/resources/app.asar"
  if (Test-Path "$base/win-unpacked/resources/app-update.yml") { throw 'Unexpected updater configuration' }
  node "$PSScriptRoot/test-chat.mjs" $desktop.DirectoryName
  New-Item $OutputDir -ItemType Directory | Out-Null
  Copy-Item -LiteralPath $installer.FullName -Destination $OutputDir
  $zip = Join-Path $OutputDir "DSH-$version-win-x64-offline.zip"
  [IO.Compression.ZipFile]::CreateFromDirectory($desktop.DirectoryName, $zip, [IO.Compression.CompressionLevel]::Fastest, $true)
  $hashes = Get-ChildItem $OutputDir -File | ForEach-Object {
    (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $_.Name
  }
  $hashes | Set-Content "$OutputDir/SHA256SUMS.txt" -Encoding ascii
  $hashes
} finally { Pop-Location }
