# NDI Window Sender/Receiver for macOS — 要件仕様

## 概要 / ゴール
macOS 上で、**指定したアプリのウィンドウを1枚選び、そのネイティブ解像度のまま NDI ソースとして送出**する軽量ツールを作る。あわせて、ネットワーク上の NDI ソースを選んで表示する**受信ビューア**も用意する。常駐ユーティリティとして使うため、GUI はメニューバー常駐を基本とする。

## 技術スタック（確定事項・勝手に変えない）
- 言語: **Swift**
- キャプチャ: **ScreenCaptureKit**（`SCStream` / `SCContentFilter(desktopIndependentWindow:)`）
- ウィンドウ選択UI: **`SCContentSharingPicker`（macOS 14+ のシステム標準ピッカー）を第一候補**にする。自前のウィンドウ一覧は作らない方向で検討する
- 送受信: **NDI SDK 6（C API）** を bridging header 経由で Swift から呼ぶ
- GUI: **SwiftUI + `MenuBarExtra`**（メニューバー常駐）。Dock アイコン不要なら `LSUIElement = YES`
- プレビュー表示: 必要箇所のみ `NSViewRepresentable` 経由の **`MTKView`**。Metal のピクセル形式は **`.bgra8Unorm`**（NDI/SCK の BGRA を無変換で扱う）

## スコープ（フェーズ分け。Phase 1 が動くまで Phase 2 に進まない）
**Phase 1 — 送出（最優先）**
1. まず「決め打ちの1ウィンドウを BGRA で送る」最小構成を通し、**NDI Studio Monitor で映ることを確認**する
2. `SCContentSharingPicker` でウィンドウ選択を可能にする
3. メニューバーから 開始 / 停止、現在のソース名・解像度・FPS をステータス表示

**Phase 2 — 受信**
4. `NDIlib_find_*` でソース一覧 → 選択 → `MTKView` に表示する受信ウィンドウ

## 機能要件
### 送出
- 選択ウィンドウを `SCStreamConfiguration` でキャプチャし、各 `CMSampleBuffer`（`CVPixelBuffer`, BGRA）を NDI 動画フレームとして送出する
- **解像度は配信側で固定値を仮定せず、毎フレーム届いた `CVPixelBuffer` の実 width/height/bytesPerRow を読んでそのまま NDI に渡す**（ウィンドウのリサイズに追従）
- 使用する主な NDI API: `NDIlib_initialize` / `NDIlib_send_create` / `NDIlib_video_frame_v2_t`（FourCC=`NDIlib_FourCC_type_BGRA`, `line_stride_in_bytes`=bytesPerRow）/ `NDIlib_send_send_video_async_v2` / `NDIlib_send_destroy`

### 受信
- `NDIlib_find_create_v2` → ソース列挙 → `NDIlib_recv_create_v3` → `NDIlib_recv_capture_v2` ループ → `MTKView` 描画 → `NDIlib_recv_free_video_v2`

### GUI
- メニューバーから: ウィンドウ選択（システムピッカー起動）/ 送出トグル / ステータス / 受信ビューアを開く
- できるだけ少ない画面数で。送出側のライブプレビューは必須ではない（Studio Monitor / 受信側で確認できるため、最初は省略してよい）

## 技術的制約・必ず守ること（重要）
- **色変換・リサイズを挟まない**: SCK の BGRA を NDI の BGRA にそのまま渡す。stride は `width*4` とは限らずパディングが入るので、必ず `bytesPerRow` を `line_stride_in_bytes` に使う
- **async 送出のバッファ寿命**: `NDIlib_send_send_video_async_v2` は即時に返り、NDI は**次の send 呼び出しまでそのバッファを読み続ける**。前フレームの `CVPixelBuffer` を次フレーム投入まで retain＆`CVPixelBufferLockBaseAddress` したまま保持する二重バッファを実装する
- **アルファ**: 透過が不要なら FourCC を `NDIlib_FourCC_type_BGRX` にする
- **TCC（画面収録権限）**: 初回キャプチャ時にシステムが許可を要求する。Info.plist の usage-string は不要（画面収録は該当キーなし）。ただし **System Settings の一覧に出るよう、ちゃんとした .app バンドルにすること**
- **再ビルド時の権限リセット**: TCC は署名/パスに紐づくため、署名が変わると許可が外れ再プロンプトになる。ローカルは ad-hoc 署名で固定する想定
- **NDI dylib の扱い**: `libndi.dylib` は**システムパスに入れず、アプリバンドルに同梱**する（NDI ライセンス要件）
- **ライセンス表記**: アプリ内の NDI 利用箇所付近・README に **ndi.video へのリンク**を必ず置く（NDI SDK 規約）

## 環境前提
- ターゲット: macOS 14 以降（システムピッカー利用のため）
- NDI SDK は**自分で手動ダウンロード済み**（ライセンス同意ゲートがあるため、Claude Code はネットから取得しない）。SDK のヘッダ/dylib のパスは別途指定する
- プロジェクト形式: GUI・バンドル・エンタイトルメントの取り回しから **Xcode プロジェクト**を基本とする（SwiftPM でも可だが理由を明示すること）

## 受け入れ基準
- [ ] Phase 1: 選んだウィンドウが Studio Monitor にネイティブ解像度で表示される
- [ ] ウィンドウをリサイズしても受信側が追従する
- [ ] メニューバーから開始/停止でき、ステータスに解像度と実 FPS が出る
- [ ] Phase 2: 受信ビューアでネットワーク上の NDI ソースを選んで表示できる
- [ ] dylib 同梱・ndi.video リンクが入っている

## 進め方の指示（Claude Code への依頼文）
> このリポジトリの SPEC.md を読んで、まず **実装プランと不明点の質問**を出してください。いきなりコードを書き始めないでください。
> NDI SDK は私が手元に用意します。ヘッダと dylib のパスを聞いてください。
> Phase 1 が Studio Monitor で確認できるところまでを最初のマイルストーンとし、それが通るまで Phase 2 に進まないでください。
> 上記「必ず守ること」は実装上の制約として厳守してください（特に stride と async バッファ寿命）。
