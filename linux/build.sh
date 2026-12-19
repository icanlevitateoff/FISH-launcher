#!/usr/bin/env bash
# Builds the Linux launcher and packs it into dist/fish-launcher-linux-x64.tar.gz
#
# Needs: flutter (stable), clang, cmake, ninja, pkgconf, gtk3, and the mingw-w64
# cross compiler for the Proton broker.
#   Arch/CachyOS: sudo pacman -S --needed clang cmake ninja pkgconf gtk3 mingw-w64-gcc
#                 plus Flutter (https://docs.flutter.dev/get-started/install/linux or AUR flutter-bin)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(grep '^version:' "$root/gui/pubspec.yaml" | sed -E 's/version: *"?([^"]*)"?/\1/')"

echo "==> Building the Proton broker"
make -C "$root/linux/broker"

echo "==> Building the auth redirect DLL"
make -C "$root/auth"

echo "==> Building the Flutter app"
cd "$root/gui"
flutter config --enable-linux-desktop >/dev/null
flutter pub get
flutter build linux --release

echo "==> Packing"
dist="$root/dist"
stage="$dist/fish-launcher"
rm -rf "$stage"
mkdir -p "$stage"
cp -r build/linux/x64/release/bundle/. "$stage/"
cp "$root/linux/packaging/fish-launcher.desktop" "$root/linux/packaging/fish-launcher.png" "$stage/"

# The embedded backend: FishMP's LawinServer (icanlevitateoff/LawinServer) replaces the old
# nexe build in gui/assets/backend when its release is available.
# LAWINSERVER_ZIP can be a local zip or another URL; LAWINSERVER_ZIP=none keeps the old one.
lawin="${LAWINSERVER_ZIP:-https://github.com/icanlevitateoff/LawinServer/releases/latest/download/lawinserver-windows-x64.zip}"
if [ "$lawin" != "none" ]; then
  echo "==> Embedding LawinServer from $lawin"
  backend="$stage/data/flutter_assets/assets/backend"
  zip="$dist/lawinserver.zip"
  if [ -f "$lawin" ]; then cp "$lawin" "$zip"; elif ! curl -fsSL -o "$zip" "$lawin"; then rm -f "$zip"; fi
  if [ -f "$zip" ] && unzip -tq "$zip" >/dev/null; then
    rm -rf "$backend"
    mkdir -p "$backend"
    unzip -q "$zip" -d "$backend"
    rm -f "$zip"
  else
    echo "warning: cannot get LawinServer, keeping the bundled backend" >&2
  fi
fi
tar -C "$dist" -czf "$dist/fish-launcher-linux-x64.tar.gz" fish-launcher
echo "Built $dist/fish-launcher-linux-x64.tar.gz (version $version)"
