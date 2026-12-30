# ---------------------------------------------------------------------------
# unzipdir.ps1 - extract a zip archive into a directory
# ---------------------------------------------------------------------------
# The Windows fallback for unpack_zip when Git for Windows has no unzip on PATH.
# It uses the .NET zip classes Windows already ships, so the launcher and the
# build tools can install themselves on a fresh machine with no extra program.
#
# The per-entry loop runs in compiled C#: the same loop written in PowerShell
# takes minutes for the Go or MinGW archives, which looks like a hang. A path
# that escapes the destination (zip slip) stops the extraction.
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

$source = @'
using System;
using System.IO;
using System.IO.Compression;

public static class RroUnzip {
    public static void Extract(string archive, string dest) {
        string root = Path.GetFullPath(dest)
            .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            + Path.DirectorySeparatorChar;
        using (ZipArchive zip = ZipFile.OpenRead(archive)) {
            foreach (ZipArchiveEntry entry in zip.Entries) {
                // Zip entry names always use '/', even on Windows. Treat a
                // backslash as a separator too so a crafted archive cannot
                // escape the destination.
                string rel = entry.FullName.Replace('\\', '/');
                string target = Path.GetFullPath(
                    Path.Combine(root, rel.Replace('/', Path.DirectorySeparatorChar)));
                if (!target.StartsWith(root, StringComparison.OrdinalIgnoreCase)) {
                    throw new InvalidDataException(
                        "Refusing an unsafe path in the archive: " + entry.FullName);
                }
                if (rel.EndsWith("/")) {
                    Directory.CreateDirectory(target);
                    continue;
                }
                string dir = Path.GetDirectoryName(target);
                if (!string.IsNullOrEmpty(dir)) {
                    Directory.CreateDirectory(dir);
                }
                entry.ExtractToFile(target, true);
            }
        }
    }
}
'@

try {
    Add-Type -TypeDefinition $source -ReferencedAssemblies System.IO.Compression, System.IO.Compression.FileSystem
    [RroUnzip]::Extract($archiveFull, $destFull)
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
