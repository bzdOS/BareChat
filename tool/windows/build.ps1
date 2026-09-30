# SPDX-FileCopyrightText: 2019-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

param(
    # The tree to build. C:\barechat is the long-standing location and stays the
    # default, so an existing invocation of this script behaves exactly as before.
    # It is a parameter because this script was hardcoded to that one path, which
    # made it impossible to build a freshly cloned tree from the canon: pointed at
    # a clone, it would have silently built the old C:\barechat instead. Pass
    # -WorkDir to choose; BC_WORKDIR is the environment route for callers that
    # cannot pass arguments.
    [string]$WorkDir = $(if ($env:BC_WORKDIR) { $env:BC_WORKDIR } else { "C:\barechat" })
)

$ErrorActionPreference = "Stop"

$flutterPath = "C:\flutter\bin\flutter.bat"
$logFile = "C:\headbuild\pubbuild_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"

function Write-Log {
    param([string]$Message)
    $timestamp = Get-Date -Format "HH:mm:ss.ffff"
    $line = "[$timestamp] $Message"
    Write-Host $line
    Add-Content -Path $logFile -Value $line
}

# A failed build is only diagnosable if its own output reached the log, so the
# captured stream is appended before the script exits -- a wrapper that reports
# "exited with code 1" and nothing else throws the diagnosis away.
function Write-Tail {
    param([object[]]$Output, [int]$Lines = 200)
    if ($null -eq $Output) { return }
    $text = ($Output | Out-String)
    if ([string]::IsNullOrWhiteSpace($text)) { return }
    Write-Log "----- command output (last $Lines lines) -----"
    ($text -split "`r?`n" | Select-Object -Last $Lines) | ForEach-Object { Write-Log $_ }
    Write-Log "----- end of command output -----"
}

$workDir = $WorkDir
Set-Location $workDir
Write-Log ("Working directory: {0}" -f (Get-Location).Path)

$pubCache = "C:\pubcache"
Write-Log ("Setting PUB_CACHE to: {0}" -f $pubCache)
$env:PUB_CACHE = $pubCache

Write-Log "Running flutter pub get --offline..."
# --offline, not decoration: the guest has no NAT, so a plain `pub get` resolves
# pub.dev and dies on DNS. C:\pubcache is already complete from a green build,
# and --offline is the flag that says so instead of assuming it.
#
# ErrorActionPreference is dropped to Continue around every native call. Under
# Windows PowerShell 5.1, `2>&1` turns a native command's stderr into
# ErrorRecords, and with the script-wide preference at Stop the FIRST such line
# -- flutter's build -v progress, which is all stderr -- is a terminating
# NativeCommandError that kills the script before $LASTEXITCODE is ever read.
# That is what the acceptance run hit at the build call: pub get green in 6s,
# build dead on its first stderr line, exit 1 with nothing in the log.
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$pubGetResult = & $flutterPath pub get --offline 2>&1
$ErrorActionPreference = $previousPreference
$pubGetExitCode = $LASTEXITCODE
Write-Log ("pub get completed with exit code: {0}" -f $pubGetExitCode)

if ($pubGetExitCode -ne 0) {
    Write-Log ("FAIL: flutter pub get exited with code {0}" -f $pubGetExitCode)
    Write-Tail -Output $pubGetResult
    Write-Log ("Log file: {0}" -f $logFile)
    exit $pubGetExitCode
}

Write-Log "Running flutter build windows --debug --no-pub..."
# --no-pub is load-bearing, not an optimisation. `flutter build` runs its own
# pub get unless told not to, and THAT one goes to the network (it fetches
# advisories among other things), so on a guest with no NAT it dies with
# ClientException and exit 69 -- even though the explicit --offline pub get
# above succeeded. The offline resolution is already done and pinned by
# pubspec.lock, so there is nothing for the implicit one to add.
#
# Same Continue-around-the-native-call guard as above; `build -v` writes its
# progress to stderr, so this is the call that trips it.
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$buildResult = & $flutterPath build windows --debug --no-pub -v 2>&1
$ErrorActionPreference = $previousPreference
$buildExitCode = $LASTEXITCODE
Write-Log ("build completed with exit code: {0}" -f $buildExitCode)

# Second phase, and only for the failure we know exactly what to do about.
# super_native_extensions ships cargokit, whose build step generates a small
# Dart runner that imports package:build_tool, and that package resolves from
# pub.dev at build time -- so on a no-NAT guest the build dies with "Couldn't
# resolve the package 'build_tool'" / "Not found: 'package:build_tool/...'",
# and the reported "Method not found: 'runMain'" is only the knock-on effect.
# The resolution is satisfiable from the local cache, but the directory it
# belongs in does not exist until the build has generated it, which is why
# this cannot simply move earlier in the script. So: build, recognise that one
# specific failure, resolve it offline, build again. The second build is
# incremental, so the retry costs a fraction of the first.
$cargokitTool = Join-Path $workDir "build\windows\x64\plugins\super_native_extensions\cargokit_build\tool"

if ($buildExitCode -ne 0 -and (Test-Path $cargokitTool) -and (Test-Path (Join-Path $cargokitTool "bin\build_tool_runner.dart"))) {
    $combined = ($buildResult | Out-String)
    if ($combined -match "package:build_tool" -or $combined -match "Couldn't resolve the package 'build_tool'") {
        Write-Log "cargokit build_tool unresolved; resolving it offline from the local pub cache..."
        # The resolution must happen IN the cargokit tool directory. The script
        # has cd'd into $workDir at the top and stays there, so without this the
        # command re-resolves the application (already resolved, a no-op) and
        # the retry then fails with the very same unresolved package.
        $previousLocation = Get-Location
        Push-Location -LiteralPath $cargokitTool
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $cargokitGet = & $flutterPath pub get --offline 2>&1
        $ErrorActionPreference = $previousPreference
        Pop-Location
        Set-Location -LiteralPath $previousLocation.Path
        $cargokitExitCode = $LASTEXITCODE
        Write-Log ("cargokit pub get completed with exit code: {0}" -f $cargokitExitCode)

        if ($cargokitExitCode -ne 0) {
            # Name the package and version rather than just "pub get failed":
            # an offline resolution that misses tells you which crate or
            # package is absent, and that is the actionable fact.
            Write-Log "FAIL: cargokit pub get --offline could not resolve from the local cache."
            Write-Tail -Output $cargokitGet
            Write-Log ("Log file: {0}" -f $logFile)
            exit $cargokitExitCode
        }

        Write-Log "Retrying flutter build windows --debug --no-pub..."
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $buildResult = & $flutterPath build windows --debug --no-pub -v 2>&1
        $ErrorActionPreference = $previousPreference
        $buildExitCode = $LASTEXITCODE
        Write-Log ("build (retry) completed with exit code: {0}" -f $buildExitCode)
    }
}

if ($buildExitCode -ne 0) {
    Write-Log ("FAIL: flutter build windows exited with code {0}" -f $buildExitCode)
    Write-Tail -Output $buildResult
    Write-Log ("Log file: {0}" -f $logFile)
    exit $buildExitCode
}

$artifactPath = Join-Path $workDir "build\windows\x64\runner\Debug\barechat.exe"
Write-Log "Build successful!"
Write-Log ("Artifact: {0}" -f $artifactPath)

if (-not (Test-Path $artifactPath)) {
    Write-Log ("FAIL: Artifact not found at {0}" -f $artifactPath)
    Write-Tail -Output $buildResult
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

if ($artifact = Get-Item $artifactPath) {
    Write-Log ("Artifact size: {0} bytes" -f $artifact.Length)
}

Write-Log "Exit code: 0"
Write-Log ("Log file: {0}" -f $logFile)
exit 0
