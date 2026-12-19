#!/bin/sh
# 用法: [PENDINGNET_SIGN_IDENTITY=<identity>] [PENDINGNET_PROVISION_PROFILE=<file>]
#       scripts/sign-macos-development.sh /path/to/PendingNet.app
#
set -eu

app="${1:?usage: scripts/sign-macos-development.sh /path/to/PendingNet.app}"
identity="${PENDINGNET_SIGN_IDENTITY:--}"
sparkle="$app/Contents/Frameworks/Sparkle.framework"
profile="${PENDINGNET_PROVISION_PROFILE:-}"
control="$app/Contents/PlugIns/PendingNetControlsMac.appex"
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
entitlements_src="$root/app/SBTally/PendingNet.entitlements"


# 描述文件在手：把它放进包里，并把 entitlements 里的 $(AppIdentifierPrefix) /
# $(TeamIdentifierPrefix) 展开成描述文件里那个 team —— 手工 codesign 不认构建
# 变量，字面量签进去等于把钥匙串组签废（而且全程零报错）。
prepare_entitlements() {
  cp "$profile" "$app/Contents/embedded.provisionprofile"
  team=$(security cms -D -i "$profile" | plutil -extract TeamIdentifier.0 raw -o - -)
  test -n "$team" || { echo "描述文件里取不到 TeamIdentifier" >&2; exit 2; }
  expanded="$app.entitlements.expanded.plist"
  sed -e "s/[$](AppIdentifierPrefix)/$team./g" \
      -e "s/[$](TeamIdentifierPrefix)/$team./g" "$entitlements_src" > "$expanded"
  if grep -q '[$](' "$expanded"; then
    echo "entitlements 里还有没展开的构建变量：$(grep -o '[$]([A-Za-z]*)' "$expanded" | sort -u | tr '\n' ' ')" >&2
    exit 2
  fi
}

if test "$identity" = "-"; then
  # A plain `codesign -s -` uses a CDHash-only designated requirement, which
  # changes on every build. Stable explicit requirements let Service
  # Management recognize a locally built PendingNet update as the same pair.
  # Xcode 会从预签名的 Sparkle XCFramework 里裁掉 Headers / Modules；裁完原封印
  # 必然失效，所以 ad-hoc 也要按 Developer ID 分支同样的由内到外顺序重签。
  if test -d "$sparkle"; then
    sparkle_version="$sparkle/Versions/B"
    if test -d "$sparkle_version/XPCServices/Installer.xpc"; then
      /usr/bin/codesign --force --sign - "$sparkle_version/XPCServices/Installer.xpc"
    fi
    if test -d "$sparkle_version/XPCServices/Downloader.xpc"; then
      /usr/bin/codesign --force --sign - --preserve-metadata=entitlements \
        "$sparkle_version/XPCServices/Downloader.xpc"
    fi
    /usr/bin/codesign --force --sign - "$sparkle_version/Autoupdate"
    /usr/bin/codesign --force --sign - "$sparkle_version/Updater.app"
    /usr/bin/codesign --force --sign - "$sparkle"
  fi
  # Xcode Debug builds load the application code from a sibling .debug.dylib.
  # Sign every embedded application dylib before sealing the outer bundle.
  find "$app/Contents/MacOS" -type f -name '*.dylib' -print | while IFS= read -r library; do
    /usr/bin/codesign --force --sign - "$library"
  done
  if test -d "$control"; then
    find "$control/Contents/MacOS" -type f -name '*.dylib' -exec /usr/bin/codesign --force --sign - {} \;
    /usr/bin/codesign --force --sign - "$control"
  fi
  /usr/bin/codesign --force --sign - \
    --identifier com.pendingname.pendingnet \
    --requirements '=designated => identifier "com.pendingname.pendingnet"' \
    "$app"
else
  if test -d "$sparkle"; then
    sparkle_version="$sparkle/Versions/B"
    if test -d "$sparkle_version/XPCServices/Installer.xpc"; then
      /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp \
        "$sparkle_version/XPCServices/Installer.xpc"
    fi
    if test -d "$sparkle_version/XPCServices/Downloader.xpc"; then
      /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp \
        --preserve-metadata=entitlements "$sparkle_version/XPCServices/Downloader.xpc"
    fi
    /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp \
      "$sparkle_version/Autoupdate"
    /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp \
      "$sparkle_version/Updater.app"
    /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp "$sparkle"
  fi
  find "$app/Contents/MacOS" -type f -name '*.dylib' -print | while IFS= read -r library; do
    /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp "$library"
  done
  if test -n "$profile"; then
    prepare_entitlements
    if test -d "$control"; then
      control_entitlements=$(mktemp)
      trap 'rm -f "$control_entitlements"' EXIT
      sed -e "s/[$](TeamIdentifierPrefix)/$team./g" "$root/app/RelayControls/macOS.entitlements" > "$control_entitlements"
      find "$control/Contents/MacOS" -type f -name '*.dylib' -print | while IFS= read -r library; do
        /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp "$library"
      done
      /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp \
        --entitlements "$control_entitlements" "$control"
      rm -f "$control_entitlements"
      trap - EXIT
    fi
    /usr/bin/codesign --force --sign "$identity" --options runtime --timestamp \
      --identifier com.pendingname.pendingnet --entitlements "$expanded" "$app"
    rm -f "$expanded"
  else
    echo "请提供包含 Network Relay 权限的 PENDINGNET_PROVISION_PROFILE" >&2
    exit 2
  fi
fi
/usr/bin/codesign --verify --deep --strict "$app"
# Bundle verification alone does not enforce dyld's library-validation team
# requirement. Reject the mismatch that would otherwise crash at launch.
app_team=$(/usr/bin/codesign -dv --verbose=2 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
find "$app/Contents/MacOS" -type f -name '*.dylib' -print | while IFS= read -r library; do
  library_team=$(/usr/bin/codesign -dv --verbose=2 "$library" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  if test "$app_team" != "$library_team"; then
    echo "embedded dylib signing team differs from application: $library" >&2
    exit 2
  fi
done
