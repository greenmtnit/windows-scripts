<#

Disable-FirewallAccessPrompts.ps1

.SYNOPSIS
    Disables Windows Firewall "Do you want to allow public and private networks to access this app?" prompts.
    Inbound connections will be blocked silently instead. 
    That should be fine for most apps, since most do not actually require inbound connections.
    The popups can cause a loop when Evo Security End User Elevation is installed, so it's desirable to disable them.

#>

# Disable Windows Firewall "allow access" notifications on all profiles
$fwProfiles = 'Domain', 'Private', 'Public'

foreach ($p in $fwProfiles) {
 $key = "HKLM:\SOFTWARE\Policies\Microsoft\WindowsFirewall\${p}Profile"
 if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
 New-ItemProperty -Path $key -Name 'DisableNotifications' -Value 1 -PropertyType DWord -Force | Out-Null
}

Set-NetFirewallProfile -Profile $fwProfiles -NotifyOnListen False

# Verify the effective setting (should show False for all three)
Get-NetFirewallProfile -PolicyStore ActiveStore | Select-Object Name, NotifyOnListen
