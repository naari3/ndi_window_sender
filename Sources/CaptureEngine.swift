//
//  CaptureEngine.swift
//  ScreenCaptureKit で選択ウィンドウをキャプチャし、各フレームを NDISender に渡す。
//
//  - ウィンドウ選択は SCContentSharingPicker (macOS 14+) のみ。自前のウィンドウ一覧は作らない。
//  - サーフェス (CVPixelBuffer) はディスプレイ全体サイズで大きめに1回だけ確保し、
//    毎フレーム届く contentRect の部分矩形だけを crop して NDI に送る。
//    これによりウィンドウのリサイズに追従しつつ、updateConfiguration の再構成を一切行わない。
//

import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import AppKit

@MainActor
final class CaptureEngine: NSObject {
    private let appState: AppState

    private var stream: SCStream?
    // sender は outputQueue (フレーム出力) と MainActor の両方から触るが、
    // 生成/破棄は MainActor、send は outputQueue という規律で扱う。
    private nonisolated(unsafe) var sender: NDISender?
    private var currentFilter: SCContentFilter?

    // フレーム出力は専用シリアルキューで受ける (NDISender もこのキュー上で触る)。
    private let outputQueue = DispatchQueue(label: "dev.naari3.NDIWindowSender.capture")

    // 実 FPS 計測用 (outputQueue 上でのみアクセスするため nonisolated(unsafe))。
    private nonisolated(unsafe) var frameCount = 0
    private nonisolated(unsafe) var fpsWindowStart = CFAbsoluteTimeGetCurrent()

    // ピッカー連携
    private let pickerObserver: PickerObserver

    init(appState: AppState) {
        self.appState = appState
        self.pickerObserver = PickerObserver()
        super.init()
        pickerObserver.onPick = { [weak self] filter in
            Task { @MainActor in
                await self?.applyFilter(filter)
            }
        }
        SCContentSharingPicker.shared.add(pickerObserver)
        // isActive は押下時のみ true にする (常駐の録画系アイコンを出さないため init では立てない)。
    }

    // MARK: - ピッカー

    /// システム標準のピッカーを表示する。
    /// ウィンドウ/ディスプレイのモードを許可し、タブで切り替えて選べるようにする。
    /// (アプリ共有は filter が複数ウィンドウを含み、contentRect がフレームごとに飛んで
    ///  crop 矩形が安定しないため対象外)
    /// 稼働中のストリームがある場合は present(for:) でそのストリーム向けに開く。
    func presentPicker() {
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow, .singleDisplay]
        let picker = SCContentSharingPicker.shared
        picker.defaultConfiguration = config
        picker.isActive = true
        if let stream {
            picker.present(for: stream)
        } else {
            picker.present()
        }
    }

    // MARK: - 開始/停止

    /// フィルタを適用してキャプチャを開始 (or 既存ストリームを差し替え)。
    private func applyFilter(_ filter: SCContentFilter) async {
        currentFilter = filter
        appState.targetLabel = label(for: filter.style)
        if stream != nil {
            await updateRunningStream(with: filter)
        } else {
            await startStream(with: filter)
        }
    }

    /// SCShareableContentStyle から送出対象の種別ラベルを返す (個別名はピッカー由来では取得不可)。
    private func label(for style: SCShareableContentStyle) -> String {
        switch style {
        case .window:       return "ウィンドウ"
        case .display:      return "ディスプレイ"
        case .application:  return "アプリ"
        case .none:         return "(未選択)"
        @unknown default:   return "送出対象"
        }
    }

    /// サーフェスサイズを決める。crop 方式なのでウィンドウより大きめ (= 全ディスプレイを囲む矩形) に確保する。
    /// 1回確保すれば、画面内でウィンドウをどうリサイズしてもクリップされない。
    /// (SCContentFilter.includedDisplays は macOS 15.2+ のため、ここでは NSScreen から見積もる)
    private func surfaceSize(for filter: SCContentFilter) -> CGSize {
        // 全スクリーンを囲む最大の px サイズを採る (どのディスプレイのウィンドウでも収まるように)。
        var maxW: CGFloat = 0
        var maxH: CGFloat = 0
        for screen in NSScreen.screens {
            let s = screen.backingScaleFactor
            maxW = max(maxW, screen.frame.width * s)
            maxH = max(maxH, screen.frame.height * s)
        }
        if maxW >= 2, maxH >= 2 {
            return CGSize(width: maxW, height: maxH)
        }
        // 最終フォールバック: contentRect の2倍 or 1920×1080。
        let scale = CGFloat(filter.pointPixelScale)
        return CGSize(width: max(filter.contentRect.width * scale * 2, 1920),
                      height: max(filter.contentRect.height * scale * 2, 1080))
    }

    private func makeConfiguration(size: CGSize) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.width = Int(size.width)
        config.height = Int(size.height)
        // 60fps
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.showsCursor = false
        // crop するので fit は不要。等倍でサーフェスに描かせる。
        config.scalesToFit = false
        return config
    }

    private func startStream(with filter: SCContentFilter) async {
        // 念のため、既存センダーが残っていれば先に破棄してから作り直す (同名衝突防止)。
        if sender != nil {
            outputQueue.sync {
                self.sender?.close()
                self.sender = nil
            }
        }
        guard let sender = NDISender(sourceName: appState.sourceName) else {
            appState.lastError = "NDI Sender 初期化失敗"
            return
        }
        self.sender = sender

        let config = makeConfiguration(size: surfaceSize(for: filter))
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
            try await stream.startCapture()
            self.stream = stream
            appState.isSending = true
            appState.lastError = nil
            resetFPS()
        } catch {
            appState.lastError = "キャプチャ開始失敗: \(error.localizedDescription)"
            outputQueue.sync {
                self.sender?.close()
                self.sender = nil
            }
        }
    }

    private func updateRunningStream(with filter: SCContentFilter) async {
        guard let stream else { return }
        let config = makeConfiguration(size: surfaceSize(for: filter))
        do {
            try await stream.updateContentFilter(filter)
            try await stream.updateConfiguration(config)
            appState.lastError = nil
        } catch {
            appState.lastError = "ストリーム更新失敗: \(error.localizedDescription)"
        }
    }

    func stop() async {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        // sender は出力キューが落ち着いてから解放 (in-flight バッファの安全のため)。
        outputQueue.sync {
            // 明示的に NDI センダーを破棄 (deinit の遅延で同名ソースが残り再開失敗するのを防ぐ)。
            self.sender?.close()
            self.sender = nil
        }
        appState.isSending = false
        appState.fps = 0
        appState.targetLabel = "(未選択)"
        appState.width = 0
        appState.height = 0
    }

    private func resetFPS() {
        outputQueue.async {
            self.frameCount = 0
            self.fpsWindowStart = CFAbsoluteTimeGetCurrent()
        }
    }
}

// MARK: - SCStreamOutput (フレーム受信)

extension CaptureEngine: SCStreamOutput {
    nonisolated func stream(_ stream: SCStream,
                            didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .screen else { return }
        guard sampleBuffer.isValid else { return }

        // フレームの完全性チェック (.complete のみ送出)。
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let statusRaw = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete else {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // 実コンテンツ矩形 (px) を計算: contentRect(pt) × contentScale。
        // コンテンツは左上固定とは限らないので origin も使う。
        let cropRect = contentPixelRect(info: info, pixelBuffer: pixelBuffer)

        // この時点で outputQueue 上。sender はこのキューでのみ触る。
        sender?.send(pixelBuffer: pixelBuffer, cropRect: cropRect)

        updateFPS(cropRect: cropRect, pixelBuffer: pixelBuffer)
    }

    /// フレーム attachments から CVPixelBuffer 内のコンテンツ矩形 (px) を求める。
    /// contentScale が無い場合はバッファ全体を返す。
    private nonisolated func contentPixelRect(info: [SCStreamFrameInfo: Any],
                                              pixelBuffer: CVPixelBuffer) -> CGRect {
        let full = CGRect(x: 0, y: 0,
                          width: CVPixelBufferGetWidth(pixelBuffer),
                          height: CVPixelBufferGetHeight(pixelBuffer))
        guard let rectDict = info[.contentRect] else { return full }
        var contentRect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(rectDict as! CFDictionary, &contentRect) else { return full }
        // contentRect はポイント単位。実 px = contentRect × scaleFactor (Retina で 2.0)。
        // (contentScale はサーフェス内コンテンツのスケールで、px 換算には使わない)
        let scale = (info[.scaleFactor] as? CGFloat) ?? 1
        let px = CGRect(x: (contentRect.origin.x * scale).rounded(.down),
                        y: (contentRect.origin.y * scale).rounded(.down),
                        width: (contentRect.width * scale).rounded(),
                        height: (contentRect.height * scale).rounded())
        guard px.width >= 2, px.height >= 2 else { return full }
        return px
    }

    private nonisolated func updateFPS(cropRect: CGRect, pixelBuffer: CVPixelBuffer) {
        frameCount += 1
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - fpsWindowStart
        if elapsed >= 0.5 {
            let fps = Double(frameCount) / elapsed
            // 表示解像度は crop 後 (= 受信側に届く実サイズ)。
            let w = Int(cropRect.width)
            let h = Int(cropRect.height)
            frameCount = 0
            fpsWindowStart = now
            Task { @MainActor in
                self.appState.fps = fps
                self.appState.width = w
                self.appState.height = h
            }
        }
    }
}

// MARK: - SCStreamDelegate

extension CaptureEngine: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.appState.lastError = "ストリーム停止: \(error.localizedDescription)"
            self.appState.isSending = false
            self.stream = nil
            self.outputQueue.sync {
                self.sender?.close()
                self.sender = nil
            }
        }
    }
}

// MARK: - SCContentSharingPickerObserver

private final class PickerObserver: NSObject, SCContentSharingPickerObserver {
    var onPick: ((SCContentFilter) -> Void)?

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        onPick?(filter)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didCancelFor stream: SCStream?) {
        // キャンセル時は何もしない。
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        NSLog("Picker start failed: \(error.localizedDescription)")
    }
}
