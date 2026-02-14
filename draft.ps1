<#
.SYNOPSIS
    Configures Windows iSCSI and MPIO for Pure Storage FlashArray.
    
.DESCRIPTION
    Automates iSCSI service setup, MPIO feature installation, 
    Best Practice registry timeouts, and Target Portal connections.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true, HelpMessage="Enter the FlashArray iSCSI VIPs or Controller IPs")]
    [string[]]$FlashArrayIPs,

    [Parameter()]
    [switch]$ForceReboot
)

process {
    Write-Host "--- Starting Pure Storage iSCSI Configuration ---" -ForegroundColor Cyan

    # 1. Ensure iSCSI Service is Running
    Write-Verbose "Configuring iSCSI Initiator Service..."
    $iscsiService = Get-Service -Name MSiSCSI
    Set-Service -Name MSiSCSI -StartupType Automatic
    if ($iscsiService.Status -ne 'Running') {
        Start-Service -Name MSiSCSI
        Start-Sleep -Seconds 2 # Allow service to initialize
    }

    # 2. Install and Configure MPIO
    if (!(Get-WindowsOptionalFeature -Online -FeatureName MultiPathIO).State -eq 'Enabled') {
        Write-Host "Installing MPIO Feature..." -ForegroundColor Yellow
        Enable-WindowsOptionalFeature -Online -FeatureName MultiPathIO -All -NoRestart
        $MPIONeeded = $true
    }

    # Set Pure Storage Specific MPIO Hardware ID
    # Note: Pure requires exactly 8 chars for Vendor and 16 for Product (padded with spaces)
    Write-Verbose "Setting MSDSM Hardware ID for Pure Storage..."
    try {
        New-MSDSMSupportedHW -VendorId "PURE    " -ProductId "FlashArray      " -ErrorAction SilentlyContinue
    } catch {
        Write-Verbose "MSDSM ID already exists or failed to apply."
    }

    # 3. Apply Pure Storage Best Practice Registry Timeouts
    Write-Host "Applying Best Practice Registry Timeouts..." -ForegroundColor Gray
    $RegistryPaths = @(
        @{Path="HKLM:\SYSTEM\CurrentControlSet\Services\Disk"; Name="TimeOutValue"; Value=60},
        @{Path="HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e97b-e325-11ce-bfc1-08002be10318}\0000"; Name="LinkDownTime"; Value=5} # This path varies; simplified for example
    )

    foreach ($Reg in $RegistryPaths) {
        if (Test-Path $Reg.Path) {
            Set-ItemProperty -Path $Reg.Path -Name $Reg.Name -Value $Reg.Value
        }
    }

    # 4. Configure Target Portals and Connect
    foreach ($IP in $FlashArrayIPs) {
        Write-Host "Processing Portal: $IP" -ForegroundColor White
        
        # Add Portal if it doesn't exist
        if (!(Get-IscsiTargetPortal -TargetPortalAddress $IP -ErrorAction SilentlyContinue)) {
            try {
                New-IscsiTargetPortal -TargetPortalAddress $IP
            } catch {
                Write-Error "Failed to add portal $IP. Check network connectivity."
                continue
            }
        }

        # Connect to discovered targets
        $targets = Get-IscsiTarget | Where-Object { $_.PortalAddresses -contains $IP }
        foreach ($target in $targets) {
            if ($target.IsConnected -eq $false) {
                Write-Host "Connecting to $($target.NodeAddress)..." -ForegroundColor Green
                Connect-IscsiTarget -NodeAddress $target.NodeAddress `
                                    -IsPersistent $true `
                                    -IsMultipathEnabled $true `
                                    -TargetPortalAddress $IP
            } else {
                Write-Verbose "Already connected to $($target.NodeAddress)."
            }
        }
    }

    # 5. Final Reboot Logic
    if ($MPIONeeded) {
        if ($ForceReboot) {
            Write-Host "Rebooting system to finalize MPIO installation..." -ForegroundColor Red
            Restart-Computer -Force
        } else {
            Write-Warning "MPIO was installed. A reboot is REQUIRED to activate multipathing."
        }
    }

    Write-Host "--- Configuration Complete ---" -ForegroundColor Cyan
}
