# ThumbPack

파일·폴더를 압축해서 썸네일이 있는 mp4로 만들고(ZIP → MP4), 다시 풀어주는(UNZIP) macOS 앱.

- 분할 크기 선택: 분할 안 함 / 1·2·4·5·8·9·10·20 GB. 설정 크기 이상이면 각자 풀리는 mp4 여러 개(`이름_1of3.mp4` …)로 만듭니다.
- 업데이트: 앱 맨 아래에서 수동/자동 선택. 수동은 "업데이트 확인" 버튼, 자동은 앱을 켤 때 확인하고 받아 둡니다.
- 필요: ffmpeg (`brew install ffmpeg`)

## 설치
Releases에서 `ThumbPack-vX.Y.Z.zip`을 받아 `ThumbPack.app`을 응용 프로그램 폴더로 옮기세요.
처음 열 때 막히면: 터미널에서 `xattr -cr /Applications/ThumbPack.app`

## 직접 빌드
`./build.sh`

## 새 버전 배포
`VERSION` 수정 후 `git tag vX.Y.Z && git push --tags` → GitHub Actions가 빌드해서 Release를 만듭니다.
