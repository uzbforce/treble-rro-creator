# ---------------------------------------------------------------------------
# unzipdir.ps1 - extract a zip archive into a directory
# ---------------------------------------------------------------------------
# The Windows fallback for unpack_zip when Git for Windows has no unzip on PATH.
# It uses the .NET zip classes Windows already ships, so the launcher and the
# build tools can install themselves on a fresh machine with no extra program.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File windows/unzipdir.ps1 `
#       -Archive <file.zip> -Dest <directory>
# ---------------------------------------------------------------------------
param(
    [Parameter(Mandatory = $true)][string]$Archive,
    [Parameter(Mandatory = $true)][string]$Dest
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path -LiteralPath $Archive -PathType Leaf)) {
    Write-Error "Archive not found: $Archive"
    exit 1
}

$archiveFull = [System.IO.Path]::GetFullPath($Archive)
$destFull = [System.IO.Path]::GetFullPath($Dest)
if (-not (Test-Path -LiteralPath $destFull -PathType Container)) {
    New-Item -ItemType Directory -Path $destFull -Force | Out-Null
}
$destRoot = $destFull.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) +
    [System.IO.Path]::DirectorySeparatorChar

$zip = [System.IO.Compression.ZipFile]::OpenRead($archiveFull)
try {
    foreach ($entry in $zip.Entries) {
        # Zip entry names always use '/', even on Windows. Treat a backslash as
        # a separator too so a crafted archive cannot escape the destination.
        $rel = $entry.FullName.Replace('\', '/')
        if ($rel.EndsWith('/')) {
            $dirTarget = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($destFull, $rel.Replace('/', '\')))
            if (-not $dirTarget.StartsWith($destRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Refusing an unsafe path in the archive: $($entry.FullName)"
            }
            if (-not (Test-Path -LiteralPath $dirTarget)) {
                New-Item -ItemType Directory -Path $dirTarget -Force | Out-Null
            }
            continue
        }

        $target = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($destFull, $rel.Replace('/', '\')))
        if (-not $target.StartsWith($destRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing an unsafe path in the archive: $($entry.FullName)"
        }
        $dir = [System.IO.Path]::GetDirectoryName($target)
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
    }
} finally {
    $zip.Dispose()
}
