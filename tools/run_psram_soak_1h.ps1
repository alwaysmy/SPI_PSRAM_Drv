param(
    [int]$DurationSec = 3600,
    [int]$BatchRounds = 50,
    [string]$Match = '6&1266488a&0&4',
    [string]$Sizes = '8,16',
    [switch]$NoPopup
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$exe = Join-Path $repoRoot 'tools\PsramWinUsbTest\bin\Release\net10.0\PsramWinUsbTest.exe'
if (-not (Test-Path $exe)) {
    throw "PsramWinUsbTest.exe not found: $exe"
}

$logDir = Join-Path $repoRoot 'build'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$logPath = Join-Path $logDir "soak_${DurationSec}s_${ts}.log"

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$batch = 0
$totalRounds = 0
$totalWrMiB = 0
$totalRdMiB = 0
$wrMin = 9999.0; $wrMax = 0.0; $wrSum = 0.0; $wrCnt = 0
$rdMin = 9999.0; $rdMax = 0.0; $rdSum = 0.0; $rdCnt = 0
$shortSum = 0
$status = 'PASS'
$failDetail = ''

$durLabel = "$([math]::Round($DurationSec / 3600.0, 2))H"
$header = "=== PSRAM $durLabel Soak Started: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | Duration=${DurationSec}s | BatchRounds=$BatchRounds | Sizes=$Sizes | Match=$Match ==="
$header | Tee-Object -FilePath $logPath

while ($sw.Elapsed.TotalSeconds -lt $DurationSec) {
    $batch++
    $out = & $exe --match $Match --sizes $Sizes --rounds $BatchRounds --no-popup 2>&1
    $rc = $LASTEXITCODE
    $dbgLine = ($out | Select-String 'FPGA DBG:' | Select-Object -First 1).Line
    $passLines = $out | Select-String '\] (8|16) MiB: PASS'
    $warnLines = $out | Select-String 'WARN|FAIL|ERROR'

    foreach ($m in $passLines) {
        if ($m.Line -match '(\d+) MiB: PASS \| WR ([0-9.]+) MB/s .* \| RD ([0-9.]+) MB/s .*short=(\d+)') {
            $mib = [int]$Matches[1]
            $wr = [double]$Matches[2]
            $rd = [double]$Matches[3]
            $sh = [int]$Matches[4]
            $totalWrMiB += $mib
            $totalRdMiB += $mib
            $wrSum += $wr; $wrCnt++
            if ($wr -lt $wrMin) { $wrMin = $wr }
            if ($wr -gt $wrMax) { $wrMax = $wr }
            $rdSum += $rd; $rdCnt++
            if ($rd -lt $rdMin) { $rdMin = $rd }
            if ($rd -gt $rdMax) { $rdMax = $rd }
            $shortSum += $sh
        }
    }

    $outText = ($out | Out-String)
    if ($rc -ne 0 -or ($outText -notmatch 'ALL PASS') -or ($warnLines.Count -gt 0)) {
        $status = 'FAIL'
        $failDetail = "Batch #$batch rc=$rc warns=$($warnLines.Count)"
        ("[$(Get-Date -Format 'HH:mm:ss')] FAIL $failDetail") | Tee-Object -FilePath $logPath -Append
        ($out | Out-String) | Add-Content -Path $logPath
        break
    }

    $totalRounds += $BatchRounds
    $wrAvg = if ($wrCnt -gt 0) { [math]::Round($wrSum / $wrCnt, 2) } else { 0 }
    $rdAvg = if ($rdCnt -gt 0) { [math]::Round($rdSum / $rdCnt, 2) } else { 0 }
    $wrGiB = [math]::Round($totalWrMiB / 1024.0, 2)
    $rdGiB = [math]::Round($totalRdMiB / 1024.0, 2)
    $elapsed = [int]$sw.Elapsed.TotalSeconds
    $line = "[$(Get-Date -Format 'HH:mm:ss')] Batch #$batch PASS | t=${elapsed}s/${DurationSec}s | rounds=$totalRounds | W=${wrGiB}GiB R=${rdGiB}GiB | WR avg=$wrAvg ($wrMin-$wrMax) | RD avg=$rdAvg ($rdMin-$rdMax) | short=$shortSum | $dbgLine"
    $line | Tee-Object -FilePath $logPath -Append
}

$sw.Stop()
$wrAvg = if ($wrCnt -gt 0) { [math]::Round($wrSum / $wrCnt, 2) } else { 0 }
$rdAvg = if ($rdCnt -gt 0) { [math]::Round($rdSum / $rdCnt, 2) } else { 0 }
$wrGiB = [math]::Round($totalWrMiB / 1024.0, 2)
$rdGiB = [math]::Round($totalRdMiB / 1024.0, 2)
$summary = "=== PSRAM SOAK $status | Elapsed=$([int]$sw.Elapsed.TotalSeconds)s | Batches=$batch | Rounds=$totalRounds | W=${wrGiB} GiB / R=${rdGiB} GiB | WR avg=$wrAvg ($wrMin-$wrMax) MB/s | RD avg=$rdAvg ($rdMin-$rdMax) MB/s | short=$shortSum | Log=$logPath ==="
$summary | Tee-Object -FilePath $logPath -Append

if (-not $NoPopup) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $icon = if ($status -eq 'PASS') { [System.Windows.Forms.MessageBoxIcon]::Information } else { [System.Windows.Forms.MessageBoxIcon]::Error }
        [System.Windows.Forms.MessageBox]::Show($summary, "PSRAM $durLabel Soak $status", [System.Windows.Forms.MessageBoxButtons]::OK, $icon) | Out-Null
    } catch {}
}

if ($status -ne 'PASS') { exit 1 }
exit 0
