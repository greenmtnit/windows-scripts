<# 
    Get-HardwareBirthDate.ps1
      
    Determines birth date of a computer asset.

    Uses the warranty start date from Syncro's built-in warranty tracking.
    If the built-in warranty tracking data is missing or Unknown, the script uses fallback methods based on BIOS release date and the OS install date.
    Dates generated with fallback methods are appended with (Estimated)

    Writes the output to a Syncro asset custom field named "Birth Date".

    Overwrite rules:
    - If the existing Birth Date is marked (Estimated) and a valid warranty start date is available,
      the warranty start date ALWAYS overwrites it, regardless of which date is older.
    - Otherwise, the field is only overwritten when the discovered date is older than the existing date.
    
    Syncro Script Variables:
    $AssetBirthDate - Existing Syncro platform asset custom field "Birth Date"
    $AssetWarrantyStartDate - Syncro platform var {{asset_warranty_start_date}} (from built-in warranty tracking)
    
#>

Import-Module $env:SyncroModule

$dateFormat = "MM/dd/yyyy"
$culture    = [System.Globalization.CultureInfo]::InvariantCulture

# Function to check if running in a virtual machine
function Check-VM { 
    $model = (Get-CimInstance Win32_ComputerSystem).Model
    return ($model -match "virtual")
}

# Validate the Syncro warranty start date. $warrantyDate stays $null unless it's present, not "Unknown", and parses as a date.
$warrantyDate = $null
if (($AssetWarrantyStartDate) -and ($AssetWarrantyStartDate -ne "Unknown")) {
    try {
        $warrantyDate = (Get-Date $AssetWarrantyStartDate -ErrorAction Stop).Date
    }
    catch {
        Write-Host "Warranty start date '$AssetWarrantyStartDate' could not be parsed as a date. Ignoring it."
    }
}

# Check if this is a VM. VMs get a fixed value and skip all date logic.
if (Check-VM) {
    Write-Host "This is a virtual machine."
    if ($AssetBirthDate -eq "N/A (VM)") {
        Write-Host "Birth Date field already set to N/A (VM). No update needed."
        Exit 0
    }
    Write-Host "Writing value N/A (VM) to asset Birth Date field"
    Set-Asset-Field -Name "Birth Date" -Value "N/A (VM)"
    Exit 0
}

# Not a VM. Get birth date.
if ($warrantyDate) {
    # Use Syncro built-in warranty tracking data
    $discoveredDate      = $warrantyDate
    $discoveredBirthDate = $discoveredDate.ToString($dateFormat, $culture)
    Write-Host "Found birth date $discoveredBirthDate from Syncro's built-in warranty tracking."
}
else {
    Write-Host "Start date from Syncro's built-in warranty tracking is not present, Unknown, or invalid. Using fallback methods."
    
    # BIOS release date and OS install date (both returned as DateTime objects)
    $biosDate      = (Get-CimInstance -ClassName Win32_BIOS).ReleaseDate
    $osInstallDate = (Get-CimInstance -ClassName Win32_OperatingSystem).InstallDate

    # Use the older of the two as a best guess for age (compared as dates, not strings)
    if ($biosDate -and ($biosDate -lt $osInstallDate)) {
        $discoveredDate = $biosDate.Date
        Write-Host "Using BIOS date as estimated birth date: $($discoveredDate.ToString($dateFormat, $culture))"
    }
    else {
        $discoveredDate = $osInstallDate.Date
        Write-Host "Using OS install date as estimated birth date: $($discoveredDate.ToString($dateFormat, $culture))"
    }
    $discoveredBirthDate = $discoveredDate.ToString($dateFormat, $culture) + " (Estimated)"
}

# SANITY CHECK - decide whether to overwrite an existing value
if ($AssetBirthDate) {
    
    Write-Host "Found existing Birth Date field value: $AssetBirthDate"

    $existingIsEstimated = $AssetBirthDate -match "Estimated"

    if ($existingIsEstimated -and $warrantyDate) {
        # Existing value is only an estimate and we now have real warranty data. Always replace it.
        Write-Host "Existing Birth Date is estimated and a valid warranty start date is available. Will overwrite with warranty start date."
    }
    else {
        # Pull just the date portion out of the existing value (strips "(Estimated)" if present)
        $existingDate = $null
        if ($AssetBirthDate -match "(\d{2}/\d{2}/\d{4})") {
            try {
                $existingDate = [datetime]::ParseExact($matches[1], $dateFormat, $culture)
            }
            catch {
                $existingDate = $null
            }
        }

        if (-not $existingDate) {
            Write-Host "Existing Birth Date value is not a recognizable date. Will overwrite."
        }
        elseif ($discoveredDate -gt $existingDate) { 
            # Discovered birth date is newer than existing date. Older value is likely more accurate, so don't overwrite it.
            Write-Host "Warning! The discovered birth date is newer than the existing asset Birth Date field. Will not overwrite."
            Exit 0
        }
        elseif ($discoveredDate -eq $existingDate) {
            # Dates are the same. No update needed.
            Write-Host "Discovered birth date is the same as the existing asset Birth Date field. No update needed."
            Exit 0
        }
        else {
            Write-Host "Discovered birth date is older than existing asset Birth Date field. Will overwrite."
        }
    }
}

# Write birth date to asset custom field
Write-Host "Writing value $discoveredBirthDate to asset Birth Date field"
Set-Asset-Field -Name "Birth Date" -Value "$discoveredBirthDate"