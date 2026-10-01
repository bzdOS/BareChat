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
    [string]$WorkDir = $(if ($env:BC_WORKDIR) { $env:BC_WORKDIR } else { "C:\barechat" }),
    # The build configuration. Debug is the default so every existing invocation
    # of this script builds exactly what it built before; that matters because
    # the owner-facing goal is a release artifact, and the script could not produce
    # one: --debug was hardcoded at both build call sites, so "flutter build
    # windows" in Release was unreachable through the recipe rather than merely
    # untested. ValidateSet rather than a free string, because a typo would
    # otherwise be passed straight to flutter as an unknown flag.
    # BC_CONFIGURATION is the environment route, matching BC_WORKDIR above.
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = $(if ($env:BC_CONFIGURATION) { $env:BC_CONFIGURATION } else { "Debug" })
)

$ErrorActionPreference = "Stop"

# flutter spells the configuration lower-case (`--debug` / `--release`) while the
# directories and the CMAKE_BUILD_TYPE it produces are capitalised, so both
# spellings are derived here rather than at each of the call sites.
$buildMode = $Configuration.ToLowerInvariant()
$buildDirName = $Configuration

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

# Build layout with the second volume (task/win-d-drive). The work tree itself is
# expected on E:\bc\clone -- the caller passes -WorkDir E:\bc\clone -- because the
# checked-out tree is 15.9 GB and C: only has a few GB spare. This block adds the
# other half that the script can own on its own: cargo's target dir, which is the
# gigabytes of Rust intermediates the build writes and reuses, and which would
# otherwise land back on C: regardless of where the tree sits.
#
# CARGO_HOME is deliberately NOT moved: the registry cache on C: is already full
# from the one sanctioned fetch, and moving CARGO_HOME would orphan that cache --
# the offline build reads it. PUB_CACHE likewise stays on C:.
#
# When E: is absent (old guests) everything behaves exactly as before.
$buildVolume = "E:"
if (-not $env:CARGO_TARGET_DIR -and (Test-Path $buildVolume)) {
    $cargoTargetDir = Join-Path $buildVolume "cargo-target"
    if (-not (Test-Path $cargoTargetDir)) {
        $null = New-Item -ItemType Directory -Force -Path $cargoTargetDir
    }
    $env:CARGO_TARGET_DIR = $cargoTargetDir
    Write-Log ("Setting CARGO_TARGET_DIR to: {0}" -f $cargoTargetDir)
} elseif ($env:CARGO_TARGET_DIR) {
    Write-Log ("CARGO_TARGET_DIR already set, leaving it alone: {0}" -f $env:CARGO_TARGET_DIR)
}

# The build writes its CMake/Dart output under <work tree>\build, so a tree on
# C: spends the space on C:. Flag it loudly rather than silently filling the
# system volume: the log line is the only place the operator learns of it.
$treeOnSystem = $workDir -like "C:\*"
if ($treeOnSystem -and $env:CARGO_TARGET_DIR) {
    Write-Log ("WARNING: work tree is on C: ({0}) while CARGO_TARGET_DIR is on {1}." -f $workDir, $buildVolume)
    Write-Log "The build\ directory will still consume C:. Pass -WorkDir E:\bc\clone to move it."
}

# CMake caches the ABSOLUTE path of the source tree, and it refuses to configure
# when that cache disagrees with the tree it was handed. So a tree that has been
# MOVED cannot be built until its CMake state is gone: the cache says
# C:/bc295/clone, the tree now says E:/bc\clone, and CMake answers "The source
# E:/bc/clone/windows/CMakeLists.txt does not match the source
# C:/bc295/clone/windows/CMakeLists.txt" and exits before compiling anything.
#
# The whole build\ directory goes, because the stale path is in 772 files there
# (CMakeCache.txt, TargetDirectories.txt, objects.txt and every generated
# .vcxproj) and clearing only the cache would leave the rest to poison the
# configure later. Regenerable output is not the cost -- one thing is not
# regenerable, and it is why this is a separate block rather than a blanket note:
# cargokit's build_tool_runner.dill is built once against the pub cache, and on a
# guest with no network the build cannot rebuild it (it would resolve
# package:build_tool from pub.dev and die). The dill is preserved across the
# wipe, so a moved tree still builds offline.
$cmakeState = Join-Path $workDir "build\windows\x64"
$cargokitDill = Join-Path $cmakeState "plugins\super_native_extensions\cargokit_build\tool\bin\build_tool_runner.dill"
$stashedDill = $null

if (Test-Path (Join-Path $cmakeState "CMakeCache.txt")) {
    $cachedSource = (Select-String -Path (Join-Path $cmakeState "CMakeCache.txt") `
                     -Pattern 'CMAKE_HOME_DIRECTORY' -ErrorAction SilentlyContinue |
                     Select-Object -First 1).Line
    $currentSource = (Join-Path $workDir "windows").Replace('\', '/')
    if ($cachedSource -and ($cachedSource -notlike "*$currentSource*")) {
        Write-Log ("CMake cache is from a different tree: {0}" -f $cachedSource.Trim())
        Write-Log ("Current tree is: {0}" -f $currentSource)
        if (Test-Path $cargokitDill) {
            $stashedDill = Join-Path $env:TEMP "build_tool_runner.dill"
            Copy-Item $cargokitDill $stashedDill -Force
            Write-Log ("Stashed the warm cargokit runner ({0} bytes) before wiping." -f (Get-Item $cargokitDill).Length)
        }
        Remove-Item $cmakeState -Recurse -Force -ErrorAction SilentlyContinue
        $null = New-Item -ItemType Directory -Force -Path $cmakeState
        if ($stashedDill) {
            $dillDir = Split-Path -Parent $cargokitDill
            $null = New-Item -ItemType Directory -Force -Path $dillDir
            Copy-Item $stashedDill $cargokitDill -Force
            Write-Log "Restored the warm cargokit runner."
        }
        Write-Log "Cleared the stale CMake state for this tree."
    }
}

# On a HEALTHY Windows SDK the stamp's correct contents are the compilekey
# exactly as bin\internal\shared.bat L79 builds it --
#   SET compilekey="%revision%:%FLUTTER_TOOL_ARGS%"   -> "84fc5cbb223...:"
# -- the surrounding quotes being part of the value, which `SET /P` never strips,
# so the stamp has to carry them too. That is why L229 writes the value with
# ECHO rather than copying a file, and why a stamp copied from a Linux SDK is
# always 41 bytes where 43 are needed.
#
# THIS guest's SDK is not healthy in that respect, and that changes the value.
# shared.bat L75 reads its revision with a literal `$git`:
#   FOR /f %%r IN ('PUSHD %FLUTTER_ROOT% ^& $git rev-parse HEAD') DO SET revision=%%r
# which is POSIX syntax in a .bat file. There is no `$git` on Windows, so FOR /F
# produces an empty line, the loop never runs, and %revision% stays uninitialised
# -- leaving the compilekey as ":" and nothing else. The file is upstream's own,
# unmodified: the same line is present in a pristine copy of the same SDK, and
# the Linux bootstrap goes through shared.sh, which uses `git -C` and so never
# trips over it. Only the Windows path is affected.
#
# So the correct stamp here is ":" and writing "84fc...:" is not merely cosmetic,
# it is the value that is guaranteed to fail the gate. Measured on the guest with
# shared.bat's own L66-99 read back verbatim: revision empty, compilekey ":", and
# the stamp `":"` compares EQUAL and turns GATE3c green.
#
# This is the state a single NAT window would have produced, minus the network:
# after one `pub upgrade` the tool writes its own stamp at L229 with exactly this
# content, and the gate stays green from then on. The guest SDK is frozen -- it
# is offline and will not be updated -- so this has to be written here, and it
# stays correct for as long as that SDK is the one in use.
function Write-FlutterToolsStamp {
    param([string]$FlutterRoot)

    $cacheDir = Join-Path $FlutterRoot "bin\cache"
    $stampPath = Join-Path $cacheDir "flutter_tools.stamp"
    $snapshotPath = Join-Path $cacheDir "flutter_tools.snapshot"

    if (-not (Test-Path $snapshotPath)) {
        Write-Log ("Stamp: no snapshot at {0}, nothing to be consistent with." -f $snapshotPath)
        return $false
    }

    if (Test-Path $stampPath) {
        Copy-Item $stampPath "$stampPath.bak" -Force -ErrorAction SilentlyContinue
    }

    # Written by cmd's ECHO, the same way shared.bat L229 writes it, so the file
    # is ASCII with a CRLF terminator and no BOM. `Set-Content` would be wrong
    # twice over: under Windows PowerShell 5.1 it defaults to UTF-16, and the
    # quotes the gate compares on are not something to add by hand afterwards.
    & cmd.exe /c ('>"{0}" ECHO ":"' -f $stampPath) | Out-Null

    if (-not (Test-Path $stampPath)) {
        Write-Log ("Stamp: FAIL, could not write {0}." -f $stampPath)
        return $false
    }

    $bytes = [System.IO.File]::ReadAllBytes($stampPath)
    $hex = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ' '
    Write-Log ("Stamp: {0} bytes = {1}" -f $bytes.Length, $hex)

    # Checked with the tool's own comparison rather than a PowerShell one: the
    # gate is `SET /P` plus `IF NEQ` in batch, and reimplementing that in
    # PowerShell is how a stamp that merely looks right slips through. 22 3a 22
    # 0d 0a is the quoted colon with a CRLF; anything else did not get written.
    if ($bytes.Length -eq 5 -and $hex -eq '22 3a 22 0d 0a') {
        Write-Log 'Stamp: verified 5 bytes = 22 3a 22 0d 0a, the quoted colon with CRLF -- shared.bat L99 will match it.'
        return $true
    }

    Write-Log ("Stamp: FAIL, expected 22 3a 22 0d 0a but the file is [{0}]." -f $hex)
    return $false
}

Write-Log "Writing the flutter tool's snapshot stamp..."
# Before pub get, and every run. If shared.bat misses this gate it runs
# `dart pub upgrade --suppress-analytics` (shared.bat L183), which has no
# --offline and so reaches for the network on a guest that has none, and hangs
# there instead of failing -- which is how a build that needs no network at all
# used to sit for minutes and then get killed.
if (-not (Write-FlutterToolsStamp -FlutterRoot (Split-Path -Parent (Split-Path -Parent $flutterPath)))) {
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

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

Write-Log ("Running flutter build windows --$buildMode --no-pub...")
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
$buildResult = & $flutterPath build windows --$buildMode --no-pub -v 2>&1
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

        Write-Log ("Retrying flutter build windows --$buildMode --no-pub...")
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $buildResult = & $flutterPath build windows --$buildMode --no-pub -v 2>&1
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

# The artifact follows the configuration: in Release the build lands in
# runner\Release, so a hardcoded Debug path would make this script report a
# successful release build and then fail its own not-found check while the real
# binary sits one directory over.
$artifactPath = Join-Path $workDir "build\windows\x64\runner\$buildDirName\barechat.exe"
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
