# Downloads everything scripts/build-dualsense.sh needs into <Root>\deps.
# A dependency whose directory already exists is skipped; delete it to refetch.
# Optional: set GH_TOKEN to avoid GitHub API rate limits.
param([Parameter(Mandatory = $true)][string]$Root)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$src = Split-Path -Parent $PSScriptRoot
$deps = Join-Path ([IO.Path]::GetFullPath($Root)) 'deps'
New-Item -ItemType Directory -Force $deps | Out-Null
$token = [string]$env:GH_TOKEN

function Fetch([string]$Name, [scriptblock]$Do) {
  $dir = Join-Path $deps $Name
  if (Test-Path $dir) { Write-Host "[$Name] exists, skipping"; return }
  Write-Host "[$Name] fetching"
  & $Do $dir
  if (-not (Test-Path $dir)) { throw "[$Name] fetch finished but $dir was not created" }
}

function Download([string]$Url, [string]$File) {
  Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $File
}

Fetch webrtc {
  param($d)
  & "$src\scripts\download_webrtc_release.ps1" -ManifestPath "$src\third-party\webrtc-artifacts\windows-x64.json" -OutDir $d -GitHubToken $token
}
Fetch display {
  param($d)
  & "$src\scripts\download_libvirtualdisplay_release.ps1" -Repository Nonary/libvirtualdisplay -Tag v1.6.3 `
    -OutDir "$d\libvirtualdisplay-1.6.3-windows-x64" -GitHubToken $token
}
Fetch truehdr {
  param($d)
  & "$src\scripts\download_truehdr_runtime_release.ps1" -OutDir $d -GitHubToken $token
}
Fetch vhf {
  param($d)
  & "$src\scripts\download_libvirtualgamepad_release.ps1" -Repository Nonary/libvirtualgamepad -Tag v0.1.0-beta.6 `
    -ExpectedArchiveSha256 a45a8ae27d2764ad26a4b89d43d1e2dc43510d84bddd5899aac7c80499754782 `
    -ExpectedSourceRevision 4b56fb9da177f320fb2d7ddb1b6262e5d55d2750 `
    -ExpectedDriverVer '09/22/2026,0.1.0.39' -ExpectedProtocolVersion 2 -OutDir $d -GitHubToken $token
}
# Official installer supplies the Microsoft-signed VHF driver package.
Fetch vhf-signed {
  param($d)
  $tmp = "$d.partial"
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  New-Item -ItemType Directory $tmp | Out-Null
  Download 'https://github.com/Nonary/Vibepollo/releases/download/2.0.0/VibepolloSetup-v2.0.0.exe' "$tmp\VibepolloSetup-v2.0.0.exe"
  Move-Item $tmp $d
}
Fetch wix {
  param($d)
  $tmp = "$d.partial"
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  Download 'https://github.com/wixtoolset/wix3/releases/download/wix3141rtm/wix314-binaries.zip' "$d.zip"
  Expand-Archive "$d.zip" $tmp
  Remove-Item "$d.zip"
  Move-Item $tmp $d
}
Write-Host "Dependencies ready in $deps"
