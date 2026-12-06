# SuperCast U6T — OBS Studio source plugin (macOS)

**버전 0.1.0-alpha** — 초기 알파 릴리스입니다. 동작은 실제 장치로 확인했지만 테스트 범위가 좁으니 문제는 Issues로 알려주세요.

Skydigital **SuperCast U6T** (USB 3 HDMI 캡처보드, `04B4:00F6`)를 OBS Studio에 **네이티브 소스**로
직접 넣는 플러그인입니다. 화면 캡처·가상 카메라·NDI를 거치지 않고, USB에서 프레임이 완성되는 즉시
YUY2 그대로 `obs_source_output_video`로 넘기므로 추가 지연이 없습니다.

*Native OBS Studio source for the Skydigital SuperCast U6T on Apple Silicon Macs: 1080p60 YUY2 +
48 kHz HDMI/line audio straight from libusb into libobs, unbuffered, no kernel driver.*

> 비공식 프로젝트입니다. Skydigital과 관계가 없으며, 제조사 드라이버·펌웨어는 포함하지 않습니다.

독립 실행 뷰어는 별도 프로젝트 **supercast-u6t-viewer** 에 있습니다.
**USB 장치는 한 번에 한 앱만 열 수 있습니다** — 이 소스가 켜져 있으면 뷰어는 연결되지 않습니다(반대도 동일).
OBS 안에서 크게 보려면 소스 우클릭 → *창 프로젝터(소스)* 를 쓰세요.

## 설치 (바이너리)

요구 사항: Apple Silicon Mac, macOS 14+, **OBS Studio 33.x** (Apple Silicon 빌드).

```bash
unzip dist/supercast-u6t-0.1.0-alpha-macos-arm64.zip -d ~/Library/Application\ Support/obs-studio/plugins/
xattr -dr com.apple.quarantine ~/Library/Application\ Support/obs-studio/plugins/supercast-u6t.plugin
```
OBS 재시작 → 소스 목록 **+** → **SuperCast U6T**.
libusb는 플러그인 번들 안에 포함되어 있어 Homebrew가 필요 없습니다.

## 소스 속성

| 항목 | 설명 |
|---|---|
| Audio Input | HDMI / LINE(아날로그) |
| Resolution | Auto Detect, 1080p, 720p, 480p, 576p, 640×480 |
| Color Space | Auto(HD=709, SD=601) / 709 / 601 |
| Color Range | Limited(16–235) / Full |
| Use Buffering | 기본 꺼짐 = unbuffered(최저 지연). 켜면 더 부드럽지만 지연 증가 |

- 오디오: S16 스테레오 48 kHz. 샘플 카운터 기반 타임스탬프(OBS 클럭 기준, 40 ms 이상 어긋나면 재정렬)
- 신호 끊김 / 해상도 변경 / 다른 앱이 장치 점유 시 2초 간격 자동 재시도
- 소스 삭제·OBS 종료 시 스트림 정지 → URB 취소 → USB 해제
- 로그: OBS 로그의 `[supercast-u6t]` 줄, 상세 로그 `/tmp/supercast-obs-debug.log`

## 소스에서 빌드

```bash
brew install libusb simde      # simde: libobs 헤더가 요구
./build.sh                     # → build/supercast-u6t.plugin, dist/supercast-u6t-<ver>-macos-arm64.zip
./build.sh install             # 빌드 + ~/Library/Application Support/obs-studio/plugins/ 로 복사
```
`/Applications/OBS.app` (33.x)의 `libobs.framework`에 링크합니다. Command Line Tools만 있으면 됩니다(Xcode 불필요).

## 구조

```
src/plugin-main.c      OBS 모듈/소스 정의 (C, libobs API)
src/SuperCastOBS.swift 캡처 스레드 관리·재시도·오디오 타임스탬프 (Swift, @_cdecl 브리지)
src/sc_bridge.h        C ↔ Swift 인터페이스
core/                  U6T 캡처 엔진 (libusb, FPGA/SiI9135 bring-up, YUY2 프레임 조립)
                       — supercast-u6t-viewer 의 Sources 와 동일한 코드
third_party/libobs/    OBS Studio 33.0.3 libobs 헤더 (GPL-2.0)
```

## 알려진 문제

### Metal 렌더러에서 소스 프로젝터 색이 바래 보임

OBS 설정 → 고급 → 렌더러가 **Metal**(macOS에서 아직 실험적)이면, 이 소스의 **소스 프로젝터** 창이
메인 프리뷰보다 물 빠진 색(검은색이 회색으로 뜨고 대비가 낮음)으로 보입니다. 소스를 프로젝터 창에
직접 그리는 경로에서 sRGB 감마 보정이 두 번 적용되는 OBS Metal 렌더러 쪽 문제이며, 플러그인이 넘기는
프레임 자체(메인 프리뷰·녹화·방송)는 정상입니다.

*With OBS's experimental Metal renderer, a **source projector** of this source looks washed out
(sRGB gamma applied twice on the direct-to-projector path). Preview, recordings and streams are fine.*

해결 방법 (둘 중 하나):
- OBS 설정 → 고급 → 렌더러 → **OpenGL** 로 바꾸고 OBS 재시작 (OBS 33.0.3에서 확인)
- Metal을 유지하려면 이 소스만 넣은 장면을 만들고 **장면 프로젝터**를 사용

## 라이선스

OBS 플러그인은 libobs(GPL-2.0)에 링크되므로 이 프로젝트는 **GPL-2.0** 으로 배포합니다 (`LICENSE`).

- libobs 헤더 — OBS Studio, GPL-2.0 (`third_party/libobs/COPYING`)
- [libusb](https://libusb.info) 1.0.30 — LGPL-2.1-or-later. 바이너리 릴리스의 플러그인 번들에 **수정하지 않은 동적 라이브러리**로
  포함되며, 사용자가 교체할 수 있습니다. 해당 소스 `libusb-1.0.30.tar.bz2`는 각 GitHub 릴리스에 함께 첨부되어 있습니다.
  자세한 내용: [`third_party/libusb/`](third_party/libusb/README.md)
