# ITAssist

**Windows diagnostics for helpdesk troubleshooting** · v1.0.2 · Windows PowerShell 5.1

ITAssist helps a technician answer three questions about a Windows laptop.
What does Windows report right now? Which readings need a closer look? What
can the user share without handing over the entire diagnostic history?

Run a scan to create a local HTML report. Pick one scan to export a filtered
ZIP for review by a technician or an AI assistant. No AI account, API key or
automatic upload is involved.

## A support example

A laptop shows 100% charge but runs down quickly. Suppose its design capacity
is 50,000 mWh and its full charge capacity is 25,000 mWh. ITAssist calculates
50% retained capacity. The battery can be fully charged while storing only
half its original energy. The next useful question is how long the laptop
lasts unplugged during normal use.

## Run from source

This repository contains source code. The optional launcher is built
separately. Use a writable local folder on Windows 11 x64 with Windows
PowerShell 5.1 and .NET Framework WPF. Start as a standard user on a PC
you have permission to inspect.

Review the code first. From the project root, in a Windows PowerShell session
that allows trusted local scripts, run the self-test and then open the app.

~~~powershell
.\App\ITAssist.ps1 -SelfTest
.\App\ITAssist.ps1
~~~

Select **Run full scan**, then **Open latest report**. The **Report history**
page lists the 50 most recent available scans. Use **Export report ZIP** for
the latest scan or **Export ZIP** beside an older one.

If launch is blocked, see [startup troubleshooting](README.txt).
Keep antivirus protection enabled. The source is unsigned.

## What the checks cover

| Area | What a technician can learn | Limitation |
| --- | --- | --- |
| Performance | CPU and memory trends over 60 seconds and top processes | Short samples can differ from Task Manager |
| Battery | Current charge and estimated capacity retained | Capacity alone cannot diagnose unexpected shutdowns |
| Storage | Free space and selected folder totals | Linked, inaccessible or offline entries can leave gaps |
| Network | Local settings and optional gateway, DNS and TCP tests | A single endpoint cannot establish general availability |
| Audio | Playback changes before and after plugging in earphones | Device status cannot detect audible buzzing |
| Printing | Service status, queue states and visible job count | A queue may report an unknown state even when it works |

**Smart diagnostics** uses local rules to distinguish findings from incomplete
or skipped checks. Scans write reports without applying repairs. The separate
**Repair Center** previews actions such as restarting an audio service or
flushing DNS. Each action requires confirmation and may require elevation.
A service or device restart can interrupt active work.

## Choose what to share

| Export | Contents | Intended use |
| --- | --- | --- |
| Save AI report ZIP | Report.txt and a filtered Overview.html with the same readings | Review a single scan before sharing |
| Save original ZIP | Original Overview.html and Battery.html when available | Private troubleshooting and archival |

The filtered export omits the raw battery report, detailed network settings,
playback names and largest-file paths. It can retain the laptop model, Windows
edition, driver versions, timestamps and folder totals. Inspect the text
before sharing. Both ZIPs are unencrypted. Keep reports, logs and exports
out of source control.

Connectivity tests are opt-in. They may ping the local gateway, resolve
www.microsoft.com and attempt a TCP connection to 1.1.1.1 on port 443.
Including the five largest file paths in the original report is also opt-in.

## Source and testing

- [App/ITAssist.ps1](App/ITAssist.ps1) contains the WPF interface, PowerShell
  checks, embedded C# sampling and audio code, HTML generation and ZIP export.
- [Source/launcher.c](Source/launcher.c) locates the adjacent script, checks
  its SHA-256 and starts Windows PowerShell. The digest checks file consistency.
  The optional desktop shortcut needs the compiled launcher.
- [Build instructions](Source/BUILD.txt) cover the x64 launcher and digest.
- [Validation checklist](tests/Windows.md) covers the test cases and limits.

The dashboard and filtered export were exercised on one Windows 11 laptop.
One full-scan ZIP was opened and its text and HTML contents matched.
Physical USB use, additional PCs and live repair actions remain unverified.
