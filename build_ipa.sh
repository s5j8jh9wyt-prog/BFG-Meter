#!/usr/bin/env bash
# Builds an unsigned IPA for the BFG meter tool.
#
# No .xcodeproj is used on purpose: generating and maintaining one for a
# two-target app is more fragile than driving swiftc directly, and this way the
# build works on any macOS runner with the iOS SDK and nothing else.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

APP_NAME="BFGMeter"
DISPLAY_NAME="BFG电量"
BUNDLE_ID="com.bfg.meter"
MIN_IOS="16.0"
BUILD="build"
APP="$BUILD/Payload/$APP_NAME.app"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

echo "==> Xcode"
xcodebuild -version

echo "==> 单元测试（加密算法一致性）"
# The conformance tests must pass before anything is packaged: a wrong cipher
# would brick the module rather than merely fail.
if [ "${SKIP_TESTS:-0}" != "1" ]; then
  swift test --filter Encryption2Tests 2>&1 | tail -30
fi

echo "==> 编译 App"
rm -rf "$BUILD"
mkdir -p "$APP"

xcrun --sdk iphoneos swiftc \
  -sdk "$SDK" \
  -target "arm64-apple-ios${MIN_IOS}" \
  -module-name "$APP_NAME" \
  -swift-version 5 \
  -parse-as-library \
  -O \
  -whole-module-optimization \
  -emit-executable \
  Sources/BFGCore/*.swift \
  Sources/BFGApp/*.swift \
  -o "$APP/$APP_NAME"

echo "==> 组装 bundle"
cat > "$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSRequiresIPhoneOS</key>
    <true/>
    <key>MinimumOSVersion</key>
    <string>${MIN_IOS}</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>需要蓝牙连接车辆，读取与设置 BFG 计量模块的容量档位。</string>
    <key>NSBluetoothPeripheralUsageDescription</key>
    <string>需要蓝牙连接车辆以读取计量模块数据。</string>
    <key>UIApplicationSupportsIndirectInputEvents</key>
    <true/>
    <key>UILaunchScreen</key>
    <dict/>
    <key>UIRequiredDeviceCapabilities</key>
    <array>
        <string>arm64</string>
        <string>bluetooth-le</string>
    </array>
    <key>UISupportedInterfaceOrientations</key>
    <array>
        <string>UIInterfaceOrientationPortrait</string>
    </array>
    <key>UIDeviceFamily</key>
    <array>
        <integer>1</integer>
    </array>
</dict>
</plist>
PLIST

chmod +x "$APP/$APP_NAME"

echo "==> 结构检查"
ls -la "$APP"
/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist"

echo "==> 打 IPA"
( cd "$BUILD" && zip -qry "${APP_NAME}-unsigned.ipa" Payload )
ls -la "$BUILD/${APP_NAME}-unsigned.ipa"

echo "==> 完成: $BUILD/${APP_NAME}-unsigned.ipa"
