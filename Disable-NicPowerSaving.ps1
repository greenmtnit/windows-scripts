<#
    Disable-NicPowerSaving.ps1

    Disables power saving on wired physical network adapters.

    By default, only un-checks the Power Management tab setting:
      "Allow the computer to turn off this device to save power"

    Optionally ($DisableAdvancedPowerSaving = "true"), also turns off Advanced tab link power-saving features:
      EEE, Green Ethernet, Gigabit Lite, Intel ULP/SIPS, Selective Suspend, etc.
      *Only use this for troubleshooting mahines with network issues.*

    Run as admin/SYSTEM.

    By default, changes are saved but do NOT take effect until the adapter restarts or the PC reboots,
    so the script causes no network disconnect. Set $RestartAdapterNow to "true" to apply right away:
    the script schedules a one-time SYSTEM task that restarts the changed adapters ~60 seconds after the
    script finishes (expect a 5-15 second link drop). The delay lets Syncro receive the script result
    before the network drops, so the job doesn't get stuck "In Progress". The task deletes itself.

    The PnPCapabilities registry value persists across reboots and driver updates more reliably than the
    cmdlet alone, but it also greys out the "Allow this device to wake the computer" options. Test
    Wake-on-LAN on one machine first if you rely on it, or set $UseRegistryFallback = $false.

    # SYNCRO SETUP
    This script is intended to be run from the SyncroMSP environment.
    Set the following Syncro script variables:
        $RestartAdapterNow
            Script runtime dropdown, strings "true" or "false" (default).
            If true, restarts each changed adapter ~60 seconds after the script finishes (brief network disconnect).
            If false, settings apply at the next reboot.

        $DisableAdvancedPowerSaving
            Script runtime dropdown, strings "true" or "false" (default).
            If true, also turns off Advanced tab power-saving features (EEE, Green Ethernet, etc.).
            If false, only "Allow the computer to turn off this device" is changed.
#>

# VARIABLES
# These should be defined by Syncro, but we add safety definitions here
if (-not $RestartAdapterNow) { $RestartAdapterNow = "false" }
if (-not $DisableAdvancedPowerSaving) { $DisableAdvancedPowerSaving = "false" }

$UseRegistryFallback = $true

# Advanced tab properties to turn off, matched by RegistryKeyword (same across driver versions and Windows languages)
$keywords = @(
    '*EEE',                       # Energy-Efficient Ethernet (Realtek, Broadcom, Marvell, etc.)
    'EEELinkAdvertisement',       # Energy Efficient Ethernet (Intel)
    'AdvancedEEE',                # Advanced EEE (Realtek)
    'EnableGreenEthernet',        # Green Ethernet (Realtek)
    'GigaLite',                   # Gigabit Lite (Realtek)
    'PowerSavingMode',            # Power Saving Mode (Realtek)
    'ULPMode',                    # Ultra Low Power Mode (Intel)
    'SipsEnabled',                # System Idle Power Saver (Intel)
    'AutoPowerSaveModeEnabled',   # Link Speed Battery Saver (Intel)
    'ReduceSpeedOnPowerDown',     # Reduce Speed On Power Down (Intel)
    '*SelectiveSuspend'           # Selective Suspend (USB NICs and docks)
)

# Fallback for drivers with non-standard keywords
$displayNames = @(
    'Energy-Efficient Ethernet', 'Energy Efficient Ethernet', 'Advanced EEE', 'Green Ethernet',
    'Power Saving Mode', 'Gigabit Lite', 'Ultra Low Power Mode', 'System Idle Power Saver',
    'Link Speed Battery Saver', 'Reduce Speed On Power Down', 'Selective Suspend'
)

$classKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'

# PhysicalMediaType, not MediaType: many Wi-Fi adapters report MediaType 802.3
$toRestart = @()
$nics = Get-NetAdapter -Physical | Where-Object { $_.PhysicalMediaType -eq '802.3' -and $_.Status -ne 'Disabled' }

if (-not $nics) {
    Write-Output 'No enabled wired physical adapters found.'
    exit 0
}

foreach ($nic in $nics) {
    $changed = $false

    # --- Power Management tab: "Allow the computer to turn off this device to save power" ---
    # AllowComputerToTurnOffDevice isn't a parameter of Set-NetAdapterPowerManagement;
    # it has to be set on the object and piped back in.
    $pm = Get-NetAdapterPowerManagement -Name $nic.Name -ErrorAction SilentlyContinue
    if ($pm -and $pm.AllowComputerToTurnOffDevice -eq 'Enabled') {
        try {
            $pm.AllowComputerToTurnOffDevice = 'Disabled'
            $pm | Set-NetAdapterPowerManagement -NoRestart -ErrorAction Stop
            Write-Output "$($nic.Name): Allow computer to turn off device -> Disabled"
            $changed = $true
        } catch {
            Write-Output "$($nic.Name): Could not set power management via cmdlet ($($_.Exception.Message))"
        }
    }

    # Registry: PnPCapabilities = 24 (0x18) keeps the setting off across reboots
    if ($UseRegistryFallback) {
        $drvKey = Get-ChildItem $classKey -ErrorAction SilentlyContinue | Where-Object {
            (Get-ItemProperty $_.PSPath -Name NetCfgInstanceId -ErrorAction SilentlyContinue).NetCfgInstanceId -eq $nic.InterfaceGuid
        } | Select-Object -First 1

        if ($drvKey) {
            $current = (Get-ItemProperty $drvKey.PSPath -Name PnPCapabilities -ErrorAction SilentlyContinue).PnPCapabilities
            if ($current -ne 24) {
                Set-ItemProperty -Path $drvKey.PSPath -Name PnPCapabilities -Value 24 -Type DWord
                Write-Output "$($nic.Name): PnPCapabilities $current -> 24"
                $changed = $true
            }
        } else {
            Write-Output "$($nic.Name): Driver registry key not found; skipped PnPCapabilities"
        }
    }

    # --- Advanced tab: link power-saving features (opt-in) ---
    if ($DisableAdvancedPowerSaving -eq "true") {
        $props = Get-NetAdapterAdvancedProperty -Name $nic.Name -ErrorAction SilentlyContinue |
            Where-Object { $keywords -contains $_.RegistryKeyword -or $displayNames -contains $_.DisplayName }

        foreach ($prop in $props) {
            # Realtek uses "Disabled", Intel often uses "Off"
            $off = @('Disabled', 'Off') | Where-Object { $prop.ValidDisplayValues -contains $_ } | Select-Object -First 1
            if ($off -and $prop.DisplayValue -ne $off) {
                try {
                    Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $prop.RegistryKeyword -DisplayValue $off -NoRestart -ErrorAction Stop
                    Write-Output "$($nic.Name): $($prop.DisplayName) -> $off"
                    $changed = $true
                } catch {
                    Write-Output "$($nic.Name): Failed to set $($prop.DisplayName) ($($_.Exception.Message))"
                }
            }
        }
    }

    if (-not $changed) {
        Write-Output "$($nic.Name): Already compliant, no changes"
    } elseif ($RestartAdapterNow -eq "true") {
        $toRestart += $nic.Name
    } else {
        Write-Output "$($nic.Name): Changes saved; will apply at next reboot"
    }
}

# Schedule the adapter restart for after the script exits, so Syncro gets the result before the network drops
if ($toRestart.Count -gt 0) {
    $taskName = 'GMITS - Restart NICs (Disable-NicPowerSaving)'
    $names = ($toRestart | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ','
    $cmd = "try { Restart-NetAdapter -Name $names -Confirm:`$false } finally { Unregister-ScheduledTask -TaskName '$taskName' -Confirm:`$false }"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))

    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded"
    $trigger   = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(60)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
        Write-Output "Adapter restart scheduled in ~60 seconds for: $($toRestart -join ', ')"
    } catch {
        Write-Output "Failed to schedule adapter restart ($($_.Exception.Message)). Changes will apply at next reboot."
    }
}

Get-NetAdapter -Physical | Where-Object { $_.PhysicalMediaType -eq '802.3' } | Select-Object Name, InterfaceDescription, Status, LinkSpeed | Format-Table -AutoSize