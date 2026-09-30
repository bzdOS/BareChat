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

# Cargo is the one part of this build with no --offline flag of its own, and it
# is reached through cargokit, which spawns it via `cmake -E env` with a fixed
# variable list -- so the switch has to be an environment variable, set here,
# before the build starts. Without it cargo tries to update the crates.io index
# and the build dies on "Could not resolve host: index.crates.io" followed by a
# wall of "spurious network error", on a guest that has no NAT at all.
#
# The offline build reads the registry cache under CARGO_HOME, which is why
# `cargo fetch --locked` has to have been run once against the committed
# Cargo.lock. The lock pins exact versions, and a cache holding a different
# version of even one of them is not a cache for this lock: cargo reports
# "candidate versions found which didn't match" and stops. So the cache is
# filled from the lock, once, deliberately -- and this flag is what makes the
# rest of the builds reproducible instead of network-dependent.
$env:CARGO_NET_OFFLINE = "true"
Write-Log "Setting CARGO_NET_OFFLINE=true (cargo reads the registry cache, not the network)"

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

Write-Log "Vendoring the ONNX Runtime from the canon..."
# third_party/flutter_onnxruntime/windows/CMakeLists.txt resolves the runtime
# by DOWNLOADING it at configure time, which cannot work here: the guest has
# no NAT. So the runtime is committed in the tree and copied into the place
# the plugin looks, which is its own binary dir under the plugin's build
# output. C:\barechat-canon only ever built because an earlier online run had
# left the directory there.
#
# The condition below is the same one the plugin's configure step uses (it
# short-circuits when the header is present), widened to also require the
# import library and the DLL: a copy interrupted half way leaves the header
# behind, and this way a partial tree is repaired instead of trusted.
$onnxSource = Join-Path $workDir "third_party\onnxruntime\onnxruntime-win-x64-1.22.0"
$onnxTarget = Join-Path $workDir "build\windows\x64\plugins\flutter_onnxruntime\onnxruntime\onnxruntime-win-x64-1.22.0"
$onnxSentinels = @("include\onnxruntime_cxx_api.h", "lib\onnxruntime.lib", "lib\onnxruntime.dll")

if (-not (Test-Path $onnxSource)) {
    Write-Log ("FAIL: vendored ONNX Runtime missing at {0}" -f $onnxSource)
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

$onnxIncomplete = $false
foreach ($sentinel in $onnxSentinels) {
    if (-not (Test-Path (Join-Path $onnxTarget $sentinel))) { $onnxIncomplete = $true }
}

if ($onnxIncomplete) {
    Write-Log ("Copying ONNX Runtime to: {0}" -f $onnxTarget)
    $null = New-Item -ItemType Directory -Force -Path $onnxTarget
    Copy-Item -Path (Join-Path $onnxSource "*") -Destination $onnxTarget -Recurse -Force
    Write-Log "ONNX Runtime vendored."
} else {
    Write-Log "ONNX Runtime already present; leaving it alone."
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
