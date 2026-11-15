# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# Packs the Release bundle into barechat-windows-x64-<version>.zip.
#
# Written against System.IO.Compression directly rather than Compress-Archive
# because Windows PowerShell 5.1's Compress-Archive stores entry names with a
# backslash, which is not what the zip format specifies: extractors on other
# systems then see one flat file per path instead of directories. Entry names
# here are built with forward slashes whatever the PowerShell version.
#
# The archive is checked after it is written: the four VC++ runtime DLLs must
# be in it, because a zip without them looks fine and then does not start on a
# machine that lacks the Redistributable (see copy-vc-runtime.ps1).

param(
    # The Release bundle. Defaults to where `flutter build windows --release` puts it.
    [string]$ReleaseDir = $(Join-Path $PSScriptRoot "../../build/windows/x64/runner/Release"),
    # Where the zip is written.
    [string]$OutDir = $(Join-Path $PSScriptRoot "../.."),
    # x.y.z; read from pubspec.yaml when not given.
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"

$requiredDlls = @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll")

if (-not $Version) {
    $pubspec = Join-Path $PSScriptRoot "../../pubspec.yaml"
    $match = Select-String -Path $pubspec -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
    if (-not $match) { throw "No version: in $pubspec" }
    $Version = $match.Matches[0].Groups[1].Value
}

if (-not (Test-Path -LiteralPath (Join-Path $ReleaseDir "barechat.exe"))) {
    throw "No barechat.exe in '$ReleaseDir'; build the Release bundle first."
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$releaseRoot = (Resolve-Path -LiteralPath $ReleaseDir).Path.TrimEnd('\', '/')
$zipPath = Join-Path (Resolve-Path -LiteralPath $OutDir).Path "barechat-windows-x64-$Version.zip"
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

$zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($file in Get-ChildItem -LiteralPath $releaseRoot -Recurse -File) {
        $entryName = $file.FullName.Substring($releaseRoot.Length).TrimStart('\', '/').Replace('\', '/')
        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zip, $file.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal)
    }
} finally {
    $zip.Dispose()
}

# Read back what was written, not what was intended.
$zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $names = @($zip.Entries | ForEach-Object { $_.FullName })
} finally {
    $zip.Dispose()
}
$backslashed = @($names | Where-Object { $_.Contains('\') })
$absent = @($requiredDlls | Where-Object { $names -notcontains $_ })
# A rejected archive is removed so that nothing downstream can pick it up.
if ($backslashed.Count -or $absent.Count) { Remove-Item -LiteralPath $zipPath -Force }
if ($backslashed.Count) {
    throw ("Archive has entry names with a backslash: {0}" -f ($backslashed -join ", "))
}
if ($absent.Count) {
    throw ("Archive {0} lacks {1}; run copy-vc-runtime.ps1 on the bundle first." -f $zipPath, ($absent -join ", "))
}

$info = Get-Item -LiteralPath $zipPath
Write-Output ("Archive: {0}" -f $info.FullName)
Write-Output ("Size: {0} bytes, {1} entries" -f $info.Length, $names.Count)
Write-Output ("SHA256: {0}" -f (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant())
Write-Output ("VC runtime DLLs present: {0}" -f ($requiredDlls -join ", "))
