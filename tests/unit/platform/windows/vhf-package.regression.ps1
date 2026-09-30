param(
    [Parameter(Mandatory = $true)][string] $Msi,
    [Parameter(Mandatory = $true)][string] $Dark
)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../../..'))
$temp = Join-Path ([IO.Path]::GetTempPath()) ('vhf-package-' + [Guid]::NewGuid())
$driverRoot = Join-Path $temp 'package'
New-Item -ItemType Directory $driverRoot -Force | Out-Null
try {
    $wxs = Join-Path $temp 'package.wxs'
    & $Dark -nologo -x $temp $Msi $wxs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "MSI extraction failed: $LASTEXITCODE" }
    [xml]$package = Get-Content -LiteralPath $wxs -Raw
    $files = @($package.SelectNodes("//*[local-name()='File' and ancestor::*[local-name()='Directory' and @Name='vhf-gamepad']]"))
    foreach ($file in $files) {
        $relative = [string]$file.Name
        $parent = $file.ParentNode
        while ($parent -and $parent.Name -ne 'vhf-gamepad') {
            if ($parent.LocalName -eq 'Directory') { $relative = Join-Path $parent.Name $relative }
            $parent = $parent.ParentNode
        }
        $destination = Join-Path $driverRoot $relative
        if (Test-Path -LiteralPath $destination) { throw "Duplicate VHF package path: $relative" }
        New-Item -ItemType Directory -Force (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $file.Source -Destination $destination
    }
    # Exercise the real installation preflight, but never create devices,
    # install drivers, import certificates, or execute the setup tool.
    & (Join-Path $root 'scripts/validate-vhf-package.ps1') -PackageDir $driverRoot
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
