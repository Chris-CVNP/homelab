#
# Script:   Rip-Disc.ps1   (shipped as Rip-Disc-v14-20261111.ps1)
# Author:   SteelByte
# Date:     2026-10-30, v5 2026-11-01, v6 to v8 2026-11-02, v9 to v11 2026-11-03, v12 2026-11-04, v13 2026-11-08, v14 2026-11-11
# Purpose:  Stage C on the desktop: the disc watcher and pop-up.
#           1. Waits for a video disc (BDMV or VIDEO_TS) in drive G:.
#           2. Scans it with MakeMKV (status window with running time).
#           3. Uploads the title list to VM 204 and waits for suggestions:
#              category, title, season, which titles to rip, episode numbers
#              and names.
#           4. If this disc looks already ripped (in Jellyfin, in VM 204's
#              queue or failed jobs, waiting on the desktop, or an unfinished
#              rip folder from an interrupted run) a warning comes first:
#              continue, continue and delete the unfinished rips, or eject.
#              Then the pop-up, already filled in. Rip starts the rip;
#              Cancel ejects the disc.
#           5. Rips the ticked titles to D:\Rips\<stamp> (progress window
#              with running time, MB written, MB/s and percent), ejects the
#              disc, and starts Send-Rip.ps1 in its own window, which sends
#              the files to VM 204 and deletes them only after VM 204
#              confirms size and SHA-256. Then waits for the next disc.
#              TV and cartoons (v5): if an episode cannot be read, its
#              partial file is deleted and the other episodes still rip and
#              are sent; a message names the missing episode(s). Movies and
#              kids: one bad title stops the rip and nothing is sent.
#              A rip that saved no files at all leaves no empty folder.
#              Windows (v5): the pop-up, progress window and messages open in
#              front once, then behave like normal windows: other programs
#              can go over them, they can be minimized, and each has a
#              taskbar button. Closing the progress window minimizes it.
#              Replace (v6): a Replace tick box next to Rip. When an episode
#              (or the movie) is already in Jellyfin, VM 204's suggestion
#              compares the library copy's running time with the disc and
#              TMDB and pre-ticks Replace when the library copy is much
#              shorter (a teaser ripped as an episode). Rip on a title that
#              is already in the library needs Replace ticked, so a
#              duplicate is never sent by accident. VM 204 then swaps the
#              library file and keeps the old one in .replaced on the R320.
#              Re-check (v7): a Disc box and a Re-check button. Correct the
#              category, title, season or disc number, click Re-check, and
#              VM 204 rebuilds the numbering, names, Replace ticks and notes
#              from those values (for discs whose name says too little).
#              Disc record (v8): each rip carries the disc number, the disc
#              name and every title's length with the episode it became,
#              so VM 204 can record the disc and number the next one from
#              it. A Blu-ray's own disc number and name are read from
#              BDMV\META\DL\bdmt_*.xml when the disc has that file.
#              Specials (v9): episode 0 marks a special (TMDB season 0);
#              VM 204 files it in the show's Season 00 folder by its name.
#              Several specials on one disc may all be 0.
#           Drive speed (v10): every disc that goes in, and again before
#              each title, the drive is asked for its maximum read speed
#              (IOCTL_CDROM_SET_SPEED: SET CD SPEED with read speed 0xFFFF,
#              and SET STREAMING asking 100000 KB/s over the whole disc,
#              not exact, so the drive picks its fastest supported speed).
#              Windows resets both when the disc is ejected. The result is
#              logged (SPEED: ...), and each RIPPED line now shows the
#              title's time and MB/s. To remove it: set $MaxSpeed = $false.
#           Crash-proof rips (v11): before each title the rip folder gets
#              rip-journal.json (the pop-up's choices, the disc's titles,
#              which episodes finished). If the watcher dies mid-rip, the
#              next start finds the journal: the partial file is deleted,
#              the finished episodes get their rip-meta.json and are sent
#              as usual, and a notice lists the episodes to rip again
#              (INTERRUPTED in the log). A movie, or a rip with nothing
#              finished, is cleaned up instead. An unexpected error in one
#              title is logged and that title counts as not read; the other
#              episodes still rip.
#           One MakeMKV at a time (v12): before finding the drive, before
#              the scan and before every title, running MakeMKV programs
#              are checked. A makemkvcon whose parent program is gone (left
#              behind when a watcher was stopped mid-scan) is killed and
#              logged (KILLED). Any other MakeMKV in use (the MakeMKV app, a
#              command typed in a window) is left alone: the watcher waits
#              up to 5 minutes for it (WAITING), then gives up on the disc
#              with a notice instead of starting a second one. Leftovers are
#              also cleared at start-up.
#           6. Every minute (and at start-up) any finished rip still on the
#              desktop that has no sender running gets a new sender: failed
#              sends, sends cut off by a reboot, leftovers. Retries every
#              30 minutes, 3 times; then a message, and the files stay.
#              Scan (v13): the scan window shows what MakeMKV is doing
#              (its own progress text, for example "Processing title sets")
#              with a percent and the progress bar, instead of only the
#              running time. Each title's own disc title number (MakeMKV
#              attribute 24) is sent to VM 204, which uses it to keep DVD
#              episodes in the disc's order and to rank copies.
#              Disc out (v14): while the pop-up is open the drive is checked
#              every second. If the disc is taken out, the pop-up closes by
#              itself (REMOVED in the log) without ejecting, and the next
#              disc that goes in gets a new scan and new suggestions. Before,
#              the pop-up stayed open with the old disc's details.
# Usage:    pwsh -File D:\Rips\Rip-Disc.ps1            (started at logon by Task Scheduler)
#           pwsh -File D:\Rips\Rip-Disc.ps1 -Once      (handle one disc, then exit)
#           pwsh -File Rip-Disc-v14-20261111.ps1 -SelfTest
#               tests the v5 to v14 changes with a stand-in for MakeMKV (no disc,
#               no VM 204, nothing in D:\Rips touched); exit 0 = all passed
#

param(
    [switch]$Once,
    [switch]$SelfTest
)

# ---------------- Variables ----------------
$Drive         = 'G:'
$MakeMkv       = 'C:\Program Files (x86)\MakeMKV\makemkvcon64.exe'
$RipRoot       = 'D:\Rips'
$SendScript    = 'D:\Rips\Send-Rip.ps1'
$VmHost        = '10.10.50.204'
$DropUser      = '****'
$Key           = "$env:USERPROFILE\.ssh\id_ed25519_****"
$LogFile       = 'D:\Rips\rip-disc.log'
$PollSeconds   = 5
$SuggestWait   = 90
$Categories    = [ordered]@{ 'Movies' = 'movies'; 'Kids' = 'kids'; 'Cartoons' = 'cartoons'; 'TV Shows' = 'tv' }
$SshOpts       = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15')
$SendState     = 'D:\Rips\send-state.json'
$ResumeEvery   = 60
$RetryMinutes  = 30
$MaxSends      = 3
$SeriesCats    = @('tv', 'cartoons')
$MaxSpeed      = $false         # v10: ask the drive for maximum read speed (tested 2026-11-03: no gain, off); $true turns it on
$SpeedKBps     = 100000         # SET STREAMING request (KB per second); above any drive, not exact
$DriveWait     = 300            # v12: seconds to wait for another MakeMKV to finish with the drive
$ScanStatusEvery = 1            # v13: seconds between scan window updates
$DiscCheckMs   = 1000           # v14: how often the open pop-up checks the disc is still in (ms)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------- Functions ----------------
function Write-Log([string]$Message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" | Tee-Object -FilePath $LogFile -Append | Out-Host
}

# v10: drive speed request through the Windows CD-ROM class driver.
$script:SpeedReady = $false
if ($MaxSpeed) {
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class SbCdSpeed {
    [StructLayout(LayoutKind.Sequential)]
    public struct SetSpeed { public int RequestType; public ushort ReadSpeed; public ushort WriteSpeed; public int RotationControl; }
    [StructLayout(LayoutKind.Sequential)]
    public struct SetStreaming {
        public int RequestType; public uint ReadSize; public uint ReadTime; public uint WriteSize; public uint WriteTime;
        public uint StartLba; public uint EndLba; public int RotationControl;
        public byte RestoreDefaults; public byte SetExact; public byte RandomAccess; public byte Persistent;
    }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, ref SetSpeed inBuf, int inSize, IntPtr outBuf, int outSize, out int returned, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, ref SetStreaming inBuf, int inSize, IntPtr outBuf, int outSize, out int returned, IntPtr ov);
    const uint IOCTL_CDROM_SET_SPEED = 0x00024060;   // CTL_CODE(0x0002, 0x018, METHOD_BUFFERED, FILE_READ_ACCESS)
    // Returns "ok" or the Windows error number for each request.
    public static string Max(string drive, uint endLba, uint kbps) {
        using (SafeFileHandle h = CreateFile(@"\\.\" + drive, 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
            if (h.IsInvalid) return "open failed (Windows error " + Marshal.GetLastWin32Error() + ")";
            int n;
            SetSpeed a = new SetSpeed { RequestType = 0, ReadSpeed = 0xFFFF, WriteSpeed = 0xFFFF, RotationControl = 0 };
            string r1 = DeviceIoControl(h, IOCTL_CDROM_SET_SPEED, ref a, Marshal.SizeOf(a), IntPtr.Zero, 0, out n, IntPtr.Zero) ? "ok" : "error " + Marshal.GetLastWin32Error();
            string r2 = "skipped (disc size unknown)";
            if (endLba > 0) {
                SetStreaming b = new SetStreaming { RequestType = 1, ReadSize = kbps, ReadTime = 1000, WriteSize = kbps, WriteTime = 1000,
                                                    StartLba = 0, EndLba = endLba, RotationControl = 0,
                                                    RestoreDefaults = 0, SetExact = 0, RandomAccess = 0, Persistent = 0 };
                r2 = DeviceIoControl(h, IOCTL_CDROM_SET_SPEED, ref b, Marshal.SizeOf(b), IntPtr.Zero, 0, out n, IntPtr.Zero) ? "ok" : "error " + Marshal.GetLastWin32Error();
            }
            return "SET CD SPEED " + r1 + ", SET STREAMING " + r2;
        }
    }
}
"@
        $script:SpeedReady = $true
    } catch {
        $script:SpeedReadyError = $_.Exception.Message
    }
}

# v10: ask the drive for its maximum read speed. -Quiet logs only failures.
function Set-DriveMaxSpeed([switch]$Quiet) {
    if (-not $MaxSpeed -or $SelfTest) { return }
    if (-not $script:SpeedReady) {
        if (-not $Quiet) { Write-Log "SPEED: not available ($script:SpeedReadyError)" }
        return
    }
    try {
        $size = [double](Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$Drive'" -ErrorAction Stop).Size
        $end = $(if ($size -gt 0) { [uint32]([math]::Floor($size / 2048) - 1) } else { [uint32]0 })
        $res = [SbCdSpeed]::Max($Drive, $end, [uint32]$SpeedKBps)
        if (-not $Quiet -or $res -notmatch 'SPEED ok, SET STREAMING ok') { Write-Log "SPEED: maximum read speed requested: $res" }
    } catch {
        Write-Log "SPEED: request failed: $($_.Exception.Message)"
    }
}

function Invoke-SftpBatch([string[]]$Lines) {
    $batch = New-TemporaryFile
    Set-Content -Path $batch -Value $Lines -Encoding ascii
    & sftp @SshOpts -b $batch.FullName "$DropUser@$VmHost" *> $null
    $code = $LASTEXITCODE
    Remove-Item $batch -Force
    return $code
}

function Test-VideoDisc {
    return ((Test-Path -LiteralPath "$Drive\BDMV") -or (Test-Path -LiteralPath "$Drive\VIDEO_TS"))
}

function Test-DiscPresent {
    return (Test-Path -LiteralPath "$Drive\")
}

function Invoke-Eject {
    try {
        (New-Object -ComObject Shell.Application).Namespace(17).ParseName($Drive).InvokeVerb('Eject')
    } catch {
        Write-Log "WARN: could not eject $Drive ($($_.Exception.Message))"
    }
}

function ConvertTo-Seconds([string]$Text) {
    $p = $Text.Split(':') | ForEach-Object { [int]$_ }
    if ($p.Count -eq 3) { return $p[0] * 3600 + $p[1] * 60 + $p[2] }
    if ($p.Count -eq 2) { return $p[0] * 60 + $p[1] }
    return 0
}

function Format-Length([int]$Seconds) {
    return '{0}:{1:D2}:{2:D2}' -f [int][math]::Floor($Seconds / 3600), [int][math]::Floor(($Seconds % 3600) / 60), ($Seconds % 60)
}

# Bring a window to the front once (the watcher runs hidden, so a new window
# could open behind everything), then let it behave like a normal window.
function Show-Front($Form) {
    $Form.WindowState = 'Normal'
    $Form.TopMost = $true
    $Form.Show(); $Form.Activate()
    $Form.TopMost = $false
    [System.Windows.Forms.Application]::DoEvents()
}

# Status window that stays responsive while work runs. It can be minimized
# and covered by other programs. Its X button minimizes it, because closing
# it in the middle of a rip would stop the watcher; only Close-Status closes it.
function New-StatusWindow([string]$Title) {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title; $f.Width = 560; $f.Height = 170
    $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedSingle'
    $f.ControlBox = $true; $f.MinimizeBox = $true; $f.MaximizeBox = $false; $f.ShowInTaskbar = $true
    $f.Add_FormClosing({
        param($sender, $e)
        if ($sender.Tag -eq 'close' -or $e.CloseReason -eq [System.Windows.Forms.CloseReason]::WindowsShutDown) { return }
        $e.Cancel = $true
        $sender.WindowState = 'Minimized'
    })
    $l = New-Object System.Windows.Forms.Label
    $l.Left = 15; $l.Top = 15; $l.Width = 520; $l.Height = 50; $l.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $b = New-Object System.Windows.Forms.ProgressBar
    $b.Left = 15; $b.Top = 75; $b.Width = 515; $b.Height = 25; $b.Maximum = 1000
    $f.Controls.Add($l); $f.Controls.Add($b)
    Show-Front $f
    return [pscustomobject]@{ Form = $f; Label = $l; Bar = $b }
}

function Close-Status($Status) {
    if ($Status -and $Status.Form -and -not $Status.Form.IsDisposed) {
        $Status.Form.Tag = 'close'
        $Status.Form.Close()
        $Status.Form.Dispose()
    }
}

function Set-Status($Status, [string]$Text, [double]$Fraction = -1) {
    if (-not $Status) { return }
    $Status.Label.Text = $Text
    if ($Fraction -ge 0) { $Status.Bar.Value = [int][math]::Min(1000, [math]::Max(0, $Fraction * 1000)) }
    [System.Windows.Forms.Application]::DoEvents()
}

function Get-DiscIndex {
    $index = $null
    & $MakeMkv -r info disc:9999 2>$null | ForEach-Object {
        if ($_ -match '^DRV:(\d+),\d+,\d+,\d+,"[^"]*","[^"]*","([^"]*)"') {
            if ($Matches[2].TrimEnd('\') -ieq $Drive) { $index = [int]$Matches[1] }
        }
    }
    return $index
}

# Blu-ray disc information file (BDMV\META\DL\bdmt_<language>.xml): disc name,
# its number in the set, and how many discs the set has. DVDs have no such file.
function ConvertFrom-Bdmt([string]$Text) {
    $get = { param($names) foreach ($n in $names) { if ($Text -match "<(?:\w+:)?$n>\s*([^<]+?)\s*</") { return $Matches[1] } }; return $null }
    $name = & $get @('name', 'title')
    $set = & $get @('setNumber', 'discNumber')
    $sets = & $get @('numSets', 'numberOfSets')
    if (-not ($name -or $set)) { return $null }
    $r = [ordered]@{ name = $name }
    if ($set -match '^\d+$') { $r.set_number = [int]$set }
    if ($sets -match '^\d+$') { $r.num_sets = [int]$sets }
    return $r
}

function Get-BdMeta {
    $dir = "$Drive\BDMV\META\DL"
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $f = @(Get-ChildItem -LiteralPath $dir -Filter 'bdmt_*.xml' -File -ErrorAction SilentlyContinue | Sort-Object { $_.Name -ne 'bdmt_eng.xml' }) | Select-Object -First 1
    if (-not $f) { return $null }
    try { return ConvertFrom-Bdmt (Get-Content -LiteralPath $f.FullName -Raw) } catch { return $null }
}

# Every title on the disc with its length and, if it was ripped, its episode.
function New-DiscTitles($Scan, $Items) {
    $ep = @{}
    foreach ($i in $Items) { if ($null -ne $i.id -and $i.episode) { $ep[[int]$i.id] = [int]$i.episode } }
    return @($Scan.titles | ForEach-Object { [ordered]@{ id = [int]$_.id; duration = [int]$_.duration; episode = $(if ($ep.ContainsKey([int]$_.id)) { $ep[[int]$_.id] } else { $null }) } })
}

function Format-ScanStatus([string]$Total, [string]$Current, [double]$Fraction, [TimeSpan]$Elapsed) {
    $what = @($Total, $Current | Where-Object { $_ }) | Select-Object -Unique
    $text = 'Scanning the disc with MakeMKV'
    if ($what) { $text += ': ' + ($what -join ' - ') }
    if ($Fraction -ge 0) { $text += ('  {0:0}%' -f ($Fraction * 100)) }
    return ($text + ('  {0:hh\:mm\:ss} elapsed' -f $Elapsed))
}

function Invoke-Scan([int]$Index, $Status) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $last = -$ScanStatusEvery
    $script:ScanTotal = ''; $script:ScanCurrent = ''; $script:ScanFraction = -1
    $lines = & $MakeMkv -r --progress=-same info "disc:$Index" | ForEach-Object {
        if ($_ -match '^PRG[VTC]:') {
            # v13: MakeMKV's own progress text and percent
            if ($_ -match '^PRGT:\d+,\d+,"(.*)"$') { $script:ScanTotal = $Matches[1] }
            elseif ($_ -match '^PRGC:\d+,\d+,"(.*)"$') { $script:ScanCurrent = $Matches[1] }
            elseif ($_ -match '^PRGV:(\d+),(\d+),(\d+)$' -and [int]$Matches[3] -gt 0) { $script:ScanFraction = [double]$Matches[2] / [double]$Matches[3] }
            if ($sw.Elapsed.TotalSeconds - $last -ge $ScanStatusEvery) {
                $last = $sw.Elapsed.TotalSeconds
                Set-Status $Status (Format-ScanStatus $script:ScanTotal $script:ScanCurrent $script:ScanFraction $sw.Elapsed) $script:ScanFraction
            }
        } else { $_ }
    }
    $disc = ''; $volume = ''; $titles = @{}
    foreach ($line in $lines) {
        if ($line -match '^CINFO:2,\d+,"(.*)"$') { $disc = $Matches[1] }
        elseif ($line -match '^CINFO:32,\d+,"(.*)"$') { $volume = $Matches[1] }
        elseif ($line -match '^TINFO:(\d+),(\d+),\d+,"(.*)"$') {
            $id = [int]$Matches[1]; $attr = [int]$Matches[2]; $val = $Matches[3]
            if (-not $titles.ContainsKey($id)) { $titles[$id] = @{ id = $id; duration = 0; source = ''; segments = ''; chapters = 0; size = 0; name = ''; orig = '' } }
            switch ($attr) {
                2  { $titles[$id].name = $val }
                8  { $titles[$id].chapters = [int]$val }
                9  { $titles[$id].duration = ConvertTo-Seconds $val }
                11 { $titles[$id].size = [long]$val }
                16 { $titles[$id].source = $val }
                24 { $titles[$id].orig = $val }
                26 { $titles[$id].segments = $val }
            }
        }
    }
    return [pscustomobject]@{
        disc_name = $(if ($disc) { $disc } else { $volume }); volume = $volume
        titles = @($titles.Keys | Sort-Object | ForEach-Object { [pscustomobject]$titles[$_] })
        elapsed = $sw.Elapsed
    }
}

# Episodes ripped on the desktop but not yet confirmed by VM 204.
function Get-Pending {
    $pending = @()
    Get-ChildItem -LiteralPath $RipRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $m = Join-Path $_.FullName 'rip-meta.json'
        if (Test-Path -LiteralPath $m) {
            $j = Get-Content -LiteralPath $m -Raw | ConvertFrom-Json
            $pending += [ordered]@{ category = $j.category; title = $j.title; season = $j.season; episodes = @($j.items | ForEach-Object { $_.episode })
                                    disc = $j.disc; disc_name = $j.disc_name; titles = $j.titles }
        }
    }
    return ,$pending
}

# The scan VM 204 analyses. With an override (from Re-check), VM 204 uses the
# category, title, season and disc typed in the pop-up instead of the disc name.
function New-ScanRequest($Scan, $Override = $null) {
    $req = [ordered]@{ disc_name = $Scan.disc_name; volume = $Scan.volume; titles = $Scan.titles; pending = (Get-Pending) }
    if ($Scan.PSObject.Properties['bd_meta'] -and $Scan.bd_meta) { $req.bd_meta = $Scan.bd_meta }
    if ($Override) { $req.override = $Override }
    return $req
}

function Get-Suggestions($Scan, $Status, $Override = $null) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $base = "scan-$stamp"
    $tmp = Join-Path $env:TEMP "$base.req"
    New-ScanRequest $Scan $Override | ConvertTo-Json -Depth 6 | Set-Content -Path $tmp -Encoding utf8
    $code = Invoke-SftpBatch @("put `"$($tmp.Replace('\','/'))`" /incoming/$base.req.part", "rename /incoming/$base.req.part /incoming/$base.req")
    Remove-Item $tmp -Force
    if ($code -ne 0) {
        Write-Log "WARN: could not upload the scan to VM 204, the pop-up will have no suggestions"
        return $null
    }
    $out = Join-Path $env:TEMP "$base.sug"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $SuggestWait) {
        Set-Status $Status ('Asking VM 204 for suggestions (TMDB, Jellyfin)...  {0:mm\:ss}' -f $sw.Elapsed)
        $null = Invoke-SftpBatch @("-get /results/$base.sug `"$($out.Replace('\','/'))`"")
        if (Test-Path $out) {
            $s = Get-Content -LiteralPath $out -Raw | ConvertFrom-Json
            Remove-Item $out -Force
            return $s
        }
        Start-Sleep -Seconds 2
    }
    Write-Log "WARN: no suggestions from VM 204 within $SuggestWait seconds"
    return $null
}

# Message box that waits for an answer. It opens in front once, then other
# programs can cover it; its taskbar button (under the message title) brings
# it back. The invisible owner window is what carries the taskbar button.
function Show-Message([string]$Text, [string]$Title, [string]$Buttons, [string]$Icon) {
    $owner = New-Object System.Windows.Forms.Form
    $owner.Text = $Title; $owner.ShowInTaskbar = $true; $owner.StartPosition = 'CenterScreen'
    $owner.Width = 1; $owner.Height = 1; $owner.Opacity = 0
    Show-Front $owner
    $r = [System.Windows.Forms.MessageBox]::Show($owner, $Text, $Title, $Buttons, $Icon)
    $owner.Close(); $owner.Dispose()
    return $r
}

# The PowerShell code for a message box shown by a separate process, so the
# watcher does not wait for OK. Quotes in the text are doubled for PowerShell.
function Get-NoticeCommand([string]$Text, [string]$Title, [string]$Icon) {
    $t = $Text.Replace("'", "''"); $h = $Title.Replace("'", "''")
    return @"
Add-Type -AssemblyName System.Windows.Forms
`$o = New-Object System.Windows.Forms.Form
`$o.Text = '$h'; `$o.ShowInTaskbar = `$true; `$o.StartPosition = 'CenterScreen'; `$o.Width = 1; `$o.Height = 1; `$o.Opacity = 0
`$o.TopMost = `$true; `$o.Show(); `$o.Activate(); `$o.TopMost = `$false
[void][System.Windows.Forms.MessageBox]::Show(`$o, '$t', '$h', 'OK', '$Icon')
`$o.Close()
"@
}

# Message box that does not hold up the watcher: the next disc can go in
# while it is still open.
function Show-Notice([string]$Text, [string]$Title, [string]$Icon) {
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-NoticeCommand $Text $Title $Icon)))
    Start-Process -FilePath 'pwsh' -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-EncodedCommand', $enc)
}

function ConvertTo-Norm([string]$Text) {
    return ($Text.ToLower() -replace '[^a-z0-9]', '')
}

# Rip folders on the desktop that look like this disc.
function Get-DesktopDupes($Scan, $Sug) {
    $want = ConvertTo-Norm $(if ($Sug -and $Sug.title) { [string]$Sug.title } else { [string]$Scan.disc_name })
    $list = @(); $unfinished = @()
    Get-ChildItem -LiteralPath $RipRoot -Directory -Filter 'rip-*' -ErrorAction SilentlyContinue | ForEach-Object {
        $metaFile = Join-Path $_.FullName 'rip-meta.json'
        if (Test-Path -LiteralPath $metaFile) {
            $j = Get-Content -LiteralPath $metaFile -Raw | ConvertFrom-Json
            if ((ConvertTo-Norm ([string]$j.title)) -eq $want) {
                $list += "$($_.Name): already ripped, waiting to be sent to VM 204"
            }
        } else {
            $prefix = [string]$Scan.disc_name + '_t'
            $mkvs = @(Get-ChildItem -LiteralPath $_.FullName -Filter *.mkv -File | Where-Object { $_.BaseName.StartsWith($prefix) })
            if ($mkvs.Count -gt 0) {
                $gb = ($mkvs | Measure-Object Length -Sum).Sum / 1GB
                $recent = ((Get-Date) - ($mkvs | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime).TotalMinutes -lt 2
                $list += ('{0}: an unfinished rip of this disc ({1:N1} GB, no details saved){2}' -f $_.Name, $gb, $(if ($recent) { ', still being written' } else { '' }))
                if (-not $recent) { $unfinished += $_.FullName }
            }
        }
    }
    return [pscustomobject]@{ List = $list; Unfinished = $unfinished }
}

# Returns $true to go on to the pop-up, $false to eject.
function Confirm-NotDuplicate($Scan, $Sug) {
    $items = @()
    if ($Sug -and $Sug.PSObject.Properties['already']) { $items += @($Sug.already) }
    $d = Get-DesktopDupes $Scan $Sug
    $items += $d.List
    if ($items.Count -eq 0) { return $true }
    $text = "This disc may already have been ripped:`n`n- " + ($items -join "`n- ") + "`n`n"
    Write-Log ("DUPLICATE?: " + ($items -join ' | '))
    if ($d.Unfinished.Count -gt 0) {
        $text += "Yes: continue, and delete the unfinished rip folder(s) listed above`nNo: continue, and keep them`nCancel: eject the disc"
        $r = Show-Message $text 'Already ripped?' 'YesNoCancel' 'Warning'
        if ($r -eq [System.Windows.Forms.DialogResult]::Cancel) { return $false }
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
            foreach ($u in $d.Unfinished) {
                Remove-Item -LiteralPath $u -Recurse -Force
                Write-Log "DELETED: unfinished rip folder $u"
            }
        }
        return $true
    }
    $text += "Yes: continue to the rip window`nNo: eject the disc"
    $r = Show-Message $text 'Already ripped?' 'YesNo' 'Warning'
    return ($r -eq [System.Windows.Forms.DialogResult]::Yes)
}

# Episode numbers of the ticked TV titles: a whole number, 0 for a special
# (several specials may all be 0), no two regular episodes the same.
function Get-EpisodeProblems($Rows) {
    $problems = @(); $eps = @()
    foreach ($r in $Rows) {
        $v = 0
        if (-not [int]::TryParse(([string]$r.text).Trim(), [ref]$v) -or $v -lt 0) { $problems += "Title $($r.id) needs an episode number (0 for a special)." }
        elseif ($v -gt 0) { $eps += $v }
    }
    if (($eps | Group-Object | Where-Object Count -gt 1)) { $problems += 'Two ticked titles have the same episode number.' }
    return $problems
}

# Replace checks for the ticked titles, against what VM 204 found in Jellyfin.
# Applies only while title, season and category are the ones VM 204 looked up.
function Get-ReplaceProblems($Choice, $Sug) {
    $problems = @()
    if (-not $Sug -or (ConvertTo-Norm ([string]$Choice.title)) -ne (ConvertTo-Norm ([string]$Sug.title)) -or $Choice.category -ne $Sug.category) { return }
    if ($Choice.category -in $SeriesCats) {
        if ([int]$Choice.season -ne [int]$Sug.season) { return }
        foreach ($r in $Choice.rows) {
            if ([int]$r.episode -eq 0) { continue }      # specials are not checked against the season
            $lib = $null
            if ($Sug.library_episodes) { $lib = $Sug.library_episodes.PSObject.Properties[[string]$r.episode] }
            if ($lib -and -not $r.replace) {
                $problems += "Title $($r.id): episode $($r.episode) is already in the library ($($lib.Value) min). Tick Replace to swap the library copy, or untick Rip."
            } elseif ($r.replace -and -not $lib) {
                $problems += "Title $($r.id): Replace is ticked, but episode $($r.episode) is not in the library."
            }
        }
    } else {
        $libMovie = $Sug.library_movie
        foreach ($r in $Choice.rows) {
            if ($libMovie -and -not $r.replace) {
                $problems += "Title $($r.id): '$($Choice.title)' is already in the library ($($libMovie.minutes) min). Tick Replace to swap the library copy, or untick Rip."
            } elseif ($r.replace -and -not $libMovie) {
                $problems += "Title $($r.id): Replace is ticked, but '$($Choice.title)' is not in the library."
            }
        }
        if ($libMovie -and @($Choice.rows).Count -gt 1 -and @($Choice.rows | Where-Object { $_.replace }).Count -gt 0) {
            $problems += 'Replace works on a movie ripped as one title; tick only the main feature.'
        }
    }
    return $problems
}

function Show-RipDialog($Scan, $Sug) {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Rip disc: ' + $Scan.disc_name
    $form.Width = 1000; $form.Height = 680; $form.StartPosition = 'CenterScreen'
    $form.MinimizeBox = $true; $form.ShowInTaskbar = $true
    # In front when it opens; after that other programs can cover it and it can be minimized.
    $form.Add_Shown({ $form.TopMost = $true; $form.Activate(); $form.TopMost = $false })
    $font = New-Object System.Drawing.Font('Segoe UI', 10)
    $form.Font = $font

    $y = 15
    $mk = {
        param($text, $x, $w)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text; $l.Left = $x; $l.Top = $y + 3; $l.Width = $w
        $form.Controls.Add($l)
    }
    & $mk 'Category' 15 80
    $cat = New-Object System.Windows.Forms.ComboBox
    $cat.DropDownStyle = 'DropDownList'; $cat.Left = 100; $cat.Top = $y; $cat.Width = 140
    $Categories.Keys | ForEach-Object { [void]$cat.Items.Add($_) }
    $form.Controls.Add($cat)
    & $mk 'Title' 260 45
    $title = New-Object System.Windows.Forms.TextBox
    $title.Left = 305; $title.Top = $y; $title.Width = 380
    $form.Controls.Add($title)
    & $mk 'Year' 700 40
    $year = New-Object System.Windows.Forms.TextBox
    $year.Left = 742; $year.Top = $y; $year.Width = 60
    $form.Controls.Add($year)
    & $mk 'Season' 815 55
    $season = New-Object System.Windows.Forms.NumericUpDown
    $season.Left = 872; $season.Top = $y; $season.Width = 60; $season.Minimum = 1; $season.Maximum = 99
    $form.Controls.Add($season)

    $y = 50
    $comp = New-Object System.Windows.Forms.CheckBox
    $comp.Text = 'Cartoon compilation (no seasons, numbered on from the last disc)'
    $comp.Left = 15; $comp.Top = $y; $comp.Width = 540
    $form.Controls.Add($comp)
    & $mk 'Disc' 560 40
    $discBox = New-Object System.Windows.Forms.NumericUpDown
    $discBox.Left = 602; $discBox.Top = $y; $discBox.Width = 60; $discBox.Minimum = 0; $discBox.Maximum = 99
    $form.Controls.Add($discBox)
    $recheck = New-Object System.Windows.Forms.Button
    $recheck.Text = 'Re-check with these details'; $recheck.Left = 690; $recheck.Top = $y - 3; $recheck.Width = 280; $recheck.Height = 30
    $form.Controls.Add($recheck)
    $state = @{ sug = $Sug }

    $notes = New-Object System.Windows.Forms.Label
    $notes.Left = 15; $notes.Top = 80; $notes.Width = 950; $notes.Height = 60
    $notes.ForeColor = [System.Drawing.Color]::DarkBlue
    $form.Controls.Add($notes)

    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Left = 15; $grid.Top = 145; $grid.Width = 955; $grid.Height = 420
    $grid.AllowUserToAddRows = $false; $grid.AllowUserToDeleteRows = $false; $grid.RowHeadersVisible = $false
    $grid.SelectionMode = 'FullRowSelect'
    $c = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn; $c.Name = 'Rip'; $c.HeaderText = 'Rip'; $c.Width = 45; [void]$grid.Columns.Add($c)
    $c = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn; $c.Name = 'Replace'; $c.HeaderText = 'Replace'; $c.Width = 65; [void]$grid.Columns.Add($c)
    foreach ($col in @(@('Id', 'Title', 50, $true), @('Length', 'Length', 80, $true), @('Source', 'Source', 110, $true),
                       @('Episode', 'Episode', 70, $false), @('EpName', 'Episode name', 240, $false), @('Note', 'Note', 285, $true))) {
        $t = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $t.Name = $col[0]; $t.HeaderText = $col[1]; $t.Width = $col[2]; $t.ReadOnly = $col[3]
        [void]$grid.Columns.Add($t)
    }
    $form.Controls.Add($grid)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Rip'; $ok.Left = 760; $ok.Top = 580; $ok.Width = 90; $ok.Height = 32
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel and eject'; $cancel.Left = 860; $cancel.Top = 580; $cancel.Width = 110; $cancel.Height = 32
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($ok); $form.Controls.Add($cancel)
    $form.AcceptButton = $ok; $form.CancelButton = $cancel

    # Fill in from the suggestions (or from the scan alone). Re-check runs it again.
    $fill = {
        param($S)
        $grid.Rows.Clear()
        $sugById = @{}
        if ($S -and $S.titles) { foreach ($t in $S.titles) { $sugById[[int]$t.id] = $t } }
        foreach ($t in $Scan.titles) {
            $x = $sugById[[int]$t.id]
            $sel = $false; $swap = $false; $ep = ''; $nm = ''; $note = ''
            if ($x) { $sel = [bool]$x.select; $swap = [bool]$x.replace; if ($x.episode) { $ep = [string]$x.episode }; $nm = [string]$x.name; $note = [string]$x.reason }
            [void]$grid.Rows.Add($sel, $swap, $t.id, (Format-Length $t.duration), $t.source, $ep, $nm, $note)
        }
        $catKey = 'Movies'
        if ($S -and $S.category) { $catKey = @($Categories.Keys | Where-Object { $Categories[$_] -eq $S.category })[0] }
        if (-not $catKey) { $catKey = 'Movies' }
        $cat.SelectedItem = $catKey
        $title.Text = $(if ($S -and $S.title) { $S.title } else { $Scan.disc_name })
        $year.Text = $(if ($S) { [string]$S.year } else { '' })
        $season.Value = $(if ($S -and $S.season) { [math]::Min(99, [math]::Max(1, [int]$S.season)) } else { 1 })
        $discBox.Value = $(if ($S -and $S.disc) { [math]::Min(99, [int]$S.disc) } else { 0 })
        $comp.Checked = [bool]($S -and $S.compilation)
        $n = @()
        if (-not $S) { $n += 'No suggestions from VM 204: fill in the details and tick the titles to rip.' }
        elseif ($S.error) { $n += [string]$S.error }
        if ($S -and $S.notes) { $n += @($S.notes) }
        $notes.Text = ($n -join "`n")
    }
    & $fill $Sug

    $recheck.Add_Click({
        $ov = [ordered]@{ category = $Categories[$cat.SelectedItem]; title = $title.Text.Trim(); season = [int]$season.Value
                          disc = [int]$discBox.Value; compilation = $comp.Checked }
        $recheck.Enabled = $false; $recheck.Text = 'Asking VM 204...'
        $notes.Text = 'Re-checking with: ' + $ov.title + ', season ' + $ov.season + ', disc ' + $ov.disc + ' ...'
        [System.Windows.Forms.Application]::DoEvents()
        $new = Get-Suggestions $Scan $null $ov
        if ($new) {
            $state.sug = $new
            & $fill $new
            & $sync
            Write-Log ("RECHECK: '{0}' season {1} disc {2} -> {3} title(s) to rip" -f $ov.title, $ov.season, $ov.disc, @($new.titles | Where-Object { $_.select }).Count)
        } else {
            $notes.Text = 'VM 204 did not answer the re-check; the details below are unchanged.'
        }
        $recheck.Text = 'Re-check with these details'; $recheck.Enabled = $true
    })

    $sync = {
        $isEp = $Categories[$cat.SelectedItem] -in @('tv', 'cartoons')
        $season.Enabled = $isEp -and -not $comp.Checked
        $comp.Enabled = ($Categories[$cat.SelectedItem] -eq 'cartoons')
        if (-not $comp.Enabled) { $comp.Checked = $false }
        if ($comp.Checked) { $season.Value = 1 }
        $grid.Columns['Episode'].Visible = $isEp
        $grid.Columns['EpName'].Visible = $isEp
    }
    $cat.Add_SelectedIndexChanged($sync)
    $comp.Add_CheckedChanged($sync)
    & $sync

    $form.Add_FormClosing({
        param($sender, $e)
        if ($form.DialogResult -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $grid.EndEdit()
        $problems = @()
        if (-not $title.Text.Trim()) { $problems += 'Title is empty.' }
        $picked = @($grid.Rows | Where-Object { $_.Cells['Rip'].Value -eq $true })
        if ($picked.Count -eq 0) { $problems += 'No titles are ticked.' }
        if ($Categories[$cat.SelectedItem] -in @('tv', 'cartoons')) {
            $problems += @(Get-EpisodeProblems @($picked | ForEach-Object { [pscustomobject]@{ id = $_.Cells['Id'].Value; text = [string]$_.Cells['Episode'].Value } }))
        }
        $check = [pscustomobject]@{ category = $Categories[$cat.SelectedItem]; title = $title.Text.Trim(); season = [int]$season.Value
                                    rows = @($picked | ForEach-Object { $epv = 0; [void][int]::TryParse([string]$_.Cells['Episode'].Value, [ref]$epv)
                                             [pscustomobject]@{ id = [int]$_.Cells['Id'].Value; episode = $epv; replace = ($_.Cells['Replace'].Value -eq $true) } }) }
        $problems += @(Get-ReplaceProblems $check $state.sug)
        if ($problems) {
            [void][System.Windows.Forms.MessageBox]::Show($form, ($problems -join "`n"), 'Check the details', 'OK', 'Warning')
            $e.Cancel = $true
        }
    })

    # v14: disc taken out while the pop-up is open: close it, so the next disc gets a new scan
    $script:DiscRemoved = $false
    $watch = New-Object System.Windows.Forms.Timer
    $watch.Interval = $DiscCheckMs
    $watch.Add_Tick({
        if (-not (Test-DiscPresent)) {
            $watch.Stop()
            $script:DiscRemoved = $true
            $form.DialogResult = [System.Windows.Forms.DialogResult]::Abort
            $form.Close()
        }
    })
    $form.Add_Shown({ $watch.Start() })
    $result = $form.ShowDialog()
    $watch.Stop(); $watch.Dispose()
    if ($result -ne [System.Windows.Forms.DialogResult]::OK) { $form.Dispose(); return $null }
    $rows = @()
    foreach ($r in $grid.Rows) {
        if ($r.Cells['Rip'].Value -eq $true) {
            $epNum = 0; [void][int]::TryParse([string]$r.Cells['Episode'].Value, [ref]$epNum)
            $rows += [pscustomobject]@{ id = [int]$r.Cells['Id'].Value; episode = $epNum; name = [string]$r.Cells['EpName'].Value
                                        replace = ($r.Cells['Replace'].Value -eq $true) }
        }
    }
    $choice = [pscustomobject]@{
        category = $Categories[$cat.SelectedItem]; title = $title.Text.Trim(); year = $year.Text.Trim()
        season = [int]$season.Value; compilation = $comp.Checked; tmdb_id = $(if ($state.sug) { $state.sug.tmdb_id } else { $null })
        disc = [int]$discBox.Value
        rows = $rows
    }
    $form.Dispose()
    return $choice
}

# Rips the ticked titles. Returns Items (ripped files) and Failed (titles that
# could not be read). TV and cartoons: a failed episode's partial file is
# deleted and the other episodes still rip. Movies and kids: the first failed
# title stops the rip, because a movie with a missing part is no use.
# v12: MakeMKV programs running now (makemkvcon and the MakeMKV app).
function Get-MakeMkvProcs {
    return @(Get-CimInstance Win32_Process -Filter "Name like 'makemkvcon%' OR Name = 'makemkv.exe'" -ErrorAction SilentlyContinue)
}

function Test-ProcessAlive([int]$Id) {
    return [bool](Get-Process -Id $Id -ErrorAction SilentlyContinue)
}

function Stop-Leftover([int]$Id) {
    Stop-Process -Id $Id -Force -ErrorAction SilentlyContinue
}

# v12: make sure no other MakeMKV is using the drive before starting one.
# Leftover makemkvcon whose parent is gone: killed. Anything else: waited
# for, up to $Seconds. Returns $true when the drive is free.
function Wait-DriveFree([string]$What, [int]$Seconds = $DriveWait) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $told = $false
    while ($true) {
        $busy = @()
        foreach ($p in Get-MakeMkvProcs) {
            $orphan = ($p.Name -like 'makemkvcon*') -and (($p.ParentProcessId -eq $PID) -or -not (Test-ProcessAlive ([int]$p.ParentProcessId)))
            if ($orphan) {
                Stop-Leftover ([int]$p.ProcessId)
                Write-Log ("KILLED: leftover MakeMKV (pid {0}, started {1}) whose parent program is gone, before {2}" -f $p.ProcessId, $p.CreationDate, $What)
            } else {
                $busy += $p
            }
        }
        if ($busy.Count -eq 0) { return $true }
        if (-not $told) {
            $told = $true
            Write-Log ("WAITING: another MakeMKV is using the drive (pid {0}: {1}) before {2}" -f (($busy | ForEach-Object { $_.ProcessId }) -join ', '), (($busy | ForEach-Object { $_.Name }) -join ', '), $What)
        }
        if ($sw.Elapsed.TotalSeconds -ge $Seconds) {
            Write-Log ("BUSY: the drive was still in use by MakeMKV pid {0} after {1} s; {2} not started" -f (($busy | ForEach-Object { $_.ProcessId }) -join ', '), $Seconds, $What)
            return $false
        }
        Start-Sleep -Seconds 5
    }
}

# v11: rip-meta.json contents for a finished (or recovered) rip.
function New-RipMeta($Choice, $Scan, $Items) {
    return [ordered]@{ category = $Choice.category; title = $Choice.title; year = $Choice.year; tmdb_id = $Choice.tmdb_id
                       season = $Choice.season; compilation = $Choice.compilation; items = @($Items)
                       disc = $(if ($Choice.disc) { $Choice.disc } else { $null }); disc_name = $Scan.disc_name
                       titles = (New-DiscTitles $Scan $Items) }
}

# v11: the rip journal, rewritten before and after every title.
function Save-RipJournal([string]$Dir, $Journal) {
    if (-not $Journal) { return }
    try {
        $tmp = Join-Path $Dir 'rip-journal.tmp'
        $Journal | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $tmp -Encoding utf8
        Move-Item -LiteralPath $tmp -Destination (Join-Path $Dir 'rip-journal.json') -Force
    } catch {
        Write-Log "WARN: could not write the rip journal in $Dir ($($_.Exception.Message))"
    }
}

# v11: at start-up, finish off rips a crashed watcher left behind.
function Resume-Interrupted([string]$Root = $RipRoot) {
    Get-ChildItem -LiteralPath $Root -Directory -Filter 'rip-*' -ErrorAction SilentlyContinue | ForEach-Object {
        $dir = $_.FullName
        $jf = Join-Path $dir 'rip-journal.json'
        if (-not (Test-Path -LiteralPath $jf)) { return }
        if (Test-Path -LiteralPath (Join-Path $dir 'rip-meta.json')) { Remove-Item -LiteralPath $jf -Force; return }
        try {
            $j = Get-Content -LiteralPath $jf -Raw | ConvertFrom-Json
            $items = @($j.items | Where-Object { $_ -and $_.file -and (Test-Path -LiteralPath (Join-Path $dir $_.file)) })
            $keep = @($items | ForEach-Object { $_.file })
            Get-ChildItem -LiteralPath $dir -Filter *.mkv -File | Where-Object { $_.Name -notin $keep } | ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force
                Write-Log "DELETED: partial file $($_.Name) (interrupted rip)"
            }
            $doneIds = @($items | ForEach-Object { [int]$_.id })
            $missingRows = @($j.choice.rows | Where-Object { [int]$_.id -notin $doneIds })
            $missing = Format-Failed $j.choice $missingRows
            $series = $j.choice.category -in $SeriesCats
            Write-Log ("INTERRUPTED: rip of '{0}' in {1} stopped after {2} of {3} title(s)" -f $j.choice.title, $dir, $items.Count, @($j.choice.rows).Count)
            if ($series -and $items.Count -gt 0) {
                $scan = [pscustomobject]@{ disc_name = $j.disc_name; titles = @($j.titles) }
                New-RipMeta $j.choice $scan $items | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $dir 'rip-meta.json') -Encoding utf8
                Remove-Item -LiteralPath $jf -Force
                Write-Log ("PARTIAL: {0} finished episode(s) will be sent; not ripped: {1}" -f $items.Count, ($missing -join ' | '))
                if ($missingRows.Count -gt 0) {
                    Show-Notice ("The rip of '$($j.choice.title)' season $($j.choice.season) was interrupted. $($items.Count) finished episode(s) are being sent to VM 204.`n`nNot ripped:`n- " +
                                 ($missing -join "`n- ") + "`n`nPut the disc back in to rip the missing episode(s). The pop-up unticks the episodes already ripped. See $LogFile.") 'Rip disc: rip interrupted' 'Warning'
                }
            } else {
                Remove-Item -LiteralPath $dir -Recurse -Force
                Write-Log "REMOVED: interrupted rip folder $dir (nothing usable kept)"
                Show-Notice ("The rip of '$($j.choice.title)' was interrupted and nothing usable was kept:`n`n- " + ($missing -join "`n- ") +
                             "`n`nPut the disc back in to rip it again. See $LogFile.") 'Rip disc: rip interrupted' 'Warning'
            }
        } catch {
            Write-Log "WARN: could not recover the interrupted rip in $dir ($($_.Exception.Message))"
        }
    }
}

function Invoke-Rip([int]$Index, $Choice, [string]$Dir, $Status, $Scan = $null) {
    $series = $Choice.category -in $SeriesCats
    $items = @(); $failed = @()
    $n = 0
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $journal = [ordered]@{ choice = $Choice; disc_name = $(if ($Scan) { $Scan.disc_name } else { '' })
                           titles = $(if ($Scan) { @($Scan.titles | ForEach-Object { [ordered]@{ id = [int]$_.id; duration = [int]$_.duration } }) } else { @() })
                           items = @(); current = $null }
    foreach ($row in $Choice.rows) {
        $n++
        $journal.current = $row.id; $journal.items = @($items)
        Save-RipJournal $Dir $journal
        $before = @(Get-ChildItem -LiteralPath $Dir -Filter *.mkv -File | ForEach-Object Name)
        try {
        if (-not (Wait-DriveFree "title $($row.id)")) { throw "another MakeMKV kept the drive busy" }
        Set-DriveMaxSpeed -Quiet
        $t0 = $sw.Elapsed.TotalSeconds; $last = 0; $copyOk = $false
        & $MakeMkv -r --progress=-same mkv "disc:$Index" $row.id $Dir | ForEach-Object {
            if ($_ -match '^PRGV:(\d+),(\d+),(\d+)') {
                if ($sw.Elapsed.TotalSeconds - $last -ge 1) {
                    $last = $sw.Elapsed.TotalSeconds
                    $frac = [double]$Matches[2] / [math]::Max(1, [double]$Matches[3])
                    $sz = [double](Get-ChildItem -LiteralPath $Dir -Filter *.mkv -File | Where-Object { $_.Name -notin $before } | Measure-Object Length -Sum).Sum
                    $rate = $sz / 1MB / [math]::Max(1, $sw.Elapsed.TotalSeconds - $t0)
                    $missing = $(if ($failed.Count) { "   ({0} could not be read)" -f $failed.Count } else { '' })
                    Set-Status $Status ("Ripping title {0} ({1} of {2}){7}`n{3:hh\:mm\:ss} elapsed   {4:N0} MB written   {5:N1} MB/s   {6:N0}%" -f $row.id, $n, $Choice.rows.Count, $sw.Elapsed, ($sz / 1MB), $rate, ($frac * 100), $missing) $frac
                }
            } elseif ($_ -match '^MSG:5036,') { $copyOk = $true }
            elseif ($_ -match '^MSG:(20\d\d|50(0[0-9]|10)),') { Write-Log "MakeMKV: $($_.Split('"')[1])" }
        }
        $new = @(Get-ChildItem -LiteralPath $Dir -Filter *.mkv -File | Where-Object { $_.Name -notin $before })
        if (-not $copyOk -or $new.Count -ne 1) {
            $what = $(if ($series) { "episode $($row.episode)" } else { "title $($row.id)" })
            Write-Log "ERROR: title $($row.id) ($what) did not rip cleanly (copy complete: $copyOk, new files: $($new.Count))"
            foreach ($f in $new) {
                Remove-Item -LiteralPath $f.FullName -Force
                Write-Log "DELETED: partial file $($f.Name)"
            }
            $failed += [pscustomobject]@{ id = $row.id; episode = $row.episode; name = $row.name }
            if (-not $series) { break }
            continue
        }
        $took = [math]::Max(1, $sw.Elapsed.TotalSeconds - $t0)
        Write-Log ("RIPPED: title {0} -> {1} ({2:N2} GB) in {3:hh\:mm\:ss}, {4:N1} MB/s" -f $row.id, $new[0].Name, ($new[0].Length / 1GB), [timespan]::FromSeconds($took), ($new[0].Length / 1MB / $took))
        $items += [ordered]@{ file = $new[0].Name; id = [int]$row.id; episode = $row.episode; name = $row.name; replace = [bool]$row.replace }
        } catch {
            # v11: an unexpected error in one title: log it, drop its partial file, carry on
            Write-Log "ERROR: title $($row.id) stopped with an unexpected error: $($_.Exception.Message)"
            Get-ChildItem -LiteralPath $Dir -Filter *.mkv -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin $before } | ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                Write-Log "DELETED: partial file $($_.Name)"
            }
            $failed += [pscustomobject]@{ id = $row.id; episode = $row.episode; name = $row.name }
            if (-not $series) { break }
        }
    }
    $journal.current = $null; $journal.items = @($items)
    Save-RipJournal $Dir $journal
    Write-Log ("RIPPED: {0} of {1} title(s) in {2:hh\:mm\:ss}, {3} could not be read" -f $items.Count, $Choice.rows.Count, $sw.Elapsed, $failed.Count)
    return [pscustomobject]@{ Items = $items; Failed = $failed }
}

# "Episode 7 (Name) from title 0" or "title 3", for messages.
function Format-Failed($Choice, $Failed) {
    return @($Failed | ForEach-Object {
        if ($Choice.category -in $SeriesCats) {
            $nm = $(if ($_.name) { " ($($_.name))" } else { '' })
            "Episode $($_.episode)$nm, disc title $($_.id)"
        } else { "Disc title $($_.id)" }
    })
}

function Get-SendState {
    $h = @{}
    if (Test-Path -LiteralPath $SendState) {
        try {
            (Get-Content -LiteralPath $SendState -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object {
                $h[$_.Name] = @{ attempts = [int]$_.Value.attempts; last = [datetime]$_.Value.last; notified = [bool]$_.Value.notified }
            }
        } catch { Write-Log "WARN: $SendState unreadable, starting a new one" }
    }
    return $h
}

function Save-SendState($State) {
    $State | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $SendState -Encoding utf8
}

function Test-SendRunning([string]$Dir) {
    $p = Get-Process -Name pwsh -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like '*Send-Rip.ps1*' -and $_.CommandLine -like "*$Dir*" }
    return [bool]$p
}

function Start-Send([string]$Dir) {
    $metaFile = Join-Path $Dir 'rip-meta.json'
    $state = Get-SendState
    $name = Split-Path $Dir -Leaf
    $prev = $state[$name]
    $state[$name] = @{ attempts = $(if ($prev) { $prev.attempts + 1 } else { 1 }); last = (Get-Date).ToString('o'); notified = $false }
    Save-SendState $state
    Start-Process -FilePath 'pwsh' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$SendScript`" -Folder `"$Dir`" -MetaFile `"$metaFile`""
    Write-Log "SENDING: $Dir (send attempt $($state[$name].attempts) of $MaxSends) started in its own window"
}

function Resume-Sends {
    $state = Get-SendState
    $changed = $false
    foreach ($k in @($state.Keys)) {
        if (-not (Test-Path -LiteralPath (Join-Path $RipRoot $k))) { $state.Remove($k); $changed = $true }
    }
    if ($changed) { Save-SendState $state }
    Get-ChildItem -LiteralPath $RipRoot -Directory -Filter 'rip-*' -ErrorAction SilentlyContinue | ForEach-Object {
        $dir = $_.FullName; $name = $_.Name
        if (-not (Test-Path -LiteralPath (Join-Path $dir 'rip-meta.json'))) { return }
        if (-not (Get-ChildItem -LiteralPath $dir -Filter *.mkv -File)) { return }
        if (Test-SendRunning $dir) { return }
        $st = $state[$name]
        if ($st -and $st.attempts -ge $MaxSends) {
            if (-not $st.notified) {
                $st.notified = $true; $state[$name] = $st; Save-SendState $state
                Write-Log "GAVE UP: $dir did not verify after $MaxSends sends; files kept"
                Show-Notice "$dir could not be sent to VM 204 after $MaxSends tries. The files are still on the desktop. See D:\Rips\send-rip.log." 'Rip not sent' 'Error'
            }
            return
        }
        if ($st -and ((Get-Date) - $st.last).TotalMinutes -lt $RetryMinutes) { return }
        Start-Send $dir
    }
}

function Invoke-Disc {
    $status = New-StatusWindow 'Disc found'
    try {
        Set-Status $status 'Finding the drive in MakeMKV...'
        if (-not (Wait-DriveFree 'the disc scan')) {
            Close-Status $status
            Show-Notice "Another MakeMKV program is still using the drive, so this disc was not scanned. Close MakeMKV (or wait for it to finish), then take the disc out and put it back in. See $LogFile." 'Rip disc: drive busy' 'Warning'
            return
        }
        $index = Get-DiscIndex
        if ($null -eq $index) { Write-Log "ERROR: MakeMKV does not list drive $Drive"; return }
        Set-DriveMaxSpeed
        $scan = Invoke-Scan $index $status
        $bd = Get-BdMeta
        if ($bd) { $scan | Add-Member -NotePropertyName bd_meta -NotePropertyValue $bd; Write-Log ("BLU-RAY INFO: '{0}' disc {1} of {2}" -f $bd.name, $bd.set_number, $bd.num_sets) }
        Write-Log ("SCAN: '{0}', {1} titles, {2:hh\:mm\:ss}" -f $scan.disc_name, $scan.titles.Count, $scan.elapsed)
        if ($scan.titles.Count -eq 0) {
            Close-Status $status
            [void](Show-Message 'MakeMKV found no titles on this disc. It will be ejected.' 'Rip disc' 'OK' 'Warning')
            Invoke-Eject; return
        }
        $sug = Get-Suggestions $scan $status
        $status.Form.Hide()
        if (-not (Confirm-NotDuplicate $scan $sug)) { Write-Log "SKIPPED: '$($scan.disc_name)' looked already ripped; ejected"; Invoke-Eject; return }
        $choice = Show-RipDialog $scan $sug
        if ((-not $choice) -and $script:DiscRemoved) {
            # v14: not ejected (the drive is already open or has the next disc); the watcher looks again
            Write-Log "REMOVED: '$($scan.disc_name)' was taken out while the pop-up was open; pop-up closed, the next disc gets a new scan"
            $script:handled = $false
            return
        }
        if (-not $choice) { Write-Log "CANCELLED: '$($scan.disc_name)' ejected"; Invoke-Eject; return }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $dir = Join-Path $RipRoot "rip-$stamp"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $status.Form.Text = 'Ripping ' + $choice.title
        Show-Front $status.Form
        $r = Invoke-Rip $index $choice $dir $status $scan
        Close-Status $status
        $series = $choice.category -in $SeriesCats
        $missing = Format-Failed $choice $r.Failed
        if ($r.Items.Count -eq 0 -or ($r.Failed.Count -gt 0 -and -not $series)) {
            Invoke-Eject
            Remove-Item -LiteralPath (Join-Path $dir 'rip-journal.json') -Force -ErrorAction SilentlyContinue
            $kept = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue)
            if ($kept.Count -eq 0) {
                Remove-Item -LiteralPath $dir -Recurse -Force
                Write-Log "REMOVED: empty rip folder $dir"
                $where = 'No files were kept.'
            } else { $where = "The parts that did rip are in $dir." }
            Show-Notice ("Nothing was sent. This could not be read from '$($choice.title)':`n`n- " + ($missing -join "`n- ") +
                         "`n`n$where Clean the disc and put it back in. See $LogFile.") 'Rip disc' 'Error'
            Write-Log "READY: nothing sent; the next disc can go in now"
            return
        }
        $meta = New-RipMeta $choice $scan $r.Items
        $metaFile = Join-Path $dir 'rip-meta.json'
        $meta | ConvertTo-Json -Depth 5 | Set-Content -Path $metaFile -Encoding utf8
        Remove-Item -LiteralPath (Join-Path $dir 'rip-journal.json') -Force -ErrorAction SilentlyContinue
        Invoke-Eject
        Start-Send $dir
        if ($r.Failed.Count -gt 0) {
            Write-Log ("PARTIAL: sending {0} of {1} episode(s); not read: {2}" -f $r.Items.Count, $choice.rows.Count, ($missing -join ' | '))
            Show-Notice ("'$($choice.title)' season $($choice.season): $($r.Items.Count) of $($choice.rows.Count) episodes ripped and are being sent to VM 204.`n`nCould not be read:`n- " +
                         ($missing -join "`n- ") + "`n`nClean the disc and put it back in to rip the missing episode(s). The pop-up unticks the episodes already ripped; check the episode number before you click Rip. See $LogFile.") 'Rip disc: episodes missing' 'Warning'
        }
        Write-Log "READY: the next disc can go in now"
    } catch {
        Write-Log "ERROR: $($_.Exception.Message)"
    } finally {
        Close-Status $status
    }
}

# ---------------- Self-test (-SelfTest) ----------------
# Runs Invoke-Rip against a stand-in for makemkvcon that writes small fake
# .mkv files and fails the titles it is told to fail (leaving a partial file,
# as a read error can). Uses a folder in %TEMP%; the real log and D:\Rips are
# not touched. Then checks the window changes without needing any clicks.
if ($SelfTest) {
    $LogFile = Join-Path $env:TEMP 'rip-disc-selftest.log'
    $script:FailIds = @(); $script:ThrowIds = @(); $script:Calls = 0
    $script:Notices = @()
    function Show-Notice([string]$Text, [string]$Title, [string]$Icon) { $script:Notices += $Text }
    # v12: stand-ins for the process list, the parent check and the kill
    $script:FakeProcs = @(); $script:AliveIds = @(); $script:Killed = @()
    function Get-MakeMkvProcs { return @($script:FakeProcs | Where-Object { $_.ProcessId -notin $script:Killed }) }
    function Test-ProcessAlive([int]$Id) { return ($Id -in $script:AliveIds) }
    function Stop-Leftover([int]$Id) { $script:Killed += $Id }
    $MakeMkv = {
        $id = [int]$args[-2]; $dir = [string]$args[-1]
        $script:Calls++
        if ($id -in $script:ThrowIds) { Set-Content -LiteralPath (Join-Path $dir ('Fake Disc_t{0:D2}.mkv' -f $id)) -Value 'partial'; throw "self-test crash in title $id" }
        $file = Join-Path $dir ('Fake Disc_t{0:D2}.mkv' -f $id)
        'PRGV:0,0,1000'
        Set-Content -LiteralPath $file -Value ('x' * 2048)
        'PRGV:0,1000,1000'
        if ($id -in $script:FailIds) {
            "MSG:2003,0,3,""Error 'self-test read error' occurred while reading title $id"",""x"""
            'MSG:5004,0,0,"0 titles saved, 1 failed","x"'
        } else {
            'MSG:5036,0,1,"Copy complete. 1 titles saved.","x"'
        }
    }
    $pass = 0; $fail = 0
    function Check([string]$Name, [bool]$Ok) {
        if ($Ok) { Write-Host "PASS: $Name"; $script:pass++ } else { Write-Host "FAIL: $Name"; $script:fail++ }
    }
    function New-TestDir {
        $d = Join-Path $env:TEMP ('rip-selftest-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $d | Out-Null
        return $d
    }
    $rows = @(1, 2, 3) | ForEach-Object { [pscustomobject]@{ id = $_; episode = $_ + 6; name = "Ep $_" } }

    # 1. TV: middle episode fails, the other two still rip, partial file deleted.
    $d = New-TestDir; $script:FailIds = @(2); $script:Calls = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'tv'; rows = $rows }) $d $null
    $files = @(Get-ChildItem -LiteralPath $d -Filter *.mkv | ForEach-Object Name | Sort-Object)
    Check 'v10: drive speed request off, or its code compiled' ((-not $MaxSpeed) -or ($script:SpeedReady -eq $true))
    Check 'v10: RIPPED line shows time and MB/s' ((@(Get-Content -LiteralPath $LogFile) -match 'RIPPED: title 1 -> .+ GB\) in \d\d:\d\d:\d\d, [\d.,]+ MB/s').Count -ge 1)
    Check 'TV: all 3 titles tried' ($script:Calls -eq 3)
    Check 'TV: titles 1 and 3 ripped' (($r.Items.Count -eq 2) -and ((@($r.Items | ForEach-Object { $_.episode }) -join ',') -eq '7,9'))
    Check 'TV: title 2 reported as failed' (($r.Failed.Count -eq 1) -and ($r.Failed[0].id -eq 2))
    Check 'TV: partial file of title 2 deleted' (($files -join ',') -eq 'Fake Disc_t01.mkv,Fake Disc_t03.mkv')
    $msg = Format-Failed ([pscustomobject]@{ category = 'tv' }) $r.Failed
    Check 'TV: message names the episode' ((@($msg) -join '') -eq 'Episode 8 (Ep 2), disc title 2')
    Remove-Item -LiteralPath $d -Recurse -Force

    # 2. Cartoons count as a series too.
    $d = New-TestDir; $script:FailIds = @(1); $script:Calls = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'cartoons'; rows = $rows }) $d $null
    Check 'Cartoons: first fails, other 2 still rip' (($script:Calls -eq 3) -and ($r.Items.Count -eq 2) -and ($r.Failed.Count -eq 1))
    Remove-Item -LiteralPath $d -Recurse -Force

    # 3. Movie: first failure stops the rip.
    $d = New-TestDir; $script:FailIds = @(1); $script:Calls = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'movies'; rows = @($rows[0], $rows[1]) }) $d $null
    Check 'Movie: stops at the failed title' (($script:Calls -eq 1) -and ($r.Items.Count -eq 0) -and ($r.Failed.Count -eq 1))
    Check 'Movie: partial file deleted' (@(Get-ChildItem -LiteralPath $d -Filter *.mkv).Count -eq 0)
    Remove-Item -LiteralPath $d -Recurse -Force

    # 4. Every episode fails: nothing ripped.
    $d = New-TestDir; $script:FailIds = @(1, 2, 3); $script:Calls = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'tv'; rows = $rows }) $d $null
    Check 'TV all bad: 3 tried, 0 ripped, 3 failed' (($script:Calls -eq 3) -and ($r.Items.Count -eq 0) -and ($r.Failed.Count -eq 3))
    Remove-Item -LiteralPath $d -Recurse -Force

    # 5. A clean disc still works as before.
    $d = New-TestDir; $script:FailIds = @(); $script:Calls = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'tv'; rows = $rows }) $d $null
    Check 'Clean disc: 3 of 3 ripped, none failed' (($r.Items.Count -eq 3) -and ($r.Failed.Count -eq 0))
    Remove-Item -LiteralPath $d -Recurse -Force

    # 6a. v6: the Replace tick travels with the ripped item.
    $d = New-TestDir; $script:FailIds = @(); $script:Calls = 0
    $rrows = @([pscustomobject]@{ id = 1; episode = 5; name = 'Five'; replace = $true }, [pscustomobject]@{ id = 2; episode = 6; name = 'Six'; replace = $false })
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'tv'; rows = $rrows }) $d $null
    Check 'Replace: item for episode 5 carries replace = true, episode 6 false' (($r.Items[0].replace -eq $true) -and ($r.Items[1].replace -eq $false))
    Remove-Item -LiteralPath $d -Recurse -Force

    # 6b. v6: Replace checks against the library list VM 204 sent.
    $sug = '{"category":"tv","title":"House of the Dragon","season":1,"library_episodes":{"1":"66","5":"15"},"library_movie":null}' | ConvertFrom-Json
    $mk = { param($ep, $rp) [pscustomobject]@{ id = $ep; episode = $ep; replace = $rp } }
    $tv = { param($rows) [pscustomobject]@{ category = 'tv'; title = 'House of the Dragon'; season = 1; rows = $rows } }
    Check 'Replace: E05 in library, Replace ticked: allowed' (@(Get-ReplaceProblems (& $tv @((& $mk 5 $true), (& $mk 6 $false))) $sug).Count -eq 0)
    Check 'Replace: E05 in library, Replace not ticked: stopped' (@(Get-ReplaceProblems (& $tv @((& $mk 5 $false))) $sug).Count -eq 1)
    Check 'Replace: Replace ticked on E06, not in library: stopped' (@(Get-ReplaceProblems (& $tv @((& $mk 6 $true))) $sug).Count -eq 1)
    Check 'Replace: title changed in the pop-up: no library check' (@(Get-ReplaceProblems ([pscustomobject]@{ category = 'tv'; title = 'Other Show'; season = 1; rows = @((& $mk 5 $false)) }) $sug).Count -eq 0)
    $msug = '{"category":"movies","title":"Shelter","season":1,"library_episodes":{},"library_movie":{"minutes":"30"}}' | ConvertFrom-Json
    $mv = { param($rows) [pscustomobject]@{ category = 'movies'; title = 'Shelter'; season = 1; rows = $rows } }
    Check 'Replace: movie in library, Replace ticked: allowed' (@(Get-ReplaceProblems (& $mv @((& $mk 0 $true))) $msug).Count -eq 0)
    Check 'Replace: movie in library, Replace not ticked: stopped' (@(Get-ReplaceProblems (& $mv @((& $mk 0 $false))) $msug).Count -eq 1)

    # 6c. v7: Re-check sends the typed details as an override; a normal scan does not.
    $fscan = [pscustomobject]@{ disc_name = 'DISC_3'; volume = 'DISC_3'; titles = @() }
    $plain = New-ScanRequest $fscan | ConvertTo-Json -Depth 6 -Compress
    $ovr = New-ScanRequest $fscan ([ordered]@{ category = 'tv'; title = 'Yellowstone'; season = 3; disc = 3; compilation = $false }) | ConvertTo-Json -Depth 6 -Compress
    Check 'Re-check: normal scan has no override' (-not ($plain -match '"override"'))
    Check 'Re-check: override carries title, season and disc' (($ovr -match '"override":\{"category":"tv","title":"Yellowstone","season":3,"disc":3'))

    # 6d. v8: Blu-ray disc information and the disc record.
    $bdx = '<?xml version="1.0"?><disclib xmlns:di="urn:BDA:bdmv;discinfo"><di:discinfo><di:title><di:name>YELLOWSTONE SEASON 3</di:name><di:numSets>4</di:numSets><di:setNumber>2</di:setNumber></di:title></di:discinfo></disclib>'
    $bdm = ConvertFrom-Bdmt $bdx
    Check 'Disc record: Blu-ray disc file gives name, disc 2 of 4' (($bdm.name -eq 'YELLOWSTONE SEASON 3') -and ($bdm.set_number -eq 2) -and ($bdm.num_sets -eq 4))
    Check 'Disc record: no Blu-ray disc file details, no result' ($null -eq (ConvertFrom-Bdmt '<x>nothing</x>'))
    $dscan = [pscustomobject]@{ titles = @([pscustomobject]@{ id = 0; duration = 497 }, [pscustomobject]@{ id = 1; duration = 2855 }, [pscustomobject]@{ id = 2; duration = 2490 }) }
    $dt = New-DiscTitles $dscan @([ordered]@{ file = 'x_t01.mkv'; id = 1; episode = 10; name = 'The World Is Purple'; replace = $false })
    Check 'Disc record: every title listed, title 1 = E10, others none' (($dt.Count -eq 3) -and ($dt[1].episode -eq 10) -and ($null -eq $dt[0].episode) -and ($null -eq $dt[2].episode) -and ($dt[2].duration -eq 2490))

    # 6e. v9: episode 0 is a special.
    $er = { param($pairs) @($pairs | ForEach-Object { [pscustomobject]@{ id = $_[0]; text = $_[1] } }) }
    Check 'Specials: episode 0 is accepted' (@(Get-EpisodeProblems (& $er @(,@(1, '0')))).Count -eq 0)
    Check 'Specials: two specials both 0 are accepted' (@(Get-EpisodeProblems (& $er @(@(1, '0'), @(6, '0'), @(2, '1')))).Count -eq 0)
    Check 'Specials: empty or negative episode is stopped' (@(Get-EpisodeProblems (& $er @(@(1, ''), @(2, '-1')))).Count -eq 2)
    Check 'Specials: two regular episodes the same is stopped' (@(Get-EpisodeProblems (& $er @(@(2, '3'), @(3, '3')))).Count -eq 1)
    Check 'Specials: a special is not checked against the season library' (@(Get-ReplaceProblems (& $tv @((& $mk 0 $false))) $sug).Count -eq 0)

    # 6f. v11: an error inside one title does not stop the others.
    $d = New-TestDir; $script:FailIds = @(); $script:ThrowIds = @(2); $script:Calls = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'tv'; rows = $rows }) $d $null
    $files = @(Get-ChildItem -LiteralPath $d -Filter *.mkv | ForEach-Object Name | Sort-Object)
    Check 'v11: error in title 2: titles 1 and 3 still rip' (($script:Calls -eq 3) -and ($r.Items.Count -eq 2) -and ($r.Failed.Count -eq 1) -and ($r.Failed[0].id -eq 2))
    Check 'v11: error in title 2: its partial file deleted' (($files -join ',') -eq 'Fake Disc_t01.mkv,Fake Disc_t03.mkv')
    $jr = Get-Content -LiteralPath (Join-Path $d 'rip-journal.json') -Raw | ConvertFrom-Json
    Check 'v11: journal lists the 2 finished episodes' ((@($jr.items).Count -eq 2) -and ($null -eq $jr.current))
    $script:ThrowIds = @()
    Remove-Item -LiteralPath $d -Recurse -Force

    # 6g. v11: a crashed rip is recovered at start-up.
    $root = New-TestDir; $d = Join-Path $root 'rip-20990101-000000'; New-Item -ItemType Directory -Path $d | Out-Null
    Set-Content -LiteralPath (Join-Path $d 'Fake Disc_t01.mkv') -Value ('x' * 2048)
    Set-Content -LiteralPath (Join-Path $d 'Fake Disc_t02.mkv') -Value 'partial'
    $jc = [ordered]@{ choice = [ordered]@{ category = 'tv'; title = 'Test Show'; year = ''; tmdb_id = 5; season = 2; compilation = $false; disc = 1; rows = @($rows) }
                      disc_name = 'TEST_S2_D1'; titles = @([ordered]@{ id = 1; duration = 2600 }, [ordered]@{ id = 2; duration = 2610 }, [ordered]@{ id = 3; duration = 2590 })
                      items = @([ordered]@{ file = 'Fake Disc_t01.mkv'; id = 1; episode = 7; name = 'Ep 1'; replace = $false }); current = 2 }
    Save-RipJournal $d $jc
    $script:Notices = @()
    Resume-Interrupted $root
    $meta = $(if (Test-Path -LiteralPath (Join-Path $d 'rip-meta.json')) { Get-Content -LiteralPath (Join-Path $d 'rip-meta.json') -Raw | ConvertFrom-Json } else { $null })
    Check 'v11: interrupted rip: rip-meta.json written for the finished episode' ($meta -and (@($meta.items).Count -eq 1) -and ($meta.items[0].episode -eq 7) -and ($meta.title -eq 'Test Show') -and ($meta.disc -eq 1))
    Check 'v11: interrupted rip: disc record lists all 3 titles, title 1 = E7' ($meta -and (@($meta.titles).Count -eq 3) -and ($meta.titles[0].episode -eq 7))
    Check 'v11: interrupted rip: partial file deleted, journal removed' ((-not (Test-Path -LiteralPath (Join-Path $d 'Fake Disc_t02.mkv'))) -and (-not (Test-Path -LiteralPath (Join-Path $d 'rip-journal.json'))))
    Check 'v11: interrupted rip: notice names episodes 8 and 9' ((@($script:Notices).Count -eq 1) -and ($script:Notices[0] -match 'Episode 8') -and ($script:Notices[0] -match 'Episode 9'))
    Remove-Item -LiteralPath $root -Recurse -Force

    # 6h. v11: an interrupted movie rip is cleaned up, nothing sent.
    $root = New-TestDir; $d = Join-Path $root 'rip-20990101-000001'; New-Item -ItemType Directory -Path $d | Out-Null
    Set-Content -LiteralPath (Join-Path $d 'Fake Disc_t01.mkv') -Value 'partial'
    $jc.choice.category = 'movies'; $jc.items = @(); $jc.current = 1
    Save-RipJournal $d $jc
    $script:Notices = @()
    Resume-Interrupted $root
    Check 'v11: interrupted movie: folder removed and a notice shown' ((-not (Test-Path -LiteralPath $d)) -and (@($script:Notices).Count -eq 1))
    Remove-Item -LiteralPath $root -Recurse -Force

    # 6i. v12: only one MakeMKV at a time.
    $fp = { param($id, $name, $parent) [pscustomobject]@{ ProcessId = $id; Name = $name; ParentProcessId = $parent; CreationDate = (Get-Date) } }
    $script:FakeProcs = @(); $script:Killed = @()
    Check 'v12: no other MakeMKV: drive free' (Wait-DriveFree 'test' 0)
    $script:FakeProcs = @((& $fp 15928 'makemkvcon64.exe' 4444)); $script:AliveIds = @(); $script:Killed = @()
    $free = Wait-DriveFree 'test' 0
    Check 'v12: leftover makemkvcon with no parent: killed, drive free' ($free -and ($script:Killed -contains 15928))
    $script:FakeProcs = @((& $fp 25780 'makemkvcon64.exe' 7777)); $script:AliveIds = @(7777); $script:Killed = @()
    $free = Wait-DriveFree 'test' 0
    Check 'v12: makemkvcon from a running program: not killed, drive busy' ((-not $free) -and ($script:Killed.Count -eq 0))
    $script:FakeProcs = @((& $fp 3100 'makemkv.exe' 7777)); $script:AliveIds = @(7777); $script:Killed = @()
    Check 'v12: the MakeMKV app open: not killed, drive busy' ((-not (Wait-DriveFree 'test' 0)) -and ($script:Killed.Count -eq 0))
    $d = New-TestDir; $script:FailIds = @(); $script:ThrowIds = @(); $script:Calls = 0
    $script:FakeProcs = @((& $fp 25780 'makemkvcon64.exe' 7777)); $script:AliveIds = @(7777); $script:Killed = @()
    $DriveWait = 0
    $r = Invoke-Rip 0 ([pscustomobject]@{ category = 'tv'; rows = $rows }) $d $null
    Check 'v12: drive busy during a rip: no second MakeMKV started, titles reported not read' (($script:Calls -eq 0) -and ($r.Failed.Count -eq 3))
    $script:FakeProcs = @(); $DriveWait = 300
    Remove-Item -LiteralPath $d -Recurse -Force

    # 6. Notice text with an apostrophe survives the quoting.
    $cmd = Get-NoticeCommand "It's a test`nline 2" "Bob's title" 'Warning'
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$null, [ref]$parseErrors)
    Check 'Notice: message code with an apostrophe parses' ($parseErrors.Count -eq 0)

    # 7. Windows: not on top, can minimize, X minimizes, the script can still close it.
    $st = New-StatusWindow 'Rip disc self-test'
    Set-Status $st 'Self-test window: it closes by itself.' 0.5
    Check 'Status window: not always on top' (-not $st.Form.TopMost)
    Check 'Status window: has minimize button and taskbar button' ($st.Form.MinimizeBox -and $st.Form.ControlBox -and $st.Form.ShowInTaskbar)
    $st.Form.Close(); [System.Windows.Forms.Application]::DoEvents()
    Check 'Status window: X minimizes instead of closing' ((-not $st.Form.IsDisposed) -and $st.Form.Visible -and ($st.Form.WindowState -eq 'Minimized'))
    Close-Status $st
    Check 'Status window: the script can close it' ($st.Form.IsDisposed)

    # 8. v13: scan window progress text and disc title numbers.
    $savedMkv = $MakeMkv; $savedStatus = ${function:Set-Status}
    $script:StatusSeen = @()
    ${function:Set-Status} = { param($Status, [string]$Text, [double]$Fraction = -1) $script:StatusSeen += [pscustomobject]@{ Text = $Text; Fraction = $Fraction } }
    $ScanStatusEvery = 0
    $MakeMkv = {
        'CINFO:2,0,"FAKE_SHOW_S1_D1"'
        'PRGT:3400,0,"Opening DVD disc"'
        'PRGC:3401,0,"Processing title sets"'
        'PRGV:120,500,1000'
        'TINFO:0,9,0,"0:22:26"'
        'TINFO:0,11,0,"875905024"'
        'TINFO:0,24,0,"01"'
        'TINFO:1,9,0,"0:22:26"'
        'TINFO:1,11,0,"808130560"'
        'TINFO:1,24,0,"03"'
    }
    $scan = Invoke-Scan 0 $null
    Check 'v13: disc title numbers read (title 0 = 01, title 1 = 03)' (($scan.titles[0].orig -eq '01') -and ($scan.titles[1].orig -eq '03'))
    Check 'v13: sizes and lengths still read' (($scan.titles[0].size -eq 875905024) -and ($scan.titles[1].duration -eq 1346))
    $lastSeen = $script:StatusSeen[-1]
    Check 'v13: scan window shows MakeMKV progress text' ($lastSeen.Text -match 'Opening DVD disc - Processing title sets')
    Check 'v13: scan window shows the percent and moves the bar' (($lastSeen.Text -match '  50%  ') -and ([math]::Abs($lastSeen.Fraction - 0.5) -lt 0.001))
    Check 'v13: disc title numbers sent to VM 204' ((New-ScanRequest $scan | ConvertTo-Json -Depth 6 -Compress) -match '"orig":"03"')
    Check 'v13: no progress text yet: plain scanning line' ((Format-ScanStatus '' '' -1 ([TimeSpan]::FromSeconds(5))) -eq 'Scanning the disc with MakeMKV  00:00:05 elapsed')
    $MakeMkv = $savedMkv; ${function:Set-Status} = $savedStatus; $ScanStatusEvery = 1

    # 9. v14: the pop-up closes by itself when the disc is taken out, and only then.
    $savedPresent = ${function:Test-DiscPresent}
    $tscan = [pscustomobject]@{ disc_name = 'TEST_DISC_OUT'; volume = 'TEST_DISC_OUT'
                                titles = @([pscustomobject]@{ id = 0; duration = 1346; size = 1; orig = '01'; source = ''; segments = ''; chapters = 0 }) }
    # backstop: closes the test pop-up after 4 s so a failed check can never hang the self-test
    $backstop = New-Object System.Windows.Forms.Timer
    $backstop.Interval = 4000
    $backstop.Add_Tick({
        $backstop.Stop()
        @([System.Windows.Forms.Application]::OpenForms) | Where-Object { $_.Text -eq 'Rip disc: TEST_DISC_OUT' } | ForEach-Object { $_.Close() }
    })
    ${function:Test-DiscPresent} = { $true }
    $backstop.Start()
    $r9 = Show-RipDialog $tscan $null
    Check 'v14: pop-up stays open while the disc is in' (($null -eq $r9) -and (-not $script:DiscRemoved))
    ${function:Test-DiscPresent} = { $false }
    $sw9 = [Diagnostics.Stopwatch]::StartNew()
    $backstop.Start()
    $r9 = Show-RipDialog $tscan $null
    $backstop.Stop()
    Check 'v14: pop-up closes by itself within 3 s when the disc is taken out' (($null -eq $r9) -and $script:DiscRemoved -and ($sw9.Elapsed.TotalSeconds -lt 3))
    Check 'v14: a taken-out disc is not ejected and the watcher looks again' ((${function:Invoke-Disc}.ToString() -match 'DiscRemoved\)\s*\{[^}]*REMOVED:[^}]*\$script:handled = \$false\s*return'))
    $backstop.Dispose()
    ${function:Test-DiscPresent} = $savedPresent

    Write-Host ("SELF-TEST: {0} passed, {1} failed (log of the stand-in rips: {2})" -f $pass, $fail, $LogFile)
    if ($fail -gt 0) { exit 1 }
    exit 0
}

# ---------------- Pre-checks ----------------
$mutex = New-Object System.Threading.Mutex($false, 'Local\SteelByteRipDisc')
# A watcher that was stopped leaves the lock "abandoned"; taking it over is fine.
try { $gotLock = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $gotLock = $true }
if (-not $gotLock) { exit 0 }
foreach ($f in @($MakeMkv, $SendScript, $Key)) {
    if (-not (Test-Path -LiteralPath $f)) {
        Write-Log "ERROR: $f is missing. Watcher not started."
        exit 1
    }
}
New-Item -ItemType Directory -Path $RipRoot -Force | Out-Null

# ---------------- Main ----------------
try { [void](Wait-DriveFree 'start-up' 0) } catch { Write-Log "WARN: MakeMKV check failed: $($_.Exception.Message)" }
try { Resume-Interrupted } catch { Write-Log "WARN: interrupted-rip check failed: $($_.Exception.Message)" }
Write-Log "WATCHING: drive $Drive every $PollSeconds seconds"
$handled = $false
$lastResume = [datetime]::MinValue
while ($true) {
    if (((Get-Date) - $lastResume).TotalSeconds -ge $ResumeEvery) {
        $lastResume = Get-Date
        try { Resume-Sends } catch { Write-Log "WARN: resume check failed: $($_.Exception.Message)" }
    }
    if (Test-DiscPresent) {
        if (-not $handled) {
            $handled = $true
            if (Test-VideoDisc) {
                Write-Log "DISC: video disc found in $Drive"
                Invoke-Disc
                if ($Once) { break }
            }
        }
    } else {
        $handled = $false
    }
    Start-Sleep -Seconds $PollSeconds
}
$mutex.ReleaseMutex()
exit 0
