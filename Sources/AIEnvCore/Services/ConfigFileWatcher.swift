import CoreServices
import Foundation

public final class ConfigFileWatcher: @unchecked Sendable {
    private final class CallbackBox: @unchecked Sendable {
        let lock = NSLock()
        let queue: DispatchQueue
        let debounceSeconds: TimeInterval
        let onChange: @Sendable () -> Void
        var pendingWork: DispatchWorkItem?
        var isStopped = false

        init(
            queue: DispatchQueue,
            debounceSeconds: TimeInterval,
            onChange: @escaping @Sendable () -> Void
        ) {
            self.queue = queue
            self.debounceSeconds = debounceSeconds
            self.onChange = onChange
        }

        func scheduleTrigger() {
            lock.lock()
            defer { lock.unlock() }
            guard !isStopped else { return }
            pendingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stopped = self.isStopped
                self.lock.unlock()
                if !stopped {
                    self.onChange()
                }
            }
            pendingWork = work
            queue.asyncAfter(deadline: .now() + debounceSeconds, execute: work)
        }

        func cancel() {
            lock.lock()
            isStopped = true
            pendingWork?.cancel()
            pendingWork = nil
            lock.unlock()
        }
    }

    private let stateLock = NSLock()
    private var streamRef: FSEventStreamRef?
    private var callbackBox: CallbackBox?
    private var watchedPathsKey: [String] = []

    public init() {}

    deinit {
        stop()
    }

    public static func defaultWatchPaths(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        workspaceRoots: [String] = []
    ) -> [String] {
        let fm = FileManager.default
        let candidateRelatives = [
            ".claude",
            ".claude.json",
            ".codex",
            ".gemini",
            ".cursor",
            ".agents",
            ".codeium/windsurf",
            "Library/Application Support/Claude",
            "Library/Application Support/Cursor/User",
            "Library/Application Support/Code/User"
        ]

        var paths: [String] = []
        for rel in candidateRelatives {
            let url = homeDirectory.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) {
                paths.append(url.path)
            }
        }
        for root in workspaceRoots {
            let url = PathUtilities.expandTilde(root, homeDirectory: homeDirectory)
            if PathUtilities.isDirectory(at: url) {
                paths.append(url.path)
            }
        }
        return Array(Set(paths)).sorted()
    }

    public static func shouldIgnoreEvent(path: String) -> Bool {
        let lower = path.lowercased()
        let filename = URL(fileURLWithPath: path).lastPathComponent.lowercased()

        if filename == ".ds_store" || filename.hasSuffix(".swp") || filename.hasSuffix(".tmp") || filename.hasSuffix("~") {
            return true
        }

        let ignoredSegments = [
            "/.git/",
            "/node_modules/",
            "/.build/",
            "/deriveddata/",
            "/cache/",
            "/caches/",
            "/todos/",
            "/debug/",
            "/telemetry/",
            "/session-env/",
            "/file-history/",
            "/shell-snapshots/",
            "/.ai-env/",
            "/.venv/",
            "/__pycache__/"
        ]
        for seg in ignoredSegments where lower.contains(seg) {
            return true
        }
        return false
    }

    public func start(
        paths: [String],
        debounceSeconds: TimeInterval = 2.0,
        onChange: @escaping @Sendable () -> Void
    ) {
        let existingPaths = paths.filter { FileManager.default.fileExists(atPath: $0) }.sorted()

        stateLock.lock()
        if existingPaths == watchedPathsKey && streamRef != nil {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        stop()

        guard !existingPaths.isEmpty else { return }

        let queue = DispatchQueue(label: "io.github.ssauma.ai-env.fsevents", qos: .utility)
        let box = CallbackBox(queue: queue, debounceSeconds: debounceSeconds, onChange: onChange)
        let retainedBox = Unmanaged.passRetained(box)

        var context = FSEventStreamContext(
            version: 0,
            info: retainedBox.toOpaque(),
            retain: nil,
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<CallbackBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, _, _ in
            guard let clientInfo else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(clientInfo).takeUnretainedValue()
            guard let cfArray = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else {
                box.scheduleTrigger()
                return
            }

            let count = min(numEvents, cfArray.count)
            var hasRelevantPath = false
            for idx in 0..<count {
                if !ConfigFileWatcher.shouldIgnoreEvent(path: cfArray[idx]) {
                    hasRelevantPath = true
                    break
                }
            }
            if hasRelevantPath {
                box.scheduleTrigger()
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            existingPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.4,
            flags
        ) else {
            retainedBox.release()
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        if !FSEventStreamStart(stream) {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }

        stateLock.lock()
        self.streamRef = stream
        self.callbackBox = box
        self.watchedPathsKey = existingPaths
        stateLock.unlock()
    }

    public func stop() {
        stateLock.lock()
        let stream = streamRef
        let box = callbackBox
        streamRef = nil
        callbackBox = nil
        watchedPathsKey = []
        stateLock.unlock()

        box?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
