#!/bin/zsh
# Builds a universal MacDirStat.app into ./build. ARCHS=arm64 (or x86_64) builds just one.
# --run launches it, --install copies it to ~/Applications, --zip packages it for a release.
set -e
cd "$(dirname "$0")"
APP=build/MacDirStat.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
pids=()
ARCHS=(${=ARCHS:-arm64 x86_64})
for arch in $ARCHS; do
  swiftc -O -target $arch-apple-macosx13.0 -o build/MacDirStat-$arch Sources/*.swift &
  pids+=($!)
done
for p in $pids; do wait $p; done
lipo -create build/MacDirStat-$^ARCHS -output "$APP/Contents/MacOS/MacDirStat"
rm build/MacDirStat-$^ARCHS
cp Info.plist "$APP/Contents/"
cp AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "built $PWD/$APP"
if [[ "$1" == "--install" ]]; then
  pkill -x MacDirStat 2>/dev/null || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/MacDirStat.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/MacDirStat.app
  echo "installed ~/Applications/MacDirStat.app"
elif [[ "$1" == "--run" ]]; then
  pkill -x MacDirStat 2>/dev/null || true
  open "$APP"
elif [[ "$1" == "--zip" ]]; then
  ditto -c -k --norsrc --noextattr --keepParent "$APP" build/MacDirStat.zip
  echo "packaged $PWD/build/MacDirStat.zip"
fi
