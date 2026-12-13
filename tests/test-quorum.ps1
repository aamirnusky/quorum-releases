# Test script version 4 (qwen3:1.7b, Colombo check, quiet-uninstall fix, closes Ollama)
# Quorum's Setup test on a clean Windows machine (GitHub Actions).
# 1. Downloads the newest Setup from this page's latest release and installs it silently.
# 2. Checks the files, shortcuts, Apps-list entry, version, update key and update page.
# 3. Installs Ollama with a very small free model, opens Quorum, and has two short chats with it.
# 4. Checks that Quorum can reach the update page, then removes Quorum.
# Every step prints PASS or FAIL; the job fails if any step fails. Logs are kept as "quorum-test-logs".
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$out = Join-Path $env:RUNNER_TEMP "quorum-test"
New-Item -ItemType Directory -Force -Path $out | Out-Null
$fails = New-Object System.Collections.Generic.List[string]
function Pass($t) { Write-Host "PASS  $t" -ForegroundColor Green }
function Fail($t) { Write-Host "FAIL  $t" -ForegroundColor Red; $fails.Add($t) }
function Check($ok, $t) { if ($ok) { Pass $t } else { Fail $t } }
$gh = @{ Authorization = "Bearer $env:GH_TOKEN"; "User-Agent" = "quorum-test" }

# Programs started below inherit this step's output, so GitHub waits for them to close.
# The finally block at the end stops them all, whether the test passes, fails or stops early.
try {

# ---------- 1. the newest release ----------
$rel = Invoke-RestMethod -Headers $gh "https://api.github.com/repos/$env:REPO/releases/latest"
$tag = $rel.tag_name -replace '^[vV]', ''
Write-Host "Latest release: $($rel.name) ($tag)"
$setupAsset = $rel.assets | Where-Object { $_.name -match '^Quorum-Setup-.*\.(exe|zip)$' } | Sort-Object { $_.name -notmatch '\.exe$' } | Select-Object -First 1
$updAsset   = $rel.assets | Where-Object { $_.name -match '^(quorum|brain|december|my-agent)-update-[\d.]+\.zip$' } | Select-Object -First 1
Check ($null -ne $setupAsset) "The release has a Setup file"
Check ($null -ne $updAsset) "The release has a signed update file"
if (-not $setupAsset) { exit 1 }
$setup = Join-Path $out $setupAsset.name
Invoke-WebRequest -Headers $gh -Uri $setupAsset.browser_download_url -OutFile $setup
if ($setup -match '\.zip$') {
  # The Setup was attached zipped: take the .exe out of the zip
  $unz = Join-Path $out "setup-unzipped"
  Expand-Archive -Path $setup -DestinationPath $unz -Force
  $exe = Get-ChildItem -Path $unz -Recurse -Filter "*.exe" | Select-Object -First 1
  Check ($null -ne $exe) "The zipped Setup holds a Setup .exe"
  if (-not $exe) { exit 1 }
  $setup = $exe.FullName
}

# ---------- 2. install, as a tester would, without clicking ----------
Write-Host "Installing (this downloads Quorum's parts, a few minutes)..."
$t0 = Get-Date
$p = Start-Process -FilePath $setup -ArgumentList "/S" -PassThru
# A Setup stuck on a hidden question would wait for ever: give up after 20 minutes
if (-not $p.WaitForExit(20 * 60 * 1000)) { $p.Kill(); Fail "Setup did not finish within 20 minutes (stuck on a question?)"; exit 1 }
$mins = [math]::Round(((Get-Date) - $t0).TotalMinutes, 1)
Check ($p.ExitCode -eq 0) "Setup finished without errors (code $($p.ExitCode), $mins minutes)"
$dest = Join-Path $env:LOCALAPPDATA "Quorum"
$app = Join-Path $dest "app"
$py = Join-Path $dest "venv\Scripts\python.exe"
Check (Test-Path (Join-Path $app "main.py")) "Quorum's files are in $app"
Check (Test-Path $py) "Quorum's own Python environment was made"
$ver = if (Test-Path "$app\VERSION") { (Get-Content "$app\VERSION").Trim() } else { "" }
Check ($ver -eq $tag) "Installed version $ver matches the release $tag"
Check (Test-Path (Join-Path ([Environment]::GetFolderPath("Desktop")) "Quorum.lnk")) "Desktop shortcut"
Check (Test-Path (Join-Path ([Environment]::GetFolderPath("Programs")) "Quorum.lnk")) "Start menu shortcut"
$reg = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Quorum" -ErrorAction SilentlyContinue
Check ($reg -and $reg.DisplayName -eq "Quorum") "Listed in Settings > Apps"
$key = if (Test-Path "$app\update_key.txt") { (Get-Content "$app\update_key.txt").Trim() } else { "" }
Check ($key.Length -eq 64) "Update key is built in (only the publisher's updates install)"
$src = if (Test-Path "$app\update_source.txt") { (Get-Content "$app\update_source.txt").Trim() } else { "" }
Check ($src -eq $env:REPO) "Update page is $src"

# The signed update on the release must pass Quorum's own signature check
if ($updAsset) {
  $upd = Join-Path $out $updAsset.name
  Invoke-WebRequest -Headers $gh -Uri $updAsset.browser_download_url -OutFile $upd
  $code = "import sys, zipfile, json; sys.path.insert(0, r'$app'); sys.path.insert(0, r'$app\engine'); sys.path.insert(0, r'$app\acc'); import signing; z = zipfile.ZipFile(r'$upd'); ok = signing.verify(signing.trusted(r'$app'), z.read('manifest.json'), bytes.fromhex(z.read('manifest.sig').decode().strip())); print('SIGNED' if ok else 'NOT SIGNED')"
  $r = & $py -c $code 2>&1
  Check ("$r" -match "^SIGNED") "The release's update file is signed with the publisher's key ($r)"
}

# ---------- 3. a small free model, then open Quorum and chat ----------
Write-Host "Installing Ollama and a very small model..."
$oz = Join-Path $env:RUNNER_TEMP "ollama.zip"
Invoke-WebRequest -Uri "https://github.com/ollama/ollama/releases/latest/download/ollama-windows-amd64.zip" -OutFile $oz
$od = Join-Path $env:RUNNER_TEMP "ollama"
Expand-Archive $oz -DestinationPath $od -Force
$ollama = Get-ChildItem $od -Recurse -Filter ollama.exe | Select-Object -First 1
Start-Process -FilePath $ollama.FullName -ArgumentList "serve" -RedirectStandardOutput "$out\ollama.log" -RedirectStandardError "$out\ollama-err.log"
Start-Sleep 5
$model = "qwen3:1.7b"
& $ollama.FullName pull $model 2>&1 | Out-Null
Check ($LASTEXITCODE -eq 0) "Downloaded the free model $model"

Write-Host "Opening Quorum..."
$env:NO_WINDOW = "1"; $env:NO_WAKE = "1"
$q = Start-Process -FilePath $py -ArgumentList "`"$app\main.py`"" -WorkingDirectory $app -PassThru -RedirectStandardOutput "$out\quorum.log" -RedirectStandardError "$out\quorum-err.log"
$page = $null
foreach ($i in 1..60) { try { $page = (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:8777/").Content; break } catch { Start-Sleep 2 } }
Check ($null -ne $page) "Quorum opened and answers on this PC"
if (-not $page) { Write-Host (Get-Content "$out\quorum-err.log" -Raw); exit 1 }
$tk = [regex]::Match($page, "TK='([^']+)'").Groups[1].Value
function Api($path, $body) { Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:8777$path" -Headers @{ "X-Token" = $tk } -ContentType "application/json" -Body ($body | ConvertTo-Json -Depth 5) -TimeoutSec 120 }

$info = Api "/info" @{}
Check ($info.version -eq $tag) "Quorum says it is version $($info.version)"
Api "/setup" @{ kind = "local"; model = $model } | Out-Null
Start-Sleep 3

function Ask($text, $limit) {
  $before = @((Api "/state" @{}).chat).Count
  Api "/say" @{ text = $text } | Out-Null
  $t = Get-Date
  while (((Get-Date) - $t).TotalSeconds -lt $limit) {
    Start-Sleep 3
    $s = Api "/state" @{}
    $new = @($s.chat | Select-Object -Skip $before | Where-Object { $_.role -eq "agent" -and $_.text })
    if ($new.Count -and -not $s.busy) { return @{ text = ($new[-1].text); secs = [int](((Get-Date) - $t).TotalSeconds) } }
  }
  return @{ text = ""; secs = $limit }
}
$bad = 'error \(|Ollama could not|not downloaded|"type"\s*:\s*"function"|input_schema|Something went wrong'
foreach ($ask in @("hi", "What is the capital of Sri Lanka? Answer in one short sentence.")) {
  $r = Ask $ask 420
  Write-Host "  You: $ask"
  Write-Host "  Quorum ($($r.secs) s): $($r.text)"
  Add-Content "$out\chat.txt" "You: $ask`r`nQuorum ($($r.secs) s): $($r.text)`r`n"
  Check ($r.text -and $r.text -notmatch $bad) "Quorum answered `"$ask`" sensibly"
  if ($ask -match "Sri Lanka") { Check ($r.text -match "Colombo|Kotte") "The answer names Colombo or Sri Jayawardenepura Kotte" }
}

# Quorum can reach the update page (it should find nothing newer than itself)
try { $u = Api "/update/find" @{}; Check ($null -eq $u.update) "Quorum checked the update page: up to date" }
catch { Write-Host "WARN  Quorum could not check the update page this time ($($_.Exception.Message)). GitHub limits these checks from shared cloud machines, so this is not counted as a failure." -ForegroundColor Yellow }

# ---------- 4. remove it again ----------
Stop-Process -Id $q.Id -Force -ErrorAction SilentlyContinue
Start-Sleep 3
$un = Join-Path $dest "uninstall.ps1"
# Only an uninstaller with a -Quiet switch can run without a person to click its questions
if ((Test-Path $un) -and (Select-String -Path $un -Pattern '\[switch\]\s*\$Quiet' -Quiet)) {
  $up = Start-Process -FilePath "powershell" -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$un`"", "-Quiet" -PassThru
  if (-not $up.WaitForExit(5 * 60 * 1000)) { $up.Kill(); Fail "Uninstall did not finish within 5 minutes (stuck on a question?)" }
  Start-Sleep 3
  Check (-not (Test-Path (Join-Path ([Environment]::GetFolderPath("Desktop")) "Quorum.lnk"))) "Uninstall removed the shortcuts"
  Check (-not (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Quorum" -ErrorAction SilentlyContinue)) "Uninstall removed the Apps entry"
} else { Write-Host "SKIP  Uninstall test (this Setup's uninstaller does not have a quiet mode yet)" }

Write-Host ""
if ($fails.Count) { Write-Host "$($fails.Count) check(s) failed:" -ForegroundColor Red; $fails | ForEach-Object { Write-Host "  - $_" }; exit 1 }
Write-Host "All checks passed." -ForegroundColor Green

} finally {
  Write-Host "Closing Ollama and Quorum..."
  Get-Process | Where-Object { $_.Name -like "ollama*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Get-Process python*, pythonw* -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -like "$env:LOCALAPPDATA\Quorum*" } | Stop-Process -Force -ErrorAction SilentlyContinue
  Get-Process | Where-Object { $_.Name -like "Quorum-Setup*" } | Stop-Process -Force -ErrorAction SilentlyContinue
}
