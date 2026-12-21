# SignPath Foundation readiness

[Privacy policy](../PRIVACY.md) · [Security policy](../SECURITY.md) · [Code signing policy](../CODE_SIGNING.md)

The stable public release is [v1.0.2 source](https://github.com/MohammedBou-alt/ITAssist/releases/tag/v1.0.2). The checks here prepare build evidence. The application and signing configuration remain pending.

## Inspect a verification run

1. In [Actions](https://github.com/MohammedBou-alt/ITAssist/actions), select **Windows source verification**. Match the logged checkout to the commit that triggered the run. For a pull request, GitHub normally tests its merge commit.
2. Inspect the PowerShell parser, script digest, launcher privileges, product name, version metadata and README links. A mismatched header fails the job. The job never rewrites it.
3. Verify the Windows x64 compiler archive against the SHA-256 pinned from the [Zig download index](https://ziglang.org/download/index.json). The job uses a GitHub-hosted Windows runner and performs two builds from the same five source inputs in separate temporary directories.
4. Compare both raw SHA-256 values. The comparison hash ignores only the four-byte PE COFF build timestamp in memory. It is never a download checksum. Any other difference fails the run. This checks repeatability within one job. Independent builders and runtime behavior still need verification.

The workflow has read-only repository access, persists no checkout credentials and requires no signing secrets. It does not run the app, call a signing service, upload binaries, create tags or publish releases. Pull requests cannot obtain signing approval through this workflow.

For a local source review, use a trusted checkout and an independently verified Zig 0.13.0 installation. These commands parse the source and compile temporary launchers. They never open the diagnostic dashboard.

~~~powershell
.\.github\scripts\Check-Source.ps1
.\.github\scripts\Check-Build.ps1 -Zig (Get-Command zig -CommandType Application).Source
~~~

## Before applying

- [ ] Confirm GitHub private vulnerability reporting is enabled and verify the [reporting route](../SECURITY.md) from a non-maintainer account.
- [ ] Confirm MFA on all contributor and signing accounts, protect release refs and confirm that SignPath accepts the proposed single-maintainer roles. Review contributions, workflow changes and toolchain changes before use.
- [ ] Review the [Foundation terms](https://signpath.org/terms), including project reputation, license and prior release in the requested format. Ask whether the source release meets the requirement for signing a portable EXE. Do not distribute a flagged or unreviewed build to meet it.
- [ ] Document the diagnostic scope, optional network access, confirmation before repairs, supported versions and privacy practices on the project and download pages. Preserve private data when recording test evidence.
- [ ] Resolve outstanding antivirus findings with the provider, record Windows acceptance tests and review all dependencies. Keep sensitive evidence private.
- [ ] Submit the [application](https://signpath.org/apply) only with accurate public release and usage evidence.

## After acceptance

Set up a trusted build using [SignPath's GitHub integration](https://docs.signpath.io/trusted-build-systems/github). Keep deployment separate from pull-request checks. Use a protected, manually approved release process and GitHub-hosted runners throughout. Configure strict artifact paths, product metadata and version constraints. Sign only reviewed first-party files.

Confirm provider support for two linked requests. First sign the PowerShell script, then calculate the launcher digest from the returned signed bytes. Rebuild and sign the launcher. Record the commit, run, artifact IDs, approval, signatures and final package checksum. Verify on Windows before distribution.

When the service is active, add the required Foundation attribution and a **Code signing policy** link to both the project homepage and each applicable release page. Keep older unsigned download labels accurate.
