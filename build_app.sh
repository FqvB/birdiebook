#!/bin/bash
# Builds BirdieBook.app in this folder. The app keeps using the courses in this folder, wherever the app itself is moved.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
application=BirdieBook.app
rm -rf "$application"
mkdir -p "$application/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/BirdieBook" "$application/Contents/MacOS/"

information="$application/Contents/Info.plist"
plutil -create xml1 "$information"
plutil -insert CFBundleName -string BirdieBook "$information"
plutil -insert CFBundleExecutable -string BirdieBook "$information"
plutil -insert CFBundleIdentifier -string com.fqvb.birdiebook "$information"
plutil -insert CFBundlePackageType -string APPL "$information"
plutil -insert CFBundleShortVersionString -string 1.0 "$information"
plutil -insert CFBundleVersion -string 1 "$information"
plutil -insert LSMinimumSystemVersion -string 14.0 "$information"
plutil -insert NSHighResolutionCapable -bool true "$information"
plutil -insert BirdieBookFolder -string "$PWD" "$information"

codesign --force --sign - "$application"
echo "Built $PWD/$application"
