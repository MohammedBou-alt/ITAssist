# ITAssist security policy

## Versions

| Track | Scope |
| --- | --- |
| [v1.0.2](https://github.com/MohammedBou-alt/ITAssist/releases/tag/v1.0.2) | Current stable source release. Report suspected security issues against this version. |
| v1.1 development and previews | Under review. Report findings with the commit or preview number. Keep previews off production and shared machines. |
| Older versions | No separate maintenance track. Please identify the affected version without rerunning a blocked file. |

## Report a concern privately

1. Open [ITAssist security advisories](https://github.com/MohammedBou-alt/ITAssist/security/advisories). If **Report a vulnerability** is available, use it to contact the maintainer privately.
2. If the button is missing, open a [general contact request](https://github.com/MohammedBou-alt/ITAssist/issues/new?title=Private%20security%20contact%20requested) with only the words **Private security contact requested**. Wait for a private channel before providing details. The request itself is public.
3. In the private report, include the version or commit, Windows version, affected feature, expected behavior, impact and a minimal description using invented data. For an antivirus alert, include the product, detection name, approximate time and file hash if already available.

Do not post diagnostic ZIPs, battery reports, internal addresses, usernames, device IDs, credentials, samples or sensitive reproduction details in public. If a company device is involved, contact its IT team first.

## If a file is blocked

Stop using the affected copy. Keep protection and quarantine enabled. Do not restore, exclude or redistribute a flagged file to test it. Preserve the alert and any vendor reference privately. A matching checksum establishes file consistency. It cannot determine whether a detection is correct.

## Maintainer response

The maintainer reviews reports privately, requests redacted evidence when needed and identifies affected versions. Hold distribution of the affected build while a serious concern is investigated. Coordinate a fix, regression checks and an advisory with the reporter where appropriate. If signing credentials may be compromised, suspend signing, notify the provider and assess revocation before resuming.

See the [privacy policy](PRIVACY.md) for local data handling and the [code signing policy](CODE_SIGNING.md) for release verification.
