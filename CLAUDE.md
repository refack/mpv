# mpv Windows Build — Notes

## Build architecture

Two-stage setup to keep `meson setup` fast (no cmake subprojects on every run).

### Stage 1 — One-time dep sysroot (`build-deps.ps1`, run rarely)

Builds cmake-heavy deps from source in `./subprojects/` and cmake-installs them to
`.\sysroot\`. Run this when deps are first set up or when their versions change.

Deps built by this script:
- **shaderc** — from `subprojects/shaderc_cmake/`; install with `SHADERC_SKIP_INSTALL=OFF`.
  Produces `shaderc.pc` and `ShadercConfig.cmake` in the sysroot.
- **SPIRV-Cross** — from `subprojects/spirv-cross/`. The cmake package name (`spirv_cross_c`)
  doesn't match what meson looks for (`spirv-cross-c-shared`), so the script also writes a
  hand-crafted `spirv-cross-c-shared.pc` pointing at the installed static libs.

cmake flags for both: `-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_POLICY_DEFAULT_CMP0091=NEW`

### Stage 2 — Fast daily setup (`msvc-clang.ini` + `meson setup`)

`msvc-clang.ini` is the native file passed to `meson setup buildDir --native-file msvc-clang.ini`.

Key settings that make setup fast:
- `wrap_mode = 'nofallback'` — never trigger cmake subproject fallbacks
- ``pkg_config_path` includes `sysroot/lib/pkgconfig` and `buildDir/meson-uninstalled`
- `cmake_prefix_path` includes `sysroot\`
- `d3d11 = 'auto'` — silently disables if sysroot isn't built yet, enables automatically once populated

### `joles-build1.ps1`

Full source build (uses `wrap_mode = forcefallback`). Kept for CI and for bootstrapping
`buildDir` from scratch. Builds to `./build/`.

## Subprojects on disk

The `./subprojects/` directory contains source trees for the cmake-heavy deps.
Only build them via `build-deps.ps1` (explicit), never as automatic meson fallbacks.

Deps in `./subprojects/` that are cmake-based:
- `shaderc/` + `shaderc_cmake/` → shaderc + glslang + SPIRV-Tools
- `spirv-cross/` + `spirv-cross-c-shared/` → SPIRV-Cross
- `vulkan/` + `vulkan-loader/` → Vulkan Loader (currently disabled in msvc-clang.ini)
- `libjxl/` + `libjxl-cmake/` → libjxl (ffmpeg dep only, not a direct mpv dep)
- `aom/` → AOM (ffmpeg dep only, not a direct mpv dep)

## Pre-built external deps

- **FFmpeg** — pre-built cmake install at `E:\3party\ffmpeg\build-cmake\installed`
  Transitive vcpkg deps at `E:\3party\ffmpeg\build-cmake\vcpkg_installed\x64-windows-static\lib`
- **Other meson-native deps** (libplacebo, libass, harfbuzz, luajit, etc.) — built once
  into `buildDir` and found via `buildDir/meson-uninstalled/*.pc`

## Common commands

```powershell
# First-time or dep version bump (builds to .\sysroot\):
.\build-deps.ps1

# Daily iteration (fast, no cmake):
meson setup buildDir --native-file msvc-clang.ini
# or if buildDir already exists:
meson setup --reconfigure buildDir

# Change a single option without re-running setup:
meson configure buildDir -Dsome-option=value

# Full source rebuild (CI / bootstrap):
.\joles-build1.ps1
```

## meson.build notes

- `d3d11` at line 1152 requires `win32-desktop AND shaderc AND spirv-cross`.
  With `d3d11 = 'auto'`, this gracefully disables d3d11 if either dep is missing.
  With `d3d11 = 'enabled'`, it errors — only use `enabled` once the sysroot is built.
- SPIRV-Cross cmake package name mismatch: meson looks for `spirv-cross-c-shared`,
  cmake installs as `spirv_cross_c`. Always use the hand-written `.pc` file approach.