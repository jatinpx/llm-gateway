# Small real-model demo: runs the gateway locally against free OpenRouter models.
# Put your key in .env (gitignored) as OPENROUTER_API_KEY=..., then run:
#   powershell -ExecutionPolicy Bypass -File scripts\openrouter-demo.ps1
param([string]$EnvFile)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
if (-not $EnvFile) { $EnvFile = Join-Path $root '.env' }

$m = Select-String -Path $EnvFile -Pattern '^\s*OPENROUTER_API_KEY\s*=\s*"?([^"\s]+)"?\s*$' -ErrorAction SilentlyContinue
if (-not $m) { Write-Host "No key found. Add OPENROUTER_API_KEY=<your key> to $EnvFile" -ForegroundColor Yellow; exit 1 }
$env:OPENROUTER_API_KEY = $m.Matches[0].Groups[1].Value

Push-Location $root
$gw = $null
try {
  go build -o bin\gateway-demo.exe .\cmd\gateway
  if ($LASTEXITCODE) { throw 'build failed' }
  $gw = Start-Process -FilePath "$root\bin\gateway-demo.exe" -ArgumentList '-config', 'config.openrouter.yaml' -PassThru -WindowStyle Hidden -RedirectStandardOutput "$root\bin\gateway-demo.log"
  $base = 'http://127.0.0.1:18090'
  foreach ($i in 1..40) { try { Invoke-WebRequest "$base/readyz" -UseBasicParsing | Out-Null; break } catch { Start-Sleep -Milliseconds 250 } }
  if ($gw.HasExited) { throw 'gateway did not start; is port 18090 in use?' }

  function Send-Chat([string]$title, [string]$model, [string]$prompt) {
    Write-Host "`n== $title  (model `"$model`")" -ForegroundColor Cyan
    Write-Host "> $prompt"
    $body = @{ model = $model; temperature = 0; max_tokens = 2000; messages = @(@{ role = 'user'; content = $prompt }) } | ConvertTo-Json -Depth 5
    try {
      $sw = [Diagnostics.Stopwatch]::StartNew()
      $r = Invoke-WebRequest "$base/v1/chat/completions" -Method Post -UseBasicParsing -ContentType 'application/json' -Headers @{ Authorization = 'Bearer sk-local-demo' } -Body $body
      $sw.Stop()
      $j = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
      $text = "$($j.choices[0].message.content)".Trim()
      if ($text) { Write-Host $text -ForegroundColor White }
      else { Write-Host "FAILED: empty reply (finish_reason=$($j.choices[0].finish_reason))" -ForegroundColor Red; $script:failed++ }
      Write-Host ("provider={0}  upstream={1}  attempts={2}  cache={3}" -f $r.Headers['X-Gateway-Provider'], $r.Headers['X-Gateway-Upstream-Model'], $r.Headers['X-Gateway-Attempts'], $r.Headers['X-Cache']) -ForegroundColor Green
      Write-Host ("tokens in={0} out={1}  time={2} ms" -f $j.usage.prompt_tokens, $j.usage.completion_tokens, $sw.ElapsedMilliseconds) -ForegroundColor DarkGray
    } catch {
      $detail = $_.ErrorDetails.Message
      if (-not $detail) { $detail = $_.Exception.Message }
      Write-Host "FAILED: $detail" -ForegroundColor Red
      $script:failed++
    }
  }

  $script:failed = 0
  $q = 'In two sentences, what does an LLM gateway do?'
  Send-Chat 'Real model through the gateway' 'chat' $q
  Send-Chat 'Same question again: served from cache' 'chat' $q
  Send-Chat 'First upstream is down: falls back to a real model' 'resilient' 'Give one reason to cache LLM responses.'
  if ($script:failed) { Write-Host "`n$($script:failed) call(s) failed." -ForegroundColor Red; exit 2 }
} finally {
  if ($gw -and -not $gw.HasExited) { Stop-Process -Id $gw.Id -Force }
  Pop-Location
}
