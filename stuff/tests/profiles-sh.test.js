// ---------------------------------------------------------------------------
// stuff/scripts/profiles.sh — the saved config.env sets
// ---------------------------------------------------------------------------
// The helper owns the files, so the damage it can do is file damage: two rows
// that read the same, a profile with no answers switched over config.env, a
// lost marker adopted by guesswork (the next switch then saves this device's
// answers into another device's profile), and ids that are not ids reaching a
// path. Every case here is one of those, plus the out/ note that keeps a
// previous device's module from being installed by mistake.
//
// Run: node --test stuff/tests/profiles-sh.test.js
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cpSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const scripts = join(root, 'stuff', 'scripts');

// A throwaway ROOT with the real helper, its config reader, and one config.env.
// profiles.sh sources config-edit.sh from ROOT, so both have to be there.
function workspace() {
  const d = mkdtempSync(join(tmpdir(), 'profiles-'));
  mkdirSync(join(d, 'stuff', 'scripts'), { recursive: true });
  cpSync(join(root, 'stuff/templates/recoveries'), join(d, 'stuff/templates/recoveries'), { recursive: true });
  for (const name of ['profiles.sh', 'common.sh', 'config-edit.sh', 'zip.sh', 'ui.sh']) {
    copyFileSync(join(scripts, name), join(d, 'stuff', 'scripts', name));
  }
  writeFileSync(
    join(d, 'config.env'),
    ['DEVICE_MANUFACTURER=Xiaomi', 'DEVICE_MODEL="Redmi Note 17"', 'DEVICE_CODENAME=zephyr', ''].join('\n')
  );
  return d;
}

function run(d, snippet) {
  const file = join(d, 'run.sh');
  writeFileSync(file, `. "${join(scripts, 'profiles.sh')}"\n${snippet}\n`);
  const out = spawnSync('bash', [file], {
    encoding: 'utf8',
    // The fixture is the working directory as well as ROOT: the helper reads
    // and writes paths relative to both, and a stray `out/` must not land in
    // the checkout running the tests.
    cwd: d,
    env: { ...process.env, ROOT: d, TERM: 'dumb' },
  });
  return { stdout: out.stdout, stderr: out.stderr, status: out.status };
}

const cfgOf = (d, id) => readFileSync(join(d, 'stuff', 'profiles', id, 'config.env'), 'utf8');

test('first profile waits for both settings, moves its builds once and respects manual names', () => {
  const r = run(workspace(), `
    set -eu
    cp config.env ready
    echo 'DEVICE_MANUFACTURER="<manufacturer>"' > config.env
    echo 'DEVICE_MODEL="<model>"' >> config.env
    profiles_ensure
    profiles_output
    touch "$OUT_REL/old.zip"
    echo 'DEVICE_MANUFACTURER=Xiaomi' > config.env
    echo 'DEVICE_MODEL="<model>"' >> config.env
    profiles_ensure
    [ "$(profiles_name p1)" = 'Profile #1' ]
    cp ready config.env
    profiles_ensure
    [ -f 'out/Xiaomi Redmi Note 17/old.zip' ]
    echo 'DEVICE_MANUFACTURER=Other' > config.env
    echo 'DEVICE_MODEL=Phone' >> config.env
    profiles_ensure
    [ "$(profiles_name p1)" = 'Xiaomi Redmi Note 17' ]
    profiles_rename p1 'Profile #1'
    profiles_ensure
    [ "$(profiles_name p1)" = 'Profile #1' ]
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('device naming avoids duplicates and does not restart when p1 is reused', () => {
  const r = run(workspace(), `
    set -eu
    mv config.env ready
    touch config.env
    profiles_ensure
    profiles_new 'Xiaomi Redmi Note 17'
    profiles_switch p1
    cp ready config.env
    profiles_ensure
    [ "$(profiles_name p1)" = 'Profile #1' ]
    profiles_switch p2
    profiles_delete p1
    cp ready config.env
    profiles_rename p2 Custom
    profiles_new ''
    profiles_ensure
    [ "$(profiles_name p1)" = 'Profile #1' ]
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('new profiles start clean and switches restore both power files and device files', () => {
  const r = run(workspace(), `
    set -eu
    profiles_ensure
    test "$(profiles_name p1)" = 'Xiaomi Redmi Note 17' || exit 9
    mkdir -p src/module src/vendor/bin/hw src/.disabled/module
    echo udfps > src/module/service.sh
    chmod +x src/module/service.sh
    echo hal > src/vendor/bin/hw/fingerprint
    echo disabled > src/.disabled/module/customize.sh
    echo first > src/module/addons.conf
    echo first > config.env
    power=framework/res/xml/power_profile.xml
    mkdir -p src/{,.disabled/}framework/res/xml
    echo live > src/$power
    echo disabled > src/.disabled/$power
    profiles_new Second
    cmp config.env stuff/templates/recoveries/config.env
    cmp src/$power stuff/templates/recoveries/_profile/src/$power
    test ! -e src/.disabled/$power
    test ! -e src/module/service.sh
    test ! -e src/vendor/bin/hw/fingerprint
    test ! -e src/.disabled/module/customize.sh
    cmp src/module/addons.conf stuff/templates/recoveries/_profile/src/module/addons.conf
    rm src/$power
    echo second > src/module/addons.conf
    echo second > config.env
    profiles_switch p1
    test -x src/module/service.sh
    test "$(<src/module/service.sh)" = udfps
    test -f src/vendor/bin/hw/fingerprint
    test -f src/.disabled/module/customize.sh
    test "$(<src/module/addons.conf)" = first
    test "$(<src/$power)" = live
    test "$(<src/.disabled/$power)" = disabled
    test "$(<config.env)" = first
    profiles_switch p2
    test ! -e src/$power
    test ! -e src/module/service.sh
    test ! -e src/vendor/bin/hw/fingerprint
    test ! -e src/.disabled/module/customize.sh
    test "$(<src/module/addons.conf)" = second
    test "$(<config.env)" = second
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('custom XML values stay with their profile and new profiles start clean', () => {
  const r = run(workspace(), `
    set -eu
    profiles_new_with First initial
    mkdir -p src/framework/res/values src/systemui/res/values
    echo 'first framework' > src/framework/res/values/custom.xml
    echo 'first systemui' > src/systemui/res/values/custom.xml
    profiles_save
    profiles_new Second
    grep -q 'This file is for adding custom values to the overlay package. Persists the build outputs.' src/framework/res/values/custom.xml
    grep -q 'This file is for adding custom values to the overlay package. Persists the build outputs.' src/systemui/res/values/custom.xml
    echo 'second framework' > src/framework/res/values/custom.xml
    profiles_switch p1
    test "$(<src/framework/res/values/custom.xml)" = 'first framework'
    test "$(<src/systemui/res/values/custom.xml)" = 'first systemui'
    profiles_switch p2
    test "$(<src/framework/res/values/custom.xml)" = 'second framework'
    grep -q 'This file is for adding custom values' src/systemui/res/values/custom.xml
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('old config-only profiles do not inherit services; marker failure rolls back', () => {
  const r = run(workspace(), `
    set -eu
    mkdir -p src/module stuff/profiles/p2
    echo old > stuff/profiles/p2/config.env
    echo custom > src/module/service.sh
    profiles_new_with First initial
    (profiles_set_active() { return 1; }; profiles_new Broken) && exit 8
    test ! -e stuff/profiles/p3
    (profiles_set_active() { return 1; }; profiles_switch p2) && exit 9
    test "$(profiles_active)" = p1
    test -f src/module/service.sh
    cmp config.env stuff/profiles/p1/config.env
    profiles_switch p2
    test ! -e src/module/service.sh
    profiles_switch p1
    test "$(<src/module/service.sh)" = custom
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('two profiles cannot share a name, whatever the case or spacing', () => {
  const d = workspace();
  const r = run(d, 'profiles_new_with "Pixel 8" >/dev/null || exit 9; profiles_new_with "  pixel   8 "');
  assert.equal(r.status, 1);
  assert.match(r.stderr, /already taken by p1/);
});

test('a rename onto another profile name is refused, but its own is not', () => {
  const d = workspace();
  const r = run(
    d,
    [
      'profiles_new_with "Pixel" >/dev/null || exit 9',
      'profiles_new_with "Note" >/dev/null || exit 9',
      'profiles_rename p1 "NOTE" && exit 8', // duplicate: must fail
      'profiles_rename p2 "Note" || exit 7', // its own name: must pass
      'profiles_name p2',
    ].join('\n')
  );
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'Note');
});

test('the default name skips a number that is already in use', () => {
  const d = workspace();
  const r = run(d, 'profiles_new_with "Profile #2" >/dev/null || exit 9; profiles_new_with "" >/dev/null || exit 9; profiles_name p2');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'Profile #3');
});

test('a profile whose config.env is gone is not switched to', () => {
  const d = workspace();
  const r = run(
    d,
    [
      'profiles_new_with "First" >/dev/null || exit 9',
      'profiles_new_with "Second" >/dev/null || exit 9',
      'rm -f stuff/profiles/p2/config.env',
      'profiles_switch p2',
    ].join('\n')
  );
  assert.equal(r.status, 1);
  assert.match(r.stderr, /has no config\.env/);
  assert.equal(readFileSync(join(d, 'config.env'), 'utf8'), readFileSync(join(d, 'stuff/templates/recoveries/config.env'), 'utf8'));
});

test('config recovery handles missing markers and reused ids', () => {
  const r = run(workspace(), `
    set -eu
    source stuff/scripts/common.sh
    ensure_config
    profiles_ensure
    profiles_new Second
    echo second > config.env
    ensure_config
    rm config.env
    ensure_config
    test "$(<config.env)" = second
    profiles_switch p1
    profiles_delete p2
    profiles_new Third
    rm config.env
    ensure_config
    cmp config.env stuff/templates/recoveries/config.env
    rm config.env stuff/profiles/active
    if seed_config; then exit 8; fi
    test ! -e config.env
  `);
  assert.equal(r.status, 0, r.stderr);
});

// The marker is the only thing saying which profile config.env belongs to. When
// it is gone, a matching saved copy is proof enough; anything else is a guess,
// and a wrong guess overwrites the other device's saved answers on the next
// switch.
test('a lost marker is adopted when config.env matches a profile, and not otherwise', () => {
  const d = workspace();
  const adopted = run(
    d,
    'profiles_new_with "Pixel" >/dev/null || exit 9; rm -f stuff/profiles/active; profiles_ensure >/dev/null; profiles_active'
  );
  assert.equal(adopted.stdout.trim(), 'p1');

  const d2 = workspace();
  const guessed = run(
    d2,
    [
      'profiles_new_with "Pixel" >/dev/null || exit 9',
      'profiles_new_with "Note" >/dev/null || exit 9',
      'rm -f stuff/profiles/active',
      // Absolute, like every other write here: a snippet that runs with the
      // wrong cwd must never reach the checkout's own config.env. One that did
      // left a codename line in it, and the line was committed.
      'printf "DEVICE_CODENAME=edited\\n" >> "$ROOT/config.env"',
      'profiles_ensure >/dev/null || true',
      'echo "active=[$(profiles_active)]"',
      'profiles_switch p1 >/dev/null 2>&1 || exit 9',
      'grep -c edited stuff/profiles/p2/config.env || true',
    ].join('\n')
  );
  assert.match(guessed.stdout, /active=\[\]/);
  assert.match(guessed.stderr, /no profile is active/);
  // The edit must not be saved into a profile nobody proved it belonged to.
  assert.equal(guessed.stdout.trim().split('\n').pop(), '0');
});

test('a name with a pipe does not break the table', () => {
  const d = workspace();
  const r = run(d, 'profiles_new_with "Pixel" >/dev/null || exit 9; profiles_rename p1 "a|b" >/dev/null || exit 9; profiles_print');
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /a\/b/);
  assert.ok(!r.stdout.includes('a|b'), r.stdout);
});

// The device cell is built from config.env, which is hand-edited: a pipe in the
// model name used to add a column to the table and a tab added a field to the
// machine listing, so the app showed half a device and dropped the rest.
test('a device name with a pipe or a tab stays inside its cell', () => {
  const d = workspace();
  writeFileSync(
    join(d, 'config.env'),
    ['DEVICE_MANUFACTURER=Xiaomi', 'DEVICE_MODEL="A|B\tC"', 'DEVICE_CODENAME=zephyr', ''].join('\n')
  );
  const r = run(d, 'profiles_list');
  assert.equal(r.status, 0, r.stderr);
  const line = r.stdout.trim();
  assert.equal(line.split('\t').length, 4, line);
  const cell = line.split('\t')[3];
  assert.match(cell, /A\/B C/);
  assert.ok(!cell.includes('|'), cell);

  const shown = run(d, 'profiles_print');
  assert.equal(shown.status, 0, shown.stderr);
  assert.match(shown.stdout, /A\/B C/);
});

// Creating a profile claims its folder first, so the folder itself is in the
// listing while the name is being checked. A name equal to the folder's own
// default number must not read as a duplicate of itself, and a refused name must
// not leave an empty folder behind for the list to show.
test('a new profile claims its folder without tripping over its own name', () => {
  const d = workspace();
  const r = run(
    d,
    [
      'profiles_new_with "Profile #2" >/dev/null || exit 9',
      'echo "after-dup=[$(profiles_new_with "profile #2" 2>/dev/null)] ids=[$(profiles_ids | tr "\\n" ",")]"',
      'profiles_new_with "" >/dev/null || exit 8',
      'echo "name=[$(profiles_name p2)]"',
      'profiles_list | cut -f3 | tr "\\n" ","',
    ].join('\n')
  );
  assert.equal(r.status, 0, r.stderr);
  // The refused name went to p1 and took its folder with it.
  assert.match(r.stdout, /after-dup=\[\] ids=\[p1,\]/);
  // #2 belongs to p1, so the new folder p2 takes the next free number rather
  // than claiming one that is in use.
  assert.match(r.stdout, /name=\[Profile #3\]/);
  assert.match(r.stdout, /^Profile #2,Profile #3,$/m);
});

test('output follows rename and never takes legacy or deleted profile builds', () => {
  const r = run(workspace(), `
    set -eu
    mkdir -p out/Pixel
    touch out/Pixel/legacy.zip out/old-ksu.zip
    profiles_new_with Pixel
    profiles_output
    test "$OUT_REL" = 'out/Pixel (2)'
    touch "$OUT_DIR/first-ksu.zip"
    profiles_new 'Phone: 2/Pro'
    profiles_output
    test "$OUT_REL" = 'out/Phone_ 2_Pro'
    test ! -e "$OUT_DIR/first-ksu.zip"
    profiles_rename p1 'Pixel 8'
    test -f 'out/Pixel 8/first-ksu.zip'
    profiles_delete p1
    profiles_new 'Pixel 8'
    profiles_output
    test "$OUT_REL" = 'out/Pixel 8 (2)'
    test -f 'out/Pixel 8/first-ksu.zip'
    test -f out/Pixel/legacy.zip
    test -f out/old-ksu.zip
    profiles_rename p1 '../CON'
    profiles_output
    test "$OUT_REL" = out/_CON
    echo '..' > stuff/profiles/p1/output
    if profiles_output; then exit 9; fi
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('an old build without .profile-id is accepted, healed and moved on rename', () => {
  const r = run(workspace(), `
    set -eu
    profiles_new_with Pixel
    profiles_output
    touch "$OUT_DIR/a.zip"
    rm -f "$OUT_DIR/.profile-id"
    profiles_output lookup
    test ! -e "$OUT_DIR/.profile-id"
    profiles_output
    test "$(<"$OUT_DIR/.profile-id")" = p1
    rm -f "$OUT_DIR/.profile-id"
    profiles_rename p1 'Pixel 8'
    test -f 'out/Pixel 8/a.zip'
    test "$(<'out/Pixel 8/.profile-id')" = p1
    test ! -e out/Pixel
    profiles_output
    test "$OUT_REL" = 'out/Pixel 8'
    profiles_rename p1 'Pixel 8'
    profiles_output
    test "$OUT_REL" = 'out/Pixel 8'
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('rename moves the output folder and takes a free name on a collision', () => {
  const r = run(workspace(), `
    set -eu
    mkdir -p out/Taken
    touch out/Taken/legacy.zip
    profiles_new_with Pixel
    profiles_output
    touch "$OUT_DIR/a.zip"
    profiles_rename p1 Taken
    test -f 'out/Taken (2)/a.zip'
    test "$(<'out/Taken (2)/.profile-id')" = p1
    test -f out/Taken/legacy.zip
    profiles_output
    test "$OUT_REL" = 'out/Taken (2)'
    test "$(<stuff/profiles/p1/output)" = 'Taken (2)'
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('lookup is read-only for outputs and rejects another profile’s folder', () => {
  const r = run(workspace(), `
    set -eu
    profiles_new_with Pixel
    profiles_output lookup
    test ! -e out
    profiles_output
    profiles_new Galaxy
    echo Pixel > stuff/profiles/p2/output
    if profiles_output; then exit 9; fi
    rm stuff/profiles/p2/output
    profiles_output
    ln -s ../Pixel "$OUT_DIR/apks"
    if profiles_output; then exit 8; fi
  `);
  assert.equal(r.status, 0, r.stderr);
});

test('an id is not a path: nothing outside stuff/profiles is touched', () => {
  const d = workspace();
  const r = run(
    d,
    [
      'mkdir -p victim',
      'profiles_switch "../victim" || echo "switch=$?"',
      'profiles_delete "p1/../../victim" || echo "delete=$?"',
      'profiles_has ".." || echo "has=$?"',
      '[ -d victim ] || exit 3',
    ].join('\n')
  );
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /switch=2/);
  assert.match(r.stdout, /delete=2/);
  assert.match(r.stdout, /has=1/);
  assert.ok(existsSync(join(d, 'victim')), 'a refused id removed a folder');
});