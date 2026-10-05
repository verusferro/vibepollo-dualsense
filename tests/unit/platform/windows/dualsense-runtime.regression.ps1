# Standalone, deterministic regression harness for dualsense-runtime.ps1.
# No test framework: it dot-sources the script (whose guard skips the main action
# on dot-source), stubs every OS dependency (services, scheduled tasks, PnP/CIM,
# processes, registry, Start-Process/Get-Process), then drives the real functions
# and asserts observable behavior. It NEVER touches real drivers, services,
# pnputil, the registry, or the running installation.
# Run: powershell -File dualsense-runtime.regression.ps1
# (the parent runs validation; do not execute this during subagent work).

Set-StrictMode -Off
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../../../../src_assets/windows/misc/gamepad/dualsense-runtime.ps1') # load production functions only

# --- assertion + recorders -------------------------------------------------
$script:failures = 0
function Check([string]$name, [bool]$cond) {
    if ($cond) { Microsoft.PowerShell.Utility\Write-Host "  ok   $name" } else { Microsoft.PowerShell.Utility\Write-Host "  FAIL $name"; $script:failures++ }
}

function New-FakeProc([int]$id, [datetime]$startTime, [int]$exitCode) {
    [pscustomobject]@{ Id = $id; StartTime = $startTime; ExitCode = $exitCode } |
        Add-Member -PassThru -MemberType ScriptMethod -Name WaitForExit -Value {
            param($ms) $global:capturedTimeout = $ms; return $global:waitResult
        }
}
function New-Proc([int]$id, [datetime]$startTime) {
    [pscustomobject]@{ Id = $id; StartTime = $startTime; Handle = [intptr]1 } |
        Add-Member -PassThru -MemberType ScriptMethod -Name Dispose -Value {}
}
function New-OwnedTask { [pscustomobject]@{ Actions = @([pscustomobject]@{ Execute = $viiper; Arguments = $viiperArgs }) } }
function New-ForeignTask { [pscustomobject]@{ Actions = @([pscustomobject]@{ Execute = 'C:\Other\viiper.exe' }) } }

function Reset-Stubs {
    $script:usbipVersion = [Version]'0.9.7.7'
    $script:services = @{ 'usbip2_ude' = $true; 'usbip2_filter' = $true }
    $script:pnpDevices = @([pscustomobject]@{ ConfigManagerErrorCode = 0 })  # healthy present device
    $script:pnpThrow = $false
    $script:existingTask = $null
    $script:owner = $null
    $script:testPath = $true
    $script:procSnapshot = @()
    $script:liveProcs = @{}
    $script:fakeProc = New-FakeProc 4242 (Get-Date) 0
    $global:waitResult = $true
    $global:capturedTimeout = $null
    $script:startProcCount = 0
    $script:startProcFile = $null
    $script:startTaskCount = 0
    $script:registerCount = 0
    $script:setTaskCount = 0
    $script:setTaskArgs = $null
    $script:unregisterCount = 0
    $script:removeItemCount = 0
    $script:newItemCount = 0
    $script:killed = New-Object System.Collections.Generic.List[int]
    $script:warnings = New-Object System.Collections.Generic.List[string]
}

# --- function stubs (trivial config, not under test) -----------------------
function Assert-Payloads { }
function Get-UsbipVersion { $script:usbipVersion }
function Register-ViiperTask { $script:registerCount++ }

# --- OS cmdlet / process stubs ---------------------------------------------
function Get-Service { [CmdletBinding()] param([string]$Name) if ($script:services[$Name]) { [pscustomobject]@{ Name = $Name } } else { $null } }
function Get-ScheduledTask { [CmdletBinding()] param([string]$TaskName) $script:existingTask }
function Stop-ScheduledTask { [CmdletBinding()] param([string]$TaskName) }
function Unregister-ScheduledTask { [CmdletBinding(SupportsShouldProcess = $true)] param([string]$TaskName) $script:unregisterCount++ }
function Start-ScheduledTask { [CmdletBinding()] param([string]$TaskName) $script:startTaskCount++ }
function New-ScheduledTaskAction { [CmdletBinding()] param([string]$Execute, [string]$Argument) [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
function Set-ScheduledTask { [CmdletBinding()] param([string]$TaskName, $Action) $script:setTaskCount++; $script:setTaskArgs = $Action.Arguments }
function Get-ItemProperty { [CmdletBinding()] param([string]$LiteralPath) $script:owner }
function Test-Path { [CmdletBinding()] param([Parameter(Position = 0)]$LiteralPath) $script:testPath }
function Remove-Item { [CmdletBinding()] param([string]$LiteralPath, [switch]$Force) $script:removeItemCount++ }
function New-Item { [CmdletBinding()] param([string]$Path, [switch]$Force) $script:newItemCount++; $null }
function New-ItemProperty { [CmdletBinding()] param([string]$LiteralPath, [string]$Name, $Value, [string]$PropertyType, [switch]$Force) $null }
function Write-Host { [CmdletBinding()] param([Parameter(Position = 0)]$Object) }
function Write-Warning { [CmdletBinding()] param([Parameter(Position = 0)]$Message) $script:warnings.Add([string]$Message) }
function Get-Process { [CmdletBinding()] param([int]$Id) if ($script:liveProcs.ContainsKey($Id)) { $script:liveProcs[$Id] } else { throw "no such process $Id" } }
function Stop-Process {
    [CmdletBinding()] param([int]$Id, $InputObject, [switch]$Force)
    if ($InputObject) { $script:killed.Add([int]$InputObject.Id) } else { $script:killed.Add([int]$Id) }
}
function Start-Process {
    [CmdletBinding()] param([string]$FilePath, [string[]]$ArgumentList, [switch]$PassThru)
    $script:startProcCount++; $script:startProcFile = $FilePath; $script:fakeProc
}
function Get-CimInstance {
    [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter, [int]$OperationTimeoutSec)
    if ($ClassName -eq 'Win32_PnPEntity') { if ($script:pnpThrow) { throw 'pnp query failed' }; return $script:pnpDevices }
    if ($Filter -like "Name=*viiper*") { return @() }
    return $script:procSnapshot   # Win32_Process snapshot for Stop-ProcessTree
}

# ===========================================================================
Write-Host 'Invoke-BoundedInstaller: timeout kills owned tree, rejects recycled PID by creation time'
Reset-Stubs
$t0 = Get-Date
$script:fakeProc = New-FakeProc 1000 $t0 0
$global:waitResult = $false
$script:procSnapshot = @(
    [pscustomobject]@{ ProcessId = 2000; ParentProcessId = 1000; CreationDate = $t0.AddSeconds(1) },
    [pscustomobject]@{ ProcessId = 3000; ParentProcessId = 2000; CreationDate = $t0.AddSeconds(2) },
    [pscustomobject]@{ ProcessId = 4000; ParentProcessId = 1000; CreationDate = $t0.AddSeconds(-100) }  # recycled PID
)
$script:liveProcs = @{ 1000 = (New-Proc 1000 $t0); 2000 = (New-Proc 2000 $t0.AddSeconds(1)); 3000 = (New-Proc 3000 $t0.AddSeconds(2)) }
$threw = $false
try { Invoke-BoundedInstaller 'C:\Program Files\USBip\unins000.exe' @('/VERYSILENT') 10 'USBip uninstall' }
catch { $threw = $true; Check 'stall message surfaced' ($_.Exception.Message -like '*stalled*') }
Check 'threw on timeout' $threw
Check 'killed started process 1000' ($script:killed -contains 1000)
Check 'killed owned descendant 2000' ($script:killed -contains 2000)
Check 'killed owned grandchild 3000' ($script:killed -contains 3000)
Check 'rejected recycled-PID 4000 (predates root)' (-not ($script:killed -contains 4000))
Check 'exactly 3 verified victims, no global kill' ($script:killed.Count -eq 3)

Write-Host 'Invoke-BoundedInstaller: PID recycled AFTER snapshot fails StartTime check and is spared'
Reset-Stubs
$t0 = Get-Date
$script:fakeProc = New-FakeProc 1000 $t0 0
$global:waitResult = $false
$script:procSnapshot = @([pscustomobject]@{ ProcessId = 2000; ParentProcessId = 1000; CreationDate = $t0.AddSeconds(1) })
$script:liveProcs = @{ 1000 = (New-Proc 1000 $t0); 2000 = (New-Proc 2000 $t0.AddMilliseconds(1500)) } # rapid PID reuse, within two seconds
try { Invoke-BoundedInstaller 'C:\x\unins000.exe' @() 10 'USBip uninstall' } catch {}
Check 'root 1000 killed (StartTime matches)' ($script:killed -contains 1000)
Check 'recycled 2000 NOT killed (StartTime mismatch)' (-not ($script:killed -contains 2000))

Write-Host 'Invoke-BoundedInstaller: normal completion returns exit code, kills nothing'
Reset-Stubs
$script:fakeProc = New-FakeProc 1 (Get-Date) 3010
$global:waitResult = $true
Check 'returns installer exit code' ((Invoke-BoundedInstaller 'C:\x\setup.exe' @() 1000 'USBip installation') -eq 3010)
Check 'no processes killed on clean exit' ($script:killed.Count -eq 0)

# ===========================================================================
Write-Host 'Install healthy repair: skip reinstall, preserve task (start only)'
Reset-Stubs
$script:existingTask = New-OwnedTask
Invoke-DualSenseRuntime -Action Install
Check 'installer not invoked' ($script:startProcCount -eq 0)
Check 'existing task NOT regenerated' ($script:registerCount -eq 0)
Check 'existing task started' ($script:startTaskCount -eq 1)

Write-Host 'Install rejects duplicate present VHCI nodes instead of accepting their healthy codes'
Reset-Stubs
$script:pnpDevices = @(
    [pscustomobject]@{ Present = $true; ConfigManagerErrorCode = 0 },
    [pscustomobject]@{ Present = $true; ConfigManagerErrorCode = 0 }
)
$threw = $false
try { Invoke-DualSenseRuntime -Action Install } catch { $threw = $true }
Check 'duplicate controllers reject installation' $threw
Check 'duplicates do not trigger USBip reinstallation or runtime startup' ($script:startProcCount -eq 0 -and $script:startTaskCount -eq 0)
$script:services['usbip2_filter'] = $false
$threw = $false
try { Invoke-DualSenseRuntime -Action Install } catch { $threw = $true }
Check 'missing service does not bypass duplicate guard' ($threw -and $script:startProcCount -eq 0)

Write-Host 'One present VHCI plus a phantom is not a duplicate'
Reset-Stubs
$script:pnpDevices = @(
    [pscustomobject]@{ Present = $true; ConfigManagerErrorCode = 0 },
    [pscustomobject]@{ Present = $false; ConfigManagerErrorCode = 45 }
)
Invoke-DualSenseRuntime -Action Install
Check 'phantom sibling does not prevent runtime startup' ($script:startTaskCount -eq 1 -and $script:startProcCount -eq 0)

Write-Host 'Install with registered services but no device node (Absent): reinstall'
Reset-Stubs
$script:pnpDevices = @()
Invoke-DualSenseRuntime -Action Install
Check 'installer invoked' ($script:startProcCount -eq 1)
Check 'installer was USBip payload' ($script:startProcFile -eq $installer)

Write-Host 'Install with only a phantom device row (code 45): not healthy, reinstall'
Reset-Stubs
$script:pnpDevices = @([pscustomobject]@{ ConfigManagerErrorCode = 45 })
Invoke-DualSenseRuntime -Action Install
Check 'phantom not treated as healthy; installer invoked' ($script:startProcCount -eq 1)

Write-Host 'Install partial uninstall (a service missing): reinstall'
Reset-Stubs
$script:services['usbip2_filter'] = $false
Invoke-DualSenseRuntime -Action Install
Check 'installer invoked on partial uninstall' ($script:startProcCount -eq 1)

Write-Host 'Install with device needing reboot (problem 14): no reinstall, warn, preserve task'
Reset-Stubs
$script:existingTask = New-OwnedTask
$script:pnpDevices = @([pscustomobject]@{ ConfigManagerErrorCode = 14 })
Invoke-DualSenseRuntime -Action Install
Check 'installer not invoked when reboot pending' ($script:startProcCount -eq 0)
Check 'restart warning surfaced' (($script:warnings -join ' ') -like '*restart*')
Check 'task preserved (not regenerated)' ($script:registerCount -eq 0)
Check 'task started' ($script:startTaskCount -eq 1)

Write-Host 'Install with unreadable device state (unexpected code): FAILS loudly, no reinstall'
Reset-Stubs
$script:existingTask = New-OwnedTask
$script:pnpDevices = @([pscustomobject]@{ ConfigManagerErrorCode = 22 })  # present but disabled/odd
$threw = $false
try { Invoke-DualSenseRuntime -Action Install } catch { $threw = $true; Check 'clear diagnostic thrown' ($_.Exception.Message -like '*Could not read the USBip*') }
Check 'threw on unreadable state' $threw
Check 'did NOT reinstall over unreadable state' ($script:startProcCount -eq 0)

Write-Host 'Install with failed PnP query (Unknown): FAILS loudly, no reinstall'
Reset-Stubs
$script:existingTask = New-OwnedTask
$script:pnpThrow = $true
$threw = $false
try { Invoke-DualSenseRuntime -Action Install } catch { $threw = $true }
Check 'threw when device state unreadable' $threw
Check 'did NOT reinstall on query failure' ($script:startProcCount -eq 0)

Write-Host 'Install refreshing existing USBip does not claim ownership'
Reset-Stubs
$script:services['usbip2_filter'] = $false   # reinstall path, usbip.exe present
Invoke-DualSenseRuntime -Action Install
Check 'installer invoked' ($script:startProcCount -eq 1)
Check 'ownership NOT claimed for pre-existing USBip' ($script:newItemCount -eq 0)

Write-Host 'Install fresh USBip (exe absent) claims ownership'
Reset-Stubs
$script:usbipVersion = $null
$script:services['usbip2_ude'] = $false
Invoke-DualSenseRuntime -Action Install
Check 'installer invoked' ($script:startProcCount -eq 1)
Check 'ownership claimed for fresh install' ($script:newItemCount -ge 1)

# ===========================================================================
Write-Host 'Failed repair: preserved task restarted, never regenerated'
Reset-Stubs
$script:existingTask = New-OwnedTask
$script:pnpDevices = @()                          # reinstall path
$script:fakeProc = New-FakeProc 7 (Get-Date) 1    # installer fatal code
$threw = $false
try { Invoke-DualSenseRuntime -Action Install } catch { $threw = $true }
Check 'install failure surfaced' $threw
Check 'preserved task restarted on failure' ($script:startTaskCount -ge 1)
Check 'task NOT regenerated' ($script:registerCount -eq 0)

Write-Host 'Failed fresh install: nothing restored (rollback CA owns cleanup)'
Reset-Stubs
$script:usbipVersion = $null
$script:services['usbip2_ude'] = $false
$script:fakeProc = New-FakeProc 7 (Get-Date) 1
$threw = $false
try { Invoke-DualSenseRuntime -Action Install } catch { $threw = $true }
Check 'install failure surfaced' $threw
Check 'no task restart on fresh-install failure' ($script:startTaskCount -eq 0)

# ===========================================================================
Write-Host 'Restore action: start preserved task, no reinstall, no regenerate'
Reset-Stubs
$script:existingTask = New-OwnedTask
Invoke-DualSenseRuntime -Action Restore
Check 'no installer run during restore' ($script:startProcCount -eq 0)
Check 'preserved task started' ($script:startTaskCount -eq 1)
Check 'task not regenerated' ($script:registerCount -eq 0)

Write-Host 'Restore action: re-register only when task absent and binary present'
Reset-Stubs
$script:existingTask = $null
$script:testPath = $true
Invoke-DualSenseRuntime -Action Restore
Check 're-registered missing task' ($script:registerCount -eq 1)
Check 'restarted after re-register' ($script:startTaskCount -eq 1)

Write-Host 'Restore action: refuse to overwrite a foreign same-name task'
Reset-Stubs
$script:existingTask = New-ForeignTask
Invoke-DualSenseRuntime -Action Restore
Check 'foreign task NOT regenerated' ($script:registerCount -eq 0)
Check 'foreign task NOT started' ($script:startTaskCount -eq 0)

Write-Host 'Install: owned task with old (all-interface) arguments gets only its arguments updated'
Reset-Stubs
$script:existingTask = [pscustomobject]@{ Actions = @([pscustomobject]@{ Execute = $viiper; Arguments = '' }) }
Invoke-DualSenseRuntime -Action Install
Check 'arguments updated to loopback' ($script:setTaskCount -eq 1 -and $script:setTaskArgs -eq $viiperArgs)
Check 'task not regenerated' ($script:registerCount -eq 0)

Write-Host 'Install: owned task with current arguments is left untouched'
Reset-Stubs
$script:existingTask = New-OwnedTask
Invoke-DualSenseRuntime -Action Install
Check 'no task update' ($script:setTaskCount -eq 0)

# ===========================================================================
Write-Host 'Uninstall: owned USBip removed via bounded wrapper (5-min cap)'
Reset-Stubs
$script:existingTask = New-OwnedTask
$script:owner = [pscustomobject]@{ InstallRoot = $root; UsbipInstalled = 1 }
Invoke-DualSenseRuntime -Action Uninstall
Check 'task unregistered on uninstall' ($script:unregisterCount -eq 1)
Check 'uninstaller invoked' ($script:startProcCount -eq 1)
Check 'uninstall bounded to 300000 ms' ($global:capturedTimeout -eq 300000)
Check 'ownership key removed' ($script:removeItemCount -eq 1)

Write-Host 'Uninstall: shared USBip (unowned) left installed'
Reset-Stubs
$script:existingTask = New-OwnedTask
$script:owner = $null
Invoke-DualSenseRuntime -Action Uninstall
Check 'no uninstaller run for shared USBip' ($script:startProcCount -eq 0)

# ===========================================================================
Write-Host ''
if ($script:failures -eq 0) { Microsoft.PowerShell.Utility\Write-Host 'ALL CHECKS PASSED' } else { Microsoft.PowerShell.Utility\Write-Host "$($script:failures) CHECK(S) FAILED" }
exit ([int]($script:failures -gt 0))
