#!/bin/zsh
# Builds DropConvert.app into ./build (release, ad-hoc signed).
# Usage: scripts/build_app.sh [--open]
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/DropConvert.app
VERSION=${VERSION:-1.0.0}

swift build -c release --product DropConvert
BIN=$(swift build -c release --show-bin-path)/DropConvert

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DropConvert"

doc_types() {
  local name=$1; shift
  echo "    <dict>"
  echo "      <key>CFBundleTypeName</key><string>$name</string>"
  echo "      <key>CFBundleTypeRole</key><string>Viewer</string>"
  echo "      <key>LSHandlerRank</key><string>Alternate</string>"
  echo "      <key>LSItemContentTypes</key><array>"
  for t in "$@"; do echo "        <string>$t</string>"; done
  echo "      </array>"
  echo "    </dict>"
}

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DropConvert</string>
  <key>CFBundleDisplayName</key><string>DropConvert</string>
  <key>CFBundleIdentifier</key><string>app.dropconvert.DropConvert</string>
  <key>CFBundleExecutable</key><string>DropConvert</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>CFBundleDocumentTypes</key>
  <array>
$(doc_types "Image" public.heic public.heif public.png public.jpeg org.webmproject.webp public.tiff com.microsoft.bmp com.compuserve.gif public.svg-image)
$(doc_types "Audio" public.mp3 public.mpeg-4-audio com.microsoft.waveform-audio public.aiff-audio public.aifc-audio org.xiph.flac public.aac-audio com.apple.coreaudio-format)
$(doc_types "Video" com.apple.quicktime-movie public.mpeg-4 com.apple.m4v-video public.avi org.matroska.mkv org.webmproject.webm)
$(doc_types "Document" com.adobe.pdf public.plain-text public.rtf public.html net.daringfireball.markdown)
$(doc_types "Data" public.json public.comma-separated-values-text public.tab-separated-values-text public.yaml public.xml com.apple.property-list)
  </array>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - --options runtime "$APP" >/dev/null 2>&1 || codesign --force --sign - "$APP"
echo "Built $APP"
[[ "${1:-}" == "--open" ]] && open "$APP"
exit 0
