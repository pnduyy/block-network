#Requires -Version 5.1
#Requires -RunAsAdministrator

<#
.SYNOPSIS
    Lock the network for the whole machine: block everything, or allow only one Wi-Fi network.
.DESCRIPTION
    Main layer = lock the Net device class. Firewall is only a second layer.

    Block (block everything), two device modes:
      - Disable : hardware network devices are disabled. An admin can re-enable them
                  in Device Manager (a standard user cannot).
      - Remove  : hardware network devices are uninstalled. While the Net class is locked
                  Windows cannot install them again, so there is nothing to re-enable,
                  not even after "Scan for hardware changes" or a restart.
      Both modes also:
      1. Net class lock : Device Installation policy denies the Net class
                          {4d36e972-e325-11ce-bfc1-08002be10318}: no NEW network device can be
                          installed (USB Wi-Fi, USB LAN, phone USB tethering, docks...).
      2. Old devices    : network devices not plugged in now (installed before) are removed,
                          so plugging them again needs a new install -> denied by step 1.
      3. Wi-Fi filter   : every Wi-Fi network is denied, even if a Wi-Fi card comes back.
      4. Firewall       : 2 rules block all inbound and outbound traffic (second layer).

    WifiOnly (allow only one Wi-Fi SSID, block every other network):
      Same steps 1 and 2. The Wi-Fi card(s) stay enabled, every other hardware network device
      is disabled. WLAN filters allow only the chosen SSID and deny every other Wi-Fi network.
      2 firewall rules block all traffic on Wired + RemoteAccess interfaces (second layer).

    Unblock: removes exactly what this script added (Net class entry, firewall rules, WLAN
    filters), reinstalls the devices it removed (pnputil /scan-devices), resets devices that
    were plugged in while locked (marked "failed install") so they install now, and
    re-enables the devices it disabled.

    Virtual adapters (WAN Miniport, Hyper-V, VPN) are not touched; the firewall covers them.
    State is recorded in HKLM:\SOFTWARE\NetLock.
    WARNING: Block also cuts remote access (RDP, remote PowerShell...) to this machine.
    Run with no parameter for the menu, or pass -Action.
.PARAMETER Action
    Block, WifiOnly, Unblock or Status. Omit to show the menu.
.PARAMETER DeviceMode
    With -Action Block: Disable (default) or Remove.
.PARAMETER Ssid
    Wi-Fi name to allow, required with -Action WifiOnly.
.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\block-unblock_network.ps1
.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\block-unblock_network.ps1 -Action Block -DeviceMode Remove
.EXAMPLE
    powershell.exe -ExecutionPolicy Bypass -File .\block-unblock_network.ps1 -Action WifiOnly -Ssid "Office WiFi"
#>

[CmdletBinding()]
param(
    [ValidateSet('Block', 'WifiOnly', 'Unblock', 'Status')]
    [string]$Action,

    [ValidateSet('Disable', 'Remove')]
    [string]$DeviceMode = 'Disable',

    [string]$Ssid
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$StateKey    = 'HKLM:\SOFTWARE\NetLock'
$PolicyKey   = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions'
$DenyKey     = "$PolicyKey\DenyDeviceClasses"
$NetClass    = '{4d36e972-e325-11ce-bfc1-08002be10318}'
# Bus prefixes of real hardware; software devices (SWD\MSRRAS, ROOT\...) are left to the firewall
$HwPattern   = '^(PCI|USB|BTH|SD|ACPI|PCMCIA)\\'
$RuleGroup   = 'NetLock'
$RuleAllOut  = 'NetLock-Block-All-Out'
$RuleAllIn   = 'NetLock-Block-All-In'
$RuleWirOut  = 'NetLock-Block-Wired-Out'
$RuleWirIn   = 'NetLock-Block-Wired-In'
$AllRules    = @($RuleAllOut, $RuleAllIn, $RuleWirOut, $RuleWirIn)
$WifiIfType  = 71   # IANA ifType for IEEE 802.11
$LineWidth   = 62
# Menu mode when -Action is omitted; read here because $PSBoundParameters is per function
$UseMenu     = -not $PSBoundParameters.ContainsKey('Action')

# ======================= TUI =======================

function Write-Line {
    param(
        [string]$Char = '=',
        [ConsoleColor]$Color = 'DarkCyan'
    )
    Write-Host ($Char * $LineWidth) -ForegroundColor $Color
}

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host " >> $Title" -ForegroundColor Yellow
    Write-Line -Char '-' -Color DarkGray
}

function Write-Field {
    param(
        [string]$Label,
        [string]$Value,
        [ConsoleColor]$Color = 'White'
    )
    Write-Host ('   {0,-17}: ' -f $Label) -NoNewline -ForegroundColor Gray
    Write-Host $Value -ForegroundColor $Color
}

function Write-Note {
    param(
        [string]$Text,
        [ValidateSet('Info', 'Warn', 'Error')]
        [string]$Level = 'Info'
    )
    switch ($Level) {
        'Info'  { Write-Host "   (i) $Text" -ForegroundColor Cyan }
        'Warn'  { Write-Host "   (!) $Text" -ForegroundColor Yellow }
        'Error' { Write-Host "   (x) $Text" -ForegroundColor Red }
    }
}

function Wait-Exit {
    # Only pause when the menu was used; -Action runs stay scriptable
    if ([Environment]::UserInteractive -and $UseMenu) {
        Write-Host ''
        Write-Host '   Press Enter to exit...' -NoNewline -ForegroundColor DarkGray
        [void](Read-Host)
    }
}

# ===================== Saved state =====================

function Get-SavedValue {
    param([string]$Name)
    if (-not (Test-Path -Path $StateKey)) { return @() }
    $item = Get-ItemProperty -Path $StateKey -ErrorAction SilentlyContinue
    if ($null -eq $item -or -not ($item.PSObject.Properties.Name -contains $Name)) { return @() }
    return @($item.$Name | Where-Object { $_ })
}

function Set-SavedValue {
    param(
        [string]$Name,
        [string[]]$Value
    )
    if (@($Value).Count -eq 0) { Remove-SavedValue -Name $Name; return }
    if (-not (Test-Path -Path $StateKey)) { New-Item -Path $StateKey -Force | Out-Null }
    New-ItemProperty -Path $StateKey -Name $Name -PropertyType MultiString -Value $Value -Force | Out-Null
}

function Remove-SavedValue {
    param([string]$Name)
    if (Test-Path -Path $StateKey) {
        Remove-ItemProperty -Path $StateKey -Name $Name -ErrorAction SilentlyContinue
    }
}

# ===================== Net class lock (main layer) =====================

function Get-DenyEntry {
    # Value names under DenyDeviceClasses that hold the Net class GUID
    if (-not (Test-Path -Path $DenyKey)) { return @() }
    $item = Get-ItemProperty -Path $DenyKey
    @($item.PSObject.Properties |
        Where-Object { $_.Name -notlike 'PS*' -and "$($_.Value)" -eq $NetClass } |
        ForEach-Object { $_.Name })
}

function Test-NetClassLocked {
    if (@(Get-DenyEntry).Count -eq 0) { return $false }
    $flag = Get-ItemProperty -Path $PolicyKey -Name DenyDeviceClasses -ErrorAction SilentlyContinue
    return ($null -ne $flag -and $flag.DenyDeviceClasses -eq 1)
}

function Lock-NetClass {
    $retro = Get-ItemProperty -Path $PolicyKey -Name DenyDeviceClassesRetroactive -ErrorAction SilentlyContinue
    if ($null -ne $retro -and $retro.DenyDeviceClassesRetroactive -eq 1) {
        # Retroactive would uninstall every network device, including the Wi-Fi card
        throw 'DenyDeviceClassesRetroactive is 1 on this machine (set by another policy). Not locking the Net class.'
    }

    if (-not (Test-Path -Path $DenyKey)) { New-Item -Path $DenyKey -Force | Out-Null }
    if (@(Get-DenyEntry).Count -eq 0) {
        # Next free numeric value name; other classes listed there are kept
        $used = @((Get-ItemProperty -Path $DenyKey).PSObject.Properties |
                Where-Object { $_.Name -match '^\d+$' } | ForEach-Object { [int]$_.Name })
        $next = 1
        while ($used -contains $next) { $next++ }
        New-ItemProperty -Path $DenyKey -Name "$next" -PropertyType String -Value $NetClass -Force | Out-Null
    }
    New-ItemProperty -Path $PolicyKey -Name DenyDeviceClasses -PropertyType DWord -Value 1 -Force | Out-Null
    Write-Note -Text 'Net class locked: new network devices cannot be installed.'
}

function Unlock-NetClass {
    foreach ($name in @(Get-DenyEntry)) { Remove-ItemProperty -Path $DenyKey -Name $name }

    # Turn the policy off only when no other class is still listed
    if (Test-Path -Path $DenyKey) {
        $left = @((Get-ItemProperty -Path $DenyKey).PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' })
        if ($left.Count -eq 0) {
            Remove-Item -Path $DenyKey -Force
            Remove-ItemProperty -Path $PolicyKey -Name DenyDeviceClasses -ErrorAction SilentlyContinue
        }
    }
}

# ===================== Network devices =====================

function Get-HwNetDevice {
    # Hardware network devices (present or not) from the Net class
    @(Get-PnpDevice -Class Net -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match $HwPattern })
}

function Test-DeviceDisabled {
    param($Device)
    return ("$($Device.ConfigManagerErrorCode)" -in @('CM_PROB_DISABLED', '22'))
}

function Get-WifiDeviceId {
    # Instance IDs of the Wi-Fi cards (802.11 adapters)
    @(Get-NetAdapter -IncludeHidden |
        Where-Object { $_.InterfaceType -eq $WifiIfType -and $_.PnPDeviceID } |
        ForEach-Object { $_.PnPDeviceID } | Sort-Object -Unique)
}

function Invoke-PnpUtil {
    # Returns $true on success; 3010 = success, restart required
    param([string[]]$Arguments)
    & pnputil.exe @Arguments | Out-Null
    return ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq 3010)
}

function Remove-OldNetDevice {
    # Devices installed before but not plugged in now; re-plugging them needs a new install
    foreach ($device in @(Get-HwNetDevice | Where-Object { -not $_.Present })) {
        if (Invoke-PnpUtil -Arguments @('/remove-device', $device.InstanceId)) {
            Write-Note -Text "Removed old device: $($device.FriendlyName)"
        }
        else { Write-Note -Text "Could not remove old device: $($device.FriendlyName)" -Level Warn }
    }
}

function Disable-NetDevice {
    param([switch]$KeepWifi)

    $wifi    = @(Get-WifiDeviceId)
    $targets = @(Get-HwNetDevice | Where-Object {
            $_.Present -and -not (Test-DeviceDisabled $_) -and
            -not ($KeepWifi -and $wifi -contains $_.InstanceId)
        })

    # Record before disabling, so a failure halfway can still be undone by Unblock
    $saved = @(Get-SavedValue -Name 'DisabledDevices')
    Set-SavedValue -Name 'DisabledDevices' -Value @($saved + @($targets | ForEach-Object { $_.InstanceId }) | Select-Object -Unique)

    foreach ($device in $targets) {
        Disable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false
        Write-Note -Text "Disabled: $($device.FriendlyName)"
    }
}

function Enable-NetDevice {
    param([switch]$OnlyWifi)

    $saved = @(Get-SavedValue -Name 'DisabledDevices')
    if ($saved.Count -eq 0 -and -not $OnlyWifi) {
        # No record (state lost or never blocked by this script): open every hardware network device
        $saved = @(Get-HwNetDevice | Where-Object { $_.Present } | ForEach-Object { $_.InstanceId })
    }

    $wifi    = @(Get-WifiDeviceId)
    $targets = @($saved | Where-Object { -not $OnlyWifi -or $wifi -contains $_ })

    foreach ($id in $targets) {
        $device = Get-PnpDevice -InstanceId $id -ErrorAction SilentlyContinue
        if ($null -ne $device -and $device.Present -and (Test-DeviceDisabled $device)) {
            Enable-PnpDevice -InstanceId $id -Confirm:$false
            Write-Note -Text "Enabled: $($device.FriendlyName)"
        }
    }
    Set-SavedValue -Name 'DisabledDevices' -Value @($saved | Where-Object { $targets -notcontains $_ })
}

function Remove-NetDevice {
    # Uninstall every present hardware network device; the Net class lock keeps them out
    $targets = @(Get-HwNetDevice | Where-Object { $_.Present })

    # Record "InstanceId|Name" before removing, so Unblock knows what to bring back
    $saved = @(Get-SavedValue -Name 'RemovedDevices')
    $add   = @($targets | ForEach-Object { '{0}|{1}' -f $_.InstanceId, $_.FriendlyName })
    Set-SavedValue -Name 'RemovedDevices' -Value @($saved + $add | Select-Object -Unique)

    $ids = @($targets | ForEach-Object { $_.InstanceId })
    foreach ($device in $targets) {
        if (Invoke-PnpUtil -Arguments @('/remove-device', $device.InstanceId)) {
            Write-Note -Text "Removed: $($device.FriendlyName)"
        }
        else { Write-Note -Text "Could not remove: $($device.FriendlyName)" -Level Warn }
    }
    # Removed devices come back enabled, so they no longer belong to the disabled list
    Set-SavedValue -Name 'DisabledDevices' -Value @(Get-SavedValue -Name 'DisabledDevices' | Where-Object { $ids -notcontains $_ })
}

function Restore-RemovedNetDevice {
    # Unlocks the Net class (caller locks again if needed) and reinstalls the removed devices
    $saved = @(Get-SavedValue -Name 'RemovedDevices')
    if ($saved.Count -eq 0) { return }

    Unlock-NetClass
    [void](Invoke-PnpUtil -Arguments @('/scan-devices'))

    $ids = @($saved | ForEach-Object { ($_ -split '\|', 2)[0] })
    for ($i = 0; $i -lt 20; $i++) {
        $missing = @($ids | Where-Object {
                $d = Get-PnpDevice -InstanceId $_ -ErrorAction SilentlyContinue
                $null -eq $d -or -not $d.Present
            })
        if ($missing.Count -eq 0) { break }
        Start-Sleep -Seconds 1
    }

    foreach ($entry in $saved) {
        $id, $name = $entry -split '\|', 2
        $d = Get-PnpDevice -InstanceId $id -ErrorAction SilentlyContinue
        if ($null -ne $d -and $d.Present) { Write-Note -Text "Reinstalled: $name" }
        else { Write-Note -Text "Not back yet: $name (unplugged, or restart the machine)" -Level Warn }
    }
    Remove-SavedValue -Name 'RemovedDevices'
}

function Repair-BlockedDevice {
    # Devices plugged in while the Net class was locked stay marked as "failed install"
    # and Windows does not retry them by itself. Remove them and rescan so they install now.
    # Call only after Unlock-NetClass.
    $codes   = @('CM_PROB_NOT_CONFIGURED', '1', 'CM_PROB_REINSTALL', '18', 'CM_PROB_FAILED_INSTALL', '28')
    $targets = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
            $_.InstanceId -match $HwPattern -and "$($_.ConfigManagerErrorCode)" -in $codes
        })
    if ($targets.Count -eq 0) { return }

    foreach ($device in $targets) {
        $name = if ($device.FriendlyName) { $device.FriendlyName } else { $device.InstanceId }
        if (Invoke-PnpUtil -Arguments @('/remove-device', $device.InstanceId)) {
            Write-Note -Text "Reset failed device: $name"
        }
        else { Write-Note -Text "Could not reset: $name" -Level Warn }
    }
    [void](Invoke-PnpUtil -Arguments @('/scan-devices'))

    # Give Windows a few seconds to install them again, then report
    $ids = @($targets | ForEach-Object { $_.InstanceId })
    for ($i = 0; $i -lt 15; $i++) {
        $pending = @($ids | Where-Object {
                $d = Get-PnpDevice -InstanceId $_ -ErrorAction SilentlyContinue
                $null -eq $d -or "$($d.Status)" -ne 'OK'
            })
        if ($pending.Count -eq 0) { break }
        Start-Sleep -Seconds 1
    }
    foreach ($device in $targets) {
        $d    = Get-PnpDevice -InstanceId $device.InstanceId -ErrorAction SilentlyContinue
        $name = if ($null -ne $d -and $d.FriendlyName) { $d.FriendlyName } else { $device.InstanceId }
        if ($null -ne $d -and "$($d.Status)" -eq 'OK') { Write-Note -Text "Installed: $name" }
        else { Write-Note -Text "Still not installed: $name (re-plug it; it may need the vendor driver)" -Level Warn }
    }
}

# ===================== Firewall (second layer) =====================

function Test-FirewallRule {
    param([string]$Name)
    return $null -ne (Get-NetFirewallRule -Name $Name -ErrorAction SilentlyContinue)
}

function Add-BlockRule {
    param(
        [string]$Name,
        [string]$DisplayName,
        [ValidateSet('Inbound', 'Outbound')]
        [string]$Direction,
        [string[]]$InterfaceType
    )
    if (Test-FirewallRule -Name $Name) { Remove-NetFirewallRule -Name $Name }
    New-NetFirewallRule -Name $Name -DisplayName $DisplayName -Group $RuleGroup `
        -Direction $Direction -Action Block -Profile Any -InterfaceType $InterfaceType `
        -Enabled True | Out-Null
}

function Remove-BlockRule {
    # Removes only the rules this script adds
    foreach ($name in $AllRules) {
        if (Test-FirewallRule -Name $name) { Remove-NetFirewallRule -Name $name }
    }
}

# ===================== Wi-Fi =====================

function Invoke-Netsh {
    # Raw command line, so SSIDs with spaces keep their quotes exactly as netsh expects
    param(
        [string]$Arguments,
        [switch]$IgnoreError
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = "$env:SystemRoot\System32\netsh.exe"
    $psi.Arguments              = $Arguments
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow         = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out  = $proc.StandardOutput.ReadToEnd()
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0 -and -not $IgnoreError) {
        throw "netsh $Arguments failed: $($out.Trim())"
    }
}

function Get-SavedWifi {
    # SSIDs of the Wi-Fi profiles saved on this machine (read from the profile XML files)
    $root  = "$env:ProgramData\Microsoft\Wlansvc\Profiles\Interfaces"
    $names = foreach ($file in @(Get-ChildItem -Path $root -Recurse -Filter *.xml -ErrorAction SilentlyContinue)) {
        try {
            [xml]$xml = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
            foreach ($s in @($xml.WLANProfile.SSIDConfig.SSID)) { $s.name }
        }
        catch { }
    }
    @($names | Where-Object { $_ } | Sort-Object -Unique)
}

function Get-ConnectedWifi {
    # Network name currently connected on a Wi-Fi adapter (normally equal to the SSID)
    $wifiAliases = @(Get-NetAdapter | Where-Object { $_.InterfaceType -eq $WifiIfType } | ForEach-Object { $_.Name })
    @(Get-NetConnectionProfile -ErrorAction SilentlyContinue |
        Where-Object { $wifiAliases -contains $_.InterfaceAlias } |
        ForEach-Object { $_.Name })
}

function Add-WifiDenyAll {
    # Block mode: no Wi-Fi network at all, even if a Wi-Fi card comes back
    Invoke-Netsh -Arguments 'wlan add filter permission=denyall networktype=infrastructure'
    Invoke-Netsh -Arguments 'wlan add filter permission=denyall networktype=adhoc'
    Set-SavedValue -Name 'WifiDenyAll' -Value @('1')
    Write-Note -Text 'Wi-Fi filter: every Wi-Fi network denied.'
}

function Add-WifiFilter {
    param([string]$Name)
    if ($Name -match '"') { throw 'SSID containing a double quote is not supported.' }
    Invoke-Netsh -Arguments "wlan add filter permission=allow ssid=`"$Name`" networktype=infrastructure"
    Invoke-Netsh -Arguments 'wlan add filter permission=denyall networktype=infrastructure'
    Invoke-Netsh -Arguments 'wlan add filter permission=denyall networktype=adhoc'
    Set-SavedValue -Name 'AllowedSsid' -Value @($Name)
}

function Remove-WifiFilter {
    foreach ($name in @(Get-SavedValue -Name 'AllowedSsid')) {
        Invoke-Netsh -Arguments "wlan delete filter permission=allow ssid=`"$name`" networktype=infrastructure" -IgnoreError
    }
    Invoke-Netsh -Arguments 'wlan delete filter permission=denyall networktype=infrastructure' -IgnoreError
    Invoke-Netsh -Arguments 'wlan delete filter permission=denyall networktype=adhoc' -IgnoreError
    Remove-SavedValue -Name 'AllowedSsid'
    Remove-SavedValue -Name 'WifiDenyAll'
}

# ===================== State / status =====================

function Get-NetworkState {
    # Returns Blocked, WifiOnly, Unblocked or Mixed
    $has = @{}
    foreach ($name in $AllRules) { $has[$name] = Test-FirewallRule -Name $name }
    $anyRule = @($has.Values | Where-Object { $_ }).Count -gt 0
    $locked  = Test-NetClassLocked
    $wifi    = @(Get-WifiDeviceId)
    $enabled = @(Get-HwNetDevice | Where-Object { $_.Present -and -not (Test-DeviceDisabled $_) })
    $ssid    = @(Get-SavedValue -Name 'AllowedSsid').Count
    $records = @(Get-SavedValue -Name 'DisabledDevices').Count + @(Get-SavedValue -Name 'RemovedDevices').Count +
               $ssid + @(Get-SavedValue -Name 'WifiDenyAll').Count

    if ($locked -and $has[$RuleAllOut] -and $has[$RuleAllIn] -and $enabled.Count -eq 0) { return 'Blocked' }
    if ($locked -and $has[$RuleWirOut] -and $has[$RuleWirIn] -and $ssid -gt 0 -and
        @($enabled | Where-Object { $wifi -notcontains $_.InstanceId }).Count -eq 0) { return 'WifiOnly' }
    if (-not $locked -and -not $anyRule -and $records -eq 0) { return 'Unblocked' }
    return 'Mixed'
}

function Show-NetworkStatus {
    Write-Section 'NET CLASS LOCK (main layer)'
    if (Test-NetClassLocked) { Write-Field -Label 'New net devices' -Value 'Denied' -Color Red }
    else { Write-Field -Label 'New net devices' -Value 'Allowed' -Color Green }

    Write-Section 'NETWORK DEVICES'
    $devices = @(Get-HwNetDevice | Where-Object { $_.Present })
    $removed = @(Get-SavedValue -Name 'RemovedDevices')
    if ($devices.Count -eq 0 -and $removed.Count -eq 0) { Write-Note -Text 'No hardware network device found.' }
    foreach ($device in $devices) {
        if (Test-DeviceDisabled $device) { Write-Host "   [Disabled] $($device.FriendlyName)" -ForegroundColor Red }
        else { Write-Host "   [Enabled ] $($device.FriendlyName)" -ForegroundColor Green }
    }
    foreach ($entry in $removed) {
        Write-Host "   [Removed ] $(($entry -split '\|', 2)[-1])" -ForegroundColor Red
    }

    Write-Section 'FIREWALL RULES (second layer)'
    foreach ($name in $AllRules) {
        if (Test-FirewallRule -Name $name) { Write-Field -Label $name.Replace('NetLock-', '') -Value 'present' -Color Red }
        else { Write-Field -Label $name.Replace('NetLock-', '') -Value 'absent' -Color DarkGray }
    }
    $off = @(Get-NetFirewallProfile | Where-Object { "$($_.Enabled)" -ne 'True' } | ForEach-Object { $_.Name })
    if ($off.Count -gt 0) {
        Write-Note -Text "Firewall is OFF for: $($off -join ', '). Rules have no effect there." -Level Warn
    }
    $other = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName FirewallProduct -ErrorAction SilentlyContinue |
            Where-Object { $_.displayName -notmatch 'Windows' } | ForEach-Object { $_.displayName })
    if ($other.Count -gt 0) {
        Write-Note -Text "3rd-party firewall: $($other -join ', '). Windows Firewall rules may not apply." -Level Warn
    }

    Write-Section 'WI-FI'
    $ssid = @(Get-SavedValue -Name 'AllowedSsid')
    if ($ssid.Count -gt 0) { Write-Field -Label 'Wi-Fi filter' -Value "only '$($ssid -join ', ')'" -Color Yellow }
    elseif (@(Get-SavedValue -Name 'WifiDenyAll').Count -gt 0) { Write-Field -Label 'Wi-Fi filter' -Value 'deny all' -Color Red }
    else { Write-Field -Label 'Wi-Fi filter' -Value '(none)' -Color DarkGray }
    $connected = @(Get-ConnectedWifi)
    if ($connected.Count -gt 0) { Write-Field -Label 'Connected' -Value ($connected -join ', ') -Color Green }
    else { Write-Field -Label 'Connected' -Value '(none)' -Color DarkGray }

    $state = Get-NetworkState
    switch ($state) {
        'Blocked'   {
            $color = 'Red'
            if ($removed.Count -gt 0) { $state = 'Blocked (devices removed)' } else { $state = 'Blocked (devices disabled)' }
        }
        'WifiOnly'  { $color = 'Yellow' }
        'Unblocked' { $color = 'Green' }
        default     { $color = 'Yellow' }
    }
    Write-Host ''
    Write-Field -Label 'Network' -Value $state -Color $color
}

# ===================== Actions =====================

function Invoke-NetworkAction {
    param(
        [string]$Name,
        [string]$Mode,
        [string]$WifiName
    )

    switch ($Name) {
        'Block' {
            Remove-WifiFilter
            Add-WifiDenyAll
            # Switching from Remove to Disable: bring the removed devices back first
            if ($Mode -eq 'Disable') { Restore-RemovedNetDevice }
            Lock-NetClass
            Remove-BlockRule
            Add-BlockRule -Name $RuleAllOut -DisplayName 'NetLock - Block all outbound' -Direction Outbound -InterfaceType Any
            Add-BlockRule -Name $RuleAllIn  -DisplayName 'NetLock - Block all inbound'  -Direction Inbound  -InterfaceType Any
            Write-Note -Text 'Firewall: block-all rules added.'
            Remove-OldNetDevice
            if ($Mode -eq 'Remove') { Remove-NetDevice } else { Disable-NetDevice }
            Write-Note -Text 'Network blocked for every account.'
        }
        'WifiOnly' {
            Remove-WifiFilter
            # Coming from Block (Remove): the Wi-Fi card must be installed again first
            Restore-RemovedNetDevice
            Lock-NetClass
            Remove-BlockRule
            Add-BlockRule -Name $RuleWirOut -DisplayName 'NetLock - Block non-WiFi outbound' -Direction Outbound -InterfaceType Wired, RemoteAccess
            Add-BlockRule -Name $RuleWirIn  -DisplayName 'NetLock - Block non-WiFi inbound'  -Direction Inbound  -InterfaceType Wired, RemoteAccess
            Write-Note -Text 'Firewall: non-WiFi (wired, VPN, tethering) blocked.'
            Remove-OldNetDevice
            # Coming from Block (Disable): turn the Wi-Fi card back on, keep everything else off
            Enable-NetDevice -OnlyWifi
            Disable-NetDevice -KeepWifi
            Add-WifiFilter -Name $WifiName
            Write-Note -Text "Wi-Fi locked: only '$WifiName' can be connected."
            Write-Note -Text 'If the machine was on another Wi-Fi, it is disconnected now.' -Level Warn
        }
        'Unblock' {
            Remove-BlockRule
            Remove-WifiFilter
            Restore-RemovedNetDevice
            Unlock-NetClass
            Repair-BlockedDevice
            Enable-NetDevice
            Write-Note -Text 'Network unblocked. Wi-Fi may take a few seconds to reconnect.'
            Write-Note -Text 'Block again when done.' -Level Warn
        }
    }
    Show-NetworkStatus
}

function Read-Choice {
    # Prints the options and returns the chosen key
    param([System.Collections.Specialized.OrderedDictionary]$Options)

    $keys = @($Options.Keys)
    while ($true) {
        Write-Host ''
        foreach ($k in $keys) { Write-Host "   [$k] $($Options[$k])" -ForegroundColor White }
        Write-Host '   Choice: ' -NoNewline -ForegroundColor Cyan
        $answer = "$(Read-Host)".Trim().ToUpperInvariant()
        if ($keys -contains $answer) { return $answer }
        Write-Note -Text "Please choose $($keys -join ', ')." -Level Error
    }
}

function Read-BlockMode {
    # Returns Disable, Remove, or $null to cancel
    Write-Section 'BLOCK EVERYTHING - DEVICE MODE'
    $answer = Read-Choice -Options ([ordered]@{
            '1' = 'Disable network devices (admin can re-enable in Device Manager)'
            '2' = 'Remove network devices  (cannot come back while locked)'
            'Q' = 'Cancel'
        })
    switch ($answer) {
        '1' { return 'Disable' }
        '2' { return 'Remove' }
        default { return $null }
    }
}

function Read-WifiChoice {
    # Returns the chosen SSID, or $null to cancel
    $list      = @(Get-SavedWifi)
    $connected = @(Get-ConnectedWifi)

    Write-Section 'SAVED WI-FI NETWORKS'
    if ($list.Count -eq 0) { Write-Note -Text 'No saved Wi-Fi profile found on this machine.' -Level Warn }
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($connected -contains $list[$i]) {
            Write-Host ('   [{0}] {1}  (connected)' -f ($i + 1), $list[$i]) -ForegroundColor Green
        }
        else {
            Write-Host ('   [{0}] {1}' -f ($i + 1), $list[$i]) -ForegroundColor White
        }
    }
    Write-Host '   [M] Type a Wi-Fi name manually' -ForegroundColor White
    Write-Host '   [Q] Cancel' -ForegroundColor White

    while ($true) {
        Write-Host '   Choice: ' -NoNewline -ForegroundColor Cyan
        $answer = "$(Read-Host)".Trim()
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $list.Count) { return $list[$n - 1] }
        switch ($answer.ToUpperInvariant()) {
            'Q' { return $null }
            'M' {
                Write-Host '   Wi-Fi name (SSID, case-sensitive): ' -NoNewline -ForegroundColor Cyan
                $typed = "$(Read-Host)".Trim()
                if ($typed) { return $typed }
            }
        }
        Write-Note -Text 'Invalid choice.' -Level Error
    }
}

# ======================= Main =======================

try {
    if (-not $UseMenu) {
        switch ($Action) {
            'Status'   { Show-NetworkStatus }
            'WifiOnly' {
                if (-not $Ssid) { throw '-Ssid is required with -Action WifiOnly.' }
                Invoke-NetworkAction -Name 'WifiOnly' -WifiName $Ssid
            }
            'Block'    { Invoke-NetworkAction -Name 'Block' -Mode $DeviceMode }
            default    { Invoke-NetworkAction -Name $Action }
        }
    }
    else {
        $Host.UI.RawUI.WindowTitle = 'Block / unblock network'
        Clear-Host
        Write-Line
        Write-Host '   BLOCK / UNBLOCK NETWORK (whole machine)' -ForegroundColor White
        Write-Host '   Net class lock + devices + Wi-Fi filter + firewall' -ForegroundColor Gray
        Write-Line
        Show-NetworkStatus

        $answer = Read-Choice -Options ([ordered]@{
                '1' = 'Block everything'
                '2' = 'Allow only one Wi-Fi network'
                'U' = 'Unblock'
                'Q' = 'Quit'
            })
        $choice   = @{ '1' = 'Block'; '2' = 'WifiOnly'; 'U' = 'Unblock'; 'Q' = 'Quit' }[$answer]
        $mode     = $null
        $wifiName = $null

        if ($choice -eq 'Block') {
            $mode = Read-BlockMode
            if (-not $mode) { $choice = 'Quit' }
        }
        elseif ($choice -eq 'WifiOnly') {
            $wifiName = Read-WifiChoice
            if (-not $wifiName) { $choice = 'Quit' }
        }
        if ($choice -ne 'Quit' -and $choice -ne 'Unblock' -and "$env:SESSIONNAME" -like 'RDP-*') {
            Write-Note -Text 'You are connected via Remote Desktop. This can cut the session.' -Level Warn
            Write-Host '   Type YES to continue: ' -NoNewline -ForegroundColor Cyan
            if ("$(Read-Host)".Trim() -cne 'YES') { $choice = 'Quit' }
        }

        if ($choice -eq 'Quit') {
            Write-Note -Text 'Nothing was changed.'
        }
        else {
            Invoke-NetworkAction -Name $choice -Mode $mode -WifiName $wifiName
        }
    }
    Wait-Exit
}
catch {
    Write-Host ''
    Write-Note -Text $_.Exception.Message -Level Error
    Wait-Exit
    exit 1
}
