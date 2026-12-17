<#
BROKEN SCRIPT - KNOWN ISSUE (Dec 2026): Taskbar widgets part does NOT work on Windows 11 24H2/25H2.

Setting HKLM\SOFTWARE\Policies\Microsoft\Dsh\AllowNewsAndInterests fails with
"Attempted to perform an unauthorized operation", even when running as SYSTEM.

Cause: Windows' UCPD driver (UserChoice Protection Driver, UCPD.sys) blocks scripts
(PowerShell, reg.exe, etc.) from writing this value. It is not a permissions problem
on the key. Other values in the same key (e.g. DisableWidgetsOnLockScreen) still
write fine, so the lock screen part of this script still works.

Group Policy is still allowed to set it. Workarounds, if ever needed:
  - Intune: Settings Catalog > Widgets > "Allow widgets" = Not allowed
  - Local Group Policy via Microsoft's LGPO.exe (Security Compliance Toolkit),
    or gpedit.msc > Computer Configuration > Administrative Templates >
    Windows Components > Widgets > Allow widgets = Disabled
  - Disabling UCPD (not recommended)

Decided not worth fixing for now.


Disable-DesktopAndLockscreenWidgets.ps1

Removes widgets from both the taskbar and the lock screen for all users.
Designed to remove those little widgets that display news, weather, and entertainment.

Uses the machine-wide "Allow widgets" and "Disable Widgets On Lock Screen" policies
(HKLM\SOFTWARE\Policies\Microsoft\Dsh), so it applies to every user on the PC.

Must run as SYSTEM (or admin) to write HKLM.

By default, only runs on Windows installs less than 14 days old.
Uses the ORIGINAL install date (checks the "Source OS" registry keys left by in-place upgrades),
so a machine that recently got a feature update doesn't look like a new install.

By default, changes apply at next sign-in or reboot.

# SYNCRO SETUP
Set the following Syncro script variables:
    $DateCheck
        Script runtime dropdown, strings "true" (default) or "false".
        If true, only runs on installs less than $ThresholdDays old.
        If false, skips the date check and runs on all machines.

    $ThresholdDays
        Script runtime variable, number of days (default 14).
        Installs younger than this are considered new by $DateCheck.

    $RestartExplorer
        Script runtime dropdown, strings "true" or "false" (default).
        If true, restarts Explorer for all signed-in users so the taskbar change shows right away.
        Users' open File Explorer windows will close.
#>

# ==================================
# Function Definitions
# ==================================

# Used to handle SyncroMSP's scripting variables, which are strings, not true Booleans
function ConvertTo-Boolean {
    param (
        [string]$value
    )
    switch ($value.ToLower()) {
        'true' { return $true }
        '1' { return $true }
        't' { return $true }
        'y' { return $true }
        'yes' { return $true }
        'false' { return $false }
        '0' { return $false }
        'f' { return $false }
        'n' { return $false }
        'no' { return $false }
        default { throw "Invalid boolean string: $value" }
    }
}

# Restarts Explorer for every signed-in user.
# Explorer is killed and Windows (Winlogon) restarts it in each user's own session.
# If it doesn't come back for a user, it is started for them with a one-time scheduled task.
function Restart-ExplorerAllUsers {
    $explorers = Get-CimInstance Win32_Process -Filter "Name = 'explorer.exe'"
    if (-not $explorers) {
        Write-Host "No users signed in. Skipping Explorer restart."
        return
    }

    # Record who owns each Explorer before killing it
    $sessions = foreach ($proc in $explorers) {
        $owner = Invoke-CimMethod -InputObject $proc -MethodName GetOwner
        if ($owner.ReturnValue -eq 0) {
            [pscustomobject]@{ SessionId = $proc.SessionId; User = "$($owner.Domain)\$($owner.User)" }
        }
    }
    $sessions = $sessions | Sort-Object SessionId -Unique

    Write-Host "Restarting Explorer for: $(($sessions.User) -join ', ')"
    $explorers | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

    Start-Sleep -Seconds 10

    foreach ($s in $sessions) {
        $running = Get-CimInstance Win32_Process -Filter "Name = 'explorer.exe' AND SessionId = $($s.SessionId)"
        if ($running) {
            Write-Host "Explorer restarted for $($s.User)"
            continue
        }

        # Fallback: start Explorer as the user via a one-time scheduled task
        Write-Host "Explorer did not restart on its own for $($s.User). Starting it manually."
        $taskName = "GMITS - Start Explorer ($($s.SessionId))"
        try {
            $action    = New-ScheduledTaskAction -Execute "$env:WINDIR\explorer.exe"
            $principal = New-ScheduledTaskPrincipal -UserId $s.User -LogonType Interactive
            Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force -ErrorAction Stop | Out-Null
            Start-ScheduledTask -TaskName $taskName
            Start-Sleep -Seconds 5
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        } catch {
            Write-Host "WARNING: Could not start Explorer for $($s.User) ($($_.Exception.Message)). User should sign out and back in."
        }
    }
}

# ==================================
# Variables
# ==================================

if ($null -ne $env:SyncroModule) {
    # Running in Syncro; import the module
    Import-Module $env:SyncroModule -DisableNameChecking

    # These should be defined by Syncro, but we add safety definitions here
    if (-not $DateCheck) { $DateCheck = "true" }
    if (-not $RestartExplorer) { $RestartExplorer = "false" }

    # Convert Syncro's string variables to boolean
    $DateCheck = ConvertTo-Boolean $DateCheck
    $RestartExplorer = ConvertTo-Boolean $RestartExplorer
}

# If not running in Syncro, handle variables here. You can change these as needed.
else {
    $DateCheck = $true # Set to true to only run on new installs, less than $ThresholdDays old
    $ThresholdDays = 14 # Less than this many days old is considered a new install by $DateCheck
    $RestartExplorer = $false # Set to true to restart Explorer for all signed-in users
}

# ==================================
# Date Check
# ==================================

if (! $DateCheck) { # Skip date check
    Write-Host "Date check disabled. Proceeding without checking install age."
}

else {
    # Find the ORIGINAL Windows install date.
    # Full in-place upgrades (e.g. 23H2 -> 24H2, Windows 10 -> 11, repair installs) reset InstallDate,
    # but each one saves the previous install's details under HKLM\SYSTEM\Setup\Source OS (Updated on ...).
    # The oldest InstallDate across the current install and those keys is the original install date.
    $dates = @((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').InstallDate)
    $dates += Get-ChildItem 'HKLM:\SYSTEM\Setup' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -like 'Source OS*' } |
        ForEach-Object { (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).InstallDate } |
        Where-Object { $_ }
    $installDate = [DateTimeOffset]::FromUnixTimeSeconds(($dates | Measure-Object -Minimum).Minimum).LocalDateTime
    Write-Host "Original Windows install date: $installDate"

    #Define default ThresholdDays
    if (! $ThresholdDays) {
        Write-Host "`$ThresholdDays is not set. Using default value."
        $ThresholdDays = 14
    }

    # calculate cutoff date
    $cutoffDate = (Get-Date).AddDays(-$ThresholdDays)

    if ($installDate -lt $cutoffDate) {
        Write-Host "This does not appear to be a new install. Exiting!"
        exit 0
    }
    else {
        Write-Host "This appears to be a new install. Proceeding!"
    }
}

# ==================================
# Apply Policies
# ==================================

$registryPath = "HKLM:\SOFTWARE\Policies\Microsoft\Dsh"

if (-not (Test-Path $registryPath)) {
    New-Item -Path $registryPath -Force | Out-Null
}

# "Allow widgets" = Disabled (removes widgets from the taskbar, Win+W, etc.)
Set-ItemProperty -Path $registryPath -Name "AllowNewsAndInterests" -Value 0 -Type DWord

# "Disable Widgets On Lock Screen" = Enabled
Set-ItemProperty -Path $registryPath -Name "DisableWidgetsOnLockScreen" -Value 1 -Type DWord

# Clean up the junk value created by the previous version of this script (wrong -Name)
Remove-ItemProperty -Path $registryPath -Name $registryPath -ErrorAction SilentlyContinue

Write-Host "Widget policies applied."

if ($RestartExplorer) {
    Restart-ExplorerAllUsers
}
else {
    Write-Host "Changes will apply at next sign-in or reboot."
}