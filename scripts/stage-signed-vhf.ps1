param(
    [Parameter(Mandatory = $true)][string] $Installer,
    [Parameter(Mandatory = $true)][string] $PackageDir,
    [string] $Dark = (Join-Path $env:WIX 'dark.exe')
)
$ErrorActionPreference = 'Stop'
# The matching official host MSI contains the producer's CAT/setup tool after
# downstream signing. Keep its origin pinned; do not self-sign or bypass trust.
$expectedHash = '7b3500ec0c774644ce5a435a48f61c046c48494d0f18b67afa0b3561931794b7'
if (-not (Test-Path -LiteralPath $Installer)) {
    New-Item -ItemType Directory -Force (Split-Path -Parent $Installer) | Out-Null
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/Nonary/Vibepollo/releases/download/2.0.0/VibepolloSetup-v2.0.0.exe' -OutFile $Installer
}
if ((Get-FileHash -LiteralPath $Installer).Hash.ToLowerInvariant() -ne $expectedHash) {
    throw 'Official Vibepollo 2.0.0 installer hash mismatch'
}
$signature = Get-AuthenticodeSignature -LiteralPath $Installer
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -ne
    'CN=SignPath Foundation, O=SignPath Foundation, L=Lewes, S=Delaware, C=US') {
    throw 'Official installer signature is not trusted'
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ('vhf-signed-' + [Guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    # Read the managed resource without executing the installer.
    $assembly = [Reflection.Assembly]::ReflectionOnlyLoadFrom([IO.Path]::GetFullPath($Installer))
    $stream = $assembly.GetManifestResourceStream('Payload.msi')
    if (-not $stream) { throw 'Official installer has no embedded MSI' }
    $msi = Join-Path $temp 'upstream.msi'
    $output = [IO.File]::Create($msi)
    try { $stream.CopyTo($output) } finally { $output.Dispose(); $stream.Dispose() }
    $wxs = Join-Path $temp 'upstream.wxs'
    & $Dark -nologo -x $temp $msi $wxs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Official MSI extraction failed: $LASTEXITCODE" }
    [xml]$package = Get-Content -LiteralPath $wxs -Raw
    $paths = @('driver/VibeshineVhfGamepad.inf', 'driver/VibeshineVhfGamepad.dll',
               'driver/VibeshineVhfGamepad.cat', 'tools/VibeshineVhfGamepadDeviceSetup.exe')
    $payload = @{}
    foreach ($path in $paths) {
        $name = [IO.Path]::GetFileName($path)
        $files = @($package.SelectNodes("//*[local-name()='File' and @Name='$name']"))
        if ($files.Count -ne 1) { throw "Expected one official $name" }
        $payload[$path] = $files[0].Source
    }
    # Signing must not substitute a different driver: compare the immutable
    # INF/DLL against the producer payload just validated by upstream refresh.
    foreach ($path in $paths[0..1]) {
        if ((Get-FileHash $payload[$path]).Hash -ne (Get-FileHash (Join-Path $PackageDir $path)).Hash) {
            throw "Signed upstream release does not match the pinned producer: $path"
        }
    }
    foreach ($path in $paths[2..3]) {
        Copy-Item -LiteralPath $payload[$path] -Destination (Join-Path $PackageDir $path) -Force
    }
    & (Join-Path $PSScriptRoot 'validate-vhf-package.ps1') -PackageDir $PackageDir
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
