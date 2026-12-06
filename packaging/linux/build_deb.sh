#!/usr/bin/env bash
# Build the Linux .deb from a `zig build` output tree.
#
#   ./packaging/linux/build_deb.sh [--no-build]
#
# The package layout keeps the big shared objects and the pinned DuckDB
# extensions in /usr/lib/mytable, so the binary needs the RPATH
# `$ORIGIN/../lib/mytable` added by build.zig.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo"

if [[ "${1:-}" != "--no-build" ]]; then
    zig build -Doptimize=ReleaseSafe install
fi

version="$(sed -n 's/.*\.version = "\([^"]*\)".*/\1/p' build.zig.zon | head -1)"
[[ -n "$version" ]] || version="0.1.0"

out="$repo/zig-out"
pkg="$repo/.zig-cache/deb/mytable_${version}_amd64"
rm -rf "$pkg"
mkdir -p "$pkg/DEBIAN" \
         "$pkg/usr/bin" \
         "$pkg/usr/lib/mytable" \
         "$pkg/usr/share/applications" \
         "$pkg/usr/share/doc/mytable"

install -m 0755 "$out/bin/zui_mytable" "$pkg/usr/bin/mytable"
install -m 0755 "$out/bin/libzsk.so" "$pkg/usr/lib/mytable/libzsk.so"
install -m 0755 "$out/bin/libduckdb.so" "$pkg/usr/lib/mytable/libduckdb.so"
cp -a "$out/bin/extensions" "$pkg/usr/lib/mytable/extensions"
install -m 0644 "packaging/linux/mytable.desktop" "$pkg/usr/share/applications/mytable.desktop"

for size in 16 32 48 64 128 256 512; do
    dir="$pkg/usr/share/icons/hicolor/${size}x${size}/apps"
    mkdir -p "$dir"
    install -m 0644 "packaging/linux/icons/${size}x${size}/apps/mytable.png" "$dir/mytable.png"
done

cat > "$pkg/DEBIAN/control" <<EOF
Package: mytable
Version: ${version}
Section: database
Priority: optional
Architecture: amd64
Maintainer: MyTable
Depends: libc6, libstdc++6, libwayland-client0, libwayland-cursor0, libwayland-egl1, libxkbcommon0, libfontconfig1, libfreetype6, libharfbuzz0b, libexpat1, libpng16-16t64 | libpng16-16, libjpeg-turbo8, libcurl4t64 | libcurl4, libdbus-1-3, libgl1, libegl1, libdecor-0-0
Description: SQL workbench and data table manager
 MyTable is a DBeaver-style database workbench built on a Skia UI
 framework, with a native DuckDB engine and a TSX component runtime.
EOF

cat > "$pkg/usr/share/doc/mytable/copyright" <<'EOF'
MyTable is distributed under the MIT license (see the repository LICENSE).
Skia is BSD-3-Clause; GLFW is zlib; DuckDB is MIT; QuickJS-ng is MIT.
EOF

mkdir -p "$repo/zig-out/deb"
dpkg-deb --build --root-owner-group "$pkg" "$repo/zig-out/deb/mytable_${version}_amd64.deb"
echo "built $repo/zig-out/deb/mytable_${version}_amd64.deb"
