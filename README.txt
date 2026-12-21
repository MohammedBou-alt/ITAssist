ITAssist 1.1.0-preview.1 | Startup troubleshooting

The repository contains source code. Follow README.md to run the script.
The optional launcher can be built from Source using Source/BUILD.txt.

If PowerShell reports an unsigned or restricted script, review the code
and consult your local execution policy. Use Get-ExecutionPolicy -List to
display the effective scopes. Follow managed-device rules. Do not disable
antivirus or add exceptions to make ITAssist run.

If the launcher cannot find the script, keep ITAssist.exe at the project
root beside the App folder. If its integrity check fails, verify the
checkout and line endings. Rebuild the digest only after reviewing deliberate
source changes. A file hash cannot establish publisher identity or safety.

If an antivirus product flags a file, stop and investigate its verdict.
The unsigned launcher prompted Avast CyberCapture during local testing.
A final verdict was not recorded. No compiled EXE is included here.

For a startup failure on an authorized, trusted checkout, run the following
in Windows PowerShell from the project root to see the self-test output.

  .\App\ITAssist.ps1 -SelfTest

For support, share only the error text after removing personal information.
Keep real diagnostic reports, account names and device IDs private.
