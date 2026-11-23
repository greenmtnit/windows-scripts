Import-Module $env:SyncroModule

# SYNCRO VARIABLES
# $token    - NodePing check token
# $checkID  - NodePing check ID
# $Recreate - "true" or "false" (default "false"). "true" = delete and recreate an EXISTING task.
#             If no task exists, "true" does nothing.

$taskName = "NodePing Heartbeat Monitor"

# RECREATE PARAMETER
# Syncro passes strings, so treat anything other than "true" as false
$doRecreate = ("$Recreate".Trim().ToLower() -eq 'true')

# CHECK FOR EXISTING
$taskExists = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue

if ($doRecreate -and -not $taskExists) {
    Write-Host "Recreate requested, but no scheduled task named '$taskName' exists. Nothing to do. Exiting script."
    exit
}

if ($taskExists -and -not $doRecreate) {
    Write-Host "Scheduled task '$taskName' already exists. Exiting script."
    exit
}

# GRACE PERIOD CHECK
# Check if we're in the grace period. If the grace period key is missing, create it.
$parentKeyPath = "HKLM:\SOFTWARE\Green Mountain IT Solutions"
$subKeyPath = "$parentKeyPath\Scripts"
$registryValueName = "NodePingSetupDate"

# Check if the install date registry value exists
$existingValue = Get-ItemProperty -Path $subKeyPath -Name $registryValueName -ErrorAction SilentlyContinue

#Create the value if it does not exist
if ($existingValue -eq $null) {
    # Ensure the parent key exists
    if (-not (Test-Path -Path $parentKeyPath)) {
        New-Item -Path $parentKeyPath -Force | Out-Null
    }

    # Ensure the sub key exists
    if (-not (Test-Path -Path $subKeyPath)) {
        New-Item -Path $subKeyPath -Force | Out-Null
    }

    # Get today's date
    $todayDate = Get-Date -Format "yyyy-MM-dd"

    # Set the registry value
    New-ItemProperty -Path $subKeyPath -Name $registryValueName -Value $todayDate -PropertyType String -Force | Out-Null
    
    # Suppress RMM alerts, since we just started the grace period
    Write-Host "Grace period just began! Supressing RMM Alerts"
    $throwRMMAlerts = $false
} 

else { 
    # Retrieve the date if the reg key exists and calculate the difference from today's date
    $registryDate = Get-Date $existingValue.$registryValueName
    $todayDate = Get-Date
    $dateDifference = ($todayDate - $registryDate).Days

    if ($dateDifference -gt 5) {
        $throwRMMAlerts = $true
    }
    else {
        # Suppress RMM alerts
        Write-Host "Still in grace period. Supressing RMM Alerts"
        $throwRMMAlerts = $false
    }
}

# CHECK VARS
# (Checked BEFORE deleting anything, so a bad Recreate run never leaves the machine with no task)
if ([string]::IsNullOrWhiteSpace($token) -or [string]::IsNullOrWhiteSpace($checkID)) {
    if ($throwRMMAlerts) {
        Rmm-Alert -Category 'NodePing Script Issue' -Body 'Token or checkID is blank or null.'
    }
	Write-Host "Token or checkID is blank or null. Exiting script."
    exit 1 	
}

# HEARTBEAT INTERVAL
# Hyper-V VMs push every 2 minutes; everything else (hosts, physical servers) every 1 minute.
# The NodePing check interval must match: 2 min for VMs, 1 min for everything else.
$cs = Get-CimInstance -ClassName Win32_ComputerSystem
$isHyperVVM = ($cs.Manufacturer -match 'Microsoft') -and ($cs.Model -match 'Virtual Machine')

if ($isHyperVVM) { $intervalMinutes = 2 } else { $intervalMinutes = 1 }
Write-Host "Detected: $($cs.Manufacturer) / $($cs.Model). Hyper-V VM: $isHyperVVM. Heartbeat every $intervalMinutes minute(s)."

# DELETE EXISTING TASK (Recreate only)
if ($doRecreate -and $taskExists) {
    try {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop
        Write-Host "Deleted existing scheduled task '$taskName' for recreation."
    }
    catch {
        if ($throwRMMAlerts) {
            Rmm-Alert -Category 'NodePing Script Issue' -Body "Failed to delete existing scheduled task for recreation: $($_.Exception.Message)"
        }
        Write-Host "Failed to delete existing scheduled task. Exiting script."
        exit 1
    }
}

# CREATE SCHEDULED TASK
try {
    $heartbeatURL = "https://push.nodeping.com/v1?id=$checkID&checktoken=$token"
    Write-Host "Using URL $heartbeatURL"
    # -TimeoutSec 20 makes the request give up before the 30-second task limit kills it
    $taskAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -NonInteractive -Command `"[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -URI `'$heartbeatURL`' -Method POST -UseBasicParsing -TimeoutSec 20`""
    $taskTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $intervalMinutes)
    $taskSettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Seconds 30) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $description = "Sends uptime check to NodePing every $intervalMinutes minute(s)"
    Register-ScheduledTask `
        -TaskName $taskName `
        -Action $taskAction `
        -Trigger $taskTrigger `
        -Settings $taskSettings `
        -Description $description `
        -User "System" `
        -ErrorAction Stop | Out-Null
}

catch {
    # If we just deleted a working task, always alert - the machine now has no heartbeat
    if ($throwRMMAlerts -or $doRecreate) {
        Rmm-Alert -Category 'NodePing Script Issue' -Body "Failed to create scheduled task: $($_.Exception.Message)"
    }
	Write-Host "Failed to create scheduled task."
    exit 1 	
}

# Run the scheduled task manually once, to start the check passing in Nodeping
Start-ScheduledTask $taskName

if ($doRecreate) {
    Write-Host "Successfully recreated NodePing scheduled task (every $intervalMinutes min, 30-second limit)."
}
else {
    Write-Host "Successfully created NodePing scheduled task (every $intervalMinutes min, 30-second limit)."
}