param(
    [string]$ScriptPath = "U:\anti\yz\scratchpad\261213\test_m2_orthogonal.gd",
    [string]$ProjectDir = "U:\anti\yz\projects\iron_naked3\project",
    [string]$AssetsDir = "U:\anti\yz\raw_games\1",
    [int]$TimeoutSec = 60,
    [switch]$Headless,
    [switch]$SummaryOnly
)

$ErrorActionPreference = "Stop"
$godotExe = "U:\anti\yz\tools\godot\Godot_v4.3-stable_win64_console.exe"
$logDir = "U:\anti\yz\scratchpad\261213"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$stdoutLog = Join-Path $logDir "godot_verify_stdout.log"
$stderrLog = Join-Path $logDir "godot_verify_stderr.log"

$argList = @("--path", $ProjectDir)
if ($Headless) {
    $argList += "--headless"
} else {
    $argList += "--windowed"
    $argList += "--resolution"
    $argList += "1280x720"
}
$argList += @("--script", $ScriptPath, "--", "--assets", $AssetsDir)

$proc = Start-Process -FilePath $godotExe -ArgumentList $argList -RedirectStandardOutput $stdoutLog -RedirectStandardError $stderrLog -PassThru -NoNewWindow
$null = $proc.Handle

$finished = $proc.WaitForExit($TimeoutSec * 1000)
if (-not $finished) {
    Write-Output "[TIMEOUT] Godot process exceeded ${TimeoutSec}s, killing process tree PID=$($proc.Id)"
    & taskkill /F /T /PID $proc.Id | Out-Null
    exit 124
}

$proc.WaitForExit()
$exitCode = if ($null -eq $proc.ExitCode) { 1 } else { [int]$proc.ExitCode }
$outLines = @()
if (Test-Path $stdoutLog) { $outLines += Get-Content -Path $stdoutLog -Encoding UTF8 }
$errLines = @()
if (Test-Path $stderrLog) { $errLines += Get-Content -Path $stderrLog -Encoding UTF8 }

$allLines = $outLines + $errLines
$badLines = $allLines | Where-Object { $_ -match "ERROR:|SCRIPT ERROR:|leaked|RID|ASSERT_FAIL" }

if ($SummaryOnly) {
    $passLines = $outLines | Where-Object { $_ -match "^\[PASS\]|^\[SUMMARY\]|^\[FAIL\]" }
    foreach ($l in $passLines) { Write-Output $l }
    if ($badLines.Count -gt 0) {
        Write-Output "[ERROR_LINES] count=$($badLines.Count)"
        $badLines | Select-Object -First 15 | ForEach-Object { Write-Output $_ }
    }
    Write-Output "GODOT_EXIT=$exitCode BAD_LOG_COUNT=$($badLines.Count)"
} else {
    $allLines | ForEach-Object { Write-Output $_ }
    Write-Output "GODOT_EXIT=$exitCode BAD_LOG_COUNT=$($badLines.Count)"
}

if ($exitCode -ne 0) {
    exit $exitCode
}
if ($badLines.Count -gt 0) {
    exit 2
}
exit 0
