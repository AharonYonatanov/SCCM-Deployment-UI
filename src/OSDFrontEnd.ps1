<#
.SYNOPSIS
    SCCM/MDT OSD Front-End - collects target Computer Name and Organizational Unit
    from a technician during a Task Sequence and writes them to TS variables.

.DESCRIPTION
    Designed to run as a "Run PowerShell Script" step in an SCCM Task Sequence,
    either in WinPE (bare-metal) or in full OS (Refresh scenario). It shows a WPF
    window with detected hardware info plus a computer-name field and an OU
    drop-down. Naming rules and the OU list are loaded from an external XML file
    (config\Settings.xml) so an SCCM admin can change them without touching this
    script.

    On submit, this script sets:
        OSDComputerName   = the validated computer name entered by the technician
        OSDDomainOUName   = the DistinguishedName of the selected OU
    via the Microsoft.SMS.TSEnvironment COM object.

    If that COM object cannot be created (e.g. running outside a real Task
    Sequence, for developer testing), the script falls back to MOCK MODE:
    values are written to the console and to a log file instead of a real TS
    environment, so the UI/logic can be exercised standalone.

.EXIT CODES
    0   - Success. Computer name and OU were validated and written (or mock-logged).
    1   - User cancelled the dialog.
    2   - Configuration file (config\Settings.xml) missing or malformed.
    3   - Unhandled/unexpected error (see log file for details).

    See README.md for how these should be consumed by the Task Sequence step.
#>

[CmdletBinding()]
param(
    # Allow overriding the config path (useful for testing); defaults to config\Settings.xml
    # relative to this script's parent folder.
    [string]$ConfigPath,

    # Allow overriding the log file location; defaults to %TEMP%\OSDFrontEnd.log (or the SCCM log
    # folder if running under a real Task Sequence, resolved below).
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Paths & logging
# ---------------------------------------------------------------------------
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot   = Split-Path -Parent $ScriptRoot

if (-not $ConfigPath) {
    $ConfigPath = Join-Path $RepoRoot 'config\Settings.xml'
}
if (-not $LogPath) {
    $LogPath = Join-Path $env:TEMP 'OSDFrontEnd.log'
}

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO','WARN','ERROR')][string]$Level = 'INFO'
    )
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -Path $LogPath -Value $line -ErrorAction SilentlyContinue } catch { }
    Write-Host $line
}

Write-Log "===== OSD Front-End starting ====="
Write-Log "Script root: $ScriptRoot"
Write-Log "Config path: $ConfigPath"

# ---------------------------------------------------------------------------
# Exit code constants
# ---------------------------------------------------------------------------
$EXIT_SUCCESS       = 0
$EXIT_CANCELLED     = 1
$EXIT_CONFIG_ERROR  = 2
$EXIT_UNEXPECTED    = 3

# ---------------------------------------------------------------------------
# TS environment detection (real TS vs. mock/test mode)
# ---------------------------------------------------------------------------
$TSEnv = $null
$MockMode = $false
try {
    $TSEnv = New-Object -ComObject Microsoft.SMS.TSEnvironment -ErrorAction Stop
    Write-Log "Microsoft.SMS.TSEnvironment COM object created successfully - running inside a real Task Sequence."
}
catch {
    $MockMode = $true
    Write-Log "Microsoft.SMS.TSEnvironment COM object could not be created ($($_.Exception.Message)). Falling back to MOCK MODE - TS variables will only be logged, not written." -Level WARN
}

$RunModeLabel = if ($MockMode) { "MOCK / TEST MODE (no active Task Sequence detected)" } else { "LIVE Task Sequence mode" }
Write-Log "Run mode: $RunModeLabel"

# ---------------------------------------------------------------------------
# Load & validate configuration XML
# ---------------------------------------------------------------------------
function Get-Settings {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Configuration file not found at '$Path'. An admin must supply config\Settings.xml (see README.md)."
    }

    [xml]$xml = $null
    try {
        $xml = [xml](Get-Content -LiteralPath $Path -Raw)
    }
    catch {
        throw "Configuration file '$Path' is not well-formed XML: $($_.Exception.Message)"
    }

    $root = $xml.OSDFrontEndSettings
    if (-not $root) {
        throw "Configuration file '$Path' is missing the root <OSDFrontEndSettings> element."
    }

    $namingProfilesNode = $root.NamingProfiles
    if (-not $namingProfilesNode -or -not $namingProfilesNode.Profile) {
        throw "Configuration file '$Path' is missing the <NamingProfiles> section (with at least one <Profile> element). Note: the older single <NamingRules> format is no longer supported - see README.md for the migration example."
    }

    $profiles = @()
    foreach ($p in @($namingProfilesNode.Profile)) {
        $deviceType = [string]$p.DeviceType
        if ([string]::IsNullOrWhiteSpace($deviceType)) {
            throw "Each <Profile> entry under <NamingProfiles> must have a non-empty DeviceType attribute."
        }

        $maxLength = 15
        if ($p.MaxLength) { [void][int]::TryParse($p.MaxLength, [ref]$maxLength) }

        $pattern = [string]$p.Pattern
        if ([string]::IsNullOrWhiteSpace($pattern)) {
            throw "Profile '$deviceType': <Pattern> must not be empty."
        }
        try { [void][regex]::new($pattern) } catch { throw "Profile '$deviceType': Pattern '$pattern' is not a valid regular expression: $($_.Exception.Message)" }

        $prefix = [string]$p.Prefix
        $forbiddenRaw = [string]$p.ForbiddenCharacters
        $forbiddenList = @()
        if (-not [string]::IsNullOrWhiteSpace($forbiddenRaw)) {
            $forbiddenList = $forbiddenRaw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
        }

        $profiles += [pscustomobject]@{
            DeviceType          = $deviceType
            MaxLength           = $maxLength
            Prefix              = $prefix
            Pattern             = $pattern
            ForbiddenCharacters = $forbiddenList
        }
    }

    if (-not ($profiles | Where-Object { $_.DeviceType -eq 'Default' })) {
        throw "Configuration file '$Path' must contain a <Profile DeviceType=""Default"" ...> entry to use as a fallback."
    }

    $ouNode = $root.OrganizationalUnits
    if (-not $ouNode -or -not $ouNode.OU) {
        throw "Configuration file '$Path' must contain at least one <OU> entry under <OrganizationalUnits>."
    }

    $ous = @()
    foreach ($ou in @($ouNode.OU)) {
        $display = $ou.DisplayName
        $dn = $ou.DistinguishedName
        if ([string]::IsNullOrWhiteSpace($display) -or [string]::IsNullOrWhiteSpace($dn)) {
            throw "Each <OU> entry must have both DisplayName and DistinguishedName attributes."
        }
        $ous += [pscustomobject]@{ DisplayName = $display; DistinguishedName = $dn }
    }

    return [pscustomobject]@{
        NamingProfiles = $profiles
        OUs            = $ous
    }
}

try {
    $Settings = Get-Settings -Path $ConfigPath
    Write-Log ("Loaded settings: NamingProfiles=[{0}], OUCount={1}" -f `
        (($Settings.NamingProfiles | ForEach-Object { $_.DeviceType }) -join ', '), $Settings.OUs.Count)
}
catch {
    Write-Log "FATAL: $($_.Exception.Message)" -Level ERROR
    [void][System.Windows.MessageBox]::Show("Configuration error:`n`n$($_.Exception.Message)", "OSD Front-End - Configuration Error", 'OK', 'Error')
    exit $EXIT_CONFIG_ERROR
}

# ---------------------------------------------------------------------------
# Hardware info collection (best-effort; every property individually guarded
# so missing WMI classes in a constrained WinPE image don't blow up the UI)
# ---------------------------------------------------------------------------
function Get-SafeWmi {
    param([string]$ClassName, [string]$Namespace = 'root\cimv2')
    try {
        return Get-CimInstance -ClassName $ClassName -Namespace $Namespace -ErrorAction Stop
    }
    catch {
        Write-Log "WMI class '$ClassName' unavailable: $($_.Exception.Message)" -Level WARN
        return $null
    }
}

function Get-HardwareInfo {
    $info = [ordered]@{
        Manufacturer = '-'
        Model        = '-'
        Serial       = '-'
        Bios         = '-'
        CurrentName  = '-'
        Ram          = '-'
        Mac          = '-'
        Disk         = '-'
    }

    $csProduct = Get-SafeWmi -ClassName 'Win32_ComputerSystemProduct'
    if ($csProduct) {
        if ($csProduct.Vendor)       { $info.Manufacturer = $csProduct.Vendor }
        if ($csProduct.Name)         { $info.Model = $csProduct.Name }
        if ($csProduct.IdentifyingNumber) { $info.Serial = $csProduct.IdentifyingNumber }
    }

    $bios = Get-SafeWmi -ClassName 'Win32_BIOS'
    if ($bios) {
        if ($bios.SerialNumber -and $info.Serial -eq '-') { $info.Serial = $bios.SerialNumber }
        if ($bios.SMBIOSBIOSVersion) { $info.Bios = $bios.SMBIOSBIOSVersion }
    }

    $cs = Get-SafeWmi -ClassName 'Win32_ComputerSystem'
    if ($cs) {
        if ($cs.Name) { $info.CurrentName = $cs.Name }
        if (-not $csProduct -and $cs.Manufacturer) { $info.Manufacturer = $cs.Manufacturer }
        if (-not $csProduct -and $cs.Model) { $info.Model = $cs.Model }
    }

    $mem = Get-SafeWmi -ClassName 'Win32_PhysicalMemory'
    if ($mem) {
        $totalBytes = ($mem | Measure-Object -Property Capacity -Sum).Sum
        if ($totalBytes) { $info.Ram = "{0:N0} GB" -f ([math]::Round($totalBytes / 1GB, 1)) }
    }

    $nics = Get-SafeWmi -ClassName 'Win32_NetworkAdapterConfiguration'
    if ($nics) {
        $macs = $nics | Where-Object { $_.IPEnabled -and $_.MACAddress } | Select-Object -ExpandProperty MACAddress -Unique
        if ($macs) { $info.Mac = ($macs -join ', ') }
    }

    $disks = Get-SafeWmi -ClassName 'Win32_DiskDrive'
    if ($disks) {
        $diskStrings = $disks | ForEach-Object {
            $sizeGb = if ($_.Size) { "{0:N0} GB" -f ([math]::Round($_.Size / 1GB, 0)) } else { 'unknown size' }
            "$($_.Model) ($sizeGb)"
        }
        if ($diskStrings) { $info.Disk = ($diskStrings -join '; ') }
    }

    return $info
}

$HwInfo = Get-HardwareInfo
Write-Log ("Hardware info: Manufacturer='{0}' Model='{1}' Serial='{2}' Bios='{3}' CurrentName='{4}' Ram='{5}' Mac='{6}' Disk='{7}'" -f `
    $HwInfo.Manufacturer, $HwInfo.Model, $HwInfo.Serial, $HwInfo.Bios, $HwInfo.CurrentName, $HwInfo.Ram, $HwInfo.Mac, $HwInfo.Disk)

# ---------------------------------------------------------------------------
# Device type auto-detection (chassis type via WMI)
# ---------------------------------------------------------------------------
# Standard SMBIOS chassis type codes (Win32_SystemEnclosure.ChassisTypes).
$script:LaptopChassisCodes = @(8, 9, 10, 11, 12, 14, 18, 21)
$script:DesktopChassisCodes = @(3, 4, 5, 6, 7, 15, 16)

function Get-AutoDetectedDeviceType {
    param([pscustomobject[]]$Profiles)

    $enclosure = Get-SafeWmi -ClassName 'Win32_SystemEnclosure'
    if (-not $enclosure -or -not $enclosure.ChassisTypes -or $enclosure.ChassisTypes.Count -eq 0) {
        Write-Log "Chassis type detection: Win32_SystemEnclosure unavailable or empty - defaulting to 'Default' profile." -Level WARN
        return 'Default'
    }

    $code = [int]($enclosure.ChassisTypes | Select-Object -First 1)
    Write-Log "Chassis type detection: ChassisTypes code = $code"

    $detected = 'Default'
    if ($script:LaptopChassisCodes -contains $code) { $detected = 'Laptop' }
    elseif ($script:DesktopChassisCodes -contains $code) { $detected = 'Desktop' }
    else { Write-Log "Chassis code $code did not match known Laptop/Desktop codes - defaulting to 'Default' profile." -Level WARN }

    # Only honor the detection if a matching profile actually exists in config; otherwise fall back.
    if ($detected -ne 'Default' -and -not ($Profiles | Where-Object { $_.DeviceType -eq $detected })) {
        Write-Log "Detected device type '$detected' has no matching <Profile> in config - defaulting to 'Default' profile." -Level WARN
        $detected = 'Default'
    }

    return $detected
}

$AutoDetectedDeviceType = Get-AutoDetectedDeviceType -Profiles $Settings.NamingProfiles
Write-Log "Auto-detected device type: $AutoDetectedDeviceType"

# ---------------------------------------------------------------------------
# Computer name validation
# ---------------------------------------------------------------------------
function Test-ComputerName {
    param(
        [string]$Name,
        [pscustomobject]$Rules
    )

    $errors = @()

    if ([string]::IsNullOrWhiteSpace($Name)) {
        $errors += "Computer name is required."
        return $errors
    }

    if ($Name.Length -gt $Rules.MaxLength) {
        $errors += "Name exceeds maximum length of $($Rules.MaxLength) characters (currently $($Name.Length))."
    }

    if (-not [string]::IsNullOrWhiteSpace($Rules.Prefix) -and -not $Name.StartsWith($Rules.Prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $errors += "Name must start with the prefix '$($Rules.Prefix)'."
    }

    foreach ($ch in $Rules.ForbiddenCharacters) {
        $literal = switch ($ch) { 'space' { ' ' } default { $ch } }
        if ($literal -and $Name.Contains($literal)) {
            $display = if ($literal -eq ' ') { 'space' } else { $literal }
            $errors += "Name contains a forbidden character: '$display'."
        }
    }

    if (-not [regex]::IsMatch($Name, $Rules.Pattern)) {
        $errors += "Name does not match the required pattern ($($Rules.Pattern))."
    }

    return $errors
}

# ---------------------------------------------------------------------------
# Load WPF assemblies & XAML
# ---------------------------------------------------------------------------
try {
    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase
}
catch {
    Write-Log "FATAL: Could not load WPF assemblies (is .NET Desktop Runtime present?): $($_.Exception.Message)" -Level ERROR
    exit $EXIT_UNEXPECTED
}

$XamlPath = Join-Path $ScriptRoot 'MainWindow.xaml'
if (-not (Test-Path -LiteralPath $XamlPath)) {
    Write-Log "FATAL: XAML file not found at '$XamlPath'." -Level ERROR
    exit $EXIT_UNEXPECTED
}

try {
    [xml]$xaml = Get-Content -LiteralPath $XamlPath -Raw
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $Window = [System.Windows.Markup.XamlReader]::Load($reader)
}
catch {
    Write-Log "FATAL: Failed to parse/load MainWindow.xaml: $($_.Exception.Message)" -Level ERROR
    exit $EXIT_UNEXPECTED
}

# Resolve named elements
$ModeBanner       = $Window.FindName('ModeBanner')
$TxtManufacturer  = $Window.FindName('TxtManufacturer')
$TxtModel         = $Window.FindName('TxtModel')
$TxtSerial        = $Window.FindName('TxtSerial')
$TxtBios          = $Window.FindName('TxtBios')
$TxtCurrentName   = $Window.FindName('TxtCurrentName')
$TxtRam           = $Window.FindName('TxtRam')
$TxtMac           = $Window.FindName('TxtMac')
$TxtDisk          = $Window.FindName('TxtDisk')
$CmbDeviceType    = $Window.FindName('CmbDeviceType')
$TxtDeviceTypeHint = $Window.FindName('TxtDeviceTypeHint')
$TxtDeviceTypeOverrideWarning = $Window.FindName('TxtDeviceTypeOverrideWarning')
$TxtComputerName  = $Window.FindName('TxtComputerName')
$TxtNameError     = $Window.FindName('TxtNameError')
$TxtNameHint      = $Window.FindName('TxtNameHint')
$CmbOU            = $Window.FindName('CmbOU')
$TxtOuError       = $Window.FindName('TxtOuError')
$TxtStatus        = $Window.FindName('TxtStatus')
$BtnCancel        = $Window.FindName('BtnCancel')
$BtnSubmit        = $Window.FindName('BtnSubmit')

# Populate mode banner & hardware info
$ModeBanner.Text = "Mode: $RunModeLabel"
$TxtManufacturer.Text = $HwInfo.Manufacturer
$TxtModel.Text        = $HwInfo.Model
$TxtSerial.Text       = $HwInfo.Serial
$TxtBios.Text         = $HwInfo.Bios
$TxtCurrentName.Text  = $HwInfo.CurrentName
$TxtRam.Text          = $HwInfo.Ram
$TxtMac.Text          = $HwInfo.Mac
$TxtDisk.Text         = $HwInfo.Disk

# Device type dropdown: populated dynamically from config, "Default" always last for a natural UX.
$orderedProfiles = @($Settings.NamingProfiles | Where-Object { $_.DeviceType -ne 'Default' }) + `
    @($Settings.NamingProfiles | Where-Object { $_.DeviceType -eq 'Default' })
foreach ($prof in $orderedProfiles) { [void]$CmbDeviceType.Items.Add($prof) }

$autoIndex = 0
for ($i = 0; $i -lt $CmbDeviceType.Items.Count; $i++) {
    if ($CmbDeviceType.Items[$i].DeviceType -eq $AutoDetectedDeviceType) { $autoIndex = $i; break }
}
$CmbDeviceType.SelectedIndex = $autoIndex

function Get-SelectedProfile {
    if ($CmbDeviceType.SelectedItem) { return $CmbDeviceType.SelectedItem }
    return ($Settings.NamingProfiles | Where-Object { $_.DeviceType -eq 'Default' } | Select-Object -First 1)
}

function Update-NameHint {
    $profile = Get-SelectedProfile
    $TxtNameHint.Text = "Rules ($($profile.DeviceType)): max $($profile.MaxLength) chars" + `
        $(if ($profile.Prefix) { ", must start with '$($profile.Prefix)'" } else { '' }) + `
        $(if ($profile.ForbiddenCharacters.Count -gt 0) { ", forbidden: $($profile.ForbiddenCharacters -join ' ')" } else { '' })

    # Explicit visible warning whenever the technician has overridden the auto-detected profile,
    # so it's never a silent switch of the enforced naming rules.
    if ($profile.DeviceType -ne $AutoDetectedDeviceType) {
        $TxtDeviceTypeOverrideWarning.Text = "Note: this overrides the auto-detected device type ('$AutoDetectedDeviceType'). Naming rules for '$($profile.DeviceType)' will be enforced instead."
        $TxtDeviceTypeOverrideWarning.Visibility = 'Visible'
    } else {
        $TxtDeviceTypeOverrideWarning.Visibility = 'Collapsed'
    }
}
Update-NameHint

# Pre-fill current name as a convenience default if it already matches conventions loosely
if ($HwInfo.CurrentName -and $HwInfo.CurrentName -ne '-') {
    $TxtComputerName.Text = $HwInfo.CurrentName
}

foreach ($ou in $Settings.OUs) { [void]$CmbOU.Items.Add($ou) }
if ($CmbOU.Items.Count -gt 0) { $CmbOU.SelectedIndex = 0 }

# ---------------------------------------------------------------------------
# Result state & event handlers
# ---------------------------------------------------------------------------
$script:DialogResultOk = $false
$script:FinalComputerName = $null
$script:FinalOuDn = $null

function Update-SubmitState {
    # Live validation feedback as the technician types / selects / changes device type.
    $profile = Get-SelectedProfile
    $name = $TxtComputerName.Text
    $nameErrors = if ([string]::IsNullOrWhiteSpace($name)) { @() } else { Test-ComputerName -Name $name -Rules $profile }

    if ($nameErrors.Count -gt 0) {
        $TxtNameError.Text = ($nameErrors -join "`n")
        $TxtNameError.Visibility = 'Visible'
    } else {
        $TxtNameError.Visibility = 'Collapsed'
    }

    if ($CmbOU.SelectedItem) {
        $TxtOuError.Visibility = 'Collapsed'
    }
}

$TxtComputerName.Add_TextChanged({ Update-SubmitState })
$CmbOU.Add_SelectionChanged({ Update-SubmitState })
$CmbDeviceType.Add_SelectionChanged({
    Update-NameHint
    Update-SubmitState
})

$BtnCancel.Add_Click({
    $script:DialogResultOk = $false
    $Window.Close()
})

$BtnSubmit.Add_Click({
    $TxtStatus.Text = ''
    $profile = Get-SelectedProfile
    $name = $TxtComputerName.Text.Trim()
    $nameErrors = Test-ComputerName -Name $name -Rules $profile

    $ouSelected = $CmbOU.SelectedItem
    $ouValid = $null -ne $ouSelected

    if (-not $ouValid) {
        $TxtOuError.Text = "Please select an Organizational Unit."
        $TxtOuError.Visibility = 'Visible'
    } else {
        $TxtOuError.Visibility = 'Collapsed'
    }

    if ($nameErrors.Count -gt 0) {
        $TxtNameError.Text = ($nameErrors -join "`n")
        $TxtNameError.Visibility = 'Visible'
    }

    if ($nameErrors.Count -gt 0 -or -not $ouValid) {
        $TxtStatus.Text = "Please correct the highlighted fields before continuing."
        return
    }

    Write-Log "Submitting with device type profile '$($profile.DeviceType)' (auto-detected was '$AutoDetectedDeviceType')."
    $script:FinalComputerName = $name
    $script:FinalOuDn = $ouSelected.DistinguishedName
    $script:DialogResultOk = $true
    $Window.Close()
})

Write-Log "Displaying WPF window..."
[void]$Window.ShowDialog()

# ---------------------------------------------------------------------------
# Handle result
# ---------------------------------------------------------------------------
if (-not $script:DialogResultOk) {
    Write-Log "User cancelled the OSD Front-End dialog." -Level WARN
    exit $EXIT_CANCELLED
}

Write-Log "Technician submitted: OSDComputerName='$($script:FinalComputerName)' OSDDomainOUName='$($script:FinalOuDn)'"

try {
    if ($MockMode) {
        Write-Log "[MOCK MODE] Would set TS variable OSDComputerName = '$($script:FinalComputerName)'"
        Write-Log "[MOCK MODE] Would set TS variable OSDDomainOUName = '$($script:FinalOuDn)'"
    }
    else {
        $TSEnv.Value('OSDComputerName') = $script:FinalComputerName
        $TSEnv.Value('OSDDomainOUName') = $script:FinalOuDn
        Write-Log "TS variables OSDComputerName and OSDDomainOUName written successfully."
    }
}
catch {
    Write-Log "FATAL: Failed to write TS variables: $($_.Exception.Message)" -Level ERROR
    exit $EXIT_UNEXPECTED
}

Write-Log "===== OSD Front-End completed successfully ====="
exit $EXIT_SUCCESS
