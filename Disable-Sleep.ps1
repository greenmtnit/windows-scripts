<#
.SYNOPSIS
    Disables sleep and hibernate (on AC power) and sets the display timeout to 10 minutes on desktops.

.DESCRIPTION
    Detects whether the device is a laptop and exits without changes if so, unless the
    force option is set. Laptop detection uses three checks, and any one of them is enough:
      1. BIOS chassis type (Win32_SystemEnclosure)
      2. PCSystemType / PCSystemTypeEx (Win32_ComputerSystem)
      3. Internal ACPI battery (PNP0C0A). A USB-connected UPS shows up as a HID battery,
         not ACPI, so a desktop on a UPS is not treated as a laptop.

    On desktops (or when forced), the script changes the active power plan only:
      - Sleep after (AC): Never
      - Hibernate after (AC): Never
      - Turn off display after (AC): 10 minutes
    Battery (DC) settings are never changed, including when force is used on a laptop.
    A forced laptop will still sleep, hibernate and turn off the display on its normal
    schedule when running on battery.

    Current values are shown before and after the change.

.PARAMETER force
    Syncro runtime variable. Set to "true" to skip the laptop check. Only the AC
    (plugged-in) settings are changed; battery (DC) settings are left as they are.

.NOTES
    Author:       Green Mountain IT Solutions
    Last updated: 2026-12-17
    Changes:      Better laptop detection (chassis type + ACPI battery, UPS-safe), hibernate
                  timeout disabled, powercfg error checking, rounding fix, /change syntax.

    Exit codes:
      0 = Success, or skipped because the device is a laptop
      1 = A powercfg command failed
#>

function Get-PowerSettings {

    # Convert a hexadecimal value in seconds to minutes (rounds up so short timeouts don't show as 0)
    function Convert-HexToMinutes {
        param (
            [string]$hexValue
        )
        [math]::Ceiling([convert]::ToInt32($hexValue, 16) / 60)
    }

    # Get a power setting index and convert it to minutes
    function Get-PowerSettingIndexInMinutes {
        param (
            [string]$subgroup,
            [string]$setting,
            [string]$pattern
        )
        powercfg /q SCHEME_CURRENT $subgroup $setting | Select-String -Pattern $pattern | ForEach-Object {
            $hexValue = $_.Line.Split(':')[1].Trim()
            Convert-HexToMinutes -hexValue $hexValue
        }
    }

    # "Sleep after"
    $SleepAfterAC = Get-PowerSettingIndexInMinutes -subgroup "SUB_SLEEP" -setting "STANDBYIDLE" -pattern "Current AC Power Setting Index"
    $SleepAfterDC = Get-PowerSettingIndexInMinutes -subgroup "SUB_SLEEP" -setting "STANDBYIDLE" -pattern "Current DC Power Setting Index"

    # "Hibernate after"
    $HibernateAfterAC = Get-PowerSettingIndexInMinutes -subgroup "SUB_SLEEP" -setting "HIBERNATEIDLE" -pattern "Current AC Power Setting Index"

    # "Turn off display after"
    $TurnOffDisplayAC = Get-PowerSettingIndexInMinutes -subgroup "SUB_VIDEO" -setting "VIDEOIDLE" -pattern "Current AC Power Setting Index"
    $TurnOffDisplayDC = Get-PowerSettingIndexInMinutes -subgroup "SUB_VIDEO" -setting "VIDEOIDLE" -pattern "Current DC Power Setting Index"

    # Output the results
    "Sleep after (AC): $SleepAfterAC minutes"
    "Sleep after (DC): $SleepAfterDC minutes"
    "Hibernate after (AC): $HibernateAfterAC minutes"
    "Turn off display after (AC): $TurnOffDisplayAC minutes"
    "Turn off display after (DC): $TurnOffDisplayDC minutes"
}

function Test-IsLaptop {
    $reasons = @()

    # 1. Chassis type reported by the BIOS
    # 8=Portable, 9=Laptop, 10=Notebook, 11=Hand Held, 14=Sub Notebook,
    # 30=Tablet, 31=Convertible, 32=Detachable
    $laptopChassis = 8, 9, 10, 11, 14, 30, 31, 32
    $chassis = (Get-CimInstance -ClassName Win32_SystemEnclosure).ChassisTypes
    if ($chassis | Where-Object { $_ -in $laptopChassis }) {
        $reasons += "Chassis type ($($chassis -join ', '))"
    }

    # 2. PC system type (2 = Mobile, 8 = Slate in PCSystemTypeEx)
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    if ($cs.PCSystemType -eq 2 -or $cs.PCSystemTypeEx -in 2, 8) {
        $reasons += "PCSystemType ($($cs.PCSystemType)/$($cs.PCSystemTypeEx))"
    }

    # 3. Internal ACPI battery (PNP0C0A). UPS batteries come in over USB/HID
    #    ("HID UPS Battery"), not ACPI, so they don't match here.
    $acpiBattery = Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPClass = 'Battery'" -ErrorAction SilentlyContinue |
        Where-Object { $_.DeviceID -like 'ACPI\PNP0C0A*' -and $_.Present }
    if ($acpiBattery) {
        $reasons += "Internal ACPI battery"
    }

    if ($reasons) {
        Write-Host "Laptop detected: $($reasons -join '; ')"
        return $true
    }
    return $false
}

# Laptop check
if ($force -eq "true") {
    Write-Host "NOTICE: Force is set. Skipping laptop check!"
    Write-Host "NOTICE: Only AC (plugged-in) settings will be changed. Battery (DC) settings are not changed.`n"
}
elseif (Test-IsLaptop) {
    Write-Host "This is a laptop. Will not disable sleep. You can set the FORCE option to "true" to override this. Exiting"
    exit 0
}

# Show current values
Write-Host "Current Values"
Get-PowerSettings

Write-Host "`nDisabling Sleep..."
powercfg.exe /change standby-timeout-ac 0
if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: Failed to disable sleep (powercfg exit code $LASTEXITCODE)"; exit 1 }

Write-Host "Disabling Hibernate timeout..."
powercfg.exe /change hibernate-timeout-ac 0
if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: Failed to disable hibernate timeout (powercfg exit code $LASTEXITCODE)"; exit 1 }

Write-Host "Setting display timeout to 10 minutes..."
powercfg.exe /change monitor-timeout-ac 10
if ($LASTEXITCODE -ne 0) { Write-Host "ERROR: Failed to set display timeout (powercfg exit code $LASTEXITCODE)"; exit 1 }

Write-Host "`nUpdated Values`nNote: 0 means never."
Get-PowerSettings