//
//  CaptureSession.swift
//  1つの送出系統 = 1 SCStream + 1 NDISender。
//
//  - サーフェス (CVPixelBuffer) は全ディスプレイを囲む大きめサイズで1回確保し、
//    毎フレーム届く contentRect の部分矩形だけを crop して NDI に送る (リサイズ追従)。
//  - ピッカーの present/observer は持たない (CaptureSessionManager が一元管理し、
//    applyFilter(_:) で filter を流し込む)。
//

import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import AppKit

@MainActor
final class CaptureSession: NSObject, Identifiable {
    let state: SessionState
    nonisolated var id: UUID { stableID }
    private let stableID: UUID

    /// ストリームが予期せず停止したとき Manager に通知する (配列整合用)。
    var onStopped: ((CaptureSession) -> Void)?

    private var stream: SCStream?
    /// 逆引き用 (Manager がピッカーの for:stream と照合する)。
    var underlyingStream: SCStream? { stream }

    // sender は outputQueue と MainActor の両方から触るが、生成/破棄は MainActor、
    // send は outputQueue という規律で扱う。
    private nonisolated(unsafe) var sender: NDISender?
    private var currentFilter: SCContentFilter?

    // フレーム出力はセッション毎の専用シリアルキューで受ける (複数系統が相互ブロックしないように)。
    private let outputQueue: DispatchQueue

    // 実 FPS 計測用 (outputQueue 上でのみアクセスするため nonisolated(unsafe))。
    private nonisolated(unsafe) var frameCount = 0
    private nonisolated(unsafe) var fpsWindowStart = CFAbsoluteTimeGetCurrent()

    init(state: SessionState) {
        self.state = state
        self.stableID = state.id
        self.outputQueue = DispatchQueue(label: "dev.naari3.NDIWindowSender.capture.\(state.id.uuidString)")
        super.init()
    }

    // MARK: - フィルタ適用 (開始 or 差し替え)

    /// Manager から渡された filter を適用する。stream があれば差し替え、無ければ開始。
    func applyFilter(_ filter: SCContentFilter) async {
        currentFilter = filter
        state.targetLabel = label(for: filter.style)
        if stream != nil {
            await updateRunningStream(with: filter)
        } else {
            await startStream(with: filter)
        }
    }

    /// 現在のフィルタで NDI ソース名だけ変えて作り直す (名前編集用)。
    func restartForRename() async {
        guard let filter = currentFilter else { return }
        await stop(clearLabel: false)
        await startStream(with: filter)
    }

    /// カーソル表示の切替を稼働中のストリームへ即時反映する。
    func applyCursorSetting() async {
        guard let stream, let filter = currentFilter else { return }
        let config = makeConfiguration(size: surfaceSize(for: filter))
        do {
            try await stream.updateConfiguration(config)
        } catch {
            state.lastError = "カーソル設定の反映に失敗: \(error.localizedDescription)"
        }
    }

    private func label(for style: SCShareableContentStyle) -> String {
        switch style {
        case .window:       return "ウィンドウ"
        case .display:      return "ディスプレイ"
        case .application:  return "アプリ"
        case .none:         return "(未選択)"
        @unknown default:   return "送出対象"
        }
    }

    /// サーフェスサイズ = 全スクリーンを囲む最大 px (どの画面のウィンドウでもクリップしない)。
    private func surfaceSize(for filter: SCContentFilter) -> CGSize {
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
        let scale = CGFloat(filter.pointPixelScale)
        return CGSize(width: max(filter.contentRect.width * scale * 2, 1920),
                      height: max(filter.contentRect.height * scale * 2, 1080))
    }

    private func makeConfiguration(size: CGSize) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)   // 60fps
        config.queueDepth = 5
        config.showsCursor = state.showsCursor   // キャプチャにマウスカーソルを合成するか
        config.scalesToFit = false   // crop するので fit 不要 (等倍でサーフェスに描く)
        return config
    }

    private func startStream(with filter: SCContentFilter) async {
        // 既存センダーが残っていれば先に破棄 (同名衝突防止)。
        if sender != nil {
            outputQueue.sync {
                self.sender?.close()
                self.sender = nil
            }
        }
        guard let sender = NDISender(sourceName: state.sourceName) else {
            state.lastError = "NDI Sender 初期化失敗"
            return
        }
        self.sender = sender

        let config = makeConfiguration(size: surfaceSize(for: filter))
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
            try await stream.startCapture()
            self.stream = stream
            state.isSending = true
            state.lastError = nil
            resetFPS()
        } catch {
            state.lastError = "キャプチャ開始失敗: \(error.localizedDescription)"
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
            state.lastError = nil
        } catch {
            state.lastError = "ストリーム更新失敗: \(error.localizedDescription)"
        }
    }

    func stop(clearLabel: Bool = true) async {
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        outputQueue.sync {
            self.sender?.close()
            self.sender = nil
        }
        state.isSending = false
        state.fps = 0
        state.width = 0
        state.height = 0
        if clearLabel { state.targetLabel = "(未選択)" }
    }

    private func resetFPS() {
        outputQueue.async {
            self.frameCount = 0
            self.fpsWindowStart = CFAbsoluteTimeGetCurrent()
        }
    }
}

// MARK: - SCStreamOutput (フレーム受信)

extension CaptureSession: SCStreamOutput {
    nonisolated func stream(_ stream: SCStream,
                            didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .screen else { return }
        guard sampleBuffer.isValid else { return }

        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let statusRaw = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete else {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let cropRect = contentPixelRect(info: info, pixelBuffer: pixelBuffer)
        sender?.send(pixelBuffer: pixelBuffer, cropRect: cropRect)
        updateFPS(cropRect: cropRect, pixelBuffer: pixelBuffer)
    }

    /// フレーム attachments から CVPixelBuffer 内のコンテンツ矩形 (px) を求める。
    /// contentRect はポイント単位。実 px = contentRect × scaleFactor。
    private nonisolated func contentPixelRect(info: [SCStreamFrameInfo: Any],
                                              pixelBuffer: CVPixelBuffer) -> CGRect {
        let full = CGRect(x: 0, y: 0,
                          width: CVPixelBufferGetWidth(pixelBuffer),
                          height: CVPixelBufferGetHeight(pixelBuffer))
        guard let rectDict = info[.contentRect] else { return full }
        var contentRect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(rectDict as! CFDictionary, &contentRect) else { return full }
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
            let w = Int(cropRect.width)
            let h = Int(cropRect.height)
            frameCount = 0
            fpsWindowStart = now
            Task { @MainActor in
                self.state.fps = fps
                self.state.width = w
                self.state.height = h
            }
        }
    }
}

// MARK: - SCStreamDelegate

extension CaptureSession: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.state.lastError = "ストリーム停止: \(error.localizedDescription)"
            self.state.isSending = false
            self.stream = nil
            self.outputQueue.sync {
                self.sender?.close()
                self.sender = nil
            }
            self.onStopped?(self)
        }
    }
}
