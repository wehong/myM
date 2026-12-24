#!/bin/bash
# myM 설치 스크립트
#   bash install.sh
#
# 하는 일: 환경 확인 → 빌드 → 응용 프로그램 폴더에 복사 → 실행
# 관리자 암호를 묻지 않습니다. /Applications에 쓸 수 없으면 ~/Applications에 설치합니다.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="myM"
BUNDLE_ID="io.github.wehong.myM"

say()  { printf "\n▶ %s\n" "$1"; }
fail() { printf "\n✖ %s\n" "$1" >&2; exit 1; }

# 1. 환경 확인 -----------------------------------------------------------
say "환경 확인"

[ "$(uname -m)" = "arm64" ] || fail "Apple Silicon(M1 이상) Mac에서만 설치할 수 있습니다."

macos_major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$macos_major" -ge 15 ] || fail "macOS 15 이상이 필요합니다. (지금: $(sw_vers -productVersion))"

if ! xcrun --find swift >/dev/null 2>&1; then
    fail "Swift 개발 도구가 없습니다. 터미널에서 다음을 실행해 설치한 뒤 다시 시도하세요:
    xcode-select --install"
fi

swift_major="$(swift --version 2>&1 | grep -Eo 'Swift version [0-9]+' | grep -Eo '[0-9]+$' || echo 0)"
[ "$swift_major" -ge 6 ] || fail "Swift 6 이상이 필요합니다 (Xcode 16 / Command Line Tools 16 이상).
    소프트웨어 업데이트에서 Command Line Tools를 최신으로 올리거나 Xcode를 업데이트하세요."

if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    fail "$APP_NAME 이(가) 실행 중입니다. 종료한 뒤 다시 실행하세요."
fi

echo "  macOS $(sw_vers -productVersion), Swift $swift_major — 확인 완료"

# 2. 빌드 ---------------------------------------------------------------
say "빌드 (처음에는 몇 분 걸릴 수 있습니다)"
bash ./build_app.sh release

# 3. 설치 ---------------------------------------------------------------
DEST_DIR="/Applications"
if [ ! -w "$DEST_DIR" ]; then
    DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
fi
DEST="$DEST_DIR/$APP_NAME.app"

say "설치: $DEST"
rm -rf "$DEST"
ditto "build/$APP_NAME.app" "$DEST"

# 4. 안내 ---------------------------------------------------------------
cat <<MSG

✔ 설치가 끝났습니다.

[전체 디스크 접근 권한] (처음 설치했거나 다시 빌드했을 때)
  시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에서
  $APP_NAME 을(를) 켜 주세요. 목록에 없으면 '+'를 눌러 $DEST 를 추가합니다.
  켠 뒤에는 $APP_NAME 을(를) 다시 실행해야 적용됩니다.

MSG

read -r -p "지금 전체 디스크 접근 권한 설정을 열까요? [y/N] " answer || answer=""
if [[ "$answer" =~ ^[Yy]$ ]]; then
    open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
fi

open "$DEST"
