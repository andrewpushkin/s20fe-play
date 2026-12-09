# Keeps the phone attached to WSL through usbipd-win, whatever mode it is in.
#
# The phone re-enumerates with a different USB identity in each mode (Android/adb,
# Samsung download mode, Mu-Silicium UEFI mass storage, Linux NCM gadget), and
# usbipd only forwards devices that were "bound" by an administrator. This loop
# runs elevated, binds every phone-like device and attaches it to WSL.
#
# Started by `make usb` (one UAC prompt). Close the window to stop it.
param(
    [string]$Distro = "",
    [string]$BusIds = ""          # comma-separated ports the phone was seen on, e.g. "5-2"
)

$ErrorActionPreference = "Continue"
$usbipd = Join-Path $env:ProgramFiles "usbipd-win\usbipd.exe"
if (-not (Test-Path $usbipd)) { Write-Host "usbipd-win is not installed"; Read-Host "Enter to exit"; exit 1 }

# Samsung, Linux Foundation (Linux USB gadget), Microsoft and Qualcomm (UEFI USB stacks), Google (adb)
$vendorIds = @("04e8", "1d6b", "045e", "05c6", "18d1")
$ports = @($BusIds -split "," | Where-Object { $_ -ne "" })

$Host.UI.RawUI.WindowTitle = "S20 FE -> WSL USB bridge (close to stop)"
Write-Host "Forwarding phone USB devices to WSL. Vendor IDs: $($vendorIds -join ', '); ports: $($ports -join ', ')"
Write-Host "Leave this window open while flashing/installing. Close it when done."

$wslArgs = @("--wsl")
if ($Distro) { $wslArgs += $Distro }

while ($true) {
    try {
        $state = & $usbipd state | ConvertFrom-Json
    } catch {
        Start-Sleep -Seconds 2; continue
    }
    foreach ($d in $state.Devices) {
        if (-not $d.BusId) { continue }                       # persisted but not connected
        $vid = ""
        if ($d.InstanceId -match '^USB\\VID_([0-9A-Fa-f]{4})') { $vid = $Matches[1].ToLower() }
        $wanted = ($vendorIds -contains $vid) -or ($ports -contains $d.BusId)
        if (-not $wanted) { continue }
        if ($d.Description -match 'Bluetooth|WebCam|Camera') { continue }

        if (-not $d.PersistedGuid) {
            Write-Host "$(Get-Date -Format T) bind   $($d.BusId) $vid $($d.Description)"
            & $usbipd bind --busid $d.BusId | Out-Host
        }
        if (-not $d.ClientIPAddress) {
            Write-Host "$(Get-Date -Format T) attach $($d.BusId) $vid $($d.Description)"
            & $usbipd attach @wslArgs --busid $d.BusId 2>&1 | Out-Host
            if ($ports -notcontains $d.BusId) { $ports += $d.BusId }
        }
    }
    Start-Sleep -Seconds 1
}
