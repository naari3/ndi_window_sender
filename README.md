# NDI Window Sender for macOS

macOS 上で指定したウィンドウを1枚選び、そのネイティブ解像度のまま **NDI ソースとして送出**する
メニューバー常駐ツール。ScreenCaptureKit でキャプチャし、NDI SDK 6 (C API) で送出する。

> Powered by **NDI®** — <https://ndi.video>
> NDI® is a registered trademark of Vizrt NDI AB.

## 現状

- **Phase 1 (送出)** 実装済み。
  - 単一ウィンドウキャプチャ → BGRX で NDI 送出 (色変換・リサイズなし、stride は実 `bytesPerRow`)。
  - `SCContentSharingPicker` によるウィンドウ選択 / 先頭ウィンドウ決め打ち開始。
  - メニューバーから 開始/停止、ソース名・解像度・実FPS 表示。
- Phase 2 (受信ビューア) は未着手。

## 必要環境

- macOS 14 以降 (システムピッカー利用のため)
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- NDI SDK for Apple — `/Library/NDI SDK for Apple` に手動インストール済みであること
  - ライセンス同意ゲートがあるため <https://ndi.video> から各自取得する。

## ビルド

```sh
./build.sh
open "build/Build/Products/Debug/NDIWindowSender.app"
```

`build.sh` は以下を行う:

1. `xcodegen generate` で `.xcodeproj` を生成
2. `xcodebuild` でビルド
3. `libndi.dylib` を `.app/Contents/Frameworks/` に同梱 (システムパスには置かない)
4. `install_name_tool` で参照を `@rpath/libndi.dylib` に書き換え
5. ad-hoc 署名 (TCC 画面収録権限を安定させるため)

## 使い方

1. アプリ起動後、メニューバーのアイコンから操作する (Dock には出ない / `LSUIElement`)。
2. 「ウィンドウを選択 (ピッカー)…」でシステムピッカーから対象ウィンドウを選ぶ。
   - または「送出を開始 (先頭ウィンドウ)」で最前面ウィンドウを決め打ちで送出。
3. 初回キャプチャ時に **画面収録の許可**を求められる。システム設定で許可して再起動する。
4. NDI Video Monitor 等でソース `... (NDI Window Sender)` を選ぶと映像が表示される。

## ライセンス / 商標

本アプリは NDI® technology を利用している。NDI® は Vizrt NDI AB の登録商標。
詳細・SDK 取得は <https://ndi.video> を参照。`libndi.dylib` のライセンスは
`/Library/NDI SDK for Apple/lib/macOS/libndi_licenses.txt` を参照。
