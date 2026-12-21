# ITAssist 1.1.0-preview.1 Portable | Windows PowerShell 5.1, STA
# Use -SelfTest to run built-in example cases without querying Windows or creating reports.
# Saves private reports in ..\Reports relative to this file. Diagnostics are read-only. Only manually confirmed repairs can change device or service state or flush DNS.
# Connectivity tests (gateway, www.microsoft.com, 1.1.1.1:443) are opt-in.
param([switch]$SelfTest)
$ErrorActionPreference = 'Stop'
# A Windows PowerShell session loads the sampler once. Diagnostics can still run if it fails.
if (-not ('ITAssist100.Sampler' -as [type])) {
    try {
        Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

namespace ITAssist100 {
    // The worker polls ISearchJob. WUA requires a DISPID 0 callback even
    // when no progress is dispatched back to the PowerShell runspace.
    [ComVisible(true), ClassInterface(ClassInterfaceType.AutoDispatch)]
    public sealed class UpdateCompletion {
        [DispId(0)] public void Invoke(object job, object args) {}
    }
    public sealed class CpuMeter : IDisposable {
        // Processor time measures busy time. Keep native time deltas as a fallback
        // for machines with localized or unavailable performance counters.
        [DllImport("kernel32.dll")]
        static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
        PerformanceCounter pc;
        long lastIdle, lastTotal;
        bool haveTimes;
        public string Source = "Waiting";
        public CpuMeter() {
            foreach (string category in new string[] { "Processor Information", "Processor" }) {
                try {
                    pc = new PerformanceCounter(category, "% Processor Time", "_Total", true);
                    pc.NextValue(); // rate counters need two samples
                    break;
                } catch { Dispose(); }
            }
            NativePercent();
        }
        public static double Busy(long idleDelta, long totalDelta) {
            if (totalDelta <= 0 || idleDelta < 0 || idleDelta > totalDelta) return -1;
            return 100.0 * (totalDelta - idleDelta) / totalDelta;
        }
        double NativePercent() {
            long idle, kernel, user;
            if (!GetSystemTimes(out idle, out kernel, out user)) { haveTimes = false; return -1; }
            long total = kernel + user; // kernel includes idle
            double result = haveTimes ? Busy(idle-lastIdle,total-lastTotal) : -1;
            lastIdle = idle; lastTotal = total; haveTimes = true;
            return result;
        }
        public double Sample() {
            double fallback = NativePercent();
            if (pc != null) {
                try {
                    double value = pc.NextValue();
                    if (value >= 0 && value <= 100) { Source = "Processor time"; return value; }
                } catch { Dispose(); }
            }
            Source = fallback >= 0 ? "System time delta" : "Unavailable";
            return fallback;
        }
        public static double Scan() {
            using (CpuMeter sensor = new CpuMeter()) {
                Thread.Sleep(1000);
                return sensor.Sample();
            }
        }
        public void Dispose() {
            if (pc != null) { pc.Dispose(); pc = null; }
        }
    }
    public sealed class Row {
        public string Name;
        public int Id;
        public double Usage = -1;
        public long Bytes;
    }
    public sealed class Sample {
        public double Cpu = -1, Ram = -1, Time;
        public long Total, Used;
        public DateTime At;
        public string Source;
        public Row[] ByCpu, ByRam;
        public int Generation;
    }
    public sealed class Sampler : IDisposable {
        [StructLayout(LayoutKind.Sequential)]
        struct Mem {
            public uint Size, Load;
            public ulong Physical, Available, Page, PageAvailable, Virtual, VirtualAvailable, Extended;
        }
        [DllImport("kernel32.dll")]
        static extern bool GlobalMemoryStatusEx(ref Mem info);
        struct Previous {
            public long Started, Ticks;
            public double Time;
        }
        Dictionary<int,Previous> previous = new Dictionary<int,Previous>();
        readonly object gate = new object();
        readonly Stopwatch clock = Stopwatch.StartNew();
        readonly Thread worker;
        bool closed, active;
        int interval = 1000, generation;
        Sample latest;
        string error = "";
        public Sample Latest { get { lock(gate) return latest; } }
        public string Error { get { lock(gate) return error; } }
        public int Generation { get { lock(gate) return generation; } }
        public Sampler() {
            worker = new Thread(Loop);
            worker.IsBackground = true;
            worker.Name = "ITAssist metrics";
            worker.Start();
        }
        public void Configure(bool enabled, int millis) {
            lock (gate) {
                if (closed || (enabled == active && millis == interval)) return;
                active = enabled;
                interval = Math.Max(1000, Math.Min(5000, millis));
                latest = null; error = ""; generation++;
                Monitor.PulseAll(gate);
            }
        }
        public static double ProcessPercent(long delta, double elapsed, int cores) {
            if (delta < 0 || elapsed <= 0 || cores < 1) return -1;
            return Math.Min(100.0, 100.0 * delta / TimeSpan.TicksPerSecond / elapsed / cores);
        }
        static Row[] Best(List<Row> rows, bool cpu) {
            rows.Sort(delegate(Row a, Row b) {
                int d = cpu ? b.Usage.CompareTo(a.Usage) : b.Bytes.CompareTo(a.Bytes);
                return d == 0 ? a.Id.CompareTo(b.Id) : d;
            });
            return rows.GetRange(0, Math.Min(5,rows.Count)).ToArray();
        }
        void Processes(Sample s) {
            Dictionary<int,Previous> next = new Dictionary<int,Previous>();
            List<Row> cpu = new List<Row>(), ram = new List<Row>();
            foreach (Process p in Process.GetProcesses()) {
                using (p) {
                    try {
                        if (p.Id == 0) continue;
                        Row row = new Row { Id = p.Id, Name = p.ProcessName };
                        try {
                            row.Bytes = p.WorkingSet64;
                            if (row.Bytes > 0) ram.Add(row);
                        } catch (Exception) { }
                        // Identity includes start time so that a reused PID never inherits CPU time.
                        Previous cur = new Previous { Started = p.StartTime.ToUniversalTime().Ticks,
                            Ticks = p.TotalProcessorTime.Ticks, Time = clock.Elapsed.TotalSeconds };
                        Previous old;
                        if (previous.TryGetValue(row.Id, out old) && cur.Started == old.Started) {
                            row.Usage = ProcessPercent(cur.Ticks-old.Ticks, cur.Time-old.Time, Environment.ProcessorCount);
                            if (row.Usage >= 0) cpu.Add(row);
                        }
                        next[row.Id] = cur;
                    } catch (Exception) { } // protected process or process exited during sampling
                }
            }
            previous = next;
            s.ByCpu = Best(cpu,true);
            s.ByRam = Best(ram,false);
        }
        void Loop() {
            for (;;) {
                int token, period;
                lock(gate) {
                    while (!closed && !active) Monitor.Wait(gate);
                    if (closed) return;
                    token = generation; period = interval;
                }
                try {
                    previous.Clear();
                    using (CpuMeter sensor = new CpuMeter()) {
                        long due = clock.ElapsedMilliseconds + period;
                        Processes(new Sample());
                        for (;;) {
                            lock(gate) {
                                while (!closed && token == generation && clock.ElapsedMilliseconds < due)
                                    Monitor.Wait(gate, (int)Math.Max(1L, due-clock.ElapsedMilliseconds));
                                if (closed) return;
                                if (token != generation) break;
                            }
                            Sample s = new Sample { Time = clock.Elapsed.TotalSeconds, At = DateTime.Now, Generation = token };
                            s.Cpu = sensor.Sample();
                            s.Source = sensor.Source;
                            Mem m = new Mem();
                            m.Size = (uint)Marshal.SizeOf(typeof(Mem));
                            if (GlobalMemoryStatusEx(ref m) && m.Physical > 0 && m.Available <= m.Physical) {
                                s.Total = (long)m.Physical;
                                s.Used = (long)(m.Physical-m.Available);
                                s.Ram = 100.0 * s.Used / s.Total;
                            }
                            Processes(s);
                            lock(gate) {
                                if (closed) return;
                                if (token != generation) break;
                                latest = s;
                            }
                            due += period;
                            if (due <= clock.ElapsedMilliseconds) due = clock.ElapsedMilliseconds + period;
                        }
                    }
                } catch (Exception ex) {
                    lock(gate) {
                        if (generation == token) { error = ex.Message; active = false; }
                    }
                }
            }
        }
        public void Dispose() {
            lock(gate) { closed = true; Monitor.PulseAll(gate); }
            worker.Join(1000);
        }
    }
}
'@
    } catch {
        if ($SelfTest) { throw }
        Write-Warning ("Performance sampler unavailable. " + $_.Exception.Message)
    }
}
$engine = {
param($sync)
function Publish-Reading([string]$Label, [string]$Reading) {
    $sync.Messages.Enqueue(@{Label=$Label; Reading=$Reading; Group=$sync.Category})
}
$DevicesOnly = ($sync.Mode -ne 'Full')
$CompareAudio = ($sync.Mode -eq 'Compare')
$IncludePaths = $sync.Paths
$LocalOnly = !$sync.Online
if ($CompareAudio) { $DevicesOnly = $true }
$used = $free = $retained = $client = $null
$ErrorActionPreference = 'Stop'
# Smart diagnostics use the current scan only. First matching rule per signal wins.
$rules = ConvertFrom-Json -InputObject @'
[
 {
  "Field": "Capacity",
  "When": "missing",
  "Level": "Limited",
  "Title": "Battery capacity unavailable",
  "Why": "Windows did not supply a matching pair of design and full charge values.",
  "Step": "Check Installed batteries in the Windows battery report if available. Do not estimate wear from charge level."
 },
 {
  "Field": "Capacity",
  "When": "lt:80",
  "Level": "Review",
  "Title": "Reduced battery capacity",
  "Why": "The battery holds less energy than when new. It can still display 100% charge.",
  "Step": "Check how long it lasts unplugged during normal use. Consider replacement if that time is too short for your needs."
 },
 {
  "Field": "Capacity",
  "When": "gt:120",
  "Level": "Limited",
  "Title": "Unusual capacity reading",
  "Why": "The reported full charge capacity is far above the original rating.",
  "Step": "Compare the two numbers in the Windows battery report before relying on the estimate."
 },
 {
  "Field": "Capacity",
  "When": "known",
  "Level": "OK",
  "Title": "Battery capacity check",
  "Why": "The estimate did not trigger the wear reminder. Runtime also depends on workload.",
  "Step": "Compare readings over time if battery life changes."
 },
 {
  "Field": "Disk",
  "When": "missing",
  "Level": "Limited",
  "Title": "Free space unavailable",
  "Why": "The system drive did not return a usable measurement.",
  "Step": "Open This PC and check the free space on the Windows drive."
 },
 {
  "Field": "Disk",
  "When": "lt:5",
  "Level": "Attention",
  "Title": "Very little free space",
  "Why": "Windows may have trouble creating temporary files or installing updates.",
  "Step": "Review Storage in Windows Settings. Move large personal files only after verifying your backup."
 },
 {
  "Field": "Disk",
  "When": "lt:10",
  "Level": "Review",
  "Title": "Free space is running low",
  "Why": "Less than 10% of the Windows drive is free.",
  "Step": "Review Downloads and large files under Storage. Check file contents before deleting anything."
 },
 {
  "Field": "Memory",
  "When": "ge:85",
  "Level": "Review",
  "Title": "High memory use in this sample",
  "Why": "Open applications or a temporary workload can leave little memory available.",
  "Step": "Sort Task Manager by Memory, save your work and close unused apps. Scan again after a few minutes."
 },
 {
  "Field": "Cpu",
  "When": "ge:90",
  "Level": "Review",
  "Title": "High processor load in this sample",
  "Why": "A short burst during a scan can be normal.",
  "Step": "Check CPU in Task Manager after the scan finishes. Investigate only if usage stays high while idle."
 },
 {
  "Field": "Cpu",
  "When": "missing",
  "Level": "Limited",
  "Title": "Processor load unavailable",
  "Why": "Windows did not return a usable reading.",
  "Step": "Check Task Manager and repeat the scan."
 },
 {
  "Field": "Cpu",
  "When": "known",
  "Level": "OK",
  "Title": "Processor load",
  "Why": "This reading did not trigger a reminder.",
  "Step": "Check again during a slowdown if the problem returns."
 },
 {
  "Field": "Memory",
  "When": "missing",
  "Level": "Limited",
  "Title": "Memory use unavailable",
  "Why": "Windows did not return a usable reading.",
  "Step": "Check Task Manager and repeat the scan."
 },
 {
  "Field": "Memory",
  "When": "known",
  "Level": "OK",
  "Title": "Memory use",
  "Why": "This reading did not trigger a reminder.",
  "Step": "Check again during a slowdown if the problem returns."
 },
 {
  "Field": "Disk",
  "When": "known",
  "Level": "OK",
  "Title": "Free space",
  "Why": "This reading did not trigger a reminder.",
  "Step": "Check again during a slowdown if the problem returns."
 },
 {
  "Field": "Coverage",
  "When": "gt:0",
  "Level": "Limited",
  "Title": "Some folder totals are incomplete",
  "Why": "An offline folder, a link, an access restriction or a scan limit can leave gaps.",
  "Step": "See Storage for the affected folders. Use Windows Storage settings to check usage across the entire drive."
 },
 {
  "Field": "Coverage",
  "When": "known",
  "Level": "OK",
  "Title": "Selected folder scan",
  "Why": "No skipped entries were reported in the selected folders.",
  "Step": "The selected folders cover only part of the drive."
 },
 {
  "Field": "Internet",
  "When": "Off",
  "Level": "Skipped",
  "Title": "Connectivity tests are off",
  "Why": "No gateway, DNS or TCP test was requested.",
  "Step": "To investigate a connection issue, enable Test connectivity in Settings and run a full scan."
 },
 {
  "Field": "Internet",
  "When": "DnsOnly",
  "Level": "Review",
  "Title": "TCP test did not connect",
  "Why": "The name resolved, possibly from cache. One blocked address or port could explain this result.",
  "Step": "Open a second website and check any VPN or network restrictions before changing settings."
 },
 {
  "Field": "Internet",
  "When": "TcpOnly",
  "Level": "Review",
  "Title": "Name lookup failed",
  "Why": "The IP connection worked. A DNS issue or a problem specific to the test name is possible.",
  "Step": "Try resolving another domain. Check the DNS servers in the private network report if multiple lookups fail."
 },
 {
  "Field": "Internet",
  "When": "Neither",
  "Level": "Attention",
  "Title": "Both connectivity checks failed",
  "Why": "A connection issue, VPN or filtering may affect the tests. Two failed checks alone cannot establish an outage.",
  "Step": "Check Wi-Fi or Ethernet, then try a website and review the gateway response under Network."
 },
 {
  "Field": "Internet",
  "When": "Both",
  "Level": "OK",
  "Title": "Both connectivity checks passed",
  "Why": "Windows resolved the test name and opened the test TCP connection.",
  "Step": "If only one site fails, check that site separately."
 },
 {
  "Field": "Audiosrv",
  "When": "missing",
  "Level": "Limited",
  "Title": "Windows Audio unavailable",
  "Why": "The service status could not be read.",
  "Step": "Check the service in Windows Services if you need it."
 },
 {
  "Field": "Audiosrv",
  "When": "Running",
  "Level": "OK",
  "Title": "Windows Audio is running",
  "Why": "The service responded normally.",
  "Step": "No service action is indicated by this result."
 },
 {
  "Field": "Audiosrv",
  "When": "known",
  "Level": "Review",
  "Title": "Windows Audio is not running",
  "Why": "Sound may be unavailable while the service is stopped or changing state.",
  "Step": "Recheck in Windows Services. If the service is intentionally disabled, leave it alone."
 },
 {
  "Field": "AudioEndpointBuilder",
  "When": "missing",
  "Level": "Limited",
  "Title": "Audio Endpoint Builder unavailable",
  "Why": "The service status could not be read.",
  "Step": "Check the service in Windows Services if you need it."
 },
 {
  "Field": "AudioEndpointBuilder",
  "When": "Running",
  "Level": "OK",
  "Title": "Audio Endpoint Builder is running",
  "Why": "The service responded normally.",
  "Step": "No service action is indicated by this result."
 },
 {
  "Field": "AudioEndpointBuilder",
  "When": "known",
  "Level": "Review",
  "Title": "Audio Endpoint Builder is not running",
  "Why": "Sound may be unavailable while the service is stopped or changing state.",
  "Step": "Recheck in Windows Services. If the service is intentionally disabled, leave it alone."
 },
 {
  "Field": "Spooler",
  "When": "missing",
  "Level": "Limited",
  "Title": "Print Spooler unavailable",
  "Why": "The service status could not be read.",
  "Step": "Check the service in Windows Services if you need it."
 },
 {
  "Field": "Spooler",
  "When": "Running",
  "Level": "OK",
  "Title": "Print Spooler is running",
  "Why": "The service responded normally.",
  "Step": "No service action is indicated by this result."
 },
 {
  "Field": "Spooler",
  "When": "known",
  "Level": "Review",
  "Title": "Print Spooler is not running",
  "Why": "Printing may be unavailable. The service may have been disabled intentionally.",
  "Step": "Recheck in Windows Services. If the service is intentionally disabled, leave it alone."
 },
 {
  "Field": "AudioCode",
  "When": "missing",
  "Level": "Limited",
  "Title": "Audio controller check unavailable",
  "Why": "Windows did not provide controller configuration codes.",
  "Step": "Check the audio controllers in Device Manager."
 },
 {
  "Field": "AudioCode",
  "When": "gt:0",
  "Level": "Review",
  "Title": "Audio controller reported a device code",
  "Why": "A nonzero code can indicate a disabled device or configuration problem.",
  "Step": "Check the affected controller and its exact code under Audio, then inspect Device Manager before changing drivers."
 },
 {
  "Field": "AudioCode",
  "When": "known",
  "Level": "OK",
  "Title": "Audio controller codes",
  "Why": "No nonzero configuration codes were returned.",
  "Step": "Use Compare earphones to investigate intermittent jack detection."
 },
 {
  "Field": "Playback",
  "When": "missing",
  "Level": "Limited",
  "Title": "Playback state unavailable",
  "Why": "Core Audio did not return a usable playback snapshot.",
  "Step": "Check the Playback tab in mmsys.cpl."
 },
 {
  "Field": "Playback",
  "When": "None",
  "Level": "Review",
  "Title": "No default output detected",
  "Why": "Windows did not report a default playback device.",
  "Step": "Check the selected output in Windows Sound settings and repeat the test."
 },
 {
  "Field": "Playback",
  "When": "Uncertain",
  "Level": "Limited",
  "Title": "Default output unknown",
  "Why": "The active outputs were listed but the default could not be verified.",
  "Step": "Open Windows Sound settings and check the selected output."
 },
 {
  "Field": "Playback",
  "When": "Default",
  "Level": "OK",
  "Title": "Playback output detected",
  "Why": "Windows reported a default output. This cannot rule out buzzing.",
  "Step": "If sound comes from the wrong device, check the output selected by the app."
 },
 {
  "Field": "Compare",
  "When": "Connected",
  "Level": "OK",
  "Title": "A newly connected output became the default",
  "Why": "Windows changed a previously unplugged output to the default device.",
  "Step": "Test playback at a comfortable volume. The scan cannot measure distortion."
 },
 {
  "Field": "Compare",
  "When": "Ready",
  "Level": "Review",
  "Title": "Output detected but not selected",
  "Why": "An unplugged output became ready without becoming the default.",
  "Step": "Select the intended headphones in Sound settings if you want audio routed there."
 },
 {
  "Field": "Compare",
  "When": "Unchanged",
  "Level": "Review",
  "Title": "No playback change captured",
  "Why": "The second reading matched the first. Timing or a shared output may explain this.",
  "Step": "Start unplugged, connect when prompted and wait five seconds. Compare the result with mmsys.cpl before considering a restart."
 },
 {
  "Field": "Compare",
  "When": "Other",
  "Level": "Limited",
  "Title": "Playback state changed",
  "Why": "The change did not follow the expected unplugged-to-default sequence.",
  "Step": "Check the before and after rows in Audio and the Playback tab in mmsys.cpl."
 },
 {
  "Field": "Compare",
  "When": "missing",
  "Level": "Limited",
  "Title": "Comparison incomplete",
  "Why": "Both playback snapshots are needed.",
  "Step": "Retry Compare earphones from the Audio page."
 },
 {
  "Field": "Queues",
  "When": "missing",
  "Level": "Limited",
  "Title": "Printer inventory unavailable",
  "Why": "Windows could not list the print queues.",
  "Step": "Check the Print Spooler status and Windows printer settings."
 },
 {
  "Field": "Queues",
  "When": "Offline",
  "Level": "Review",
  "Title": "A queue is set to work offline",
  "Why": "A queue can remain paused for offline use while the spooler is running.",
  "Step": "Check the queue marked offline under Printers. Confirm the intended printer is reachable."
 },
 {
  "Field": "Queues",
  "When": "Unknown",
  "Level": "Limited",
  "Title": "Printer status unknown",
  "Why": "Some queues do not report an operating state. This alone does not indicate a fault.",
  "Step": "If printing fails, check the target queue in Windows and try a test page."
 },
 {
  "Field": "Queues",
  "When": "Error",
  "Level": "Review",
  "Title": "A printer queue reported an error",
  "Why": "A queue reported an error or degraded state.",
  "Step": "Check the affected printer, paper supply and connection. Review any pending jobs before restarting services."
 },
 {
  "Field": "Queues",
  "When": "Empty",
  "Level": "Skipped",
  "Title": "No queues installed",
  "Why": "Windows listed no local print queues.",
  "Step": "If you need a printer, add it in Windows printer settings."
 },
 {
  "Field": "Queues",
  "When": "Other",
  "Level": "OK",
  "Title": "Printer queues listed",
  "Why": "No offline flag or known error state was reported.",
  "Step": "Check physical availability separately if printing fails."
 },
 {
  "Field": "Jobs",
  "When": "gt:0",
  "Level": "Info",
  "Title": "Print jobs are pending",
  "Why": "Queued work can be normal during printing.",
  "Step": "Wait for printing to finish. Check the queue if the same job remains there."
 },
 {
  "Field": "Jobs",
  "When": "missing",
  "Level": "Limited",
  "Title": "Print job count unavailable",
  "Why": "Windows did not return the queue count.",
  "Step": "Check pending jobs in Windows before troubleshooting printing."
 },
{
 "Field": "DeviceIssues",
 "When": "known",
 "Level": "Review",
 "Title": "Device Manager flagged devices",
 "Why": "Device status codes can indicate a missing driver or a disabled device.",
 "Step": "Check each code in Device Manager. Code 28 means the driver is not installed."
},
{
 "Field": "DriverCoverage",
 "When": "known",
 "Level": "Limited",
 "Title": "Driver inventory is incomplete",
 "Why": "Windows did not return all requested device data.",
 "Step": "Review Device Manager for devices that were not listed."
},
{
 "Field": "AppCoverage",
 "When": "known",
 "Level": "Limited",
 "Title": "Software inventory is incomplete",
 "Why": "Some desktop registration records could not be read.",
 "Step": "Compare with Installed apps in Windows Settings."
},
{
 "Field": "DriverOffers",
 "When": "known",
 "Level": "Review",
 "Title": "Driver updates offered",
 "Why": "The configured update service returned driver offers. Driver age alone does not indicate a problem.",
 "Step": "Confirm the model and check IT approval before installing drivers."
},
{
 "Field": "WindowsOffers",
 "When": "known",
 "Level": "Review",
 "Title": "Windows Update offers to review",
 "Why": "These are non-driver offers including possible optional updates.",
 "Step": "Check Windows Update or your company portal for the approved schedule."
},
{
 "Field": "AppOffers",
 "When": "known",
 "Level": "Review",
 "Title": "Application updates offered",
 "Why": "WinGet identified upgrade candidates for matched packages.",
 "Step": "Review each offer against your company update policy."
},
{
 "Field": "OfficeOffer",
 "When": "known",
 "Level": "Review",
 "Title": "Newer Office build published",
 "Why": "The published channel build may be ahead of your managed rollout.",
 "Step": "In PowerPoint, check File > Account and confirm the approved version with IT."
},
{
 "Field": "WindowsCoverage",
 "When": "known",
 "Level": "Limited",
 "Title": "Windows Update search incomplete",
 "Why": "Access, policy or a timeout can limit the list.",
 "Step": "Check Windows Update for additional offers."
},
{
 "Field": "PackageCoverage",
 "When": "known",
 "Level": "Limited",
 "Title": "Software update search incomplete",
 "Why": "The app source or Office channel could not be fully verified.",
 "Step": "Check your company portal and Office account page."
}
]
'@
$signals = [ordered]@{}
function Add-Signal {
    param([string]$Name,[string]$Page,$Value,[string]$Evidence)
    $signals[$Name] = @{Page=$Page; Value=$Value; Evidence=$Evidence}
}
function Get-Advice {
    $rank = @{Attention=0; Review=1; Limited=2; Skipped=3; Info=4; OK=5}
    $index = 0
    foreach ($pair in $signals.GetEnumerator()) {
        $index++
        $signal = $pair.Value
        $v = $signal.Value
        foreach ($rule in $rules) {
            if ($rule.Field -ne $pair.Key) { continue }
            $when = [string]$rule.When
            $hit = $false
            if ($null -eq $v) { $hit = $when -eq 'missing' }
            elseif ($when -eq 'known') { $hit = $true }
            elseif ($when -match '^(ge|gt|lt):([0-9]+)$') {
                $limit = [int]$Matches[2]
                switch ($Matches[1]) {
                    'lt' { $hit = [double]$v -lt $limit }
                    'ge' { $hit = [double]$v -ge $limit }
                    'gt' { $hit = [double]$v -gt $limit }
                }
            } else { $hit = ($when -eq [string]$v) }
            if (!$hit) { continue }
            [pscustomobject]@{Rank=$rank[$rule.Level]; Order=$index; Level=$rule.Level
                 Page=$signal.Page; Title=$rule.Title; Evidence=$signal.Evidence
                 Why=$rule.Why; Step=$rule.Step; Field=$pair.Key}
            break
        }
    }
}
# All update providers run inside the full-scan worker. Return small data
# records, never registry paths, device IDs, COM objects or command output.
function Format-InventoryDate($Date) {
    if ($Date -is [datetime] -and $Date.Year -gt 1900) {
        return $Date.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    }
    if ([string]$Date -match '^\d{8}$') {
        try { return [datetime]::ParseExact([string]$Date,'yyyyMMdd',[Globalization.CultureInfo]::InvariantCulture).ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture) } catch {}
    }
    return 'unknown'
}
function Get-InventoryText($Value) {
    $s = ([string]$Value -replace '[\x00-\x1f\u202a-\u202e\u2066-\u2069]',' ').Trim()
    if (!$s) { return 'unknown' }
    if ($s.Length -gt 160) { return $s.Substring(0,157) + '...' }
    return $s
}
function New-InventoryRow($Name,$Info) {
    [pscustomobject]@{Name=[string]$Name; Info=[string]$Info}
}
function Get-DriverInventory {
    $signed = $devices = @()
    $limited = $false
    try {
        $signed = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -Property DeviceName,DeviceClass,DriverProviderName,DriverVersion,DriverDate,InstallDate -OperationTimeoutSec 12)
    } catch { $limited = $true }
    try {
        $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'Present=True' -Property Name,ConfigManagerErrorCode -OperationTimeoutSec 12)
    } catch { $limited = $true }
    $issues = @(foreach ($d in $devices) {
        if ($null -eq $d.ConfigManagerErrorCode) { $limited = $true; continue }
        $code = [int]$d.ConfigManagerErrorCode
        if ($code -eq 0) { continue }
        $why = switch ($code) {
            28 { 'Driver not installed' }
            22 { 'Device disabled' }
            default { 'Device status needs review' }
        }
        New-InventoryRow (Get-InventoryText $d.Name) "$why (Device Manager code $code)"
    })
    $rows = @(foreach ($d in $signed) {
        $name = Get-InventoryText $d.DeviceName
        $class = Get-InventoryText $d.DeviceClass
        $provider = Get-InventoryText $d.DriverProviderName
        $version = Get-InventoryText $d.DriverVersion
        $date = Format-InventoryDate $d.DriverDate
        $installed = Format-InventoryDate $d.InstallDate
        New-InventoryRow "$class / $name" "$provider $version  |  Driver date $date  |  Installed $installed"
    })
    [pscustomobject]@{Rows=@($rows | Sort-Object Name); Issues=$issues
        Limited=($limited -or !$rows.Count -or !$devices.Count)}
}
function Get-OfficePrograms {
    # Inspect only standard local Click-to-Run folders. Never launch Office
    # or follow an installation URL supplied by the registry.
    $roots = @($env:ProgramW6432,$env:ProgramFiles,${env:ProgramFiles(x86)} | Where-Object { $_ -match '^[A-Za-z]:\\' } | Select-Object -Unique)
    $programs = [ordered]@{POWERPNT='PowerPoint';WINWORD='Word';EXCEL='Excel';OUTLOOK='Outlook (classic)';ONENOTE='OneNote';MSACCESS='Access'}
    foreach ($program in $programs.Keys) {
        foreach ($base in $roots) {
            try {
                $file = [IO.Path]::Combine($base,'Microsoft Office\root\Office16',"$program.exe")
                if (![IO.File]::Exists($file)) { continue }
                $version = Get-InventoryText ([Diagnostics.FileVersionInfo]::GetVersionInfo($file).FileVersion)
                New-InventoryRow ('Microsoft ' + $programs[$program]) "File version $version  |  Office suite updates"
                break
            } catch { continue }
        }
    }
}
function Get-SoftwareInventory {
    $known = @{}
    $limited = $false
    $office = $null
    $views = @('Registry32')
    if ([Environment]::Is64BitOperatingSystem) { $views = @('Registry64','Registry32') }
    foreach ($scope in 'LocalMachine','CurrentUser') {
        foreach ($view in $views) {
            $root = $uninstall = $cfg = $null
            try {
                $root = [Microsoft.Win32.RegistryKey]::OpenBaseKey($scope,$view)
                if ($scope -eq 'LocalMachine' -and !$office) {
                    $cfg = $root.OpenSubKey('SOFTWARE\Microsoft\Office\ClickToRun\Configuration')
                    if ($cfg) {
                        $url = $cfg.GetValue('UpdateChannel')
                        if (!$url) { $url = $cfg.GetValue('CDNBaseUrl') }
                        $office = @{Build=[string]$cfg.GetValue('VersionToReport'); Channel=(Get-ChannelKey $url)}
                    }
                }
                $uninstall = $root.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
                if (!$uninstall) { continue }
                foreach ($id in $uninstall.GetSubKeyNames()) {
                    $key = $null
                    try {
                        $key = $uninstall.OpenSubKey($id)
                        if (!$key -or $key.GetValue('SystemComponent') -eq 1 -or $key.GetValue('ParentKeyName')) { continue }
                        $name = [string]$key.GetValue('DisplayName')
                        if (!$name.Trim()) { continue }
                        $name = Get-InventoryText $name
                        $version = Get-InventoryText $key.GetValue('DisplayVersion')
                        $date = Format-InventoryDate $key.GetValue('InstallDate')
                        $publisher = Get-InventoryText $key.GetValue('Publisher')
                        $fingerprint = "$name|$version|$publisher"
                        if (!$known.ContainsKey($fingerprint)) {
                            $known[$fingerprint] = New-InventoryRow $name "Version $version  |  $publisher  |  Install record $date"
                        }
                    } catch { $limited = $true } finally { if ($key) { $key.Dispose() } }
                }
            } catch { $limited = $true } finally {
                foreach ($key in $cfg,$uninstall,$root) { if ($key) { $key.Dispose() } }
            }
        }
    }
    $officeApps = @(Get-OfficePrograms)
    [pscustomobject]@{Rows=@($known.Values | Sort-Object Name,Info); OfficePrograms=$officeApps; Office=$office; Limited=($limited -or !$known.Count)}
}
function Get-ChannelKey([string]$Url) {
    if ($Url -match '^https?://officecdn\.microsoft\.com/pr/([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})/?$') {
        return $Matches[1]
    }
}
function Compare-OfficeBuild($Office,$Channels) {
    # Match the configured channel only. Never request a URL from the registry.
    if (!$Office.Channel -or $Office.Build -notmatch '^16\.0\.\d+\.\d+$') { throw 'Unknown configuration' }
    $found = @($Channels | Where-Object {
        $_.officeVersions.Count -and (Get-ChannelKey $_.officeVersions[0].cdnBaseUrl) -eq $Office.Channel
    })
    if ($found.Count -ne 1 -or $found[0].latestVersion -notmatch '^16\.0\.\d+\.\d+$') { throw 'Unsupported channel' }
    $latest = [version]$found[0].latestVersion
    $installed = [version]$Office.Build
    $status = if ($latest -gt $installed) { 'Newer channel build' } elseif ($latest -eq $installed) { 'Matches channel' } else { 'Installed build ahead of feed' }
    [pscustomobject]@{Newer=($latest -gt $installed); Text="$status  |  Installed $installed  |  Published $latest"}
}
function Get-OfficeOffer($Office) {
    $feed = Invoke-RestMethod -Uri 'https://clients.config.office.net/releases/v1.0/OfficeReleases' -UseBasicParsing -TimeoutSec 12 -MaximumRedirection 0 -ErrorAction Stop
    Compare-OfficeBuild $Office $feed
}

# WinGet tabulates localized results. Accept only distinct package IDs and
# version pairs. Do not match display names to local inventory records.
function Convert-WinGetTable([string]$OutputText) {
    $cleanText = $OutputText -replace '\x1b\[[0-9;?]*[A-Za-z]',''
    $lines = @($cleanText -split '[\r\n]+' | Where-Object { $_.Trim() })
    $divider = -1
    for ($n=1; $n -lt $lines.Count; $n++) {
        if ($lines[$n] -match '^\s*-{12,}\s*$') { $divider=$n; break }
    }
    if ($divider -lt 1) { throw 'Missing WinGet columns' }
    $header = $lines[$divider-1]
    # The ID header is a stable landmark in supported locales. Determine the
    # version pair from each row so long titles do not shift version columns.
    if ($header -notmatch '(?i)\s+Id\s+') { throw 'Unrecognized WinGet layout' }
    $rows = [Collections.Generic.List[object]]::new()
    $partial = $false
    for ($n=$divider+1; $n -lt $lines.Count; $n++) {
        $line = $lines[$n].Trim()
        if ($line -match '^(\d{1,6})\s+' -and $n -eq $lines.Count-1 -and [int]$Matches[1] -eq $rows.Count) { continue }
        if ($line -notmatch '^(.+?)\s+([a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)+)\s+(\S+)\s+(\S+)(?:\s+winget)?$') {
            $partial=$true
            continue
        }
        $name = Get-InventoryText $Matches[1]
        $package = $Matches[2]
        $current = $Matches[3]
        $next = $Matches[4]
        if ($current -notmatch '^v?\d[\w.+-]*$' -or $next -notmatch '^v?\d[\w.+-]*$' -or $next -eq $current) { $partial=$true; continue }
        $rows.Add((New-InventoryRow $name "WinGet offer  |  $current -> $next  |  $package"))
    }
    if (!$rows.Count) { throw 'No verifiable WinGet rows' }
    [pscustomobject]@{Rows=$rows.ToArray(); Limited=$partial}
}
function Get-WinGetOffers {
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if (!$local) { throw 'No local app directory' }
    $path = [IO.Path]::Combine($local,'Microsoft','WindowsApps','winget.exe')
    if (![IO.File]::Exists($path)) { throw 'App Installer unavailable' }
    $p = [Diagnostics.Process]::new()
    try {
        $p.StartInfo.FileName = $path
        $p.StartInfo.Arguments = 'list --upgrade-available --source winget --disable-interactivity'
        $p.StartInfo.UseShellExecute = $false
        $p.StartInfo.CreateNoWindow = $true
        $p.StartInfo.RedirectStandardOutput = $true
        $p.StartInfo.RedirectStandardError = $true
        $p.StartInfo.StandardOutputEncoding = [Text.Encoding]::UTF8
        if (!$p.Start()) { throw 'Cannot list packages' }
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (!$p.WaitForExit(200)) {
            if ($sync.Cancel -or $clock.Elapsed.TotalSeconds -gt 30) { throw 'WinGet timeout' }
        }
        if (!$stdout.Wait(1000) -or !$stderr.Wait(1000) -or $p.ExitCode -ne 0 -or $stderr.Result.Trim()) {
            throw 'WinGet inventory unavailable'
        }
        Convert-WinGetTable $stdout.Result
    } finally {
        try { if (!$p.HasExited) { $p.Kill() } } catch {}
        $p.Dispose()
    }
}

function Get-UpdateHistory {
    $recent = @()
    $restart = 'Unknown'
    $last = 'Unavailable'
    try {
        $system = New-Object -ComObject Microsoft.Update.SystemInfo
        $restart = if ($system.RebootRequired) { 'Required by Windows Update' } else { 'Not requested by Windows Update' }
    } catch {}
    try {
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $count = [Math]::Min(100,[int]$searcher.GetTotalHistoryCount())
        $last = 'No successful installation in recent history'
        if ($count -gt 0) {
            $history = $searcher.QueryHistory(0,$count)
            for ($i=0; $i -lt $history.Count; $i++) {
                $item = $history.Item($i)
                if ($item.Operation -ne 1) { continue }
                $date = Format-InventoryDate $item.Date
                if ($item.ResultCode -eq 2 -and $last -like 'No successful*') { $last = $date }
                if ($recent.Count -ge 20) { continue }
                $result = switch ($item.ResultCode) {
                    2 { 'Installed' }
                    3 { 'Installed with errors' }
                    4 { 'Failed attempt' }
                    5 { 'Cancelled' }
                    default { 'Other result' }
                }
                $recent += New-InventoryRow "$date / $result" (Get-InventoryText $item.Title)
            }
        }
    } catch { $last = 'Unavailable' }
    [pscustomobject]@{Last=$last; Restart=$restart; Rows=$recent}
}
function Get-WindowsOffers {
    # Use the default managed source. No registration, approval or installer.
    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $searcher.Online = $true
    $searcher.CanAutomaticallyUpgradeService = $false
    $callback = [ITAssist100.UpdateCompletion]::new()
    $job = $searcher.BeginSearch('IsInstalled=0 and IsHidden=0',$callback,$null)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        while (!$job.IsCompleted) {
            if ($sync.Cancel -or $clock.Elapsed.TotalSeconds -gt 60) { throw 'Search timeout' }
            Start-Sleep -Milliseconds 250
        }
        $result = $searcher.EndSearch($job)
        if ($result.ResultCode -notin 2,3) { throw 'Search failed' }
        $driverOffers = [Collections.Generic.List[object]]::new()
        $otherOffers = [Collections.Generic.List[object]]::new()
        for ($i=0; $i -lt $result.Updates.Count; $i++) {
            $item = $result.Updates.Item($i)
            $title = Get-InventoryText $item.Title
            $offer = New-InventoryRow 'Windows Update offer' $title
            if ([int]$item.Type -eq 2) { $driverOffers.Add($offer) }
            else { $otherOffers.Add($offer) }
        }
        [pscustomobject]@{Drivers=$driverOffers.ToArray(); Other=$otherOffers.ToArray()
            Limited=($result.ResultCode -eq 3 -or $result.Warnings.Count -gt 0)}
    } finally {
        if (!$job.IsCompleted) { [void]$job.RequestAbort() }
        if ($job.IsCompleted) { [void]$job.CleanUp() }
    }
}
function Format-OfferCount($Provider,$Offers) {
    if (!$Provider) { return 'Unavailable - check access or policy' }
    if ($Provider.Limited) { return "Partial scan - $($Offers.Count) offers identified" }
    if (!$Offers.Count) { return 'No offers found by this source' }
    return "$($Offers.Count) available - review before updating"
}
function Format-InventoryCount($Inventory) {
    if (!$Inventory) { return 'Unavailable' }
    if ($Inventory.Limited) { return "Partial scan - $($Inventory.Rows.Count) records" }
    if ($Inventory.Rows.Count -eq 1) { return '1 record' }
    return "$($Inventory.Rows.Count) records"
}
function Write-InventoryPage($Page,$Title,$Summary,$Entries) {
    # Only fixed summary fields are eligible for filtered export. Device and
    # package names, versions and update titles stay in the private section.
    $sync.Category = $Page
    $summaryHtml = foreach ($pair in $Summary.GetEnumerator()) {
        Show-Item $pair.Key $pair.Value
    }
    $sync.Inventory[$Page] = @($Entries)
    $rowsHtml = foreach ($entry in $Entries) {
        $key = [Net.WebUtility]::HtmlEncode($entry.Name)
        $value = [Net.WebUtility]::HtmlEncode($entry.Info)
        "<tr><th>$key</th><td>$value</td></tr>"
    }
    "<h2>$Title</h2><table>$($summaryHtml -join '')</table>"
    if ($Entries.Count) {
        "<details><summary>View $($Entries.Count) records &middot; private</summary><table>$($rowsHtml -join '')</table></details>"
    }
}
function Invoke-Inventory {
    $sync.Status = 'Reading driver versions and Device Manager status...'
    $drivers = $apps = $history = $wu = $packages = $comparison = $null
    try { $drivers = Get-DriverInventory } catch {}
    $sync.Status = 'Reading registered desktop apps and Office...'
    try { $apps = Get-SoftwareInventory } catch {}
    try { $history = Get-UpdateHistory } catch {}
    $driverResult = $windowsResult = $winGetResult = 'Skipped - enable in Settings'
    $officeResult = 'Click-to-Run not detected'
    if (!$apps -or (!$apps.Office -and ($apps.Limited -or $apps.OfficePrograms.Count))) { $officeResult = 'Unavailable' }
    if ($apps.Office) {
        $build = Get-InventoryText $apps.Office.Build
        $officeResult = "Installed $build  |  Channel check off"
    }
    if ($sync.CheckWindows -and !$sync.Cancel) {
        $sync.Status = 'Checking Windows Update for driver and system offers...'
        try { $wu = Get-WindowsOffers } catch {}
        $driverResult = Format-OfferCount $wu $wu.Drivers
        $windowsResult = Format-OfferCount $wu $wu.Other
    }
    if ($sync.CheckApps -and !$sync.Cancel) {
        if ($apps.Office) {
            $sync.Status = 'Comparing the Microsoft Office channel build...'
            try {
                $comparison = Get-OfficeOffer $apps.Office
                $officeResult = $comparison.Text
            } catch { $officeResult = "Installed $build  |  Channel comparison unavailable" }
        }
        $sync.Status = 'Checking WinGet for application updates...'
        try { $packages = Get-WinGetOffers } catch {}
        $winGetResult = Format-OfferCount $packages $packages.Rows
        if (!$packages) { $winGetResult = 'Unavailable - no verifiable WinGet list' }
    }
    if ($sync.Cancel) { return }
    if (!$history) { $history = @{Last='Unavailable';Restart='Unavailable';Rows=@()} }
    $deviceResult = 'Unavailable'
    if ($drivers) {
        $deviceResult = "$($drivers.Issues.Count) flagged"
        if ($drivers.Limited) { $deviceResult += ' (partial scan)' }
        if ($drivers.Issues.Count) { Add-Signal DeviceIssues Drivers $drivers.Issues.Count $deviceResult }
    }
    if (!$drivers -or $drivers.Limited) { Add-Signal DriverCoverage Drivers 'Partial' 'Incomplete driver or device readings' }
    if (!$apps -or $apps.Limited) { Add-Signal AppCoverage Software 'Partial' 'Incomplete desktop inventory' }
    if ($wu.Drivers.Count) { Add-Signal DriverOffers Drivers $wu.Drivers.Count $driverResult }
    if ($wu.Other.Count) { Add-Signal WindowsOffers Updates $wu.Other.Count $windowsResult }
    if ($packages.Rows.Count) { Add-Signal AppOffers Software $packages.Rows.Count $winGetResult }
    if ($comparison.Newer) { Add-Signal OfficeOffer Software 'Newer' 'Newer build on the configured channel' }
    if ($sync.CheckWindows -and (!$wu -or $wu.Limited)) { Add-Signal WindowsCoverage Updates 'Partial' 'Windows Update search incomplete' }
    if ($sync.CheckApps -and (!$packages -or $packages.Limited -or ($apps.Office -and !$comparison))) {
        Add-Signal PackageCoverage Software 'Partial' 'WinGet or Office check incomplete'
    }
    $driverSummary = [ordered]@{
        'Driver records'=(Format-InventoryCount $drivers)
        'Device status'=$deviceResult
        'Driver updates'=$driverResult
    }
    $appSummary = [ordered]@{
        'Desktop apps'=(Format-InventoryCount $apps)
        'App updates'=$winGetResult
        'Office suite'=$officeResult
    }
    $systemSummary = [ordered]@{
        'System updates'=$windowsResult
        'Last successful install'=$history.Last
        'Restart status'=$history.Restart
    }
    $driverRows = @(@($wu.Drivers) + @($drivers.Issues) + @($drivers.Rows) | Where-Object { $_ })
    $appRows = @(@($packages.Rows) + @($apps.OfficePrograms) + @($apps.Rows) | Where-Object { $_ })
    $systemRows = @(@($wu.Other) + @($history.Rows) | Where-Object { $_ })
    Write-InventoryPage Drivers 'Drivers' $driverSummary $driverRows
    Write-InventoryPage Software 'Software' $appSummary $appRows
    Write-InventoryPage Updates 'Windows Update' $systemSummary $systemRows
}

if ($sync.Mode -eq 'SelfTest') {
    $cases = ConvertFrom-Json -InputObject @'
[{"Field": "Capacity", "Value": null, "Expected": "Limited"}, {"Field": "Capacity", "Value": 49.88876390451193, "Expected": "Review"}, {"Field": "Capacity", "Value": 79.9, "Expected": "Review"}, {"Field": "Capacity", "Value": 80, "Expected": "OK"}, {"Field": "Capacity", "Value": 101, "Expected": "OK"}, {"Field": "Capacity", "Value": 129, "Expected": "Limited"}, {"Field": "Disk", "Value": null, "Expected": "Limited"}, {"Field": "Disk", "Value": 0, "Expected": "Attention"}, {"Field": "Disk", "Value": 4.999, "Expected": "Attention"}, {"Field": "Disk", "Value": 5, "Expected": "Review"}, {"Field": "Disk", "Value": 9.9, "Expected": "Review"}, {"Field": "Disk", "Value": 10, "Expected": "OK"}, {"Field": "Disk", "Value": 20, "Expected": "OK"}, {"Field": "Memory", "Value": null, "Expected": "Limited"}, {"Field": "Memory", "Value": 0, "Expected": "OK"}, {"Field": "Memory", "Value": 64, "Expected": "OK"}, {"Field": "Memory", "Value": 84.99, "Expected": "OK"}, {"Field": "Memory", "Value": 85, "Expected": "Review"}, {"Field": "Cpu", "Value": null, "Expected": "Limited"}, {"Field": "Cpu", "Value": 2, "Expected": "OK"}, {"Field": "Cpu", "Value": 89.9, "Expected": "OK"}, {"Field": "Cpu", "Value": 90, "Expected": "Review"}, {"Field": "Coverage", "Value": 0, "Expected": "OK"}, {"Field": "Coverage", "Value": 4, "Expected": "Limited"}, {"Field": "Internet", "Value": "Both", "Expected": "OK"}, {"Field": "Internet", "Value": "Neither", "Expected": "Attention"}, {"Field": "Internet", "Value": "DnsOnly", "Expected": "Review"}, {"Field": "Internet", "Value": "TcpOnly", "Expected": "Review"}, {"Field": "Internet", "Value": "Off", "Expected": "Skipped"}, {"Field": "AudioCode", "Value": null, "Expected": "Limited"}, {"Field": "AudioCode", "Value": 0, "Expected": "OK"}, {"Field": "AudioCode", "Value": 1, "Expected": "Review"}, {"Field": "Playback", "Value": null, "Expected": "Limited"}, {"Field": "Playback", "Value": "Default", "Expected": "OK"}, {"Field": "Playback", "Value": "None", "Expected": "Review"}, {"Field": "Playback", "Value": "Uncertain", "Expected": "Limited"}, {"Field": "Compare", "Value": null, "Expected": "Limited"}, {"Field": "Compare", "Value": "Connected", "Expected": "OK"}, {"Field": "Compare", "Value": "Unchanged", "Expected": "Review"}, {"Field": "Compare", "Value": "Ready", "Expected": "Review"}, {"Field": "Compare", "Value": "Other", "Expected": "Limited"}, {"Field": "Queues", "Value": null, "Expected": "Limited"}, {"Field": "Queues", "Value": "Offline", "Expected": "Review"}, {"Field": "Queues", "Value": "Error", "Expected": "Review"}, {"Field": "Queues", "Value": "Unknown", "Expected": "Limited"}, {"Field": "Queues", "Value": "Empty", "Expected": "Skipped"}, {"Field": "Queues", "Value": "Other", "Expected": "OK"}, {"Field": "Jobs", "Value": null, "Expected": "Limited"}, {"Field": "Jobs", "Value": 0, "Expected": "Omit"}, {"Field": "Jobs", "Value": 3, "Expected": "Info"}, {"Field": "Spooler", "Value": null, "Expected": "Limited"}, {"Field": "Spooler", "Value": "Stopped", "Expected": "Review"}, {"Field": "Spooler", "Value": "Running", "Expected": "OK"}, {"Field": "AudioEndpointBuilder", "Value": null, "Expected": "Limited"}, {"Field": "AudioEndpointBuilder", "Value": "Stopped", "Expected": "Review"}, {"Field": "AudioEndpointBuilder", "Value": "Running", "Expected": "OK"}, {"Field": "Audiosrv", "Value": null, "Expected": "Limited"}, {"Field": "Audiosrv", "Value": "Stopped", "Expected": "Review"}, {"Field": "Audiosrv", "Value": "Running", "Expected": "OK"}]
'@
    foreach ($case in $cases) {
        $signals.Clear()
        Add-Signal $case.Field System $case.Value 'Example'
        $items = @(Get-Advice)
        $actual = if ($items.Count) { $items[0].Level } else { 'Omit' }
        if ($items.Count -gt 1 -or $actual -ne $case.Expected) {
            throw "Unexpected result for $($case.Field) / $($case.Value) - $actual"
        }
    }
    Write-Output "Passed $($cases.Count) local rule tests."
    return
}
$now = Get-Date
$folder = Join-Path $sync.Root ('Report-' + $now.ToString('yyyyMMdd-HHmmss-fff'))
if ([IO.Directory]::Exists($folder)) { throw 'A report already exists at this time. Retry the scan.' }
[void][IO.Directory]::CreateDirectory($folder)
if ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) { throw 'Cannot save a report through a link.' }
$report = Join-Path $folder 'Overview.html'
$details = Join-Path $folder 'Battery.html'

function Add-DeviceSignals {
    $audioCount = 0
    $errorsSeen = 0
    foreach ($c in $cards) {
        if ($null -ne $c.ConfigManagerErrorCode) {
            $audioCount++
            if ($c.ConfigManagerErrorCode -ne 0) { $errorsSeen++ }
        }
    }
    if ($audioCount) { Add-Signal AudioCode Audio $errorsSeen "$errorsSeen of $audioCount reported controllers flagged" }
    else { Add-Signal AudioCode Audio $null 'No device codes available' }
    $q = $null
    $desc = 'Queue data unavailable'
    if ($inventoryRead) {
        $q = 'Other'
        $desc = "$($printers.Count) installed queues, including virtual printers"
        if (!$printers.Count) { $q = 'Empty' }
        elseif (@($printers | Where-Object { $_.WorkOffline }).Count) { $q = 'Offline' }
        elseif (@($printers | Where-Object { $_.Status -in @('Error','Degraded','Pred Fail','NonRecover','Critical') }).Count) { $q = 'Error' }
        elseif (@($printers | Where-Object { !$_.Status -or $_.Status -eq 'Unknown' }).Count) { $q = 'Unknown' }
    }
    Add-Signal Queues Printers $q $desc
    if ($jobRead) { Add-Signal Jobs Printers $jobs.Count "$($jobs.Count) visible jobs" }
    else { Add-Signal Jobs Printers $null 'No reading' }
}
function Add-SystemSignals {
    if ($null -ne $retained -and $retained -gt 0) {
        Add-Signal Capacity System $retained ('{0:N1}% retained   /   {1:N0} of {2:N0} mWh' -f $retained,$fullValue,$designValue)
    } else { Add-Signal Capacity System $null 'Missing or unmatched capacity values' }
    if ($null -ne $free) {
        Add-Signal Disk Storage $free ('{0:N1}% free   /   {1:N1} GiB available' -f $free,($drive.FreeSpace/1073741824))
    } else { Add-Signal Disk Storage $null 'No free space reading' }
    if ($null -ne $used) { Add-Signal Memory System $used ('{0:N1}% of usable RAM in use' -f $used) }
    else { Add-Signal Memory System $null 'No memory reading' }
    if ($null -ne $cpuLoad) { Add-Signal Cpu System $cpuLoad ('{0:N0}% CPU load during this scan' -f $cpuLoad) }
    else { Add-Signal Cpu System $null 'No CPU reading' }
    if ($LocalOnly) { Add-Signal Internet Network 'Off' 'Local settings only' }
    elseif ($tcpOK -and $dnsOK) { Add-Signal Internet Network 'Both' 'DNS resolved (possibly cached) and TCP connected' }
    elseif ($tcpOK) { Add-Signal Internet Network 'TcpOnly' 'TCP succeeded, DNS lookup did not' }
    elseif ($dnsOK) { Add-Signal Internet Network 'DnsOnly' 'DNS resolved, TCP did not connect' }
    else { Add-Signal Internet Network 'Neither' 'No DNS or TCP result' }
    if ($incomplete.Count) { Add-Signal Coverage Storage $incomplete.Count ('Partial or skipped folders - ' + ($incomplete -join ', ')) }
    else { Add-Signal Coverage Storage 0 'All selected folders scanned' }
}
function Save-Advice {
    $sync.Status = 'Reviewing scan results locally...'
    $adviceItems = @(Get-Advice | Sort-Object -Property @('Rank','Order'))
    $sync.Insights = $adviceItems
    $palette = @{Attention='#ffa5a5'; Review='#ffcf82'; Limited='#abc9ff'; Skipped='#bbcadd'; Info='#adcfea'; OK='#75e4c1'}
    $tiles = foreach ($finding in $adviceItems) {
        $color = $palette[$finding.Level]
        $heading = [Net.WebUtility]::HtmlEncode($finding.Title)
        $evidence = [Net.WebUtility]::HtmlEncode($finding.Evidence)
        $why = [Net.WebUtility]::HtmlEncode($finding.Why)
        $next = [Net.WebUtility]::HtmlEncode($finding.Step)
        "<article style='border-left:3px solid $color;background:#192d42;margin:10px 0;padding:13px'><strong style='color:$color'>$($finding.Level) &middot; $heading</strong><br>$evidence<br>$why<br><b>Next step</b>$next</article>"
    }
    return "<h2>Smart diagnostics</h2><p>Local rules applied to this scan. Review flags are suggestions. Missing readings are marked separately. No repairs were run by this scan.</p>$($tiles -join '')"
}

function Read-DeviceInfo {
    param([string]$ClassName, [string]$Namespace = 'root/cimv2')
    try {
        Get-CimInstance -Namespace $Namespace -ClassName $ClassName -OperationTimeoutSec 10
    } catch {
        Write-Warning "Cannot read $ClassName. Continuing with other checks."
    }
}
function Show-Item {
    param([string]$Label, [string]$Value)
    if (!$Value) { $Value = 'Unavailable' }
    if ($Label -notin @('IPv4','IPv4 gateway','DNS servers','Active adapter')) {
        Publish-Reading $Label $Value
    }
    '<tr><th>' + [Net.WebUtility]::HtmlEncode($Label) + '</th><td>' + [Net.WebUtility]::HtmlEncode($Value) + '</td></tr>'
}
function Show-ServiceState {
    param([string]$ServiceName, [string]$Label)
    try {
        $svc = Get-Service -Name $ServiceName -ErrorAction Stop
        Add-Signal $ServiceName $sync.Category ($svc.Status.ToString()) "$Label / $($svc.Status)"
        Show-Item $Label ($svc.Status.ToString())
    } catch {
        Add-Signal $ServiceName $sync.Category $null "$Label / unavailable"
        Show-Item $Label 'Service unavailable'
    }
}
# Read Windows Core Audio playback state separately from Plug and Play status.
function Get-PlaybackTable {
    try {
        if (-not ('ITAssist060.Playback' -as [type])) {
            Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace ITAssist060 {
    // Only the first methods needed from each COM interface, in native order.
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDevices {
        void EnumAudioEndpoints(int flow, uint mask, out IItems items);
        void GetDefaultAudioEndpoint(int flow, int role, out IEndpoint device);
    }
    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IItems {
        void GetCount(out uint count);
        void Item(uint index, out IEndpoint device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IEndpoint {
        void Activate(ref Guid iid, uint context, IntPtr parameters, out IntPtr result);
        void OpenPropertyStore(uint access, out IStore store);
        void GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        void GetState(out uint state);
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Key { public Guid Format; public uint Index; }
    [StructLayout(LayoutKind.Explicit, Size=24)]
    struct Value {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(8)] public IntPtr Text;
    }
    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IStore {
        void GetCount(out uint count);
        void GetAt(uint index, out Key key);
        void GetValue(ref Key key, out Value value);
    }
    public sealed class Output {
        public string Id, Name, Status;
    }
    public static class Playback {
        [DllImport("ole32.dll")]
        static extern int PropVariantClear(ref Value value);
        static void Free(object obj) { if (obj != null) Marshal.ReleaseComObject(obj); }
        static string NameOf(IEndpoint device) {
            IStore store = null;
            Value value = new Value();
            try {
                device.OpenPropertyStore(0, out store);
                Key k = new Key { Format = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), Index = 14 };
                store.GetValue(ref k, out value);
                if (value.Type == 31) return Marshal.PtrToStringUni(value.Text);
            } catch (COMException) { }
            finally { PropVariantClear(ref value); Free(store); }
            return null;
        }
        public static string Describe(uint state, bool selected) {
            switch (state) {
                case 1: return selected ? "Default Device" : "Ready";
                case 2: return "Disabled";
                case 4: return "Not present";
                case 8: return "Not plugged in";
                default: return "Unknown";
            }
        }
        public static Output[] Read() {
            IDevices devices = null;
            IItems items = null;
            IEndpoint primary = null;
            var result = new List<Output>();
            string selected = null;
            try {
                devices = (IDevices)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")));
                try {
                    devices.GetDefaultAudioEndpoint(0, 0, out primary); // playback, console
                    primary.GetId(out selected);
                } catch (COMException) { selected = null; }
                devices.EnumAudioEndpoints(0, 15, out items);
                uint count;
                items.GetCount(out count);
                for (uint i = 0; i < count; ++i) {
                    IEndpoint device = null;
                    try {
                        items.Item(i, out device);
                        string id;
                        uint state;
                        device.GetId(out id);
                        device.GetState(out state);
                        string status = Describe(state, String.Equals(id, selected, StringComparison.OrdinalIgnoreCase));
                        if (state == 1 && selected == null) status = "Ready (default unknown)";
                        result.Add(new Output { Id = id, Name = NameOf(device) ?? ("Output " + (i+1)), Status = status });
                    } finally { Free(device); }
                }
            } finally { Free(primary); Free(items); Free(devices); }
            return result.ToArray();
        }
    }
}
'@
        }
        $before = @([ITAssist060.Playback]::Read())
        if (!$before.Count) { Publish-Reading 'Playback' 'No outputs returned'
            $sync.Note = 'No playback outputs were available.'
            return '<p>Windows returned no playback devices.</p>' }
        $byId = @{}
        $devices = [ordered]@{}
        foreach ($outputDevice in $before) {
            $byId[$outputDevice.Id] = $outputDevice.Status
            $devices[$outputDevice.Id] = $outputDevice.Name
        }
        $afterById = @{}
        $heading = '<th>Current state</th>'
        if ($CompareAudio) {
            $sync.Status = 'Plug in your earphones, wait five seconds, then click Capture second reading.'
            $sync.Waiting = $true
            while (!$sync.Capture) {
                if ($sync.Cancel) { throw 'Comparison cancelled' }
                Start-Sleep -Milliseconds 120
            }
            $sync.Waiting = $false
            $sync.Status = 'Reading the new playback state...'
            foreach ($outputDevice in [ITAssist060.Playback]::Read()) {
                $afterById[$outputDevice.Id] = $outputDevice.Status
                $devices[$outputDevice.Id] = $outputDevice.Name
            }
            $heading = '<th>Before</th><th>After</th>'
        }
        $observed = $byId
        if ($CompareAudio) {
            $observed = $afterById
            if ($afterById.Count) {
                $changes = @($devices.Keys | Where-Object { $byId[$_] -ne $afterById[$_] })
                $defaults = @($changes | Where-Object { $byId[$_] -eq 'Not plugged in' -and $afterById[$_] -eq 'Default Device' })
                $nowReady = @($changes | Where-Object { $byId[$_] -eq 'Not plugged in' -and $afterById[$_] -eq 'Ready' })
                if ($defaults.Count) { Add-Signal Compare Audio 'Connected' 'Not plugged in to Default Device' }
                elseif ($nowReady.Count) { Add-Signal Compare Audio 'Ready' 'Not plugged in to Ready' }
                elseif (!$changes.Count) { Add-Signal Compare Audio 'Unchanged' 'All output states stayed the same' }
                else { Add-Signal Compare Audio 'Other' "$($changes.Count) output states changed" }
            }
        }
        if ($observed.Count) {
            if ($observed.Values -contains 'Default Device') { Add-Signal Playback Audio 'Default' 'Default playback device present' }
            elseif ($observed.Values -contains 'Ready (default unknown)') { Add-Signal Playback Audio 'Uncertain' 'Default role unavailable' }
            else { Add-Signal Playback Audio 'None' 'No default device listed' }
        }
        $lines = foreach ($key in $devices.Keys) {
            $name = [Net.WebUtility]::HtmlEncode($devices[$key])
            $first = $byId[$key]
            if (!$first) { $first = 'Not listed' }
            $extra = ''
            if ($CompareAudio) {
                $second = $afterById[$key]
                if (!$second) { $second = 'Not listed' }
                if ($first -ne $second) { $extra = "<td><b>$second</b></td>" }
                else { $extra = "<td>$second</td>" }
            }
            if ($CompareAudio) {
                Publish-Reading $devices[$key] "$first  ->  $second"
            } else { Publish-Reading $devices[$key] $first }
            "<tr><th>$name</th><td>$first</td>$extra</tr>"
        }
        return "<table><tr><th>Output</th>$heading</tr>$($lines -join '')</table>"
    } catch {
        $sync.Waiting = $false
        $sync.Note = 'Playback state unavailable. See details below.'
        Publish-Reading 'Playback check' $_.Exception.Message
        Write-Warning ("Playback state unavailable: " + $_.Exception.Message)
        return '<p>Playback state unavailable. Check the Playback tab in mmsys.cpl. No connection state was inferred from driver status.</p>'
    }
}
$sync.Category = 'Audio'
Add-Signal Playback Audio $null 'Playback state unavailable'
if ($CompareAudio) { Add-Signal Compare Audio $null 'Missing snapshot' }
$playbackHtml = Get-PlaybackTable
if ($sync.Cancel) { return }
$sync.Status = 'Checking Windows audio services and drivers...'
$audioRows = @(
    Show-ServiceState 'Audiosrv' 'Windows Audio'
    Show-ServiceState 'AudioEndpointBuilder' 'Audio Endpoint Builder'
    try {
        $cards = @(Get-CimInstance -ClassName Win32_SoundDevice -OperationTimeoutSec 8)
        if (!$cards.Count) { Show-Item 'Audio controllers' 'None reported' }
        foreach ($card in $cards) {
            $state = "$($card.Name) / $($card.Status)"
            if ($null -ne $card.ConfigManagerErrorCode) { $state += " / device code $($card.ConfigManagerErrorCode)" }
            Show-Item 'Audio controller' $state
        }
    } catch { Show-Item 'Audio controllers' 'Query unavailable' }
    try {
        $drivers = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -Filter "DeviceClass='MEDIA' AND DeviceName LIKE '%Realtek%'" -OperationTimeoutSec 10)
        if (!$drivers.Count) { Show-Item 'Realtek audio driver' 'No matching driver record returned' }
        foreach ($driver in $drivers) {
            Show-Item 'Realtek audio driver' "$($driver.DeviceName) / version $($driver.DriverVersion)"
        }
    } catch { Show-Item 'Realtek audio driver' 'Version unavailable' }
    try {
        $points = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPClass='AudioEndpoint'" -OperationTimeoutSec 8 |
            Where-Object { $_.Present -ne $false } | Sort-Object Name)
        if (!$points.Count) { Show-Item 'Audio endpoints' 'None reported' }
        foreach ($point in $points) { Show-Item 'Plug and Play status' "$($point.Name) / $($point.Status)" }
    } catch { Show-Item 'Audio endpoints' 'Query unavailable' }
)
$sync.Status = 'Checking printer queues...'
$sync.Category = 'Printers'
$inventoryRead = $false
$jobRead = $false
$printerRows = @(
    Show-ServiceState 'Spooler' 'Print Spooler'
    try {
        $printers = @(Get-CimInstance -ClassName Win32_Printer -OperationTimeoutSec 8)
        $inventoryRead = $true
        Show-Item 'Installed queues' "$($printers.Count) including virtual printers"
        $index = 0
        foreach ($printer in $printers) {
            $index++
            $label = "Queue $index"
            if ($printer.Default) { $label += ' (default)' }
            $state = "$($printer.Status)"
            if ($printer.WorkOffline) { $state += ' / work offline enabled' }
            Show-Item $label $state
        }
    } catch { Show-Item 'Printer inventory' 'Unavailable. Check Print Spooler above.' }
    try {
        $jobs = @(Get-CimInstance -ClassName Win32_PrintJob -Property JobId -OperationTimeoutSec 6)
        $jobRead = $true
        Show-Item 'Visible print jobs' "$($jobs.Count)"
    } catch { Show-Item 'Visible print jobs' 'Unavailable' }
)
Add-DeviceSignals
$deviceSection = @"
<h2>Playback outputs</h2>
$playbackHtml
<p>Default Device is the Windows console output. Apps may select another output. Ready means available. Jack detection depends on driver support.</p>
<h2>Audio services and drivers</h2><table>$($audioRows -join '')</table>
<p>Device code 0 means Windows reports no configuration error. Plug and Play status describes the device configuration, even when earphones are unplugged. These readings cannot detect buzzing.</p>
<h2>Printing</h2><table>$($printerRows -join '')</table>
<p>Queue status comes from Windows. Physical printers may still be unreachable. Printer names and document titles are omitted.</p>
"@
if ($DevicesOnly) {
$adviceHtml = Save-Advice
@"
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>ITAssist | $($sync.Mode) scan</title>
<style>
body{margin:7vh auto;max-width:760px;background:#101d2c;color:#eff6ff;font:16px/1.5 Segoe UI,sans-serif;padding:20px}
small,a{color:#66e4cc}small{letter-spacing:2px}table{width:100%;border-collapse:collapse;background:#192d42}
th,td{text-align:left;padding:16px;border-bottom:1px solid #365069}th{width:40%;color:#ace4ff}p{color:#b5c8dd}
section{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:12px;margin:24px 0}
section div{background:#192d42;padding:16px;border-radius:10px}b{display:block;color:#ace4ff}
progress{width:100%;display:block;margin-top:10px;accent-color:#56dac1}
td{overflow-wrap:anywhere}h2{margin-top:32px;font-size:21px}
tr:first-child th:nth-child(n+2){width:auto}th{font-size:15px}summary{cursor:pointer;color:#66e4cc;padding:12px 0}
</style><small>ITASSIST / 1.1.0-preview.1 PORTABLE</small><h1>Device diagnostics</h1>
<p>Local snapshot &middot; $($now.ToString('yyyy-MM-dd HH:mm:ss'))</p>
$adviceHtml
$deviceSection</html>
"@ | Set-Content -LiteralPath $report -Encoding UTF8
$sync.Report = $report

return
}
$sync.Status = 'Reading system and battery information...'
$system = Read-DeviceInfo Win32_ComputerSystem
$os = Read-DeviceInfo Win32_OperatingSystem
$drive = Read-DeviceInfo Win32_LogicalDisk | Where-Object { $_.DeviceID -eq $env:SystemDrive }
$note = 'Windows could not generate the detailed battery report.'
try {
    & "$env:SystemRoot\System32\powercfg.exe" /batteryreport /output $details | Out-Null
    if ((Test-Path -LiteralPath $details -PathType Leaf) -and (Get-Item -LiteralPath $details).Length -gt 0) {
        $note = '<a href="Battery.html">Open Windows battery report</a> &middot; Keep private. Includes device identifiers and usage history.'
    }
} catch { Write-Warning $note }
# Read the two adjacent rows in the English Windows report as one pair.
# A second battery column, missing value or unrelated history must not be combined.
$source = $null
$fullValue = $null
$designValue = $null
if (Test-Path -LiteralPath $details -PathType Leaf) {
    try {
        $html = [IO.File]::ReadAllText($details)
        $plain = [Net.WebUtility]::HtmlDecode(($html -replace '<[^>]+>', ' '))
        $plain = ($plain -replace '\s+', ' ')
        $pattern = 'Installed batteries.{0,1200}?Design capacity ([0-9][0-9, .]*) mWh Full charge capacity ([0-9][0-9, .]*) mWh (?=Cycle count|Recent usage)'
        if ($plain -match $pattern) {
            $designValue = [long]($Matches[1] -replace '[^0-9]', '')
            $fullValue = [long]($Matches[2] -replace '[^0-9]', '')
            if ($designValue -gt 0 -and $fullValue -gt 0) {
                $source = 'Windows battery report'
            }
        }
    } catch { Write-Warning 'Battery report could not be parsed. Trying WMI.' }
}
if (!$source) {
    $designValue = $null
    $fullValue = $null
    $full = @(Read-DeviceInfo BatteryFullChargedCapacity 'root/wmi')
    $design = @(Read-DeviceInfo BatteryStaticData 'root/wmi')
    if ($full.Count -eq 1 -and $full[0].FullChargedCapacity -gt 0) {
        $fullValue = $full[0].FullChargedCapacity
        if ($design.Count -eq 1 -and $design[0].DesignedCapacity -gt 0 -and $full[0].InstanceName -eq $design[0].InstanceName) {
            $designValue = $design[0].DesignedCapacity
            $source = 'Windows WMI'
        }
    }
}
$cpuLoad = $null
$cpuMetric = 'Processor time'
try {
    $measured = [ITAssist100.CpuMeter]::Scan()
    if ($measured -ge 0) { $cpuLoad = $measured }
} catch { Write-Verbose 'Using the legacy scan counter.' }
if ($null -eq $cpuLoad) {
    $cpuMetric = 'WMI fallback'
    $cpuSamples = @(Read-DeviceInfo Win32_Processor | Where-Object { $null -ne $_.LoadPercentage })
    if ($cpuSamples.Count) { $cpuLoad = ($cpuSamples | Measure-Object -Property LoadPercentage -Average).Average }
}
$sync.Category = 'System'
$rows = @(
    Show-Item 'Computer' $system.Model
    Show-Item 'Windows' $os.Caption
    if ($null -ne $cpuLoad) { Show-Item 'CPU at scan' ('{0:N0}% / {1}' -f $cpuLoad,$cpuMetric) }
    else { Show-Item 'CPU at scan' 'Unavailable' }
    if ($os.TotalVisibleMemorySize -gt 0 -and $null -ne $os.FreePhysicalMemory) {
        $used = 100 * (1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize)
        Show-Item 'Memory in use' ('{0:N0}% of {1:N1} GiB usable' -f $used, ($os.TotalVisibleMemorySize / 1048576))
    } else { Show-Item 'Memory' 'Unavailable' }
    if ($drive.Size -gt 0 -and $null -ne $drive.FreeSpace) {
        $free = 100 * $drive.FreeSpace / $drive.Size
        Show-Item "Free space on $env:SystemDrive" ('{0:N1} GiB free of {1:N1} GiB ({2:N0}%)' -f ($drive.FreeSpace / 1073741824), ($drive.Size / 1073741824), $free)
        if ($free -lt 10) { Show-Item 'Storage reminder' 'Under 10% free. Review large files before deleting anything.' }
    } else { Show-Item 'Storage' 'Unavailable' }

    if ($fullValue) { Show-Item 'Full charge capacity' "$fullValue mWh" }
    if ($source) {
        $retained = 100.0 * $fullValue / $designValue
        Show-Item 'Design capacity' "$designValue mWh"
        Show-Item 'Estimated capacity retained' ('{0:N1}%' -f $retained)
        if ($retained -le 100) { Show-Item 'Estimated capacity lost' ('{0:N1}%' -f (100 - $retained)) }
        Show-Item 'Battery data source' $source
    } else { Show-Item 'Estimated capacity retained' 'Unavailable. Check Installed batteries in the Windows battery report if available.' }
)
function Show-Meter {
    param([string]$Title, $Number)
    if ($null -eq $Number) { return }
    $percent = [math]::Max(0,[math]::Min(100,[int][math]::Round($Number)))
    "<div><b>$Title</b> $percent%<progress max='100' value='$percent'></progress></div>"
}
$meters = @(
    Show-Meter 'Memory used' $used
    Show-Meter 'Disk free' $free
    Show-Meter 'Capacity retained' $retained
)
function Test-GatewayReply {
    param([string]$Address)
    $ping = [System.Net.NetworkInformation.Ping]::new()
    try {
        $reply = $ping.Send($Address,1500)
        if ($reply.Status -eq 'Success') { return "Reply in $($reply.RoundtripTime) ms" }
        return "No reply ($($reply.Status)). ICMP may be blocked."
    } catch { return 'Ping unavailable' }
    finally { $ping.Dispose() }
}
$sync.Status = 'Checking network settings...'
$sync.Category = 'Network'
$networkRows = @(
    try {
        $interfaces = @([System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' })
        if (!$interfaces.Count) { Show-Item 'Adapters' 'No active adapter detected' }
        foreach ($nic in $interfaces) {
            try {
                $info = $nic.GetIPProperties()
                $ips = @($info.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.Address.IPAddressToString })
                $gateways = @($info.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.IPAddressToString -ne '0.0.0.0' } | ForEach-Object { $_.Address.IPAddressToString })
                Show-Item 'Active adapter' $nic.Name
                Show-Item 'IPv4' ($ips -join ', ')
                Show-Item 'DNS servers' ($info.DnsAddresses -join ', ')
                if (!$gateways.Count) { Show-Item 'IPv4 gateway' 'None listed for this adapter' }
                foreach ($gw in $gateways) {
                    Show-Item 'IPv4 gateway' $gw
                    if (!$LocalOnly) { Show-Item 'Gateway ping' (Test-GatewayReply $gw) }
                }
            } catch { Show-Item 'Adapter information' 'Could not read this adapter' }
        }
    } catch { Show-Item 'Adapters' 'Unavailable' }
    try {
        $wifi = @(& "$env:SystemRoot\System32\netsh.exe" wlan show interfaces 2>$null |
            ForEach-Object { if ($_ -match '^\s*Signal\s*:\s*(\d{1,3})\s*%') { "$($Matches[1])%" } })
        if ($wifi.Count) { Show-Item 'Wi-Fi signal' ($wifi -join ', ') }
        else { Show-Item 'Wi-Fi signal' 'Unavailable or disconnected' }
    } catch { Show-Item 'Wi-Fi signal' 'Unavailable' }
)
$checks = @(
    if ($LocalOnly) { Show-Item 'Network tests' 'Skipped in local-only mode' }
    else {
        $dnsOK = $false
        $tcpOK = $false
        try {
            $lookup = [System.Net.Dns]::GetHostAddressesAsync('www.microsoft.com')
            if ($lookup.Wait(4000)) { $dnsOK = $lookup.Result.Length -gt 0 }
        } catch { $dnsOK = $false }
        try {
            $client = [System.Net.Sockets.TcpClient]::new()
            $tcpOK = $client.ConnectAsync('1.1.1.1',443).Wait(4000) -and $client.Connected
        } catch { $tcpOK = $false }
        finally { if ($client) { $client.Dispose() } }
        if ($dnsOK) { Show-Item 'Name resolution' 'Resolved www.microsoft.com (may be cached)' }
        else { Show-Item 'Name resolution' 'No result for www.microsoft.com' }
        if ($tcpOK) { Show-Item 'Internet TCP' 'Connected to 1.1.1.1 on port 443' }
        else { Show-Item 'Internet TCP' 'Could not reach 1.1.1.1 on port 443' }
        if ($tcpOK -and $dnsOK) { $advice = 'Both checks passed. If one site fails, try another site in your browser.' }
        elseif ($tcpOK) { $advice = 'External TCP works. Check DNS settings and try resolving a second domain.' }
        elseif ($dnsOK) { $advice = 'The name resolved. Try a website to check whether only the test address is blocked.' }
        else { $advice = 'Check Wi-Fi or Ethernet, then the gateway and any VPN. These two tests alone cannot confirm an outage.' }
        Show-Item 'Interpretation' $advice
    }
)
# Inspect metadata only. Limit each folder independently on large profiles.
function Format-StorageSize {
    param([long]$Bytes)
    if ($Bytes -ge 1073741824) { return ('{0:N2} GiB' -f ($Bytes / 1073741824)) }
    if ($Bytes -ge 1048576) { return ('{0:N1} MiB' -f ($Bytes / 1048576)) }
    return ('{0:N0} bytes' -f $Bytes)
}
function Measure-LocalFolder {
    param([string]$Label, [string]$Root)
    $size = 0L
    $count = 0
    $skipped = 0
    $partial = $false
    $largest = @()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $dirs = [Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $exclude = [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline
    $reason = 'Could not read folder metadata'
    try {
        if (!$Root) { $reason = 'Windows returned no folder location'; throw $reason }
        if ($Root -notmatch '^[A-Za-z]:[\\/]') { $reason = 'Skipped network or non-drive path'; throw $reason }
        $base = [IO.DirectoryInfo]::new($Root)
        if ($null -eq $base.Parent) { $reason = 'Skipped drive root'; throw $reason }
        $volume = [IO.DriveInfo]::new($base.Root.FullName)
        if ($volume.DriveType -ne 'Fixed') { $reason = 'Skipped network or removable drive'; throw $reason }
        if (!$base.Exists) { $reason = 'Configured folder missing or inaccessible'; throw $reason }
        if (($base.Attributes -band $exclude) -ne 0) {
            $reason = 'Skipped reparse point (type unknown)'
            if ($base.Attributes -band [IO.FileAttributes]::Offline) {
                $reason = 'Skipped folder flagged offline'
            } else {
                try {
                    $linkKind = (Get-Item -Force -LiteralPath $base.FullName).LinkType
                    if ($linkKind -in @('Junction','SymbolicLink')) { $reason = "Skipped $linkKind" }
                } catch { Write-Verbose 'No link type available' }
            }
            foreach ($syncRoot in @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial)) {
                if ($syncRoot -and $base.FullName.StartsWith(($syncRoot.TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase)) {
                    $reason += ' under OneDrive'
                    break
                }
            }
            throw $reason
        }
        $dirs.Push($base)
    } catch { return [pscustomobject]@{Label=$Label;Summary=$reason;Files=@();Incomplete=$true} }
    while ($dirs.Count -gt 0) {
        $dir = $dirs.Pop()
        try {
            if (($dir.Attributes -band $exclude) -ne 0) { $skipped++; continue }
            foreach ($entry in $dir.EnumerateFileSystemInfos()) {
                if ($timer.ElapsedMilliseconds -ge 5000 -or $count -ge 40000) {
                    $partial = $true
                    $dirs.Clear()
                    break
                }
                try {
                    if (($entry.Attributes -band $exclude) -ne 0) { $skipped++; continue }
                    if ($entry -is [IO.DirectoryInfo]) { $dirs.Push($entry); continue }
                    $length = $entry.Length
                    $size += $length
                    $count++
                    if ($IncludePaths -and ($largest.Count -lt 5 -or $length -gt $largest[-1].Bytes)) {
                        $largest += [pscustomobject]@{Bytes=$length;Path=$entry.FullName}
                        $largest = @($largest | Sort-Object Bytes -Descending | Select-Object -First 5)
                    }
                } catch { $skipped++ }
            }
        } catch {
            if ($dir.FullName -eq $base.FullName -and $count -eq 0 -and $dirs.Count -eq 0) {
                return [pscustomobject]@{Label=$Label;Summary='Unable to list this folder';Files=@();Incomplete=$true}
            }
            $skipped++
        }
    }
    $summary = "$(Format-StorageSize $size) across $count files"
    if ($partial) { $summary += ' (partial scan limit reached)' }
    if ($skipped) { $summary += " / $skipped entries skipped" }
    return [pscustomobject]@{Label=$Label;Summary=$summary;Files=$largest;Incomplete=($partial -or $skipped -gt 0)}
}
function Get-ProfileLocation {
    param([string]$Name)
    # Read the Windows shell location without creating missing directories.
    try {
        if ($Name -eq 'Downloads') {
            $key = 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
            $value = [Microsoft.Win32.Registry]::GetValue($key,'{374DE290-123F-4565-9164-39C4925E467B}',$null)
            if ($value) { return [Environment]::ExpandEnvironmentVariables($value) }
        } else {
            $value = [Environment]::GetFolderPath($Name, 'DoNotVerify')
            if ($value) { return $value }
        }
    } catch { Write-Verbose "Location lookup failed for $Name" }
    return $null
}
$locations = [ordered]@{
    'Downloads' = (Get-ProfileLocation 'Downloads')
    'Desktop' = (Get-ProfileLocation 'DesktopDirectory')
    'Documents' = (Get-ProfileLocation 'MyDocuments')
    'Videos' = (Get-ProfileLocation 'MyVideos')
    'Pictures' = (Get-ProfileLocation 'MyPictures')
    'User temp' = $env:TEMP
}
$sync.Category = 'Storage'
$incomplete = @()
$storageRows = @()
$bigFiles = @()
foreach ($label in $locations.Keys) {
    $sync.Status = "Measuring $label..."
    $location = $locations[$label]
    $hint = ''
    if ($label -ne 'User temp') {
        $defaultPath = Join-Path $env:USERPROFILE $label
        if (!$location) {
            $location = $defaultPath
            $hint = ' (default path fallback)'
        } elseif ($location -ne $defaultPath) {
            $hint = ' (custom location)'
        }
    }
    $item = Measure-LocalFolder $label $location
    if ($item.Incomplete) { $incomplete += $label }
    $item.Summary += $hint
    $storageRows += Show-Item $label $item.Summary
    $bigFiles += $item.Files
}
Add-SystemSignals
$inventoryHtml = @(Invoke-Inventory)
if ($sync.Cancel) { return }
$adviceHtml = Save-Advice
$privateSection = '<p>Storage file names omitted. Select List largest file paths and run another full scan to list the five largest files found.</p>'
if ($IncludePaths) {
    $fileRows = foreach ($file in ($bigFiles | Sort-Object Bytes -Descending | Select-Object -First 5)) {
        $safePath = [Net.WebUtility]::HtmlEncode($file.Path)
        "<tr><th>$(Format-StorageSize $file.Bytes)</th><td>$safePath</td></tr>"
    }
    $privateSection = "<details><summary>Largest files found &middot; private paths</summary><table>$($fileRows -join '')</table></details>"
    if (!$bigFiles.Count) { $privateSection = '<p>No files found in the scanned locations.</p>' }
}
@"
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>ITAssist | $($sync.Mode) scan</title>
<style>
body{margin:7vh auto;max-width:760px;background:#101d2c;color:#eff6ff;font:16px/1.5 Segoe UI,sans-serif;padding:20px}
small,a{color:#66e4cc}small{letter-spacing:2px}table{width:100%;border-collapse:collapse;background:#192d42}
th,td{text-align:left;padding:16px;border-bottom:1px solid #365069}th{width:40%;color:#ace4ff}p{color:#b5c8dd}
section{display:grid;grid-template-columns:repeat(auto-fit,minmax(185px,1fr));gap:12px;margin:24px 0}
section div{background:#192d42;padding:16px;border-radius:10px}b{display:block;color:#ace4ff}
progress{width:100%;display:block;margin-top:10px;accent-color:#56dac1}
td{overflow-wrap:anywhere}h2{margin-top:32px;font-size:21px}
tr:first-child th:nth-child(n+2){width:auto}th{font-size:15px}summary{cursor:pointer;color:#66e4cc;padding:12px 0}
</style><small>ITASSIST / 1.1.0-preview.1 PORTABLE</small><h1>System overview</h1>
<p>Local snapshot &middot; $($now.ToString('yyyy-MM-dd HH:mm:ss'))</p>
<section>$($meters -join '')</section>
$adviceHtml
<h2>Connectivity</h2><table>$($checks -join '')</table>
$deviceSection
$($inventoryHtml -join '')
<p>Offers reflect the checked sources only. A newer Office channel build may be staged by IT. Driver dates and app registration dates do not prove the last update time. History shows up to 20 installations or attempts from the last 100 events.</p>
<h2>Storage by folder</h2>
<table>$($storageRows -join '')</table>
<p>Only the listed folders are checked. Sizes are logical totals, not space you can necessarily recover. Custom locations can be on another drive. Links, offline items and inaccessible entries are skipped.</p>
$privateSection
<p>Review files before removing anything. For cleanup options, open Windows Settings &rsaquo; System &rsaquo; Storage. ITAssist deletes nothing.</p>
<h2>System and battery</h2><table>$($rows -join '')</table><p>$note</p>
<p>Memory use changes as apps run. Capacity retained compares the full charge capacity with the original design capacity. It differs from the current charge level.</p>
<details><summary>Network details &middot; contains private addresses</summary>
<table>$($networkRows -join '')</table>
<p>Virtual adapters may have no gateway. A gateway ping follows Windows routing and does not isolate individual adapters.</p></details></html>
"@ | Set-Content -LiteralPath $report -Encoding UTF8
$sync.Report = $report

}
# Export is local and opt-in. Only one timestamped scan is considered.
# Parse only the fixed sections produced by ITAssist 1.0.x and 1.1.x. No HTML is executed.
function Convert-ScanCell([string]$Value) {
    $plain = [Net.WebUtility]::HtmlDecode(($Value -replace '<[^>]*>', ' '))
    return ($plain -replace '[\x00-\x1F\s]+',' ').Trim()
}
function New-ScanText([string]$Html) {
    $modeMatch = [regex]::Match($Html,'<title>ITAssist \| (Full|Devices|Compare) scan</title>')
    $timeMatch = [regex]::Match($Html,'Local snapshot &middot; (\d{4}-\d{2}-\d{2} \d\d:\d\d:\d\d)')
    if (!$modeMatch.Success -or !$timeMatch.Success -or !$Html.TrimEnd().EndsWith('</html>')) {
        throw 'Expected a completed ITAssist portable scan. Run a new scan and try again.'
    }
    $kind = $modeMatch.Groups[1].Value
    $out = [Text.StringBuilder]::new()
    [void]$out.AppendLine("ITAssist | $kind scan | $($timeMatch.Groups[1].Value) local time")
    [void]$out.AppendLine('One Windows snapshot. No repairs ran during this scan.')
    [void]$out.AppendLine('Filtered export. Inventory details, network configuration, file paths, playback names and battery history are omitted.')
    [void]$out.AppendLine('Device model, OS, driver versions, scan time and folder totals may remain. Review before sharing.')
    [void]$out.AppendLine()
    [void]$out.AppendLine('SMART DIAGNOSTICS')
    # Drop expandable blocks before parsing. Do not export the source markup.
    $clean = [regex]::Replace($Html,'(?is)<details\b[^>]*>.*?</details>', '')
    if ($clean -match '(?i)</?details\b') { throw 'Incomplete private section. Create a new scan.' }
    $cards = [regex]::Matches($clean,'(?s)<article\b[^>]*>(.*?)</article>')
    if (!$cards.Count) { throw 'No diagnostic findings found. Create a new scan.' }
    foreach ($card in $cards) {
        $lines = $card.Groups[1].Value -split '<br>'
        if ($lines.Count -ne 4) { throw 'Unrecognized diagnostic layout. Create a new scan.' }
        [void]$out.AppendLine()
        foreach ($line in $lines) {
            $lineText = Convert-ScanCell ($line.Replace('<b>Next step</b>','Next step - '))
            [void]$out.AppendLine($lineText)
        }
    }
    $allowed = @{
        'System and battery'='^(Computer|Windows|CPU at scan|Memory in use|Free space on [A-Z]:|Full charge capacity|Design capacity|Estimated capacity retained|Estimated capacity lost|Battery data source)$'
        'Connectivity'='^(Network tests|Name resolution|Internet TCP|Interpretation)$'
        'Storage by folder'='^(Downloads|Desktop|Documents|Videos|Pictures|User temp)$'
        'Printing'='^(Print Spooler|Installed queues|Visible print jobs|Queue \d+( \(default\))?)$'
        'Audio services and drivers'='^(Windows Audio|Audio Endpoint Builder|Realtek audio driver|Audio controller)$'
        'Drivers'='^(Driver records|Device status|Driver updates)$'
        'Software'='^(Desktop apps|App updates)$'
        'Windows Update'='^(System updates|Last successful install|Restart status)$'
        'Playback outputs'='^Output \d+$'
    }
    $sectionPattern = '(?s)<h2>([^<]+)</h2>\s*<table>(.*?)</table>'
    $sectionsFound = 0
    foreach ($block in [regex]::Matches($clean,$sectionPattern)) {
        $section = $block.Groups[1].Value
        if (!$allowed.ContainsKey($section)) { continue }
        $sectionsFound++
        [void]$out.AppendLine()
        [void]$out.AppendLine($section.ToUpperInvariant())
        $position = 0
        foreach ($row in [regex]::Matches($block.Groups[2].Value,'(?s)<tr><th>(.*?)</th>((?:<td>.*?</td>)+)</tr>')) {
            $label = Convert-ScanCell $row.Groups[1].Value
            $values = foreach ($cell in [regex]::Matches($row.Groups[2].Value,'(?s)<td>(.*?)</td>')) {
                Convert-ScanCell $cell.Groups[1].Value
            }
            $value = $values -join ' -> '
            if ($section -eq 'Playback outputs') {
                $position++
                $label = "Output $position"
            }
            if ($label -notmatch $allowed[$section]) { continue }
            if ($label -eq 'Realtek audio driver') {
                if ($value -match '/ version ([0-9.]+)$') { $value = $Matches[1] }
                else { $value = 'No version available' }
            }
            if ($label -eq 'Audio controller') {
                if ($value -match ' / device code (\d+)$') { $value = 'Device code ' + $Matches[1] }
                else { $value = 'Code unavailable' }
            }
            if ($value -match '(?i)[a-z]:[\\/]|\\\\|(?:\d{1,3}\.){3}\d{1,3}\b' -and $label -notin @('Realtek audio driver','Internet TCP')) {
                $value = '[omitted]'
            }
            [void]$out.AppendLine($label + ' = ' + $value)
        }
    }
    if (!$sectionsFound) { throw 'No recognized scan tables were found.' }
    return $out.ToString()
}
function Add-ScanEntry($Archive,[string]$Name,[byte[]]$Bytes) {
    $entry = $Archive.CreateEntry($Name,[IO.Compression.CompressionLevel]::Optimal)
    $stream = $entry.Open()
    try { $stream.Write($Bytes,0,$Bytes.Length) } finally { $stream.Dispose() }
}
function Write-ScanArchive($Stream,[string]$Folder,[byte[]]$Overview,[byte[]]$Battery,[bool]$Full) {
    if ($Folder -notmatch '^Report-\d{8}-\d{6}-\d{3}$') { throw 'Unexpected scan folder name.' }
    $zip = [IO.Compression.ZipArchive]::new($Stream,[IO.Compression.ZipArchiveMode]::Create,$true)
    try {
        if ($Full) {
            Add-ScanEntry $zip "$Folder/Overview.html" $Overview
            if ($Battery.Length -gt 0) { Add-ScanEntry $zip "$Folder/Battery.html" $Battery }
        } else {
            $summary = New-ScanText ([Text.Encoding]::UTF8.GetString($Overview))
            $escaped = [Net.WebUtility]::HtmlEncode($summary)
            $view = @"
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>ITAssist | Filtered scan</title><style>
body{margin:5vh auto;padding:0 22px;max-width:820px;background:#101d2c;color:#eff6ff;font:16px/1.55 Segoe UI,sans-serif}
h1{font-size:22px;color:#66e4cc}pre{font:inherit;white-space:pre-wrap;overflow-wrap:anywhere}
@media print{body,h1{background:white;color:black}}
</style><h1>ITAssist / Filtered scan</h1><pre>$escaped</pre></html>
"@
            Add-ScanEntry $zip "$Folder/Report.txt" ([Text.Encoding]::UTF8.GetBytes($summary))
            Add-ScanEntry $zip "$Folder/Overview.html" ([Text.Encoding]::UTF8.GetBytes($view))
        }
    } finally { $zip.Dispose() }
}
function Test-ScanArchive {
    Add-Type -AssemblyName System.IO.Compression
    $sample = @'
<title>ITAssist | Full scan</title>Local snapshot &middot; 2025-02-03 22:33:44
<article><strong>Review &middot; Battery</strong><br>49.9%<br>Test<br><b>Next step</b>Check</article>
<h2>Playback outputs</h2><table><tr><th>Output</th><th>Before</th><th>After</th></tr><tr><th>PRIVATE NAME</th><td>Ready</td><td><b>Default Device</b></td></tr></table>
<h2>System and battery</h2><table><tr><th>Computer</th><td>Sample &amp; test</td></tr><tr><th>Windows</th><td>Windows 11</td></tr></table>
<details><summary>PRIVATE</summary><h2>Printing</h2><table><tr><th>Print Spooler</th><td>PRIVATE</td></tr></table></details>
<h2>Software</h2><table><tr><th>Desktop apps</th><td>42 records</td></tr><tr><th>Office suite</th><td>PRIVATE BUILD</td></tr></table>
<details><summary>App list</summary><table><tr><th>PRIVATE PROGRAM</th><td>PRIVATE VERSION</td></tr></table></details>
<a href="Battery.html">PRIVATE LINK</a></html>
'@
    $name = 'Report-20250203-223344-567'
    foreach ($fullMode in @($false,$true)) {
        $memory = [IO.MemoryStream]::new()
        try {
            Write-ScanArchive $memory $name ([Text.Encoding]::UTF8.GetBytes($sample)) ([Text.Encoding]::UTF8.GetBytes('PRIVATE BATTERY')) $fullMode
            $memory.Position = 0
            $read = [IO.Compression.ZipArchive]::new($memory,[IO.Compression.ZipArchiveMode]::Read,$true)
            try {
                if ($read.Entries.Count -ne 2) { throw 'Incorrect ZIP entry count.' }
                $expectedNames = if ($fullMode) { 'Overview.html','Battery.html' } else { 'Overview.html','Report.txt' }
                foreach ($expected in $expectedNames) {
                    $entry = $read.GetEntry("$name/$expected")
                    $reader = [IO.StreamReader]::new($entry.Open())
                    try { $content = $reader.ReadToEnd() } finally { $reader.Dispose() }
                    if ($fullMode) {
                        if ($expected -eq 'Overview.html' -and $content -cne $sample) { throw 'Original overview changed.' }
                        if ($expected -eq 'Battery.html' -and $content -cne 'PRIVATE BATTERY') { throw 'Battery data changed.' }
                    } elseif ($content -match 'PRIVATE|Battery\.html' -or $content -notmatch '42 records' -or $content -notmatch '49\.9%' -or $content -notmatch 'Windows 11' -or $content -notmatch 'Default Device') {
                        throw 'Unexpected filtered ZIP contents.'
                    }
                }
            } finally { $read.Dispose() }
        } finally { $memory.Dispose() }
    }
    Write-Output 'Passed filtered and original ZIP round-trip checks.'
}

if ($SelfTest) {
    Test-ScanArchive
    & $engine @{Mode='SelfTest'}
    if ([ITAssist100.CpuMeter]::Busy(77,100) -ne 23 -or
        [ITAssist100.CpuMeter]::Busy(0,0) -ne -1 -or
        [ITAssist100.CpuMeter]::Busy(12,11) -ne -1 -or
        [ITAssist100.Sampler]::ProcessPercent(10000000,1,8) -ne 12.5 -or
        [ITAssist100.Sampler]::ProcessPercent(10000000,2,8) -ne 6.25 -or
        [ITAssist100.Sampler]::ProcessPercent(0,0,8) -ne -1) {
        throw 'Unexpected CPU accounting result.'
    }
    Write-Output 'Passed six CPU accounting checks.'
    return
}
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Open ITAssist.exe from the extracted portable folder.'
}
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName PresentationFramework
# Resolve paths from the extracted package, independently of the working directory.
$portableRoot = [IO.Directory]::GetParent($PSScriptRoot).FullName
$reportRoot = [IO.Path]::Combine($portableRoot, 'Reports')
$portableLauncher = [IO.Path]::Combine($portableRoot, 'ITAssist.exe')
function Test-ReportRoot {
    if (![IO.Directory]::Exists($reportRoot)) { return $false }
    return !([IO.File]::GetAttributes($reportRoot) -band [IO.FileAttributes]::ReparsePoint)
}
function Initialize-ReportRoot {
    [void][IO.Directory]::CreateDirectory($reportRoot)
    if (!(Test-ReportRoot)) { throw 'Use a normal writable Reports folder inside ITAssist Portable.' }
}
# The window and the launcher use the same artwork.
function Get-BrandIconBytes {
    $iconData = @'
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
'@
    $inputBytes = [Convert]::FromBase64String($iconData)
    $inputStream = [System.IO.MemoryStream]::new($inputBytes)
    $outputStream = [System.IO.MemoryStream]::new()
    $gzipStream = [System.IO.Compression.GZipStream]::new($inputStream,[IO.Compression.CompressionMode]::Decompress)
    try {
        $gzipStream.CopyTo($outputStream)
        return ,$outputStream.ToArray()
    } finally {
        $gzipStream.Dispose()
        $inputStream.Dispose()
        $outputStream.Dispose()
    }
}
function New-DesktopLink {
    $desktop = [Environment]::GetFolderPath('DesktopDirectory')
    if (!$desktop -or ![IO.Directory]::Exists($desktop)) { throw 'Cannot access your desktop.' }
    if (![IO.File]::Exists($portableLauncher)) { throw 'ITAssist.exe is missing. Extract the complete ZIP.' }
    $linkPath = Join-Path $desktop 'ITAssist 1.1.0-preview.1 Portable.lnk'
    if (Test-Path -LiteralPath $linkPath) { return 'A portable shortcut already exists. Check its target if you moved the folder.' }
    $shell = New-Object -ComObject WScript.Shell
    $link = $null
    try {
        $link = $shell.CreateShortcut($linkPath)
        $link.TargetPath = $portableLauncher
        $link.WorkingDirectory = $portableRoot
        $link.IconLocation = $portableLauncher + ',0'
        $link.Description = 'Open ITAssist 1.1.0-preview.1 Portable'
        $link.WindowStyle = 1
        $link.Save()
        if (![IO.File]::Exists($linkPath)) { throw 'Windows did not save the shortcut.' }
        return 'Created ITAssist 1.1.0-preview.1 Portable on your desktop.'
    } finally {
        if ($null -ne $link) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
}

$layout = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="ITAssist 1.1.0-preview.1 Portable   |   Windows diagnostics" Width="1090" Height="710" MinWidth="770" MinHeight="480"
 WindowStartupLocation="CenterScreen" Background="{DynamicResource CanvasBrush}" Foreground="{DynamicResource Ink}"
 FontFamily="Segoe UI" FontSize="14" UseLayoutRounding="True" TextOptions.TextFormattingMode="Display">
 <Window.Resources>
  <SolidColorBrush x:Key="CanvasBrush" Color="#101B2C"/>
  <SolidColorBrush x:Key="Surface" Color="#19293E"/>
  <SolidColorBrush x:Key="Stroke" Color="#30445D"/>
  <SolidColorBrush x:Key="Ink" Color="#F4F8FD"/>
  <SolidColorBrush x:Key="Muted" Color="#B0C3D9"/>
  <SolidColorBrush x:Key="Accent" Color="#66E0D1"/>
  <SolidColorBrush x:Key="Good" Color="#74E4AF"/>
  <SolidColorBrush x:Key="Attention" Color="#F6BF6E"/>
  <SolidColorBrush x:Key="Alert" Color="#FF9494"/>
  <Style TargetType="Button">
   <Setter Property="Background" Value="{DynamicResource Surface}"/><Setter Property="Foreground" Value="{DynamicResource Ink}"/>
   <Setter Property="BorderBrush" Value="{DynamicResource Stroke}"/>
   <Setter Property="Padding" Value="14,9"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FontWeight" Value="SemiBold"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
    <Border x:Name="Face" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}" BorderThickness="1" BorderBrush="{TemplateBinding BorderBrush}" CornerRadius="7">
     <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </Border>
    <ControlTemplate.Triggers>
     <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Face" Property="BorderBrush" Value="#0DADBE"/></Trigger>
     <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Face" Property="BorderBrush" Value="#3989FF"/></Trigger>
     <Trigger Property="IsPressed" Value="True"><Setter TargetName="Face" Property="Opacity" Value="0.73"/></Trigger>
     <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Face" Property="Opacity" Value="0.48"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style x:Key="Card" TargetType="Border">
   <Setter Property="Background" Value="{DynamicResource Surface}"/><Setter Property="BorderBrush" Value="{DynamicResource Stroke}"/>
   <Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="12"/><Setter Property="Padding" Value="17,14"/>
   <Setter Property="Margin" Value="0,0,0,14"/>
  </Style>
  <Style x:Key="Hint" TargetType="TextBlock">
   <Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Foreground" Value="{DynamicResource Muted}"/><Setter Property="FontSize" Value="13"/>
  </Style>
  <Style x:Key="Heading" TargetType="TextBlock">
   <Setter Property="FontWeight" Value="SemiBold"/><Setter Property="FontSize" Value="17"/><Setter Property="Margin" Value="0,0,0,9"/>
  </Style>
  <Style TargetType="CheckBox"><Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="Margin" Value="0,10,0,6"/></Style>
  <Style x:Key="NavChoice" TargetType="RadioButton">
   <Setter Property="Foreground" Value="#C4D4E9"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,2"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
    <Border x:Name="Tab" CornerRadius="7" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" Padding="0,10">
     <DockPanel><Border x:Name="Pin" CornerRadius="2" Width="3" Margin="0,0,12,0"/>
      <TextBlock Text="{TemplateBinding Tag}" Width="29" VerticalAlignment="Center" FontFamily="Segoe MDL2 Assets" FontSize="16"/>
      <ContentPresenter/>
     </DockPanel>
    </Border>
    <ControlTemplate.Triggers>
     <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Tab" Property="Background" Value="#1A3049"/></Trigger>
     <Trigger Property="IsChecked" Value="True"><Setter TargetName="Tab" Property="Background" Value="#1E3B52"/><Setter TargetName="Pin" Property="Background" Value="#59E3D3"/><Setter Property="Foreground" Value="#87EFE2"/></Trigger>
     <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Tab" Property="BorderBrush" Value="#5DE1DA"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
 </Window.Resources>
 <Grid>
  <Grid.ColumnDefinitions><ColumnDefinition Width="196"/><ColumnDefinition/></Grid.ColumnDefinitions>
  <DockPanel Background="#0B1729">
   <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="21,23,0,25">
    <Border Background="#56DFCE" CornerRadius="9" Width="36" Height="36">
     <Path Stroke="#082C39" StrokeThickness="2.4" StrokeLineJoin="Round" HorizontalAlignment="Center" VerticalAlignment="Center" Data="M0,12 L5,12 9,2 14,22 18,12 24,12"/>
    </Border>
    <TextBlock Text="ITAssist" FontSize="22" Foreground="White" FontWeight="SemiBold" Margin="10,0,6,0" VerticalAlignment="Center"/>
    <TextBlock Text="1.1 DEV" FontSize="12" Foreground="#98B0C8" VerticalAlignment="Center"/>
   </StackPanel>
   <StackPanel DockPanel.Dock="Bottom" Margin="20,14,10,18">
    <TextBlock Text="LOCAL DEVICE" FontSize="11" Foreground="#86A4C2"/>
    <TextBlock Name="Machine" Text="Windows PC" Foreground="White" Margin="0,5,0,0" TextTrimming="CharacterEllipsis"/>
   </StackPanel>
   <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <StackPanel Margin="11,0">
     <TextBlock Margin="14,10,0,8" FontSize="11" Foreground="#8BA8C7" Text="MONITOR"/>
<RadioButton Name="OverviewNav" Style="{StaticResource NavChoice}" Content="Overview" Tag="&#xE80F;" GroupName="Pages" IsChecked="True"/>
<RadioButton Name="InsightsNav" Style="{StaticResource NavChoice}" Content="Smart diagnostics" Tag="&#xEA80;" GroupName="Pages"/>
<RadioButton Name="SystemNav" Style="{StaticResource NavChoice}" Content="System and battery" Tag="&#xE770;" GroupName="Pages"/>
<RadioButton Name="StorageNav" Style="{StaticResource NavChoice}" Content="Storage" Tag="&#xEDA2;" GroupName="Pages"/>
<RadioButton Name="NetworkNav" Style="{StaticResource NavChoice}" Content="Network" Tag="&#xE701;" GroupName="Pages"/>
<RadioButton Name="AudioNav" Style="{StaticResource NavChoice}" Content="Audio" Tag="&#xE767;" GroupName="Pages"/>
<RadioButton Name="PrintersNav" Style="{StaticResource NavChoice}" Content="Printers" Tag="&#xE749;" GroupName="Pages"/>
<RadioButton Name="DriversNav" Style="{StaticResource NavChoice}" Content="Drivers" Tag="&#xE950;" GroupName="Pages"/>
<RadioButton Name="SoftwareNav" Style="{StaticResource NavChoice}" Content="Software" Tag="&#xE71D;" GroupName="Pages"/>
<RadioButton Name="UpdatesNav" Style="{StaticResource NavChoice}" Content="Windows Update" Tag="&#xE895;" GroupName="Pages"/>
<TextBlock Margin="14,10,0,8" FontSize="11" Foreground="#8BA8C7" Text="MANAGE"/>
<RadioButton Name="RepairNav" Style="{StaticResource NavChoice}" Content="Repair Center" Tag="&#xE90F;" GroupName="Pages"/>
<RadioButton Name="HistoryNav" Style="{StaticResource NavChoice}" Content="Report history" Tag="&#xE81C;" GroupName="Pages"/>
<RadioButton Name="SettingsNav" Style="{StaticResource NavChoice}" Content="Settings" Tag="&#xE713;" GroupName="Pages"/>

    </StackPanel>
   </ScrollViewer>
  </DockPanel>
  <Grid Grid.Column="1">
   <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
   <DockPanel Margin="24,18,24,13">
    <Button DockPanel.Dock="Right" Name="Full" Background="#5ADFCF" Foreground="#052B39" BorderBrush="#5ADFCF" VerticalAlignment="Center" Padding="17,10">
     <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE768;" Margin="0,3,9,0"/><TextBlock Text="Run full scan"/></StackPanel>
    </Button>
    <StackPanel>
     <TextBlock Text="WINDOWS DIAGNOSTICS   /   PORTABLE" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Muted}"/>
     <TextBlock Name="TitleText" Text="Overview" FontSize="26" FontWeight="SemiBold"/>
    </StackPanel>
   </DockPanel>
   <StackPanel Grid.Row="1" Margin="24,0,24,14">
    <DockPanel>
     <Button DockPanel.Dock="Right" Name="Capture" Content="Capture second reading" Visibility="Collapsed" Background="#5ADFCF" Foreground="#052B39" Margin="10,0,0,0"/>
     <TextBlock Name="StatusText" VerticalAlignment="Center" Text="Ready. Scans save private reports in this portable folder." TextWrapping="Wrap" Foreground="{DynamicResource Accent}"/>
    </DockPanel>
    <ProgressBar Name="Progress" Height="3" IsIndeterminate="True" Visibility="Collapsed" Margin="0,9,0,0"/>
   </StackPanel>
   <ScrollViewer Name="ResultsScroll" Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <StackPanel Margin="24,0,24,6">
     <StackPanel Name="OverviewPage">
      <UniformGrid Rows="1" Columns="4" Margin="-5,0,-5,0"><Border Style="{StaticResource Card}" Padding="11,13" Margin="5,0,5,14">
 <StackPanel>
  <StackPanel Orientation="Horizontal">
   <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="15" Text="&#xE950;" Foreground="#48A4FA" Margin="0,2,6,0"/>
   <TextBlock Text="CPU load" FontSize="13" Foreground="{DynamicResource Muted}"/>
  </StackPanel>
  <TextBlock Name="CpuValue" Text="&#x2014;" FontSize="25" FontWeight="SemiBold" Margin="0,7,0,6"/>
  <Border Height="5" Background="{DynamicResource Stroke}" CornerRadius="2">
   <ProgressBar Name="CpuBar" Maximum="100" Foreground="#48A4FA" Background="Transparent" BorderThickness="0">
    <ProgressBar.Template><ControlTemplate TargetType="ProgressBar">
     <Grid x:Name="PART_Track"><Border x:Name="PART_Indicator" CornerRadius="2" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}"/></Grid>
    </ControlTemplate></ProgressBar.Template>
   </ProgressBar>
  </Border>
  <TextBlock Name="CpuDetail" Text="Reading..." FontSize="12" TextTrimming="CharacterEllipsis" Foreground="{DynamicResource Muted}" Margin="0,8,0,0"/>
 </StackPanel></Border><Border Style="{StaticResource Card}" Padding="11,13" Margin="5,0,5,14">
 <StackPanel>
  <StackPanel Orientation="Horizontal">
   <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="15" Text="&#xE7F4;" Foreground="#42C8B4" Margin="0,2,6,0"/>
   <TextBlock Text="RAM used" FontSize="13" Foreground="{DynamicResource Muted}"/>
  </StackPanel>
  <TextBlock Name="RamValue" Text="&#x2014;" FontSize="25" FontWeight="SemiBold" Margin="0,7,0,6"/>
  <Border Height="5" Background="{DynamicResource Stroke}" CornerRadius="2">
   <ProgressBar Name="RamBar" Maximum="100" Foreground="#42C8B4" Background="Transparent" BorderThickness="0">
    <ProgressBar.Template><ControlTemplate TargetType="ProgressBar">
     <Grid x:Name="PART_Track"><Border x:Name="PART_Indicator" CornerRadius="2" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}"/></Grid>
    </ControlTemplate></ProgressBar.Template>
   </ProgressBar>
  </Border>
  <TextBlock Name="RamDetail" Text="Reading..." FontSize="12" TextTrimming="CharacterEllipsis" Foreground="{DynamicResource Muted}" Margin="0,8,0,0"/>
 </StackPanel></Border><Border Style="{StaticResource Card}" Padding="11,13" Margin="5,0,5,14">
 <StackPanel>
  <StackPanel Orientation="Horizontal">
   <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="15" Text="&#xEDA2;" Foreground="#9D8EFC" Margin="0,2,6,0"/>
   <TextBlock Text="Disk free" FontSize="13" Foreground="{DynamicResource Muted}"/>
  </StackPanel>
  <TextBlock Name="DiskValue" Text="&#x2014;" FontSize="25" FontWeight="SemiBold" Margin="0,7,0,6"/>
  <Border Height="5" Background="{DynamicResource Stroke}" CornerRadius="2">
   <ProgressBar Name="DiskBar" Maximum="100" Foreground="#9D8EFC" Background="Transparent" BorderThickness="0">
    <ProgressBar.Template><ControlTemplate TargetType="ProgressBar">
     <Grid x:Name="PART_Track"><Border x:Name="PART_Indicator" CornerRadius="2" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}"/></Grid>
    </ControlTemplate></ProgressBar.Template>
   </ProgressBar>
  </Border>
  <TextBlock Name="DiskDetail" Text="Reading..." FontSize="12" TextTrimming="CharacterEllipsis" Foreground="{DynamicResource Muted}" Margin="0,8,0,0"/>
 </StackPanel></Border><Border Style="{StaticResource Card}" Padding="11,13" Margin="5,0,5,14">
 <StackPanel>
  <StackPanel Orientation="Horizontal">
   <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="15" Text="&#xE83F;" Foreground="#F4AB45" Margin="0,2,6,0"/>
   <TextBlock Text="Charge" FontSize="13" Foreground="{DynamicResource Muted}"/>
  </StackPanel>
  <TextBlock Name="ChargeValue" Text="&#x2014;" FontSize="25" FontWeight="SemiBold" Margin="0,7,0,6"/>
  <Border Height="5" Background="{DynamicResource Stroke}" CornerRadius="2">
   <ProgressBar Name="ChargeBar" Maximum="100" Foreground="#F4AB45" Background="Transparent" BorderThickness="0">
    <ProgressBar.Template><ControlTemplate TargetType="ProgressBar">
     <Grid x:Name="PART_Track"><Border x:Name="PART_Indicator" CornerRadius="2" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}"/></Grid>
    </ControlTemplate></ProgressBar.Template>
   </ProgressBar>
  </Border>
  <TextBlock Name="ChargeDetail" Text="Reading..." FontSize="12" TextTrimming="CharacterEllipsis" Foreground="{DynamicResource Muted}" Margin="0,8,0,0"/>
 </StackPanel></Border></UniformGrid>
      <Border Style="{StaticResource Card}" Padding="16,13">
       <StackPanel>
        <DockPanel Margin="0,0,0,12">
         <Button DockPanel.Dock="Right" Name="PauseMonitor" Content="Pause" Padding="11,5" Margin="9,0,0,0"/>
         <TextBlock DockPanel.Dock="Right" Style="{StaticResource Hint}" VerticalAlignment="Center" Name="LiveStamp" Text="Sampling..."/>
         <TextBlock FontSize="17" FontWeight="SemiBold" Text="Last 60 seconds" VerticalAlignment="Center"/>
        </DockPanel>
        <UniformGrid Columns="2" Rows="1" Margin="-9,0">
                 <StackPanel Margin="9,0">
          <DockPanel Margin="0,0,0,8">
           <TextBlock Name="CpuPeak" DockPanel.Dock="Right" Text="Sampling..." Style="{StaticResource Hint}"/>
           <StackPanel Orientation="Horizontal">
            <Ellipse Width="8" Height="8" Margin="0,0,7,0" Fill="#449AF0"/>
            <TextBlock FontWeight="SemiBold" Text="CPU load"/>
           </StackPanel>
          </DockPanel>
          <Grid Height="95" ClipToBounds="True">
           <Viewbox Stretch="Fill">
            <Canvas Width="364" Height="104">
             <Path Stroke="{DynamicResource Stroke}" StrokeThickness="1" Data="M0,2H364 M0,27H364 M0,52H364 M0,77H364 M0,102H364 M60,2V102 M120,2V102 M180,2V102 M240,2V102 M300,2V102"/>
             <Polyline Name="CpuLine" Stroke="#449AF0" StrokeThickness="2.4" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
             <Ellipse Name="CpuDot" Width="6" Height="6" Fill="#449AF0" Canvas.Left="357" Visibility="Collapsed"/>
            </Canvas>
           </Viewbox>
          </Grid>
          <DockPanel Margin="0,6,0,0">
           <TextBlock DockPanel.Dock="Right" Text="Now" Style="{StaticResource Hint}"/>
           <TextBlock Style="{StaticResource Hint}" Text="60 s ago  /  0-100%"/>
          </DockPanel>
         </StackPanel>
         <StackPanel Margin="9,0">
          <DockPanel Margin="0,0,0,8">
           <TextBlock Name="RamPeak" DockPanel.Dock="Right" Text="Sampling..." Style="{StaticResource Hint}"/>
           <StackPanel Orientation="Horizontal">
            <Ellipse Width="8" Height="8" Margin="0,0,7,0" Fill="#27B6A6"/>
            <TextBlock FontWeight="SemiBold" Text="RAM used"/>
           </StackPanel>
          </DockPanel>
          <Grid Height="95" ClipToBounds="True">
           <Viewbox Stretch="Fill">
            <Canvas Width="364" Height="104">
             <Path Stroke="{DynamicResource Stroke}" StrokeThickness="1" Data="M0,2H364 M0,27H364 M0,52H364 M0,77H364 M0,102H364 M60,2V102 M120,2V102 M180,2V102 M240,2V102 M300,2V102"/>
             <Polyline Name="RamLine" Stroke="#27B6A6" StrokeThickness="2.4" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
             <Ellipse Name="RamDot" Width="6" Height="6" Fill="#27B6A6" Canvas.Left="357" Visibility="Collapsed"/>
            </Canvas>
           </Viewbox>
          </Grid>
          <DockPanel Margin="0,6,0,0">
           <TextBlock DockPanel.Dock="Right" Text="Now" Style="{StaticResource Hint}"/>
           <TextBlock Style="{StaticResource Hint}" Text="60 s ago  /  0-100%"/>
          </DockPanel>
         </StackPanel>

        </UniformGrid>
       </StackPanel>
      </Border>
      <UniformGrid Columns="2" Rows="1" Margin="-5,0">
      <Border Style="{StaticResource Card}" Margin="5,0,5,10" Padding="15,12">
         <StackPanel>
          <TextBlock FontSize="16" FontWeight="SemiBold" Text="Top 5 by CPU"/>
          <TextBlock Style="{StaticResource Hint}" Text="Share of all logical processors" Margin="0,3,0,7"/>
          <StackPanel Name="CpuList"/>
         </StackPanel>
        </Border><Border Style="{StaticResource Card}" Margin="5,0,5,10" Padding="15,12">
         <StackPanel>
          <TextBlock FontSize="16" FontWeight="SemiBold" Text="Top 5 by RAM"/>
          <TextBlock Style="{StaticResource Hint}" Text="Working set, including shared memory" Margin="0,3,0,7"/>
          <StackPanel Name="RamList"/>
         </StackPanel>
        </Border>
      </UniformGrid>
      <TextBlock Style="{StaticResource Hint}" Margin="0,0,0,14" Text="Individual processes with readable data. Hover over a name for its PID. RAM includes shared pages. Process names stay out of saved reports."/>
      <Border Style="{StaticResource Card}">
       <DockPanel>
        <Button Name="OpenInsights" DockPanel.Dock="Right" Content="View findings" VerticalAlignment="Center" Margin="10,0,0,0"/>
        <StackPanel>
         <TextBlock Name="FirstInsight" Text="Smart diagnostics" TextWrapping="Wrap" FontSize="16" FontWeight="SemiBold"/>
         <TextBlock Name="SummaryLine" Style="{StaticResource Hint}" Text="Run a scan for local troubleshooting suggestions." Margin="0,4,0,0"/>
        </StackPanel>
       </DockPanel>
      </Border>
      <Border Style="{StaticResource Card}">
       <StackPanel>
        <DockPanel><TextBlock DockPanel.Dock="Right" Name="Updated" Style="{StaticResource Hint}" Text="Reading device..." Margin="8,4,0,0"/>
         <TextBlock Style="{StaticResource Heading}" Text="Device summary"/></DockPanel>
        <TextBlock Name="Model" FontSize="19" FontWeight="SemiBold" Text="Windows PC" Margin="0,0,0,4"/>
        <TextBlock Name="OsInfo" Style="{StaticResource Hint}"/>
        <TextBlock Name="Chip" Style="{StaticResource Hint}" Margin="0,3,0,6"/>
        <StackPanel Name="OverviewRows"/>
        <TextBlock Name="OverviewHint" Style="{StaticResource Hint}" Margin="0,7,0,0" Text="Run a full scan for battery wear, storage and network details."/>
       </StackPanel>
      </Border>
      <Border Style="{StaticResource Card}"><StackPanel>
       <TextBlock Style="{StaticResource Heading}" Text="Quick checks"/>
       <TextBlock Text="Check audio services and print queues, or unplug your earphones to start a comparison." Style="{StaticResource Hint}"/>
       <WrapPanel Margin="0,11,0,0"><Button Name="Devices" Content="Audio and printers" Margin="0,0,9,5"/><Button Name="Compare" Content="Compare earphones" Margin="0,0,0,5"/></WrapPanel>
      </StackPanel></Border>
     </StackPanel>
     <StackPanel Name="InsightsPage" Visibility="Collapsed">
      <Border Style="{StaticResource Card}">
       <StackPanel>
        <TextBlock Name="InsightStamp" Style="{StaticResource Heading}" TextWrapping="Wrap" Text="Run a full scan to see findings"/>
        <TextBlock Style="{StaticResource Hint}" Text="Based on the most recent scan in this session. Device checks cover audio and printers only. No repair runs from this page."/>
        <UniformGrid Rows="1" Columns="3" Margin="0,12,0,6">
         <StackPanel><TextBlock Name="CountReview" Text="0" Foreground="{DynamicResource Attention}" FontSize="23" FontWeight="SemiBold"/><TextBlock Style="{StaticResource Hint}" Text="To review"/></StackPanel>
         <StackPanel><TextBlock Name="CountLimited" Text="0" Foreground="{DynamicResource Muted}" FontSize="23" FontWeight="SemiBold"/><TextBlock Style="{StaticResource Hint}" Text="Limited or skipped"/></StackPanel>
         <StackPanel><TextBlock Name="CountOK" Text="0" Foreground="{DynamicResource Good}" FontSize="23" FontWeight="SemiBold"/><TextBlock Style="{StaticResource Hint}" Text="OK"/></StackPanel>
        </UniformGrid>
        <CheckBox Name="HideOK" Content="Hide OK checks" IsChecked="True"/>
        <TextBlock Style="{StaticResource Hint}" Text="Review thresholds for a single sample include CPU at least 90%, memory at least 85%, disk free below 10% or capacity retained below 80%. Confirm persistent symptoms before making changes."/>
       </StackPanel>
      </Border>
      <StackPanel Name="InsightsList"/>
     </StackPanel>
     <StackPanel Name="SystemPage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Windows and battery capacity"/>
  <TextBlock Style="{StaticResource Hint}" Text="Capacity retained compares a full charge with the original design capacity. The charge card on Overview shows the current battery level."/>
  <TextBlock Name="SystemStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Run a full scan to see results."/>
  <StackPanel Name="SystemRows"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="StoragePage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Selected folders"/>
  <TextBlock Style="{StaticResource Hint}" Text="Folder totals exclude inaccessible entries, offline files and links. The HTML report includes file paths only if enabled in Settings."/>
  <TextBlock Name="StorageStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Run a full scan to see results."/>
  <StackPanel Name="StorageRows"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="DriversPage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Drivers and device status"/>
  <TextBlock Style="{StaticResource Hint}" Text="Search by device, provider or class. Offers and Device Manager flags appear first. Driver date is separate from installation date."/>
  <TextBlock Name="DriversStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Run a full scan to see results."/>
  <StackPanel Name="DriversRows"/>
  <Button Name="DriversSettings" HorizontalAlignment="Left" Content="Update check settings" Margin="0,10,0,0"/>
 </StackPanel></Border>
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Find a record"/>
  <TextBox Name="DriversSearch" AutomationProperties.Name="Filter Drivers records" Padding="10,7" Background="{DynamicResource CanvasBrush}" Foreground="{DynamicResource Ink}" BorderBrush="{DynamicResource Stroke}" Margin="0,12,0,8"/>
  <DockPanel Margin="0,0,0,10">
   <Button DockPanel.Dock="Right" Name="DriversNext" Content="Next" IsEnabled="False"/>
   <Button DockPanel.Dock="Right" Name="DriversPrev" Content="Previous" IsEnabled="False" Margin="6,0"/>
   <TextBlock Name="DriversCount" Style="{StaticResource Hint}" VerticalAlignment="Center"/>
  </DockPanel>
  <StackPanel Name="DriversList"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="SoftwarePage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Desktop apps and Office"/>
  <TextBlock Style="{StaticResource Hint}" Text="WinGet offers appear first, followed by registered desktop apps. The Office suite build covers apps such as PowerPoint, Word and Excel. Install records may reflect maintenance."/>
  <TextBlock Name="SoftwareStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Run a full scan to see results."/>
  <StackPanel Name="SoftwareRows"/>
  <Button Name="SoftwareSettings" HorizontalAlignment="Left" Content="Update check settings" Margin="0,10,0,0"/>
 </StackPanel></Border>
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Find a record"/>
  <TextBox Name="SoftwareSearch" AutomationProperties.Name="Filter Software records" Padding="10,7" Background="{DynamicResource CanvasBrush}" Foreground="{DynamicResource Ink}" BorderBrush="{DynamicResource Stroke}" Margin="0,12,0,8"/>
  <DockPanel Margin="0,0,0,10">
   <Button DockPanel.Dock="Right" Name="SoftwareNext" Content="Next" IsEnabled="False"/>
   <Button DockPanel.Dock="Right" Name="SoftwarePrev" Content="Previous" IsEnabled="False" Margin="6,0"/>
   <TextBlock Name="SoftwareCount" Style="{StaticResource Hint}" VerticalAlignment="Center"/>
  </DockPanel>
  <StackPanel Name="SoftwareList"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="UpdatesPage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Windows Update and recent history"/>
  <TextBlock Style="{StaticResource Hint}" Text="See non-driver offers and up to 20 installation attempts from the latest 100 events. Past failures may have been resolved. See Drivers for driver offers."/>
  <TextBlock Name="UpdatesStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Run a full scan to see results."/>
  <StackPanel Name="UpdatesRows"/>
  <Button Name="UpdatesSettings" HorizontalAlignment="Left" Content="Update check settings" Margin="0,10,0,0"/>
 </StackPanel></Border>
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Find a record"/>
  <TextBox Name="UpdatesSearch" AutomationProperties.Name="Filter Windows Update records" Padding="10,7" Background="{DynamicResource CanvasBrush}" Foreground="{DynamicResource Ink}" BorderBrush="{DynamicResource Stroke}" Margin="0,12,0,8"/>
  <DockPanel Margin="0,0,0,10">
   <Button DockPanel.Dock="Right" Name="UpdatesNext" Content="Next" IsEnabled="False"/>
   <Button DockPanel.Dock="Right" Name="UpdatesPrev" Content="Previous" IsEnabled="False" Margin="6,0"/>
   <TextBlock Name="UpdatesCount" Style="{StaticResource Hint}" VerticalAlignment="Center"/>
  </DockPanel>
  <StackPanel Name="UpdatesList"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="NetworkPage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Connection checks"/>
  <TextBlock Style="{StaticResource Hint}" Text="Enable Test connectivity in Settings before scanning to check your gateway, DNS and external TCP. Private addresses appear only in the report."/>
  <TextBlock Name="NetworkStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Run a full scan to see results."/>
  <StackPanel Name="NetworkRows"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="AudioPage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Playback and drivers"/>
  <TextBlock Style="{StaticResource Hint}" Text="Unplug your earphones before comparing. Windows playback states cannot detect buzzing."/><WrapPanel Margin="0,10,0,0"><Button Name="AudioCheck" Content="Check devices" Margin="0,0,9,4"/><Button Name="AudioCompare" Content="Compare earphones" Margin="0,0,0,4"/></WrapPanel>
  <TextBlock Name="AudioStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Check devices to see results."/>
  <StackPanel Name="AudioRows"/>
 </StackPanel></Border>
</StackPanel><StackPanel Name="PrintersPage" Visibility="Collapsed">
 <Border Style="{StaticResource Card}"><StackPanel>
  <TextBlock Style="{StaticResource Heading}" Text="Print service and queues"/>
  <TextBlock Style="{StaticResource Hint}" Text="Queue status can be unknown even when the printer works. Driver and queue names are kept out of this list where possible."/><WrapPanel Margin="0,10,0,0"><Button Name="PrintersCheck" Content="Check devices" Margin="0,0,9,4"/></WrapPanel>
  <TextBlock Name="PrintersStamp" Foreground="{DynamicResource Accent}" Margin="0,14,0,4" Text="Check devices to see results."/>
  <StackPanel Name="PrintersRows"/>
 </StackPanel></Border>
</StackPanel>
     <StackPanel Name="RepairPage" Visibility="Collapsed">
      <Border Style="{StaticResource Card}">
       <StackPanel>
        <TextBlock Style="{StaticResource Heading}" Text="Review an action"/>
        <TextBlock Style="{StaticResource Hint}" Text="A preview checks the target and explains the impact. Choose a repair only when a problem is happening."/>
        <UniformGrid Columns="2" Margin="-4,10,-4,6">
         <Button Name="RealtekPreview" Content="Preview Realtek restart" Margin="4"/>
         <Button Name="SoundPreview" Content="Preview audio service" Margin="4"/>
         <Button Name="PrintPreview" Content="Preview print service" Margin="4"/>
         <Button Name="DnsPreview" Content="Preview DNS flush" Margin="4"/>
        </UniformGrid>
        <TextBlock Style="{StaticResource Hint}" Text="Leave preview mode on for testing. Each repair requires separate confirmation."/>
       </StackPanel>
      </Border>
      <Border Name="Plan" Visibility="Collapsed" Style="{StaticResource Card}">
       <StackPanel>
        <TextBlock Name="PlanTitle" Style="{StaticResource Heading}"/>
        <TextBlock Name="PlanState" Foreground="{DynamicResource Accent}" TextWrapping="Wrap"/>
        <TextBlock Name="PlanImpact" Style="{StaticResource Hint}" Margin="0,8,0,10"/>
        <TextBlock Name="PlanCode" FontFamily="Consolas" FontSize="13" TextWrapping="Wrap" Margin="0,0,0,9"/>
        <CheckBox Name="Unlock" Content="Allow this one repair" IsChecked="False"/>
        <WrapPanel Margin="0,6,0,0">
         <Button Name="Apply" Content="Review and confirm" IsEnabled="False" Margin="0,0,8,3"/>
         <Button Name="Dismiss" Content="Discard preview" Margin="0,0,0,3"/>
        </WrapPanel>
       </StackPanel>
      </Border>
      <Border Style="{StaticResource Card}">
       <StackPanel>
        <TextBlock Style="{StaticResource Heading}" Text="This session"/>
        <TextBlock Name="RepairResult" Text="No repairs requested." TextWrapping="Wrap" Foreground="{DynamicResource Muted}"/>
       </StackPanel>
      </Border>
     </StackPanel>
     <StackPanel Name="HistoryPage" Visibility="Collapsed">
      <Border Style="{StaticResource Card}"><StackPanel>
       <TextBlock Style="{StaticResource Heading}" Text="Saved reports"/>
       <TextBlock Name="ReportLocation" Foreground="{DynamicResource Accent}" FontSize="13" TextWrapping="Wrap" Margin="0,8,0,3"/>
       <TextBlock Name="ReportCount" Style="{StaticResource Hint}"/>
       <TextBlock Style="{StaticResource Hint}" Text="Reports can contain installed apps, device names, addresses and usage history from any PC scanned with this copy. Keep them private."/>
       <StackPanel Name="HistoryRows" Margin="0,10,0,0"/>
      </StackPanel></Border>
     </StackPanel>
     <StackPanel Name="SettingsPage" Visibility="Collapsed">
      <Border Style="{StaticResource Card}"><StackPanel>
       <TextBlock Style="{StaticResource Heading}" Text="Desktop shortcut"/>
       <TextBlock Style="{StaticResource Hint}" Text="Optional for a fixed location. A shortcut will stop working if you move this folder or the USB drive letter changes."/>
       <Button Name="Shortcut" HorizontalAlignment="Left" Margin="0,12,0,3" Content="Create desktop shortcut"/>
       <TextBlock Name="ShortcutStatus" Foreground="{DynamicResource Accent}" TextWrapping="Wrap" FontSize="13" Margin="0,6,0,0" Text="This adds a separate shortcut on this PC. It is never required for portable use."/>
      </StackPanel></Border>
      <Border Style="{StaticResource Card}"><StackPanel>
       <TextBlock Style="{StaticResource Heading}" Text="Appearance"/>
       <CheckBox Name="Light" Content="Use a light workspace"/>
       <CheckBox Name="Live" IsChecked="True" Content="Enable live monitoring"/>
       <WrapPanel Margin="0,7,0,7">
        <TextBlock Text="CPU, RAM and process refresh" VerticalAlignment="Center" Margin="0,0,12,0"/>
        <ComboBox Name="RefreshEvery" Width="125" SelectedIndex="0" Padding="7,4" Foreground="#122335" Background="White">
         <ComboBoxItem Tag="1" Foreground="#122335" Content="1 second"/>
         <ComboBoxItem Tag="2" Foreground="#122335" Content="2 seconds"/>
         <ComboBoxItem Tag="5" Foreground="#122335" Content="5 seconds"/>
        </ComboBox>
       </WrapPanel>
       <TextBlock Style="{StaticResource Hint}" Text="Monitoring pauses away from Overview or when minimized. Returning starts a new graph. Disk and charge refresh about every 30 seconds. Scan reports are snapshots."/>
      </StackPanel></Border>
      <Border Style="{StaticResource Card}"><StackPanel>
       <TextBlock Style="{StaticResource Heading}" Text="Full scan options"/>
       <CheckBox Name="Online" Content="Test connectivity"/>
       <TextBlock Style="{StaticResource Hint}" Text="Ping your gateway, resolve www.microsoft.com and try 1.1.1.1 on port 443."/>
       <CheckBox Name="CheckWindows" Content="Check Windows and driver updates"/>
       <TextBlock Style="{StaticResource Hint}" Text="Queries the configured Windows Update service during a full scan. Allows about a minute for the search. No updates are installed."/>
       <CheckBox Name="CheckApps" Content="Check app and Office updates"/>
       <TextBlock Style="{StaticResource Hint}" Text="Uses the WinGet community source and Microsoft Office release feed. These checks can contact external services and refresh local catalog data. Follow your IT policy."/>
       <CheckBox Name="Paths" Content="Include the five largest file paths"/>
       <TextBlock Style="{StaticResource Hint}" Text="Adds private file paths to the HTML report for the selected profile folders."/>
      </StackPanel></Border>
      <TextBlock Style="{StaticResource Hint}" Text="Preferences apply to this session. Scans save private files in Reports next to ITAssist.exe. Repair actions require explicit confirmation."/>
     </StackPanel>
    </StackPanel>
   </ScrollViewer>
   <Border Grid.Row="3" BorderThickness="0,1,0,0" BorderBrush="{DynamicResource Stroke}" Padding="22,11">
    <DockPanel>
     <Button DockPanel.Dock="Right" Name="Folder" Content="Reports folder" Margin="8,0,0,0"/>
     <Button DockPanel.Dock="Right" Name="Report" Content="Open latest report" IsEnabled="False" Margin="8,0,0,0"/>
     <Button DockPanel.Dock="Right" Name="ExportZip" Content="Export report ZIP" ToolTip="Save the latest scan for AI review or your private archive" Background="#5ADFCF" Foreground="#052B39" IsEnabled="False"/>
     <TextBlock Text="Scans are read-only" VerticalAlignment="Center" TextWrapping="NoWrap" TextTrimming="CharacterEllipsis" Style="{StaticResource Hint}"/>
    </DockPanel>
   </Border>
  </Grid>
 </Grid>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Parse($layout)
try {
    [byte[]]$appIconData = Get-BrandIconBytes
    $appIconStream = [IO.MemoryStream]::new($appIconData)
    try {
        $iconDecoder = [Windows.Media.Imaging.IconBitmapDecoder]::new($appIconStream,[Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,[Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $window.Icon = $iconDecoder.Frames[0]
    } finally { $appIconStream.Dispose() }
} catch { Write-Warning 'Unable to load the window icon. The diagnostics are still available.' }
$work = [Windows.SystemParameters]::WorkArea
$window.Height = [Math]::Min($window.Height, $work.Height - 12.0)
$window.Width = [Math]::Min($window.Width, $work.Width - 12.0)
$ui = @{}
foreach ($id in 'DriversNav','DriversPage','DriversStamp','DriversRows','DriversSettings','DriversSearch','DriversCount','DriversNext','DriversPrev','DriversList','SoftwareNav','SoftwarePage','SoftwareStamp','SoftwareRows','SoftwareSettings','SoftwareSearch','SoftwareCount','SoftwareNext','SoftwarePrev','SoftwareList','UpdatesNav','UpdatesPage','UpdatesStamp','UpdatesRows','UpdatesSettings','UpdatesSearch','UpdatesCount','UpdatesNext','UpdatesPrev','UpdatesList','Machine','OverviewNav','InsightsNav','SystemNav','StorageNav','NetworkNav','AudioNav','PrintersNav','RepairNav','HistoryNav','SettingsNav','Full','TitleText','Capture','StatusText','Progress','ResultsScroll','OverviewPage','CpuValue','CpuBar','CpuDetail','RamValue','RamBar','RamDetail','DiskValue','DiskBar','DiskDetail','ChargeValue','ChargeBar','ChargeDetail','PauseMonitor','LiveStamp','CpuPeak','CpuLine','CpuDot','RamPeak','RamLine','RamDot','CpuList','RamList','OpenInsights','FirstInsight','SummaryLine','Updated','Model','OsInfo','Chip','OverviewRows','OverviewHint','Devices','Compare','InsightsPage','InsightStamp','CountReview','CountLimited','CountOK','HideOK','InsightsList','SystemPage','SystemStamp','SystemRows','StoragePage','StorageStamp','StorageRows','NetworkPage','NetworkStamp','NetworkRows','AudioPage','AudioCheck','AudioCompare','AudioStamp','AudioRows','PrintersPage','PrintersCheck','PrintersStamp','PrintersRows','RepairPage','RealtekPreview','SoundPreview','PrintPreview','DnsPreview','Plan','PlanTitle','PlanState','PlanImpact','PlanCode','Unlock','Apply','Dismiss','RepairResult','HistoryPage','ReportLocation','ReportCount','HistoryRows','SettingsPage','Shortcut','ShortcutStatus','Light','Live','RefreshEvery','Online','CheckWindows','CheckApps','Paths','Folder','Report','ExportZip') {
    $ui[$id] = $window.FindName($id)
    if ($null -eq $ui[$id]) { throw "Missing interface element: $id" }
}
$state = @{ Worker=$null; Job=$null; Shared=$null; LastReport=$null; Root=$reportRoot }
$ui.Folder.ToolTip = $reportRoot
$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(200)

function Set-ScanBusy([bool]$Busy) {
    foreach ($id in 'Full','Devices','Compare','Paths','Online','CheckWindows','CheckApps','AudioCheck','PrintersCheck','AudioCompare','SoundPreview','RealtekPreview','PrintPreview','DnsPreview') { $ui[$id].IsEnabled = !$Busy }
    $ui.Report.IsEnabled = (!$Busy -and [bool]$state.LastReport)
    $ui.ExportZip.IsEnabled = $ui.Report.IsEnabled
    $ui.Progress.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $ui.Capture.Visibility = 'Collapsed'
}
$state.Page = 'Overview'
$state.Probe = $null
$state.NextRead = [datetime]::MinValue
$state.Scanning = @()
$pages = 'Overview','Insights','System','Storage','Network','Audio','Printers','Drivers','Software','Updates','Repair','History','Settings'
$dark = @{}
$light = @{CanvasBrush='#F0F4FA'; Surface='#FFFFFF'; Stroke='#D7E0EB'; Ink='#132D44'; Muted='#475E77'; Accent='#006D73'; Good='#076648'; Attention='#8B5305'; Alert='#B42338'}
foreach ($key in $light.Keys) { $dark[$key] = $window.Resources[$key] }
function Set-Appearance {
    foreach ($key in $light.Keys) {
        if ($ui.Light.IsChecked) {
            $window.Resources[$key] = [Windows.Media.BrushConverter]::new().ConvertFromString($light[$key])
        } else { $window.Resources[$key] = $dark[$key] }
    }
}
function New-AdviceText {
    param([string]$Text,[string]$Color,[int]$Size,[string]$Weight='Normal')
    $tb = [Windows.Controls.TextBlock]::new()
    $tb.Text = $Text
    $tb.TextWrapping = 'Wrap'
    $tb.FontSize = $Size
    $tb.FontWeight = $Weight
    $tb.Margin = [Windows.Thickness]::new(0,2,0,3)
    $tb.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,$Color)
    return $tb
}
function Show-Advice {
    $ui.InsightsList.Children.Clear()
    $items = @($state.Items)
    $count = @($items | Where-Object { $_.Rank -le 1 }).Count
    $limited = @($items | Where-Object { $_.Rank -in @(2,3) }).Count
    $normal = @($items | Where-Object { $_.Level -eq 'OK' }).Count
    $ui.CountReview.Text = [string]$count
    $ui.CountLimited.Text = [string]$limited
    $ui.CountOK.Text = [string]$normal
    $ui.InsightStamp.Text = $state.InsightStamp
    if (!$items.Count) {
        $ui.SummaryLine.Text = $state.InsightStamp
        return
    }
    $main = $items[0].Title
    if ($items[0].Level -eq 'OK') { $main = 'No reminders from the available readings.' }
    $ui.SummaryLine.Text = "$($state.InsightStamp)   /   $count to review   /   $limited limited or skipped"
    $ui.FirstInsight.Text = $main
    $tones = @{Attention='Alert';Review='Attention';Info='Accent';Limited='Muted';Skipped='Muted';OK='Good'}
    foreach ($item in $items) {
        if ($ui.HideOK.IsChecked -and $item.Level -eq 'OK') { continue }
        $card = [Windows.Controls.Border]::new()
        $card.SetResourceReference([Windows.FrameworkElement]::StyleProperty,'Card')
        $panel = [Windows.Controls.StackPanel]::new()
        $tag = $item.Level.ToUpperInvariant() + '   /   ' + $ui[$item.Page+'Nav'].Content
        [void]$panel.Children.Add((New-AdviceText $tag $tones[$item.Level] 12 'SemiBold'))
        [void]$panel.Children.Add((New-AdviceText $item.Title 'Ink' 17 'SemiBold'))
        [void]$panel.Children.Add((New-AdviceText $item.Evidence 'Accent' 14))
        [void]$panel.Children.Add((New-AdviceText $item.Why 'Muted' 14))
        [void]$panel.Children.Add((New-AdviceText $item.Step 'Ink' 14))
        $jump = [Windows.Controls.Button]::new()
        $jump.Tag = $item.Page
        $jump.Content = 'View ' + $ui[$item.Page+'Nav'].Content
        $jump.HorizontalAlignment = 'Left'
        $jump.Margin = [Windows.Thickness]::new(0,9,0,0)
        $jump.Padding = [Windows.Thickness]::new(11,6,11,6)
        $jump.Add_Click({param($sender,$eventArgs) Show-Page $sender.Tag})
        [void]$panel.Children.Add($jump)
        $card.Child = $panel
        [void]$ui.InsightsList.Children.Add($card)
    }
    if (!$ui.InsightsList.Children.Count) {
        [void]$ui.InsightsList.Children.Add((New-AdviceText 'No issues flagged in this scan. Clear Hide OK checks to see all results.' 'Good' 15))
    }
}
function Clear-Advice([string]$Message) {
    $state.Items = @()
    $state.InsightStamp = $Message
    $ui.FirstInsight.Text = 'Smart diagnostics'
    Show-Advice
}

function Mark-Incomplete {
    Clear-Advice 'Scan incomplete. Run a new scan.'
    foreach ($pg in $state.Scanning) { $ui[$pg+'Stamp'].Text = 'Incomplete scan' }
    if ($state.Scanning -contains 'System') { $ui.OverviewHint.Text = 'Full scan incomplete.' }
}
function Add-Reading([string]$PageName,[string]$Label,[string]$Reading) {
    $line = [Windows.Controls.Border]::new()
    $line.BorderThickness = [Windows.Thickness]::new(0,1,0,0)
    $line.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty,'Stroke')
    $panel = [Windows.Controls.Grid]::new()
    $panel.Margin = [Windows.Thickness]::new(0,10,0,10)
    $left = [Windows.Controls.ColumnDefinition]::new()
    $left.Width = [Windows.GridLength]::new(2,[Windows.GridUnitType]::Star)
    $right = [Windows.Controls.ColumnDefinition]::new()
    $right.Width = [Windows.GridLength]::new(3,[Windows.GridUnitType]::Star)
    $panel.ColumnDefinitions.Add($left)
    $panel.ColumnDefinitions.Add($right)
    $caption = [Windows.Controls.TextBlock]::new()
    $caption.Text = $Label
    $caption.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,'Muted')
    $caption.TextWrapping = 'Wrap'
    $caption.Margin = [Windows.Thickness]::new(0,0,12,0)
    $valueText = [Windows.Controls.TextBlock]::new()
    $valueText.Text = $Reading
    $valueText.TextWrapping = 'Wrap'
    $tone = 'Ink'
    if ($Reading -match '^(Running|Default Device|Ready|Resolved |Connected to |Reply in )| -> Default Device$') { $tone = 'Good' }
    elseif ($Reading -match '^(Could not reach|No result for|Stopped|Under 10%)') { $tone = 'Alert' }
    elseif ($Reading -match '^(Driver not installed|Newer channel build|WinGet offer|Required by Windows|[0-9]+ available|Unavailable|Unknown|No reply|Skipped |Configured folder|Service unavailable)|partial scan|work offline enabled') { $tone = 'Attention' }
    $valueText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,$tone)
    [Windows.Controls.Grid]::SetColumn($valueText,1)
    [void]$panel.Children.Add($caption)
    [void]$panel.Children.Add($valueText)
    $line.Child = $panel
    $container = if ($PageName.EndsWith('List')) { $PageName } else { $PageName+'Rows' }
    [void]$ui[$container].Children.Add($line)
}
# Materialize only one page of controls, even on PCs with hundreds of devices.
$inventoryPages = @('Drivers','Software','Updates')
$state.Inventory = @{}
$state.Offset = @{}
function Show-Inventory([string]$Page,[int]$Offset) {
    $limit = 20
    $records = $state.Inventory[$Page]
    $term = $ui[$Page+'Search'].Text.Trim()
    if ($term) {
        $records = @($records | Where-Object {
            $_ -and ($_.Name.IndexOf($term,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                     $_.Info.IndexOf($term,[StringComparison]::OrdinalIgnoreCase) -ge 0)
        })
    }
    $ui[$Page+'List'].Children.Clear()
    $end = [Math]::Min([int]$records.Count,($Offset+$limit))
    $state.Offset[$Page] = $Offset
    $ui[$Page+'Prev'].IsEnabled = $Offset -gt 0
    $ui[$Page+'Next'].IsEnabled = $end -lt $records.Count
    $ui[$Page+'Count'].Text = if ($end) { "$($Offset+1)-$end of $($records.Count)" } else { 'No records to show' }
    for ($i=$Offset; $i -lt $end; $i++) {
        Add-Reading ($Page+'List') $records[$i].Name $records[$i].Info
    }
}
foreach ($area in $inventoryPages) {
    $ui[$area+'Settings'].Add_Click({ Show-Page 'Settings' })
    $ui[$area+'Search'].Add_TextChanged({ param($sender,$e) Show-Inventory ($sender.Name -replace 'Search$','') 0 })
    foreach ($direction in 'Prev','Next') {
        $ui[$area+$direction].Add_Click({
            param($sender,$e)
            $key = $sender.Name -replace '(Prev|Next)$',''
            $delta = if ($sender.Name.EndsWith('Next')) { 20 } else { -20 }
            Show-Inventory $key ($state.Offset[$key]+$delta)
        })
    }
}

function Show-PendingReadings {
    $queue = $state.Shared.Messages
    while ($queue.Count -gt 0) {
        $msg = $queue.Dequeue()
        Add-Reading $msg.Group $msg.Label $msg.Reading
        if ($state.Shared.Mode -eq 'Full' -and $msg.Label -in @('Estimated capacity retained','Storage reminder','Network tests','Internet TCP','Name resolution','Windows Audio','Print Spooler','Driver updates','App updates','System updates','Office suite')) {
            Add-Reading 'Overview' $msg.Label $msg.Reading
        }
    }
}
function Get-ReportFiles {
    if (!(Test-ReportRoot)) { return }
    $dirs = Get-ChildItem -LiteralPath $state.Root -Directory -Filter 'Report-*' -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^Report-\d{8}-\d{6}-\d{3}$' -and !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
      Sort-Object Name -Descending
    foreach ($dir in $dirs) {
        $entry = Get-Item -LiteralPath (Join-Path $dir.FullName 'Overview.html') -ErrorAction SilentlyContinue
        if ($entry -and !$entry.PSIsContainer -and $entry.Length -gt 0 -and !($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $entry }
    }
}
function Select-ScanFormat([string]$ScanName) {
    $dialogXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
 Title="Export report ZIP" Width="500" SizeToContent="Height" ResizeMode="NoResize"
 WindowStartupLocation="CenterOwner" ShowInTaskbar="False" FontFamily="Segoe UI"
 Background="{DynamicResource CanvasBrush}" Foreground="{DynamicResource Ink}">
 <StackPanel Margin="22">
  <TextBlock FontSize="21" FontWeight="SemiBold" Text="Export one scan"/>
  <TextBlock Name="ScanName" Foreground="{DynamicResource Accent}" Margin="0,5,0,14"/>
  <Border Style="{DynamicResource Card}"><StackPanel>
   <TextBlock Style="{DynamicResource Heading}" Text="For AI troubleshooting"/>
   <TextBlock Style="{DynamicResource Hint}" Text="Includes Report.txt and a filtered HTML copy. Omits inventory lists, network details, file paths and raw battery history. Review the device details before sharing."/>
   <Button Name="AiZip" Tag="AI" IsDefault="True" Content="Save AI report ZIP" Margin="0,13,0,0" Background="#5ADFCF" Foreground="#052B39"/>
  </StackPanel></Border>
  <Border Style="{DynamicResource Card}"><StackPanel>
   <TextBlock Style="{DynamicResource Heading}" Text="Original report files"/>
   <TextBlock Style="{DynamicResource Hint}" Text="Includes Overview.html and Battery.html when available. May reveal installed apps, devices, addresses, file paths and usage history."/>
   <Button Name="RawZip" Tag="Original" Content="Save original ZIP (private)" Margin="0,13,0,0"/>
  </StackPanel></Border>
  <DockPanel>
   <Button DockPanel.Dock="Right" IsCancel="True" Content="Cancel" Margin="12,0,0,0"/>
   <TextBlock Style="{DynamicResource Hint}" VerticalAlignment="Center" Text="Saved locally. ITAssist sends nothing."/>
  </DockPanel>
 </StackPanel>
</Window>
'@
    $picker = [Windows.Markup.XamlReader]::Parse($dialogXaml)
    $picker.Owner = $window
    $picker.Resources = $window.Resources
    $picker.FindName('ScanName').Text = $ScanName
    foreach ($btnName in 'AiZip','RawZip') {
        $picker.FindName($btnName).Add_Click({
            param($sender,$eventArgs)
            $parentDialog = [Windows.Window]::GetWindow($sender)
            $parentDialog.Tag = $sender.Tag
            $parentDialog.DialogResult = $true
        })
    }
    if ($picker.ShowDialog() -eq $true) { return $picker.Tag }
}
function Export-ScanZip([string]$ReportPath) {
    try {
        if ($state.Worker) { $ui.StatusText.Text = 'Finish the current scan before exporting.'; return }
        $entry = Get-ReportFiles | Where-Object { $_.FullName -eq $ReportPath } | Select-Object -First 1
        if (!$entry) { throw 'This scan is no longer available. Open Report history to refresh the list.' }
        $choice = Select-ScanFormat $entry.Directory.Name
        if ($choice -notin @('AI','Original')) { return }
        $fullMode = ($choice -eq 'Original')
        $save = [Microsoft.Win32.SaveFileDialog]::new()
        $save.Title = "Save $choice report ZIP"
        $save.Filter = 'ZIP archive (*.zip)|*.zip'
        $save.DefaultExt = '.zip'
        $save.AddExtension = $true
        $save.OverwritePrompt = $true
        $save.FileName = 'ITAssist-' + $choice + '-' + $entry.Directory.Name.Substring(7) + '.zip'
        $downloads = Join-Path $env:USERPROFILE 'Downloads'
        if ([IO.Directory]::Exists($downloads)) { $save.InitialDirectory = $downloads }
        if ($save.ShowDialog($window) -ne $true) { return }
        $dest = $save.FileName
        if ([IO.Path]::GetExtension($dest) -ne '.zip') { throw 'Choose a file ending in .zip.' }
        if ([IO.File]::Exists($dest)) { throw 'That name is already in use. Export again with a new name.' }
        Add-Type -AssemblyName System.IO.Compression
        if (!(Test-ReportRoot) -or ([IO.File]::GetAttributes($entry.DirectoryName) -band [IO.FileAttributes]::ReparsePoint)) { throw 'Report folder unavailable or linked.' }
        $entry.Refresh()
        if (!$entry.Exists -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $entry.Length -gt 8388608) { throw 'Invalid, linked or oversized overview.' }
        $overviewBytes = [IO.File]::ReadAllBytes($entry.FullName)
        [byte[]]$batteryBytes = @()
        if ($fullMode) {
            $batteryPath = Join-Path $entry.DirectoryName 'Battery.html'
            if ([IO.File]::Exists($batteryPath)) {
                $detailFile = [IO.FileInfo]::new($batteryPath)
                if (($detailFile.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $detailFile.Length -gt 67108864) { throw 'The battery report is linked or too large to include.' }
                $batteryBytes = [IO.File]::ReadAllBytes($batteryPath)
            }
        }
        # Assemble before writing. Never overwrite an earlier archive or pack a folder recursively.
        $memory = [IO.MemoryStream]::new()
        try {
            Write-ScanArchive $memory $entry.Directory.Name $overviewBytes $batteryBytes $fullMode
            $outputFile = [IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            try { $memory.WriteTo($outputFile) } finally { $outputFile.Dispose() }
        } finally { $memory.Dispose() }
        $ui.StatusText.Text = 'ZIP saved. Review before sharing. ' + $dest
    } catch {
        $ui.StatusText.Text = 'Export failed. ' + $_.Exception.Message
    }
}

function Update-History {
    $ui.HistoryRows.Children.Clear()
    $ui.ReportLocation.Text = $state.Root
    $files = @(Get-ReportFiles | Select-Object -First 51)
    if ($files.Count -gt 50) {
        $ui.ReportCount.Text = 'Showing the 50 most recent reports.'
        $files = $files[0..49]
    } elseif ($files.Count -eq 1) {
        $ui.ReportCount.Text = '1 report in this folder.'
    } else {
        $ui.ReportCount.Text = "$($files.Count) reports in this folder."
    }
    if (!$files.Count) { Add-Reading 'History' 'No reports yet' 'Start a scan to save your first report.'; return }
    foreach ($file in $files) {
        $btn = [Windows.Controls.Button]::new()
        $btn.Tag = $file.FullName
        $btn.ToolTip = $file.Directory.Name
        $btn.Margin = [Windows.Thickness]::new(0,3,0,4)
        try {
            $scanTime = [datetime]::ParseExact($file.Directory.Name.Substring(7),'yyyyMMdd-HHmmss-fff',[Globalization.CultureInfo]::InvariantCulture)
        } catch { $scanTime = $file.LastWriteTime }
        $btn.Content = $scanTime.ToString('dd MMM yyyy   HH:mm:ss') + '      Open report'
        $btn.Add_Click({
            param($sender,$eventArgs)
            try { Invoke-Item -LiteralPath $sender.Tag }
            catch { $ui.StatusText.Text = 'Unable to open this report.' }
        })
        $rowPanel = [Windows.Controls.DockPanel]::new()
        $exportButton = [Windows.Controls.Button]::new()
        $exportButton.Tag = $file.FullName
        $exportButton.Margin = [Windows.Thickness]::new(8,3,0,4)
        $exportButton.Content = 'Export ZIP'
        $exportButton.ToolTip = 'Export only this scan'
        $exportButton.Add_Click({ param($sender,$eventArgs) Export-ScanZip $sender.Tag })
        [Windows.Controls.DockPanel]::SetDock($exportButton,[Windows.Controls.Dock]::Right)
        [void]$rowPanel.Children.Add($exportButton)
        [void]$rowPanel.Children.Add($btn)
        [void]$ui.HistoryRows.Children.Add($rowPanel)
    }
}
function Show-Page([string]$PageName) {
    if ($state.Page -eq 'Repair' -and $PageName -ne 'Repair') { Reset-Plan }
    $state.Page = $PageName
    foreach ($pg in $pages) {
        $ui[$pg+'Page'].Visibility = if ($pg -eq $PageName) { 'Visible' } else { 'Collapsed' }
    }
    $ui.TitleText.Text = $ui[$PageName+'Nav'].Content
    $ui[$PageName+'Nav'].IsChecked = $true
    $ui.ResultsScroll.ScrollToTop()
    if ($PageName -eq 'History') { Update-History }
    Sync-Monitor
}

# Only this timer touches WPF controls. The background sampler never calls PowerShell.
$state.Sensor = $null
$state.History = [Collections.Generic.List[object]]::new()
$state.LastSample = $null
$state.PlotReady = $false
$state.RowsByMetric = @{}
function Initialize-Rankings {
    foreach ($metric in 'Cpu','Ram') {
        $list = $ui[$metric+'List']
        $state.RowsByMetric[$metric] = @()
        for ($i = 0; $i -lt 5; $i++) {
            $rowPanel = [Windows.Controls.DockPanel]::new()
            $rowPanel.Margin = [Windows.Thickness]::new(0,4,0,4)
            $amount = [Windows.Controls.TextBlock]::new()
            $amount.FontWeight = 'SemiBold'
            $amount.Margin = [Windows.Thickness]::new(5,0,0,0)
            [Windows.Controls.DockPanel]::SetDock($amount,'Right')
            $caption = [Windows.Controls.TextBlock]::new()
            $caption.TextTrimming = 'CharacterEllipsis'
            $caption.Text = [string][char]0x2014
            [void]$rowPanel.Children.Add($amount)
            [void]$rowPanel.Children.Add($caption)
            [void]$list.Children.Add($rowPanel)
            $state.RowsByMetric[$metric] += @{Caption=$caption; Value=$amount}
        }
    }
}
function Update-Rankings([string]$Metric, $Entries) {
    $rowsHere = $state.RowsByMetric[$Metric]
    for ($i = 0; $i -lt 5; $i++) {
        $row = $rowsHere[$i]
        if ($null -eq $Entries -or $i -ge $Entries.Length) {
            $row.Caption.Text = [string][char]0x2014
            $row.Caption.ToolTip = $null
            $row.Value.Text = ''
            continue
        }
        $entry = $Entries[$i]
        $row.Caption.Text = $entry.Name
        $row.Caption.ToolTip = "$($entry.Name)   PID $($entry.Id)"
        if ($Metric -eq 'Cpu') { $row.Value.Text = '{0:N1}%' -f $entry.Usage }
        else { $row.Value.Text = '{0:N1} MiB' -f ($entry.Bytes / 1048576) }
    }
}
function Draw-Trace([string]$Metric) {
    $points = [Windows.Media.PointCollection]::new()
    $endTime = $state.LastSample.Time
    $lastTime = $null
    $top = 0.0
    foreach ($sampleHere in $state.History) {
        $y = [double]$sampleHere.$Metric
        if ($y -lt 0) { $points.Clear(); $lastTime = $null; $top = 0.0; continue }
        if ($null -ne $lastTime -and ($sampleHere.Time - $lastTime) -gt 2.8 * $state.Period) {
            $points.Clear()
            $top = 0.0
        }
        $x = [math]::Max(0.0,360.0 - 6.0 * ($endTime - $sampleHere.Time))
        $points.Add([Windows.Point]::new($x,(102.0 - $y)))
        $top = [math]::Max($top,$y)
        $lastTime = $sampleHere.Time
    }
    $ui[$Metric+'Line'].Points = $points
    $dot = $ui[$Metric+'Dot']
    if ($points.Count) {
        $dot.Visibility = 'Visible'
        [Windows.Controls.Canvas]::SetTop($dot,($points[$points.Count-1].Y - 3.0))
        $ui[$Metric+'Peak'].Text = 'Peak {0:N0}%' -f $top
    } else {
        $dot.Visibility = 'Collapsed'
        $ui[$Metric+'Peak'].Text = 'No reading'
    }
}
function Sync-Monitor {
    if (!$state.Sensor) { return }
    $state.Period = [int]$ui.RefreshEvery.SelectedItem.Tag
    $enabled = ($state.Page -eq 'Overview' -and $ui.Live.IsChecked -and $window.WindowState -ne 'Minimized')
    $state.Sensor.Configure($enabled,($state.Period*1000))
    if (!$enabled) {
        $ui.LiveStamp.Text = 'Paused'
        $ui.PauseMonitor.Content = 'Resume'
        return
    }
    $ui.PauseMonitor.Content = 'Pause'
    $state.NextRead = [datetime]::MinValue
    $state.History.Clear()
    $state.LastSample = $null
    foreach ($name in 'Cpu','Ram') {
        $ui[$name+'Line'].Points = [Windows.Media.PointCollection]::new()
        $ui[$name+'Peak'].Text = 'Sampling...'
        $ui[$name+'Dot'].Visibility = 'Collapsed'
        $ui[$name+'Value'].Text = [string][char]0x2014
        $ui[$name+'Detail'].Text = 'Sampling...'
        $ui[$name+'Bar'].Value = 0
        Update-Rankings $name $null
    }
    $ui.LiveStamp.Text = "Starting  /  $($state.Period) s interval"
}
function Show-LiveSample {
    if (!$state.Sensor -or $state.Page -ne 'Overview' -or !$ui.Live.IsChecked) { return }
    if ($state.Sensor.Error) {
        $ui.LiveStamp.Text = 'Sampling interrupted. Pause and resume to retry.'
        $ui.LiveStamp.ToolTip = $state.Sensor.Error
        return
    }
    $reading = $state.Sensor.Latest
    if (!$reading -or $reading.Generation -ne $state.Sensor.Generation -or $reading -eq $state.LastSample) { return }
    $state.LastSample = $reading
    $state.History.Add($reading)
    while ($state.History.Count -gt 0 -and ($reading.Time - $state.History[0].Time) -gt 60.0) {
        $state.History.RemoveAt(0)
    }
    $ui.LiveStamp.Text = ('{0:HH:mm:ss}  /  {1} s interval' -f $reading.At,$state.Period)
    foreach ($metric in 'Cpu','Ram') {
        $number = $reading.$metric
        if ($number -ge 0) {
            $ui[$metric+'Value'].Text = '{0:N0}%' -f $number
            $ui[$metric+'Bar'].Value = $number
            if ($metric -eq 'Cpu') { $ui.CpuDetail.Text = $reading.Source }
            else { $ui.RamDetail.Text = '{0:N1} / {1:N1} GiB' -f ($reading.Used / 1073741824),($reading.Total / 1073741824) }
        } else {
            $ui[$metric+'Value'].Text = [string][char]0x2014
            $ui[$metric+'Bar'].Value = 0
            $ui[$metric+'Detail'].Text = 'Unavailable'
        }
        Draw-Trace $metric
    }
    Update-Rankings 'Cpu' $reading.ByCpu
    Update-Rankings 'Ram' $reading.ByRam
}
Initialize-Rankings
try {
    $state.Sensor = [ITAssist100.Sampler]::new()
} catch {
    $ui.LiveStamp.Text = 'Live charts unavailable on this system'
    $ui.LiveStamp.ToolTip = $_.Exception.Message
    $ui.PauseMonitor.IsEnabled = $false
    foreach ($metric in 'Cpu','Ram') {
        $ui[$metric+'Detail'].Text = 'Unavailable'
        $ui[$metric+'Peak'].Text = 'No reading'
    }
}

# Device identity is read once. Disk and battery use a separate slow probe.
$probeCode = {
    param($Initial)
    $ErrorActionPreference = 'SilentlyContinue'
    $info = @{}
    if ($Initial) {
        $info.Model = (Get-CimInstance -ClassName Win32_ComputerSystem -OperationTimeoutSec 4).Model
        $info.OsInfo = (Get-CimInstance -ClassName Win32_OperatingSystem -OperationTimeoutSec 4).Caption
        $info.Chip = (Get-CimInstance -ClassName Win32_Processor -OperationTimeoutSec 4 | Select-Object -First 1).Name
    }
    $drive = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -OperationTimeoutSec 4
    if ($drive.Size -gt 0 -and $null -ne $drive.FreeSpace) {
        $info.Disk = 100 * $drive.FreeSpace / $drive.Size
        $info.DiskDetail = '{0:N1} GiB free' -f ($drive.FreeSpace / 1073741824)
    }
    $bat = Get-CimInstance -ClassName Win32_Battery -OperationTimeoutSec 4 | Select-Object -First 1
    if ($null -ne $bat.EstimatedChargeRemaining -and $bat.EstimatedChargeRemaining -le 100) {
        $info.Charge = $bat.EstimatedChargeRemaining
        $info.ChargeDetail = 'Current level'
    }
    $info
}
$liveTimer = [Windows.Threading.DispatcherTimer]::new()
$liveTimer.Interval = [TimeSpan]::FromMilliseconds(200)
$state.Initial = $true
$liveTimer.Add_Tick({
    try { Show-LiveSample }
    catch { $ui.LiveStamp.Text = 'Monitor error. ' + $_.Exception.Message }
    try {
        if ($state.Probe) {
            if (!$state.ProbeJob.IsCompleted) { return }
            try {
                $batch = $state.Probe.EndInvoke($state.ProbeJob)
                $info = $batch[0]
                if ($null -eq $info) { throw 'No sensor data' }
                foreach ($field in 'Disk','Charge') {
                    $value = $info[$field]
                    if ($null -eq $value) {
                        $ui[$field+'Value'].Text = [string][char]0x2014
                        $ui[$field+'Detail'].Text = 'Unavailable'
                        $ui[$field+'Bar'].Value = 0
                    } else {
                        $percent = [math]::Round([double]$value)
                        $ui[$field+'Value'].Text = "$percent%"
                        $ui[$field+'Detail'].Text = $info[$field+'Detail']
                        $ui[$field+'Bar'].Value = $percent
                    }
                }
                if ($info.Model) { $ui.Machine.Text = $info.Model; $ui.Model.Text = $info.Model }
                if ($info.OsInfo) { $ui.OsInfo.Text = $info.OsInfo }
                if ($info.Chip) { $ui.Chip.Text = $info.Chip }
                $ui.Updated.Text = 'Device info at ' + (Get-Date -Format 'HH:mm:ss')
                $state.Initial = $false
            } finally {
                $state.Probe.Dispose()
                $state.Probe = $null
                $state.NextRead = (Get-Date).AddSeconds(30)
            }
        }
        if ($window.WindowState -eq 'Minimized' -or $state.Page -ne 'Overview' -or (!$ui.Live.IsChecked -and !$state.Initial) -or (Get-Date) -lt $state.NextRead) { return }
        $state.Probe = [PowerShell]::Create()
        [void]$state.Probe.AddScript($probeCode.ToString()).AddArgument($state.Initial)
        $state.ProbeJob = $state.Probe.BeginInvoke()
    } catch {
        if ($state.Probe) { $state.Probe.Dispose(); $state.Probe = $null }
        $ui.Updated.Text = 'Device info unavailable'
        $state.NextRead = (Get-Date).AddSeconds(30)
    }
})
function Start-Check([string]$Mode) {
    if ($state.Worker -or $state.ActiveRepair) { return }
    try { Initialize-ReportRoot } catch {
        $ui.StatusText.Text = 'Cannot use Reports. Move the package to a writable folder without links.'
        return
    }
    Reset-Plan
    Clear-Advice 'Reading this scan...'
    $state.Scanning = if ($Mode -eq 'Full') { @('System','Audio','Printers','Storage','Network','Drivers','Software','Updates') } else { @('Audio','Printers') }
    foreach ($pg in $state.Scanning) {
        $ui[$pg+'Rows'].Children.Clear()
        $ui[$pg+'Stamp'].Text = 'Scan in progress'
    }
    if ($Mode -eq 'Full') {
        $state.Inventory = @{}
        foreach ($pg in $inventoryPages) {
            $ui[$pg+'Search'].Clear()
            Show-Inventory $pg 0
        }
        $ui.OverviewRows.Children.Clear()
        $ui.OverviewHint.Text = 'Detailed readings appear on each page as they arrive.'
        Show-Page 'Overview'
    } elseif ($Mode -eq 'Compare' -or $state.Page -ne 'Printers') { Show-Page 'Audio' }
    $ui.ResultsScroll.ScrollToTop()
    $state.Shared = [hashtable]::Synchronized(@{
        Root=$state.Root
        Mode=$Mode
        Online=[bool]$ui.Online.IsChecked
        CheckWindows=[bool]$ui.CheckWindows.IsChecked
        CheckApps=[bool]$ui.CheckApps.IsChecked
        Inventory=@{}
        Paths=[bool]$ui.Paths.IsChecked
        Messages=[Collections.Queue]::Synchronized([Collections.Queue]::new())
        Status='Reading playback devices...'
        Waiting=$false
        Capture=$false
        Cancel=$false
        Report=$null
        Note=''
    })
    $ui.StatusText.Text = $state.Shared.Status
    Set-ScanBusy $true
    try {
        $state.Worker = [PowerShell]::Create()
        [void]$state.Worker.AddScript($engine.ToString()).AddArgument($state.Shared)
        $state.Job = $state.Worker.BeginInvoke()
        $timer.Start()
    } catch {
        if ($state.Worker) { $state.Worker.Dispose() }
        $state.Worker = $null
        $ui.StatusText.Text = "Could not start scan. " + $_.Exception.Message
        Mark-Incomplete
        Set-ScanBusy $false
    }
}
$timer.Add_Tick({
    try {
        $shared = $state.Shared
        Show-PendingReadings
        $ui.StatusText.Text = $shared.Status
        if ($shared.Waiting -and !$shared.Capture) {
            $ui.Capture.Visibility = 'Visible'
            $ui.Progress.Visibility = 'Collapsed'
        }
        if (!$state.Job.IsCompleted) { return }
        $timer.Stop()
        [void]$state.Worker.EndInvoke($state.Job)
        Show-PendingReadings
        if (!$shared.Report -or !(Test-Path -LiteralPath $shared.Report -PathType Leaf)) {
            throw 'The scan could not save its report. Check folder write access.'
        }
        $state.LastReport = $shared.Report
        $stamp = (Get-Date -Format 'HH:mm:ss')
        foreach ($pg in $state.Scanning) {
            $ui[$pg+'Stamp'].Text = "Last scan at $stamp"
        }
        if ($shared.Mode -eq 'Full') {
            $state.Inventory = $shared.Inventory
            foreach ($pg in $inventoryPages) { Show-Inventory $pg 0 }
            $ui.OverviewHint.Text = "Full scan at $stamp. Select a page for details."
        }
        $scopeName = switch ($shared.Mode) {
            'Full' { 'Full scan' }
            'Compare' { 'Earphone comparison' }
            default { 'Audio and printers' }
        }
        $state.Items = $shared.Insights
        $state.InsightStamp = "$scopeName at $stamp"
        Show-Advice
        if ($state.Page -eq 'History') { Update-History }

        $ui.StatusText.Text = 'Report saved at ' + (Get-Date -Format 'HH:mm:ss') + '. ' + $shared.Note
    } catch {
        $timer.Stop()
        $state.Shared.Cancel = $true
        Mark-Incomplete
        $ui.StatusText.Text = 'Scan stopped. ' + $_.Exception.Message
    } finally {
        if (!$timer.IsEnabled -and $state.Worker) {
            $state.Worker.Dispose()
            $state.Worker = $null
            $state.Job = $null
            Set-ScanBusy $false
        }
    }
})
foreach ($pg in $pages) {
    $ui[$pg+'Nav'].Add_Checked({
        param($sender,$eventArgs)
        $target = $sender.Name -replace 'Nav$',''
        if ($state.Page -ne $target) { Show-Page $target }
    })
}
# Each plan is built from fixed choices. Only a separate confirmation can run one.
$state.PlanData = $null
$state.ActiveRepair = $null
$state.Request = $null
$repairTimer = [Windows.Threading.DispatcherTimer]::new()
$repairTimer.Interval = [TimeSpan]::FromMilliseconds(500)
function Reset-Plan {
    $state.PlanData = $null
    $ui.Unlock.IsChecked = $false
    $ui.Apply.IsEnabled = $false
    $ui.Plan.Visibility = 'Collapsed'
}
function Get-Plan([string]$Choice) {
    $sys = [Environment]::SystemDirectory
    $allowed = $true
    $service = ''
    $target = ''
    switch ($Choice) {
        'Realtek' {
            $title = 'Restart the Realtek audio device'
            $impact = 'Sound and microphone input can stop briefly. End calls and recordings first. This does not reinstall drivers. Windows may ask for administrator approval.'
            $tool = Join-Path $sys 'pnputil.exe'
            $cards = @(Get-CimInstance -ClassName Win32_SoundDevice -OperationTimeoutSec 5 |
                Where-Object { $_.Name -match '^Realtek(\(R\))? Audio$' -and $_.PNPDeviceID -match '^(HDAUDIO|INTELAUDIO)\\[A-Za-z0-9_&.\\-]+$' })
            if ($cards.Count -ne 1) { throw 'A single supported Realtek audio controller could not be identified. No device will be restarted.' }
            $target = [string]$cards[0].PNPDeviceID
            $current = "$($cards[0].Name) / $($cards[0].Status)"
            $arguments = '/restart-device "' + $target + '"'
            $preview = 'pnputil.exe /restart-device (one Realtek audio controller)'
        }
        { $_ -in @('Sound','Print') } {
            if ($Choice -eq 'Sound') {
                $service = 'Audiosrv'
                $title = 'Restart Windows Audio'
                $impact = 'Audio stops briefly for all apps. End any call or recording first. Windows may ask for administrator approval.'
            } else {
                $service = 'Spooler'
                $title = 'Restart Print Spooler'
                $impact = 'Printing on this PC stops briefly. This does not clear the print queue. Windows may ask for administrator approval.'
            }
            $svc = Get-Service -Name $service -ErrorAction Stop
            $current = "$($svc.DisplayName) / $($svc.Status)"
            $target = $service
            if ($svc.Status -ne 'Running') {
                $allowed = $false
                $current += ' / Restart requires a running service.'
            } elseif (@($svc.DependentServices | Where-Object { $_.Status -ne 'Stopped' }).Count) {
                $allowed = $false
                $current += ' / Another service depends on it. Restart blocked.'
            } elseif ($service -eq 'Spooler') {
                $jobs = @(Get-CimInstance -ClassName Win32_PrintJob -Property JobId -OperationTimeoutSec 5)
                if ($jobs.Count) { $allowed = $false; $current += ' / Wait for visible print jobs to finish.' }
            }
            $tool = Join-Path $sys 'WindowsPowerShell\v1.0\powershell.exe'
            # Only fixed service names are used. Do not force dependent services to stop.
            $body = '$ErrorActionPreference = ''Stop''; try { $n = ''SERVICE''; if ((Get-Service -Name $n).Status -ne ''Running'') { exit 21 }; if ($n -eq ''Spooler'' -and @(Get-CimInstance -ClassName Win32_PrintJob -Property JobId -OperationTimeoutSec 5).Count -gt 0) { exit 22 }; Restart-Service -Name $n -ErrorAction Stop; if ((Get-Service -Name $n).Status -ne ''Running'') { exit 23 }; exit 0 } catch { exit 24 }'
            $arguments = '-NoLogo -NoProfile -NonInteractive -Command "' + $body.Replace('SERVICE',$service) + '"'
            $preview = "Restart-Service -Name $service"
        }
        'Dns' {
            $title = 'Clear the DNS resolver cache'
            $impact = 'Windows will request fresh name lookups. This does not change your DNS servers, Wi-Fi or router. Windows may ask for administrator approval.'
            $current = 'Local Windows DNS cache'
            $target = 'DNS'
            $tool = Join-Path $sys 'ipconfig.exe'
            $arguments = '/flushdns'
            $preview = 'ipconfig.exe /flushdns'
        }
        default { throw 'Unknown action.' }
    }
    if (!(Test-Path -LiteralPath $tool -PathType Leaf)) { throw 'Required Windows tool unavailable.' }
    return @{Choice=$Choice; Title=$title; Impact=$impact; Current=$current; Allowed=$allowed
        Tool=$tool; Arguments=$arguments; Preview=$preview; Target=$target; Service=$service}
}
function Write-SessionEvent([string]$Text) {
    $entry = (Get-Date -Format 'HH:mm:ss') + '   ' + $Text
    $ui.RepairResult.Text = $entry + [Environment]::NewLine + $ui.RepairResult.Text.Replace('No repairs requested.','')
    $ui.StatusText.Text = $Text
}
function Show-Plan([string]$Choice) {
    if ($state.Worker -or $state.ActiveRepair) { return }
    Reset-Plan
    try {
        $plan = Get-Plan $Choice
        $ui.PlanTitle.Text = $plan.Title
        $ui.PlanState.Text = $plan.Current
        $ui.PlanImpact.Text = $plan.Impact
        $ui.PlanCode.Text = $plan.Preview
        $ui.Unlock.IsEnabled = $plan.Allowed
        $ui.Plan.Visibility = 'Visible'
        $state.PlanData = $plan
        $ui.StatusText.Text = 'Preview only. No changes made.'
    } catch { $ui.StatusText.Text = 'Preview unavailable. ' + $_.Exception.Message }
}
function Start-ApprovedRepair {
    $plan = $state.PlanData
    if (!$plan -or !$plan.Allowed -or !$ui.Unlock.IsChecked -or $state.Worker -or $state.ActiveRepair) { return }
    Reset-Plan
    $question = $plan.Title + '?' + [Environment]::NewLine + [Environment]::NewLine + $plan.Impact + [Environment]::NewLine + [Environment]::NewLine + $plan.Preview
    $answer = [Windows.MessageBox]::Show($window,$question,'Confirm one repair',[Windows.MessageBoxButton]::YesNo,[Windows.MessageBoxImage]::Warning,[Windows.MessageBoxResult]::No)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { Write-SessionEvent 'Cancelled. No changes made.'; return }
    try {
        $fresh = Get-Plan $plan.Choice
        if (!$fresh.Allowed -or $fresh.Target -ne $plan.Target) { throw 'Target changed or busy. Preview again.' }
        $state.Request = $fresh
        $state.ActiveRepair = Start-Process -FilePath $fresh.Tool -ArgumentList $fresh.Arguments -WorkingDirectory ([Environment]::SystemDirectory) -Verb RunAs -PassThru -ErrorAction Stop
        Set-ScanBusy $true
        $ui.StatusText.Text = 'Waiting for Windows to finish...'
        $repairTimer.Start()
    } catch { Write-SessionEvent ('Repair did not start. ' + $_.Exception.Message) }
}
$repairTimer.Add_Tick({
    if (!$state.ActiveRepair.HasExited) { return }
    $repairTimer.Stop()
    try {
        $request = $state.Request
        $exitCode = $state.ActiveRepair.ExitCode
        if ($exitCode -eq 0) {
            if ($request.Service -and (Get-Service -Name $request.Service).Status -ne 'Running') { throw 'Service is not running. Check Windows Services.' }
            Write-SessionEvent ($request.Title + ' completed. Run a fresh scan and test the affected device or application.')
        } elseif ($exitCode -eq 3010 -and $request.Choice -eq 'Realtek') {
            Write-SessionEvent 'Windows reports that a PC restart is needed. ITAssist will not reboot your PC.'
        } else {
            Write-SessionEvent ($request.Title + " did not complete (code $exitCode). Check the device or service status.")
        }
    } catch { Write-SessionEvent ('Could not verify the result. ' + $_.Exception.Message) }
    finally {
        Clear-Advice 'Run a fresh scan after a repair attempt.'
        $state.ActiveRepair.Dispose()
        $state.ActiveRepair = $null
        $state.Request = $null
        Set-ScanBusy $false
    }
})
$ui.RealtekPreview.Add_Click({ Show-Plan 'Realtek' })
$ui.SoundPreview.Add_Click({ Show-Plan 'Sound' })
$ui.PrintPreview.Add_Click({ Show-Plan 'Print' })
$ui.DnsPreview.Add_Click({ Show-Plan 'Dns' })
$ui.Unlock.Add_Click({ $ui.Apply.IsEnabled = [bool]$ui.Unlock.IsChecked })
$ui.Dismiss.Add_Click({ Reset-Plan; $ui.StatusText.Text = 'Preview discarded. No changes made.' })
$ui.Apply.Add_Click({ Start-ApprovedRepair })

$state.Items = @()
$state.InsightStamp = 'Run a scan for local troubleshooting suggestions.'
$ui.OpenInsights.Add_Click({ Show-Page 'Insights' })
$ui.HideOK.Add_Click({ Show-Advice })
$ui.Shortcut.Add_Click({
    try {
        $ui.ShortcutStatus.Text = New-DesktopLink
        $ui.ShortcutStatus.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,'Good')
    } catch {
        $ui.ShortcutStatus.Text = 'Shortcut setup stopped. ' + $_.Exception.Message
        $ui.ShortcutStatus.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,'Attention')
    }
})
$ui.Light.Add_Click({ Set-Appearance })
$ui.Live.Add_Click({ Sync-Monitor })
$ui.PauseMonitor.Add_Click({
    $ui.Live.IsChecked = !$ui.Live.IsChecked
    Sync-Monitor
})
$ui.RefreshEvery.Add_SelectionChanged({ Sync-Monitor })
$window.Add_StateChanged({ Sync-Monitor })
$ui.AudioCheck.Add_Click({ Start-Check 'Devices' })
$ui.PrintersCheck.Add_Click({ Start-Check 'Devices' })
$ui.AudioCompare.Add_Click({ Start-Check 'Compare' })
$window.Add_Loaded({
    $recent = Get-ReportFiles | Select-Object -First 1
    if ($recent) { $state.LastReport = $recent.FullName; $ui.Report.IsEnabled = $true; $ui.ExportZip.IsEnabled = $true }
    Sync-Monitor
    $liveTimer.Start()
})

$ui.Full.Add_Click({ Start-Check 'Full' })
$ui.Devices.Add_Click({ Start-Check 'Devices' })
$ui.Compare.Add_Click({ Start-Check 'Compare' })
$ui.Capture.Add_Click({
    $ui.Capture.Visibility = 'Collapsed'
    $ui.Progress.Visibility = 'Visible'
    $state.Shared.Capture = $true
})
$ui.ExportZip.Add_Click({ Export-ScanZip $state.LastReport })
$ui.Report.Add_Click({
    try { Invoke-Item -LiteralPath $state.LastReport }
    catch { $ui.StatusText.Text = 'Could not open report. Check the reports folder.' }
})
$ui.Folder.Add_Click({
    try { Initialize-ReportRoot; Invoke-Item -LiteralPath $state.Root }
    catch { $ui.StatusText.Text = 'Could not open Reports. Check folder permissions.' }
})
$window.Add_Closing({
    param($sender,$eventArgs)
    if ($state.ActiveRepair) {
        $eventArgs.Cancel = $true
        $ui.StatusText.Text = 'Please wait for the current repair to finish before closing.'
        return
    }
    $repairTimer.Stop()
    $timer.Stop()
    $liveTimer.Stop()
    if ($state.Worker) { $state.Shared.Cancel = $true }
})
try { [void]$window.ShowDialog() }
finally {
    $liveTimer.Stop()
    if ($state.Sensor) { $state.Sensor.Dispose() }
    if ($state.Probe) { $state.Probe.Stop(); $state.Probe.Dispose() }
    $timer.Stop()
    if ($state.Worker) {
        $state.Shared.Cancel = $true
        $state.Worker.Stop()
        $state.Worker.Dispose()
    }
}
