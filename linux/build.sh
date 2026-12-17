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
tar -C "$dist" -czf "$dist/fish-launcher-linux-x64.tar.gz" fish-launcher
echo "Built $dist/fish-launcher-linux-x64.tar.gz (version $version)"
