# Voice test (version 1): does "Hey Quorum" record the whole spoken request on a real Windows computer?
# It makes a recording with Windows' own voice ("Hey Quorum ... what is the capital of Sri Lanka"), then feeds it to the
# same listener script Quorum 3.45.9 uses, in both modes, and checks what comes out. No microphone and no AI key needed.
$ErrorActionPreference = "Stop"
$out = Join-Path $env:RUNNER_TEMP "voice-test"
New-Item -ItemType Directory -Force -Path $out | Out-Null
$fails = New-Object System.Collections.Generic.List[string]
function Pass($t) { Write-Host "PASS  $t" -ForegroundColor Green }
function Fail($t) { Write-Host "FAIL  $t" -ForegroundColor Red; $fails.Add($t) }

Add-Type -AssemblyName System.Speech
$recs = [System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers()
Write-Host "Speech recognisers on this computer: $(($recs | ForEach-Object { $_.Culture.Name }) -join ', ')"
$voices = (New-Object System.Speech.Synthesis.SpeechSynthesizer).GetInstalledVoices()
Write-Host "Voices on this computer: $(($voices | ForEach-Object { $_.VoiceInfo.Name }) -join ', ')"
if (-not ($recs | Where-Object { $_.Culture.Name -like "en-*" })) { Write-Host "SKIP  This cloud computer has no English speech recogniser, so the voice test cannot run here."; exit 0 }
if (-not $voices) { Write-Host "SKIP  This cloud computer has no voice to make the recording."; exit 0 }

# 1. the recording
$wavIn = Join-Path $out "spoken.wav"
$s = New-Object System.Speech.Synthesis.SpeechSynthesizer
$s.Rate = -1
$s.SetOutputToWaveFile($wavIn)
$p = New-Object System.Speech.Synthesis.PromptBuilder
$p.AppendText("Hey Quorum."); $p.AppendBreak([TimeSpan]::FromMilliseconds(900))
$p.AppendText("What is the capital of Sri Lanka?"); $p.AppendBreak([TimeSpan]::FromMilliseconds(2500))
$s.Speak($p); $s.Dispose()
if ((Get-Item $wavIn).Length -gt 20000) { Pass "Made a recording of 'Hey Quorum, what is the capital of Sri Lanka?'" } else { Fail "Could not make the recording" }

# 2. Quorum's listener script, exactly as in Quorum
$script = Join-Path $out "wake.ps1"
Set-Content -Path $script -Encoding UTF8 -Value @'

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Speech
$parent = [int]$args[0]; $name = $args[1]; $need = [double]$args[2]; $wav = $args[3]
$capture = ($args.Count -gt 4 -and $args[4] -eq "capture"); $source = if ($args.Count -gt 5) { $args[5] } else { "" }
$say = { param($x) [Console]::Out.WriteLine($x); [Console]::Out.Flush() }
$all = [System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers()
$ui = [System.Globalization.CultureInfo]::CurrentUICulture.Name
$ri = $null
foreach ($want in @($ui, "en-GB", "en-US", "en-IN", "en-AU")) { if (-not $ri -and $want -like "en-*") { $ri = $all | Where-Object { $_.Culture.Name -eq $want } | Select-Object -First 1 } }
if (-not $ri) { $ri = $all | Where-Object { $_.Culture.Name -like "en-*" } | Select-Object -First 1 }
if (-not $ri) { & $say "NORECOGNIZER"; exit 2 }
$r = New-Object System.Speech.Recognition.SpeechRecognitionEngine($ri)
try { if ($source) { $r.SetInputToWaveFile($source) } else { $r.SetInputToDefaultAudioDevice() } } catch { & $say "NOMIC"; exit 3 }
$c = New-Object System.Speech.Recognition.Choices
foreach ($p in @("hey $name", "hi $name", "okay $name", "ok $name")) { $c.Add($p) }
$gb = New-Object System.Speech.Recognition.GrammarBuilder; $gb.Culture = $ri.Culture; $gb.Append($c)
$wake = New-Object System.Speech.Recognition.Grammar($gb); $wake.Name = "wake"
$dict = New-Object System.Speech.Recognition.DictationGrammar; $dict.Name = "dict"
# "capture": any speech at all, so the whole sentence is recorded for a speech service to write down (Windows' own dictation often gets it wrong or gives up)
$any = New-Object System.Speech.Recognition.GrammarBuilder; $any.Culture = $ri.Culture; $any.AppendWildcard()
$anyg = New-Object System.Speech.Recognition.Grammar($any); $anyg.Name = "any"
& $say ("READY " + $ri.Culture.Name)
while ($true) {
  if (-not (Get-Process -Id $parent -ErrorAction SilentlyContinue)) { exit 0 }
  if ($source -and $done) { & $say "END"; exit 0 }
  $r.UnloadAllGrammars(); $r.LoadGrammar($wake)
  $r.InitialSilenceTimeout = [TimeSpan]::FromSeconds(20); $r.BabbleTimeout = [TimeSpan]::FromSeconds(0); $r.EndSilenceTimeout = [TimeSpan]::FromMilliseconds(400)
  $res = $r.Recognize([TimeSpan]::FromSeconds(20))
  if (-not $res) { if ($source) { & $say "END"; exit 0 }; continue }
  & $say ("HEARD " + [math]::Round($res.Confidence, 2).ToString([System.Globalization.CultureInfo]::InvariantCulture) + " " + $res.Text)
  if ($res.Confidence -lt $need) { continue }
  & $say "WAKE"
  $r.UnloadAllGrammars(); $r.LoadGrammar($dict)
  if ($capture) { $r.LoadGrammar($anyg) }
  $r.InitialSilenceTimeout = [TimeSpan]::FromSeconds(8); $r.EndSilenceTimeout = [TimeSpan]::FromMilliseconds(1500)
  $res = $r.Recognize([TimeSpan]::FromSeconds(30))
  $done = $true
  $saved = $false
  if ($res -and $res.Audio) {
    try { $fs = [System.IO.File]::Create($wav); $res.Audio.WriteToWaveStream($fs); $fs.Close(); $saved = $true } catch { }
  }
  $text = if ($res -and $res.Grammar.Name -eq "dict") { $res.Text } else { "" }
  $conf = if ($res -and $res.Grammar.Name -eq "dict") { [math]::Round($res.Confidence, 2) } else { 0 }
  if ($saved -and $capture) { & $say ("CAPTURED " + $conf.ToString([System.Globalization.CultureInfo]::InvariantCulture) + " " + $text) }
  elseif ($text) { & $say ("SAID " + $conf.ToString([System.Globalization.CultureInfo]::InvariantCulture) + " " + $text) }
  else { & $say "NOTHING" }
}

'@

foreach ($mode in @("capture", "dict")) {
  $wavOut = Join-Path $out "heard-$mode.wav"
  Remove-Item $wavOut -ErrorAction SilentlyContinue
  $lines = & powershell -NoProfile -ExecutionPolicy Bypass -File $script $PID "quorum" 0.4 $wavOut $mode $wavIn 2>&1
  Write-Host "--- $mode mode said:"; $lines | ForEach-Object { Write-Host "    $_" }
  $all = ($lines | Out-String)
  if ($all -match "WAKE") { Pass "$mode mode: heard 'Hey Quorum'" } else { Fail "$mode mode: did not hear 'Hey Quorum'" }
  $size = if (Test-Path $wavOut) { (Get-Item $wavOut).Length } else { 0 }
  if ($mode -eq "capture") {
    if ($all -match "CAPTURED") { Pass "capture mode: recorded the request (CAPTURED)" } else { Fail "capture mode: no CAPTURED line" }
    if ($size -gt 30000) { Pass "capture mode: the recording of the request is $size bytes" } else { Fail "capture mode: the recording is missing or too short ($size bytes)" }
  } else {
    if ($all -match "SAID|NOTHING") { Pass "dict mode: Windows' own dictation answered ($(($lines | Where-Object { $_ -match '^(SAID|NOTHING)' }) -join ' '))" } else { Fail "dict mode: no SAID or NOTHING line" }
  }
}

Write-Host ""
if ($fails.Count) { Write-Host "$($fails.Count) check(s) failed:" -ForegroundColor Red; $fails | ForEach-Object { Write-Host "  - $_" }; exit 1 }
Write-Host "All voice checks passed." -ForegroundColor Green
