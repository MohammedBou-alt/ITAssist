# Contributing to ITAssist

[Report a bug](https://github.com/MohammedBou-alt/ITAssist/issues/new?template=bug_report.yml) · [Request a feature](https://github.com/MohammedBou-alt/ITAssist/issues/new?template=feature_request.yml) · [Browse issues](https://github.com/MohammedBou-alt/ITAssist/issues)

You can help by reproducing a Windows problem, improving a troubleshooting
step, testing a change or submitting a fix. Documentation improvements are
welcome without a separate issue.

## Report a problem or suggest a change

Search the existing issues first. If someone reported the same behavior,
add your Windows build, ITAssist version and any new steps to that thread.

- **Bug report** — Describe what you clicked, what you expected and what
  happened. If the app failed to start, mention whether you used the
  PowerShell script or the optional launcher. See [startup help](README.txt).
- **Feature request** — Describe the support task and how you would tell
  whether the change worked. For example, a technician comparing two scans
  might want to see which checks changed from OK to Review.

**Issues and pull requests are public.** Use invented examples. Keep scan
folders, HTML reports, ZIP exports (including filtered ones) and raw logs
off GitHub. Remove usernames, file paths, device IDs, network addresses and
secrets from error messages and screenshots. For security concerns, follow the
[private reporting instructions](SECURITY.md). Review the [privacy policy](PRIVACY.md)
before sharing any examples.

## Make a change

1. Fork the repository, clone your fork and create a branch from `main`.
   Use a short name such as `fix/battery-rounding`.
2. Keep the change focused. The dashboard, diagnostic rules and export logic
   live in [App/ITAssist.ps1](App/ITAssist.ps1). The optional Windows launcher
   lives in [Source/launcher.c](Source/launcher.c).
3. Preserve read-only scans, opt-in connectivity tests and separate
   confirmation for each repair. Keep private details out of filtered exports.
4. If you edit the script, preserve its ASCII encoding and CRLF line endings.
   The launcher checks its exact bytes. Review your changes, then follow the
   [build instructions](Source/BUILD.txt) to update `Source/digest.h`.
   Include the updated header with the script. Leave compiled binaries out.

## Check your work

For code changes, review the source and use Windows PowerShell 5.1 on an
authorized Windows PC. From the repository root, run the built-in tests.

~~~powershell
.\App\ITAssist.ps1 -SelfTest
~~~

For a UI change, start the app with `.\App\ITAssist.ps1` and check the
affected screen. The [Windows checklist](tests/Windows.md) covers the
dashboard, scans, exports and launcher. Use previews when testing Repair
Center. Leave repairs unconfirmed. For a rule change, include an example
with synthetic readings that exercises the changed behavior.

For documentation changes, preview the Markdown and check the links.
For issue forms, check the YAML and review the prompts for privacy.

## Open a pull request

Push your branch to your fork and open a pull request against
`MohammedBou-alt/ITAssist` on `main`. Include the problem, the change, any
related issue number and the checks you ran. Mention anything you could
not test. Review the diff for private data and unrelated files before
submitting.
