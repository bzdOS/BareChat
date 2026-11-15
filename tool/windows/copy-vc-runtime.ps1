# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# Copies the Visual C++ runtime next to barechat.exe, from the Redist folder of
# the installed Visual Studio / Build Tools. Nothing is downloaded.
#
# Why it is needed: the exe and its DLLs are built /MD, and without these four
# files they do not start on a Windows that has no VC++ Redistributable
# installed ("vcruntime140.dll was not found"). Linking the CRT statically is
# not an option, because the Flutter plugins are built /MD and a mixed CRT is
# worse than a missing one. So the runtime ships app-local, which is what
# Microsoft documents as supported for exactly this case.
#
# The four files are what dumpbin /dependents reports for the exe and its
# DLLs: vcruntime140.dll, vcruntime140_1.dll, msvcp140.dll (nearly all of them)
# and msvcp140_1.dll (onnxruntime.dll). A missing one is a hard failure, not a
# skipped copy: a silent skip is a bundle that builds green and then does not
# start on a clean machine, which is the failure this script exists to prevent.
#
# Used by tool\windows\build.ps1 and by the release workflow, so there is one
# place that decides which files and from where. Dot-source it to get the
# functions without running the copy (the tests do).

param(
    # The directory holding barechat.exe, i.e. the Release bundle.
    [string]$DestDir,
    # Where vswhere lives; empty means the fixed path Visual Studio installs it at.
    [string]$VswherePath = "",
    # Skips vswhere and uses this installation root. For tests, and for a guest
    # whose vswhere is missing but whose Build Tools are not.
    [string]$InstallationPath = ""
)

$vcRuntimeFiles = @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll")

# Forward slashes in the joins below are deliberate: Windows accepts them, and it
# keeps the function runnable under pwsh on Linux against a fake tree.
function Find-VcCrtDirectory {
    param([string]$VswherePath, [string]$InstallationPath)

    if (-not $InstallationPath) {
        if (-not $VswherePath) {
            $VswherePath = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
        }
        if (-not (Test-Path -LiteralPath $VswherePath)) {
            throw "vswhere.exe not found at '$VswherePath'; install Visual Studio or the Build Tools with the C++ workload, or pass -InstallationPath."
        }
        $found = @(& $VswherePath -latest -products '*' -property installationPath) |
            Where-Object { $_ -and $_.Trim() } | Select-Object -First 1
        if (-not $found) {
            throw "vswhere reported no Visual Studio installation."
        }
        $InstallationPath = $found.Trim()
    }

    $msvcRoot = Join-Path $InstallationPath "VC/Redist/MSVC"
    if (-not (Test-Path -LiteralPath $msvcRoot)) {
        throw "No VC\Redist\MSVC directory under '$InstallationPath'; the C++ workload is not installed there."
    }

    # Newest version first, and only version-named directories: the folder also
    # holds non-version entries that must not be mistaken for a Redist.
    $versions = @(Get-ChildItem -LiteralPath $msvcRoot -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+(\.\d+)?$' } |
        Sort-Object { [version]$_.Name } -Descending)
    foreach ($v in $versions) {
        $crt = Join-Path $v.FullName "x64/Microsoft.VC143.CRT"
        if (Test-Path -LiteralPath $crt) {
            return [pscustomobject]@{ Dir = $crt; RedistVersion = $v.Name }
        }
    }
    throw "No x64\Microsoft.VC143.CRT directory under any version in '$msvcRoot'."
}

function Copy-VcRuntime {
    param([string]$DestDir, [string]$VswherePath, [string]$InstallationPath)

    if (-not $DestDir -or -not (Test-Path -LiteralPath $DestDir)) {
        throw "Destination directory '$DestDir' does not exist; build the Release bundle first."
    }
    $crt = Find-VcCrtDirectory -VswherePath $VswherePath -InstallationPath $InstallationPath

    $missing = @($vcRuntimeFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $crt.Dir $_)) })
    if ($missing.Count) {
        throw ("Missing from '{0}': {1}. The bundle would not start on a machine without the VC++ Redistributable." -f $crt.Dir, ($missing -join ", "))
    }

    $described = @()
    foreach ($name in $vcRuntimeFiles) {
        $src = Join-Path $crt.Dir $name
        Copy-Item -LiteralPath $src -Destination (Join-Path $DestDir $name) -Force
        $fileVersion = (Get-Item -LiteralPath $src).VersionInfo.FileVersion
        if (-not $fileVersion) { $fileVersion = "unknown version" }
        $described += ("{0} ({1})" -f $name, $fileVersion)
    }
    return [pscustomobject]@{
        Lines = @(("VC runtime: copied {0} from {1} (Redist {2}) into {3}" -f ($described -join ", "), $crt.Dir, $crt.RedistVersion, $DestDir))
        SourceDir = $crt.Dir
        RedistVersion = $crt.RedistVersion
    }
}

# Dot-sourced: define the functions and stop. Run: do the copy.
if ($MyInvocation.InvocationName -ne ".") {
    $result = Copy-VcRuntime -DestDir $DestDir -VswherePath $VswherePath -InstallationPath $InstallationPath
    $result.Lines
}
