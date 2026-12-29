#!/usr/bin/env bash
# =============================================================================
# Desktop app (Go + native window)
# =============================================================================
# Builds the launcher window into gui/bin/. Two modes:
#
#   ./gui/build.sh              console build — errors and the UI URL print to
#                               the terminal; use this while developing
#   ./gui/build.sh --release    stripped, and no console window on Windows
#
# Requirements
#   A C compiler, because the window is a webview:
#     Windows  Git for Windows (for bash). MinGW-w64 gcc is downloaded into
#              stuff/tools/_mingw when the machine has none; one on PATH is
#              used instead.
#     Linux    gcc, pkg-config and the GTK/WebKitGTK development headers.
#              Whatever is missing is installed with the package manager this
#              distro already has — apt (Debian/Ubuntu), pacman (Arch) or dnf
#              (Fedora) — instead of being left as a Debian-only apt command.
#
#   Go 1.23+ — downloaded from go.dev into stuff/tools/_go/ when the machine has
#   none, so a fresh clone builds with no setup step.
#
# The window uses the engine the machine already has (WebView2 on Windows,
# WebKitGTK on Linux). CGO_ENABLED=0 still builds — it just opens the same UI
# in the default browser instead.
# =============================================================================
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
self="$here/${BASH_SOURCE[0]##*/}"
cd "$here"

# unpack_zip: unzip when present, otherwise PowerShell's zip support.
. "$here/../stuff/scripts/zip.sh"

release=false
for arg in "$@"; do
    case "$arg" in
        --release) release=true ;;
        -h|--help)
            # The block between the second and third rule: what the script is
            # for, the two modes and the requirements. The first block is the
            # title alone.
            awk '/^# =====/ { n++; next } n == 2 { sub(/^# ?/, ""); print }' "$self"
            exit 0
            ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

# move_retry SRC DST — rename a freshly unpacked tree into place. On Windows
# an antivirus scan can hold the new files open for a while, so an immediate
# `mv` fails with "Permission denied". Retry for up to two minutes.
move_retry() {
    local src="$1" dst="$2" tries=60
    while [ "$tries" -gt 0 ]; do
        mv "$src" "$dst" 2>/dev/null && return 0
        if [ "$tries" -eq 60 ]; then
            echo "  the new files are still in use — waiting…" >&2
        fi
        sleep 2
        tries=$((tries - 1))
    done
    return 1
}

# ---------------------------------------------------------------------------
# The C deps the window needs, and who installs them
# ---------------------------------------------------------------------------
# The window is linked with CGO: a C compiler, pkg-config, and the GTK3 and
# WebKitGTK development headers. A missing one is installed with the package
# manager this machine already has, so an Arch box is not handed an apt
# command.

pkg_family() {
    if command -v apt-get >/dev/null 2>&1; then
        echo apt
    elif command -v pacman >/dev/null 2>&1; then
        echo pacman
    elif command -v dnf >/dev/null 2>&1; then
        echo dnf
    else
        echo unknown
    fi
}

# gcc is the name cgo looks for when CC is unset, so that is the one to check.
have_cc() {
    [ -n "${CC:-}" ] || command -v gcc >/dev/null 2>&1
}

have_pkgconfig() {
    command -v pkg-config >/dev/null 2>&1
}

have_gtk() {
    have_pkgconfig && pkg-config --exists gtk+-3.0 2>/dev/null
}

have_webkit() {
    have_pkgconfig || return 1
    pkg-config --exists webkit2gtk-4.0 2>/dev/null && return 0
    pkg-config --exists webkit2gtk-4.1 2>/dev/null
}

# Windows links against WebView2, so only the compiler is checked there.
window_deps_ok() {
    have_cc || return 1
    [ "$(uname -s)" = "Linux" ] || return 0
    have_gtk && have_webkit
}

# WebKitGTK is 4.1 on current releases and 4.0 on older ones, so apt is asked
# which name its repository carries; pacman and dnf have settled on 4.1.
apt_webkit_pkg() {
    if command -v apt-cache >/dev/null 2>&1 &&
       apt-cache show libwebkit2gtk-4.1-dev >/dev/null 2>&1; then
        echo libwebkit2gtk-4.1-dev
    else
        echo libwebkit2gtk-4.0-dev
    fi
}

# The four things under the name this distro gives them.
window_packages() {
    case "$1" in
        apt)    echo "build-essential pkg-config libgtk-3-dev $(apt_webkit_pkg)" ;;
        pacman) echo "gcc pkgconf gtk3 webkit2gtk-4.1" ;;
        dnf)    echo "gcc pkgconf-pkg-config gtk3-devel webkit2gtk4.1-devel" ;;
    esac
}

# can_install: root, or sudo that will not block. A password is only ever
# asked for when there is a terminal to type it into; a scripted or CI run gets
# the command to run by hand instead of a prompt nobody can answer.
can_install() {
    if [ "$(id -u)" -eq 0 ]; then
        return 0
    fi
    command -v sudo >/dev/null 2>&1 || return 1
    sudo -n true 2>/dev/null || [ -t 0 ] || [ -t 2 ]
}

as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

install_window_deps() {
    local packages
    case "$1" in
        apt)
            echo "installing the GTK/WebKitGTK headers with apt…"
            # The WebKitGTK name is picked from the repository, so the lists
            # have to be current before apt-cache is asked.
            as_root apt-get update || true
            packages="$(window_packages apt)"
            as_root apt-get install -y $packages
            ;;
        pacman)
            echo "installing the GTK/WebKitGTK headers with pacman…"
            packages="$(window_packages pacman)"
            if ! as_root pacman -S --needed --noconfirm $packages; then
                # A 404 from every mirror is a sync database that still lists
                # versions the repositories have already replaced — pacman
                # cannot repair that from the local copy, so refresh it and
                # try once more.
                echo "pacman could not fetch those packages — refreshing its database and retrying…"
                as_root pacman -Sy --noconfirm || true
                as_root pacman -S --needed --noconfirm $packages
            fi
            ;;
        dnf)
            echo "installing the GTK/WebKitGTK headers with dnf…"
            packages="$(window_packages dnf)"
            as_root dnf install -y $packages
            ;;
        *)
            return 1
            ;;
    esac
}

# The by-hand version of the same thing, in this machine's package names.
window_deps_hint() {
    case "$(pkg_family)" in
        apt)    echo "  sudo apt install -y $(window_packages apt)" ;;
        pacman) echo "  sudo pacman -S --needed $(window_packages pacman)" ;;
        dnf)    echo "  sudo dnf install -y $(window_packages dnf)" ;;
        *)      echo "  install gcc, pkg-config, and the GTK3 and WebKitGTK development headers" ;;
    esac
}

# ---------------------------------------------------------------------------
# Go: used when present, downloaded when not
# ---------------------------------------------------------------------------
# The launcher is the first command a new clone runs, so "install Go and come
# back" is not an answer. The official tarball is unpacked into
# stuff/tools/_go/ — inside the clone, no root, and found again by every later
# build. The leading underscore matters: the go tool skips such directories,
# so this copy of Go's source tree is not pulled into `go test ./...`. A Go
# already on PATH is used when it is new enough; distro packages are often
# older than go.mod asks for, which is why a too-old one is passed over
# instead of trusted.

tools_dir="$here/../stuff/tools"
local_go="$tools_dir/_go/bin/go"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) local_go="$local_go.exe" ;;
esac

go_required() {
    local req
    req="$(awk '$1 == "go" { print $2; exit }' "$here/../go.mod" 2>/dev/null || true)"
    echo "${req:-1.23}"
}

# version_at_least <have> <want>, both dotted ("1.23", "1.23.4").
version_at_least() {
    awk -v have="$1" -v want="$2" 'BEGIN {
        n = split(have, h, "."); m = split(want, w, ".")
        if (m > n) n = m
        for (i = 1; i <= n; i++) {
            a = (i in h) ? h[i] + 0 : 0
            b = (i in w) ? w[i] + 0 : 0
            if (a > b) exit 0
            if (a < b) exit 1
        }
        exit 0
    }'
}

go_usable() {
    [ -x "$1" ] || return 1
    local v
    v="$("$1" version 2>/dev/null | awk '{ sub(/^go/, "", $3); print $3 }')"
    [ -n "$v" ] || return 1
    version_at_least "$v" "$(go_required)"
}

# fetch_url <url> [outfile]: the body on stdout, or into the file.
fetch_url() {
    if command -v curl >/dev/null 2>&1; then
        if [ -n "${2:-}" ]; then
            # One repainted line: Go is ~70 MB, and a full meter for that is
            # hundreds of lines in the launcher's output.
            curl -fL --retry 2 --progress-bar -o "$2" "$1"
        else
            curl -fsSL --retry 2 "$1"
        fi
    elif command -v wget >/dev/null 2>&1; then
        if [ -n "${2:-}" ]; then
            wget -O "$2" "$1"
        else
            wget -qO- "$1"
        fi
    else
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Checksums: compare a download with the hash its publisher lists
# ---------------------------------------------------------------------------
# Go and WinLibs both publish a SHA-256 next to the file. A download that was
# cut short unpacks into a Go or gcc that fails much later and confusingly, so
# the bytes are compared before anything is unpacked. RRO_NO_CHECKSUM=1 skips
# the comparison, for a mirror that publishes none.
sha256_of() {
    local f="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$f" 2>/dev/null | awk '{ print $1 }'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$f" 2>/dev/null | awk '{ print $1 }'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$f" 2>/dev/null | awk '{ print $NF }'
    else
        return 1
    fi
}

# verify_sha256 FILE EXPECTED LABEL — 0 to keep the file, 1 to delete it. An
# empty or unparsable EXPECTED is not a mismatch: it is reported and let go.
verify_sha256() {
    local f="$1" want got label="$3"
    want="$(printf '%s' "${2:-}" | tr 'A-F' 'a-f' | tr -cd '0-9a-f')"

    if [ "${RRO_NO_CHECKSUM:-}" = 1 ]; then
        echo "  checksum check skipped for ${label} (RRO_NO_CHECKSUM=1)"
        return 0
    fi
    if [ ${#want} -ne 64 ]; then
        echo "  no published SHA-256 for ${label} — nothing to compare against" >&2
        return 0
    fi
    if ! got="$(sha256_of "$f")"; then
        echo "  no sha256sum, shasum or openssl here — ${label} was not checked" >&2
        return 0
    fi
    if [ "$got" = "$want" ]; then
        return 0
    fi
    echo "  SHA-256 mismatch for ${label}:" >&2
    echo "    expected ${want}" >&2
    echo "    got      ${got}" >&2
    return 1
}

# go_published_sha256 FILE — the hash go.dev lists for that exact filename.
go_published_sha256() {
    fetch_url "https://go.dev/dl/?mode=json&include=all" 2>/dev/null |
        awk -v want="\"$1\"" '
            index($0, "\"filename\": " want) { hit = 1; next }
            hit && /"sha256":/ { gsub(/[",]/, "", $2); print $2; exit }'
}

# The os-arch half of the download name, empty when there is no official
# build for this machine.
go_platform() {
    local os arch
    case "$(uname -s)" in
        Linux*)
            # Termux is Android: its prefix is not an FHS root and Go's Linux
            # tarball is not built for it, but its own package manager has Go.
            case "${PREFIX:-}" in
                *com.termux*) return 1 ;;
            esac
            os=linux
            ;;
        Darwin*) os=darwin ;;
        MINGW*|MSYS*|CYGWIN*) os=windows ;;
        *) return 1 ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64)        arch=amd64 ;;
        i386|i486|i586|i686)  arch=386 ;;
        aarch64|arm64)       arch=arm64 ;;
        armv6l|armv7l)       arch=armv6l ;;
        ppc64le)             arch=ppc64le ;;
        s390x)               arch=s390x ;;
        riscv64)             arch=riscv64 ;;
        *) return 1 ;;
    esac
    if [ "$os" = windows ] && [ "$arch" = armv6l ]; then
        return 1
    fi
    echo "$os-$arch"
}

install_go() {
    local platform ver file url tmp staged

    # A copy left in stuff/tools/go by an earlier run whose rename failed
    # (Windows can hold new files open for a moment) is moved instead of
    # downloading Go again.
    if [ -d "$tools_dir/go" ] && [ ! -e "$tools_dir/_go" ]; then
        staged="$tools_dir/go/bin/go"
        case "$(uname -s)" in
            MINGW*|MSYS*|CYGWIN*) staged="$staged.exe" ;;
        esac
        if go_usable "$staged"; then
            echo "moving the unpacked Go into stuff/tools/_go…"
            if move_retry "$tools_dir/go" "$tools_dir/_go"; then
                echo "installed Go in stuff/tools/_go"
                return 0
            fi
            echo "  The Go files are still in use (an antivirus scan?). Run this again in a minute." >&2
            return 1
        fi
    fi

    if ! platform="$(go_platform)"; then
        echo "Go $(go_required)+ is needed, and there is no download for this platform." >&2
        echo "  Install it from https://go.dev/dl/ and run this again." >&2
        case "${PREFIX:-}" in
            *com.termux*) echo "  On Termux: pkg install golang" >&2 ;;
        esac
        return 1
    fi

    # VERSION?m=text is the smallest way to ask go.dev what "latest" is: two
    # lines, the first being go1.24.5 and the second its release time.
    ver="$(fetch_url "https://go.dev/VERSION?m=text" 2>/dev/null | head -1 | tr -d '\r')" || ver=""
    case "$ver" in
        go1.*) ;;
        *)
            echo "Could not work out the current Go version — go.dev unreachable?" >&2
            echo "  Install Go $(go_required)+ from https://go.dev/dl/ and run this again." >&2
            return 1
            ;;
    esac

    case "$platform" in
        windows-*) file="$ver.$platform.zip" ;;
        *)         file="$ver.$platform.tar.gz" ;;
    esac
    url="https://go.dev/dl/$file"

    echo "go was not found — downloading Go ${ver#go} into stuff/tools/_go…"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/go-download.XXXXXX")" || return 1
    if ! fetch_url "$url" "$tmp/$file"; then
        echo "  The download failed: $url" >&2
        remove_later "$tmp"
        return 1
    fi
    echo "  verifying the download…"
    if ! verify_sha256 "$tmp/$file" "$(go_published_sha256 "$file")" "$file"; then
        echo "  Deleted the bad download. Re-run, or install Go from https://go.dev/dl/" >&2
        remove_later "$tmp"
        return 1
    fi

    mkdir -p "$tools_dir"
    # `go/` is the tarball's own top-level directory, and the old name of the
    # unpacked copy here — both must be gone before unpacking over them.
    rm -rf "$tools_dir/_go" "$tools_dir/go"
    echo "  unpacking Go ${ver#go}…"
    case "$file" in
        *.zip)
            if ! unpack_zip "$tmp/$file" "$tools_dir"; then
                echo "  Could not unpack $file" >&2
                remove_later "$tmp"
                return 1
            fi
            ;;
        *)
            if ! tar -xzf "$tmp/$file" -C "$tools_dir"; then
                echo "  Could not unpack $file" >&2
                remove_later "$tmp"
                return 1
            fi
            ;;
    esac
    remove_later "$tmp"
    if [ -d "$tools_dir/go" ]; then
        if ! move_retry "$tools_dir/go" "$tools_dir/_go"; then
            echo "  Could not move stuff/tools/go to stuff/tools/_go — the new files are still in use." >&2
            echo "  Run this again in a minute." >&2
            return 1
        fi
    fi

    if ! go_usable "$local_go"; then
        echo "  Go unpacked but does not run from $local_go" >&2
        echo "  Install Go $(go_required)+ from https://go.dev/dl/ instead." >&2
        return 1
    fi
    echo "installed Go ${ver#go} in stuff/tools/_go"
}

go_cmd=""
if command -v go >/dev/null 2>&1 && go_usable "$(command -v go)"; then
    go_cmd="$(command -v go)"
elif go_usable "$local_go"; then
    go_cmd="$local_go"
else
    install_go || exit 1
    go_cmd="$local_go"
fi
export PATH="$(dirname "$go_cmd"):$PATH"

# ---------------------------------------------------------------------------
# MinGW-w64: the C compiler a Windows build links the window with
# ---------------------------------------------------------------------------
# Windows has no compiler of its own, and sending a fresh clone through MSYS2
# plus pacman is a second installation just to get gcc. WinLibs publishes the
# same MinGW-w64 build as a zip, so no installer or MSYS2 shell is needed.
# unpack_zip uses unzip when present, otherwise PowerShell. It lives in
# stuff/tools/_mingw next to Go, with the same leading underscore so
# `go test ./...` ignores it.
local_mingw="$tools_dir/_mingw"
local_gcc="$local_mingw/bin/gcc.exe"

mingw_usable() {
    [ -x "$local_gcc" ] && "$local_gcc" --version >/dev/null 2>&1
}

# MinGW-w64 passes default-manifest.o to the linker without quoting its own
# path, so a toolchain under a folder with spaces fails every link with
# "cannot find C:/...". The object is optional — ld supplies a default
# manifest anyway — so move it aside when the path has a space. A clone in a
# path without spaces is left untouched.
mingw_fix_space_path() {
    case "$local_mingw" in
        *" "*) ;;
        *) return 0 ;;
    esac
    local manifest
    for manifest in "$local_mingw"/*-w64-mingw32/lib/default-manifest.o; do
        [ -f "$manifest" ] || continue
        move_retry "$manifest" "$manifest.disabled" || return 1
    done
}

# The newest release's zip. The API can be rate-limited per IP, and a fresh
# install should not fail because of that, so a pinned release is the fallback.
# RRO_MINGW_URL overrides both (a mirror, or a local file in a test).
mingw_url() {
    local json url
    if [ -n "${RRO_MINGW_URL:-}" ]; then
        echo "$RRO_MINGW_URL"
        return 0
    fi
    json="$(fetch_url "https://api.github.com/repos/brechtsanders/winlibs_mingw/releases/latest" 2>/dev/null)" || json=""
    url="$(printf '%s\n' "$json" |
        grep -oE 'https://[^"]+winlibs-x86_64-posix-seh[^"]+mingw-w64ucrt[^"]+\.zip"' |
        grep -v -- '-llvm-' | head -1 | tr -d '"')"
    if [ -n "$url" ]; then
        echo "$url"
        return 0
    fi
    echo "https://github.com/brechtsanders/winlibs_mingw/releases/download/16.2.0posix-23.1.3-14.0.0-ucrt-r3/winlibs-x86_64-posix-seh-gcc-16.2.0-mingw-w64ucrt-14.0.0-r3.zip"
}

install_mingw() {
    local url file tmp src

    case "$(uname -m)" in
        x86_64|amd64) ;;
        *)
            echo "No automatic MinGW-w64 for $(uname -m); install one and put its bin on PATH." >&2
            return 1
            ;;
    esac
    url="$(mingw_url)"
    file="${url##*/}"
    echo "gcc was not found — downloading MinGW-w64 ($file) into stuff/tools/_mingw…"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/mingw-download.XXXXXX")" || return 1
    if ! fetch_url "$url" "$tmp/$file"; then
        echo "  The download failed:" >&2
        echo "  $url" >&2
        remove_later "$tmp"
        return 1
    fi
    echo "  verifying the download…"
    if ! verify_sha256 "$tmp/$file" \
        "$(fetch_url "${url}.sha256" 2>/dev/null | awk 'NR == 1 { print $1 }')" "$file"; then
        echo "  Deleted the bad download. Run this again to fetch it fresh." >&2
        remove_later "$tmp"
        return 1
    fi
    echo "  unpacking MinGW-w64…"
    if ! unpack_zip "$tmp/$file" "$tmp/unpack"; then
        echo "  Could not unpack $file" >&2
        remove_later "$tmp"
        return 1
    fi

    # The archive's top level is mingw64/ (mingw32/ on the 32-bit build).
    # Finding bin/gcc.exe is more dependable than trusting the name.
    src="$(find "$tmp/unpack" -path '*/bin/gcc.exe' -print -quit 2>/dev/null)"
    if [ -z "$src" ]; then
        echo "  $file does not contain bin/gcc.exe" >&2
        remove_later "$tmp"
        return 1
    fi
    src="$(dirname "$(dirname "$src")")"

    mkdir -p "$tools_dir"
    rm -rf "$local_mingw"
    if ! move_retry "$src" "$local_mingw"; then
        echo "  Could not move MinGW-w64 into stuff/tools/_mingw — the new files are still in use." >&2
        echo "  Run this again in a minute." >&2
        remove_later "$tmp"
        return 1
    fi
    remove_later "$tmp"
    mingw_fix_space_path || return 1
    if ! mingw_usable; then
        echo "  MinGW unpacked but gcc does not run from $local_gcc" >&2
        return 1
    fi
    echo "installed MinGW-w64 in stuff/tools/_mingw"
}

# A copy downloaded on an earlier run is found and used again without asking
# GitHub, the network or the user anything.
if mingw_usable; then
    mingw_fix_space_path || true
    export PATH="$local_mingw/bin:$PATH"
fi

# Only the CGO build links a window; the browser build needs none of this.
cgo=1
if [ "${CGO_ENABLED:-1}" = "0" ]; then
    cgo=0
fi

if [ "$cgo" = "1" ] && ! window_deps_ok; then
    case "$(uname -s)" in
        MINGW*|MSYS*|CYGWIN*)
            # Windows needs only the compiler, and it is a download rather
            # than a package manager: no root, no MSYS2 shell, no PATH edit.
            install_mingw || true
            if mingw_usable; then
                export PATH="$local_mingw/bin:$PATH"
            fi
            ;;
        *)
            if [ "$(uname -s)" = "Linux" ] && [ "$(pkg_family)" != "unknown" ] && can_install; then
                echo "the window is missing a C compiler, pkg-config or the GTK/WebKitGTK headers."
                install_window_deps "$(pkg_family)" || true
            fi
            ;;
    esac
    if ! window_deps_ok; then
        case "$(uname -s)" in
            MINGW*|MSYS*|CYGWIN*)
                echo "A C compiler is missing: the window is built with CGO." >&2
                echo "  The automatic MinGW-w64 download failed; check the message above." >&2
                echo "  Or install one by hand: winget install MSYS2.MSYS2, then" >&2
                echo "  pacman -S mingw-w64-x86_64-gcc (and put mingw64\\bin on PATH)." >&2
                ;;
            *)
                echo "The window's build dependencies are still missing." >&2
                window_deps_hint >&2
                if [ "$(pkg_family)" = "pacman" ]; then
                    echo "  (a 404 from every mirror means the sync database is stale: sudo pacman -Syu)" >&2
                fi
                ;;
        esac
        echo "Or build without a window: CGO_ENABLED=0 ./gui/build.sh" >&2
        exit 1
    fi
fi

ext=""
ldflags="-s -w"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        ext=".exe"
        # Only a native-window build can run without a console. A browser build
        # keeps it, because that is where the URL is printed and Ctrl+C stops
        # it. It also lets the launcher tell the two apart by the PE subsystem:
        # a browser build marked windowsgui would look like a window build and
        # never be rebuilt.
        if [ "$release" = "true" ] && [ "$cgo" = "1" ]; then
            # No console window behind the app in a release build.
            ldflags="$ldflags -H windowsgui"
        fi
        ;;
esac

# webview_go asks pkg-config for webkit2gtk-4.0 by name. Ubuntu 24.04+ and
# Fedora 40+ ship only 4.1, which is ABI-compatible for our use; a two-line .pc
# shim makes the requested name resolve instead of failing the build. A build
# without CGO imports no webview at all, so it needs none of this.
if [ "$cgo" = "1" ] && [ "$(uname -s)" = "Linux" ] && command -v pkg-config >/dev/null 2>&1; then
    if ! pkg-config --exists webkit2gtk-4.0 2>/dev/null; then
        if pkg-config --exists webkit2gtk-4.1 2>/dev/null; then
            shim="$here/.pkgconfig"
            mkdir -p "$shim"
            cat > "$shim/webkit2gtk-4.0.pc" <<'PC'
Name: webkit2gtk-4.0
Description: shim so webview_go's pkg-config name resolves to webkit2gtk-4.1
Version: 2.40.0
Requires: webkit2gtk-4.1
PC
            export PKG_CONFIG_PATH="$shim${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
            echo "note: using webkit2gtk-4.1 through a pkg-config shim"
        else
            echo "WebKitGTK development headers are missing." >&2
            window_deps_hint >&2
            echo "  (or build without a window: CGO_ENABLED=0 ./gui/build.sh)" >&2
            exit 1
        fi
    fi
fi

mkdir -p bin
CGO_ENABLED=$cgo go build -trimpath -ldflags "$ldflags" -o "bin/treble-rro-creator-gui$ext" .
echo "built gui/bin/treble-rro-creator-gui$ext"
