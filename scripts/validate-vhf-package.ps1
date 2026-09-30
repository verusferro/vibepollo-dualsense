param([Parameter(Mandatory = $true)][string] $PackageDir)
$ErrorActionPreference = 'Stop'
$installScript = Join-Path $PackageDir 'install.ps1'
$tokens = $null
$parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($installScript, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw "VHF install script has parse errors: $($parseErrors.Message -join '; ')" }
$functions = @($ast.FindAll({ param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst]
}, $false))
if (-not ($functions.Name -contains 'Assert-DriverPackage')) { throw 'Missing upstream VHF validator' }
# Load only declarations, never the install/uninstall entry point. The header
# supplies the same production pins and default local-test policy as installation.
$text = Get-Content -LiteralPath $installScript -Raw
. ([scriptblock]::Create($text.Substring(0, $functions[0].Extent.StartOffset)))
foreach ($function in $functions) { . ([scriptblock]::Create($function.Extent.Text)) }
$package = Assert-DriverPackage -Root $PackageDir
Write-Output "PASS: upstream production VHF validation: $($package.InfPath)"
