#!/bin/bash
# Builds BirdieBook.app in this folder. The app keeps using the courses in this folder, wherever the app itself is moved.
#
#   ./build_app.sh        for this Mac
#   ./build_app.sh dmg    BirdieBook.dmg for others: runs on every Mac and keeps its courses in Documents/BirdieBook
set -euo pipefail
cd "$(dirname "$0")"

version=1.5-beta.1
options=(-c release)
application=BirdieBook.app
if [ "${1:-}" = dmg ]; then
    # Without debug information and full file names, the app does not contain the folder names of this Mac.
    options+=(--arch arm64 --arch x86_64 -Xswiftc -gnone -Xswiftc -enable-upcoming-feature -Xswiftc ConciseMagicFile)
    work_folder="$(mktemp -d)"
    mkdir "$work_folder/contents"
    application="$work_folder/contents/BirdieBook.app"
fi
swift build "${options[@]}"
rm -rf "$application"
mkdir -p "$application/Contents/MacOS" "$application/Contents/Resources"
cp docs/BirdieBook.icns "$application/Contents/Resources/"
cp Sources/LASzip/COPYING.txt "$application/Contents/Resources/LASzip licence.txt"
cp "$(swift build "${options[@]}" --show-bin-path)/BirdieBook" "$application/Contents/MacOS/"

information="$application/Contents/Info.plist"
plutil -create xml1 "$information"
plutil -insert CFBundleName -string BirdieBook "$information"
plutil -insert CFBundleExecutable -string BirdieBook "$information"
plutil -insert CFBundleIconFile -string BirdieBook "$information"
plutil -insert CFBundleIdentifier -string com.fqvb.birdiebook "$information"
plutil -insert CFBundlePackageType -string APPL "$information"
plutil -insert CFBundleShortVersionString -string "$version" "$information"
plutil -insert CFBundleVersion -string 1 "$information"
plutil -insert LSMinimumSystemVersion -string 14.0 "$information"
plutil -insert NSHighResolutionCapable -bool true "$information"
if [ "${1:-}" != dmg ]; then plutil -insert BirdieBookFolder -string "$PWD" "$information"; fi

if [ "${1:-}" != dmg ]; then
    codesign --force --sign - "$application"
    echo "Built $PWD/$application"
    exit
fi

strip -S -x "$application/Contents/MacOS/BirdieBook"
codesign --force --sign - "$application"
ln -s /Applications "$work_folder/contents/Applications"
mkdir "$work_folder/contents/.background"
swift - "$work_folder/contents/.background/arrow.png" <<'SWIFT'
import AppKit
let image = NSImage(size: NSSize(width: 540, height: 340), flipped: false) { area in
    NSColor(red: 0.93, green: 0.96, blue: 0.90, alpha: 1).setFill()
    area.fill()
    let text = "Drag BirdieBook to Applications" as NSString
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18, weight: .medium), .foregroundColor: NSColor.black]
    text.draw(at: NSPoint(x: (540 - text.size(withAttributes: attributes).width) / 2, y: 275), withAttributes: attributes)
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 230, y: 180)); arrow.line(to: NSPoint(x: 308, y: 180))
    arrow.move(to: NSPoint(x: 292, y: 196)); arrow.line(to: NSPoint(x: 308, y: 180)); arrow.line(to: NSPoint(x: 292, y: 164))
    arrow.lineWidth = 5; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    NSColor(red: 0.36, green: 0.55, blue: 0.32, alpha: 1).setStroke()
    arrow.stroke()
    return true
}
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 540, pixelsHigh: 340, bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
image.draw(in: NSRect(x: 0, y: 0, width: 540, height: 340))
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
SWIFT

# Finder stores the window size and icon places in the disk image.
hdiutil create -quiet -volname BirdieBook -srcfolder "$work_folder/contents" -fs HFS+ -format UDRW "$work_folder/writable.dmg"
volume="$(hdiutil attach -noverify -noautoopen "$work_folder/writable.dmg" | sed -n 's/.*\(\/Volumes\/.*\)/\1/p')"
trap 'hdiutil detach -quiet "$volume" 2> /dev/null || true' EXIT
osascript > /dev/null <<APPLESCRIPT
with timeout of 40 seconds
tell application "Finder" to tell disk "$(basename "$volume")"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {300, 200, 840, 568}
    set viewOptions to icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set background picture of viewOptions to file ".background:arrow.png"
    set position of item "BirdieBook.app" to {140, 160}
    set position of item "Applications" to {400, 160}
    update without registering applications
    delay 1
    close
end tell
end timeout
APPLESCRIPT
sync
hdiutil detach -quiet "$volume"
trap - EXIT
rm -f BirdieBook.dmg
hdiutil convert -quiet "$work_folder/writable.dmg" -format UDZO -o BirdieBook.dmg
rm -r "$work_folder"
echo "Built $PWD/BirdieBook.dmg"
