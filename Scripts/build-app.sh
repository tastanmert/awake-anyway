#!/bin/zsh
# Builds "build/Awake Anyway.app".
#
#   Scripts/build-app.sh                      signs with the first Developer ID or Apple Development certificate
#   Scripts/build-app.sh --sign "Identity"    signs with the given certificate
#   Scripts/build-app.sh --native             builds for this Mac's processor only (faster)
set -euo pipefail
cd "${0:A:h}/.."

identity=""
arches=(--arch arm64 --arch x86_64)
while (( $# )); do
  case $1 in
    --sign) identity=$2; shift 2 ;;
    --native) arches=(); shift ;;
    *) print -u2 "unknown option: $1"; exit 2 ;;
  esac
done
if [[ -z $identity ]]; then
  identities=$(security find-identity -v -p codesigning)
  for kind in "Developer ID Application" "Apple Development"; do
    identity=$(print -r -- $identities | sed -n "s/.*\"\($kind: .*\)\"/\1/p" | head -1)
    [[ -n $identity ]] && break
  done
fi

swift build -c release $arches
products=$(swift build -c release $arches --show-bin-path)
helper=io.github.tastanmert.AwakeAnyway.helper
app="build/Awake Anyway.app"
rm -rf "build/Awake Anyway.app"
mkdir -p $app/Contents/{MacOS,Resources,Library/LaunchDaemons}
cp $products/AwakeAnyway $products/AwakeAnywayHelper $app/Contents/MacOS/
cp Packaging/Info.plist $app/Contents/
cp Packaging/AppIcon.icns $app/Contents/Resources/
cp -R Packaging/{en,tr}.lproj $app/Contents/Resources/
cp Packaging/$helper.plist $app/Contents/Library/LaunchDaemons/

if [[ -z $identity ]]; then
  print -u2 "No signing certificate found. Keep Screen On will work. Lid mode will not: macOS only lets signed apps install a helper."
  identity=-
fi
flags=(--force --options runtime --sign $identity)
[[ $identity == "Developer ID"* ]] && flags+=(--timestamp)
codesign $flags --identifier $helper $app/Contents/MacOS/AwakeAnywayHelper
codesign $flags $app
codesign --verify --strict --deep $app
print "$app ($(lipo -archs $app/Contents/MacOS/AwakeAnyway))"
