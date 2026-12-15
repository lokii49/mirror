import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

enum ModelDownloadState: Equatable {
    case notStarted
    case downloading(progress: Double, bytesWritten: Int64, bytesExpected: Int64)
    case paused(resumable: Bool, bytesWritten: Int64, bytesExpected: Int64)
    case verifying
    case installed
    case failed(String)
}

/// One downloadable model: where it comes from, what it must hash to, and where it goes.
struct ModelDownloadSpec: Sendable {
    /// The background URLSession's identifier. AppDelegate routes a relaunch for a finished
    /// transfer to the manager with this identifier.
    let sessionIdentifier: String
    let sourceURL: URL
    /// A download that doesn't match is deleted, never installed.
    let sha256: String
    /// Rough estimate only — used to size the progress bar before the server's real
    /// Content-Length is known. Never used to validate a completed file; that check
    /// is against the size the server actually advertised for that specific download.
    let estimatedByteCount: Int64
    /// A truncated/corrupt file will be nowhere close to this; an intact file clears it.
    let minimumSaneByteCount: Int64
    /// Prefix of the UserDefaults keys (verified size, resume progress).
    let defaultsPrefix: String
    /// In Application Support, never in the model directory: the stale-file cleanup deletes
    /// anything there that isn't a model.
    let resumeDataFileName: String
    let temporaryFilePrefix: String
    let excludedFromBackup: Bool
    /// Gemma only: clears old model files and notices when an update swapped the model.
    let tracksModelUpgrades: Bool
    let destination: @Sendable () throws -> URL

    /// Gemma 3 1B. Our own copy (Cloudflare R2, immutable cache header) of
    /// bartowski/google_gemma-3-1b-it-GGUF `google_gemma-3-1b-it-Q4_K_M.gguf` at commit 116f762,
    /// byte for byte (806,058,496 bytes). Never put different bytes at this URL: a new file gets a
    /// new path and a new hash. The identifier, keys and resume file are the ones 3.1.0 used, so a
    /// download paused or running before an update carries on.
    static let gemma = ModelDownloadSpec(
        sessionIdentifier: "com.lokesh.mirror.modelDownload",
        sourceURL: URL(string: "https://models.mirrornotes.org/gemma3/google_gemma-3-1b-it-Q4_K_M.gguf")!,
        sha256: "12bf0fff8815d5f73a3c9b586bd8fee8e7b248c935de70dec367679873d0f29d",
        estimatedByteCount: 806_058_496,
        minimumSaneByteCount: 400_000_000,
        defaultsPrefix: "mirror.modelDownload",
        resumeDataFileName: "ModelDownload.resumedata",
        temporaryFilePrefix: "gemma-3-1b-it-Q4_K_M",
        excludedFromBackup: false,
        tracksModelUpgrades: true,
        destination: { try LocalLLMService.preferredModelURL() }
    )

    /// Ask's search model (EmbeddingGemma 300M), see `SemanticSearchService`. Downloads only after
    /// the user agrees; on any network, like Gemma (3.1.0 waited for Wi-Fi and never paused).
    static let searchModel = ModelDownloadSpec(
        sessionIdentifier: "com.lokesh.mirror.searchModelDownload",
        sourceURL: SemanticSearchService.modelURL,
        sha256: SemanticSearchService.modelSHA256,
        estimatedByteCount: SemanticSearchService.modelByteCount,
        minimumSaneByteCount: 300_000_000,
        defaultsPrefix: "mirror.searchModelDownload",
        resumeDataFileName: "SearchModelDownload.resumedata",
        temporaryFilePrefix: "embeddinggemma",
        excludedFromBackup: true,
        tracksModelUpgrades: false,
        destination: { try SemanticSearchService.modelFileURL() }
    )
}

/// Downloads a model from models.mirrornotes.org into Application Support on demand, with
/// pause and resume, instead of shipping it inside the app bundle. One instance per model:
/// `shared` is Gemma 3 1B (the ~800MB model was bundled in the IPA once; that was a hard bounce
/// before anyone opened the app), `searchModel` is Ask's optional search model.
@Observable
@MainActor
final class ModelDownloadManager: NSObject {
    static let shared = ModelDownloadManager(spec: .gemma)
    static let searchModel = ModelDownloadManager(spec: .searchModel)

    /// The manager whose background session has this identifier (AppDelegate).
    static func manager(forSessionIdentifier identifier: String) -> ModelDownloadManager? {
        switch identifier {
        case ModelDownloadSpec.gemma.sessionIdentifier: return shared
        case ModelDownloadSpec.searchModel.sessionIdentifier: return searchModel
        default: return nil
        }
    }

    nonisolated let spec: ModelDownloadSpec

    /// Set by AppDelegate when iOS wakes the app to hand back a finished background
    /// transfer — must be called once urlSessionDidFinishEvents fires, or the OS
    /// won't grant background time for the next download's completion event.
    var backgroundCompletionHandler: (() -> Void)?

    private var verifiedByteCountKey: String { "\(spec.defaultsPrefix).verifiedByteCount" }
    /// Tracks which model file the app last successfully installed, so a code-side
    /// model swap (new modelFileName shipped in an app update) can be told apart
    /// from a first-ever install.
    private static let lastInstalledModelFileNameKey = "mirror.modelDownload.lastInstalledModelFileName"

    private(set) var state: ModelDownloadState = .notStarted {
        didSet { updateScreenAwake() }
    }
    /// True when this launch detected a different modelFileName than the one last
    /// installed — i.e. the app shipped a new/updated LLM and the old file was
    /// cleared out. Stays true (across relaunches) until a fresh download completes,
    /// so the prompt to redownload isn't a one-time flash the user can miss.
    private(set) var modelWasUpgraded = false

    private var session: URLSession!
    /// iPhone/iPad: an ordinary session, used while the app is on screen. iOS ran the background
    /// session's transfer at about 0.15 MB/s over the internet on an iPhone 14 Pro (two servers,
    /// 2026-12-15: about 90 minutes for Gemma), and the same file at 11–13 MB/s through an
    /// ordinary session. The transfer moves to the background session, with its resume data,
    /// when the app leaves the screen and back when it returns (`moveTransfer`).
    private var frontSession: URLSession?
    /// Which session `task` belongs to. Task identifiers are unique per session only.
    private var taskIsInFront = false
    /// The current task has received bytes. The screen is held awake only then: a task started
    /// with no connection waits for one (up to a day) and must not keep the phone from locking.
    private var taskHasBytes = false
    /// A move between the two sessions is waiting for the old task's resume data.
    private var moveInFlight = false
    private var moveGeneration = 0
    private var task: URLSessionDownloadTask?
    /// Where a paused or failed transfer can pick up again. Also kept on disk
    /// (`resumeDataURL`), so a pause survives the app being quit.
    private var resumeData: Data?
    /// Last progress shown, so Pause and Resume don't jump the bar back to 0.
    private var lastBytesWritten: Int64 = 0
    private var lastBytesExpected: Int64
    /// Pause shows at once, but the background session hands back the resume data a
    /// moment later. A Resume tapped in between waits for it instead of starting at 0.
    private var pauseInFlight = false
    private var resumeAfterPause = false
    private var resumeBytesWrittenKey: String { "\(spec.defaultsPrefix).resumeBytesWritten" }
    private var resumeBytesExpectedKey: String { "\(spec.defaultsPrefix).resumeBytesExpected" }

    private init(spec: ModelDownloadSpec) {
        self.spec = spec
        lastBytesExpected = spec.estimatedByteCount
        super.init()
        // A background session: iOS keeps the transfer running while the app is in the
        // background, suspended or the phone is locked. No network limits: like any download
        // the user starts, it runs on Wi-Fi or cellular.
        let config = URLSessionConfiguration.background(withIdentifier: spec.sessionIdentifier)
        // The user explicitly tapped Download — start now rather than iOS deferring
        // it to whenever it judges conditions "optimal" (Wi-Fi + charging, etc.).
        config.isDiscretionary = false
        // Wake/relaunch the app when the transfer finishes even if it isn't running.
        config.sessionSendsLaunchEvents = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        #if os(iOS)
        let front = URLSessionConfiguration.default
        front.waitsForConnectivity = true
        front.timeoutIntervalForResource = 24 * 60 * 60
        front.urlCache = nil
        frontSession = URLSession(configuration: front, delegate: self, delegateQueue: nil)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.moveTransfer() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.moveTransfer() }
        }
        #endif

        let currentFileName = Self.currentModelFileName
        let lastInstalled = UserDefaults.standard.string(forKey: Self.lastInstalledModelFileNameKey)
        if spec.tracksModelUpgrades {
            modelWasUpgraded = lastInstalled != nil && lastInstalled != currentFileName
            Self.removeStaleModelFiles(keeping: currentFileName)
        }

        if (try? Self.installedFileExists(spec)) == true {
            state = .installed
            // Backfill for installs that predate this tracking key (e.g. already
            // installed before this app update) — otherwise a future model swap
            // would look like a first-ever install instead of an upgrade.
            if spec.tracksModelUpgrades, lastInstalled == nil {
                UserDefaults.standard.set(currentFileName, forKey: Self.lastInstalledModelFileNameKey)
            }
            clearStoredResumeData()
        } else if let data = storedResumeData() {
            resumeData = data
            lastBytesWritten = (UserDefaults.standard.object(forKey: resumeBytesWrittenKey) as? Int64) ?? 0
            lastBytesExpected = (UserDefaults.standard.object(forKey: resumeBytesExpectedKey) as? Int64) ?? spec.estimatedByteCount
            state = .paused(resumable: true, bytesWritten: lastBytesWritten, bytesExpected: lastBytesExpected)
        }
        // A transfer from before the app was quit keeps running in the background
        // session. Adopt it, or tapping Download would start a second one from 0.
        session.getAllTasks { tasks in
            guard let running = tasks.compactMap({ $0 as? URLSessionDownloadTask }).first(where: { $0.state == .running })
            else { return }
            Task { @MainActor in self.adopt(running) }
        }
    }

    private func adopt(_ running: URLSessionDownloadTask) {
        guard task == nil, !moveInFlight, !isReady else { return }
        task = running
        taskIsInFront = false
        resumeData = nil
        clearStoredResumeData()
        let expected = running.countOfBytesExpectedToReceive > 0 ? running.countOfBytesExpectedToReceive : lastBytesExpected
        let written = max(running.countOfBytesReceived, lastBytesWritten)
        showProgress(written: written, expected: expected)
        moveTransfer()
    }

    /// True when a new transfer should use the ordinary session: iPhone/iPad with the app on screen.
    private var wantsFrontSession: Bool {
        #if os(iOS)
        return frontSession != nil && UIApplication.shared.applicationState != .background
        #else
        return false
        #endif
    }

    /// Starts a transfer, from `resumeData` when there is some, in the session that fits where
    /// the app is now.
    private func beginTask(resumeData: Data?) {
        let inFront = wantsFrontSession
        let chosen: URLSession = inFront ? (frontSession ?? session) : session
        let new = resumeData.map { chosen.downloadTask(withResumeData: $0) } ?? chosen.downloadTask(with: spec.sourceURL)
        task = new
        taskIsInFront = inFront
        taskHasBytes = false
        new.resume()
        updateScreenAwake()
    }

    /// Managers that are holding the screen awake for a transfer in the ordinary session.
    private static var screenAwakeHolders: Set<String> = []

    /// iPhone/iPad: the screen stays awake while a transfer runs in the ordinary session.
    /// Auto-Lock (30 s by default) would send the app to the background, and the rest of the
    /// download to the slow background session. Only this flag's own holders clear it.
    private func updateScreenAwake() {
        #if os(iOS)
        var hold = false
        if taskIsInFront, taskHasBytes, task != nil, !moveInFlight, case .downloading = state { hold = true }
        let id = spec.sessionIdentifier
        guard hold != Self.screenAwakeHolders.contains(id) else { return }
        if hold { Self.screenAwakeHolders.insert(id) } else { Self.screenAwakeHolders.remove(id) }
        UIApplication.shared.isIdleTimerDisabled = !Self.screenAwakeHolders.isEmpty
        #endif
    }

    /// Moves a running transfer to the other session when the app leaves or returns to the
    /// screen. The old task is cancelled for its resume data and the new one continues from
    /// there; with no resume data it starts over.
    private func moveTransfer() {
        #if os(iOS)
        guard let moving = task, !moveInFlight, !pauseInFlight, taskIsInFront != wantsFrontSession,
              case .downloading = state else { return }
        moveInFlight = true
        updateScreenAwake()
        moveGeneration += 1
        let generation = moveGeneration
        // Time to get the resume data and start the other task after the app left the screen.
        let backgroundTime = MoveBackgroundTime()
        backgroundTime.begin()
        moving.cancel { [weak self] data in
            Task { @MainActor in
                defer { backgroundTime.end() }
                guard let self, self.moveInFlight, generation == self.moveGeneration else { return }
                self.moveInFlight = false
                if self.pauseInFlight {
                    // Pause was tapped during the move: finish as a pause.
                    self.pauseInFlight = false
                    self.storeResumeData(data)
                    self.state = .paused(resumable: data != nil, bytesWritten: self.lastBytesWritten, bytesExpected: self.lastBytesExpected)
                    if self.resumeAfterPause {
                        self.resumeAfterPause = false
                        self.resumeDownload()
                    }
                    return
                }
                guard case .downloading = self.state else { return }
                if data == nil { self.showProgress(written: 0, expected: self.lastBytesExpected) }
                self.beginTask(resumeData: data)
                // The app may have left or come back again while this was waiting.
                self.moveTransfer()
            }
        }
        #endif
    }

    /// Not in the model directory: `removeStaleModelFiles` deletes everything else there.
    private func resumeDataURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(spec.resumeDataFileName)
    }

    private func storedResumeData() -> Data? {
        guard let url = try? resumeDataURL() else { return nil }
        return try? Data(contentsOf: url)
    }

    private func storeResumeData(_ data: Data?) {
        resumeData = data
        guard let data else {
            clearStoredResumeData()
            return
        }
        if let url = try? resumeDataURL() {
            try? data.write(to: url, options: .atomic)
        }
        UserDefaults.standard.set(lastBytesWritten, forKey: resumeBytesWrittenKey)
        UserDefaults.standard.set(lastBytesExpected, forKey: resumeBytesExpectedKey)
    }

    private func clearStoredResumeData() {
        if let url = try? resumeDataURL() {
            try? FileManager.default.removeItem(at: url)
        }
        UserDefaults.standard.removeObject(forKey: resumeBytesWrittenKey)
        UserDefaults.standard.removeObject(forKey: resumeBytesExpectedKey)
    }

    private func showProgress(written: Int64, expected: Int64) {
        lastBytesWritten = written
        lastBytesExpected = expected
        let progress = expected > 0 ? Double(written) / Double(expected) : 0
        state = .downloading(progress: progress, bytesWritten: written, bytesExpected: expected)
    }

    private nonisolated static var currentModelFileName: String {
        "\(LocalLLMService.modelFileName).\(LocalLLMService.modelExtension)"
    }

    /// Deletes any leftover model file from a previous LocalLLMService.modelFileName
    /// (an app update that swapped in a different/newer LLM) so it doesn't sit on
    /// disk forever — a stale file never matches the new preferredModelURL(), so it
    /// would otherwise never get cleaned up.
    ///
    /// Every model file the app owns lives in this directory and must be in `keptFileNames`:
    /// 3.1.0 kept only Gemma's, so each launch deleted Ask's search model (EmbeddingGemma) and
    /// it downloaded again.
    nonisolated static func removeStaleModelFiles(keeping currentFileName: String, in directory: URL? = nil) {
        guard let directory = directory ?? (try? LocalLLMService.modelDirectory()),
              let contents = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        let keptFileNames: Set<String> = [currentFileName, SemanticSearchService.modelFileName]
        for file in contents where !keptFileNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Gemma is installed.
    static func installedModelExists() throws -> Bool {
        try installedFileExists(.gemma)
    }

    nonisolated static func installedFileExists(_ spec: ModelDownloadSpec) throws -> Bool {
        let url = try spec.destination()
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        // If we downloaded this file ourselves, hold it to the exact size the server
        // reported at the time — catches silent truncation on disk. A file that
        // arrived some other way (manual sideload, restored backup, a 3.1.0 search
        // model download) just needs to clear the sanity floor.
        let verified = UserDefaults.standard.object(forKey: "\(spec.defaultsPrefix).verifiedByteCount") as? Int64
        if let verified {
            return size == verified
        }
        return size >= spec.minimumSaneByteCount
    }

    var isReady: Bool {
        if case .installed = state { return true }
        return false
    }

    @MainActor
    func startDownload() {
        switch state {
        case .downloading, .verifying:
            return
        default:
            break
        }
        storeResumeData(nil)
        showProgress(written: 0, expected: spec.estimatedByteCount)
        beginTask(resumeData: nil)
    }

    @MainActor
    func pauseDownload() {
        guard let pausing = task else { return }
        task = nil
        state = .paused(resumable: true, bytesWritten: lastBytesWritten, bytesExpected: lastBytesExpected)
        pauseInFlight = true
        // Already being cancelled for a move between sessions: that hands the resume data to the pause.
        if moveInFlight { return }
        pausing.cancel { [weak self] data in
            guard let self else { return }
            Task { @MainActor in
                guard self.pauseInFlight else { return }
                self.pauseInFlight = false
                self.storeResumeData(data)
                self.state = .paused(resumable: data != nil, bytesWritten: self.lastBytesWritten, bytesExpected: self.lastBytesExpected)
                if self.resumeAfterPause {
                    self.resumeAfterPause = false
                    self.resumeDownload()
                }
            }
        }
    }

    /// Resume, and Try Again after a network error: continues from the saved byte
    /// offset when there is one, else starts over.
    @MainActor
    func resumeDownload() {
        switch state {
        case .downloading, .verifying:
            return
        default:
            break
        }
        if pauseInFlight {
            resumeAfterPause = true
            return
        }
        guard let resumeData else {
            startDownload()
            return
        }
        showProgress(written: lastBytesWritten, expected: lastBytesExpected)
        let data = resumeData
        storeResumeData(nil)
        beginTask(resumeData: data)
    }

    /// Starts, or retries after a failure, without overriding the user: a paused download stays
    /// paused, and a running or installed one is left alone. Ask calls this on every question.
    @MainActor
    func startIfIdle() {
        switch state {
        case .notStarted: startDownload()
        case .failed: resumeDownload()
        case .paused, .downloading, .verifying, .installed: break
        }
    }

    /// Deletes the installed model and any partial download (Settings > Remove).
    @MainActor
    func removeInstalledModel() {
        cancelDownload()
        if let url = try? spec.destination() {
            try? FileManager.default.removeItem(at: url)
        }
        UserDefaults.standard.removeObject(forKey: verifiedByteCountKey)
    }

    #if DEBUG
    /// Removes the installed model and resets state, so the download flow can be
    /// re-tested from the "AI model needed" card without reinstalling the app.
    @MainActor
    func deleteInstalledModelForTesting() {
        moveInFlight = false
        task?.cancel()
        task = nil
        storeResumeData(nil)
        if let url = try? spec.destination() {
            try? FileManager.default.removeItem(at: url)
        }
        state = .notStarted
    }
    #endif

    @MainActor
    func cancelDownload() {
        pauseInFlight = false
        resumeAfterPause = false
        moveInFlight = false
        task?.cancel()
        task = nil
        storeResumeData(nil)
        state = .notStarted
    }

    @MainActor
    private func finishInstalling(from tempURL: URL, serverExpectedByteCount: Int64, sha256: String?) {
        guard sha256 == spec.sha256 else {
            try? FileManager.default.removeItem(at: tempURL)
            storeResumeData(nil)
            state = .failed(String(localized: "Downloaded model didn't match its fingerprint. Please try again."))
            return
        }
        do {
            var destination = try spec.destination()
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: tempURL, to: destination)
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
            // Trust the server's own Content-Length for this download over any
            // hardcoded figure — it's correct even if the hosted file changes.
            // Fall back to the sanity floor only if the server didn't report a length.
            let expected = serverExpectedByteCount > 0 ? serverExpectedByteCount : spec.minimumSaneByteCount
            guard size >= expected else {
                try? FileManager.default.removeItem(at: destination)
                state = .failed(String(localized: "Downloaded file was incomplete (\(size) of \(expected) bytes). Please try again."))
                return
            }
            if spec.excludedFromBackup {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? destination.setResourceValues(values)
            }
            if serverExpectedByteCount > 0 {
                UserDefaults.standard.set(serverExpectedByteCount, forKey: verifiedByteCountKey)
            }
            if spec.tracksModelUpgrades {
                UserDefaults.standard.set(Self.currentModelFileName, forKey: Self.lastInstalledModelFileNameKey)
                modelWasUpgraded = false
            }
            // A move between sessions may have started another task as this one finished.
            task?.cancel()
            task = nil
            moveInFlight = false
            storeResumeData(nil)
            state = .installed
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

extension ModelDownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        var written = totalBytesWritten
        var expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : spec.estimatedByteCount
        // A resumed transfer (HTTP 206) may count only the remaining range. If the
        // expected bytes are fewer than the whole file, add back what was already on disk.
        if let total = Self.contentRangeTotal(of: downloadTask), totalBytesExpectedToWrite > 0, totalBytesExpectedToWrite < total {
            written += total - totalBytesExpectedToWrite
            expected = total
        }
        let id = ObjectIdentifier(downloadTask)
        Task { @MainActor in
            // Late callbacks from a task that was just paused must not flip the card back to downloading.
            // The task itself, not its identifier: the two sessions number their tasks separately.
            guard let current = self.task, ObjectIdentifier(current) == id, !self.moveInFlight else { return }
            self.taskHasBytes = true
            self.showProgress(written: written, expected: expected)
            // Bytes are arriving in the background session while the app is on screen (after a
            // network drop): back to the ordinary session.
            if !self.taskIsInFront { self.moveTransfer() }
        }
    }

    #if DEBUG
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        print("[ModelDownload] resumed at offset \(fileOffset) of \(expectedTotalBytes)")
    }
    #endif

    /// The whole file's size from a 206's `Content-Range: bytes start-end/total`.
    private nonisolated static func contentRangeTotal(of task: URLSessionTask) -> Int64? {
        guard let contentRange = (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
              let totalString = contentRange.split(separator: "/").last
        else { return nil }
        return Int64(totalString)
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The delegate must move the file synchronously before this method returns —
        // the system deletes whatever's at `location` immediately after we return.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(spec.temporaryFilePrefix)-\(UUID().uuidString)")
            .appendingPathExtension("gguf")
        // The authoritative total file size, not a hardcoded guess. For a plain GET,
        // countOfBytesExpectedToReceive already is the full size. But a resumed
        // download is a ranged request (HTTP 206) — there, countOfBytesExpectedToReceive
        // is only the *remaining* bytes for that range, not the whole file, so it must
        // come from the Content-Range response header ("bytes start-end/total") instead.
        let serverExpectedByteCount = Self.contentRangeTotal(of: downloadTask) ?? downloadTask.countOfBytesExpectedToReceive
        do {
            try FileManager.default.moveItem(at: location, to: tempURL)
        } catch {
            Task { @MainActor in
                self.state = .failed(String(localized: "Couldn't save downloaded model: \(error.localizedDescription)"))
            }
            return
        }
        Task { @MainActor in self.state = .verifying }
        // Hashing hundreds of MB takes seconds, so it runs here on the delegate queue, not the main actor.
        let sha256 = try? SemanticSearchService.sha256(of: tempURL)
        Task { @MainActor in
            self.finishInstalling(from: tempURL, serverExpectedByteCount: serverExpectedByteCount, sha256: sha256)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        // A dropped connection hands back where it got to, so Try Again can continue from there.
        let data = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let id = ObjectIdentifier(task)
        Task { @MainActor in
            guard !self.moveInFlight, self.task.map({ ObjectIdentifier($0) == id }) ?? true else { return }
            // The ordinary session gives up when the connection drops. The background session
            // waits for the network by itself, so the transfer carries on there instead of
            // stopping at Try Again; it moves back the next time the app comes to the front.
            if let current = self.task, ObjectIdentifier(current) == id, self.taskIsInFront,
               case .downloading = self.state, nsError.domain == NSURLErrorDomain {
                let resumed = data.map { self.session.downloadTask(withResumeData: $0) } ?? self.session.downloadTask(with: self.spec.sourceURL)
                if data == nil { self.showProgress(written: 0, expected: self.lastBytesExpected) }
                self.task = resumed
                self.taskIsInFront = false
                self.taskHasBytes = false
                resumed.resume()
                self.updateScreenAwake()
                return
            }
            self.task = nil
            self.storeResumeData(data)
            self.state = .failed(nsError.localizedDescription)
        }
    }

    /// iOS calls this once all queued delegate callbacks for a background session
    /// have been delivered — the completion handler AppDelegate stashed must be
    /// called here, on the main thread, or the app won't get background time for
    /// the next transfer's completion event.
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            self.backgroundCompletionHandler?()
            self.backgroundCompletionHandler = nil
        }
    }
}

#if os(iOS)
/// Background time for one move between the two download sessions; ended once.
@MainActor
private final class MoveBackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "ModelDownloadMove") { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
