# NDI Window Sender for macOS

macOS 上でウィンドウやディスプレイを選び、そのネイティブ解像度のまま **NDI ソースとして送出**する
メニューバー常駐ツール。ScreenCaptureKit でキャプチャし、NDI SDK 6 (C API) で送出する。
**複数の対象を同時に別々の NDI ソースとして送出**できる。

> Powered by **NDI®** — <https://ndi.video>
> NDI® is a registered trademark of Vizrt NDI AB.

## 機能

- **ウィンドウ / ディスプレイ**のキャプチャ → BGRX で NDI 送出
  (色変換なし、stride は実 `bytesPerRow` を使用)。
- **マルチセッション**: 複数の対象を同時に独立した NDI ソースとして送出。
  各系統ごとにソース名 (連番・編集可能) を持つ。
- **リサイズ追従**: 大きめサーフェスを確保し、毎フレームの contentRect を crop して送出。
  ウィンドウのリサイズに追従し、黒帯や水増しが出ない。
- **カーソル表示トグル**: 系統ごとにマウスカーソルの合成を ON/OFF (既定 ON、稼働中も即反映)。
- メニューバーから 各系統の追加・対象変更・削除、ソース名/解像度/実FPS の表示。
- 対象選択は macOS 標準の `SCContentSharingPicker` を利用 (自前のウィンドウ一覧は持たない)。

受信は [NDI Video Monitor](https://ndi.video) 等の既存ビューアを利用する
(本アプリは送出専用。受信ビューアは実装しない方針)。

## 必要環境

- macOS 14 以降 (システムピッカー利用のため)
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- NDI SDK for Apple — `/Library/NDI SDK for Apple` に手動インストール済みであること
  - ライセンス同意ゲートがあるため <https://ndi.video> から各自取得する。

## ビルド

```sh
./build.sh
open "build/Build/Products/Release/NDIWindowSender.app"
```

`build.sh` は以下を行う:

1. `xcodegen generate` で `.xcodeproj` を生成
2. `xcodebuild` でビルド (既定は Release。`CONFIG=Debug ./build.sh` で切替可)
3. `libndi.dylib` を `.app/Contents/Frameworks/` に同梱 (システムパスには置かない)
4. `install_name_tool` で参照を `@rpath/libndi.dylib` に書き換え
5. ad-hoc 署名 (TCC 画面収録権限を安定させるため。Hardened Runtime は無効)

## 使い方

1. アプリ起動後、メニューバーのアイコンから操作する (Dock には出ない / `LSUIElement`)。
   - アイコンが見当たらない場合はメニューバーの空きが足りない可能性がある
     (他のアイコンを整理するか Ice/Bartender 等で対処)。
2. 「**セッションを追加…**」でシステムピッカーを開き、ウィンドウ/ディスプレイのタブから対象を選ぶ。
   - 選ぶと `NDI Window Sender 1` のような名前で送出が始まる。続けて追加すれば複数同時送出。
3. 初回キャプチャ時に **画面収録の許可**を求められる。システム設定で許可して再起動する。
4. 各系統の行で「対象を変更…」「削除」、ソース名編集、「カーソルを表示」の切替ができる。
5. NDI Video Monitor 等で各ソースを選ぶと映像が表示される。

## ライセンス / 商標

本アプリは NDI® technology を利用している。NDI® は Vizrt NDI AB の登録商標。
詳細・SDK 取得は <https://ndi.video> を参照。`libndi.dylib` のライセンスは
`/Library/NDI SDK for Apple/lib/macOS/libndi_licenses.txt` を参照。
