#!/bin/bash
# myM.app 번들을 만든다.
#   ./build_app.sh            → release 빌드
#   ./build_app.sh debug      → debug 빌드
# 서명: SIGN_IDENTITY 환경 변수로 인증서를 지정한다. 지정하지 않으면 임시(ad-hoc) 서명.
#   예) SIGN_IDENTITY="Apple Development: 홍길동 (ABCDE12345)" ./build_app.sh
#   사용 가능한 인증서 확인: security find-identity -v -p codesigning
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="myM"
CONFIG="${1:-release}"

echo "▶ swift build ($CONFIG, arm64)"
swift build -c "$CONFIG" --arch arm64
BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)"

APP="build/${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"   # OP-11: 라이선스 고지
# 화면 문구: 시스템 언어가 한국어면 한국어(ko.lproj), 아니면 영어(en.lproj).
# ko.lproj가 있어야 "Downloads" 같은 폴더도 "다운로드"로 표시된다.
for lang in ko en; do
    cp -R "Resources/$lang.lproj" "$APP/Contents/Resources/"
done

# 인터넷에서 받은 zip에서 복사된 파일에는 격리(quarantine) 속성이 붙어 있을 수 있다.
# 그대로 두면 서명이 실패하거나 Gatekeeper가 앱을 막으므로 지운다.
xattr -cr "$APP"

SIGN_ID="${SIGN_IDENTITY:--}"
echo "▶ codesign (${SIGN_ID})"
codesign --force --options runtime --timestamp=none --sign "$SIGN_ID" "$APP"

touch "$APP"   # Finder·Dock 아이콘 캐시 갱신용
echo "✔ 완료: $APP"
echo "  실행: open \"$APP\""
