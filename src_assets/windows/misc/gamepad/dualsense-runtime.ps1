param([ValidateSet('Install', 'Uninstall', 'Restore')][string]$Action = 'Install')
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$viiper = Join-Path $root 'tools\viiper\viiper.exe'
$installer = Join-Path $PSScriptRoot 'USBip-0.9.7.7-x64.exe'
$taskName = 'ApolloExtendedVIIPER'
$ownershipKey = 'HKLM:\SOFTWARE\Vibepollo\DualSenseRuntime'
$programFiles64 = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$usbipRoot = Join-Path $programFiles64 'USBip'

function Stop-Viiper {
    # Install/Repair only stop the task; -Remove (Uninstall) also unregisters it.
    # Leaving the task registered means a failed Install/Repair cannot strip a
    # previously working runtime -- Start-ViiperRuntime just restarts the preserved
    # definition (see the WiX RestoreDualSenseRuntime rollback).
    param([switch]$Remove)
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task -and @($task.Actions.Execute) -contains $viiper) {
        Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if ($Remove) { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false }
    }
    Get-CimInstance Win32_Process -Filter "Name='viiper.exe'" | Where-Object {
        $_.ExecutablePath -and [string]::Equals($_.ExecutablePath, $viiper, [StringComparison]::OrdinalIgnoreCase)
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

# API on loopback only: Apollo talks to it on 127.0.0.1:3242 and the default ":3242" listens on
# every interface. USB/IP (3241) keeps its default: VIIPER auto-attaches via "localhost", which
# may resolve to ::1, so an IPv4-only bind there could break the attach.
$viiperArgs = 'server --api.addr=127.0.0.1:3242'

function Register-ViiperTask {
    $taskAction = New-ScheduledTaskAction -Execute $viiper -Argument $viiperArgs
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $taskName -Action $taskAction -Trigger $trigger -Settings $settings -User SYSTEM -RunLevel Highest -Force | Out-Null
}

function Start-ViiperRuntime {
    # Bring our runtime task up while PRESERVING any existing definition:
    #  - our task present        -> start only; never regenerate, so a later MSI
    #                               failure/rollback never finds a rewritten config
    #  - foreign same-name task   -> refuse; never overwrite someone else's task
    #  - no task at all           -> create ours, only if the binary is on disk
    #                               (e.g. after an InstallFiles rollback restored it)
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task) {
        if (@($task.Actions.Execute) -contains $viiper) {
            Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        }
        return
    }
    if (!(Test-Path -LiteralPath $viiper)) { return }
    Register-ViiperTask
    Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
}

function Stop-VerifiedProcess {
    # Kill a PID only after confirming it is still the process the snapshot saw:
    # hold a live handle (Get-Process keeps the object/handle open so the kernel
    # cannot recycle the PID underneath us) and require its StartTime to match the
    # snapshot creation time. Unverifiable -> leave it alone.
    param([int]$Id, $ExpectedStart)
    if (-not $ExpectedStart) { return }
    $proc = $null
    try {
        $proc = Get-Process -Id $Id -ErrorAction Stop
        $null = $proc.Handle # pin identity before checking time or terminating
        $actual = $proc.StartTime.ToUniversalTime()
        $expected = ([datetime]$ExpectedStart).ToUniversalTime()
        # CIM timestamps have microsecond precision; allow only sub-microsecond
        # truncation, not a seconds-wide window that could accept a reused PID.
        if ([math]::Abs(($actual - $expected).Ticks) -gt 9) { return }
        Stop-Process -InputObject $proc -Force -ErrorAction SilentlyContinue
    } catch {
        return # inaccessible or already exited: never guess its identity
    } finally {
        if ($proc) { $proc.Dispose() }
    }
}

function Stop-ProcessTree {
    # Terminate only the descendants of the process we launched, never every
    # devnode/unins process on the machine. Two guards against PID reuse:
    #  1. Traversal follows a parent->child link only when the child was created at
    #     or after its parent, so a recycled PID whose stale process predates our
    #     tree is never treated as one of ours.
    #  2. Each kill re-verifies the PID against its snapshot creation time through a
    #     held process handle (Stop-VerifiedProcess), closing the window between the
    #     snapshot and the kill. Descendants are killed before the root.
    param([int]$RootId, [datetime]$RootStartTime)
    $snapshot = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Select-Object ProcessId, ParentProcessId, CreationDate)
    $childrenOf = @{}
    foreach ($p in $snapshot) {
        $parent = [int]$p.ParentProcessId
        if (-not $childrenOf.ContainsKey($parent)) { $childrenOf[$parent] = New-Object System.Collections.Generic.List[object] }
        $childrenOf[$parent].Add($p)
    }
    $seen = @{}
    $ordered = New-Object System.Collections.Generic.List[object]   # parents before children
    $queue = New-Object System.Collections.Generic.Queue[object]
    $queue.Enqueue([pscustomobject]@{ ProcessId = $RootId; CreationDate = $RootStartTime })
    while ($queue.Count) {
        $cur = $queue.Dequeue()
        $curId = [int]$cur.ProcessId
        if ($seen.ContainsKey($curId)) { continue }
        $seen[$curId] = $true
        if (-not $childrenOf.ContainsKey($curId)) { continue }
        foreach ($child in $childrenOf[$curId]) {
            if ($child.CreationDate -and $cur.CreationDate -and $child.CreationDate -lt $cur.CreationDate) { continue }
            $ordered.Add($child)
            $queue.Enqueue($child)
        }
    }
    $ordered.Reverse()   # deepest-first so nothing is reparented and escapes
    foreach ($v in $ordered) { Stop-VerifiedProcess -Id ([int]$v.ProcessId) -ExpectedStart $v.CreationDate }
    Stop-VerifiedProcess -Id $RootId -ExpectedStart $RootStartTime
}

function Invoke-BoundedInstaller {
    # Inno relaunches a second instance for silent runs; the first instance we
    # start waits for it and propagates its exit code, so our process tree owns
    # the second instance and any devnode.exe device-node removal. On timeout we
    # terminate that owned tree only (PID-reuse safe), then fail with a clear message.
    param([string]$FilePath, [string[]]$Arguments, [int]$TimeoutMs, [string]$Label)
    $process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -PassThru
    if (!$process.WaitForExit($TimeoutMs)) {
        Stop-ProcessTree -RootId $process.Id -RootStartTime $process.StartTime
        throw "$Label stalled while removing its previous device node. Restart Windows, then run Repair."
    }
    return $process.ExitCode
}

function Assert-Payloads {
    foreach ($payload in @(
        @{ Path = $viiper; Hash = '90254e1352bff7607dbee0819f0750032f76c52cd9bf54150d21267224ba8f7a' },
        @{ Path = $installer; Hash = '51620fa5f9f8be5932bc9d786deee557ce06d5407a99cab490dcfac71f185fea' }
    )) {
        if (!(Test-Path -LiteralPath $payload.Path) -or (Get-FileHash -LiteralPath $payload.Path -Algorithm SHA256).Hash -ne $payload.Hash) {
            throw "Missing or corrupt DualSense runtime payload: $($payload.Path)"
        }
    }
}

function Get-UsbipVersion {
    $exe = Join-Path $usbipRoot 'usbip.exe'
    if (!(Test-Path -LiteralPath $exe)) { return $null }
    [Version](Get-Item -LiteralPath $exe).VersionInfo.FileVersion
}

function Test-DriverService {
    # One of the two service signals mirroring report_extended_driver_health in
    # src/platform/windows/input.cpp. Necessary but NOT sufficient for health:
    # a registered service does not prove a live device (see Get-UsbipDeviceState).
    param([string]$Name)
    [bool](Get-Service -Name $Name -ErrorAction SilentlyContinue)
}

function Get-UsbipDeviceState {
    # Read-only, structured, language-neutral health of the actual UDE device node
    # bound to the usbip2_ude service. ConfigManagerErrorCode is an integer PnP
    # property (0 = present & OK, 14 = CM_PROB_NEED_RESTART, 45 = CM_PROB_PHANTOM /
    # not present), so no localized text parsing. A present, working device is
    # required for health -- a phantom/ghost row does not count. Win32_PnPEntity is
    # lighter than Win32_PnPSignedDriver/Get-PnpDevice (which can hang under the MSI
    # SYSTEM host) and -OperationTimeoutSec bounds it.
    # Returns: 'Healthy' | 'RebootPending' | 'Duplicate' | 'Absent' | 'Unknown'.
    try {
        $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "Service='usbip2_ude'" -OperationTimeoutSec 30 -ErrorAction Stop)
    } catch {
        return 'Unknown'   # unreadable state; caller must fail loudly, not reinstall
    }
    $codes = @($devices | ForEach-Object { [int]$_.ConfigManagerErrorCode })
    # VIIPER refuses multiple present VHCI interfaces even when every node is OK.
    if (@($devices | Where-Object { $_.Present -ne $false -and $_.ConfigManagerErrorCode -ne 45 }).Count -gt 1) {
        return 'Duplicate'
    }
    if ($codes -contains 0) { return 'Healthy' }                                   # present & working
    if ($codes -contains 14) { return 'RebootPending' }                            # needs restart
    if ($devices.Count -eq 0) { return 'Absent' }                                  # no device node
    if (@($codes | Where-Object { $_ -ne 45 }).Count -eq 0) { return 'Absent' }    # only phantom rows -> not present
    return 'Unknown'                                                               # present device, unexpected problem code
}

function Invoke-DualSenseRuntime {
    param([ValidateSet('Install', 'Uninstall', 'Restore')][string]$Action)

    if ($Action -eq 'Restore') {
        # Rollback path (WiX RestoreDualSenseRuntime / non-MSI failure recovery):
        # bring the preserved runtime back up. Never installs or removes anything,
        # and never overwrites a foreign task.
        Start-ViiperRuntime
        return
    }

    if ($Action -eq 'Uninstall') {
        Stop-Viiper -Remove
        # USBip can be shared. Remove it only when this installation originally installed it.
        $owner = Get-ItemProperty -LiteralPath $ownershipKey -ErrorAction SilentlyContinue
        if ($owner -and $owner.InstallRoot -eq $root -and $owner.UsbipInstalled -eq 1) {
            $uninstaller = Join-Path $usbipRoot 'unins000.exe'
            if (Test-Path -LiteralPath $uninstaller) {
                # Bound the Inno uninstall (its devnode removal can wedge); the
                # rollback custom action reuses this same path, so it is bounded too.
                $code = Invoke-BoundedInstaller $uninstaller @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') 300000 'USBip uninstall'
                if ($code -notin @(0, 1641, 3010)) { throw "USBip uninstall failed: $code" }
            }
            Remove-Item -LiteralPath $ownershipKey -Force
        }
        return
    }

    Assert-Payloads

    $usbipVersion = Get-UsbipVersion
    $usbipPresent = $null -ne $usbipVersion
    if ($usbipPresent -and $usbipVersion -ne [Version]'0.9.7.7') {
        throw "USBip $usbipVersion is incompatible with native DualSense. Remove it explicitly and restart Windows before repairing; required version is 0.9.7.7."
    }

    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($existing -and @($existing.Actions.Execute) -notcontains $viiper) {
        throw 'Another Apollo Extended installation owns the VIIPER startup task. Remove it before repairing this installation.'
    }
    $ownTaskPreexisted = [bool]$existing

    # Health requires all three: the pinned tools, BOTH driver services registered,
    # AND exactly one present, working UDE device node (ConfigManagerErrorCode 0). A staged
    # driver package, a registered service, or a phantom device row does not prove a
    # working runtime -- a cancelled uninstall can leave any of those behind.
    $servicesReady = (Test-DriverService 'usbip2_ude') -and (Test-DriverService 'usbip2_filter')
    $deviceState = Get-UsbipDeviceState
    if ($deviceState -eq 'Duplicate') {
        throw 'Multiple USBip host controllers are present; VIIPER cannot start. Remove only the duplicate USBip controller nodes, retain one, and restart Windows if requested. Do not reinstall USBip over this state.'
    }

    try {
        Stop-Viiper
        if ($usbipPresent -and $servicesReady -and $deviceState -eq 'Healthy') {
            Write-Host 'USBip 0.9.7.7 already present with a healthy UDE device; keeping the existing installation.'
            $exitCode = 0
        } elseif ($usbipPresent -and $servicesReady -and $deviceState -eq 'RebootPending') {
            # Driver staged but the device is on CM_PROB_NEED_RESTART: reinstalling
            # now risks the devnode wedge for no gain. Leave it and require a restart.
            Write-Warning 'USBip 0.9.7.7 is installed but Windows must restart to activate its driver device. Not reinstalling; restart to finish.'
            $exitCode = 0
        } elseif ($deviceState -eq 'Unknown') {
            # We could not read the device state (PnP query failed, or a present
            # device reports an unexpected problem code). Never reinstall blindly over
            # an unreadable install -- that is what risks the devnode wedge. Fail loudly.
            throw 'Could not read the USBip UDE device state (the PnP query failed or the device reports an unexpected status). Restart Windows and run Repair; if it persists, use Full uninstall, restart Windows, then reinstall.'
        } else {
            # Device genuinely Absent (or a service/exe missing) -> a partial/cancelled
            # uninstall or a fresh machine. (Re)install, bounding the Inno step so a
            # wedged devnode.exe cannot hang the MSI.
            $exitCode = Invoke-BoundedInstaller $installer @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/RESTARTEXITCODE=3010') 300000 'USBip installation'
            if ($exitCode -notin @(0, 1641, 3010)) { throw "USBip install failed: $exitCode" }
            if (!$usbipPresent) {
                # Claim ownership only for a USBip we actually installed from scratch,
                # so a shared/pre-existing USBip is never removed on uninstall.
                New-Item -Path $ownershipKey -Force | Out-Null
                New-ItemProperty -LiteralPath $ownershipKey -Name InstallRoot -Value $root -PropertyType String -Force | Out-Null
                New-ItemProperty -LiteralPath $ownershipKey -Name UsbipInstalled -Value 1 -PropertyType DWord -Force | Out-Null
            }
        }
        if ($exitCode -ne 0) {
            Write-Warning 'Restart Windows to complete USBip installation.'
        }
        # The one thing updated on an existing task of ours: its arguments (older
        # installs listened on all interfaces). Trigger/settings/principal stay as-is.
        if ($existing -and @($existing.Actions)[0].Arguments -ne $viiperArgs) {
            Set-ScheduledTask -TaskName $taskName -Action (New-ScheduledTaskAction -Execute $viiper -Argument $viiperArgs) | Out-Null
        }
        # Preserve an existing (ours) task definition on repair/upgrade -- start only,
        # never Register -Force, so a later MSI action failure cannot roll back onto a
        # rewritten config. Create the task only when it is absent.
        Start-ViiperRuntime
    } catch {
        # In-process safety net for the non-MSI caller (sunshine-setup.ps1), which has
        # no WiX rollback. Under MSI the RestoreDualSenseRuntime rollback action also
        # covers this (and failures before/after this script). Preserve, do not
        # regenerate: restart the task we stopped rather than rebuild its config.
        if ($ownTaskPreexisted) {
            try { Start-ViiperRuntime } catch {}
        }
        throw
    }
    Write-Host 'Native DualSense runtime installed. Restart Windows if the controller is unavailable; Repair refreshes the VIIPER startup task.'
}

# Dot-sourcing (InvocationName '.') loads the functions only, for tests; -File /
# & invocation runs the action.
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-DualSenseRuntime -Action $Action
}
