#
# Script:   Send-Rip.ps1   (shipped as Send-Rip-v3-20261102.ps1)
# Author:   SteelByte
# Date:     2026-10-30, v2 and v3 2026-11-02
# Purpose:  Stage A on the desktop: send every .mkv in a rip folder to VM 204,
#           and delete the desktop copy ONLY after VM 204 confirms it has the
#           same size and SHA-256 for every file.
#           1. Hashes each file (SHA-256) with a progress bar.
#           2. Uploads each file as **** (SFTP only) with a live bar
#              showing elapsed time, plus scp's own percent, MB/s and ETA.
#           3. Uploads the job manifest last, which starts VM 204's check.
#           4. Waits for VM 204's answer: .ok deletes the desktop files,
#              .bad resends once, a second .bad or no answer keeps the files.
#           With -MetaFile (written by Rip-Disc.ps1) the job carries the
#           category, title, season and episode details for VM 204's encoder;
#           the meta file is deleted with the rips once VM 204 confirms.
#           v2: each item also carries the Replace tick from the pop-up, so
#           VM 204 may swap that file for the copy already in the library.
#           v3: the job also carries the disc number, disc name and every
#           title's length and episode, for VM 204's disc record.
# Usage:    pwsh -File Send-Rip.ps1 -Folder D:\Rips\test [-MetaFile D:\Rips\test\rip-meta.json]
#           pwsh -File Send-Rip-v3-20261102.ps1 -SelfTest    (checks the item mapping, sends nothing)
#

param(
    [string]$Folder = '',
    [string]$MetaFile = '',
    [switch]$SelfTest
)

# ---------------- Variables ----------------
$VmHost      = '10.10.50.204'
$DropUser    = '****'
$Key         = "$env:USERPROFILE\.ssh\id_ed25519_****"
$LogFile     = 'D:\Rips\send-rip.log'
$WaitMinutes = 30
$MaxAttempts = 2
$SshOpts     = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15')

# Classic view draws the progress bar at the top of the window, so it does not
# collide with scp's own progress line at the bottom.
if ($PSStyle) { $PSStyle.Progress.View = 'Classic' }

# ---------------- Functions ----------------
# Out-Host sends the line to the screen, not to the pipeline. Without it the
# log line becomes part of a function's return value (Send-File returns the
# scp exit code), and a good upload was counted as failed.
function Write-Log([string]$Message) {
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" | Tee-Object -FilePath $LogFile -Append | Out-Host
}

function Remove-RemoteJob([string]$Job) {
    $null = Invoke-SftpBatch @("-rm /incoming/$Job-*")
}

function Invoke-SftpBatch([string[]]$Lines) {
    $batch = New-TemporaryFile
    Set-Content -Path $batch -Value $Lines -Encoding ascii
    & sftp @SshOpts -b $batch.FullName "$DropUser@$VmHost" *> $null
    $code = $LASTEXITCODE
    Remove-Item $batch -Force
    return $code
}

function Send-File([string]$Source, [string]$Target, [string]$Label) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $argLine = "-i `"$Key`" -o BatchMode=yes -o ConnectTimeout=15 `"$Source`" ${DropUser}@${VmHost}:$Target"
    $p = Start-Process -FilePath 'scp' -ArgumentList $argLine -NoNewWindow -PassThru
    $null = $p.Handle
    while (-not $p.HasExited) {
        Write-Progress -Id 1 -Activity "Uploading $Label to VM 204" -Status ('{0:hh\:mm\:ss} elapsed (percent, MB/s and ETA on the scp line below)' -f $sw.Elapsed)
        Start-Sleep -Seconds 1
    }
    $p.WaitForExit()
    Write-Progress -Id 1 -Activity "Uploading $Label to VM 204" -Completed
    $sizeMB = (Get-Item -LiteralPath $Source).Length / 1MB
    Write-Log ("UPLOAD: {0} in {1:hh\:mm\:ss}, {2:N1} MB/s average, scp exit {3}" -f $Label, $sw.Elapsed, ($sizeMB / [math]::Max(1, $sw.Elapsed.TotalSeconds)), $p.ExitCode)
    return [int]$p.ExitCode
}

# Episode details are keyed by the desktop file name; VM 204 needs them by upload name.
function ConvertTo-JobItems($Meta, $Manifest) {
    $items = @()
    foreach ($m in $Manifest) {
        $it = @($Meta.items | Where-Object { $_.file -eq $m.name }) | Select-Object -First 1
        if ($it) { $items += [ordered]@{ upload = $m.upload; episode = $it.episode; name = $it.name; replace = [bool]$it.replace } }
    }
    return ,$items
}

# ---------------- Self-test (-SelfTest) ----------------
if ($SelfTest) {
    $meta = '{"items":[{"file":"D_t00.mkv","episode":5,"name":"We Light the Way","replace":true},{"file":"D_t01.mkv","episode":6,"name":"Six"}]}' | ConvertFrom-Json
    $manifest = @([ordered]@{ upload = 'J-1.mkv'; name = 'D_t00.mkv' }, [ordered]@{ upload = 'J-2.mkv'; name = 'D_t01.mkv' })
    $items = ConvertTo-JobItems $meta $manifest
    $json = [ordered]@{ meta = [ordered]@{ items = $items } } | ConvertTo-Json -Depth 6 -Compress
    $ok = ($items.Count -eq 2) -and ($items[0].upload -eq 'J-1.mkv') -and ($items[0].replace -eq $true) -and ($items[1].replace -eq $false) -and ($json -match '"replace":true') -and ($json -match '"replace":false')
    Write-Host ("SELF-TEST Send-Rip: {0} {1}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $json)
    if ($ok) { exit 0 } else { exit 1 }
}

# ---------------- Pre-checks ----------------
if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) {
    Write-Log "ERROR: folder $Folder does not exist. Nothing was sent."
    exit 1
}
if (-not (Test-Path -LiteralPath $Key)) {
    Write-Log "ERROR: upload key $Key is missing. Nothing was sent."
    exit 1
}
$files = @(Get-ChildItem -LiteralPath $Folder -Filter *.mkv -File | Sort-Object Name)
if ($files.Count -eq 0) {
    Write-Log "ERROR: no .mkv files in $Folder. Nothing was sent."
    exit 1
}
$meta = $null
if ($MetaFile) {
    if (-not (Test-Path -LiteralPath $MetaFile)) {
        Write-Log "ERROR: meta file $MetaFile does not exist. Nothing was sent."
        exit 1
    }
    $meta = Get-Content -LiteralPath $MetaFile -Raw | ConvertFrom-Json
}

# ---------------- 1. Hash ----------------
$entries = @()
$i = 0
foreach ($f in $files) {
    $i++
    Write-Progress -Id 1 -Activity 'Computing SHA-256' -Status "$($f.Name) ($i of $($files.Count))" -PercentComplete (100 * ($i - 1) / $files.Count)
    $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLower()
    $entries += [pscustomobject]@{ Local = $f.FullName; Name = $f.Name; Size = $f.Length; Sha256 = $hash }
}
Write-Progress -Id 1 -Activity 'Computing SHA-256' -Completed
Write-Log "OK 1: $($files.Count) file(s) hashed in $Folder"

# ---------------- 2 to 4. Upload, manifest, wait ----------------
$total = [Diagnostics.Stopwatch]::StartNew()
for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    $job = Get-Date -Format 'yyyyMMdd-HHmmss'
    Write-Log "JOB $job attempt $attempt of $MaxAttempts"
    $manifest = @()
    $renames = @()
    $n = 0
    $uploadFailed = $false
    foreach ($e in $entries) {
        $n++
        $up = '{0}-{1:D2}.mkv' -f $job, $n
        if ((Send-File -Source $e.Local -Target "/incoming/$up.part" -Label "$($e.Name) ($n of $($entries.Count))") -ne 0) {
            $uploadFailed = $true
            break
        }
        $renames += "rename /incoming/$up.part /incoming/$up"
        $manifest += [ordered]@{ upload = $up; name = $e.Name; size = $e.Size; sha256 = $e.Sha256 }
    }
    if ($uploadFailed) {
        Remove-RemoteJob $job
        Write-Log "BAD: upload failed on attempt $attempt, partial upload removed from VM 204, desktop files kept"
        continue
    }
    if ((Invoke-SftpBatch $renames) -ne 0) {
        Remove-RemoteJob $job
        Write-Log "BAD: could not rename the uploads on attempt $attempt, uploads removed from VM 204, desktop files kept"
        continue
    }
    $jsonFile = Join-Path $env:TEMP "$job.json"
    $job_obj = [ordered]@{ job = $job; source = $Folder; files = $manifest }
    if ($meta) {
        $items = ConvertTo-JobItems $meta $manifest
        $job_obj.meta = [ordered]@{ category = $meta.category; title = $meta.title; year = $meta.year; tmdb_id = $meta.tmdb_id;
                                    season = $meta.season; compilation = [bool]$meta.compilation; items = $items
                                    disc = $meta.disc; disc_name = $meta.disc_name; titles = $meta.titles }
    }
    $job_obj | ConvertTo-Json -Depth 6 | Set-Content -Path $jsonFile -Encoding utf8
    $code = Invoke-SftpBatch @("put `"$($jsonFile.Replace('\','/'))`" /incoming/$job.json.part", "rename /incoming/$job.json.part /incoming/$job.json")
    Remove-Item $jsonFile -Force
    if ($code -ne 0) {
        Remove-RemoteJob $job
        Write-Log "BAD: could not upload the manifest on attempt $attempt, uploads removed from VM 204, desktop files kept"
        continue
    }
    Write-Log "OK 3: all files and manifest uploaded, waiting for VM 204 to check sizes and SHA-256"

    $answer = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $okFile = Join-Path $env:TEMP "$job.ok"
    $badFile = Join-Path $env:TEMP "$job.bad"
    while ($sw.Elapsed.TotalMinutes -lt $WaitMinutes) {
        Write-Progress -Id 1 -Activity 'VM 204 is checking sizes and SHA-256' -Status ('{0:hh\:mm\:ss} waiting' -f $sw.Elapsed)
        $null = Invoke-SftpBatch @("-get /results/$job.ok `"$($okFile.Replace('\','/'))`"", "-get /results/$job.bad `"$($badFile.Replace('\','/'))`"")
        if (Test-Path $okFile) { $answer = 'ok'; break }
        if (Test-Path $badFile) { $answer = 'bad'; break }
        Start-Sleep -Seconds 10
    }
    Write-Progress -Id 1 -Activity 'VM 204 is checking sizes and SHA-256' -Completed

    if ($answer -eq 'ok') {
        Write-Log "VERIFIED: $((Get-Content $okFile)[1])"
        Remove-Item $okFile -Force
        foreach ($e in $entries) {
            Remove-Item -LiteralPath $e.Local -Force
            Write-Log "DELETED: $($e.Local) (VM 204 has a verified copy, job $job)"
        }
        if ($MetaFile -and (Test-Path -LiteralPath $MetaFile)) {
            Remove-Item -LiteralPath $MetaFile -Force
            Write-Log "DELETED: $MetaFile"
        }
        if (-not (Get-ChildItem -LiteralPath $Folder -Force)) { Remove-Item -LiteralPath $Folder -Force }
        Write-Log ("DONE: job {0} verified on VM 204 and removed from the desktop, total {1:hh\:mm\:ss}" -f $job, $total.Elapsed)
        exit 0
    }
    if ($answer -eq 'bad') {
        Write-Log "BAD: VM 204 says: $((Get-Content $badFile)[1]). Desktop files kept."
        Remove-Item $badFile -Force
        continue
    }
    Write-Log "BAD: no answer from VM 204 within $WaitMinutes minutes. Desktop files kept."
    exit 1
}
Write-Log "FAILED: $MaxAttempts attempts did not verify. Desktop files kept in $Folder."
exit 1
