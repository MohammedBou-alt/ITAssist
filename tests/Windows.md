# ITAssist 1.1.0-preview.1 validation

Use a separate writable test folder and a standard user account. Keep the
stable build, its reports and desktop shortcut separate. Do not relax
security settings to run a preview.

## Automated tests

In a trusted checkout, run both scripts from Windows PowerShell 5.1.

~~~powershell
.\App\ITAssist.ps1 -SelfTest
.\tests\Inventory.ps1
~~~

The second script uses synthetic data. It checks 47 cases covering Device
Manager codes, missing dates, WinGet output, Office channels, Windows
Update, opt-in behavior, privacy, HTML escaping and pagination. No live
providers are needed. The first script exercises ZIP, rule and CPU checks.

## Windows validation still required

- With all network options off, run a full scan. Check the new three pages.
  Compare device status and versions with Device Manager. Look for PowerPoint
  under Software on a PC where it is installed. Test search, Previous and
  Next with more than 20 records, then clear the search and scan again.
- Compare history with Windows Update. Check the distinction between past
  failures and current offers. A zero or missing date should stay unknown.
- On an authorized test PC, enable each update setting separately and then
  together. Run a full scan after each change. Compare driver and other
  offers with Windows Update, applications with WinGet and Office with
  File > Account. Confirm that no update is installed by ITAssist.
- Try an offline PC with checks enabled. Check partial or unavailable
  results, including on machines without WinGet or Click-to-Run.
- Confirm each finding opens its page. Run an audio-only scan and check
  it does not initiate update searches or clear the previous full inventory.
- Check the original HTML and both ZIPs locally. The filtered text and HTML
  must omit the application list, new driver list and update titles.
  Test opening and filtering a previous v1.0.2 report.
- Verify light and dark themes, narrow windows, closing during a scan, and
  removable storage using an authorized test PC. Record only redacted results.

## Earlier v1.0.2 baseline

### Evidence and scope

| Check | Evidence |
| --- | --- |
| Dashboard | The Windows 11 app displayed live CPU and memory readings |
| AI export | One full-scan ZIP opened successfully. The HTML text matched Report.txt and the archive contained only those two files |
| Local folder relocation | An earlier 1.0 build saved a report after the application folder was copied to a different path |
| Pending | Additional PCs, a physical USB drive, full private exports on Windows and live repair actions |

No personal test reports or screenshots are included.

### Repeatable checks

1. Review the source. In a trusted local checkout, run the command below
   in Windows PowerShell from the repository root.

   ~~~powershell
   .\App\ITAssist.ps1 -SelfTest
   ~~~

   Expect both in-memory ZIP checks, 59 diagnostic rule examples and six CPU
   calculations. The test should create no report or initiate repairs.
2. Open the dashboard. Let one minute of samples accumulate. Pause and resume
   live readings. Check that the data updates again.
3. Leave connectivity and file paths off. Run a full scan, open the HTML
   report and verify that connectivity is marked skipped. Match the scan
   time and report directory to Report history.
4. Export the same scan through Save AI report ZIP. Open the archive
   locally. Confirm exactly one timestamped folder with two files, Report.txt
   and Overview.html. Compare the readings. Check for private network details,
   raw battery history, custom playback names and individual file paths.
   Do not post the test data.
5. In a private test location, try Save original ZIP. Compare the extracted
   HTML files with the originals, including Battery.html if present. Cancel
   another export and check that existing files are unchanged.
6. Close the app and copy the test folder to a second local path containing
   spaces. Confirm the previous report opens there and a new scan is saved
   under the new path. Use a clean copy for any authorized second PC.
7. For a locally built launcher, run its self-test, then confirm the
   dashboard opens. In a disposable copy rename App and check that the
   launcher reports the missing script. Restore the folder. Change one byte
   of the disposable script and check that the launcher refuses the mismatch.

Record Windows version, build number and pass/fail outcomes. Omit personal
data. Avoid live repair actions during these checks.
