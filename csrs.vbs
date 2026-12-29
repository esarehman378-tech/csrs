' ============================================================================
' agent-atlagent-windows.vbs  -  SIMON VOX agent for Windows
' Single self-contained VBScript. Runs COMPLETELY in the background:
' no console, no prompt, no window, no output - ever.
'
' The PowerShell agent (the exact code that already registers on your
' dashboard) is embedded below. This script writes it to %TEMP%\sv_agent.ps1,
' injects the connection settings, starts it with a hidden window and exits.
' The agent then registers with the SIMON VOX server and polls forever.
'
'   Start : double-click, or:  wscript.exe agent-atlagent-windows.vbs
'   Stop  : taskkill /F /IM powershell.exe
'   Debug : run agent-atlagent-windows-debug.vbs (same agent, visible)
'
' Launching it again while already running does nothing (single-instance).
' ============================================================================

Option Explicit

' ================= CONNECTION SETTINGS - EDIT THESE =========================
Dim ServerUrl, Token, KeyHex
ServerUrl = "http://189.72.150.105:5000"
Token     = "sv-800fcd98b33c51913c2f8e3c"
KeyHex    = "ff5a5eed61ba26a60fa350503c3a2814"
' ============================================================================
Dim FSO, SH, procs, p, alreadyRunning, psPath, ts, cmdLine, payload
Set FSO = CreateObject("Scripting.FileSystemObject")
Set SH  = CreateObject("WScript.Shell")

' --- single-instance guard: do nothing if the agent is already running -----
On Error Resume Next
alreadyRunning = False
Set procs = GetObject("winmgmts:{impersonationLevel=impersonate}!\\.\root\cimv2").ExecQuery("SELECT CommandLine FROM Win32_Process WHERE Name = 'powershell.exe'")
If Err.Number = 0 Then
  For Each p In procs
    If InStr(1, p.CommandLine & "", "sv_agent.ps1", vbTextCompare) > 0 Then
      alreadyRunning = True
    End If
  Next
End If
Err.Clear
On Error GoTo 0

' --- embedded PowerShell agent payload (verbatim from agent-windows.ps1) ---
payload = ""
payload = payload & "<#" & vbCrLf
payload = payload & ".SYNOPSIS" & vbCrLf
payload = payload & "  SIMON VOX agent for Windows - pure PowerShell, no dependencies." & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & ".DESCRIPTION" & vbCrLf
payload = payload & "  All communication with the server is encrypted with AES-128-CBC and signed" & vbCrLf
payload = payload & "  with HMAC-SHA256 (shared key). Commands are executed with PowerShell." & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "  Generate a key on any machine:  openssl rand -hex 16" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & ".EXAMPLE" & vbCrLf
payload = payload & "  .\agent-windows.ps1 -Server http://10.0.0.5:5000 -Token my-secret -Key 0123456789abcdef0123456789abcdef" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "  powershell -ExecutionPolicy Bypass -File .\agent-windows.ps1 -Server http://10.0.0.5:5000 -Token my-secret -Key 0123456789abcdef" & vbCrLf
payload = payload & "#>" & vbCrLf
payload = payload & "param(" & vbCrLf
payload = payload & "  [string]$Server = """"," & vbCrLf
payload = payload & "  [string]$Token = """"," & vbCrLf
payload = payload & "  [string]$Key = """"," & vbCrLf
payload = payload & "  [double]$Interval = 3," & vbCrLf
payload = payload & "  [double]$TimeoutSec = 120" & vbCrLf
payload = payload & ")" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "# ============ CONNECTION SETTINGS - EDIT THESE, THEN JUST RUN ============" & vbCrLf
payload = payload & "# Used when -Server/-Token/-Key are not given. The AGENT_TOKEN / AES_KEY" & vbCrLf
payload = payload & "# environment variables override them; command-line parameters override all." & vbCrLf
payload = payload & "$HardcodedServer = ""__SERVER__""" & vbCrLf
payload = payload & "$HardcodedToken  = ""__TOKEN__""" & vbCrLf
payload = payload & "$HardcodedKey    = ""__KEY__""" & vbCrLf
payload = payload & "# ==========================================================================" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "if (-not $Server) { $Server = $HardcodedServer }" & vbCrLf
payload = payload & "if (-not $Token)  { $Token = if ($env:AGENT_TOKEN) { $env:AGENT_TOKEN } else { $HardcodedToken } }" & vbCrLf
payload = payload & "if (-not $Key)    { $Key   = if ($env:AES_KEY)     { $env:AES_KEY }     else { $HardcodedKey } }" & vbCrLf
payload = payload & "if ($Server -notmatch '^https?://') { $Server = ""http://$Server"" }" & vbCrLf
payload = payload & "if ($Server -match '^https?://[^/:]+$') {" & vbCrLf
payload = payload & "  Write-Host ""[agent] NOTE: no port in -Server -> using default port 80."" `" & vbCrLf
payload = payload & "    ""SIMON VOX listens on 5000 by default, e.g.:  ${Server}:5000""" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "$Key = ""$Key"".Trim().ToLowerInvariant()" & vbCrLf
payload = payload & "if ($Key -notmatch '^[0-9a-f]{32}$') {" & vbCrLf
payload = payload & "  throw ""Key must be 32 hex chars (AES-128). Generate with: openssl rand -hex 16""" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "$ErrorActionPreference = 'Stop'" & vbCrLf
payload = payload & "$script:KeyBytes = [byte[]]::new(16)" & vbCrLf
payload = payload & "for ($i = 0; $i -lt 16; $i++) {" & vbCrLf
payload = payload & "  $script:KeyBytes[$i] = [Convert]::ToByte($Key.Substring($i * 2, 2), 16)" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "$script:MacKey = [Text.Encoding]::UTF8.GetBytes($Key)" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "# ------------------------------------------------------------------- crypto" & vbCrLf
payload = payload & "# wire format:  <iv_hex>.<base64 ciphertext>.<hmac_hex>" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "function Get-Mac([string]$data) {" & vbCrLf
payload = payload & "  $h = [System.Security.Cryptography.HMACSHA256]::new($script:MacKey)" & vbCrLf
payload = payload & "  try {" & vbCrLf
payload = payload & "    -join ($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($data)) |" & vbCrLf
payload = payload & "           ForEach-Object { $_.ToString('x2') })" & vbCrLf
payload = payload & "  } finally { $h.Dispose() }" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "function Encrypt-Payload([string]$plain) {" & vbCrLf
payload = payload & "  $aes = [System.Security.Cryptography.Aes]::Create()" & vbCrLf
payload = payload & "  try {" & vbCrLf
payload = payload & "    $aes.Key = $script:KeyBytes" & vbCrLf
payload = payload & "    $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC" & vbCrLf
payload = payload & "    $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7" & vbCrLf
payload = payload & "    $aes.GenerateIV()" & vbCrLf
payload = payload & "    $encryptor = $aes.CreateEncryptor()" & vbCrLf
payload = payload & "    $ptBytes = [Text.Encoding]::UTF8.GetBytes($plain)" & vbCrLf
payload = payload & "    $ctBytes = $encryptor.TransformFinalBlock($ptBytes, 0, $ptBytes.Length)" & vbCrLf
payload = payload & "    $ivHex = -join ($aes.IV | ForEach-Object { $_.ToString('x2') })" & vbCrLf
payload = payload & "    $ctB64 = [Convert]::ToBase64String($ctBytes)" & vbCrLf
payload = payload & "    ""$ivHex.$ctB64.$(Get-Mac ""$ivHex$ctB64"")""" & vbCrLf
payload = payload & "  } finally { $aes.Dispose() }" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "function Decrypt-Payload([string]$wire) {" & vbCrLf
payload = payload & "  $parts = ""$wire"".Trim().Split('.')" & vbCrLf
payload = payload & "  if ($parts.Count -ne 3) { throw ""malformed payload (expected iv.ct.mac)"" }" & vbCrLf
payload = payload & "  $ivHex = $parts[0].ToLowerInvariant()" & vbCrLf
payload = payload & "  $ctB64 = $parts[1]" & vbCrLf
payload = payload & "  $mac = $parts[2].ToLowerInvariant()" & vbCrLf
payload = payload & "  if ((Get-Mac ""$ivHex$ctB64"") -ne $mac) { throw ""bad HMAC signature"" }" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "  $aes = [System.Security.Cryptography.Aes]::Create()" & vbCrLf
payload = payload & "  try {" & vbCrLf
payload = payload & "    $aes.Key = $script:KeyBytes" & vbCrLf
payload = payload & "    $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC" & vbCrLf
payload = payload & "    $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7" & vbCrLf
payload = payload & "    # build the IV in a local array first - assigning elements via" & vbCrLf
payload = payload & "    # ""$aes.IV[i] = ..."" would mutate a throwaway copy of the property!" & vbCrLf
payload = payload & "    $ivBytes = [byte[]]::new(16)" & vbCrLf
payload = payload & "    for ($i = 0; $i -lt 16; $i++) {" & vbCrLf
payload = payload & "      $ivBytes[$i] = [Convert]::ToByte($ivHex.Substring($i * 2, 2), 16)" & vbCrLf
payload = payload & "    }" & vbCrLf
payload = payload & "    $aes.IV = $ivBytes" & vbCrLf
payload = payload & "    $decryptor = $aes.CreateDecryptor()" & vbCrLf
payload = payload & "    $ctBytes = [Convert]::FromBase64String($ctB64)" & vbCrLf
payload = payload & "    $ptBytes = $decryptor.TransformFinalBlock($ctBytes, 0, $ctBytes.Length)" & vbCrLf
payload = payload & "    [Text.Encoding]::UTF8.GetString($ptBytes)" & vbCrLf
payload = payload & "  } finally { $aes.Dispose() }" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "# ---------------------------------------------------------------- transport" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "function Invoke-Api([string]$Method, [string]$Path, [string]$EncBody) {" & vbCrLf
payload = payload & "  $headers = @{ 'X-Auth-Token' = $Token }" & vbCrLf
payload = payload & "  if ($EncBody) {" & vbCrLf
payload = payload & "    Invoke-WebRequest -UseBasicParsing -Method $Method -Uri ""$Server$Path"" `" & vbCrLf
payload = payload & "      -Headers $headers -Body $EncBody -ContentType 'text/plain' -TimeoutSec 20" & vbCrLf
payload = payload & "  } else {" & vbCrLf
payload = payload & "    Invoke-WebRequest -UseBasicParsing -Method $Method -Uri ""$Server$Path"" `" & vbCrLf
payload = payload & "      -Headers $headers -TimeoutSec 20" & vbCrLf
payload = payload & "  }" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "function Read-Response($resp) {" & vbCrLf
payload = payload & "  # normal responses are encrypted; plaintext is only used for errors" & vbCrLf
payload = payload & "  $text = ""$($resp.Content)"".Trim()" & vbCrLf
payload = payload & "  if (($text.ToCharArray() | Where-Object { $_ -eq '.' }).Count -ge 2) {" & vbCrLf
payload = payload & "    try { return Decrypt-Payload $text } catch { }" & vbCrLf
payload = payload & "  }" & vbCrLf
payload = payload & "  return $text" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "# ---------------------------------------------------------------- execution" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "$script:Shell = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' }" & vbCrLf
payload = payload & "                else { 'powershell.exe' }" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "function Invoke-ShellCommand([string]$command, [int]$timeoutSec) {" & vbCrLf
payload = payload & "  $psi = [System.Diagnostics.ProcessStartInfo]::new()" & vbCrLf
payload = payload & "  $psi.FileName = $script:Shell" & vbCrLf
payload = payload & "  $psi.Arguments = ""-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $command""" & vbCrLf
payload = payload & "  $psi.RedirectStandardOutput = $true" & vbCrLf
payload = payload & "  $psi.RedirectStandardError = $true" & vbCrLf
payload = payload & "  $psi.UseShellExecute = $false" & vbCrLf
payload = payload & "  $psi.CreateNoWindow = $true" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "  $proc = [System.Diagnostics.Process]::new()" & vbCrLf
payload = payload & "  $proc.StartInfo = $psi" & vbCrLf
payload = payload & "  try {" & vbCrLf
payload = payload & "    [void]$proc.Start()" & vbCrLf
payload = payload & "    $soTask = $proc.StandardOutput.ReadToEndAsync()" & vbCrLf
payload = payload & "    $seTask = $proc.StandardError.ReadToEndAsync()" & vbCrLf
payload = payload & "    if (-not $proc.WaitForExit($timeoutSec * 1000)) {" & vbCrLf
payload = payload & "      try { $proc.Kill() } catch { }" & vbCrLf
payload = payload & "      return @{ stdout = ''; stderr = ""agent: command timed out after ${timeoutSec}s""; exit = -1 }" & vbCrLf
payload = payload & "    }" & vbCrLf
payload = payload & "    return @{ stdout = $soTask.Result; stderr = $seTask.Result; exit = $proc.ExitCode }" & vbCrLf
payload = payload & "  } finally { $proc.Dispose() }" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "# --------------------------------------------------------------------- main" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "$homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }" & vbCrLf
payload = payload & "$idFile = Join-Path $homeDir '.simonvox_id'" & vbCrLf
payload = payload & "if (Test-Path $idFile) {" & vbCrLf
payload = payload & "  $deviceId = (Get-Content $idFile -Raw).Trim()" & vbCrLf
payload = payload & "} else {" & vbCrLf
payload = payload & "  $suffix = -join (1..4 | ForEach-Object { '{0:x2}' -f (Get-Random -Maximum 256) })" & vbCrLf
payload = payload & "  $deviceId = ""$([System.Net.Dns]::GetHostName())-$suffix""" & vbCrLf
payload = payload & "  Set-Content -Path $idFile -Value $deviceId" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "$registration = @{" & vbCrLf
payload = payload & "  device_id     = $deviceId" & vbCrLf
payload = payload & "  hostname      = [System.Net.Dns]::GetHostName()" & vbCrLf
payload = payload & "  os_type       = 'windows'" & vbCrLf
payload = payload & "  os_details    = [Environment]::OSVersion.VersionString" & vbCrLf
payload = payload & "  username      = $env:USERNAME" & vbCrLf
payload = payload & "  agent_version = 'ps-1.0'" & vbCrLf
payload = payload & "}" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "Write-Host ""[agent] id=$deviceId os=windows shell=PowerShell""" & vbCrLf
payload = payload & "Write-Host ""[agent] dashboard=$Server channel=AES-128-CBC poll every ${Interval}s""" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "while ($true) {" & vbCrLf
payload = payload & "  try {" & vbCrLf
payload = payload & "    $null = Read-Response (Invoke-Api 'POST' '/api/agent/register' `" & vbCrLf
payload = payload & "      (Encrypt-Payload ($registration | ConvertTo-Json -Compress)))" & vbCrLf
payload = payload & "" & vbCrLf
payload = payload & "    $msg = Read-Response (Invoke-Api 'GET' ""/api/agent/commands/$deviceId"" $null) |" & vbCrLf
payload = payload & "           ConvertFrom-Json" & vbCrLf
payload = payload & "    foreach ($item in @($msg.commands)) {" & vbCrLf
payload = payload & "      if (-not $item.command) { continue }" & vbCrLf
payload = payload & "      Write-Host ""[agent] `$ $($item.command)""" & vbCrLf
payload = payload & "      $r = Invoke-ShellCommand $item.command ([int]$TimeoutSec)" & vbCrLf
payload = payload & "      $payload = @{" & vbCrLf
payload = payload & "        command_id = $item.id" & vbCrLf
payload = payload & "        stdout     = $r.stdout" & vbCrLf
payload = payload & "        stderr     = $r.stderr" & vbCrLf
payload = payload & "        exit_code  = $r.exit" & vbCrLf
payload = payload & "      } | ConvertTo-Json -Compress" & vbCrLf
payload = payload & "      $null = Read-Response (Invoke-Api 'POST' ""/api/agent/results/$deviceId"" `" & vbCrLf
payload = payload & "        (Encrypt-Payload $payload))" & vbCrLf
payload = payload & "      Write-Host ""[agent]   -> exit $($r.exit)""" & vbCrLf
payload = payload & "    }" & vbCrLf
payload = payload & "  } catch {" & vbCrLf
payload = payload & "    Write-Host ""[agent] error: $($_.Exception.Message)""" & vbCrLf
payload = payload & "  }" & vbCrLf
payload = payload & "  Start-Sleep -Seconds $Interval" & vbCrLf
payload = payload & "}" & vbCrLf

' --- already running: exit silently ----------------------------------------
If alreadyRunning Then
  WScript.Quit
End If

' --- inject the connection settings into the payload ----------------------
payload = Replace(payload, "__SERVER__", ServerUrl)
payload = Replace(payload, "__TOKEN__", Token)
payload = Replace(payload, "__KEY__", KeyHex)

' --- write the agent to %TEMP% and launch it fully hidden -----------------
psPath = FSO.GetSpecialFolder(2).Path & "\sv_agent.ps1"
Set ts = FSO.CreateTextFile(psPath, True)
ts.Write payload
ts.Close

cmdLine = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File " & Chr(34) & psPath & Chr(34)
SH.Run cmdLine, 0, False
