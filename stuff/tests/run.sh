#!/usr/bin/env bash
# =============================================================================
# Everything that can be checked without Android tools
# =============================================================================
# CI runs this on every push (see .github/workflows/check.yml), and it is worth
# running before a release:
#
#   bash stuff/tests/run.sh
#
# 1. shell syntax of every shipped script (bash -n / sh -n, no execution)
# 2. the WebUI resource-table writer against stuff/tests/fixtures/*.apk
# 3. the WebUI manifest and the overlay-repo submission tree (Doze-off
#    vendor_hardware_overlay), built from
#    resource XML that stuff/tests/gen-res.sh generates into a temp directory (so
#    a fresh clone needs no build first)
# 4. every relative link and #anchor in the docs
# =============================================================================

set -euo pipefail
cd "$(dirname "$0")/../.."

status=0
step() { printf '\n== %s ==\n' "$*"; }

step "shell syntax"
for f in build.sh treble-rro-creator.sh gui/build.sh stuff/scripts/*.sh stuff/tests/*.sh; do
    [ -f "$f" ] || continue
    if bash -n "$f"; then :; else echo "bash -n failed: $f"; status=1; fi
done
# apply.sh, addons.sh and the module scripts run under Android's mksh
# (/system/bin/sh).
for f in src/webui/apply.sh src/webui/addons.sh src/module/*.sh stuff/templates/*.sh stuff/templates/recoveries/*.sh; do
    [ -f "$f" ] || continue
    if command -v sh >/dev/null 2>&1; then
        if sh -n "$f"; then :; else echo "sh -n failed: $f"; status=1; fi
    fi
done
[ "$status" -eq 0 ] && echo "all scripts parse"

# config.env is the user's device data, so it must stay out of the repository: a
# tracked one puts `git checkout` in the way of their own values, and a pull
# overwrites them. The shipped default is stuff/templates/recoveries/config.env,
# which build.sh copies into place when the root has none.
step "config.env is not tracked"
if [ ! -f stuff/templates/recoveries/config.env ]; then
    echo "missing default config: stuff/templates/recoveries/config.env"
    status=1
fi
if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    if git ls-files --error-unmatch config.env >/dev/null 2>&1; then
        echo "config.env is tracked — run: git rm --cached config.env (it is in .gitignore)"
        status=1
    fi
fi

# The bug this guards: `clean --all` copied sepolicy.rule from a frozen file, so
# a full clean handed back a version from an older commit. The copy below is
# only the no-.git fallback, so it must equal the committed blob — not the
# working file, because local edits to it are normal.
step "template fallbacks match the release"
if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    copy_status=0
    check_copy() {
        local rel="$1" copy="$2"
        if [ ! -f "$copy" ]; then
            echo "missing fallback: $copy"
            copy_status=1
        elif ! git show "HEAD:$rel" | diff -q - "$copy" >/dev/null; then
            echo "$copy differs from HEAD:$rel — run: git show HEAD:$rel > $copy"
            copy_status=1
        fi
    }
    check_copy src/module/sepolicy.rule stuff/templates/recoveries/sepolicy.rule
    for rel in src/module/addons.conf src/module/fod/{main.go,stub_other.go,xiaomi-fod} \
        src/vendor/README.md src/framework/res/xml/power_profile.xml; do
        check_copy "$rel" "stuff/templates/recoveries/_profile/$rel"
    done
    if [ "$copy_status" -eq 0 ]; then echo "fallbacks match"; else status=1; fi
else
    echo "not a git checkout — skipping"
fi

# restore_from_release() is what clean.sh and build.sh call. Run it against a
# throwaway repository with a deliberately stale fallback, and once without
# .git, because "start over" silently returning old values is the failure mode.
step "restore picks the release, not the stale copy"
restore_here="$(pwd)"
restore_tmp="$(mktemp -d 2>/dev/null || mktemp -d -t treble-restore)"
if (
    cd "$restore_tmp" || exit 1
    git init -q . && git config user.email t@example.com && git config user.name t || exit 1
    # No .gitattributes here, and Git for Windows defaults to autocrlf=true,
    # which would check the file back out with CRLF and fail the greps below.
    git config core.autocrlf false
    mkdir -p src/module stuff/templates/recoveries
    printf 'KEY="released"\n' > config.env
    printf 'released rules\n' > src/module/sepolicy.rule
    printf 'STALE\n' > stuff/templates/recoveries/config.env
    printf 'STALE\n' > stuff/templates/recoveries/sepolicy.rule
    git add -A && git commit -qm one || exit 1
    # The user edits both files; the fallback copies are stale.
    printf 'KEY="mine"\n' > config.env
    printf 'my rules\n' > src/module/sepolicy.rule
    ROOT="$restore_tmp" bash -c 'source "$1/stuff/scripts/common.sh"; restore_from_release config.env "$ROOT/stuff/templates/recoveries/config.env" && restore_from_release src/module/sepolicy.rule "$ROOT/stuff/templates/recoveries/sepolicy.rule"' _ "$restore_here" || exit 2
    grep -qx 'KEY="released"' config.env || { echo "git restore did not win: $(cat config.env)"; exit 3; }
    grep -qx 'released rules' src/module/sepolicy.rule || exit 4
    # No .git (a zip download): the bundled copy is the only source left.
    rm -rf .git
    printf 'KEY="mine"\n' > config.env
    ROOT="$restore_tmp" bash -c 'source "$1/stuff/scripts/common.sh"; restore_from_release config.env "$ROOT/stuff/templates/recoveries/config.env"' _ "$restore_here" || exit 6
    grep -q 'STALE' config.env || { echo "fallback was not used without git"; exit 7; }
); then
    echo "restore behaves"
else
    echo "restore test failed (exit $?)"
    status=1
fi
rm -rf "$restore_tmp"

step "node tests"
if command -v node >/dev/null 2>&1; then
    node --test stuff/tests/arsc.test.js stuff/tests/manifest.test.js \
        stuff/tests/hw-overlay.test.js        stuff/tests/gui-ui.test.js stuff/tests/wrap-sh.test.js \
        stuff/tests/adb-device.test.js stuff/tests/udfps-probe.test.js \
        stuff/tests/apply-sh.test.js stuff/tests/addons-sh.test.js \
        stuff/tests/match-prop.test.js stuff/tests/config-edit.test.js \
        stuff/tests/profiles-sh.test.js stuff/tests/build-e2e.test.js stuff/tests/toolchain-sh.test.js || status=1
else
    echo "node is not installed — skipping the resource-table tests"
    status=1
fi

# The desktop app is optional: a clone without Go is still a complete CLI
# install, so a missing toolchain skips instead of failing. CI installs Go and
# runs this step for real (see .github/workflows/check.yml).
step "desktop app (go)"
if command -v go >/dev/null 2>&1; then
    CGO_ENABLED=0 go test ./... || status=1
else
    echo "go is not installed — skipping the desktop app tests"
fi

step "udfps helper compiles for android/arm64"
# src/module/fod/xiaomi-fod is a committed binary, rebuilt by
# `./build.sh fod-build`. Nothing else compiles it for its real target here: the
# go test step above builds main.go for the host (its `linux` build tag), which
# would not catch an android-only mistake. A compile is the whole check — the
# binary is not byte-reproducible across Go releases, so comparing hashes would
# fail for the wrong reason.
if command -v go >/dev/null 2>&1; then
    fod_tmp="$(mktemp -d 2>/dev/null || mktemp -d -t treble-fod)"
    if (cd src/module/fod && GOOS=android GOARCH=arm64 CGO_ENABLED=0 GO111MODULE=off \
        go build -trimpath -ldflags="-s -w" -o "$fod_tmp/xiaomi-fod" main.go); then
        echo "compiles"
    else
        echo "src/module/fod/main.go does not build for android/arm64"
        status=1
    fi
    rm -rf "$fod_tmp"
else
    echo "go is not installed — skipping"
fi

step "documentation links"
if command -v node >/dev/null 2>&1; then
    node stuff/tests/docs-links.js || status=1
fi

if [ "$status" -ne 0 ]; then
    printf '\nSome checks failed.\n'
    exit 1
fi
printf '\nAll checks passed.\n'
