#!/usr/bin/env bash
# =============================================================================
# Zip extraction shared by the build scripts and gui/build.sh
# =============================================================================
# Sourced, never run directly. A fresh Windows install may have no `unzip` on
# PATH, so every zip reader falls back to the PowerShell that Windows already
# has (via windows/unzipdir.ps1).
# =============================================================================

# _zip_windows_path PATH — the Windows form of a path in this shell, when the
# platform can give us one (Git Bash: cygpath; WSL: wslpath).
_zip_windows_path() {
    if command -v cygpath >/dev/null 2>&1; then
        cygpath -w "$1"
    elif command -v wslpath >/dev/null 2>&1; then
        wslpath -w "$1"
    else
        printf '%s' "$1"
    fi
}

# _zip_powershell — the first PowerShell that can run on this machine.
_zip_powershell() {
    local c
    for c in powershell.exe powershell pwsh.exe pwsh; do
        if command -v "$c" >/dev/null 2>&1; then
            command -v "$c"
            return 0
        fi
    done
    return 1
}

# unpack_zip ARCHIVE DEST — extract every entry into DEST. Returns non-zero
# when the archive could not be unpacked. Uses unzip when present, then 7-Zip,
# PowerShell (Windows), bsdtar and python3.
unpack_zip() {
    local archive="$1" dest="$2" ps script script_dir
    [ -f "$archive" ] || return 1
    mkdir -p "$dest" || return 1

    if command -v unzip >/dev/null 2>&1 && unzip -q -o "$archive" -d "$dest"; then
        return 0
    fi
    if command -v 7z >/dev/null 2>&1 && 7z x -y "-o$dest" "$archive" >/dev/null; then
        return 0
    fi
    if ps="$(_zip_powershell)"; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        script="$script_dir/../windows/unzipdir.ps1"
        if [ -f "$script" ] && \
           "$ps" -NoProfile -ExecutionPolicy Bypass -File "$(_zip_windows_path "$script")" \
               -Archive "$(_zip_windows_path "$archive")" \
               -Dest "$(_zip_windows_path "$dest")"; then
            return 0
        fi
    fi
    if command -v bsdtar >/dev/null 2>&1 && bsdtar -xf "$archive" -C "$dest"; then
        return 0
    fi
    if command -v python3 >/dev/null 2>&1 && python3 -m zipfile -e "$archive" "$dest" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# remove_later PATH — delete a temporary download or extraction directory
# without making the caller wait. On Windows an antivirus scan can hold a
# freshly extracted archive for minutes; a synchronous removal of it stalls
# the install after it has already finished. The delete runs detached, so the
# install continues; a leftover file in the temp folder is harmless.
remove_later() {
    [ -n "${1:-}" ] && [ -e "$1" ] || return 0
    ( rm -rf "$1" </dev/null >/dev/null 2>&1 & ) || return 0
}
