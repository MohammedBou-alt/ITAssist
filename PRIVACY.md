# ITAssist privacy policy

Applies to the [v1.0.2 source release](https://github.com/MohammedBou-alt/ITAssist/releases/tag/v1.0.2). The development branch adds the optional services described below. Review the exact version you use.

## Before a scan

Use ITAssist only on a computer you have permission to inspect. Use a private, writable folder. On a shared or managed PC, follow the organization's rules for diagnostic data. **Running from a USB drive can leave readable reports from multiple computers on that drive.**

ITAssist has no account system, built-in analytics or automatic report upload. It collects local information to display readings, explain diagnostic findings and produce reports. The separate Repair Center requires confirmation before changing a device, service or DNS cache.

| Information | Use and storage in v1.0.2 |
| --- | --- |
| CPU, RAM, storage, model and Windows version | The dashboard shows live data. Reports include selected readings. Process names are displayed live and excluded from saved reports. |
| Battery | Capacity estimates can come from a Windows battery report. The original file can include computer and battery identifiers and usage history. |
| Network | The original report can include adapter information, IP addresses, DNS servers and gateways even with connectivity tests off. |
| Audio and printing | The app checks playback devices, drivers, services, queue state and visible job counts. Playback names may appear in the private report. |
| Storage | Scans inspect file metadata in selected folders. Saving the five largest paths found is optional. Paths can contain account and document names. |

## Files you control

- Scans create timestamped folders under `Reports` next to the portable app. Files can include `Overview.html` and `Battery.html`. Collapsing a section does not hide it from someone who can read the file.
- The history view shows up to 50 reports. Older files stay on disk. ITAssist does not expire them automatically.
- **Original ZIP** copies the report files. **AI report ZIP** creates filtered text and HTML. Filtering removes selected details but may retain the device model, OS, driver versions, folder totals and scan time. Both ZIP types are unencrypted. The AI button saves files locally. It makes no request to an AI service.
- Inspect every file before sharing. Never add reports to GitHub issues or commits. Cloud sync, backups, network folders and any service you choose to share with can retain their own copies.
- To remove your data, close the app and delete only the report folders and exported files you are authorized to remove. Check copies on USB drives and in synced storage. Removing the app alone can leave exports elsewhere.

## Optional connections

The connectivity test is off by default. Enabling it can ping the gateway, ask your DNS resolver for `www.microsoft.com` and try a TCP connection to Cloudflare's `1.1.1.1` on port 443. The test does not send a report. Network operators and providers can observe connection metadata, including addresses and timing.

The [v1.1 development branch](https://github.com/MohammedBou-alt/ITAssist/tree/develop/v1.1.0) adds local driver, software, Office and update inventories. Full reports there may include program names, versions and update titles. Separate optional checks may contact the configured Windows Update service, the WinGet community source and Microsoft's Office release feed. WinGet can refresh its local catalogs. Windows, antivirus tools and providers may make independent connections under their own policies.

See the [Microsoft privacy statement](https://privacy.microsoft.com/privacystatement), [Cloudflare privacy policy](https://www.cloudflare.com/privacypolicy/) and [GitHub privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement). GitHub hosts project files and receives information you submit there. It does not receive your ITAssist scans automatically.

For a privacy or security concern, follow the [private reporting instructions](SECURITY.md). Use synthetic examples whenever possible.
