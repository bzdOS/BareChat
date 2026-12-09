# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# MODULE: agent_stub.ps1
# purpose: The OpenAI-compatible stub of tool/scenario/agent_stub.py for the Windows guest, where no Python is known to
#   exist: System.Net.HttpListener on http://127.0.0.1:<Port>/, the same contract.
#   Started by tool/windows/stand_agent.py (detached, through WMI), stopped by pid.
#   GET  /v1/models            -> {"object":"list","data":[{"id":"stub-free-a","object":"model"},{"id":"stub-free-b",...}]}
#   POST /v1/chat/completions  -> `Authorization: Bearer <key>` must equal the content of -KeyFile (401 otherwise); the reply
#                                 content is "STUB-REPLY <model> <sha8>", sha8 = first 8 hex digits of the SHA-256 (UTF-8)
#                                 of the last user message.
#   Optional behaviour, all off unless asked for (the contract above is unchanged without these parameters), the same
#   semantics and log format as the flags of tool/scenario/agent_stub.py:
#     -GoneModel M   M is ALSO listed by /v1/models, but chat/completions for it is 404 {"error":{"message":"model not found"}}.
#     -DenyFile D    while the file D exists every request is 401 (bad key), also for the right key; remove D and the stub
#                    behaves normally again. The file's content is never read: no key is ever put in it.
#     -DetailLog T   one more line per chat/completions request into T: `model=<m> effort=<reasoning_effort|-> status=<code>`
#                    (the main log's line format is not touched).
#   (agent_stub.py's --hang is not ported: no Windows step uses it.)
#   One log line per request: `<METHOD> <path> model=<model|-> status=<code>`. The key is never logged.
#   Writes `PORT <n>` to -PortFile once it listens. Binds 127.0.0.1 only.
# input: -Port N (required, not 0), -KeyFile F, -Log L, -PortFile P, optional -GoneModel M, -DenyFile D, -DetailLog T
param(
  [Parameter(Mandatory = $true)][int]$Port,
  [Parameter(Mandatory = $true)][string]$KeyFile,
  [Parameter(Mandatory = $true)][string]$Log,
  [Parameter(Mandatory = $true)][string]$PortFile,
  [string]$GoneModel = '',
  [string]$DenyFile = '',
  [string]$DetailLog = ''
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$key = ([IO.File]::ReadAllText($KeyFile, $utf8)).Trim()
if (-not $key) { [Console]::Error.WriteLine('empty key file'); exit 2 }
$models = @('stub-free-a', 'stub-free-b')

function Get-Sha8([string]$text) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $hex = ($sha.ComputeHash($utf8.GetBytes($text)) | ForEach-Object { $_.ToString('x2') }) -join ''
  return $hex.Substring(0, 8)
}
function Get-TextOf($content) {
  if ($content -is [string]) { return $content }
  if ($content -is [System.Collections.IEnumerable]) {
    $parts = foreach ($p in $content) { if ($p -and $p.text) { [string]$p.text } }
    return ($parts -join '')
  }
  return ''
}
function Get-LastUserText($messages) {
  $found = ''
  foreach ($m in @($messages)) { if ($m -and $m.role -eq 'user') { $found = Get-TextOf $m.content } }
  return $found
}
function Send-Json($ctx, [int]$status, $obj, $model) {
  $mdl = if ($model) { [string]$model } else { '-' }
  [IO.File]::AppendAllText($Log, ('{0} {1} model={2} status={3}' -f $ctx.Request.HttpMethod, $ctx.Request.RawUrl, $mdl, $status) + "`n", $utf8)
  $body = $utf8.GetBytes((ConvertTo-Json -InputObject $obj -Depth 8 -Compress))
  $ctx.Response.StatusCode = $status
  $ctx.Response.ContentType = 'application/json'
  $ctx.Response.ContentLength64 = $body.Length
  $ctx.Response.OutputStream.Write($body, 0, $body.Length)
  $ctx.Response.OutputStream.Close()
}
function Test-Authed($ctx) {
  if ($DenyFile -and (Test-Path -LiteralPath $DenyFile)) { return $false }
  $got = [string]$ctx.Request.Headers['Authorization']
  return ($got.StartsWith('Bearer ') -and $got.Substring(7) -ceq $key)
}

function Write-Detail($req, $model, [int]$status) {
  if (-not $DetailLog) { return }
  $mdl = if ($model) { [string]$model } else { '-' }
  $eff = if ($req -and $req.reasoning_effort) { [string]$req.reasoning_effort } else { '-' }
  [IO.File]::AppendAllText($DetailLog, ('model={0} effort={1} status={2}' -f $mdl, $eff, $status) + "`n", $utf8)
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()
[IO.File]::WriteAllText($PortFile, "PORT $Port`n", $utf8)
try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    try {
      $path = $ctx.Request.RawUrl.Split('?')[0]
      if ($ctx.Request.HttpMethod -eq 'GET') {
        if ($path -ne '/v1/models') { Send-Json $ctx 404 @{ error = @{ message = 'not found' } } $null; continue }
        if (-not (Test-Authed $ctx)) { Send-Json $ctx 401 @{ error = @{ message = 'bad key' } } $null; continue }
        $ids = @($models)
        if ($GoneModel) { $ids += $GoneModel }
        $data = @(foreach ($m in $ids) { @{ id = $m; object = 'model' } })
        Send-Json $ctx 200 @{ object = 'list'; data = $data } $null
      } elseif ($ctx.Request.HttpMethod -eq 'POST') {
        $reader = New-Object IO.StreamReader($ctx.Request.InputStream, $utf8)
        $raw = $reader.ReadToEnd()
        $req = $null
        try { $req = $raw | ConvertFrom-Json } catch { $req = $null }
        $model = $null
        if ($req -and $req.model) { $model = [string]$req.model }
        if ($path -ne '/v1/chat/completions') { Send-Json $ctx 404 @{ error = @{ message = 'not found' } } $model; continue }
        if (-not (Test-Authed $ctx)) { Write-Detail $req $model 401; Send-Json $ctx 401 @{ error = @{ message = 'bad key' } } $model; continue }
        if ($GoneModel -and $model -ceq $GoneModel) { Write-Detail $req $model 404; Send-Json $ctx 404 @{ error = @{ message = 'model not found' } } $model; continue }
        Write-Detail $req $model 200
        $shown = if ($model) { $model } else { 'None' }
        $text = 'STUB-REPLY {0} {1}' -f $shown, (Get-Sha8 (Get-LastUserText $req.messages))
        $msg = @{ role = 'assistant'; content = $text }
        $choice = @{ index = 0; finish_reason = 'stop'; message = $msg }
        Send-Json $ctx 200 @{ id = 'chatcmpl-stub'; object = 'chat.completion'; model = $model; choices = @($choice) } $model
      } else {
        Send-Json $ctx 404 @{ error = @{ message = 'not found' } } $null
      }
    } catch {
      try { $ctx.Response.Abort() } catch { }
    }
  }
} finally {
  $listener.Stop()
}
