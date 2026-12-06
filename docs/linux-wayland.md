# Linux / Ubuntu 26.04 (Wayland)

This port targets **Ubuntu Desktop 26.04 LTS (GNOME 50 / Mutter 50)** on a
native Wayland session. Xorg and Xwayland are not supported: GLFW is built
with `_GLFW_WAYLAND` only and `Window.init` sets
`GLFW_PLATFORM = GLFW_PLATFORM_WAYLAND` before `glfwInit`.

## Stack

```
zui Window (public API unchanged)
├─ win32 backend        unchanged Windows path
└─ wayland backend
   ├─ GLFW 3.4 (Wayland only) → xdg-shell, EGL, libdecor
   ├─ libzsk.so          Skia + zsk C++ wrapper (system libstdc++)
   ├─ wl_extras.c        zwp_text_input_v3 + wl_data_device clipboard
   └─ linux_services.c   XDG portal file dialog, xdg-open, libcurl HTTP
```

Rendering is Skia Ganesh over GLFW's EGL context. The Linux prebuilt
`libskia.a` has no native GL interface (`GrGLMakeNativeInterface_none.o`), so
`zsk.cpp` assembles one with `GrGLMakeAssembleInterface()` and
`glfwGetProcAddress`. Fonts come from FontConfig (LibreType + HarfBuzz); the
Linux Skia archive has ICU data embedded, so no `icudtl.dat` is installed.

## Build dependencies

```sh
sudo apt install build-essential cmake ninja-build pkg-config \
  libwayland-dev wayland-protocols libxkbcommon-dev libdecor-0-dev \
  libfontconfig1-dev libfreetype-dev libharfbuzz-dev libexpat1-dev \
  libpng-dev libjpeg-dev libdbus-1-dev libcurl4-openssl-dev \
  libgl1-mesa-dev libegl1-mesa-dev
```

`libdecor` is loaded at runtime by GLFW for decorated windows. Frameless
windows (`system_menu = false`, used by MyTable) disable libdecor and draw
their own caption; `xdg_toplevel.move` / `xdg_toplevel.resize` are used for
drag and edge resizing. Mutter does not implement `xdg-decoration`, so
server-side decorations are not an option.

## Vendor binaries

- Skia: `rust-skia/skia-binaries` 0.81.0, Linux key
  `...-x86_64-unknown-linux-gnu-gl-textlayout`.
- Two headers not present in the Windows-only header subset are vendored from
  the matching Skia tree:
  `include/ports/SkFontMgr_fontconfig.h` and
  `include/gpu/ganesh/gl/GrGLAssembleInterface.h`.
- DuckDB: official 2.0.1 `libduckdb.so` plus pinned loadable extensions
  (`httpfs`, `mysql_scanner`, `postgres_scanner`, `excel`) under
  `vendor/duckdb/extensions/v2.0.1/linux_amd64/`. The engine sets
  `extension_directory` to the installed directory and loads them at worker
  startup.

`node scripts/vendor.mjs fetch` selects the host platform. On Linux it uses
`$HTTPS_PROXY` / `$HTTP_PROXY` when set (via curl).

## Desktop integration

- `GLFW_WAYLAND_APP_ID` is `mytable`.
- `packaging/linux/mytable.desktop` and hicolor PNG icons are installed by
  `build.zig`; runtime window icons are not possible on Wayland.
- `packaging/linux/build_deb.sh` produces
  `zig-out/deb/mytable_<version>_amd64.deb`, installing:
  - `/usr/bin/mytable`
  - `/usr/lib/mytable/libzsk.so`, `libduckdb.so`, `extensions/…`
  - desktop entry + icons
  The binary has `$ORIGIN/../lib/mytable` on its RPATH.

## Input method

`wl_extras.c` binds `zwp_text_input_v3` for GLFW's seat and implements the
preedit / commit / cursor-rectangle flow:

- focused editable node (`onchar != null`) → enable + content type + cursor
  rectangle;
- `preedit_string` → `zui.ime.preedit()` (HTML input and the text field render it inline; the SQL editor currently receives committed text only);
- `commit_string` → queued commit, dispatched as normal character events;
- `done` / `leave` clear the composition;
- candidate list is positioned from the caret's logical surface coordinates.

GLFW's raw char event is ignored only when a commit is queued for the same
poll batch, so synthetic test events and non-IME text still work.

## Known limitations

- **Elasticsearch on Linux**: the `duckdb-elasticsearch` extension has no
  prebuilt DuckDB 2.0.1 Linux binary, and its current source targets a newer
  DuckDB core API. The other six extensions (json, parquet, httpfs, excel,
  mysql_scanner, postgres_scanner) are available; the Linux extension
  manifest check expects six.
- Tray icons are not implemented (MyTable does not use one).
- The app icon is desktop-entry-based; `AppConfig.icon` remains a Windows
  runtime-icon feature.
- `window.center` is a no-op on Wayland (compositor placement).
- Accessibility (AT-SPI) is not wired.
- The SQL editor does not yet render the IME preedit inline (the field and
  HTML input do); commits insert correctly.

## Validation

```sh
zig build test
zig build gallery-check
zig build mytable-check
```

For a headless compositor, run a nested Weston headless instance:

```sh
weston --backend=headless-backend.so --socket=wayland-test
WAYLAND_DISPLAY=wayland-test zig build gallery-check
```
