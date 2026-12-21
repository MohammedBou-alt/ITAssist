# Code signing policy

**Current status — unsigned source release.** [ITAssist v1.0.2](https://github.com/MohammedBou-alt/ITAssist/releases/tag/v1.0.2) remains stable. ITAssist is preparing for a possible SignPath Foundation application. No Foundation approval, certificate, sponsorship or signed download is claimed. CI checks do not sign or publish files.

## Responsibility

| Role | Responsible maintainer | Responsibility |
| --- | --- | --- |
| Author and committer | [@MohammedBou-alt](https://github.com/MohammedBou-alt) | Maintain the source, dependencies, build scripts and workflow. |
| Reviewer | [@MohammedBou-alt](https://github.com/MohammedBou-alt) | Review outside contributions and changes to build or signing inputs before accepting them. |
| Proposed release approver | [@MohammedBou-alt](https://github.com/MohammedBou-alt) | Check the exact commit, run, artifacts and test evidence. Manually approve or reject each future signing request. |

This is a single-maintainer project. The roles above do not provide independent review. Before enrolling, confirm the permitted role structure with the provider and require multi-factor authentication for every GitHub and signing account involved. Keep private keys, signing tokens and customer data out of the repository, logs and pull requests.

## What the build verifies today

The [Windows verification workflow](.github/workflows/windows.yml) checks the source and digest, builds the native x64 launcher twice with a pinned compiler and compares the outputs. Its log distinguishes exact hashes from a comparison that ignores only the PE build timestamp. No binaries leave the verification job as downloadable artifacts. The [build notes](docs/signing-readiness.md) describe what remains before signing.

## Conditions for a signed release

1. Limit signing to reviewed ITAssist code under the [MIT license](LICENSE). Verify the origin, license and ownership of every component. Exclude external tools, user reports, logs and unrelated executables.
2. Review application changes, build definitions and dependencies. Require a trusted GitHub-hosted build from a reviewed, protected release ref. Keep signing credentials inaccessible to untrusted branches and pull requests.
3. Verify the product name, version, file list, expected signer and source commit. Hold any build with unresolved antivirus findings or failed tests.
4. Obtain manual approval for each signing request. The PowerShell script must be signed and timestamped before computing the exact digest embedded in the launcher. Build the launcher against those signed bytes, then sign and timestamp the launcher. Reject stale digests or any unexplained change.
5. Validate both Authenticode signatures, signer identity, timestamps and packaged hashes on Windows. Retain the link from the commit and build run to the approved artifacts. Publish a release only after review, with verification instructions, hashes and links to this policy and the [privacy policy](PRIVACY.md).

If the Foundation accepts the project, identify the actual publisher and add its required attribution to the project and download pages when the service is in use. The [SignPath Foundation terms](https://signpath.org/terms) govern eligibility.

## Check a future signed download

Check the release page for the expected publisher and SHA-256 values. Inspect signatures from the extracted directory without starting the application.

~~~powershell
Get-AuthenticodeSignature -LiteralPath '.\ITAssist.exe', '.\App\ITAssist.ps1' |
    Select-Object Path, Status, SignerCertificate, TimeStamperCertificate
Get-FileHash -Algorithm SHA256 -LiteralPath '.\ITAssist.exe', '.\App\ITAssist.ps1'
~~~

For a release advertised as signed, stop if either signature is invalid, missing, untimestamped or from an unexpected publisher, or if hashes differ. A valid signature cannot settle a malware alert. Follow the [security policy](SECURITY.md) if a file is blocked.
