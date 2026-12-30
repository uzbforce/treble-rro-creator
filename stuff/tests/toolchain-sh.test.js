import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// Keep the host's package manager, SDK and network out of these checks.
function setup(script, expected = 0) {
  const result = spawnSync('bash', ['-c', `
    set -eu
    ROOT=$PWD
    source stuff/scripts/common.sh
    source stuff/scripts/toolchain.sh
    IS_TERMUX=false; IS_WINDOWS=false
    TOOLS_DIR=$(mktemp -d)
    trap 'rm -rf "$TOOLS_DIR"' EXIT
    command() {
      case "$2" in
        apt-get) return 1 ;;
        java|zip|unzip|curl|pacman) return 0 ;;
        *) builtin command "$@" ;;
      esac
    }
    uname() { echo x86_64; }
    install_as_root() { exit 99; }
    framework_res_path() { echo fixture; }
    tool_ready() { [ -x "$TOOLS_DIR/$1" ]; }
    net_get() { NET_ERROR='curl: timed out'; return 1; }
    ${script}
  `], { encoding: 'utf8', cwd: fileURLToPath(new URL('../..', import.meta.url)) });
  const log = result.stdout + result.stderr;
  assert.equal(result.status, expected, log);
  return log;
}

test('successful package install still downloads missing SDK tools only', () => {
  setup(`
    install_linux_packages() { touch "$TOOLS_DIR/aapt2"; chmod +x "$TOOLS_DIR/aapt2"; }
    net_get() { touch "$2"; }
    verify_hash() { return 0; }
    unpack_zip() {
      mkdir -p "$2/sdk/lib"
      touch "$2/sdk/"{aapt2,zipalign,apksigner,lib/apksigner.jar}
    }
    ensure_toolchain auto
    [[ ! -L "$TOOLS_DIR/aapt2" && -L "$TOOLS_DIR/zipalign" && -L "$TOOLS_DIR/apksigner" ]]
    install_linux_packages() { exit 98; }
    ensure_toolchain auto
  `);
});

test('Arch with prerequisites skips sudo and reports a failed SDK download', () => {
  const log = setup('ensure_toolchain auto', 1);
  assert.match(log, /timed out/);
  assert.match(log, /Android SDK Build Tools/);
  assert.match(log, /missing: aapt2 zipalign apksigner/);
  assert.doesNotMatch(log, /pacman -S|SUDO_REQUIRED/);
});
