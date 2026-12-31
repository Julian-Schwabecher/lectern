# Runs the built Lectern.exe the way Windows, Setup and a second click do. No window is shown.
$ErrorActionPreference = 'Stop'
$exe = (Get-ChildItem "$PSScriptRoot/Lectern.App/bin/Release" -Recurse -Filter Lectern.exe | Select-Object -First 1).FullName
$root = Join-Path ([IO.Path]::GetTempPath()) "lectern exe $([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory $root | Out-Null
$script:failed = 0

function Run([string[]]$with, [int]$seconds = 120) {
    $p = Start-Process $exe -ArgumentList $with -PassThru
    $null = $p.Handle   # without this PowerShell forgets the exit code
    if (-not $p.WaitForExit($seconds * 1000)) { $p.Kill($true); return -1 }
    return $p.ExitCode
}
function Check($what, $is, $want) {
    if ($is -eq $want) { Write-Host "ok     $what" } else { Write-Host "FAILED $what`: $is, not $want"; $script:failed++ }
}

$code = Run '--selftest', "`"$root\report.txt`""
Get-Content "$root\report.txt" -ErrorAction SilentlyContinue | Write-Host
Check 'the self-test' $code 0

$env:LECTERN_SUPPORT = "$root\support"
$env:MEETINGS_DIR = "$root\Meetings"
$bytes = New-Object byte[] (48000 * 2 * 60)   # a minute of silence is enough to record
$head = [byte[]](82,73,70,70) + [BitConverter]::GetBytes([uint32]($bytes.Length + 36)) + [Text.Encoding]::ASCII.GetBytes('WAVEfmt ') + [BitConverter]::GetBytes([uint32]16) +
    [BitConverter]::GetBytes([uint16]1) + [BitConverter]::GetBytes([uint16]1) + [BitConverter]::GetBytes([uint32]48000) + [BitConverter]::GetBytes([uint32]96000) +
    [BitConverter]::GetBytes([uint16]2) + [BitConverter]::GetBytes([uint16]16) + [Text.Encoding]::ASCII.GetBytes('data') + [BitConverter]::GetBytes([uint32]$bytes.Length)
[IO.File]::WriteAllBytes("$root\quiet.wav", [byte[]]($head + $bytes))

Check '--quit with nothing running' (Run '--quit') 0
Check '--agent without a runtime' (Run '--agent', 'draft') 0

$app = Start-Process $exe -ArgumentList '--background', '--file-mic', "`"$root\quiet.wav`"" -PassThru
Start-Sleep 5
Check 'Lectern runs in the background' $app.HasExited $false
Check 'a second one ends at once' (Run '--background' 15) 0
Check '--record reaches the first one' (Run '--record' 15) 0
Start-Sleep 4
Check '--quit while it records' (Run '--quit') 3
Check 'and it still runs' $app.HasExited $false
Check '--quit --save' (Run '--quit', '--save') 0
Check 'then it has ended' $app.WaitForExit(1000) $true
Check 'the recording is in the Inbox' @(Get-ChildItem "$root\Meetings\Inbox" -Include *.wav, *.m4a -Recurse).Count 1
Check 'nothing is left in the work folder' @(Get-ChildItem "$root\support\Recording" -File).Count 0

# From a terminal, as record-meeting.cmd does it: the words come out, and the recording is an ordinary one.
$cmd = Join-Path (Split-Path $exe) 'record-meeting.cmd'
$app = Start-Process $exe -ArgumentList '--background', '--file-mic', "`"$root\quiet.wav`"" -PassThru
Start-Sleep 5
$said = (& $cmd --list) -join "`n"
Check 'record-meeting --list' ($said -like '*1  File: quiet.wav*') $true
$said = (& $cmd --start 'Game night' --mic quiet) -join "`n"
Check 'record-meeting --start' ($LASTEXITCODE -eq 0 -and $said -like '*Recording *Game night*') $true
Start-Sleep 3
Check 'record-meeting --status' (((& $cmd --status) -join "`n") -like 'Recording *Game night*') $true
$said = (& $cmd --stop) -join "`n"
Check 'record-meeting --stop' ($LASTEXITCODE -eq 0 -and $said -like 'Saved to Inbox: *Game night*') $true
& $cmd --stop 2>$null | Out-Null
Check 'record-meeting --stop with nothing to stop' $LASTEXITCODE 1
Check '--quit afterwards' (Run '--quit') 0
$null = $app.WaitForExit(5000)

# A factory reset that the window ordered is done by the next start.
[IO.File]::WriteAllText("$root\support\naming.json", '{}')
[IO.File]::WriteAllText("$root\support\factory-reset.json", '{"after": {"setUp": false, "audioQuality": "high"}}')
$app = Start-Process $exe -ArgumentList '--background', '--file-mic', "`"$root\quiet.wav`"" -PassThru
Start-Sleep 4
Check 'the reset took the names' (Test-Path "$root\support\naming.json") $false
Check 'and is done' (Test-Path "$root\support\factory-reset.json") $false
Check '--quit after the reset' (Run '--quit') 0

if ($script:failed) { Get-Content "$root\support\Logs\meeting-transcriber.log" -ErrorAction SilentlyContinue | Write-Host; exit 1 }
exit 0   # else the exit code of the last program would be this script's
