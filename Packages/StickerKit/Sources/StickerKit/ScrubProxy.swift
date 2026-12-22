import AVFoundation

extension SourceMedia {
    /// A small copy of the video where every frame is a keyframe, so a seek lands on the exact frame at once.
    /// Rotation and HDR are already resolved. nil when the video can't be copied or is too long to be worth it.
    public func makeScrubProxy() async -> URL? {
        // shortcut: longer videos keep seeking in the original, slower but exact; copy only the part on screen if that matters.
        guard let asset, duration <= 180 else { return nil }
        let url = URL.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        do {
            try await writeProxy(of: asset, to: url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    private func writeProxy(of asset: AVURLAsset, to url: URL) async throws {
        let failure = StickerError("Copia del video non riuscita.")
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw failure }
        let (natural, transform, segments) = try await track.load(.naturalSize, .preferredTransform, .segments)
        // Some videos start a moment after zero, and the composition fills that gap with black.
        var gap = segments.first { !$0.isEmpty }?.timeMapping.target.start ?? .zero
        // Resized files can keep the rotation offset of the original size: AVFoundation would widen the frame to fit it.
        let origin = CGRect(origin: .zero, size: natural).applying(transform).origin
        var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        layer.setTransform(transform.concatenating(CGAffineTransform(translationX: -origin.x, y: -origin.y)), at: .zero)
        var config = try await AVVideoComposition.Configuration(for: asset)
        config.renderSize = size
        config.instructions = [AVVideoCompositionInstruction(configuration: .init(
            layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
            timeRange: CMTimeRange(start: .zero, duration: try await asset.load(.duration))))]
        config.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        config.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        config.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.videoComposition = AVVideoComposition(configuration: config)
        output.alwaysCopiesSampleData = false
        reader.add(output)

        let scale = min(1, 960 / max(size.width, size.height))
        let even = { (v: CGFloat) in max(2, Int(v * scale / 2) * 2) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: even(size.width),
            AVVideoHeightKey: even(size.height),
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1, AVVideoAllowFrameReorderingKey: false,
                                              AVVideoAverageBitRateKey: 20_000_000],
        ])
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { throw reader.error ?? writer.error ?? failure }
        writer.startSession(atSourceTime: .zero)
        while var sample = output.copyNextSampleBuffer() {
            if gap > .zero {
                if sample.presentationTimeStamp < gap { continue }
                // The first real frame covers the gap.
                sample = try CMSampleBuffer(copying: sample, withNewTiming: [
                    CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)])
                gap = .zero
            }
            while !input.isReadyForMoreMediaData, writer.status == .writing { try await Task.sleep(for: .milliseconds(2)) }
            if Task.isCancelled || !input.append(sample) {
                reader.cancelReading()
                writer.cancelWriting()
                throw writer.error ?? failure
            }
        }
        guard reader.status == .completed else { writer.cancelWriting(); throw reader.error ?? failure }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failure }
    }
}
