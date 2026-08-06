# SCCM OSD Front-End

A lightweight WPF front-end for SCCM/MDT Operating System Deployment (OSD) task
sequences. It pops up mid-task-sequence, shows the technician the detected
hardware, and asks for the **target computer name** and **target
Organizational Unit (OU)**. On submit it writes these into the Task Sequence
environment so later steps (domain join, etc.) can use them.

This tool **only sets TS variables** - it does not perform the domain join or
configure any Task Sequence steps. Your Task Sequence must already contain
steps that read `OSDComputerName` and `OSDDomainOUName` (this is standard
MDT/ZTIGather behavior and also works with native SCCM "Apply Network
Settings" / domain-join steps that read these variables).

## What it does

1. Detects whether it's running inside a real Task Sequence by attempting to
   create the `Microsoft.SMS.TSEnvironment` COM object.
   - **Live TS mode**: writes `OSDComputerName` and `OSDDomainOUName` directly
     to the TS environment.
   - **Mock/test mode**: if the COM object can't be created (e.g. you're
     running the script on your own machine outside a TS), it logs what
     *would* have been written instead of failing. This lets developers and
     admins test the UI/validation logic standalone.
2. Reads hardware info via WMI/CIM (`Win32_ComputerSystemProduct`,
   `Win32_BIOS`, `Win32_ComputerSystem`, `Win32_NetworkAdapterConfiguration`,
   `Win32_PhysicalMemory`, `Win32_DiskDrive`) and displays whatever is
   available - manufacturer, model, serial number, BIOS version, current
   computer name, RAM, MAC address(es), disk(s). Missing classes (common in
   a minimal WinPE boot image) are skipped gracefully, each field just shows
   `-`.
3. Auto-detects the device type (Laptop/Desktop/Default) via
   `Win32_SystemEnclosure.ChassisTypes` and pre-selects the matching naming
   profile - see "Naming profiles & device type detection" below. The
   technician can override this in the "Device Type" dropdown at any time.
4. Validates the entered computer name against the **currently selected**
   naming profile from `config\Settings.xml` (max length, required prefix,
   regex pattern, forbidden characters), live-updating as the technician
   types or changes the device-type dropdown, and blocks submission until
   valid, with clear inline error messages.
5. Lets the technician pick an OU from a dropdown populated from the same XML
   file (friendly display name + full DistinguishedName).
6. On **Continue**: validates everything against the currently selected
   profile, writes the TS variables (or mock-logs them), closes the window,
   exits `0`.
7. On **Cancel**: closes the window and exits `1` without writing anything.

## Files

```
config/Settings.xml     - Admin-editable naming rules + OU list (no PS knowledge needed)
src/MainWindow.xaml     - WPF UI layout
src/OSDFrontEnd.ps1     - Main script: loads config, gathers hardware info, shows UI, sets TS vars
README.md               - This file
```

## Editing config/Settings.xml

Open it in any text/XML editor. It has two sections:

### `<NamingProfiles>`
Contains one or more `<Profile>` elements, each defining a full naming
convention for a device type:

```xml
<NamingProfiles>
  <Profile DeviceType="Laptop" Prefix="LAP-" Pattern="^LAP-[A-Za-z0-9]{3,11}$" MaxLength="15" ForbiddenCharacters="space,\,/,:,*,?,&quot;,&lt;,&gt;,|,_" />
  <Profile DeviceType="Desktop" Prefix="DSK-" Pattern="^DSK-[A-Za-z0-9]{3,11}$" MaxLength="15" ForbiddenCharacters="space,\,/,:,*,?,&quot;,&lt;,&gt;,|,_" />
  <Profile DeviceType="Default" Prefix="PC-" Pattern="^PC-[A-Za-z0-9]{3,12}$" MaxLength="15" ForbiddenCharacters="space,\,/,:,*,?,&quot;,&lt;,&gt;,|,_" />
</NamingProfiles>
```

| Attribute | Meaning |
|---|---|
| `DeviceType` | Unique label for this profile (e.g. `Laptop`, `Desktop`, `Default`, or any custom name). Shown as-is in the "Device Type" dropdown and matched against auto-detected chassis type. |
| `Prefix` | Required literal prefix (e.g. `PC-`). Leave `""` if no prefix is required. |
| `Pattern` | A .NET regex the **full name** must match. This is the authoritative check; keep it in sync with `Prefix`/`MaxLength` so error messages make sense. |
| `MaxLength` | Maximum total characters allowed in the computer name (NetBIOS hard limit is 15). |
| `ForbiddenCharacters` | Comma-separated list of characters that are never allowed (use the literal word `space` for a space character), shown individually in error messages. |

A `<Profile DeviceType="Default" .../>` is **mandatory** - it's the fallback
used whenever auto-detection doesn't match any other profile, or the
technician doesn't change the dropdown. Add, remove, rename, or reorder
`<Profile>` entries freely; the dropdown reflects your file's contents
dynamically (nothing is hardcoded in the script), with `Default` always
pinned last in the list for a natural UX regardless of its position in the
XML.

> **Migrating from the previous single-`<NamingRules>` version:** that format
> is no longer read by the script. Convert it to a single `Default` profile,
> e.g. old:
> ```xml
> <NamingRules><MaxLength>15</MaxLength><Prefix>PC-</Prefix><Pattern>^PC-[A-Za-z0-9]{3,12}$</Pattern><ForbiddenCharacters>space,_</ForbiddenCharacters></NamingRules>
> ```
> becomes:
> ```xml
> <NamingProfiles><Profile DeviceType="Default" Prefix="PC-" Pattern="^PC-[A-Za-z0-9]{3,12}$" MaxLength="15" ForbiddenCharacters="space,_" /></NamingProfiles>
> ```
> then add any additional device-specific `<Profile>` entries as needed.

### `<OrganizationalUnits>`
One `<OU DisplayName="..." DistinguishedName="..." />` element per OU you want
selectable. `DisplayName` is what the technician sees in the dropdown;
`DistinguishedName` is written verbatim to `OSDDomainOUName`. Order in the
file = order in the dropdown. Add, remove, or reorder freely.

The shipped file contains **example values only** (`contoso.com` OUs, a
`LAP-`/`DSK-`/`PC-` naming convention) - replace them with your real AD
structure and naming standard before using this in production.

If the file is missing or malformed (bad XML, missing required
elements/attributes, invalid regex, no `Default` profile), the script shows
an error dialog and exits with code `2` rather than guessing at defaults.

## Naming profiles & device type detection

The script auto-detects whether the machine is a laptop or desktop using
`Win32_SystemEnclosure.ChassisTypes` (works in both WinPE and full OS):

| Detected as | SMBIOS chassis type codes |
|---|---|
| **Laptop** | 8, 9, 10, 11, 12, 14, 18, 21 |
| **Desktop** | 3, 4, 5, 6, 7, 15, 16 |
| **Default** (fallback) | any other code, an empty/unknown result, or a failed WMI query |

The detected type is only honored if a matching `<Profile DeviceType="...">`
actually exists in `Settings.xml` - otherwise it falls back to `Default` and
logs why. This is all best-effort and logged; it never blocks the UI from
opening.

The "Device Type" dropdown in the UI is pre-selected to the auto-detected
profile but is always **editable by the technician** - this is intentional,
since auto-detection is best-effort and a technician may know better (e.g. a
docking-station desktop replacement that reports a laptop chassis). Changing
it immediately:
- Updates the naming-rule hint text under the computer name field (prefix,
  pattern, max length, forbidden characters for the newly selected profile).
- Re-validates whatever computer name is currently typed against the new
  profile's rules, updating/clearing the error message live.
- Shows an explicit, visible warning under the dropdown whenever the current
  selection differs from what was auto-detected, so overriding it is never
  silent.

Whichever profile is selected in the dropdown **at the moment Continue is
clicked** is what gets enforced and logged - not necessarily the
auto-detected one, since the technician may have deliberately overridden it.

## Integrating into an SCCM Task Sequence

Add a **"Run PowerShell Script"** step (or "Run Command Line" calling
`powershell.exe`) at the point in the sequence, after hardware is up and
before the domain-join/network-settings step that consumes
`OSDComputerName` / `OSDDomainOUName`. Typical settings:

- **PowerShell execution policy**: In WinPE, the TS host already runs
  unrestricted, but if you invoke `powershell.exe` directly (rather than the
  native "Run PowerShell Script" step type), pass
  `-ExecutionPolicy Bypass` explicitly:
  ```
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPTROOT%\src\OSDFrontEnd.ps1"
  ```
- **Working context**: the step runs as SYSTEM in both WinPE and a full-OS
  Refresh TS - this is fine, `Microsoft.SMS.TSEnvironment` and WMI are both
  accessible as SYSTEM.
- **Package the script**: add `src\`, `config\`, and the XAML file as an SCCM
  Package (or Application content) so they're staged into the TS working
  directory; reference the package in the step so `%SCRIPTROOT%` resolves.
- **STA requirement**: WPF requires a Single-Threaded Apartment. If your SCCM
  step type doesn't launch PowerShell in STA by default, call:
  ```
  powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "...\OSDFrontEnd.ps1"
  ```
- **Continue-on-error behavior**: set the step to **not** continue on error.
  Because exit codes are meaningful (see below), configure the TS step's
  "success codes" to include only `0`; any other code should fail/stop the
  sequence so a stalled or cancelled deployment doesn't proceed with a domain
  join using empty/garbage values. Configuring the specific failure handling
  behavior in SCCM (retry, notify, etc.) is left to the TS admin.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Success - computer name and OU validated and written (or mock-logged). |
| `1` | User clicked Cancel. |
| `2` | `config\Settings.xml` missing or malformed - see log file for details. |
| `3` | Unexpected/unhandled error (e.g. WPF assemblies unavailable, XAML failed to load, TS variable write failed) - see log file for details. |

## Testing standalone (mock mode)

You don't need a real Task Sequence to try this out. Just run the script on
any Windows machine (Windows 10/11, full OS) with PowerShell 5.1+:

```powershell
cd src
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\OSDFrontEnd.ps1
```

Since `Microsoft.SMS.TSEnvironment` won't exist outside a real TS, the script
automatically falls back to **mock mode** - this is clearly shown in the
window's mode banner and logged. Submitting the form logs the values that
would have been written instead of touching a real TS environment. A log
file is written to `%TEMP%\OSDFrontEnd.log` by default (override with
`-LogPath`); you can also override the config file location for testing with
`-ConfigPath`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\OSDFrontEnd.ps1 -ConfigPath 'C:\temp\TestSettings.xml' -LogPath 'C:\temp\test.log'
```

## Notes / limitations

- No live Active Directory query is performed - the OU list is static, as
  specified. If your OU list changes often, keep `Settings.xml` under source
  control and redeploy the content package.
- Hardware fields are best-effort; any WMI class unavailable in a minimal
  WinPE boot image is simply skipped (shown as `-`) rather than causing a
  failure.
