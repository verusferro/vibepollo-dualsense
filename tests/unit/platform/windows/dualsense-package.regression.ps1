param(
    [Parameter(Mandatory = $true)][string]$Msi,
    [Parameter(Mandatory = $true)][string]$Dark,
    [Parameter(Mandatory = $true)][string]$RuntimeScript
)
$ErrorActionPreference = 'Stop'
$temp = Join-Path ([IO.Path]::GetTempPath()) ('dualsense-package-' + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $wxs = Join-Path $temp 'package.wxs'
    & $Dark -nologo -x $temp $Msi $wxs | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "MSI extraction failed: $LASTEXITCODE" }
    [xml]$package = Get-Content -LiteralPath $wxs -Raw
    $files = @($package.SelectNodes("//*[local-name()='File' and @Name='dualsense-runtime.ps1']"))
    if ($files.Count -ne 1) { throw "Expected one packaged dualsense-runtime.ps1; found $($files.Count)" }
    $file = $files[0]
    $directory = $file.ParentNode.ParentNode
    if ($directory.Name -ne 'scripts' -or $directory.ParentNode.Id -ne 'INSTALL_ROOT') {
        throw 'Runtime script must install into INSTALL_ROOT/scripts'
    }
    if ((Get-FileHash -LiteralPath $file.Source -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $RuntimeScript -Algorithm SHA256).Hash) {
        throw 'Packaged runtime script differs from source'
    }
    Write-Output 'PASS: MSI embeds the exact runtime script at INSTALL_ROOT/scripts/dualsense-runtime.ps1'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
