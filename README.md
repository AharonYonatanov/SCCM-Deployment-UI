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
3. Validates the entered computer name against rules loaded from
   `config\Settings.xml` (max length, required prefix, regex pattern,
   forbidden characters) and blocks submission until valid, with clear
   inline error messages.
4. Lets the technician pick an OU from a dropdown populated from the same XML
   file (friendly display name + full DistinguishedName).
5. On **Continue**: validates everything, writes the TS variables (or
   mock-logs them), closes the window, exits `0`.
6. On **Cancel**: closes the window and exits `1` without writing anything.

## Files

```
config/Settings.xml     - Admin-editable naming rules + OU list (no PS knowledge needed)
src/MainWindow.xaml     - WPF UI layout
src/OSDFrontEnd.ps1     - Main script: loads config, gathers hardware info, shows UI, sets TS vars
README.md               - This file
```

## Editing config/Settings.xml

Open it in any text/XML editor. It has two sections:

### `<NamingRules>`
| Element | Meaning |
|---|---|
| `MaxLength` | Maximum total characters allowed in the computer name (NetBIOS hard limit is 15). |
| `Prefix` | Required literal prefix (e.g. `PC-`). Leave empty (`<Prefix></Prefix>`) if no prefix is required. |
| `Pattern` | A .NET regex the **full name** must match. This is the authoritative check; keep it in sync with `Prefix`/`MaxLength` so error messages make sense. |
| `ForbiddenCharacters` | Comma-separated list of characters that are never allowed (use the literal word `space` for a space character), shown individually in error messages. |

### `<OrganizationalUnits>`
One `<OU DisplayName="..." DistinguishedName="..." />` element per OU you want
selectable. `DisplayName` is what the technician sees in the dropdown;
`DistinguishedName` is written verbatim to `OSDDomainOUName`. Order in the
file = order in the dropdown. Add, remove, or reorder freely.

The shipped file contains **example values only** (`contoso.com` OUs, a
`PC-` naming convention) - replace them with your real AD structure and
naming standard before using this in production.

If the file is missing or malformed (bad XML, missing required
elements/attributes, invalid regex), the script shows an error dialog and
exits with code `2` rather than guessing at defaults.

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
