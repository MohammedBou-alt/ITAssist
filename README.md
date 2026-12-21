# ITAssist

**Windows diagnostics for helpdesk troubleshooting** · v1.1.0-preview.1 · Windows PowerShell 5.1

> **Development preview** · [v1.0.2 remains the stable release](https://github.com/MohammedBou-alt/ITAssist/releases/tag/v1.0.2).
> Use a separate writable folder. This branch needs testing on Windows 11 x64.
> The screenshots below show earlier versions.

## Check drivers and software

Select **Run full scan** as a standard user. These three pages work with local records by default. Use the search box to filter records and page through 20 at a time.

| Page | Local readings | Optional check in Settings |
| --- | --- | --- |
| Drivers | Driver records, providers, versions and dates, plus Device Manager status. Code 28 means a driver is missing. | **Check Windows and driver updates** lists driver offers from the configured Windows Update service. |
| Software | Registered desktop apps for the computer and current user. Standard Click-to-Run folders are also checked for PowerPoint, Word, Excel, classic Outlook, OneNote and Access. | **Check app and Office updates** lists WinGet upgrade candidates and compares the Office suite build to its configured release channel. |
| Windows Update | Restart request and up to 20 installation attempts from the latest 100 events. The last success is limited to this history. | **Check Windows and driver updates** shows non-driver offers, including optional updates. |

Turn on only the sources your organization permits, then run another full scan.
Neither option installs updates. The existing connectivity test is independent.
Windows Update uses the system's default service. WinGet runs
`list --upgrade-available --source winget --disable-interactivity` and can refresh
local catalogs. ITAssist reads Microsoft's public
[Office channel feed](https://clients.config.office.net/releases/v1.0/OfficeReleases)
over HTTPS without sending local version numbers or requesting a registry URL.
Checks can contact external services. The Office feed and WinGet table format
can change.

**Interpreting a result**

- A driver date is distinct from the installation date. Registry dates can reflect maintenance. Missing dates stay unknown.
- Offers are separate records. There is no name-based guess about which driver or application an offer replaces. WinGet cannot match every desktop, Store or portable app. Unrecognized output or zero verifiable rows leaves coverage uncertain.
- A newer Office build may be staged or deferred by your organization. Verify it in PowerPoint under **File > Account** and follow IT policy.
- Disabled, unsupported, partial and failed checks never establish that the machine is fully updated. Check your management portal when coverage is limited.
- The original HTML and original ZIP can reveal software and hardware inventories. Keep them private. The filtered ZIP retains scan summaries and omits the new item lists, Office builds and update titles. Review it before sharing.

## Dashboard

ITAssist gives Windows helpdesk technicians a live view of a PC and a local
HTML report they can review after a scan. For a second opinion, export one
scan as a filtered ZIP and review it before sharing. ITAssist does not
upload reports or require an AI account.

[![ITAssist Overview showing CPU and memory graphs, free disk space, battery charge and the busiest processes](docs/screenshots/01-dashboard.webp)](docs/screenshots/01-dashboard.webp)

[Run from source](#run-from-source) · [Battery example](#a-battery-support-case) · [Compare report exports](#choose-what-to-share)

## A battery support case

**Why does a laptop run down quickly even when it shows 100% charge?**
In these screenshots, a full charge holds 19,958 mWh. The battery was designed
to hold 40,005 mWh. That leaves **49.9% of the original capacity**. Ask how
long the laptop lasts unplugged during normal use before recommending a
replacement.

<details>
<summary>Smart diagnostics · See the battery warning and the incomplete checks</summary>

![Smart diagnostics showing one battery warning, three limited or skipped checks and eight passing checks](docs/screenshots/02-smart-diagnostics.webp)

</details>

<details>
<summary>System and battery · Compare full charge capacity with design capacity</summary>

![Windows reports 19,958 mWh at full charge and 40,005 mWh by design](docs/screenshots/03-system-battery.webp)

</details>

<details>
<summary>View an HTML report from an earlier scan (v1.0.1)</summary>

![Local HTML report showing memory usage, free storage, retained battery capacity and recommended checks](docs/screenshots/05-diagnostic-report.webp)

</details>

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

<details>
<summary>View the Repair Center before selecting an action</summary>

![Preview options for Realtek, Windows Audio, printing and DNS with no repairs requested](docs/screenshots/04-repair-center.webp)

</details>

## Choose what to share

| Export | Contents | Intended use |
| --- | --- | --- |
| Save AI report ZIP | Report.txt and a filtered Overview.html with the same readings | Review a single scan before sharing |
| Save original ZIP | Original Overview.html and Battery.html when available | Private troubleshooting and archival |

<details>
<summary>View the two ZIP export options</summary>

![Export one scan locally as a filtered ZIP for troubleshooting or as a private archive of the original files](docs/screenshots/06-report-export.webp)

</details>

The filtered export omits the raw battery report, detailed network settings,
playback names and largest-file paths. It can retain the laptop model, Windows
edition, driver versions, timestamps and folder totals. Inspect the text
before sharing. Both ZIPs are unencrypted. Keep reports, logs and exports
out of source control.

Connectivity tests are opt-in. They may ping the local gateway, resolve
www.microsoft.com and attempt a TCP connection to 1.1.1.1 on port 443.
Including the five largest file paths in the original report is also opt-in.

## Source and testing

[Browse all six screenshots](docs/screenshots). The app views show v1.0.2.
The HTML report example comes from v1.0.1. Local paths and the export ID
have been removed.

- [App/ITAssist.ps1](App/ITAssist.ps1) contains the WPF interface, PowerShell
  checks, embedded C# sampling and audio code, HTML generation and ZIP export.
- [Source/launcher.c](Source/launcher.c) locates the adjacent script, checks
  its SHA-256 and starts Windows PowerShell. The digest checks file consistency.
  The optional desktop shortcut needs the compiled launcher.
- [Build instructions](Source/BUILD.txt) cover the x64 launcher and digest.
- [Validation checklist](tests/Windows.md) covers the test cases and limits.

In v1.0.2 the dashboard and filtered export were exercised on one Windows 11 laptop.
One full-scan ZIP was opened and its text and HTML contents matched.
Physical USB use, additional PCs and live repair actions remain unverified.

## Contributing

[Report a bug](https://github.com/MohammedBou-alt/ITAssist/issues/new?template=bug_report.yml) · [Request a feature](https://github.com/MohammedBou-alt/ITAssist/issues/new?template=feature_request.yml) · [Contributor guide](CONTRIBUTING.md)

GitHub issues are public. Share a short, redacted example and keep your
scan reports and ZIP exports private.

## License

ITAssist is available under the [MIT License](LICENSE).
