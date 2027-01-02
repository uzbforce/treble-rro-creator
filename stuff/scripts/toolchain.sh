#!/usr/bin/env bash
# =============================================================================
# Treble Overlay — toolchain installer and verifier
# =============================================================================
# Sourced by build.sh. Nothing here runs on its own.
#
#   ./build.sh            installs whatever is missing (sensible defaults)
#   ./build.sh setup      interactive installer (pick distro / resource version)
#   ./build.sh doctor     read-only check, exits 0 when a build would work
# =============================================================================

# ---------------------------------------------------------------------------
# Downloads: curl, or wget when curl cannot start
# ---------------------------------------------------------------------------
# Termux ships curl as a binary linked against its rolling libcurl, and an
# interrupted `pkg upgrade` leaves it unable to start at all:
#   CANNOT LINK EXECUTABLE "curl": cannot locate symbol "SSL_set_quic_..."
# `command -v curl` still succeeds, so every download then failed with a message
# about Google having moved its files. wget comes from the same repo and still
# runs, so each download tries curl and then wget, and keeps the last error in
# NET_ERROR so the caller can say what actually broke.
NET_ERROR=""

net_get() {
    local url="$1" out="$2" log tool
    log="${TMPDIR:-/tmp}/.treble-net-$$.log"
    NET_ERROR=""
    : > "$log" 2>/dev/null || true

    for tool in curl wget; do
        command -v "$tool" >/dev/null 2>&1 || continue
        rm -f "$out"
        if [ "$tool" = "curl" ]; then
            curl --fail --location --silent --show-error --retry 2 \
                --connect-timeout 20 --max-time 300 "$url" -o "$out" 2>"$log" \
                && { rm -f "$log"; return 0; }
        else
            wget --quiet --tries=2 --timeout=60 --output-document="$out" "$url" \
                2>"$log" && { rm -f "$log"; return 0; }
        fi
        # Keep every attempt: when curl cannot start and wget then 404s, the
        # link error is the one that explains it, so it must not be overwritten.
        local said
        said="$( { tr '\n' ' ' < "$log" 2>/dev/null || true; } | cut -c1-200 )"
        [ -n "$said" ] || said="could not download it"
        NET_ERROR="${NET_ERROR}${NET_ERROR:+ | }${tool}: ${said}"
    done

    rm -f "$log"
    rm -f "$out"
    return 1
}

# net_cat URL — the same fallback for a small read onto stdout.
net_cat() {
    local out
    if command -v curl >/dev/null 2>&1 && \
       out="$(curl --fail --location --silent --max-time 60 "$1" 2>/dev/null)"; then
        printf '%s' "$out"
        return 0
    fi
    if command -v wget >/dev/null 2>&1 && \
       out="$(wget --quiet --timeout=60 -O - "$1" 2>/dev/null)"; then
        printf '%s' "$out"
        return 0
    fi
    return 1
}

# net_why — the likely fix for the last net_get failure, already indented.
net_why() {
    local short
    short="$(printf '%s' "$NET_ERROR" | cut -c1-150)"

    case "$NET_ERROR" in
        *"CANNOT LINK EXECUTABLE"*|*"cannot locate symbol"*)
            echo "  curl on this system cannot start (a package upgrade left it broken)."
            echo "  Fix: pkg upgrade -y   (or: apt update && apt full-upgrade)"
            echo "  If wget is not installed either: pkg install wget"
            ;;
        *resolve*|*Resolving*|*"name resolution"*|*"Connection refused"*|*"timed out"*|*timeout*)
            echo "  Google could not be reached from here: ${short}"
            if $IS_TERMUX; then
                echo "  A stale mirror causes this on Termux — run: termux-change-repo"
            fi
            ;;
        "")
            echo "  Neither curl nor wget could download it — install one of them."
            ;;
        *)
            echo "  ${short}"
            ;;
    esac
}

# ---------------------------------------------------------------------------
# Checksums: a download is compared before it is unpacked
# ---------------------------------------------------------------------------
# A download cut short, and a mirror serving something else, both unpack into a
# toolchain that breaks later inside aapt2 with a message that explains nothing.
# Go, Google Maven and WinLibs each publish a SHA-256 next to the file, so the
# bytes on disk are compared with the published hash first. Google publishes no
# hash for the legacy platform-*-r*.zip archives; those are zips with a CRC per
# entry, which the zip reader verifies while extracting, so a damaged one still fails.
#
# RRO_NO_CHECKSUM=1 skips the comparison, for a mirror that publishes no hash.

# hash_of FILE ALGO — sha1 or sha256 as hex, nothing when this machine has no
# tool for it. sha256sum/shasum/openssl, whichever exists first.
hash_of() {
    local f="$1" algo="${2:-sha256}" bits
    case "$algo" in
        sha1)   bits=1 ;;
        sha256) bits=256 ;;
        *) return 1 ;;
    esac
    if command -v "${algo}sum" >/dev/null 2>&1; then
        "${algo}sum" "$f" 2>/dev/null | awk '{ print $1 }'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a "$bits" "$f" 2>/dev/null | awk '{ print $1 }'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -"$algo" "$f" 2>/dev/null | awk '{ print $NF }'
    else
        return 1
    fi
}

# verify_hash FILE EXPECTED [LABEL] [ALGO] — 0 to keep the file, 1 to delete it.
# EXPECTED may be empty or unparsable (a 404 page, a publisher with no hash);
# that is not a mismatch, and the caller says so instead of failing the build.
# The algorithm comes from ALGO, else from the hash length (40 sha1, 64 sha256).
verify_hash() {
    local f="$1" want got algo="${4:-}" label="${3:-$(basename "$1")}"
    want="$(printf '%s' "${2:-}" | tr 'A-F' 'a-f' | tr -cd '0-9a-f')"
    [ -n "$algo" ] || { [ ${#want} -eq 40 ] && algo=sha1 || algo=sha256; }

    if [ "${RRO_NO_CHECKSUM:-}" = 1 ]; then
        info "Skipped the checksum for ${label} (RRO_NO_CHECKSUM=1)"
        return 0
    fi
    if [ -z "$want" ] || { [ "$algo" = sha1 ] && [ ${#want} -ne 40 ]; } || \
       { [ "$algo" = sha256 ] && [ ${#want} -ne 64 ]; }; then
        warn "No published checksum for ${label} — nothing to compare against"
        return 0
    fi
    if ! got="$(hash_of "$f" "$algo")"; then
        warn "This machine has no ${algo} tool — ${label} was not checked"
        return 0
    fi
    if [ "$got" = "$want" ]; then
        ok "Checksum matches for ${label}"
        return 0
    fi
    err "Checksum mismatch for ${label} — the file on disk is not the one published"
    echo "      expected ${want}" >&2
    echo "      got      ${got}" >&2
    return 1
}

# published_sha256 URL — the "<hash>  <name>" text Google Maven and WinLibs
# serve as FILE.sha256, or nothing when the link has no such sibling.
published_sha256() {
    local url="$1" text
    text="$(net_cat "${url}.sha256" 2>/dev/null || true)"
    printf '%s' "$text" | awk '/^[0-9a-fA-F]{64}/ { print $1; exit }'
}

# build_tools_sha1 API — the SHA-1 Google lists for build-tools_r<API>_windows.zip
# in repository2-3.xml. Pinned rather than fetched: the index is 400 KB, and an
# outdated pin fails loudly instead of quietly trusting whatever arrived.
build_tools_sha1() {
    case "$1" in
        36) echo f16ccffd34de8790dede813a6c7d8e2c11a27b50 ;;
        35) echo af059bb67cf7786f45ee0db85e2d24985df1b4b6 ;;
        34) echo 62cfde1b6fcc3ad12a4d2ba1b537e752768bfd47 ;;
        *)  return 0 ;;
    esac
}

# ---------------------------------------------------------------------------
# Windows: Google build-tools zip
# ---------------------------------------------------------------------------
# Git for Windows ships bash and coreutils, but no aapt2/zipalign/apksigner.
# Google's Windows build-tools zip contains all three, so one download covers
# the whole toolchain.
install_windows_tools() {
    mkdir -p "$TOOLS_DIR"

    if ! command -v curl >/dev/null 2>&1; then
        err "curl not found — reinstall Git for Windows (it bundles curl)"
        return 1
    fi
    if ! command -v java >/dev/null 2>&1; then
        err "Java not found — apksigner needs a JDK (17 or newer)."
        echo "      Install one: https://adoptium.net/"
        echo "      or:          winget install EclipseAdoptium.Temurin.17.JDK"
        echo "      Then re-run: build.cmd"
        return 1
    fi

    local tmp_zip="${TMPDIR:-/tmp}/build-tools-win.$$.zip"
    local api="" url=""

    info "Downloading Android build-tools for Windows..."
    for api in 36 35 34; do
        url="https://dl.google.com/android/repository/build-tools_r${api}_windows.zip"
        info "  Trying build-tools r${api}..."
        if curl --fail -L --retry 2 "$url" -o "$tmp_zip" 2>/dev/null; then
            break
        fi
        api=""
    done

    if [ -z "$api" ]; then
        err "Could not download the Windows build-tools."
        info "Install Android SDK build-tools and add its folder to PATH, or copy"
        info "aapt2.exe and zipalign.exe into stuff/tools/ and re-run build.cmd."
        remove_later "$tmp_zip"
        return 1

    fi

    if ! verify_hash "$tmp_zip" "$(build_tools_sha1 "$api")" \
        "build-tools r${api} for Windows"; then
        remove_later "$tmp_zip"
        return 1
    fi

    rm -rf "${TOOLS_DIR}/build-tools-win"
    mkdir -p "${TOOLS_DIR}/build-tools-win"
    if ! unpack_zip "$tmp_zip" "${TOOLS_DIR}/build-tools-win"; then
        err "Failed to extract the build-tools archive"
        remove_later "$tmp_zip"
        return 1
    fi
    remove_later "$tmp_zip"

    local bt_dir
    bt_dir=$(ls -d "${TOOLS_DIR}/build-tools-win/"* 2>/dev/null | head -1)
    if [ -z "$bt_dir" ]; then
        err "Unexpected build-tools archive layout"
        return 1
    fi
    ok "build-tools r${api} downloaded"

    local installed=false exe
    for exe in aapt2.exe zipalign.exe; do
        if [ -f "${bt_dir}/${exe}" ]; then
            cp "${bt_dir}/${exe}" "${TOOLS_DIR}/${exe}"
            ok "Installed ${exe}"
            installed=true
        else
            warn "${exe} not found in the build-tools package"
        fi
    done

    # A Linux aapt2/zipalign left in stuff/tools/ by a WSL/Kali run of this project
    # would shadow the .exe installed above and break the build with
    # "cannot execute binary file".
    local stale
    for stale in "${TOOLS_DIR}/aapt2" "${TOOLS_DIR}/zipalign"; do
        if [ -f "$stale" ] && [ "$(classify_binary "$stale")" = "linux-elf" ]; then
            rm -f "$stale"
            warn "Removed stale Linux binary ${stale#"${TOOLS_DIR}"/} (it shadowed the Windows one)"
        fi
    done

    # apksigner: bash does not resolve .bat files, so wrap the jar in a small
    # shell script — `apksigner ...` then behaves exactly like on Linux.
    if [ -f "${bt_dir}/lib/apksigner.jar" ]; then
        cp "${bt_dir}/lib/apksigner.jar" "${TOOLS_DIR}/apksigner.jar"
        cat > "${TOOLS_DIR}/apksigner" << 'APKSIGNER_EOF'
#!/bin/sh
# Generated by build.sh — runs the build-tools apksigner jar.
here=$(cd "$(dirname "$0")" && pwd)
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) here=$(cygpath -w "$here") ;;
esac
exec java -jar "$here/apksigner.jar" "$@"
APKSIGNER_EOF
        chmod +x "${TOOLS_DIR}/apksigner"
        ok "Installed apksigner (java -jar stuff/tools/apksigner.jar)"
        installed=true
    else
        warn "apksigner.jar not found in the build-tools package"
    fi

    # Everything needed is copied into stuff/tools/; drop the ~120 MB extraction.
    rm -rf "${TOOLS_DIR}/build-tools-win"

    $installed
}

# ---------------------------------------------------------------------------
# Resource dictionary (framework-res.apk)
# ---------------------------------------------------------------------------
# aapt2 needs the platform resource table to resolve android:* IDs. Android 13
# is the most reliable version and links overlays for 13 through 16.
download_platform_resources() {
    local sdk_ver="$1"
    mkdir -p "$TOOLS_DIR"

    local tmp_zip="${TMPDIR:-/tmp}/platform-resources.$$.zip"
    local rev url revs success=false

    # Only these archive names exist in Google's repository (API 34 is published
    # as 34-ext7_r*, not 34_r*, so "Download Android 14" could never work).
    case "$sdk_ver" in
        34) revs="ext7_r02 ext7_r01 ext8_r01" ;;
        *)  revs="r02 r01" ;;
    esac

    info "Downloading Android ${sdk_ver} resources from Google..."
    for rev in $revs; do
        url="https://dl.google.com/android/repository/platform-${sdk_ver}_${rev}.zip"
        net_get "$url" "$tmp_zip" || continue
        # A downloader can exit 0 after writing an error page; a zip starts "PK".
        if [ "$(head -c 2 "$tmp_zip" 2>/dev/null)" != "PK" ]; then
            NET_ERROR="the server answered with something that is not a zip"
            remove_later "$tmp_zip"
            continue
        fi
        success=true
        ok "Downloaded platform-${sdk_ver}_${rev}.zip"
        break
    done

    if [ "$success" != "true" ]; then
        err "Could not download the Android ${sdk_ver} resources."
        net_why
        info "Another route: option 5 in ./build.sh setup copies the file from the phone."
        remove_later "$tmp_zip"
        return 1
    fi

    info "Extracting android.jar (resource table)..."
    local extracted_jar=false
    if command -v unzip >/dev/null 2>&1 && \
       unzip -j -o "$tmp_zip" "*/android.jar" -d "$TOOLS_DIR/" >/dev/null 2>&1; then
        extracted_jar=true
    fi
    if [ "$extracted_jar" != true ]; then
        local unpack_dir="${TMPDIR:-/tmp}/platform-unpack.$$" jar=""
        remove_later "$unpack_dir"
        if unpack_zip "$tmp_zip" "$unpack_dir"; then
            jar="$(find "$unpack_dir" -type f -name android.jar -print -quit 2>/dev/null || true)"
            if [ -n "$jar" ] && cp "$jar" "$TOOLS_DIR/android.jar"; then
                extracted_jar=true
            fi
        fi
        remove_later "$unpack_dir"
    fi
    if [ "$extracted_jar" != true ]; then
        err "Could not extract android.jar from the platform archive"
        remove_later "$tmp_zip"
        return 1
    fi
    if [ ! -f "$TOOLS_DIR/android.jar" ]; then
        err "The archive did not contain android.jar"
        remove_later "$tmp_zip"
        return 1
    fi

    mv "$TOOLS_DIR/android.jar" "$TOOLS_DIR/framework-res.apk"
    remove_later "$tmp_zip"
    ok "Android ${sdk_ver} resources installed (stuff/tools/framework-res.apk, $(du -sh "$TOOLS_DIR/framework-res.apk" | cut -f1))"
}

# acquire_framework_res <auto|ask> [force]
# `force` asks/downloads even when a resource dictionary already exists.
acquire_framework_res() {
    local mode="${1:-ask}" force="${2:-}"

    if [ -z "$force" ] && framework_res_path >/dev/null 2>&1; then
        return 0
    fi

    if [ "$mode" = "auto" ]; then
        download_platform_resources 33
        return $?
    fi
    echo ""

    info "One more piece: framework-res.apk (the resource dictionary)."
    echo "  aapt2 uses it to translate android:* resource IDs. Using the wrong"
    echo "  version causes 'resource not found' errors during the build."
    echo ""
    echo -e "  ${BOLD}Where should it come from?${NC}"
    echo -e "    ${BOLD}[1]${NC} Download Android 13 resources  (${GREEN}recommended${NC} — works for 13-16)"
    echo -e "    ${BOLD}[2]${NC} Download Android 14"
    echo -e "    ${BOLD}[3]${NC} Download Android 15"
    echo -e "    ${BOLD}[4]${NC} Download Android 16 (preview)"
    echo -e "    ${BOLD}[5]${NC} Pull from the connected device  (${RED}not recommended${NC})"
    echo "        Manufacturer builds are often stripped/odexed and aapt2 will fail."
    echo -e "    ${BOLD}[n]${NC} Skip for now"
    echo ""
    ask "  Choose [1/2/3/4/5/n]: " "1"

    case "$REPLY" in
        1|2|3|4)
            local sdk_ver="33"
            [ "$REPLY" = "2" ] && sdk_ver="34"
            [ "$REPLY" = "3" ] && sdk_ver="35"
            [ "$REPLY" = "4" ] && sdk_ver="36"
            download_platform_resources "$sdk_ver"
            ;;
        5)
            mkdir -p "$TOOLS_DIR"
            info "Trying to pull /system/framework/framework-res.apk..."
            if cp /system/framework/framework-res.apk "$TOOLS_DIR/framework-res.apk" 2>/dev/null; then
                ok "framework-res.apk pulled"
            elif command -v su >/dev/null 2>&1 && \
                 su -c "cp /system/framework/framework-res.apk \"$TOOLS_DIR/framework-res.apk\"" 2>/dev/null; then
                ok "framework-res.apk pulled (via su)"
            else
                err "Could not read /system/framework/framework-res.apk (this only works on Android/Termux)."
                info "Use one of the download options instead."
                return 1
            fi
            ;;
        *)
            info "Skipped — aapt2 will need framework-res.apk before it can link."
            return 1
            ;;
    esac
}

# ---------------------------------------------------------------------------
# Linux / Termux: package managers
# ---------------------------------------------------------------------------
# Prints the manual command for the detected distro (used by doctor and by
# error messages when an unattended install is not possible).
package_install_hint() {
    if $IS_TERMUX; then
        # zipalign is shipped by the 'aapt' package, not by 'aapt2'.
        echo "pkg install -y aapt aapt2 apksigner android-tools openjdk-17 unzip zip curl wget"
    elif command -v apt-get >/dev/null 2>&1; then
        echo "sudo apt install -y aapt android-sdk-build-tools apksigner android-framework-res zip curl"
    elif command -v pacman >/dev/null 2>&1; then
        echo "sudo pacman -S --needed jdk-openjdk zip unzip curl && ./build.sh setup -y"
    elif command -v dnf >/dev/null 2>&1; then
        echo "sudo dnf install -y java-17-openjdk zip unzip curl && ./build.sh setup -y"
    else
        echo "./build.sh setup   (choose 'Manual download')"
    fi
}

# How to run a package manager as root, in $INSTALL_AS_ROOT (empty when these
# privileges are already ours). Returns 1 when a password is needed but there
# is no way to ask for one here: no terminal — the desktop app — and no
# SUDO_ASKPASS helper to read it from.
#
# sudo -A is that helper: the app collects the password in a dialog, writes it
# to a private file and points SUDO_ASKPASS at stuff/scripts/sudo-askpass.sh,
# so the install below can run without a tty.
INSTALL_AS_ROOT=()
install_as_root() {
    INSTALL_AS_ROOT=()
    [ "$(id -u)" -eq 0 ] && return 0
    command -v sudo >/dev/null 2>&1 || return 1
    if sudo -n true 2>/dev/null; then
        INSTALL_AS_ROOT=(sudo -n)
    elif [ -n "${SUDO_ASKPASS:-}" ]; then
        INSTALL_AS_ROOT=(sudo -A)
    elif [ -t 0 ] || [ -t 2 ]; then
        INSTALL_AS_ROOT=(sudo)
    else
        return 1
    fi
    return 0
}

# install_linux_packages
#
# 0  installed (or there was nothing to run)
# 1  could not install; the caller may fall back to the no-root download
# 2  install possible, but root needs a password and nothing here can ask for
#    one — the caller prints @@RRO_SUDO_REQUIRED@@ so the app can offer its
#    dialog and re-run the same command
# 3  the package manager is busy: another one is running, or its stale lock
#    could not be removed — waiting or removing it by hand is the only fix, so
#    do not fall back to a download

# Is something holding the pacman database right now? /proc is enough and
# avoids depending on pgrep; comm is what the executable is called, which is
# also why a paru/yay repo install shows up as pacman.
package_manager_running() {
    local p comm
    for p in /proc/[0-9]*/comm; do
        [ -r "$p" ] || continue
        read -r comm < "$p" || continue
        case "$comm" in
            pacman|pacman-key|paru|yay|pikaur|trizen|pamac*) return 0 ;;
        esac
    done
    return 1
}

# The package manager did not succeed. When the password came from the app
# (sudo -A), the likely cause is a typo, so ask again instead of quietly falling
# back to the no-root download. 2 = "needs a password" to the caller.
install_failed() {
    case "${INSTALL_AS_ROOT[*]:-}" in
        *-A*)
            warn "sudo could not install the build tools — the password may be wrong."
            echo "@@RRO_SUDO_REQUIRED@@" >&2
            return 2
            ;;
    esac
    return 1
}

install_linux_packages() {
    if $IS_TERMUX; then
        info "Termux detected — running: pkg install ..."
        # 'aapt' carries zipalign (the aapt2 package does not).
        if pkg install -y aapt aapt2 apksigner android-tools openjdk-17 unzip zip curl wget tsu; then
            ok "Packages installed"
            return 0
        fi
        warn "Package installation failed (often a repository mirror problem)."
        echo "     Run: termux-change-repo   → pick a nearby mirror"
        echo "     Then: apt update && ./build.sh setup"
        return 1
    fi

    # Arch and Fedora provide the prerequisites, not Android SDK Build Tools.
    # Do not prompt for sudo when only the local download is needed.
    if ! command -v apt-get >/dev/null 2>&1 && command -v java >/dev/null &&
       command -v zip >/dev/null && command -v unzip >/dev/null &&
       { command -v curl >/dev/null || command -v wget >/dev/null; }; then
        return 0
    fi

    if ! install_as_root; then
        # One machine-readable line, because the desktop app has no terminal to
        # prompt in: it asks for the password itself and re-runs the command
        # with SUDO_ASKPASS set. The pane strips this line, so nobody sees it.
        echo "@@RRO_SUDO_REQUIRED@@" >&2
        warn "Root privileges are needed to install the build tools."
        echo "     Run: $(package_install_hint)"
        echo "     Then re-run: ./build.sh"
        return 2
    fi

    if command -v apt-get >/dev/null 2>&1; then
        info "Installing Debian/Ubuntu packages (apt)..."
        if ${INSTALL_AS_ROOT[@]+"${INSTALL_AS_ROOT[@]}"} apt-get update && \
           ${INSTALL_AS_ROOT[@]+"${INSTALL_AS_ROOT[@]}"} apt-get install -y aapt android-sdk-build-tools apksigner android-framework-res zip curl; then
            return 0
        fi
        install_failed
        return $?
    fi

    if command -v pacman >/dev/null 2>&1; then
        # A stopped build or a closed window during a transaction can kill
        # pacman before it cleans up, and the next run finds its lock. If no
        # package manager is running, that lock is stale: remove it, which is
        # exactly what pacman's own error message advises. If one is running,
        # removing it would corrupt the database — wait instead.
        # PACMAN_LOCK is the seam for tests and databases kept elsewhere.
        local lock="${PACMAN_LOCK:-/var/lib/pacman/db.lck}"
        if [ -e "$lock" ]; then
            if package_manager_running; then
                err "pacman is locked: $lock"
                info "Another package manager (pacman, paru, yay, pamac…) is running."
                echo "     Wait for it to finish, then re-run: ./build.sh setup"
                return 3
            fi
            warn "Removing the stale pacman lock from an interrupted run: $lock"
            if ! ${INSTALL_AS_ROOT[@]+"${INSTALL_AS_ROOT[@]}"} rm -f "$lock"; then
                err "Could not remove $lock"
                echo "     Run: sudo rm $lock"
                echo "     Then re-run: ./build.sh setup"
                return 3
            fi
        fi
        info "Installing Arch Linux packages (pacman)..."
        # --noconfirm even in a terminal: this also runs with no stdin (the
        # desktop app), where pacman's "Proceed with installation?" would be
        # answered by EOF and the transaction would be abandoned.
        if ${INSTALL_AS_ROOT[@]+"${INSTALL_AS_ROOT[@]}"} pacman -S --needed --noconfirm android-tools jdk-openjdk zip unzip curl; then
            return 0
        fi
        install_failed
        return $?
    fi

    if command -v dnf >/dev/null 2>&1; then
        info "Installing Fedora packages (dnf)..."
        if ${INSTALL_AS_ROOT[@]+"${INSTALL_AS_ROOT[@]}"} dnf install -y android-tools java-17-openjdk zip unzip curl; then
            return 0
        fi
        install_failed
        return $?
    fi

    return 1
}

# ---------------------------------------------------------------------------
# Manual install into stuff/tools/ (no root)
# ---------------------------------------------------------------------------
# Google's Linux archive includes all three tools and their companion libraries.
# Keep the SDK layout intact and expose only missing commands in stuff/tools/.
install_linux_build_tools() {
    local base="$TOOLS_DIR/android-sdk/build-tools" stage archive dir t
    local url=https://dl.google.com/android/repository/build-tools_r35_linux.zip
    # SHA-1 from Google's repository2-3.xml for build-tools;35.0.0, Linux.
    local checksum=2cfaa0bbb2336e9ec18ed3ecea84fa2e2af607bc
    if [ "$(uname -m)" != x86_64 ]; then
        err "Google's Linux Build Tools require x86_64. Install native Android build tools on PATH for $(uname -m)."
        return 1
    fi
    if ! command -v java >/dev/null; then
        err "Java is missing. Install JDK 17 or newer for apksigner."
        return 1
    fi
    mkdir -p "$base" || return 1
    stage=$(mktemp -d "$base/.install.XXXXXXXX") || return 1
    archive="$stage/tools.zip"
    info "Downloading Android SDK Build Tools 35 for Linux from Google..."
    if ! net_get "$url" "$archive"; then
        err "Could not download $url"
        net_why
        remove_later "$stage"
        return 1
    fi
    if ! verify_hash "$archive" "$checksum" "Linux Build Tools 35" ||
       ! unpack_zip "$archive" "$stage/sdk"; then
        err "Could not verify or extract the Linux Build Tools archive."
        remove_later "$stage"
        return 1
    fi
    for dir in "$stage/sdk"/*; do [ -f "$dir/aapt2" ] && break; done
    if [ ! -f "$dir/lib/apksigner.jar" ] || ! chmod +x "$dir"/{aapt2,zipalign,apksigner}; then
        err "Incomplete Android SDK Build Tools archive."
        remove_later "$stage"
        return 1
    fi
    local target="$base/treble-35"
    if [ -e "$target" ]; then
        mv "$target" "$stage/previous" || { remove_later "$stage"; return 1; }
    fi
    if ! mv "$dir" "$target"; then
        if [ -d "$stage/previous" ] && ! mv "$stage/previous" "$target"; then
            err "Could not restore the previous SDK. It is in $stage/previous."
        else
            remove_later "$stage"
        fi
        return 1
    fi
    remove_later "$stage"
    for t in aapt2 zipalign apksigner; do
        tool_ready "$t" && continue
        ln -sfn "android-sdk/build-tools/treble-35/$t" "$TOOLS_DIR/$t" || return 1
        ok "Installed $t in stuff/tools/"
    done
    tools_on_path
}

# Package installation can succeed without providing any SDK commands.
install_linux_toolchain() {
    local rc=0
    install_linux_packages || rc=$?
    case "$rc" in
        2|3) return "$rc" ;;
    esac
    if $IS_TERMUX; then
        return "$rc"
    fi
    if ! tool_ready aapt2 || ! tool_ready zipalign || ! tool_ready apksigner; then
        download_manual_tools
    fi
}

download_manual_tools() {
    mkdir -p "$TOOLS_DIR"
    if ! $IS_WINDOWS && ! $IS_TERMUX; then
        install_linux_build_tools
        return $?
    fi

    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        err "Neither curl nor wget found — install one and re-run: $(package_install_hint)"
        return 1
    fi

    # --- aapt2 -------------------------------------------------------------
    if ! tool_ready aapt2; then
        info "Downloading aapt2 from Google Maven..."
        local version
        version=$(net_cat "https://dl.google.com/dl/android/maven2/com/android/tools/build/aapt2/maven-metadata.xml" \
            | grep -oP '<release>\K[^<]+' || true)
        if [ -z "$version" ]; then
            version="9.3.0-alpha07-15228143"
            info "Could not read the latest version, using ${version}"
        else
            ok "Latest aapt2 version: ${version}"
        fi

        local aapt2_os="linux"
        $IS_WINDOWS && aapt2_os="windows"
        local url="https://dl.google.com/dl/android/maven2/com/android/tools/build/aapt2/${version}/aapt2-${version}-${aapt2_os}.jar"
        local jar="${TMPDIR:-/tmp}/aapt2-download.$$.jar"

        if ! net_get "$url" "$jar" || [ ! -s "$jar" ]; then
            err "Could not download aapt2"
            net_why
            remove_later "$jar"
            return 1
        fi
        if ! verify_hash "$jar" "$(published_sha256 "$url")" "aapt2 ${version}"; then
            remove_later "$jar"
            return 1
        fi

        # The jar is a zip that also holds META-INF/ and NOTICE; extract only
        # the binary so stuff/tools/ stays clean. On Windows MSYS resolves the bare
        # name to the .exe, so drop both spellings first.
        rm -f "$TOOLS_DIR/aapt2" "$TOOLS_DIR/aapt2.exe"
        local extracted_aapt2=false
        if command -v unzip >/dev/null 2>&1 && \
           ( cd "$TOOLS_DIR" && { unzip -o "$jar" "aapt2.exe" || unzip -o "$jar" "aapt2"; } 2>/dev/null ); then
            extracted_aapt2=true
        fi
        if [ "$extracted_aapt2" != true ]; then
            local aapt2_dir="${TMPDIR:-/tmp}/aapt2-unpack.$$" f
            remove_later "$aapt2_dir"
            if unpack_zip "$jar" "$aapt2_dir"; then
                for f in aapt2.exe aapt2; do
                    if [ -f "$aapt2_dir/$f" ] && cp "$aapt2_dir/$f" "$TOOLS_DIR/$f"; then
                        extracted_aapt2=true
                        break
                    fi
                done
            fi
            remove_later "$aapt2_dir"
        fi
        chmod +x "$TOOLS_DIR/aapt2" 2>/dev/null || true
        remove_later "$jar"

        if tool_ready aapt2; then
            ok "aapt2 installed to stuff/tools/"
        else
            err "Could not extract aapt2 from the downloaded jar"
            return 1
        fi
    fi

    # --- zipalign / apksigner ---------------------------------------------
    if ! tool_ready zipalign || ! tool_ready apksigner; then
        if $IS_WINDOWS; then
            install_windows_tools || return 1
        elif ! command -v java >/dev/null 2>&1; then
            err "Java not found — it is needed for zipalign/apksigner and the resource table."
            echo "     Install: $(package_install_hint)"
            echo "     Then re-run: ./build.sh setup"
            return 1
        else
            info "zipalign/apksigner missing — using the Android command-line tools."
            if [ ! -d "$TOOLS_DIR/cmdline-tools" ]; then
                local tools_zip="${TMPDIR:-/tmp}/cmdline-tools.$$.zip"
                if ! net_get "https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip" "$tools_zip"; then
                    err "Could not download the Android command-line tools"
                    net_why
                    remove_later "$tools_zip"
                    return 1
                fi
                if ! unpack_zip "$tools_zip" "$TOOLS_DIR/"; then
                    err "Could not extract the Android command-line tools"
                    remove_later "$tools_zip"
                    return 1
                fi
                remove_later "$tools_zip"
                ok "Android command-line tools downloaded"
            fi

            local sdkmanager="$TOOLS_DIR/cmdline-tools/bin/sdkmanager"
            if [ ! -f "$sdkmanager" ]; then
                err "sdkmanager not found after extraction"
                return 1
            fi

            echo "  Installing build-tools (the Android SDK license is accepted automatically)."
            yes | "$sdkmanager" --sdk_root="$TOOLS_DIR/android-sdk" "build-tools;35.0.0" >/dev/null 2>&1 || true
            yes | "$sdkmanager" --sdk_root="$TOOLS_DIR/android-sdk" "platforms;android-33" >/dev/null 2>&1 || true

            local bt_dir
            bt_dir=$(ls -d "$TOOLS_DIR/android-sdk/build-tools/"* 2>/dev/null | head -1)
            if [ -n "$bt_dir" ]; then
                local t
                for t in zipalign apksigner; do
                    [ -f "$bt_dir/$t" ] || continue
                    ln -sf "$bt_dir/$t" "$TOOLS_DIR/$t" 2>/dev/null || \
                        cp "$bt_dir/$t" "$TOOLS_DIR/" 2>/dev/null || true
                    chmod +x "$TOOLS_DIR/$t" 2>/dev/null || true
                done
                ok "zipalign and apksigner installed from build-tools"
            else
                warn "Build-tools installation failed."
                info "Try: ./build.sh setup   (or $(package_install_hint))"
                return 1
            fi

            if ! framework_res_path >/dev/null 2>&1; then
                local platform_dir
                platform_dir=$(ls -d "$TOOLS_DIR/android-sdk/platforms/"* 2>/dev/null | head -1)
                if [ -n "$platform_dir" ] && [ -f "$platform_dir/data/res/framework-res.apk" ]; then
                    cp "$platform_dir/data/res/framework-res.apk" "$TOOLS_DIR/"
                    ok "framework-res.apk taken from the platform SDK"
                fi
            fi
        fi
    fi

    return 0
}

# ---------------------------------------------------------------------------
# Doctor — verify the toolchain actually works on THIS platform
# ---------------------------------------------------------------------------
# doctor_row GLYPH COLOUR LABEL TEXT [NOTE] — one line of the doctor report.
#
# The columns are fixed (a glyph, an 11-character name, then the answer) and the
# answer wraps under itself when the window is narrow, so a long path or a long
# error reads as a continuation instead of running off the edge.
doctor_row() {
    local glyph="$1" color="$2" label="$3" text="$4" note="${5:-}" cols line
    cols=$(ui_cols)
    if [ -z "$text" ] || [ $(( 17 + ${#text} )) -le "$cols" ]; then
        printf '  %s%s%s %s%s%s  %s\n' "$color" "$glyph" "$UI_OFF" \
            "$UI_BOLD" "$(ui_pad "$label" 11)" "$UI_OFF" "$text"
    else
        printf '  %s%s%s %s%s%s\n' "$color" "$glyph" "$UI_OFF" "$UI_BOLD" "$label" "$UI_OFF"
        ui_wrap "$text" 17 | while IFS= read -r line; do
            printf '%s\n' "$line"
        done
    fi
    [ -n "$note" ] && ui_mark note "$note" 15
    return 0
}

check_runs() { # <tool> <what was run> <command...>
    local tool="$1" what="$2"; shift 2
    local out rc=0
    out=$("$@" 2>&1) || rc=$?
    if printf '%s' "$out" | grep -qiE 'cannot execute binary file|exec format error|not a valid win32|bad cpu type'; then
        doctor_row "$UI_CROSS" "$UI_RED" "$tool" "$(printf '%s' "$out" | head -1)" "$what"
        return 1
    fi
    doctor_row "$UI_TICK" "$UI_GREEN" "$tool" "ran"
    if [ "$rc" -ne 0 ]; then
        ui_mark note "exit $rc — normal for a tool without arguments" 15
    fi
    return 0
}

run_doctor() {
    local problems=0 t cand kind usable bad

    if $IS_WINDOWS; then
        banner "Toolchain check  (build.cmd doctor)"
    else
        banner "Toolchain check  (build.sh doctor)"
    fi
    local -a env_rows=("Shell|$(uname -s 2>/dev/null || echo unknown)  (MSYSTEM=${MSYSTEM:-unset})")
    if $IS_WINDOWS; then
        env_rows+=("Platform|Windows (Git Bash / MSYS2)")
    elif $IS_TERMUX; then
        env_rows+=("Platform|Android / Termux")
    elif $IS_WSL; then
        env_rows+=("Platform|WSL (Linux)")
    else
        env_rows+=("Platform|Linux")
    fi
    env_rows+=("Project|$ROOT" "Tools dir|$TOOLS_DIR")
    ui_panel "Environment" "${env_rows[@]}"

    ui_heading "Tools"

    for t in aapt2 zipalign apksigner; do
        usable=""; bad=""
        while IFS= read -r cand; do
            [ -n "$cand" ] || continue
            kind=$(classify_binary "$cand")
            if kind_usable "$kind"; then
                [ -z "$usable" ] && usable="$cand"
            else
                bad="${bad}${cand} [$(kind_label "$kind")] "
            fi
        done <<< "$(tool_candidates "$t")"

        echo ""
        if [ -n "$usable" ]; then
            doctor_row "$UI_TICK" "$UI_GREEN" "$t" "$usable" \
                "$(kind_label "$(classify_binary "$usable")")"
            if [ -n "$bad" ]; then
                ui_mark warn "shadows it, cannot run here: $bad" 14
                problems=$((problems + 1))
            fi
        elif [ -n "$bad" ]; then
            doctor_row "$UI_CROSS" "$UI_RED" "$t" "only unusable copies" "$bad"
            problems=$((problems + 1))
        elif [ "$t" = "zipalign" ] && $IS_TERMUX; then
            doctor_row "$UI_DOT" "$UI_YELLOW" "$t" "missing" "install with: pkg install aapt"
        else
            doctor_row "$UI_CROSS" "$UI_RED" "$t" "not found"
            problems=$((problems + 1))
        fi
    done

    local res
    echo ""
    if res=$(framework_res_path); then
        doctor_row "$UI_TICK" "$UI_GREEN" "resources" "$res" \
            "$(kind_label "$(classify_binary "$res")")"
    else
        doctor_row "$UI_CROSS" "$UI_RED" "resources" "not found" "build.sh download it"
        problems=$((problems + 1))
    fi

    local jpath
    echo ""
    jpath=$(command -v java 2>/dev/null || true)
    if [ -n "$jpath" ]; then
        doctor_row "$UI_TICK" "$UI_GREEN" "java" "$jpath" "$(kind_label "$(classify_binary "$jpath")")"
    else
        doctor_row "$UI_CROSS" "$UI_RED" "java" "not found" "apksigner will fail"
        problems=$((problems + 1))
    fi
    echo ""

    ui_heading "Do they actually run here?"
    local rbin
    for t in aapt2 zipalign apksigner; do
        rbin=$(tool_path "$t") || continue
        echo ""
        case "$t" in
            aapt2)     check_runs "$t" "ran aapt2 version" "$rbin" version || problems=$((problems + 1)) ;;
            zipalign)  check_runs "$t" "ran zipalign" "$rbin" || problems=$((problems + 1)) ;;
            apksigner) check_runs "$t" "ran apksigner --version" "$rbin" --version || problems=$((problems + 1)) ;;
        esac
    done
    echo ""

    ui_heading "Contamination check"
    local found_foreign=false f fkind
    for f in "$TOOLS_DIR"/*; do
        [ -f "$f" ] || continue
        fkind=$(classify_binary "$f")
        if kind_foreign "$fkind"; then
            printf '    ⚠ %s is a %s — cannot run here\n' "${f#"$TOOLS_DIR"/}" "$(kind_label "$fkind")"
            printf '      remove it:  rm -f "%s"\n' "$f"
            found_foreign=true
        fi
    done
    while IFS= read -r cand; do
        case "$cand" in
            //wsl\$/*|*wsl.localhost*)
                printf '    ⚠ PATH contains a WSL path: %s\n' "$cand"
                found_foreign=true ;;
        esac
    done <<< "$(printf '%s' "$PATH" | tr ':' '\n')"
    if [ "$found_foreign" = "false" ]; then
        ok "No other-platform binaries in the toolchain, no WSL paths on PATH"
    else
        problems=$((problems + 1))
    fi
    echo ""

    if [ "$problems" -eq 0 ]; then
        ok "Toolchain is correct for this platform — ./build.sh will work."
        echo ""
        return 0
    fi
    err "${problems} problem(s) found."
    if $IS_WINDOWS; then
        echo "    Fix:      build.cmd          (downloads the Windows build-tools)"
        echo "    Then:     build.cmd doctor"
    else
        echo "    Fix:      ./build.sh setup -y"
        echo "    Check:    ./build.sh doctor"
    fi
    echo ""
    return 1
}

# ---------------------------------------------------------------------------
# Toolchain summary and verification
# ---------------------------------------------------------------------------
print_toolchain() {
    local t p res
    for t in aapt2 zipalign apksigner; do
        if p=$(tool_path "$t"); then
            ok "$t: $p"
        elif [ "$t" = "zipalign" ] && $IS_TERMUX; then
            warn "$t: missing — pkg install aapt (APKs would stay unaligned)"
        else
            err "$t: not found"
        fi
    done
    if res=$(framework_res_path); then
        ok "resources: $res"
    else
        err "resources: framework-res.apk not found"
    fi
    if command -v java >/dev/null 2>&1; then
        ok "java: $(command -v java)"
    else
        err "java: not found (apksigner needs JDK 17+)"
    fi
}

verify_toolchain() {
    local missing
    missing=$(toolchain_missing)
    if [ -z "$missing" ]; then
        ok "Toolchain ready"
        return 0
    fi
    err "Toolchain is still incomplete — missing: $missing"
    echo ""
    if $IS_WINDOWS; then
        echo "    Fix the message above, then run: build.cmd"
        echo "    Check again:                     build.cmd doctor"
    else
        if $IS_TERMUX; then
            echo "    Install:        $(package_install_hint)"
        elif [[ " $missing " == *' java '* ]]; then
            echo "    Install JDK 17 or newer for apksigner."
        elif [[ " $missing " =~ (aapt2|zipalign|apksigner) ]]; then
            echo "    Android SDK Build Tools are required. Retry the download or add the SDK build-tools/<version> folder to PATH."
        fi
        echo "    Retry setup:    ./build.sh setup -y"
        echo "    Check again:    ./build.sh doctor"
    fi
    echo ""
    return 1
}

# ---------------------------------------------------------------------------
# ensure_toolchain <auto|interactive> [force-resources]
# ---------------------------------------------------------------------------
ensure_toolchain() {
    local mode="${1:-auto}" force_res="${2:-}" missing

    missing=$(toolchain_missing)
    if [ -z "$missing" ] && [ -z "$force_res" ]; then
        ok "Toolchain ready"
        return 0
    fi
    echo ""

    if [ -n "$missing" ]; then
        info "Toolchain incomplete — missing: ${missing}"
    fi

    if [ "$mode" = "auto" ]; then
        if $IS_WINDOWS; then
            # One download covers aapt2/zipalign/apksigner; Java must be there
            # first because the installer checks it before touching anything.
            install_windows_tools || return 1
        else
            # Prefer the distro packages; fall back to a local download that
            # needs no root (Google's Linux SDK Build Tools). When
            # every tool is already present and --force only asks for another
            # resource dictionary, no package is installed at all — that would
            # ask for a sudo password to change nothing.
            local need_install=false t
            for t in aapt2 zipalign apksigner; do
                [ "$t" = "zipalign" ] && zipalign_optional && continue
                tool_ready "$t" || need_install=true
            done
            command -v java >/dev/null 2>&1 || need_install=true
            # apt packages the resource dictionary; pacman and dnf do not, and
            # acquire_framework_res downloads it — so a missing resource alone
            # is no reason to ask for a sudo password there.
            if ! framework_res_path >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
                need_install=true
            fi

            if $need_install; then
                if ! install_linux_toolchain; then
                    verify_toolchain || return 1
                fi
            fi
        fi
        if [ -n "$force_res" ] || ! framework_res_path >/dev/null 2>&1; then
            acquire_framework_res auto "$force_res" || true
        fi
        verify_toolchain
        return $?
    fi

    # Interactive setup ------------------------------------------------------
    echo ""
    echo -e "  ${BOLD}Checking available tools...${NC}"
    echo ""
    check_tool_report() {
        local name="$1" cand kind found=false
        while IFS= read -r cand; do
            [ -n "$cand" ] || continue
            kind=$(classify_binary "$cand")
            if kind_usable "$kind"; then
                ok "$name found: $cand [$(kind_label "$kind")]"
                found=true
                break
            fi
            warn "$name at $cand is a $(kind_label "$kind") — cannot run here, ignoring"
        done <<< "$(tool_candidates "$name")"
        $found
    }
    check_tool_report aapt2 || true
    check_tool_report zipalign || true
    check_tool_report apksigner || true
    command -v java >/dev/null 2>&1 && ok "java found: $(command -v java)" || err "java not found"
    framework_res_path >/dev/null 2>&1 && ok "resources found: $(framework_res_path)" || err "resources not found"

    if [ -z "$(toolchain_missing)" ] && [ -z "$force_res" ]; then
        echo ""
        ok "Nothing to install — everything is already available."
        echo ""
        echo "  Build with: ./build.sh"
        echo ""
        return 0
    fi

    # Tools are fine (only the resource dictionary is missing, or --force was
    # used): no need to reinstall the compiler/signer, just pick resources.
    local missing_tools=false
    for t in aapt2 zipalign apksigner; do
        [ "$t" = "zipalign" ] && zipalign_optional && continue
        tool_ready "$t" || missing_tools=true
    done
    command -v java >/dev/null 2>&1 || missing_tools=true
    if ! $missing_tools; then
        acquire_framework_res ask "$force_res" || true
        echo ""
        print_toolchain
        echo ""
        verify_toolchain
        return $?
    fi
    echo ""

    echo -e "  ${BOLD}How should the missing tools be installed?${NC}"
    echo -e "    ${BOLD}[1]${NC} Debian / Ubuntu / Mint        (apt)"
    echo -e "    ${BOLD}[2]${NC} Arch Linux / Manjaro         (pacman)"
    echo -e "    ${BOLD}[3]${NC} Android / Termux             (pkg)"
    echo -e "    ${BOLD}[4]${NC} Manual download into stuff/tools/  (no root)"
    if $IS_WINDOWS; then
        echo -e "    ${BOLD}[5]${NC} Windows build-tools          ${GREEN}<-- use this${NC}"
    else
        echo -e "    ${BOLD}[5]${NC} Windows build-tools          (only for Git Bash on Windows)"
    fi
    echo ""
    ask "  Selection [1/2/3/4/5]: " "$($IS_WINDOWS && echo 5 || echo 4)"

    case "$REPLY" in
        1)
            if $IS_WINDOWS; then
                warn "apt is not available on Windows. Choose [5]."
            elif install_linux_toolchain; then
                acquire_framework_res ask || true
            fi
            ;;
        2)
            if $IS_WINDOWS; then
                warn "pacman is not available on Windows. Choose [5]."
            elif install_linux_toolchain; then
                acquire_framework_res ask || true
            fi
            ;;
        3)
            if $IS_WINDOWS; then
                warn "pkg is not available on Windows. Choose [5]."
            elif install_linux_toolchain; then
                acquire_framework_res ask || true
            fi
            ;;
        4)
            download_manual_tools && { acquire_framework_res ask || true; }
            ;;
        5)
            if $IS_WINDOWS; then
                install_windows_tools || return 1
                acquire_framework_res ask || true
            else
                warn "This option installs the Windows .exe toolchain."
                warn "Pick the option that matches this OS instead."
            fi
            ;;
        *)
            info "Nothing installed."
            ;;
    esac
    echo ""

    echo -e "  ${BOLD}Result${NC}"
    print_toolchain
    echo ""
    verify_toolchain
}
