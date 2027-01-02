<p align="center">
  <img src="assets/icon.png" width="120" alt="Treble RRO Creator">
</p>

<h1 align="center">Treble RRO Creator</h1>

<p align="center">Builds the overlay module that teaches a GSI about your phone's screen, brightness curve and fingerprint sensor.</p>

<p align="center">
  <a href="https://github.com/uzbforce/treble-rro-creator"><img alt="Platform" src="https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20Termux-B93D0E?style=flat-square"></a>
  <a href="docs/configuration.md"><img alt="Settings" src="https://img.shields.io/badge/config-one%20env%20file-B93D0E?style=flat-square"></a>
  <a href="#output"><img alt="Output" src="https://img.shields.io/badge/output-flashable%20module-B93D0E?style=flat-square"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-MIT-1F2328?style=flat-square"></a>
</p>

---

<img width="1250" height="938" alt="image" src="https://github.com/user-attachments/assets/774f527a-6531-4234-9a58-d65d5e177b44" />

---

A GSI boots generic: square screen corners, no cutout, a brightness curve written for some other panel, and an in-display fingerprint reader it cannot locate. This project writes a static RRO with the real values and packs it into one zip you install with Magisk, KernelSU / KSU Next or APatch.

Two front ends run the same build off the same `config.env`:

| | Windows | Linux | Termux |
|---|---|---|---|
| **Desktop app** | `treble-rro-creator.cmd` | `./treble-rro-creator.sh` | not available |
| **Terminal menu** | `build.cmd` | `./build.sh` | `./build.sh` |

The app has tabs for Build, **Wrap**, config.env, Addons, Device (adb console), Auto Detect, UDFPS, Files and Docs, and a **Profiles** button for saved setups. The menu offers the same jobs as numbered choices, plus **`w` Web app** to open it on Windows or Linux; on Termux or over ssh the menu is the whole interface.

## Quick start

```bash
git clone https://github.com/uzbforce/treble-rro-creator
cd treble-rro-creator
./build.sh          # Linux, Termux, Git Bash  → terminal menu
```

```bat
build.cmd           :: Windows               → terminal menu
```

1. `2` config.env — fill in codename, manufacturer, model, corner radius, status bar height.
2. `5` Auto Detect, `6` UDFPS, `7` Match property — read those numbers off the phone instead of guessing.
3. `1` → `2` Build. The module lands in `out/<profile>/`.

The first run installs what is missing: aapt2, zipalign, apksigner, Java and the `framework-res.apk` resource dictionary. Later runs skip straight to the menu.

Full walkthroughs: [docs/gui.md](docs/gui.md) · [docs/windows.md](docs/windows.md) · [docs/termux.md](docs/termux.md).

## Requirements

| Platform | Needs |
|---|---|
| **Windows** | [Git for Windows](https://git-scm.com/download/win) and JDK 17+ (`winget install EclipseAdoptium.Temurin.17.JDK`) |
| **Linux** | `bash`, `curl` or `wget`, `unzip`, `zip`, JDK 17+ — `./build.sh setup` installs the rest |
| **Termux** | Termux from **F-Droid**, not Google Play; `pkg install git`, then `./build.sh` |
| **Phone** | A GSI-based ROM and any of Magisk, KernelSU, KSU Next, APatch |

Root is only needed on Termux, where the phone probes read the device the tool is running on (`tsu ./build.sh`).

## What it configures

| Area | Settings |
|---|---|
| Screen shape | `ROUNDED_CORNER_RADIUS`, `DISPLAY_CUTOUT`, waterfall edges |
| Status bar | `STATUS_BAR_HEIGHT`, landscape variant, paddings, privacy dot |
| Brightness | dim / dark / doze / min / max, auto-brightness, `power_profile.xml` |
| Display timing | `DEFAULT_REFRESH_RATE`, `PEAK_REFRESH_RATE`, AOD, doze, burn-in protection |
| Fingerprint | `HAS_UDFPS`, `UDFPS_X` / `_Y` / `_RADIUS`, Samsung FOD, optional vendor HAL |
| Radios and extras | `HAS_5G`, `HAS_VOLTE`, double-tap-to-wake |
| Module only | addons (`src/module/addons.conf`), live WebUI page, `sepolicy.rule`, VINTF fragments |

Every key, its default and accepted values: [docs/configuration.md](docs/configuration.md).

## config.env

Required:

| Key | Example | Where it comes from |
|---|---|---|
| `DEVICE_CODENAME` | `r3q` | `adb shell getprop ro.product.device` |
| `DEVICE_MANUFACTURER` | `samsung` | `getprop ro.product.manufacturer` |
| `DEVICE_MODEL` | `SM-A908N` | `getprop ro.product.model` |
| `DEVICE_PROP_NAME` | `persist.sys.overlay.r3q` | set by the module; leave empty for an unconditional overlay |
| `DEVICE_PROP_VALUE` | `true` | value the key above must equal |
| `ROUNDED_CORNER_RADIUS` | `135` | stock overlay, or measured on the screen |
| `STATUS_BAR_HEIGHT` | `113` | stock overlay, or `dumpsys window` |

Everything else has a default and can be left alone.

Two things worth knowing before the first build:

- **`src/framework/res/xml/power_profile.xml` must be yours.** Until you replace it, the empty template is detected and left out of the APK rather than overwriting the GSI's battery and CPU data. See [docs/device-extraction.md](docs/device-extraction.md#power-profile-power_profilexml--mandatory).
- **`config.env` is not tracked.** The tool restores a missing file from the active profile's backup in `stuff/profiles/<id>/backups/` or its saved settings. Before you use profiles, it checks `stuff/backups/config.env`. **No `config.env` yet?** The first run offers the filled-in Samsung A90 5G example (`config.env.example`) or writes a placeholder that says what to edit.

## Profiles

A profile saves `config.env`, `src/module/`, `src/vendor/`, `src/framework/res/xml/power_profile.xml`, the two `values/custom.xml` files and disabled copies of these device files. Switching saves your current setup and replaces those files, including custom fingerprint services and custom values. Other source files stay shared.

Builds, automatic installs and cleanup use only `out/<profile>/`. Renaming a profile moves its folder. Deleting a profile keeps its builds. Older shared outputs are left untouched. Unsafe filename characters are replaced and a numbered suffix avoids collisions. Use `./build.sh install --zip PATH` to select a specific ZIP.

| Where | How |
|---|---|
| Desktop app | **Profiles** in the header → Use / Rename / Delete / New profile |
| Terminal menu | `p` Profiles |
| Command line | `./build.sh profiles` (list), `profiles new "Name"`, `profiles switch p2`, `profiles rename p2 "Name"`, `profiles delete p3` |

The first profile takes its name from `DEVICE_MANUFACTURER` and `DEVICE_MODEL` in `config.env`, for example **Xiaomi Redmi Note 17**. It stays **Profile #1** until both values are set. This happens only once and never replaces a name you chose.

The first profile keeps your current setup. **New profile** saves the active profile and opens the shipped defaults. Your custom services, addons and power data stay with the old profile. Deleting an inactive profile removes its saved files and backups. The saved copies live in `stuff/profiles/` and are git-ignored, like `config.env` itself.

## Wrapping an APK that already exists

`wrap` packs an overlay APK that was built somewhere else — a repo zip, another
builder's output, a hand-signed APK — into a flashable test module. Nothing is
compiled, and one APK (framework) or two (framework + SystemUI) are both fine.
The zip goes to `out/<profile>/wrap/`, apart from the release builds.

```bash
./build.sh wrap --overlay overlay.apk
./build.sh wrap --overlay overlay.apk --systemui overlay-systemui.apk --name my-test
```

In the app, the **Wrap** tab has a **Choose…** button for each APK and creates
the module in one click; the terminal menu has **Build → 9 Wrap APK**. The
package names are read from the APKs themselves, so the install check after
flashing names the right overlays.

## Commands

| Command | Does |
|---|---|
| `./build.sh` | Terminal menu; a plain build when there is no terminal |
| `./build.sh build` | Build, installing missing tools first |
| `./build.sh setup` | Install or repair the toolchain |
| `./build.sh doctor` | Check the toolchain, change nothing (exit 0 = ready) |
| `./build.sh check` | Validate `config.env`, build nothing |
| `./build.sh --dry-run` | Print every resource the config emits, build nothing |
| `./build.sh install` | Copy the newest zip to the phone, install it, reboot, verify it is live |
| `./build.sh wrap` | Pack an overlay APK you already have (optionally a SystemUI one) into `out/<profile>/wrap/` |
| `./build.sh profiles` | Saved `config.env` setups: show, new, switch, rename, delete |
| `./build.sh clean` | Remove `stuff/build/` and `out/<profile>/` |
| `./build.sh clean --all` | Start over for a different device (restores templates) |
| `./build.sh menu` | Force the menu when there is no terminal |
| `./build.sh --version` | Print the version (also `-V`; it is the single line in `stuff/VERSION`) |

Flags: `-y` / `--yes`, `--with-vendor-hals`, `--xiaomi-fod`, `--allow-unknown-resources`, `--force` (with `setup`), `--no-su` (Termux: skip the up-front root question), `--help`. With `install`: `--device SERIAL`, `--zip PATH`, `--no-reboot`. With `wrap`: `--overlay APK`, `--systemui APK`, `--name ID`. Same words on Windows with `build.cmd`.

`--dry-run` is the fast loop: it prints type, name, value and target APK for each resource without aapt2, signing or packaging.

To check the project itself (scripts, resource writer, docs anchors), run `bash stuff/tests/run.sh` — this is what CI runs, and it needs no Android tools.

## Output

| File | Use |
|---|---|
| `out/<profile>/<name>-ksu.zip` | **The module.** Install in Magisk, KernelSU, KSU Next or APatch, then reboot |
| `out/<profile>/apks/<name>.apk` | Signed framework overlay |
| `out/<profile>/apks/<name>-systemui.apk` | Signed SystemUI overlay, when generated |
| `out/<profile>/<name>-hardware-overlay.zip` | Source tree to submit to the [Doze-off overlay repo](https://github.com/Doze-off/vendor_hardware_overlay) |
| `out/<profile>/<name>-hardware-overlay-test.zip` | Test module for that source tree |
| `out/<profile>/<name>-overrides.txt` | Every resource marked `APPLIES` or `IGNORED` against the target framework |
| `out/<profile>/wrap/<id>.zip` | A wrapped test module, from `./build.sh wrap` or the **Wrap** tab |

The `-ksu` suffix is historical; the zip is a standard module and works in all four managers. To copy the build to `/sdcard/treble-rro-creator`, use `8` Files → `1` Copy.

> **KernelSU / KSU Next:** mount with Magic Mount, or Hybrid Mount in magic mode. OverlayFS mounts fine but turns one bad `sepolicy.rule` or VINTF fragment into a bootloop. Reasoning in [docs/how-it-works.md](docs/how-it-works.md#the-flashable-module).

Two more things the build will not do for you: do not copy the APKs into `/system/product/overlay/` by hand (dynamic partitions drop them and the module's permissions are missing), and expect the overlays to be static — Android enables them at boot, `cmd overlay enable` changes nothing afterwards.

## After installing

**WebUI.** The module carries a page in `webroot/`. Open it from the manager (KernelSU, KSU Next, APatch) and change corner radius, status bar height or paddings without rebuilding: it writes the value into `resources.arsc` of the installed APK and restarts the framework. Magisk needs a WebUI host such as WebUI X, KsuWebUI or MMRL. Notes: [docs/webui.md](docs/webui.md).

**Addons.** Tweaks that are not `config.env` keys: volume panel side, keep-screen-on, hide clock, 180° rotation, notch masking. Pick them in the app under Addons; live ones are re-applied on boot, overlay ones are written into the APK. List: [docs/addons.md](docs/addons.md).

**Submitting to the GSI.** `out/<profile>/<name>-hardware-overlay.zip` contains the folders, the `overlay.mk` lines and a filled-in `HOW-TO-SUBMIT.md`. Read [docs/submission.md](docs/submission.md) before the pull request — the wiki's `+*brand/model*` pattern never matches, and the zip writes the exact property value instead.

Verify an active overlay:

```bash
adb shell cmd overlay list | grep <your-package>
adb shell cmd overlay lookup <your-package> android:dimen/rounded_corner_radius
```

## Project layout

| Path | Holds |
|---|---|
| `build.sh`, `build.cmd` | Entry point: menu and build |
| `treble-rro-creator.sh`, `.cmd` | Desktop app; builds itself first |
| `config.env` | Your device values |
| `src/framework/res/`, `src/systemui/res/` | Overlay resources you edit |
| `src/module/` | Module overrides, `sepolicy.rule`, `addons.conf` |
| `src/webui/` | WebUI page and `apply.sh`, packed as `webroot/` |
| `src/vendor/` | Extracted vendor HALs, optional and git-ignored |
| `out/` | APKs, zips, override report (git-ignored) |
| `gui/` | Desktop app sources (GTK + WebKit, Go) |
| `docs/` | Guides |
| `stuff/` | Scripts, templates, signing key, tests, downloaded tools, build scratch |

## Docs

| Guide | Covers |
|---|---|
| [configuration.md](docs/configuration.md) | Every `config.env` key |
| [detect.md](docs/detect.md) | Reading cutout, corners, status bar, refresh rate |
| [udfps.md](docs/udfps.md) | Fingerprint coordinates and touch-panel FOD mode |
| [addons.md](docs/addons.md) | Module tweaks |
| [webui.md](docs/webui.md) | Editing values after install |
| [submission.md](docs/submission.md) | Getting the overlay into the GSI |
| [device-extraction.md](docs/device-extraction.md) | Vendor HALs and `power_profile.xml` |
| [gui.md](docs/gui.md) | Desktop app |
| [windows.md](docs/windows.md) | Windows, PowerShell, WSL |
| [termux.md](docs/termux.md) | Building on the phone |
| [troubleshooting.md](docs/troubleshooting.md) | Build failures, bootloops, inactive overlays |
| [how-it-works.md](docs/how-it-works.md) | RRO mechanics and build steps |

## Upgrading from an older layout

`build.sh` moves anything it finds in the old paths (`res/`, `systemui_overlay/res/`, `YOUR BACKUPS/`, root-level `scripts/` and friends) into the current ones on the next run, copying first and deleting afterwards. Old commands map straight across: `setup.sh` → `build.sh setup`, `setup.sh --doctor` → `build.sh doctor`, `cleanup.sh` → `build.sh clean`.

---

Reference device: Samsung Galaxy A90 5G (SM-A908N / `r3q`). MIT licensed — see [LICENSE](LICENSE).
