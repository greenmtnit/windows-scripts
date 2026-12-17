<#
.SYNOPSIS
    Finds installed Microsoft Office / Microsoft 365 versions and writes them to a Syncro asset field.

.DESCRIPTION
    Reads the 32-bit and 64-bit Uninstall keys under HKLM and looks for:
      - Microsoft Office*        (MSI and Click-to-Run Office, e.g. Office 2016/2019/2021/2024)
      - Microsoft 365 Apps*      (Microsoft 365 Apps for business/enterprise)
      - Microsoft 365 - *        (Microsoft 365 Family/Personal consumer installs)

    Entries flagged SystemComponent = 1 (hidden sub-components such as proofing tools and
    shared components) are excluded, and duplicates are removed.

    The results are joined into one comma-separated string and written to the
    "MSOfficeVersions" asset custom field. If nothing is found, the field is set to
    "None found" so old values don't linger after Office is removed.

.NOTES
    Author:       Green Mountain IT Solutions
    Limitations:  Only checks machine-wide (HKLM) installs. Per-user installs (HKCU) and
                  Microsoft Store versions of Office are not detected.
#>

Import-Module $env:SyncroModule

# Get installed Office products from the registry (32-bit and 64-bit Uninstall keys)
$msOfficeVersions = Get-ItemProperty HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*,
                                     HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\* |
    Where-Object { $_.DisplayName -and $_.SystemComponent -ne 1 } |
    Where-Object { $_.DisplayName -like "Microsoft Office*" -or
                   $_.DisplayName -like "Microsoft 365 Apps*" -or
                   $_.DisplayName -like "Microsoft 365 - *" } |
    Select-Object -ExpandProperty DisplayName -Unique

if (-not $msOfficeVersions) { $msOfficeVersions = "None found" }

# Output the results
Write-Host "Found these versions of Office:"
$msOfficeVersions

# Write to the Syncro asset field
Set-Asset-Field -Name "MSOfficeVersions" -Value ($msOfficeVersions -join ", ")