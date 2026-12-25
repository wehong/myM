# myM

<img src="Resources/AppIcon.png" width="128" alt="myM 아이콘">

**myM**은 macOS용 듀얼 페인(dual pane) 파일 관리자입니다. 두 폴더를 나란히 띄워 놓고 키보드로 빠르게 복사·이동·삭제할 수 있습니다.

- 4열 화면: 사이드바 · 왼쪽 페인 · 오른쪽 페인 · 미리보기(인스펙터)
- F5 복사, F6 이동, 진행 막대와 남은 시간, 취소
- Quick Look 미리보기와 파일 속성 (.bat 같은 텍스트 파일은 내용을 직접 보여 줌, 한국어 Windows 인코딩 CP949 지원)
- iCloud Drive 지원 (동기화 상태 표시, 지금 다운로드, 다운로드 제거)
- SMB 서버 연결 (암호를 저장하지 않음)
- 즐겨찾기 추가·이름 변경·순서 바꾸기
- 외부 라이브러리 없이 Apple 기본 프레임워크만 사용

버전 0.3.0 · [MIT 라이선스](LICENSE)

---

## 설치

myM은 완성된 앱 파일이 아니라 **소스 코드**로 배포합니다. 받은 Mac에서 직접 빌드하면 Apple 개발자 계정 없이도, Gatekeeper 경고 없이 실행됩니다.

### 필요 환경

- Apple Silicon(M1 이상) Mac
- macOS 15 Sequoia 이상
- Swift 6 개발 도구 (아래 1단계에서 무료로 설치)

### 1. 개발 도구 설치 (처음 한 번)

터미널(응용 프로그램 > 유틸리티 > 터미널)을 열고 다음을 실행합니다.

```bash
xcode-select --install
```

설치 창이 뜨면 "설치"를 누릅니다. Apple 계정은 필요 없습니다.
이미 Xcode 16 이상이 설치되어 있다면 이 단계는 건너뛰어도 됩니다.

### 2. 받아서 압축 풀기

`myM-0.3.0.zip`을 받아 더블클릭해 압축을 풉니다.

### 3. 설치 스크립트 실행

터미널에서 압축을 푼 폴더로 이동한 뒤 설치 스크립트를 실행합니다.

```bash
cd ~/Downloads/myM-0.3.0      # 압축을 푼 위치에 맞게 바꾸세요
bash install.sh
```

스크립트가 환경을 확인하고, 빌드한 뒤, 앱을 `/Applications`(쓸 수 없으면 `~/Applications`)에 넣고 실행합니다. 처음 빌드는 몇 분 걸릴 수 있습니다.

### 4. 전체 디스크 접근 권한 켜기

myM이 모든 폴더를 읽으려면 권한이 필요합니다.

1. 시스템 설정 > 개인정보 보호 및 보안 > **전체 디스크 접근 권한**
2. 목록에서 myM을 켭니다. 없으면 `+`를 눌러 `/Applications/myM.app`을 추가합니다.
3. myM을 종료했다가 다시 실행합니다.

권한이 꺼져 있으면 myM을 시작할 때마다 경고 창이 뜨고, 창의 "시스템 설정 열기" 버튼으로 바로 설정 화면을 열 수 있습니다. 경고 창에서 "다시 보지 않기"를 고르면 더 이상 뜨지 않습니다 (설정 > 권한에서 다시 켤 수 있음).

권한이 없어도 앱은 동작하지만, 일부 보호된 폴더는 "접근 권한 없음"으로 표시됩니다. 앱 안의 설정(⌘,) > 권한에서 상태를 확인할 수 있습니다.

---

## 사용법

### 주요 단축키

| 동작 | 단축키 |
| --- | --- |
| 활성 페인 바꾸기 | Tab |
| 다른 페인으로 복사 / 이동 | F5 / F6 (또는 ⇧⌘C / ⇧⌘M) |
| 열기 / 상위 폴더 | ⌘↓ / ⌘↑ |
| 뒤로 / 앞으로 | ⌘[ / ⌘] |
| 이름 변경 | Return 또는 F2 |
| 새 폴더 | ⇧⌘N |
| 휴지통으로 / 영구 삭제 | ⌘⌫ / ⌥⌘⌫ |
| 숨김 파일 표시 | ⇧⌘. |
| 폴더로 이동 | ⇧⌘G |
| 서버에 연결 | ⌘K |
| 즐겨찾기 추가 | ⌃⌘T |
| 두 페인 경로 맞바꾸기 / 같은 경로로 | ⌘U / ⌘= |
| 사이드바 / 인스펙터 표시 | ⌥⌘S / ⌥⌘I |
| 설정 | ⌘, |

### iCloud Drive

사이드바의 **iCloud Drive**를 누르면 iCloud Drive 폴더로 이동합니다. 그 안에서 복사·이동·삭제하면 macOS가 알아서 iCloud와 동기화합니다.

- 이름 오른쪽 구름 표시: iCloud에만 있음 / 다운로드 중 / 업로드 중. 동기화가 끝나면 사라집니다.
- 오른쪽 클릭 > **지금 다운로드**, **다운로드 제거**(iCloud에는 남김)

### SMB 서버 연결

이동 > **서버에 연결…**(⌘K)

1. 주소를 `smb://서버주소/공유폴더` 형식으로 입력합니다. (`서버/공유폴더`, `\\서버\공유폴더`도 됨)
2. 등록된 사용자(이름·암호) 또는 게스트를 고르고 "연결"
3. 연결되면 활성 페인이 공유 폴더로 이동하고, 사이드바 '위치'에도 나타납니다.
4. 연결을 끊으려면 사이드바에서 서버를 오른쪽 클릭 > 추출

연결했던 서버는 주소와 사용자 이름만 기억합니다. **암호는 저장하지 않으며 키체인도 쓰지 않습니다.**
처음 연결할 때 macOS가 "로컬 네트워크 접근"을 물으면 허용해 주세요.

### 즐겨찾기

- 파일 > 즐겨찾기 추가(⌃⌘T): 활성 페인의 폴더를 사이드바에 추가
- 직접 추가한 항목: 오른쪽 클릭 > 이름 변경 / 즐겨찾기에서 제거
- 모든 즐겨찾기 항목은 끌어서 순서를 바꿀 수 있습니다.

### 설정 (⌘,)

화면 모드(시스템 설정 따름 / 라이트 / 다크), 시작 위치(지정한 폴더 / 마지막으로 작업한 폴더), 숨김 파일 표시, 폴더 우선 정렬, "터미널에서 열기"에 쓸 앱(터미널 / iTerm), 윈도우와 열 폭 초기화

---

## 업데이트

새 버전을 받아 압축을 풀고 같은 방법으로 `bash install.sh`를 실행하면 기존 앱을 바꿔 줍니다. 설정과 즐겨찾기는 그대로 남습니다.
다시 빌드하면 macOS가 다른 앱으로 볼 수 있어 **전체 디스크 접근 권한을 다시 켜야 할 수 있습니다.**

## 제거

```bash
rm -rf /Applications/myM.app          # ~/Applications에 설치했다면 그 경로
defaults delete io.github.wehong.myM  # 설정·즐겨찾기·최근 서버 목록까지 지우려면
```

시스템 설정의 전체 디스크 접근 권한 목록에서도 myM을 `−`로 지울 수 있습니다.

## 알려진 제한

- 작업 일시정지, 실행 취소(⌘Z), 폴더 병합(이름 충돌 시 대치만 가능)은 아직 없습니다.
- 목록 보기만 있습니다 (아이콘 보기, 탭, 검색은 다음 버전).
- SMB 외 원격 연결(SFTP, FTP 등)은 지원하지 않습니다.
- UI는 한국어만 있습니다.

---

## 개발자용

### 직접 빌드

```bash
bash build_app.sh            # release 빌드 → build/myM.app
bash build_app.sh debug      # debug 빌드
open Package.swift           # Xcode에서 열기 (실행 대상: myM / My Mac)
```

Xcode에서 `Package.swift`를 바로 실행하면 앱 번들이 아니어서 폴더 이름이 영어로 보이거나 아이콘이 없을 수 있습니다. 실제 동작은 `build_app.sh`로 만든 앱에서 확인하세요.

### 다시 빌드할 때 권한이 풀리는 문제 줄이기

기본은 임시 서명(ad-hoc)이라 빌드할 때마다 서명이 바뀝니다. 무료 Apple ID로 Xcode에 로그인해 생긴 개발용 인증서로 서명하면 전체 디스크 접근 권한이 유지되는 경우가 많습니다.

```bash
security find-identity -v -p codesigning                # 인증서 이름 확인
SIGN_IDENTITY="Apple Development: 이름 (팀ID)" bash install.sh
```

### 파일 구성

```
install.sh                       환경 확인 → 빌드 → 설치
build_app.sh                     .app 번들 생성·서명
Package.swift                    Swift Package (macOS 15, Swift 5 언어 모드)
Resources/Info.plist             번들 정보 (io.github.wehong.myM, 0.3.0)
Resources/AppIcon.icns           앱 아이콘
Sources/myM/
  main.swift                     진입점
  AppDelegate.swift              앱 수명 주기, 설정 창, 권한 안내
  MainWindowController.swift     메인 윈도우, 4열 분할 뷰, 툴바, 레이아웃 초기화
  MainMenu.swift                 메뉴와 단축키
  SidebarViewController.swift    사이드바 (위치, 즐겨찾기, 순서 바꾸기)
  FilePaneViewController.swift   디렉토리 페인 (목록, 탐색, 파일 명령, 드래그 앤 드롭)
  InspectorViewController.swift  미리보기·속성
  FileOperations.swift           복사·이동·삭제, 연결 앱
  Transfer.swift                 copyfile 기반 복사 엔진, 작업 창(진행률)
  ServerConnection.swift         SMB 서버 연결(NetFS), 최근 서버 목록
  FileItem.swift                 목록 항목 모델과 폴더 읽기
  SettingsWindowController.swift 설정 창
  Support.swift                  설정값, 권한, 즐겨찾기, iCloud 상태, 폴더 감시, 공용 셀
```

## 라이선스

[MIT License](LICENSE) © 2026 wehong

macOS, Mac, iCloud, Finder는 Apple Inc.의 상표입니다. myM은 Apple과 관련이 없는 독립 프로젝트입니다.
