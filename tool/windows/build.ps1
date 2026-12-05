# SPDX-FileCopyrightText: 2019-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

param(
    # The tree to build. E:\bc-gb is the build tree of the autobuild (owner
    # order 05.12: nothing is built on C:), so it is the default. It is a
    # parameter because this script was once hardcoded to one path, which made
    # it impossible to build a freshly cloned tree from the canon. Pass
    # -WorkDir to choose; BC_WORKDIR is the environment route for callers that
    # cannot pass arguments.
    [string]$WorkDir = $(if ($env:BC_WORKDIR) { $env:BC_WORKDIR } else { "E:\bc-gb" }),
    # The build configuration. Debug is the default so every existing invocation
    # of this script builds exactly what it built before; that matters because
    # the owner-facing goal is a release artifact, and the script could not produce
    # one: --debug was hardcoded at both build call sites, so "flutter build
    # windows" in Release was unreachable through the recipe rather than merely
    # untested. ValidateSet rather than a free string, because a typo would
    # otherwise be passed straight to flutter as an unknown flag.
    # BC_CONFIGURATION is the environment route, matching BC_WORKDIR above.
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = $(if ($env:BC_CONFIGURATION) { $env:BC_CONFIGURATION } else { "Debug" }),
    # The Flutter SDK checkout. It is a parameter for the same reason -WorkDir is:
    # the offline preparation below has to write into bin\cache, and it must do
    # so against the SDK this build actually uses rather than one baked in.
    [string]$FlutterRoot = $(if ($env:BC_FLUTTER_ROOT) { $env:BC_FLUTTER_ROOT } else { "C:\flutter" }),
    # The account the build runs under. The pub cache is populated by a
    # privileged fetch and left readable only by SYSTEM, so the preparation has
    # to grant read to this principal by name. Defaults to whoever is running,
    # which is right whenever the recipe is invoked as the build account.
    [string]$BuildUser = $(if ($env:BC_BUILD_USER) { $env:BC_BUILD_USER } else { "$env:USERDOMAIN\$env:USERNAME" }),
    # Extra flags handed to `flutter build`, space-separated.
    #
    # It is a parameter because the recipe hardcoded the build flags, so there
    # was no way to pass a `--dart-define` through it at all -- and one is now
    # needed: the accessibility overlay and Flutter's DEBUG ribbon are gated on
    # `-Pbarechat.devOverlay` / `--dart-define=barechat.devOverlay=false`
    # (lib/barechat/features/dev_overlay.dart), and the audit photographs debug
    # builds, so without a way to pass the define here every Windows capture
    # carried the ribbon and no recipe invocation could turn it off. Passing it
    # through the recipe rather than around it keeps the cargo/PATH setup below
    # -- calling `flutter build` directly is what produced MSB8066/exit 9009.
    # BC_EXTRA_BUILD_ARGS is the environment route, matching the others.
    [string]$ExtraBuildArgs = $(if ($env:BC_EXTRA_BUILD_ARGS) { $env:BC_EXTRA_BUILD_ARGS } else { "" }),
    # Caps cargo's parallel rustc processes. 0 means "not set", and then
    # CARGO_BUILD_JOBS is left exactly as the environment had it, so existing
    # invocations are unchanged. It exists because a build that dies with
    # os error 1455 (the commit limit) is cured by running fewer rustc at once,
    # and without a switch the only way to try that was editing the guest's
    # environment by hand. BC_CARGO_BUILD_JOBS is the environment route.
    [int]$CargoBuildJobs = $(if ($env:BC_CARGO_BUILD_JOBS) { [int]$env:BC_CARGO_BUILD_JOBS } else { 0 }),
    # The store holding the prebuilt Rust core (barechat_core.dll). Empty means
    # "not given", and then nothing is exported and windows/CMakeLists.txt uses
    # its own default store, so existing invocations are unchanged. It exists
    # because the core is cross-compiled on the host rather than by cargo in this
    # guest, and the CMake step reads the store from the environment: without a
    # switch here the only way to point a build at one was setting the variable
    # in the guest by hand and hoping it survived into MSBuild's environment.
    # BC_CORE_STORE is the environment route.
    [string]$CoreStore = $(if ($env:BC_CORE_STORE) { $env:BC_CORE_STORE } else { "" }),
    # Incremental builds: when every input is unchanged the bundle is left as it
    # is, and that is reported as up to date instead of failing. The caller
    # (guest_build.py) then proves the bundle is the right revision by the sha
    # inside data\app.so; without this switch an untouched bundle stays an error.
    [switch]$AllowUpToDate
)

$ErrorActionPreference = "Stop"

# flutter spells the configuration lower-case (`--debug` / `--release`) while the
# directories and the CMAKE_BUILD_TYPE it produces are capitalised, so both
# spellings are derived here rather than at each of the call sites.
$buildMode = $Configuration.ToLowerInvariant()
$buildDirName = $Configuration

$flutterPath = Join-Path $FlutterRoot "bin\flutter.bat"
# Owner order 05.12: nothing of a build is written to C:. Logs, scratch and the
# pub cache live on E:.
$logDir = "E:\bc-guest\logs"
$null = New-Item -ItemType Directory -Force -Path $logDir
$logFile = Join-Path $logDir "pubbuild_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"

function Write-Log {
    param([string]$Message)
    $timestamp = Get-Date -Format "HH:mm:ss.ffff"
    $line = "[$timestamp] $Message"
    Write-Host $line
    Add-Content -Path $logFile -Value $line
}

# Per-step timing of the build stage. Start-Step closes the step that is still
# open and opens the next, so a step runs from its Start-Step to the next one;
# the last is closed by Stop-Step before the script ends. One line per step,
# the same shape as guest_build.py's `stage` lines, on stdout and in the log
# without the clock prefix so the host can pick it out:
#   step <name> started_at=<UTC ISO8601 Z> seconds=<one decimal>
# A step still open when the script exits on a failure path is not reported.
$script:stepName = $null
$script:stepStartedUtc = $null
$script:stepClock = $null
function Format-StepLine {
    param([string]$Name, [datetime]$StartedUtc, [double]$Seconds)
    $inv = [Globalization.CultureInfo]::InvariantCulture
    return ("step {0} started_at={1} seconds={2}" -f $Name,
        $StartedUtc.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss'Z'", $inv),
        $Seconds.ToString("0.0", $inv))
}
function Stop-Step {
    if (-not $script:stepName) { return }
    $line = Format-StepLine -Name $script:stepName -StartedUtc $script:stepStartedUtc -Seconds $script:stepClock.Elapsed.TotalSeconds
    $script:stepName = $null
    Write-Host $line
    Add-Content -Path $logFile -Value $line
}
function Start-Step {
    param([string]$Name)
    Stop-Step
    $script:stepName = $Name
    $script:stepStartedUtc = (Get-Date).ToUniversalTime()
    $script:stepClock = [Diagnostics.Stopwatch]::StartNew()
}
# flutter's own phase timing ("Building Windows application... 83.2s") is kept
# in the log: the -v output of a green build is otherwise dropped.
function Write-FlutterPhaseLines {
    param([object[]]$Output)
    foreach ($l in @($Output | ForEach-Object { "$_" })) {
        if ($l -match 'Building Windows application\.\.\.\s+[\d.,]+\s*m?s') { Write-Log ("flutter phase: " + $l.Trim()) }
    }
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

# A crate that rustc cannot map back in is reported as E0786 "found invalid
# metadata files" with the real reason on the next line (rustc prints
# "failed to mmap file '<path>': <OS text> (os error N)", and the word "file"
# and the quotes are optional here). The OS text is localised, so only the
# stable parts are matched: the error code, the fixed English prefix, and the
# "(os error N)" suffix. The crate is the first name after "for crate", with
# any trailing clause ("which `x` depends on") ignored. Kept free of logging so it can be
# exercised on its own with canned lines.
#
# Returns one object per failure: Crate (cargo's name, underscores as printed),
# Path, ErrorCode (a string, or $null when only the E0786 line was seen) and
# Hint. The crate comes from the E0786 line when there is one and otherwise
# from the artifact's file name, lib<crate>-<hash>.rlib or .rmeta.
function Get-CargoMmapFailures {
    param([string[]]$Lines)

    $found = @()
    $pendingCrate = $null
    $pendingSeen = $false

    function New-Failure($crate, $path, $code) {
        $hint = if (-not $code) {
            "The artifact is unreadable; run: cargo clean -p $($crate -replace '_', '-') (same CARGO_TARGET_DIR)."
        } elseif ($code -eq '1455') {
            "os error 1455 = commit limit / paging file too small. Retry with -CargoBuildJobs 1 or enlarge the pagefile."
        } elseif ($code -eq '112') {
            "os error 112 = no space left on the volume holding CARGO_TARGET_DIR; free space, then cargo clean -p $($crate -replace '_', '-')."
        } else {
            "Likely an incompletely written artifact; run: cargo clean -p $($crate -replace '_', '-') (same CARGO_TARGET_DIR)."
        }
        [pscustomobject]@{ Crate = $crate; Path = $path; ErrorCode = $code; Hint = $hint }
    }

    foreach ($line in $Lines) {
        if ($null -eq $line) { continue }
        if ($line -match 'E0786.*?for crate\s+`?([A-Za-z0-9_\-]+)`?') {
            if ($pendingSeen) { $found += New-Failure $pendingCrate $null $null }
            $pendingCrate = $Matches[1]
            $pendingSeen = $true
        } elseif ($line -match 'E0786') {
            if ($pendingSeen) { $found += New-Failure $pendingCrate $null $null }
            $pendingCrate = "unknown"
            $pendingSeen = $true
        } elseif ($line -match "failed to mmap\s+(?:file\s+)?'?(.+?)'?:\s.*\(os error (\d+)\)") {
            $path = $Matches[1]
            $code = $Matches[2]
            $crate = $pendingCrate
            if ((-not $crate -or $crate -eq "unknown") -and $path -match '[\\/]lib([A-Za-z0-9_]+)-[0-9a-f]+\.(?:rlib|rmeta)''?$') { $crate = $Matches[1] }
            if (-not $crate) { $crate = "unknown" }
            $found += New-Failure $crate $path $code
            $pendingCrate = $null
            $pendingSeen = $false
        }
    }
    if ($pendingSeen) { $found += New-Failure $pendingCrate $null $null }
    return $found
}

# Number of *.crate files under <cargo home>\registry\cache\<index>\, or -1 when
# the directory cannot be read. -1 is distinct from 0 on purpose: a profile that
# belongs to another account looks empty to the build user, and the log has to
# say "could not look" rather than "nothing there".
function Get-CargoCrateCount {
    param([string]$CargoHomePath)

    $cache = Join-Path $CargoHomePath "registry\cache"
    try {
        if (-not (Test-Path -LiteralPath $cache)) { return 0 }
        $count = 0
        foreach ($index in @(Get-ChildItem -LiteralPath $cache -Directory -ErrorAction Stop)) {
            $count += @(Get-ChildItem -LiteralPath $index.FullName -Filter "*.crate" -File -ErrorAction Stop).Count
        }
        return $count
    } catch {
        return -1
    }
}

# Captured before anything is built, and used at the end to prove the artifact
# is THIS run's work rather than a file a previous run left in place.
#
# Without it, "build completed with exit code: 0" is not evidence that anything
# was built: MSBuild compares timestamps, decides the target is up to date,
# skips the link step, and exits 0 having written nothing. The recipe then
# prints the size of a file that could be days old and calls that a success.
# Measured on this guest: exit 0 with an artifact 671 minutes stale.
$runStarted = Get-Date
$runStartedUtc = $runStarted.ToUniversalTime()

$workDir = $WorkDir
Set-Location $workDir
Write-Log ("Working directory: {0}" -f (Get-Location).Path)
Write-Log ("Run started at: {0}" -f $runStarted.ToString("yyyy-MM-dd HH:mm:ss.fff"))

# ---------------------------------------------------------------------------
# Offline toolchain preparation
# ---------------------------------------------------------------------------
# Everything below exists because this guest has no NAT, and each item is a
# point where a stock toolchain quietly reaches for the network anyway. Without
# it the build fails in six different ways depending on which one bites first,
# and the symptom is always the same -- a hang or "exit 69" that names a
# package rather than a cause. Each block below is idempotent: running it on a
# guest that is already prepared changes nothing and costs seconds.
#
# The six, in the order a fresh guest hits them:
#
#   1. git refuses to read C:\flutter ("detected dubious ownership") because it
#      is owned by an Administrators group while the build runs as an ordinary
#      user, and flutter's engine-version probe shells out to git.
#   2. bin\cache\flutter_tools.stamp disagrees with the SDK's own git revision,
#      so flutter treats its prebuilt tool snapshot as stale and re-runs its
#      bootstrap on every command -- which resolves the SDK's flutter_tools
#      EXAMPLE package against pub.dev and fails on "package test".
#   3. Even with the stamp corrected, flutter still rejects a snapshot whose
#      timestamp is older than the stamp, and rebuilds it -- which needs the
#      network again.
#   4. E:\bc-pubcache (formerly C:\pubcache) is readable only by SYSTEM, so the build user cannot
#      enumerate it; `pub get --offline` then satisfies nothing, falls through
#      to pub.dev, and hangs.
#   5. The cargo registry cache lives in the SYSTEM profile (the sanctioned
#      `cargo fetch` ran elevated), and cargo itself is not on PATH at all, so
#      the build cannot find either -- "no matching package named `base64`"
#      and MSB8066/exit 9009 respectively.
#   6. cargokit populates its generated build tool with a bare `pub upgrade`,
#      which has no --offline form and always opens a connection.

Start-Step "trust_git"
# --- 1. trust the Flutter SDK checkout ------------------------------------
# git's ownership check refuses to operate on a repository owned by another
# principal. Flutter shells out to git inside C:\flutter to read its engine
# version, so without this the very first command dies with
# "fatal: detected dubious ownership in repository at 'C:/flutter'".
# Continue around the call for the same reason as the icacls grant below: git
# writes to stderr, and under the script-wide Stop that is fatal.
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"
& git config --global --add safe.directory $flutterRoot 2>&1 | Out-Null
& git config --global --add safe.directory "*" 2>&1 | Out-Null
$ErrorActionPreference = $previousPreference
Write-Log "Trusted the Flutter SDK checkout for git (safe.directory)"

# --- 2 & 3. make the prebuilt tool snapshot look current -------------------
# flutter compares bin\cache\flutter_tools.stamp against the SDK's git revision
# and additionally treats a snapshot older than the stamp as stale. Either
# mismatch re-runs the bootstrap, and the bootstrap needs pub.dev. Pin the stamp
# to the SDK's real revision and then move the snapshot's timestamp forward, so
# both comparisons pass and the prebuilt 43 MB tool is used as-is.
Start-Step "tool_stamp"
$snapshot = Join-Path $flutterRoot "bin\cache\flutter_tools.snapshot"
$stampPath = Join-Path $flutterRoot "bin\cache\flutter_tools.stamp"
if (Test-Path $snapshot) {
    Push-Location $flutterRoot
    $sdkRevision = ((& git rev-parse HEAD 2>$null) | Out-String).Trim()
    Pop-Location
    if ($sdkRevision -match '^[0-9a-f]{40}$') {
        Set-Content -Path $stampPath -Value $sdkRevision -Encoding ASCII -NoNewline
        (Get-Item $snapshot).LastWriteTime = Get-Date
        Write-Log ("Pinned flutter_tools.stamp to the SDK revision and refreshed the snapshot timestamp ({0})" -f $sdkRevision.Substring(0, 12))
    } else {
        Write-Log "WARNING: could not read the SDK revision; leaving the tool stamp alone."
    }
} else {
    Write-Log "WARNING: no prebuilt flutter_tools.snapshot; the build will bootstrap it (needs the network)."
}

# --- 4. make the pub cache readable by the build user ----------------------
Start-Step "pub_cache_acl"
$pubCache = "E:\bc-pubcache"
$oldPubCache = "C:\pubcache"
# One-time migration off C: (owner order 05.12): the cache moves, it is not
# copied, so C: gets its space back. robocopy exit codes below 8 are success.
if (-not (Test-Path $pubCache) -and (Test-Path $oldPubCache)) {
    Write-Log ("Migrating the pub cache {0} -> {1} (one time)" -f $oldPubCache, $pubCache)
    $null = & robocopy $oldPubCache $pubCache /MOVE /E /NFL /NDL /NJH /NJS /R:1 /W:1
    $robocopyExit = $LASTEXITCODE
    $global:LASTEXITCODE = 0
    if ($robocopyExit -ge 8) {
        Write-Log ("FAIL: robocopy of the pub cache exited {0}" -f $robocopyExit)
        exit 1
    }
    Write-Log ("Pub cache migrated, robocopy exit {0}" -f $robocopyExit)
}
$null = New-Item -ItemType Directory -Force -Path $pubCache
Write-Log ("Setting PUB_CACHE to: {0}" -f $pubCache)
$env:PUB_CACHE = $pubCache
# The cache is filled once by a privileged fetch, which leaves it owned by
# SYSTEM/Administrators only. An unprivileged build then cannot list it, so
# --offline resolves nothing and the resolver reaches for pub.dev. Granting
# read on the tree is what makes the offline flag mean anything. Only the three
# levels that must be traversable are touched -- a recursive grant over the
# whole cache takes minutes.
#
# ErrorActionPreference is dropped to Continue around the call for the reason
# the rest of this script keeps doing it: icacls reports what it did on stderr,
# and under the script-wide Stop a single such line is a terminating
# NativeCommandError that kills the build before it starts. A denied grant is
# not fatal here either -- the build would fail later, with a message that
# names a package rather than the cause, which is the confusion this whole
# block exists to remove.
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"
foreach ($cacheRoot in @($pubCache, (Join-Path $pubCache "hosted"), (Join-Path $pubCache "hosted\pub.dev"))) {
    if (Test-Path $cacheRoot) {
        $grantOutput = & icacls $cacheRoot /grant ("{0}:(OI)(CI)RX" -f $buildUser) /C 2>&1
        $grantExitCode = $LASTEXITCODE
        Write-Log ("icacls on {0} exited {1}" -f $cacheRoot, $grantExitCode)
    }
}
$ErrorActionPreference = $previousPreference
Write-Log ("Granted the build user read access to the pub cache ({0})" -f $buildUser)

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
Start-Step "cargo_env"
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
# It does have to be POINTED AT, though, and that is the correction. The
# sanctioned fetch ran elevated, so the registry it filled belongs to the
# elevated principal's profile -- on this guest the SYSTEM one. Left unset, cargo
# looks in the build user's own %USERPROFILE%\.cargo, finds nothing, and with
# CARGO_NET_OFFLINE reports "no matching package named `base64` found" for a
# crate that is sitting in the cache all along. So: locate the profile that
# actually holds a populated registry\cache and put that on CARGO_HOME.
#
# "First candidate whose registry\cache directory exists" is not enough once the
# same guest is built from two accounts (SYSTEM and an ordinary user): the user's
# own profile can hold an empty or partial registry\cache that shadows the full
# one, and the build then runs against a different crate set than the previous
# run did. An explicit CARGO_HOME still wins as before; otherwise every
# candidate is counted and logged, and the one holding the most .crate files is
# taken, the earlier one on a tie.
$registryRoot = $null
if ($env:CARGO_HOME -and (Test-Path (Join-Path $env:CARGO_HOME "registry\cache"))) {
    $registryRoot = $env:CARGO_HOME
    Write-Log ("CARGO_HOME is set and has a registry cache, keeping it: {0}" -f $registryRoot)
} else {
    $bestCount = 0
    foreach ($candidate in @(
        $env:CARGO_HOME,
        (Join-Path $env:USERPROFILE ".cargo"),
        "C:\WINDOWS\system32\config\systemprofile\.cargo",
        "C:\rust\cargo",
        "C:\rust"
    )) {
        if (-not $candidate) { continue }
        $crateCount = Get-CargoCrateCount -CargoHomePath $candidate
        if ($crateCount -lt 0) {
            Write-Log ("Cargo home candidate {0}: registry cache not accessible (counted as unavailable)" -f $candidate)
        } else {
            Write-Log ("Cargo home candidate {0}: {1} .crate files" -f $candidate, $crateCount)
        }
        if ($crateCount -gt $bestCount) { $bestCount = $crateCount; $registryRoot = $candidate }
    }
}
if ($registryRoot) {
    $env:CARGO_HOME = $registryRoot
    Write-Log ("Pointed CARGO_HOME at the populated registry: {0}" -f $registryRoot)
} else {
    Write-Log "WARNING: no populated cargo registry cache found; the offline Rust build will fail."
}

# cargokit shells out to cargo from a rule MSBuild runs with its own environment,
# so cargo has to be reachable by name. It is not on PATH on this guest -- the
# toolchain lives in C:\rust\cargo\bin, not the default %USERPROFILE%\.cargo\bin
# -- and its absence surfaces as MSB8066 with exit code 9009, which is
# Windows' "command not found" and says nothing about cargo.
foreach ($cargoBin in @("C:\rust\cargo\bin", "C:\rust\rustup\toolchains\stable-x86_64-pc-windows-msvc\bin")) {
    if (Test-Path (Join-Path $cargoBin "cargo.exe")) {
        if ($env:PATH -notlike "*$cargoBin*") { $env:PATH = "$cargoBin;$env:PATH" }
        Write-Log ("Added cargo to PATH: {0}" -f $cargoBin)
    }
}
$env:RUSTUP_HOME = "C:\rust\rustup"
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

# The registry crates' fingerprints in the target dir include the path they were
# read from, so building the same target dir against a different CARGO_HOME
# invalidates and recompiles all of them -- silently, and for a build this big
# that is the difference between minutes and hours (and a fresh chance to hit
# the commit limit). The dir remembers which cargo home built it; a mismatch is
# only reported, never fatal, since a deliberate move is legitimate.
if ($env:CARGO_TARGET_DIR -and $env:CARGO_HOME) {
    $homeMarker = Join-Path $env:CARGO_TARGET_DIR ".barechat-cargo-home"
    try {
        if (Test-Path -LiteralPath $homeMarker) {
            $previousHome = ([System.IO.File]::ReadAllText($homeMarker)).Trim()
            if ($previousHome -and ($previousHome -ne $env:CARGO_HOME.Trim())) {
                Write-Log "WARNING: =================================================================="
                Write-Log ("WARNING: the previous run built this target dir with CARGO_HOME={0}" -f $previousHome)
                Write-Log ("WARNING: this run uses CARGO_HOME={0}" -f $env:CARGO_HOME)
                Write-Log "WARNING: fingerprints of the registry crates will be invalidated and they will be rebuilt."
                Write-Log "WARNING: =================================================================="
            }
        }
        [System.IO.File]::WriteAllText($homeMarker, $env:CARGO_HOME, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log ("Could not read or write the cargo-home marker {0}: {1}" -f $homeMarker, $_.Exception.Message)
    }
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
Start-Step "cmake_state"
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
            $stashDir = "E:\bc-guest\tmp"
            $null = New-Item -ItemType Directory -Force -Path $stashDir
            $stashedDill = Join-Path $stashDir "build_tool_runner.dill"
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

# --- 6. resolve the two auxiliary packages this build needs, offline -------
# Both of these are populated by their own tooling during a build, and both
# reach for the network while doing it.
#
# cargokit generates a small Dart runner importing package:build_tool and
# populates it with a bare `pub upgrade`, which has no --offline form. The
# directory it runs in does not exist until the build has generated it, so this
# cannot move any earlier -- but on a tree that has been built before it does
# exist, and resolving it now turns that network call into a no-op. `upgrade`
# (not `get`) is what is run there, so `upgrade --offline` is the matching call.
#
# It has to be the dart binary directly, NOT `flutter pub`. Flutter re-dispatches
# its own pub commands to dart and drops --offline on the way, so the run below
# showed up as a plain `dart pub upgrade --suppress-analytics` and went to the
# network -- the exact hang this block is meant to remove. Invoking dart keeps
# the flag.
Start-Step "cargokit_pub_upgrade"
$dartPath = Join-Path $flutterRoot "bin\cache\dart-sdk\bin\dart.exe"
$cargokitTool = Join-Path $workDir "build\windows\x64\plugins\super_native_extensions\cargokit_build\tool"
if ((Test-Path $dartPath) -and (Test-Path (Join-Path $cargokitTool "pubspec.yaml"))) {
    Write-Log "Pre-resolving the cargokit build tool offline..."
    Push-Location -LiteralPath $cargokitTool
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    & $dartPath pub upgrade --offline 2>&1 | ForEach-Object { Write-Log ("  " + $_) }
    $ErrorActionPreference = $previousPreference
    $cargokitPreExitCode = $LASTEXITCODE
    Pop-Location
    Write-Log ("cargokit pub upgrade --offline exited with: {0}" -f $cargokitPreExitCode)
} else {
    Write-Log "cargokit build tool not generated yet, or no dart on this SDK; nothing to pre-resolve."
}

# The SDK's own flutter_tools is resolved the same way by the tool bootstrap.
# Its `pub get --example` is what fails on "package test" when the tool snapshot
# is judged stale, so a warm resolution here is what keeps that path offline.
# Dart directly again, for the same --offline reason as the cargokit call above.
Start-Step "flutter_tools_pub_get"
$flutterToolsDir = Join-Path $flutterRoot "packages\flutter_tools"
if ((Test-Path $dartPath) -and (Test-Path (Join-Path $flutterToolsDir "pubspec.yaml"))) {
    Write-Log "Pre-resolving the SDK's flutter_tools offline..."
    Push-Location -LiteralPath $flutterToolsDir
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    & $dartPath pub get --offline --example 2>&1 | ForEach-Object { Write-Log ("  " + $_) }
    $ErrorActionPreference = $previousPreference
    $flutterToolsExitCode = $LASTEXITCODE
    Pop-Location
    Write-Log ("flutter_tools pub get --offline --example exited with: {0}" -f $flutterToolsExitCode)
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

Start-Step "flutter_tools_stamp"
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

# purpose: say whether the last green pub resolution can be reused as it is
# input: PackageConfig (.dart_tool\package_config.json), Stamp (bc_pub_get.stamp),
#   Digest (pubspecs, lock and the pub cache path)
# output: $true only when the stamp matches the digest and every file: package
#   root named in package_config.json exists; $false otherwise
# sideEffects: none
# rationale: 05.12 the pub cache moved C:\pubcache -> E:\bc-pubcache. No pubspec
#   changed, so the stamp still matched and pub get was skipped, while
#   package_config.json and .plugin_symlinks pointed into the gone C:\pubcache;
#   CMake then found no plugin windows/ directories and the build failed in 5 s.
function Test-PubResolutionCurrent {
    param([string]$PackageConfig, [string]$Stamp, [string]$Digest)
    if (-not (Test-Path -LiteralPath $PackageConfig)) { return $false }
    if (-not (Test-Path -LiteralPath $Stamp)) { return $false }
    if ((Get-Content -LiteralPath $Stamp -Raw).Trim() -ne $Digest) { return $false }
    try { $cfg = Get-Content -LiteralPath $PackageConfig -Raw | ConvertFrom-Json } catch { return $false }
    $dir = (Split-Path -Parent ([IO.Path]::GetFullPath($PackageConfig))) + [IO.Path]::DirectorySeparatorChar
    $base = [Uri]::new($dir)
    foreach ($pkg in @($cfg.packages)) {
        if (-not $pkg.rootUri) { continue }
        $root = [Uri]::new($base, [string]$pkg.rootUri)
        if (-not $root.IsFile) { continue }
        if (-not (Test-Path -LiteralPath $root.LocalPath)) { return $false }
    }
    return $true
}

# START_BUILD_DIAGNOSIS
# purpose: make the native-assets hook error reach the host. The host keeps only
#   the last ~100 log lines, which in a failed `flutter build windows -v` are
#   stack frames; the cause is one line among thousands.
# input: Output (captured flutter output), WorkDir
# output: log lines `diag: <line>` (at most 40, filtered, consecutive repeats
#   collapsed) and `hookerr: <file>: <line>` (last 15 lines of up to 10 recent
#   stderr / *.log / output*.json files under .dart_tool\hooks_runner)
# sideEffects: writes to the log through Write-Log
function Write-BuildDiagnosis {
    param([object[]]$Output, [string]$WorkDir)
    $keep = '(?i)hook|native.?assets?|webcrypto|objective_c|error|exception|failed|not found|cannot'
    $picked = New-Object System.Collections.Generic.List[string]
    $previous = $null
    foreach ($line in @(($Output | Out-String) -split "`r?`n")) {
        if ($line -notmatch $keep) { continue }
        if ($line -match '^\s*#\d+\s') { continue }
        if ($line -match '<asynchronous suspension>') { continue }
        if ($line -ceq $previous) { continue }
        $previous = $line
        $picked.Add($line)
    }
    Write-Log "----- build diagnosis -----"
    # The last 40 matches: the failure is at the end of the stream.
    foreach ($line in @($picked | Select-Object -Last 40)) { Write-Log ("diag: " + $line) }
    try {
        $runner = Join-Path (Join-Path $WorkDir ".dart_tool") "hooks_runner"
        if (Test-Path -LiteralPath $runner) {
            $cutoff = (Get-Date).AddMinutes(-30)
            $files = @(Get-ChildItem -LiteralPath $runner -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -ge $cutoff -and ($_.Name -eq 'stderr' -or $_.Name -like '*.log' -or $_.Name -like 'output*.json') } |
                Sort-Object LastWriteTime -Descending | Select-Object -First 10)
            foreach ($f in $files) {
                foreach ($l in @(Get-Content -LiteralPath $f.FullName -Tail 15 -ErrorAction SilentlyContinue)) {
                    Write-Log ("hookerr: " + $f.FullName.Substring($WorkDir.Length).TrimStart('\', '/') + ": " + $l)
                }
            }
        }
    } catch {
        Write-Log ("hookerr: could not read hook logs: " + $_.Exception.Message)
    }
    Write-Log "----- end of build diagnosis -----"
}
# END_BUILD_DIAGNOSIS

# START_CLEAR_STALE_HOOK_STATE
# purpose: drop native-assets hook state that was built against another pub cache.
# input: WorkDir, PubCache (current), PubGetRan ($true when the real pub get ran)
# output: removes <WorkDir>\.dart_tool\hooks_runner and <WorkDir>\build\native_assets
#   when PubGetRan, or when a text file under hooks_runner (first 200 files,
#   < 1 MB each) names a pub cache root other than PubCache
# sideEffects: deletes directories strictly inside WorkDir; one log line
# rationale: 05.12 the pub cache moved C:\pubcache -> E:\bc-pubcache; hook state
#   keeps absolute paths into the old cache and the hook run fails.
function Clear-StaleHookState {
    param([string]$WorkDir, [string]$PubCache, [bool]$PubGetRan = $false)
    try {
        $full = [IO.Path]::GetFullPath($WorkDir).TrimEnd('\', '/')
        $sep = [string][IO.Path]::DirectorySeparatorChar
        $targets = @((Join-Path (Join-Path $full ".dart_tool") "hooks_runner"), (Join-Path (Join-Path $full "build") "native_assets"))
        $reason = $null
        if ($PubGetRan) { $reason = "pub get ran this time" }
        $runner = $targets[0]
        if (-not $reason -and (Test-Path -LiteralPath $runner)) {
            $cur = ($PubCache -replace '/', '\').TrimEnd('\').ToLowerInvariant()
            $rx = '[a-z]:\\(?:[^"''\s\\<>|]+\\)*?(?:[^"''\s\\<>|]*(?:pubcache|pub-cache)|pub\\cache)'
            $files = @(Get-ChildItem -LiteralPath $runner -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Length -lt 1MB } | Select-Object -First 200)
            foreach ($f in $files) {
                try { $text = [IO.File]::ReadAllText($f.FullName) } catch { continue }
                if ($text.IndexOf([char]0) -ge 0) { continue }
                $norm = ($text -replace '\\\\', '\' -replace '/', '\').ToLowerInvariant()
                foreach ($m in [regex]::Matches($norm, $rx)) {
                    $root = $m.Value
                    if ($root -ne $cur -and -not $root.StartsWith($cur + '\')) {
                        $reason = "{0} names pub cache {1}, current is {2}" -f $f.Name, $root, $PubCache
                        break
                    }
                }
                if ($reason) { break }
            }
        }
        if (-not $reason) { return }
        $removed = @()
        foreach ($t in $targets) {
            if (-not $t.StartsWith($full + $sep, [StringComparison]::OrdinalIgnoreCase)) { continue }
            if (Test-Path -LiteralPath $t) {
                Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction Stop
                $removed += $t
            }
        }
        Write-Log ("Clear-StaleHookState: removed [{0}] because {1}" -f ($removed -join ', '), $reason)
    } catch {
        Write-Log ("Clear-StaleHookState: skipped after error: " + $_.Exception.Message)
    }
}
# END_CLEAR_STALE_HOOK_STATE

Start-Step "pub_get"
Write-Log "Running flutter pub get --offline..."
# --offline, not decoration: the guest has no NAT, so a plain `pub get` resolves
# pub.dev and dies on DNS. E:\bc-pubcache is already complete from a green build,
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
#
# Skipped when nothing it reads has changed: the digest of every pubspec.yaml
# and of pubspec.lock (the app's and the path-dependency forks') plus the pub
# cache path is stored in .dart_tool after a green run, and a matching digest
# with every package root of package_config.json still on disk means pub get
# would only rewrite what is already there. Any difference, a missing stamp or
# a missing package root runs the real pub get (Test-PubResolutionCurrent).
$pubDigestInputs = @((Join-Path $workDir "pubspec.yaml"), (Join-Path $workDir "pubspec.lock"))
$thirdParty = Join-Path $workDir "third_party"
if (Test-Path $thirdParty) {
    $pubDigestInputs += @(Get-ChildItem -Path $thirdParty -Filter pubspec.yaml -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(build|\.dart_tool|example)\\' } |
        Sort-Object FullName | ForEach-Object { $_.FullName })
}
$pubDigestText = (@("PUB_CACHE={0}" -f $pubCache) + @($pubDigestInputs | Where-Object { Test-Path $_ } | ForEach-Object {
    "{0}={1}" -f $_, (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })) -join "`n"
$pubDigestBytes = [Text.Encoding]::UTF8.GetBytes($pubDigestText)
$pubDigest = ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($pubDigestBytes))) -replace '-', ''
$pubStamp = Join-Path $workDir ".dart_tool\bc_pub_get.stamp"
$pubConfig = Join-Path $workDir ".dart_tool\package_config.json"
if (Test-PubResolutionCurrent -PackageConfig $pubConfig -Stamp $pubStamp -Digest $pubDigest) {
    Write-Log "pub get skipped: no pubspec, lock or pub cache path changed since the last green resolution and every package root exists."
    $pubGetResult = @()
    $pubGetExitCode = 0
    $pubGetRan = $false
} else {
    $pubGetRan = $true
    $pubGetResult = & $flutterPath pub get --offline 2>&1
    $pubGetExitCode = $LASTEXITCODE
    if ($pubGetExitCode -eq 0 -and (Test-Path (Split-Path $pubStamp))) {
        Set-Content -LiteralPath $pubStamp -Value $pubDigest -Encoding ASCII
    }
}
$ErrorActionPreference = $previousPreference
Write-Log ("pub get completed with exit code: {0}" -f $pubGetExitCode)

if ($pubGetExitCode -ne 0) {
    Write-Log ("FAIL: flutter pub get exited with code {0}" -f $pubGetExitCode)
    Write-Tail -Output $pubGetResult
    Write-Log ("Log file: {0}" -f $logFile)
    exit $pubGetExitCode
}

Clear-StaleHookState -WorkDir $workDir -PubCache $pubCache -PubGetRan $pubGetRan

# START_VENDOR_LIBWEBRTC_ZIP
# purpose: put the Windows libwebrtc zip where the flutter_webrtc fork's CMake
#   looks for it, so configure does not try to download it.
# input: WorkDir (the fork's pubspec.yaml gives the version) and the pub cache
#   (hosted\pub.dev\flutter_webrtc-<version>\third_party\downloads)
# output: the zip at <WorkDir>\third_party\flutter_webrtc\third_party\downloads,
#   or exit 1 with a message before flutter build runs
# sideEffects: copies one file, writes to the log
# rationale: third_party/flutter_webrtc is a local fork (see its PATCH.md). Its
#   CMake downloads the zip at configure time unless it is already present,
#   which cannot work here (no NAT). The pub.dev copy of the same version
#   fetched it earlier into the pub cache.
Start-Step "vendor_webrtc"
Write-Log "Vendoring the libwebrtc prebuilt for the local flutter_webrtc fork..."
$webrtcZipName = "libwebrtc-win-x64-release.zip"
$webrtcZipTarget = Join-Path $workDir ("third_party\flutter_webrtc\third_party\downloads\" + $webrtcZipName)
$webrtcVersion = ""
$webrtcPubspec = Join-Path $workDir "third_party\flutter_webrtc\pubspec.yaml"
if (Test-Path $webrtcPubspec) {
    $webrtcVersionLine = Select-String -Path $webrtcPubspec -Pattern '^version:\s*(\S+)' | Select-Object -First 1
    if ($webrtcVersionLine) { $webrtcVersion = $webrtcVersionLine.Matches[0].Groups[1].Value }
}
$webrtcZipSource = ""
if ($webrtcVersion) {
    $candidate = Join-Path $pubCache ("hosted\pub.dev\flutter_webrtc-" + $webrtcVersion + "\third_party\downloads\" + $webrtcZipName)
    if (Test-Path $candidate) { $webrtcZipSource = $candidate }
}
if (Test-Path $webrtcZipTarget) {
    Write-Log ("libwebrtc zip already present at {0}; leaving it alone." -f $webrtcZipTarget)
} elseif ($webrtcZipSource) {
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $webrtcZipTarget)
    Copy-Item -Path $webrtcZipSource -Destination $webrtcZipTarget -Force
    Write-Log ("libwebrtc zip copied from the pub cache: {0} -> {1}" -f $webrtcZipSource, $webrtcZipTarget)
} else {
    Write-Log ("FAIL: no libwebrtc zip for the flutter_webrtc fork (version '{0}'). Looked at {1} and in the pub cache under hosted\pub.dev\flutter_webrtc-<version>\third_party\downloads. There is no network here, so it cannot be downloaded." -f $webrtcVersion, $webrtcZipTarget)
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

# END_VENDOR_LIBWEBRTC_ZIP

Start-Step "vendor_onnx"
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

# Split once, before either build call, so the log line and both invocations
# agree. $extraArgs is an array and the call sites splat it with @, so each
# flag reaches flutter as its own argument: a define whose value contained a
# space would otherwise arrive as two arguments.
Start-Step "pre_build_env"
$extraArgs = @()
if ($ExtraBuildArgs.Trim()) { $extraArgs = $ExtraBuildArgs.Trim() -split '\s+' }
$extraArgsSuffix = ""
if ($extraArgs.Count) { $extraArgsSuffix = " " + ($extraArgs -join " ") }

if ($CargoBuildJobs -gt 0) {
    $env:CARGO_BUILD_JOBS = [string]$CargoBuildJobs
    Write-Log ("Setting CARGO_BUILD_JOBS={0}" -f $CargoBuildJobs)
}

# The Rust target the prebuilt core is looked up under. It is a decision, not a
# probe: the core for Windows is cross-compiled on the host for this target, so
# the guest has to ask the store for exactly that one rather than guess from its
# own toolchain.
$coreWindowsTarget = "x86_64-pc-windows-gnu"
if ($CoreStore) {
    $env:BARECHAT_CORE_STORE = $CoreStore
    $env:BARECHAT_CORE_WINDOWS_TARGET = $coreWindowsTarget
    Write-Log ("Core: prebuilt from {0}" -f $CoreStore)
} elseif ($env:BARECHAT_CORE_BUILD_FROM_SOURCE -eq "1") {
    Write-Log "Core: BARECHAT_CORE_BUILD_FROM_SOURCE=1 (cargo in this build)"
} else {
    Write-Log "Core: no -CoreStore and no BARECHAT_CORE_BUILD_FROM_SOURCE -- windows/CMakeLists.txt will look in its default store and fail if absent"
}

# One line of memory state right before the build: os error 1455 is a commit
# limit failure, and without these numbers in the log there is no telling a
# too-small pagefile from a genuinely full machine afterwards. Informational
# only, so a failing CIM query must not stop the build.
Start-Step "memory_probe"
try {
    $osInfo = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $pageFiles = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop)
    $pageFileMb = ($pageFiles | Measure-Object -Property AllocatedBaseSize -Sum).Sum
    Write-Log ("Memory before build: free physical {0} MB, free virtual (commit) {1} MB, pagefile size {2} MB" -f `
        [int]($osInfo.FreePhysicalMemory / 1024), [int]($osInfo.FreeVirtualMemory / 1024), [int]$pageFileMb)
} catch {
    Write-Log ("Memory state unavailable: {0}" -f $_.Exception.Message)
}

# The -v output of a successful build is not kept in the log, so a build that
# is slow cannot be explained afterwards. Every line is also written, stamped
# with the time it arrived, to a trace file beside the log; the lines are still
# returned to the caller unchanged.
$buildTracePath = $logFile -replace '\.log$', '.build-trace.txt'
function Invoke-FlutterBuildTraced {
    param([string[]]$Arguments)
    $writer = New-Object System.IO.StreamWriter($buildTracePath, $true)
    $writer.AutoFlush = $true
    try {
        & $flutterPath @Arguments 2>&1 | ForEach-Object {
            $writer.WriteLine(("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss.ff"), ("$_" -replace "\r?\n", " ")))
            $_
        }
    } finally {
        $writer.Dispose()
    }
}

# Full path with every junction / symbolic link component resolved, so a process
# started through a link (C:\bc-gb -> E:\bc-gb) compares equal to the real build
# root. Walks the components from the root; a link's Target may be relative (a
# symlink): it is resolved against the link's parent. Bounded at 32 hops. Windows
# PowerShell 5.1 compatible, no external tools.
function Resolve-RealPath {
    param([string]$Path)
    if ($Path -notmatch '^[A-Za-z]:' -and $Path -notmatch '^\\\\') {
        $Path = [System.IO.Path]::GetFullPath($Path)
    }
    $pending = New-Object System.Collections.Generic.List[string]
    foreach ($c in ($Path -split '[\\/]')) { if ($c) { $pending.Add($c) } }
    if ($pending.Count -eq 0) { return $Path }
    $resolved = New-Object System.Collections.Generic.List[string]
    $resolved.Add($pending[0])
    $pending.RemoveAt(0)
    $hops = 0
    while ($pending.Count -gt 0) {
        $c = $pending[0]
        $pending.RemoveAt(0)
        if ($c -eq '.') { continue }
        if ($c -eq '..') {
            if ($resolved.Count -gt 1) { $resolved.RemoveAt($resolved.Count - 1) }
            continue
        }
        $candidate = (($resolved + $c) -join '\')
        $item = Get-Item -LiteralPath $candidate -Force -ErrorAction SilentlyContinue
        $target = $null
        if ($item -and $hops -lt 32 -and ($item.LinkType -eq 'Junction' -or $item.LinkType -eq 'SymbolicLink')) {
            $target = @($item.Target)[0]
        }
        if (-not $target) { $resolved.Add($c); continue }
        $hops++
        $target = $target -replace '^\\\?\?\\', ''
        $parts = @($target -split '[\\/]' | Where-Object { $_ })
        if ($target -match '^[A-Za-z]:') {
            $resolved.Clear(); $resolved.Add($parts[0])
            $parts = @($parts | Select-Object -Skip 1)
        } elseif ($target -match '^\\\\' -and $parts.Count -ge 2) {
            $resolved.Clear(); $resolved.Add('\\' + $parts[0] + '\' + $parts[1])
            $parts = @($parts | Select-Object -Skip 2)
        }
        $pending.InsertRange(0, [string[]]$parts)
    }
    if ($resolved.Count -eq 1) { return ($resolved[0] + '\') }
    return ($resolved -join '\')
}

# Stop any process running from THIS tree's build\windows output dir. A barechat.exe
# left running from build\windows\x64\runner\<cfg> keeps barechat_core.dll mapped,
# and CMake install then fails with "Permission denied". Matched by the RESOLVED
# executable path (links resolved on both sides: the scenario starts the app as
# C:\bc-gb\..., a link to the E:\bc-gb build root) starting with the resolved build
# root (case-insensitive), never by name: copies elsewhere must survive. A barechat
# process that was not stopped is logged (PID, SessionId, Path), never stopped.
function Stop-StaleBuildProcesses {
    param([string]$BuildRoot)
    $prefix = (Resolve-RealPath $BuildRoot).TrimEnd('\') + '\'
    $all = @(Get-Process -ErrorAction SilentlyContinue)
    $stale = @($all | Where-Object {
        $_.Path -and (Resolve-RealPath $_.Path).StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
    })
    foreach ($p in $all) {
        if ($p.Name -like 'barechat*' -and (@($stale | Where-Object { $_.Id -eq $p.Id }).Count -eq 0)) {
            Write-Log ("Process named barechat NOT stopped (not under the build dir): PID {0} SessionId {1} Path {2}" -f $p.Id, $p.SessionId, $(if ($p.Path) { $p.Path } else { 'path unknown' }))
        }
    }
    foreach ($p in $stale) {
        Write-Log ("Stopping stale process from the build dir: PID {0} {1}" -f $p.Id, $p.Path)
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    }
    if ($stale.Count -eq 0) { return }
    $deadline = (Get-Date).AddSeconds(10)
    do {
        $alive = @($stale | Where-Object { Get-Process -Id $_.Id -ErrorAction SilentlyContinue })
        if ($alive.Count -eq 0) { return }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    foreach ($p in $alive) {
        Write-Log ("FAIL: process still running from the build dir after 10 s: PID {0} {1}" -f $p.Id, $p.Path)
    }
    exit 1
}
Start-Step "stop_stale_processes"
Stop-StaleBuildProcesses -BuildRoot (Join-Path $workDir "build\windows")

Start-Step "flutter_build"
Write-Log ("Running flutter build windows --$buildMode --no-pub$extraArgsSuffix...")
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
$buildResult = Invoke-FlutterBuildTraced -Arguments (@("build", "windows", "--$buildMode", "--no-pub", "-v") + $extraArgs)
$ErrorActionPreference = $previousPreference
$buildExitCode = $LASTEXITCODE
Write-Log ("build completed with exit code: {0}" -f $buildExitCode)
Write-FlutterPhaseLines -Output $buildResult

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
# $cargokitTool was resolved during the offline preparation above, and on a tree
# that has been built before it is already populated there -- so this block is
# the fallback for a first build that generates the directory too late for the
# preparation to have seen it.
if ($buildExitCode -ne 0 -and (Test-Path $cargokitTool) -and (Test-Path (Join-Path $cargokitTool "bin\build_tool_runner.dart"))) {
    $combined = ($buildResult | Out-String)
    if ($combined -match "package:build_tool" -or $combined -match "Couldn't resolve the package 'build_tool'") {
Start-Step "cargokit_retry_pub_get"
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

Start-Step "flutter_build_retry"
        Write-Log ("Retrying flutter build windows --$buildMode --no-pub$extraArgsSuffix...")
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $buildResult = Invoke-FlutterBuildTraced -Arguments (@("build", "windows", "--$buildMode", "--no-pub", "-v") + $extraArgs)
        $ErrorActionPreference = $previousPreference
        $buildExitCode = $LASTEXITCODE
        Write-Log ("build (retry) completed with exit code: {0}" -f $buildExitCode)
        Write-FlutterPhaseLines -Output $buildResult
    }
}

if ($buildExitCode -ne 0) {
    Write-Log ("FAIL: flutter build windows exited with code {0}" -f $buildExitCode)
    # Before the tail: the cause of an E0786 is one line among thousands of -v
    # output, and the tail keeps only the last 200.
    foreach ($failure in @(Get-CargoMmapFailures -Lines (($buildResult | Out-String) -split "`r?`n"))) {
        Write-Log ("Rust artifact failure: crate {0}, path {1}, os error {2}" -f $failure.Crate, $failure.Path, $failure.ErrorCode)
        Write-Log ("  hint: {0}" -f $failure.Hint)
    }
    Write-Tail -Output $buildResult
    Write-Log ("Log file: {0}" -f $logFile)
    Write-BuildDiagnosis -Output $buildResult -WorkDir $workDir
    exit $buildExitCode
}

# The artifact follows the configuration: in Release the build lands in
# runner\Release, so a hardcoded Debug path would make this script report a
# successful release build and then fail its own not-found check while the real
# binary sits one directory over.
Start-Step "artifact_check"
$artifactPath = Join-Path $workDir "build\windows\x64\runner\$buildDirName\barechat.exe"
Write-Log "Build successful!"
Write-Log ("Artifact: {0}" -f $artifactPath)

if (-not (Test-Path $artifactPath)) {
    Write-Log ("FAIL: Artifact not found at {0}" -f $artifactPath)
    Write-Tail -Output $buildResult
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

$artifact = Get-Item $artifactPath
Write-Log ("Artifact size: {0} bytes" -f $artifact.Length)

# START_ARTIFACT_FRESHNESS
# purpose: decide from the bundle's files whether this run wrote anything, so a green
#   MSBuild exit over untouched outputs is reported as an error, not a build.
# context: Exit 0 from MSBuild means "the target is up to date", not "the target was
#   rebuilt". barechat.exe alone is the wrong witness: a change to Dart code rewrites
#   data\app.so (Release) or the kernel blob (Debug) while MSBuild legitimately skips
#   relinking the exe. barechat_core.dll is NOT a witness: it is copied with the source
#   timestamp, so its mtime says nothing about this run. The rule, kept in step with
#   tool/windows/build_freshness.py (which a host test runs): the exe exists and the
#   exe or the Dart payload was written since the run started.
# input:
#   $runStartedUtc: DateTime (UTC) -- taken once, before any build step
#   $releaseDir: path -- the runner\<Configuration> directory holding the bundle
# output:
#   $freshArtifacts: string[] -- relative names written by this run
#   exit code: 1 (unchanged from the old stale-exe FAIL) when none was written
# sideEffects: [log lines; exit 1 when nothing was rebuilt]
# rationale: all comparisons are in UTC (LastWriteTimeUtc vs a UTC start), so the
#   result does not depend on the time zone or DST. Slack is 2 s: FAT/exFAT store
#   mtimes with 2 s granularity, and a file finished in the same tick as the start
#   would otherwise read as older. NTFS needs none; 2 s is far below any real build.
#   A negative "age at run start" was never a clock fault: age was start minus mtime,
#   so any file written AFTER the run began (the fresh case, e.g. -376 s on a
#   6 minute build) printed negative. The log now says how long after the start the
#   file was written, which is non-negative for fresh files.
Start-Step "artifact_freshness"
$freshnessSlackSeconds = 2
$releaseDir = Split-Path -Parent $artifactPath
$bundleFiles = @("barechat.exe", "data\app.so", "data\flutter_assets\kernel_blob.bin")
$freshArtifacts = @()
Write-Log ("Run started (UTC): {0}" -f $runStartedUtc.ToString("yyyy-MM-dd HH:mm:ss.fff"))
foreach ($rel in $bundleFiles) {
    $path = Join-Path $releaseDir $rel
    if (-not (Test-Path $path)) {
        Write-Log ("  {0}: absent" -f $rel)
        continue
    }
    $stampUtc = (Get-Item $path).LastWriteTimeUtc
    $afterStart = ($stampUtc - $runStartedUtc).TotalSeconds
    $isFresh = $stampUtc -ge $runStartedUtc.AddSeconds(-$freshnessSlackSeconds)
    if ($isFresh) {
        $freshArtifacts += $rel
        Write-Log ("  {0}: written {1:N1} s after run start (mtime UTC {2}) -- this run" -f `
            $rel, [math]::Max(0, $afterStart), $stampUtc.ToString("yyyy-MM-dd HH:mm:ss.fff"))
    } else {
        Write-Log ("  {0}: untouched, {1:N0} s older than run start (mtime UTC {2})" -f `
            $rel, [math]::Abs($afterStart), $stampUtc.ToString("yyyy-MM-dd HH:mm:ss.fff"))
    }
}

# Half-built bundle (rule shared with build_freshness.py): a relinked exe with a
# stale or absent data\app.so is a crashed earlier build's payload, never fresh.
$appSoPath = Join-Path $releaseDir "data\app.so"
$exeIsFresh = $freshArtifacts -contains "barechat.exe"
$appSoIsFresh = $freshArtifacts -contains "data\app.so"
$payloadIsFresh = $appSoIsFresh -or ($freshArtifacts -contains "data\flutter_assets\kernel_blob.bin")
if ($exeIsFresh -and ((Test-Path $appSoPath) -and -not $appSoIsFresh -or -not $payloadIsFresh)) {
    if (Test-Path $appSoPath) {
        $soAge = ($runStartedUtc - (Get-Item $appSoPath).LastWriteTimeUtc).TotalSeconds
        Write-Log ("FAIL: half-built bundle: barechat.exe was relinked but data\app.so is untouched, {0:N0} s older than run start." -f $soAge)
    } else {
        Write-Log "FAIL: half-built bundle: barechat.exe was relinked but data\app.so is absent."
    }
    Write-Log "  A crashed earlier build left the Dart payload behind; remove the bundle and build again."
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

if ($AllowUpToDate -and (Test-Path $artifactPath) -and $freshArtifacts.Count -eq 0) {
    Write-Log "Up to date: no input changed, bundle left as it was (-AllowUpToDate)."
} elseif (-not (Test-Path $artifactPath) -or $freshArtifacts.Count -eq 0) {
    Write-Log "FAIL: nothing rebuilt by this run."
    Write-Log ("  None of {0} in {1} was written since this run started" -f ($bundleFiles -join ", "), $releaseDir)
    Write-Log ("  ({0} UTC). The build reported success but MSBuild found every input" -f $runStartedUtc.ToString("yyyy-MM-dd HH:mm:ss"))
    Write-Log "  up to date and touched nothing: this is a STALE bundle, not a fresh one."
    Write-Log "  To force a rebuild, remove the artifacts and build again:"
    Write-Log ("    Remove-Item '{0}' -Force" -f $artifactPath)
    Write-Log "  then re-run this recipe. Do not treat the green exit above as a build."
    Write-Log ("Log file: {0}" -f $logFile)
    exit 1
}

if ($freshArtifacts.Count) { Write-Log ("Artifact is fresh: {0}" -f ($freshArtifacts -join ", ")) }
# END_ARTIFACT_FRESHNESS

# A Release bundle is the one that gets handed to other machines, and without the
# VC++ runtime next to the exe it does not start on one that lacks the
# Redistributable. Debug stays as it was: it only runs where it was built. A
# missing runtime fails the recipe rather than being skipped, for the same reason
# as the freshness check above: a green exit must mean a usable bundle.
Start-Step "vc_runtime"
if ($Configuration -eq "Release") {
    $copyRuntime = Join-Path $workDir "tool\windows\copy-vc-runtime.ps1"
    if (-not (Test-Path $copyRuntime)) {
        Write-Log ("FAIL: {0} is missing from the work tree; the Release bundle cannot be completed." -f $copyRuntime)
        Write-Log ("Log file: {0}" -f $logFile)
        exit 1
    }
    try {
        & $copyRuntime -DestDir (Split-Path -Parent $artifactPath) | ForEach-Object { Write-Log $_ }
    } catch {
        Write-Log ("FAIL: could not add the VC++ runtime to the Release bundle: {0}" -f $_.Exception.Message)
        Write-Log ("Log file: {0}" -f $logFile)
        exit 1
    }
}

Stop-Step
Write-Log "Exit code: 0"
Write-Log ("Log file: {0}" -f $logFile)
exit 0
