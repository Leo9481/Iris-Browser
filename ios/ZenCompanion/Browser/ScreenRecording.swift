import AudioToolbox
import AVFoundation
import Photos
import ReplayKit
import SwiftUI
import UIKit
import VideoToolbox
import WebKit

/// Records the browser's own screen into a video in Photos. It can do less
/// work than the system recorder: by default 30 frames a second and a
/// smaller picture (about 720p), so pages stay smooth while it runs. It
/// records only Z-Browser, with the page's sound and, if asked, the
/// microphone; it stops when the app goes to the background.
@MainActor
@Observable
final class ScreenRecording {
    static let shared = ScreenRecording()
    private static let microphoneKey = "screenRecording.microphone"
    private static let callSoundKey = "screenRecording.callSound"
    private static let resolutionKey = "screenRecording.resolution"
    private static let frameRateKey = "screenRecording.frameRate"
    private static let formatKey = "screenRecording.format"

    /// The video's short side. Screen size records what the screen shows,
    /// pixel for pixel.
    enum Resolution: Int, CaseIterable, Identifiable {
        case p720 = 720, p1080 = 1080, screen = 0
        var id: Int { rawValue }
        var label: String {
            self == .screen ? String(localized: "Screen size") : "\(rawValue)p"
        }
    }

    /// HEVC files are about a third smaller; H.264 plays everywhere.
    enum Format: String, CaseIterable, Identifiable {
        case hevc, h264
        var id: String { rawValue }
        var label: String { self == .hevc ? "HEVC" : "H.264" }
    }

    static let frameRates = [30, 60]

    private(set) var isRecording = false
    /// Waiting for iOS's own "Allow screen recording" question.
    private(set) var isStarting = false
    private(set) var startedAt: Date?
    /// The small stop button over the page.
    var pillOffset: CGSize = .zero
    /// The area picker is on screen, before recording starts.
    var isChoosingArea = false
    /// The last area picked, from 0 to 1 each way; the picker starts there.
    var lastArea = CGRect(x: 0.05, y: 0.15, width: 0.9, height: 0.55)
    var includesMicrophone: Bool {
        didSet { UserDefaults.standard.set(includesMicrophone, forKey: Self.microphoneKey) }
    }
    /// A web call's sound, which iOS leaves out of recordings, taken from
    /// inside the page instead (see `PageSound`). On unless turned off.
    var includesCallSound: Bool {
        didSet { UserDefaults.standard.set(includesCallSound, forKey: Self.callSoundKey) }
    }
    var resolution: Resolution {
        didSet { UserDefaults.standard.set(resolution.rawValue, forKey: Self.resolutionKey) }
    }
    var frameRate: Int {
        didSet { UserDefaults.standard.set(frameRate, forKey: Self.frameRateKey) }
    }
    var format: Format {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: Self.formatKey) }
    }

    /// "720p · 30 fps · HEVC", for the menu.
    var qualitySummary: String {
        "\(resolution.label) · \(frameRate) fps · \(format.label)"
    }

    @ObservationIgnored private var writer: RecordingWriter?
    /// The page whose call sound is taken from inside it (see `PageSound`).
    @ObservationIgnored private weak var soundPage: WKWebView?
    /// Where the notices of the recording on now go.
    @ObservationIgnored private var report: ((String) -> Void)?
    /// Hears iOS stop the recording itself (a phone call, Control Center).
    @ObservationIgnored private let watcher = RecorderWatcher()
    /// The video couldn't be written before the recording had started.
    @ObservationIgnored private var failedWhileStarting = false

    private init() {
        let defaults = UserDefaults.standard
        includesMicrophone = defaults.bool(forKey: Self.microphoneKey)
        includesCallSound = defaults.object(forKey: Self.callSoundKey) as? Bool ?? true
        resolution = defaults.object(forKey: Self.resolutionKey) == nil
            ? .p720
            : Resolution(rawValue: defaults.integer(forKey: Self.resolutionKey)) ?? .p720
        frameRate = Self.frameRates.contains(defaults.integer(forKey: Self.frameRateKey))
            ? defaults.integer(forKey: Self.frameRateKey) : 30
        format = defaults.string(forKey: Self.formatKey).flatMap(Format.init(rawValue:)) ?? .hevc
        watcher.stopped = { ScreenRecording.shared.stopFromOutside() }
        Task.detached(priority: .background) { Self.removeLeftoverFiles() }
    }

    /// Starts recording. [report] shows a notice when something goes wrong.
    /// [area] is the part of the screen to keep, from 0 to 1 each way as
    /// the screen shows it; nil keeps all of it.
    func start(area: CGRect? = nil, page: WKWebView? = nil, report: @escaping (String) -> Void) {
        guard !isRecording, !isStarting else { return }
        guard RPScreenRecorder.shared().isAvailable else {
            report(String(localized: "Screen recording isn't available right now. If iOS is recording the screen, stop that first."))
            return
        }
        isStarting = true
        Task {
            // iOS asks about Photos now, the first time, rather than after
            // the recording. Without Photos it goes to the Files app.
            _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            beginCapture(area: area, page: page, report: report)
        }
    }

    private func beginCapture(area: CGRect?, page: WKWebView?, report: @escaping (String) -> Void) {
        let recorder = RPScreenRecorder.shared()
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.filePrefix)\(UUID().uuidString).mp4")
        let writer = RecordingWriter(
            file: file, microphone: includesMicrophone,
            shortSide: resolution.rawValue, frameRate: frameRate, format: format, area: area,
            onFailure: { Task { @MainActor in ScreenRecording.shared.writerFailed() } }
        )
        self.writer = writer
        self.report = report
        failedWhileStarting = false
        recorder.delegate = watcher
        recorder.isMicrophoneEnabled = includesMicrophone
        recorder.startCapture(handler: { buffer, type, error in
            guard error == nil else {
                writer.noteError()
                return
            }
            writer.append(buffer, type: type)
        }, completionHandler: { error in
            Task { @MainActor in
                self.isStarting = false
                if let error {
                    self.writer = nil
                    self.report = nil
                    writer.discard()
                    let declined = (error as NSError).domain == RPRecordingErrorDomain
                        && (error as NSError).code == RPRecordingErrorCode.userDeclined.rawValue
                    report(declined
                        ? String(localized: "Screen recording wasn't allowed, so nothing was recorded.")
                        : String(localized: "The recording couldn't start: \(error.localizedDescription)"))
                    return
                }
                self.isRecording = true
                self.startedAt = .now
                if self.failedWhileStarting {
                    self.stop(report: report)
                    return
                }
                if let page, self.includesCallSound {
                    self.soundPage = page
                    Task { await PageSound.set(true, in: page) }
                }
            }
        })
    }

    /// Stops and saves the video to Photos. [report] says how it went.
    func stop(report: @escaping (String) -> Void) {
        guard isRecording, let writer else { return }
        isRecording = false
        startedAt = nil
        self.writer = nil
        self.report = nil
        if let page = soundPage {
            soundPage = nil
            Task { await PageSound.set(false, in: page) }
        }
        // Saving can take a moment; it carries on if the app leaves the screen.
        let saving = BackgroundSave()
        RPScreenRecorder.shared().stopCapture { _ in
            writer.finish { file, sound in
                Task { @MainActor in
                    defer { saving.end() }
                    guard let file else {
                        report(sound.failed
                            ? String(localized: "The recording stopped because the video couldn't be written.")
                            : String(localized: "The recording was too short or couldn't be saved."))
                        return
                    }
                    report(await Self.save(file))
                }
            }
        }
    }

    /// iOS stopped the recording (a phone call, Control Center): what was
    /// recorded is saved.
    fileprivate func stopFromOutside() {
        guard isRecording, let report else { return }
        stop(report: report)
    }

    /// The video can't be written: the recording stops and says so.
    private func writerFailed() {
        if isStarting {
            failedWhileStarting = true
            return
        }
        guard isRecording, let report else { return }
        stop(report: report)
    }

    /// A piece of a call's sound, taken from inside the page.
    /// [sound] is base64 text; it is read on the writer's own queue.
    func receivePageSound(_ sound: String, rate: Double, time: Double?) {
        writer?.appendCallSound(sound, rate: rate, time: time)
    }

    nonisolated private static let filePrefix = "Z-Browser recording "

    /// Puts the video in Photos, or in the Files app when Photos can't
    /// take it, and says where it went.
    private static func save(_ file: URL) async -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        let allowed = status == .authorized || status == .limited
        if allowed {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: file)
                }
                try? FileManager.default.removeItem(at: file)
                return String(localized: "Screen recording saved to Photos.")
            } catch {}
        }
        let folder = String(localized: "Screen recordings")
        guard keepInFiles(file, folder: folder) else {
            try? FileManager.default.removeItem(at: file)
            return String(localized: "The recording couldn't be saved.")
        }
        return allowed
            ? String(localized: "Photos couldn't take the recording, so it's in the Files app instead: Z-Browser › \(folder).")
            : String(localized: "Z-Browser can't add to Photos, so the recording is in the Files app instead: Z-Browser › \(folder).")
    }

    /// Moves the video into the app's folder in the Files app.
    private static func keepInFiles(_ file: URL, folder: String) -> Bool {
        let manager = FileManager.default
        guard let documents = manager.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        let directory = documents.appendingPathComponent(folder, isDirectory: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Z-Browser \(formatter.string(from: .now))"
        var target = directory.appendingPathComponent("\(name).mp4")
        var number = 2
        while manager.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(name) \(number).mp4")
            number += 1
        }
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try manager.moveItem(at: file, to: target)
            return true
        } catch {
            return false
        }
    }

    /// Recordings left in the temporary folder when the app was stopped
    /// while making or saving one.
    nonisolated static func removeLeftoverFiles() {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(filePrefix) && name.hasSuffix(".mp4") {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

/// Keeps the app running while a recording is saved, and lets go when iOS
/// says time is up, rather than being stopped for holding on.
@MainActor
private final class BackgroundSave {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Save screen recording") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Hears iOS stop the app's recording itself, as a phone call or Control
/// Center can.
private final class RecorderWatcher: NSObject, RPScreenRecorderDelegate {
    var stopped: (@MainActor () -> Void)?

    func screenRecorder(
        _ screenRecorder: RPScreenRecorder,
        didStopRecordingWith previewViewController: RPPreviewViewController?,
        error: Error?
    ) {
        tellStopped()
    }

    func screenRecorderDidChangeAvailability(_ screenRecorder: RPScreenRecorder) {
        guard !screenRecorder.isAvailable else { return }
        tellStopped()
    }

    private func tellStopped() {
        DispatchQueue.main.async { [stopped] in
            MainActor.assumeIsolated { stopped?() }
        }
    }
}

/// Writes ReplayKit's frames and sound into an .mp4. ReplayKit calls it from
/// its own queue; everything here runs on one serial queue of its own.
private final class RecordingWriter: @unchecked Sendable {
    private let file: URL
    private let microphone: Bool
    /// The video's short side in pixels; 0 keeps the screen's own.
    private let shortSide: Int
    private let frameRate: Int
    private let format: ScreenRecording.Format
    /// The part of the screen to keep (0 to 1, as the screen shows it).
    private let area: CGRect?
    private let queue = DispatchQueue(label: "ScreenRecording.writer")
    private var writer: AVAssetWriter?
    private var video: AVAssetWriterInput?
    /// With an area: each frame is cut to it and scaled in a buffer of our own.
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var transfer: VTPixelTransferSession?
    private var cleanAperture: CFDictionary?
    private var appAudio: AudioTrack?
    private var micAudio: AudioTrack?
    private var lastFrameTime: CMTime?
    private var firstFrameTime: CMTime?
    private var finished = false
    /// The video can't be written; nothing more goes in.
    private var failed = false
    /// Called once, when the video can't be written.
    private let onFailure: () -> Void
    /// A frame is waiting on the queue: later ones are left out until it
    /// is done, so a busy queue can't pile frames up.
    private let frameLock = NSLock()
    private var frameWaiting = false
    private var sound = SoundCount()
    /// When the page last sent a call's sound. While it does, iOS's own
    /// sound of the app is silence (iOS leaves calls out of recordings), so
    /// it is left out: the call's sound takes its place in the page track.
    private var lastCallSound: CMTime?
    /// Where the next piece of call sound starts, so pieces follow on.
    private var callNext: CMTime?
    /// Where the last piece ended by the page's audio clock, to tell a
    /// piece that follows straight on from one after a pause.
    private var callPageEnd: Double?

    /// How many pieces of sound came in and went into the file.
    struct SoundCount {
        var pageIn = 0, pageKept = 0, micIn = 0, micKept = 0, errors = 0
        /// A call's sound, taken from inside the page.
        var callIn = 0, callKept = 0
        /// The loudest moment, 0 to 100 (100 is full scale).
        var pageLoudest = 0, callLoudest = 0
        /// How much call sound came in, and how long the video is.
        var callSeconds = 0.0, videoSeconds = 0.0
        /// The video couldn't be written.
        var failed = false
    }

    init(
        file: URL, microphone: Bool, shortSide: Int, frameRate: Int, format: ScreenRecording.Format, area: CGRect?,
        onFailure: @escaping () -> Void
    ) {
        self.file = file
        self.microphone = microphone
        self.shortSide = shortSide
        self.frameRate = frameRate
        self.format = format
        self.area = area
        self.onFailure = onFailure
    }

    deinit {
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
    }

    func append(_ buffer: CMSampleBuffer, type: RPSampleBufferType) {
        guard CMSampleBufferDataIsReady(buffer) else { return }
        if type == .video {
            frameLock.lock()
            let busy = frameWaiting
            frameWaiting = true
            frameLock.unlock()
            if busy { return }
        }
        queue.async { [self] in
            if type == .video {
                frameLock.lock()
                frameWaiting = false
                frameLock.unlock()
            }
            guard !finished, !failed else { return }
            switch type {
            case .video: appendVideo(buffer)
            case .audioApp:
                sound.pageIn += 1
                // Once a call was heard, iOS's blank sound is left out
                // altogether: written in a pause, it would push out the
                // call's next words. The pause is filled with silence.
                var blank = false
                if lastCallSound != nil {
                    let loudness = Self.loudness(of: buffer)
                    sound.pageLoudest = max(sound.pageLoudest, loudness)
                    blank = loudness == 0
                }
                if !blank, !callSoundIsOn(at: buffer), appendAudio(buffer, to: appAudio) { sound.pageKept += 1 }
            case .audioMic:
                sound.micIn += 1
                // The microphone keeps its own track in a call too: a call's
                // page rarely plays the person's own voice.
                if appendAudio(buffer, to: micAudio) { sound.micKept += 1 }
            @unknown default: break
            }
        }
    }

    /// The video can't be written: nothing more goes in, and the
    /// recording is told to stop.
    private func fail() {
        guard !failed else { return }
        failed = true
        sound.failed = true
        onFailure()
    }

    /// After an append that didn't go in: a writer that failed stays failed.
    private func checkWriter() {
        if writer?.status == .failed { fail() }
    }

    private func endTransfer() {
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        transfer = nil
    }

    private func appendVideo(_ buffer: CMSampleBuffer) {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard time.isValid, time.isNumeric else { return }
        if writer == nil {
            guard let image = CMSampleBufferGetImageBuffer(buffer) else { return }
            guard setUp(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image),
                        orientation: Self.orientation(of: buffer)) else {
                fail()
                return
            }
            writer?.startSession(atSourceTime: time)
            firstFrameTime = time
            // Sound that starts later than the picture starts at its own time.
            appAudio?.begin(at: time)
            micAudio?.begin(at: time)
        }
        // The chosen frame rate: frames in between are left out. A little
        // under the exact gap, so a frame that comes early still counts.
        if let last = lastFrameTime,
           CMTimeSubtract(time, last).seconds < 0.9 / Double(frameRate) {
            return
        }
        guard let video, video.isReadyForMoreMediaData else { return }
        if let adaptor {
            guard let image = CMSampleBufferGetImageBuffer(buffer), let pool = adaptor.pixelBufferPool,
                  let transfer, let cleanAperture else { return }
            // The clean aperture tells the transfer which part to keep.
            CVBufferSetAttachment(image, kCVImageBufferCleanApertureKey, cleanAperture, .shouldNotPropagate)
            var cut: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &cut) == kCVReturnSuccess, let cut,
                  VTPixelTransferSessionTransferImage(transfer, from: image, to: cut) == noErr
            else { return }
            if adaptor.append(cut, withPresentationTime: time) { lastFrameTime = time } else { checkWriter() }
        } else if video.append(buffer) {
            lastFrameTime = time
        } else {
            checkWriter()
        }
    }

    private func appendAudio(_ buffer: CMSampleBuffer, to track: AudioTrack?) -> Bool {
        // Sound before the first frame has nowhere to go.
        guard lastFrameTime != nil, writer?.status == .writing, let track else { return false }
        if track.append(buffer) { return true }
        checkWriter()
        return false
    }

    private func callSoundIsOn(at buffer: CMSampleBuffer) -> Bool {
        guard let lastCallSound else { return false }
        return abs(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(buffer), lastCallSound).seconds) < 1
    }

    /// A piece of a call's sound from the page: 16-bit mono at [rate]. It
    /// is timed by when it arrived, as ReplayKit times by the same clock.
    /// [time] is when the page heard it, by the page's audio clock.
    func appendCallSound(_ text: String, rate: Double, time: Double?) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let time = time.flatMap { $0.isFinite ? $0 : nil }
        queue.async { [self] in
            guard !finished, !failed, rate.isFinite, (8000...192_000).contains(rate),
                  let data = Data(base64Encoded: text), data.count >= 2
            else { return }
            let frames = data.count / 2
            let duration = CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(rate))
            var start = CMTimeSubtract(now, duration)
            // Timed by when it arrived, which keeps it in step with the
            // picture. A piece that follows straight on by the page's clock
            // goes right after the one before, so arrival jitter doesn't
            // shake it; after a pause it starts again by its arrival.
            let followsOn: Bool
            if let time, let pageEnd = callPageEnd {
                followsOn = abs(time - pageEnd) < 0.01
            } else {
                followsOn = time == nil
            }
            if let next = callNext, followsOn,
               abs(CMTimeSubtract(start, next).seconds) < (time == nil ? 0.25 : 1) {
                start = next
            }
            if let time { callPageEnd = time + duration.seconds }
            // A piece a little early for the one before it moves up to
            // follow it, instead of being left out.
            if let next = callNext, CMTimeCompare(start, next) < 0, CMTimeSubtract(next, start).seconds < 0.5 {
                start = next
            }
            callNext = CMTimeAdd(start, duration)
            lastCallSound = now
            sound.callIn += 1
            sound.callSeconds += duration.seconds
            guard let buffer = Self.soundBuffer(data, rate: rate, at: start) else {
                sound.errors += 1
                return
            }
            sound.callLoudest = max(sound.callLoudest, Self.loudness(of: buffer))
            if appendAudio(buffer, to: appAudio) { sound.callKept += 1 }
        }
    }

    private static func soundBuffer(_ data: Data, rate: Double, at time: CMTime) -> CMSampleBuffer? {
        var format = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &format, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
        ) == noErr, let description else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = data.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count
            )
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: description,
            sampleCount: data.count / 2, presentationTimeStamp: time,
            packetDescriptions: nil, sampleBufferOut: &out
        ) == noErr else { return nil }
        return out
    }

    /// How loud the loudest sample of [buffer] is, 0 to 100.
    private static func loudness(of buffer: CMSampleBuffer) -> Int {
        guard let description = CMSampleBufferGetFormatDescription(buffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM
        else { return 0 }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil
        )
        guard size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block
        ) == noErr else { return 0 }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let bigEndian = format.mFormatFlags & kAudioFormatFlagIsBigEndian != 0
        var loudest: Double = 0
        withExtendedLifetime(block) {
            for item in UnsafeMutableAudioBufferListPointer(list) {
                guard let data = item.mData else { continue }
                let bytes = Int(item.mDataByteSize)
                if isFloat, format.mBitsPerChannel == 32 {
                    let samples = data.bindMemory(to: Float32.self, capacity: bytes / 4)
                    for index in 0..<(bytes / 4) { loudest = max(loudest, Double(abs(samples[index]))) }
                } else if format.mBitsPerChannel == 16 {
                    let samples = data.bindMemory(to: Int16.self, capacity: bytes / 2)
                    for index in 0..<(bytes / 2) {
                        let value = bigEndian ? Int16(bigEndian: samples[index]) : samples[index]
                        loudest = max(loudest, Double(abs(Int(value))) / 32768)
                    }
                } else if format.mBitsPerChannel == 32 {
                    let samples = data.bindMemory(to: Int32.self, capacity: bytes / 4)
                    for index in 0..<(bytes / 4) {
                        let value = bigEndian ? Int32(bigEndian: samples[index]) : samples[index]
                        loudest = max(loudest, Double(abs(Int64(value))) / 2147483648)
                    }
                }
            }
        }
        guard loudest.isFinite else { return 0 }
        return min(100, Int((loudest * 100).rounded(.up)))
    }

    func noteError() {
        queue.async { [self] in sound.errors += 1 }
    }

    private func setUp(width: Int, height: Int, orientation: CGImagePropertyOrientation) -> Bool {
        guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { return false }
        // The part kept, in the frame's own pixels.
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        let kept = area.map { Self.pixels(of: $0, width: width, height: height, orientation: orientation) } ?? full
        guard kept.width >= 16, kept.height >= 16 else { return false }
        let scale = shortSide == 0 ? 1 : min(1, CGFloat(shortSide) / min(kept.width, kept.height))
        // Even sizes, as the encoder wants.
        let outWidth = max(16, Int((kept.width * scale / 2).rounded()) * 2)
        let outHeight = max(16, Int((kept.height * scale / 2).rounded()) * 2)
        // About 0.2 bits a pixel per frame for H.264, a third less for HEVC:
        // 720p at 30 fps comes to about 6 Mbit/s.
        let bitsPerPixel = format == .hevc ? 0.13 : 0.2
        let bitRate = Int(Double(outWidth * outHeight * frameRate) * bitsPerPixel)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalKey: frameRate * 2,
        ]
        if format == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: format == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: outWidth,
            AVVideoHeightKey: outHeight,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compression,
        ])
        video.expectsMediaDataInRealTime = true
        // ReplayKit's frames stay upright for the phone held straight; a
        // sideways phone is turned in the video instead.
        switch orientation {
        case .right: video.transform = CGAffineTransform(rotationAngle: .pi / 2)
        case .left: video.transform = CGAffineTransform(rotationAngle: -.pi / 2)
        case .down: video.transform = CGAffineTransform(rotationAngle: .pi)
        default: break
        }
        guard writer.canAdd(video) else { return false }
        writer.add(video)
        if kept != full {
            var session: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr,
                  let session else { return false }
            VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode,
                                 value: kVTScalingMode_CropSourceToCleanAperture)
            transfer = session
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: outWidth,
                kCVPixelBufferHeightKey as String: outHeight,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            // Width, height, and the offsets of its middle from the frame's middle.
            cleanAperture = [
                kCVImageBufferCleanApertureWidthKey as String: kept.width,
                kCVImageBufferCleanApertureHeightKey as String: kept.height,
                kCVImageBufferCleanApertureHorizontalOffsetKey as String: kept.midX - CGFloat(width) / 2,
                kCVImageBufferCleanApertureVerticalOffsetKey as String: kept.midY - CGFloat(height) / 2,
            ] as CFDictionary
        }

        func audioInput(channels: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 64_000 : 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            return input
        }
        let app = audioInput(channels: 2)
        if writer.canAdd(app) { writer.add(app); appAudio = AudioTrack(app) }
        if microphone {
            let mic = audioInput(channels: 1)
            if writer.canAdd(mic) { writer.add(mic); micAudio = AudioTrack(mic) }
        }
        guard writer.startWriting() else { return false }
        self.writer = writer
        self.video = video
        return true
    }

    /// [area] as the screen shows it, in the frame's own pixels: a frame from
    /// a sideways phone is still upright for the phone held straight.
    private static func pixels(of area: CGRect, width: Int, height: Int, orientation: CGImagePropertyOrientation) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        let a = area.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let rect: CGRect
        switch orientation {
        case .right:
            rect = CGRect(x: a.minY * w, y: (1 - a.maxX) * h, width: a.height * w, height: a.width * h)
        case .left:
            rect = CGRect(x: (1 - a.maxY) * w, y: a.minX * h, width: a.height * w, height: a.width * h)
        case .down:
            rect = CGRect(x: (1 - a.maxX) * w, y: (1 - a.maxY) * h, width: a.width * w, height: a.height * h)
        default:
            rect = CGRect(x: a.minX * w, y: a.minY * h, width: a.width * w, height: a.height * h)
        }
        // Whole, even pixels.
        func even(_ value: CGFloat) -> CGFloat { (value / 2).rounded(.down) * 2 }
        return CGRect(x: even(rect.minX), y: even(rect.minY), width: even(rect.width), height: even(rect.height))
    }

    private static func orientation(of buffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let number = CMGetAttachment(buffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
              let orientation = CGImagePropertyOrientation(rawValue: number.uint32Value)
        else { return .up }
        return orientation
    }

    /// Closes the file; [done] gets it, or nil when nothing was recorded.
    func finish(_ done: @escaping (URL?, SoundCount) -> Void) {
        queue.async { [self] in
            finished = true
            var sound = sound
            if let firstFrameTime, let lastFrameTime {
                sound.videoSeconds = CMTimeSubtract(lastFrameTime, firstFrameTime).seconds
            }
            endTransfer()
            guard let writer, writer.status == .writing, lastFrameTime != nil else {
                writer?.cancelWriting()
                try? FileManager.default.removeItem(at: file)
                done(nil, sound)
                return
            }
            video?.markAsFinished()
            appAudio?.input.markAsFinished()
            micAudio?.input.markAsFinished()
            writer.finishWriting { [file] in
                guard writer.status == .completed else {
                    try? FileManager.default.removeItem(at: file)
                    done(nil, sound)
                    return
                }
                done(file, sound)
            }
        }
    }

    /// Throws the recording away (it never started).
    func discard() {
        queue.async { [self] in
            finished = true
            endTransfer()
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// One sound track of the video. Its sound keeps the format the first sound
/// had: when it changes midway, as when a microphone turns on and iOS
/// switches the sound to another rate or channel count, it is converted
/// back. Handing the writer a new format would stop the whole recording.
private final class AudioTrack {
    let input: AVAssetWriterInput
    private var target: AudioStreamBasicDescription?
    private var targetDescription: CMAudioFormatDescription?
    private var converter: AudioConverterRef?
    private var converterSource: AudioStreamBasicDescription?
    /// Where the last sound written ends. Sound must go forward: the
    /// writer stops for good on a piece that starts before it (as when the
    /// call's sound takes over from iOS's).
    private var end: CMTime?
    /// A gap is filled with silence this long at most at a time, each
    /// piece when the writer has room for it.
    private static let silencePiece = 0.5
    /// A piece this early is moved up to follow on; one earlier is left out.
    private static let earlyAllowance = 0.005

    init(_ input: AVAssetWriterInput) { self.input = input }

    /// The video starts at [time]: sound before it is left out, and a
    /// late start is filled with silence.
    func begin(at time: CMTime) {
        if end == nil { end = time }
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
    }

    /// True when the sound went into the file.
    func append(_ buffer: CMSampleBuffer) -> Bool {
        guard input.isReadyForMoreMediaData,
              let description = CMSampleBufferGetFormatDescription(buffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        else { return false }
        var buffer = buffer
        let start = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard start.isValid, start.isNumeric else { return false }
        if let end, CMTimeCompare(start, end) < 0 {
            guard CMTimeSubtract(end, start).seconds <= Self.earlyAllowance,
                  let moved = Self.retimed(buffer, to: end)
            else { return false }
            buffer = moved
        }
        guard let target else {
            self.target = format
            targetDescription = description
            return write(buffer)
        }
        if Self.same(format, target) {
            return write(buffer)
        } else if let converted = convert(buffer, from: format, to: target) {
            return write(converted)
        }
        return false
    }

    private func write(_ buffer: CMSampleBuffer) -> Bool {
        let start = CMSampleBufferGetPresentationTimeStamp(buffer)
        // The file plays sound back to back, so a gap would pull all later
        // sound early (out of step with the picture): it is filled with
        // silence instead, however long it is.
        while let end, CMTimeSubtract(start, end).seconds > 0.02 {
            guard input.isReadyForMoreMediaData else { return false }
            let seconds = min(CMTimeSubtract(start, end).seconds, Self.silencePiece)
            guard let piece = silence(at: end, seconds: seconds), input.append(piece.buffer) else { break }
            self.end = CMTimeAdd(end, piece.length)
        }
        guard input.isReadyForMoreMediaData, input.append(buffer) else { return false }
        let duration = CMSampleBufferGetDuration(buffer)
        end = duration.isValid ? CMTimeAdd(start, duration) : start
        return true
    }

    /// [buffer], starting at [time] instead.
    private static func retimed(_ buffer: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(buffer, at: 0, timingInfoOut: &timing) == noErr else { return nil }
        timing.presentationTimeStamp = time
        timing.decodeTimeStamp = .invalid
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: buffer, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleBufferOut: &out
        ) == noErr else { return nil }
        return out
    }

    /// [seconds] of silence in the track's own format, starting at [time],
    /// and how long it really is.
    private func silence(at time: CMTime, seconds: Double) -> (buffer: CMSampleBuffer, length: CMTime)? {
        guard let target, let targetDescription, target.mFormatID == kAudioFormatLinearPCM,
              target.mBytesPerFrame > 0, target.mSampleRate > 0
        else { return nil }
        let frames = Int(seconds * target.mSampleRate)
        guard frames > 0 else { return nil }
        let planar = target.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytes = frames * Int(target.mBytesPerFrame) * (planar ? Int(target.mChannelsPerFrame) : 1)
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block,
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
                == kCMBlockBufferNoErr
        else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: targetDescription,
            sampleCount: frames, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &out
        ) == noErr, let out else { return nil }
        let length = CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(target.mSampleRate.rounded()))
        return (out, length)
    }

    private static func same(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
        a.mSampleRate == b.mSampleRate && a.mFormatID == b.mFormatID && a.mFormatFlags == b.mFormatFlags
            && a.mChannelsPerFrame == b.mChannelsPerFrame && a.mBitsPerChannel == b.mBitsPerChannel
            && a.mBytesPerFrame == b.mBytesPerFrame
    }

    private func convert(
        _ buffer: CMSampleBuffer,
        from source: AudioStreamBasicDescription,
        to target: AudioStreamBasicDescription
    ) -> CMSampleBuffer? {
        guard source.mFormatID == kAudioFormatLinearPCM, target.mFormatID == kAudioFormatLinearPCM,
              target.mBytesPerFrame > 0, source.mSampleRate > 0, let targetDescription
        else { return nil }
        if converterSource.map({ !Self.same($0, source) }) ?? true {
            if let converter { AudioConverterDispose(converter) }
            converter = nil
            var from = source
            var to = target
            var made: AudioConverterRef?
            guard AudioConverterNew(&from, &to, &made) == noErr, let made else { return nil }
            // One channel goes to both sides, not to the left alone.
            if source.mChannelsPerFrame == 1, target.mChannelsPerFrame == 2 {
                var map: [Int32] = [0, 0]
                AudioConverterSetProperty(made, kAudioConverterChannelMap, UInt32(MemoryLayout<Int32>.size * map.count), &map)
            }
            converter = made
            converterSource = source
        }
        guard let converter else { return nil }

        // The sound in, as the converter reads it.
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil
        )
        guard size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let inList = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buffer, bufferListSizeNeededOut: nil, bufferListOut: inList, bufferListSize: size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block
        ) == noErr else { return nil }
        let frames = UInt32(CMSampleBufferGetNumSamples(buffer))

        // Room for the sound out.
        let capacity = Int(Double(frames) * target.mSampleRate / source.mSampleRate) + 64
        let planar = target.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let outList = AudioBufferList.allocate(maximumBuffers: planar ? Int(target.mChannelsPerFrame) : 1)
        defer {
            for item in outList { free(item.mData) }
            free(outList.unsafeMutablePointer)
        }
        for index in 0..<outList.count {
            let bytes = capacity * Int(target.mBytesPerFrame)
            guard let memory = malloc(bytes) else { return nil }
            outList[index] = AudioBuffer(
                mNumberChannels: planar ? 1 : target.mChannelsPerFrame,
                mDataByteSize: UInt32(bytes),
                mData: memory
            )
        }

        var feed = ConverterFeed(list: inList, frames: frames)
        var produced = UInt32(capacity)
        // The block holds the sound in; it must live until the converter is done.
        let status = withExtendedLifetime(block) {
            withUnsafeMutablePointer(to: &feed) { pointer in
                AudioConverterFillComplexBuffer(converter, converterInput, pointer, &produced, outList.unsafeMutablePointer, nil)
            }
        }
        guard status == noErr || status == ConverterFeed.empty, produced > 0 else { return nil }
        for index in 0..<outList.count {
            outList[index].mDataByteSize = produced * target.mBytesPerFrame
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(target.mSampleRate)),
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(buffer),
            decodeTimeStamp: .invalid
        )
        var out: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: targetDescription,
            sampleCount: CMItemCount(produced), sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &out
        ) == noErr, let out,
            CMSampleBufferSetDataBufferFromAudioBufferList(
                out, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0, bufferList: outList.unsafePointer
            ) == noErr
        else { return nil }
        return out
    }
}

/// One buffer of sound handed to the converter, once.
private struct ConverterFeed {
    /// "Nothing more for now": the converter keeps its place for the next buffer.
    static let empty: OSStatus = 0x6E6F_6D72 // 'nomr'
    let list: UnsafeMutablePointer<AudioBufferList>
    let frames: UInt32
    var given = false
}

private let converterInput: AudioConverterComplexInputDataProc = { _, packets, data, _, context in
    guard let feed = context?.assumingMemoryBound(to: ConverterFeed.self) else { return ConverterFeed.empty }
    if feed.pointee.given {
        packets.pointee = 0
        return ConverterFeed.empty
    }
    feed.pointee.given = true
    let source = UnsafeMutableAudioBufferListPointer(feed.pointee.list)
    let destination = UnsafeMutableAudioBufferListPointer(data)
    for index in 0..<min(source.count, destination.count) {
        destination[index] = source[index]
    }
    packets.pointee = feed.pointee.frames
    return noErr
}

/// The record switch in the browser menu, with the microphone choice under
/// it while nothing is recording.
struct ScreenRecordingMenuRows: View {
    @Bindable private var recording = ScreenRecording.shared
    let ink: Color
    /// Starts recording; the menu closes first, so it isn't in the video.
    let onStart: () -> Void
    let onStop: () -> Void

    var body: some View {
        let isOn = recording.isRecording || recording.isStarting
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                MenuRowIcon(systemName: isOn ? "record.circle.fill" : "record.circle", isOn: isOn)
                    .foregroundStyle(recording.isRecording ? Color.red : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record screen")
                        .zenFont(16, weight: .medium, design: .rounded)
                    if let startedAt = recording.startedAt {
                        Text(startedAt, style: .timer)
                            .zenFont(13, design: .rounded)
                            .monospacedDigit()
                            .foregroundStyle(Color.primary.opacity(0.6))
                    } else {
                        Text("Only Z-Browser, smoother than iOS's recorder")
                            .zenFont(13, design: .rounded)
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { isOn }, set: { $0 ? onStart() : onStop() }))
                    .labelsHidden()
                    .tint(.red)
                    .disabled(recording.isStarting)
                    .accessibilityLabel(Text("Record screen"))
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)

            if !isOn {
                HStack(spacing: 12) {
                    MenuRowIcon(systemName: recording.includesMicrophone ? "mic.fill" : "mic.slash", isOn: recording.includesMicrophone, small: true)
                        .contentTransition(.symbolEffect(.replace))
                    Text("Include microphone")
                        .zenFont(15, weight: .medium, design: .rounded)
                    Spacer(minLength: 8)
                    Toggle("Include microphone", isOn: $recording.includesMicrophone)
                        .labelsHidden()
                        .tint(Palette.switchTint(ink: ink))
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
                .padding(.leading, MenuRowIcon.childIndent)

                HStack(spacing: 12) {
                    MenuRowIcon(systemName: recording.includesCallSound ? "phone.fill" : "phone", isOn: recording.includesCallSound, small: true)
                        .contentTransition(.symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include call sound")
                            .zenFont(15, weight: .medium, design: .rounded)
                        Text("The other person in a web call, which iOS leaves out")
                            .zenFont(13, design: .rounded)
                            .foregroundStyle(Color.primary.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("Include call sound", isOn: $recording.includesCallSound)
                        .labelsHidden()
                        .tint(Palette.switchTint(ink: ink))
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
                .padding(.leading, MenuRowIcon.childIndent)

                HStack(spacing: 12) {
                    MenuRowIcon(systemName: "slider.horizontal.3", small: true)
                    Text("Quality")
                        .zenFont(15, weight: .medium, design: .rounded)
                    Spacer(minLength: 8)
                    Menu {
                        Picker("Resolution", selection: $recording.resolution) {
                            ForEach(ScreenRecording.Resolution.allCases) { Text(verbatim: $0.label).tag($0) }
                        }
                        .pickerStyle(.inline)
                        Picker("Frame rate", selection: $recording.frameRate) {
                            ForEach(ScreenRecording.frameRates, id: \.self) { Text(verbatim: "\($0) fps").tag($0) }
                        }
                        .pickerStyle(.inline)
                        Picker("Format", selection: $recording.format) {
                            ForEach(ScreenRecording.Format.allCases) { Text(verbatim: $0.label).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(verbatim: recording.qualitySummary)
                            .zenFont(14, weight: .semibold, design: .rounded)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .accessibilityLabel(Text("Quality"))
                    .accessibilityValue(Text(verbatim: recording.qualitySummary))
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
                .padding(.leading, MenuRowIcon.childIndent)
            }
        }
    }
}

/// While recording: a small red button with the time over the page. Tap
/// it to stop; drag it out of the way. It shows in the video too.
struct ScreenRecordingPill: View {
    @Bindable private var recording = ScreenRecording.shared
    var hidden: Bool
    let onStop: () -> Void
    @State private var drag: CGSize = .zero
    @State private var area: CGSize = .zero

    private static let size = CGSize(width: 92, height: 36)
    private static let topInset: CGFloat = 64

    private var isShown: Bool { recording.isRecording && !hidden }

    var body: some View {
        ZStack(alignment: .top) {
            if isShown, let startedAt = recording.startedAt {
                pill(startedAt)
                    .offset(clamped(CGSize(
                        width: recording.pillOffset.width + drag.width,
                        height: recording.pillOffset.height + drag.height
                    )))
                    .padding(.top, Self.topInset)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { area = $0 }
        .animation(.spring(duration: 0.25, bounce: 0), value: isShown)
    }

    private func pill(_ startedAt: Date) -> some View {
        // A tap stops, a drag only moves it: not a Button, which would also
        // fire when a drag ends under the finger.
        HStack(spacing: 6) {
            Image(systemName: "stop.fill")
                .font(.system(size: 11, weight: .bold))
            Text(startedAt, style: .timer)
                .zenFont(14, weight: .semibold, design: .rounded)
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color.red, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
        .contentShape(Capsule())
        .onTapGesture(perform: onStop)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Stop recording"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onStop)
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { drag = $0.translation }
                .onEnded { value in
                    recording.pillOffset = clamped(CGSize(
                        width: recording.pillOffset.width + value.translation.width,
                        height: recording.pillOffset.height + value.translation.height
                    ))
                    drag = .zero
                }
        )
    }

    /// Keeps the whole pill on screen.
    private func clamped(_ offset: CGSize) -> CGSize {
        guard area.width > 0, area.height > 0 else { return offset }
        let maxX = max(0, (area.width - Self.size.width) / 2 - 8)
        let minY = -Self.topInset + 8
        let maxY = max(minY, area.height - Self.topInset - Self.size.height - 8)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, minY), maxY)
        )
    }
}

/// Before recording: the screen dims and a box shows what will be
/// recorded. Drag inside it to move it, drag a corner to size it. It goes
/// away before recording starts, so it isn't in the video.
struct ScreenRecordingAreaPicker: View {
    @Bindable private var recording = ScreenRecording.shared
    /// Starts recording: the area (0 to 1 each way), or nil for all of it.
    let onRecord: (CGRect?) -> Void
    @State private var box: CGRect = .zero
    @State private var boxAtDragStart: CGRect?
    @State private var area: CGSize = .zero

    private static let minimumSide: CGFloat = 80

    var body: some View {
        ZStack {
            if recording.isChoosingArea {
                picker
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: recording.isChoosingArea)
    }

    private var picker: some View {
        ZStack {
            boxLayer
                .ignoresSafeArea()
            VStack(spacing: 0) {
                Text("Drag the box over what you want to record")
                    .zenFont(15, weight: .semibold, design: .rounded)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(.top, 12)
                    .allowsHitTesting(false)
                Spacer()
                buttons
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 16)
        }
    }

    /// The whole screen, edge to edge: the box's points are the screen's.
    private var boxLayer: some View {
        ZStack {
            // The dimmed screen with the box cut out of it.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: area))
                path.addRect(box)
            }
            // Touches outside the box stop here, away from the page.
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))

            Rectangle()
                .strokeBorder(Color.white, lineWidth: 2)
                .frame(width: box.width, height: box.height)
                .contentShape(Rectangle())
                .position(x: box.midX, y: box.midY)
                .gesture(drag { start, move in start.offsetBy(dx: move.width, dy: move.height) })
                .accessibilityHidden(true)

            ForEach(Corner.allCases, id: \.self) { corner in
                handle(corner)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            // On a resize (rotation, iPad window, a fold) the box keeps its
            // place as a share of the screen; the first time it starts where
            // the last recording's was.
            let unit = unitBox ?? recording.lastArea
            area = size
            box = clamped(CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
                                 width: unit.width * size.width, height: unit.height * size.height))
        }
        // A fresh pick starts from the last area, not from the one before.
        .onDisappear { area = .zero }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            pickerButton("Cancel", fill: Color.white.opacity(0.18)) {
                recording.isChoosingArea = false
            }
            pickerButton("Whole screen", fill: Color.white.opacity(0.18)) {
                finish(with: nil)
            }
            pickerButton("Record", systemImage: "record.circle.fill", fill: Color.red) {
                finish(with: unitBox)
            }
        }
    }

    private func pickerButton(
        _ title: LocalizedStringKey, systemImage: String? = nil, fill: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .zenFont(15, weight: .semibold, design: .rounded)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The box from 0 to 1 each way.
    private var unitBox: CGRect? {
        guard area.width > 0, area.height > 0 else { return nil }
        return CGRect(x: box.minX / area.width, y: box.minY / area.height,
                      width: box.width / area.width, height: box.height / area.height)
    }

    private func finish(with unit: CGRect?) {
        if let unit { recording.lastArea = unit }
        // Gone at once, so the dimming isn't in the first frames.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { recording.isChoosingArea = false }
        onRecord(unit)
    }

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    private func handle(_ corner: Corner) -> some View {
        let point: CGPoint = switch corner {
        case .topLeft: CGPoint(x: box.minX, y: box.minY)
        case .topRight: CGPoint(x: box.maxX, y: box.minY)
        case .bottomLeft: CGPoint(x: box.minX, y: box.maxY)
        case .bottomRight: CGPoint(x: box.maxX, y: box.maxY)
        }
        return Circle()
            .fill(Color.white)
            .frame(width: 18, height: 18)
            .shadow(color: .black.opacity(0.3), radius: 3)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .position(point)
            .gesture(drag { start, move in
                var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
                switch corner {
                case .topLeft: minX += move.width; minY += move.height
                case .topRight: maxX += move.width; minY += move.height
                case .bottomLeft: minX += move.width; maxY += move.height
                case .bottomRight: maxX += move.width; maxY += move.height
                }
                minX = max(0, min(minX, maxX - Self.minimumSide))
                minY = max(0, min(minY, maxY - Self.minimumSide))
                maxX = min(area.width, max(maxX, minX + Self.minimumSide))
                maxY = min(area.height, max(maxY, minY + Self.minimumSide))
                return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            })
            .accessibilityHidden(true)
    }

    /// A drag that changes the box from where it was when the drag began.
    private func drag(_ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = boxAtDragStart ?? box
                boxAtDragStart = start
                box = clamped(change(start, value.translation))
            }
            .onEnded { _ in boxAtDragStart = nil }
    }

    /// Keeps the box on screen and at least the smallest size.
    private func clamped(_ rect: CGRect) -> CGRect {
        guard area.width > 0, area.height > 0 else { return rect }
        let width = min(max(rect.width, Self.minimumSide), area.width)
        let height = min(max(rect.height, Self.minimumSide), area.height)
        let x = min(max(rect.minX, 0), area.width - width)
        let y = min(max(rect.minY, 0), area.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// A call's sound, taken from inside the page. During a call iOS gives a
/// recording silence instead of the app's sound, so a script in the page
/// listens to the call's streams itself (the ones its <video> and <audio>
/// play) and sends their sound here, about ten times a second. Muted
/// players are left out: the person's own voice comes from the microphone,
/// on its own track, when "Include microphone" is on. "Include call sound"
/// turns it off.
enum PageSound {
    static let world = WKContentWorld.world(name: "ZBrowserRecordSound")
    static let handlerName = "zbRecordSound"
    /// Counts each start and stop, so a start that finishes after a later
    /// stop gives up instead of listening on.
    @MainActor private static var generation = 0

    /// Starts or stops listening in [page]'s main frame and the frames of
    /// the same site inside it. Says how it listens: "worklet" (the audio
    /// thread), "processor" (the page's own thread) or why it can't.
    @MainActor
    @discardableResult
    static func set(_ on: Bool, in page: WKWebView) async -> String {
        generation += 1
        do {
            let answer = try await page.callAsyncJavaScript(
                script, arguments: ["on": on, "gen": generation], in: nil, contentWorld: world
            )
            return answer as? String ?? "?"
        } catch {
            return "failed"
        }
    }

    private static let script = """
    // A later start or stop already ran: this one is out of date.
    if (window.__zbRecordSoundGen > gen) return 'stale';
    window.__zbRecordSoundGen = gen;
    const prior = window.__zbRecordSound;
    if (prior) { prior.stop(); window.__zbRecordSound = null; }
    if (!on) return 'off';
    const Context = window.AudioContext || window.webkitAudioContext;
    if (!Context) return 'none';
    const context = new Context();
    const mixer = context.createGain();
    const silent = context.createGain();
    silent.gain.value = 0;
    silent.connect(context.destination);
    const sources = new Map();
    const send = (time, samples) => {
        if (sources.size === 0) return;
        const bytes = new Uint8Array(samples);
        let text = '';
        for (let i = 0; i < bytes.length; i += 8192) {
            text += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
        }
        try {
            window.webkit.messageHandlers.zbRecordSound.postMessage(
                { rate: context.sampleRate, time: time, sound: btoa(text) });
        } catch (e) {}
    };
    const toInt16 = (parts, size) => {
        const out = new Int16Array(size);
        let o = 0;
        for (const part of parts) {
            for (let i = 0; i < part.length; i++) {
                const v = Math.max(-1, Math.min(1, part[i]));
                out[o++] = v < 0 ? v * 32768 : v * 32767;
            }
        }
        return out;
    };
    // The audio thread collects the sound, so nothing is lost while the
    // page is busy; each piece carries the time it was heard.
    const worklet = `
    class ZBRecordSound extends AudioWorkletProcessor {
        constructor() { super(); this.out = new Int16Array(4096 + 512); this.size = 0; this.start = 0; }
        process(inputs) {
            const input = inputs[0];
            const channel = input && input[0];
            if (channel && channel.length) {
                if (this.size === 0) this.start = currentTime;
                if (this.size + channel.length > this.out.length) {
                    const bigger = new Int16Array((this.size + channel.length) * 2);
                    bigger.set(this.out.subarray(0, this.size));
                    this.out = bigger;
                }
                const out = this.out;
                let o = this.size;
                for (let i = 0; i < channel.length; i++) {
                    const v = Math.max(-1, Math.min(1, channel[i]));
                    out[o++] = v < 0 ? v * 32768 : v * 32767;
                }
                this.size = o;
                if (this.size >= 4096) {
                    const piece = out.slice(0, this.size);
                    this.port.postMessage({ time: this.start, samples: piece.buffer }, [piece.buffer]);
                    this.size = 0;
                }
            }
            return true;
        }
    }
    registerProcessor('zb-record-sound', ZBRecordSound);
    `;
    let node = null;
    let mode = 'processor';
    let url = null;
    try {
        url = URL.createObjectURL(new Blob([worklet], { type: 'application/javascript' }));
        await context.audioWorklet.addModule(url);
        node = new AudioWorkletNode(context, 'zb-record-sound',
            { numberOfInputs: 1, numberOfOutputs: 1, channelCount: 1, channelCountMode: 'explicit' });
        node.port.onmessage = (event) => send(event.data.time, event.data.samples);
        mode = 'worklet';
    } catch (e) {
        // The page's rules may forbid the worklet: the older way, on the
        // page's own thread, which can lose sound while the page is busy.
        node = context.createScriptProcessor(4096, 1, 1);
        node.onaudioprocess = (event) => {
            const input = event.inputBuffer.getChannelData(0);
            send(event.playbackTime - input.length / context.sampleRate,
                toInt16([input], input.length).buffer);
        };
    } finally {
        if (url) URL.revokeObjectURL(url);
    }
    // A stop came while the worklet was loading: it wins.
    if (window.__zbRecordSoundGen !== gen) {
        context.close().catch(() => {});
        return 'stale';
    }
    mixer.connect(node);
    node.connect(silent);
    const documents = () => {
        const list = [document];
        for (const frame of document.querySelectorAll('iframe')) {
            try { if (frame.contentDocument) list.push(frame.contentDocument); } catch (e) {}
        }
        return list;
    };
    const scan = () => {
        if (context.state === 'suspended') context.resume().catch(() => {});
        const live = new Set();
        for (const doc of documents()) {
            for (const element of doc.querySelectorAll('video, audio')) {
                const stream = element.srcObject;
                if (!stream || typeof stream.getAudioTracks !== 'function') continue;
                if (element.muted) continue;
                for (const track of stream.getAudioTracks()) {
                    if (track.readyState !== 'live') continue;
                    live.add(track.id);
                    if (sources.has(track.id)) continue;
                    try {
                        const source = context.createMediaStreamSource(new MediaStream([track]));
                        source.connect(mixer);
                        sources.set(track.id, source);
                    } catch (e) {}
                }
            }
        }
        for (const [id, source] of sources) {
            if (!live.has(id)) { source.disconnect(); sources.delete(id); }
        }
    };
    scan();
    const timer = setInterval(scan, 500);
    window.__zbRecordSound = {
        stop() {
            clearInterval(timer);
            if (node.port) node.port.onmessage = null; else node.onaudioprocess = null;
            for (const source of sources.values()) source.disconnect();
            sources.clear();
            try { mixer.disconnect(); node.disconnect(); silent.disconnect(); } catch (e) {}
            context.close().catch(() => {});
        }
    };
    return mode;
    """

    /// Hands each piece to the recorder.
    final class Handler: NSObject, WKScriptMessageHandler {
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let text = body["sound"] as? String,
                  let rate = (body["rate"] as? NSNumber)?.doubleValue
            else { return }
            let time = (body["time"] as? NSNumber)?.doubleValue
            MainActor.assumeIsolated {
                ScreenRecording.shared.receivePageSound(text, rate: rate, time: time)
            }
        }
    }
}
