import Foundation
import CryptoKit

/// 本地 Cohere Transcribe 2 Nano (MLX) 常驻推理进程管理器。
/// 通过 stdin/stdout JSON-Lines 协议与 `local_asr.py` 通信：
/// - 模型常驻内存（约 0.7GB），单次转写延迟约 0.1~0.2s
/// - 支持自动环境检测、一键 uv 初始化、模型预热、切换模型、卸载释放内存、退出时自动清理子进程
final class LocalASR: ObservableObject, @unchecked Sendable {
    static let shared = LocalASR()

    enum EngineState: Equatable {
        case uninitialized
        case installing(String)
        case stopped
        case loading(String)
        case ready(model: String)
        case error(String)

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }

        var displayText: String {
            switch self {
            case .uninitialized: return "本地运行环境尚未初始化"
            case .installing(let msg): return msg
            case .stopped: return "未加载（首次转写时自动加载）"
            case .loading(let msg): return msg
            case .ready(let m): return "已就绪 · \(LocalASR.shortName(for: m))"
            case .error(let msg): return "异常：\(msg)"
            }
        }
    }

    static let modelOptions: [(id: String, title: String, size: String)] = [
        ("mlx-community/cohere-transcribe-2.0-nano-8bit", "Cohere Transcribe 2 Nano (8-bit · 推荐)", "约 565 MB · 450M 参数"),
        ("mlx-community/cohere-transcribe-2.0-nano-bf16", "Cohere Transcribe 2 Nano (BF16 原精度)", "约 900 MB · 450M 参数"),
        ("mlx-community/cohere-transcribe-2.0-8bit", "Cohere Transcribe 2 (2B 8-bit · 更高精度)", "约 2.3 GB · 2B 参数"),
    ]

    static func shortName(for modelID: String) -> String {
        if let found = modelOptions.first(where: { $0.id == modelID }) {
            return found.title
        }
        return modelID.split(separator: "/").last.map(String.init) ?? modelID
    }

    @Published private(set) var state: EngineState = .stopped
    @Published private(set) var lastElapsed: Double? = nil
    @Published private(set) var lastDroppedBystanderSegments: Int = 0

    private let ioQueue = DispatchQueue(label: "local.clay.shuoxie.localasr")
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var loadedModel: String = ""
    private var activeMirror: String = ""
    private var setupTask: Task<Void, Error>?

    private init() {
        refreshEnvironmentState()
    }

    var venvPythonURL: URL {
        AppState.shared.localVenvDir.appendingPathComponent("bin/python")
    }

    var isEnvironmentReady: Bool {
        FileManager.default.isExecutableFile(atPath: venvPythonURL.path)
    }

    /// 权重全部下完才算已下载，下到一半不算
    func isModelCached(_ modelID: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if modelID.hasPrefix("/"), fm.fileExists(atPath: modelID, isDirectory: &isDir) { return isDir.boolValue }
        let root = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub/models--" + modelID.replacingOccurrences(of: "/", with: "--") + "/snapshots")
        for snap in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard fm.fileExists(atPath: snap.appendingPathComponent("config.json").path) else { continue }
            if let d = try? Data(contentsOf: snap.appendingPathComponent("model.safetensors.index.json")),
               let map = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["weight_map"] as? [String: String] {
                let files = Set(map.values)
                if !files.isEmpty, files.allSatisfy({ fm.fileExists(atPath: snap.appendingPathComponent($0).path) }) { return true }
            } else if let names = try? fm.contentsOfDirectory(atPath: snap.path),
                      names.contains(where: { $0.hasSuffix(".safetensors") && fm.fileExists(atPath: snap.appendingPathComponent($0).path) }) {
                return true
            }
        }
        return false
    }

    // MARK: 后台下载

    struct Download: Equatable { var model: String; var percent: Int; var error: String? }
    @Published private(set) var download: Download?
    /// 新模型下好并换上以后通知一声
    var onModelSwitched: ((String) -> Void)?
    @MainActor private var downloadTask: Task<Bool, Never>?
    @MainActor private var downloadProcess: Process?

    /// 现在能用的模型：选中的还没下完，就先用已有的（优先正在用的那个）
    private func usableModel(_ wanted: String) -> String? {
        if isModelCached(wanted) { return wanted }
        let current = ioQueue.sync { loadedModel }
        if !current.isEmpty, isModelCached(current) { return current }
        return Self.modelOptions.map(\.id).first(where: isModelCached)
    }

    /// 开一个单独的进程下载，不占用识别进程。重复调用会接上正在进行的那次
    @MainActor @discardableResult
    private func startDownload(_ model: String, hfMirror: String) -> Task<Bool, Never> {
        if let t = downloadTask {
            if download?.model == model { return t }
            downloadProcess?.terminate()  // 换了别的模型，停掉旧的
        }
        download = Download(model: model, percent: 0)
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            let ok = await self.runDownload(model, hfMirror: hfMirror)
            guard self.download?.model == model else { return false }  // 中途换了目标
            self.downloadTask = nil
            self.downloadProcess = nil
            guard ok else { return false }
            self.download = nil
            let s = AppState.shared.settings
            if s.asrBackend == .local, s.localASRModel == model {
                let had = self.ioQueue.sync { self.loadedModel }
                try? await self.loadModel(modelID: model, hfMirror: s.hfMirror)
                if !had.isEmpty, had != model { self.onModelSwitched?(Self.shortName(for: model)) }
            }
            return true
        }
        downloadTask = task
        return task
    }

    @MainActor private func runDownload(_ model: String, hfMirror: String) async -> Bool {
        guard let script = try? scriptURL() else { return false }
        let p = Process()
        p.executableURL = venvPythonURL
        p.arguments = ["-u", script.path, "--download", model]
        p.environment = workerEnvironment(hfMirror: hfMirror)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        downloadProcess = p
        var ok = false
        do {
            for try await line in out.fileHandleForReading.bytes.lines {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], download?.model == model else { continue }
                if let pct = o["percent"] as? Int { download?.percent = pct }
                if o["event"] as? String == "done" {
                    ok = o["ok"] as? Bool ?? false
                    if !ok { download?.error = o["error"] as? String ?? "" }
                }
            }
        } catch {}
        if !ok, download?.model == model, download?.error == nil { download?.error = "下载中断" }
        return ok
    }

    /// 给出这次该用的模型：一个都没有时才等下载
    private func prepareModel(_ wanted: String, hfMirror: String) async throws -> String {
        if let use = usableModel(wanted) {
            if use != wanted, await download?.error == nil { _ = await startDownload(wanted, hfMirror: hfMirror) }
            return use
        }
        await setState(.loading("第一次使用，正在下载模型…"))
        guard await startDownload(wanted, hfMirror: hfMirror).value else {
            let msg = "模型下载失败：\(await download?.error ?? "请检查网络后重试")"
            await setState(.error(msg))
            throw ServiceError(message: msg)
        }
        return wanted
    }

    @MainActor func retryDownload() {
        guard let d = download, d.error != nil else { return }
        downloadTask = nil
        download = nil
        startDownload(d.model, hfMirror: AppState.shared.settings.hfMirror)
    }

    func refreshEnvironmentState() {
        let envOK = isEnvironmentReady
        DispatchQueue.main.async {
            if !envOK {
                self.state = .uninitialized
            } else if case .uninitialized = self.state {
                self.state = .stopped
            }
        }
    }

    private func scriptURL() throws -> URL {
        if let bundled = Bundle.main.url(forResource: "local_asr", withExtension: "py") {
            return bundled
        }
        // 开发模式（swift run）兜底路径
        let fm = FileManager.default
        let candidates = [
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/local_asr.py"),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Resources/local_asr.py"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects/shuoxie/Resources/local_asr.py"),
        ]
        for c in candidates where fm.fileExists(atPath: c.path) { return c }
        throw ServiceError(message: "找不到本地转写脚本 local_asr.py")
    }

    private func findUVExecutable() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/uv",
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv",
            "\(home)/.cargo/bin/uv",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) { return path }
        return nil
    }

    /// 自动安装本地 MLX-Audio Python 环境（若尚未安装）
    func ensureEnvironment() async throws {
        if isEnvironmentReady { return }
        if let existing = setupTask {
            try await existing.value
            return
        }
        let task = Task<Void, Error> {
            defer { self.setupTask = nil }
            guard let uv = self.findUVExecutable() else {
                let msg = "未找到 uv，请先在终端安装 uv（brew install uv）后重试"
                await self.setState(.error(msg))
                throw ServiceError(message: msg)
            }
            let venvPath = AppState.shared.localVenvDir.path
            await self.setState(.installing("正在创建本地 Python 3.12 环境…"))
            try await self.runShellCommand(uv, args: ["venv", "--python", "3.12", venvPath])
            await self.setState(.installing("正在安装 mlx-audio（首次约需 20~60 秒）…"))
            try await self.runShellCommand(
                uv,
                args: [
                    "pip", "install",
                    "--python", self.venvPythonURL.path,
                    // 固定在实测可用的提交，避免上游更新影响新安装
                    "mlx-audio @ git+https://github.com/Blaizzy/mlx-audio.git@1e3eb780dc1f35913170c174988257a244d13246",
                    "soundfile",
                ]
            )
            await self.setState(.stopped)
        }
        setupTask = task
        try await task.value
    }

    private static let voiceprintModels: [(file: String, url: String, sha256: String)] = [
        ("silero_vad.onnx",
         "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx",
         "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"),
        ("campplus_sv_zh_en.onnx",
         "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx",
         "53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b"),
    ]

    /// 首次录入声纹时自动补齐 sherpa-onnx 和两个模型（约 29 MB），已装好则直接返回
    private func ensureVoiceprintComponents(onProgress: @escaping @MainActor (String) -> Void) async throws {
        let fm = FileManager.default
        // 先装依赖再放模型：转写进程看到模型就会加载 sherpa-onnx，顺序反了会报错
        let libDir = AppState.shared.localVenvDir.appendingPathComponent("lib")
        let pythons = (try? fm.contentsOfDirectory(atPath: libDir.path)) ?? []
        let installed = pythons.contains {
            fm.fileExists(atPath: libDir.appendingPathComponent("\($0)/site-packages/sherpa_onnx").path)
        }
        if !installed {
            guard let uv = findUVExecutable() else {
                throw ServiceError(message: "未找到 uv，请先在终端安装 uv（brew install uv）后重试")
            }
            await onProgress("首次使用，正在安装声纹组件…")
            try await runShellCommand(uv, args: ["pip", "install", "--python", venvPythonURL.path, "sherpa-onnx"])
        }

        let modelsDir = AppState.shared.dir.appendingPathComponent("models")
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        for m in Self.voiceprintModels {
            let dest = modelsDir.appendingPathComponent(m.file)
            if fm.fileExists(atPath: dest.path) { continue }
            await onProgress("首次使用，正在下载声纹模型（共约 29 MB）…")
            let (tmp, resp) = try await URLSession.shared.download(from: URL(string: m.url)!)
            defer { try? fm.removeItem(at: tmp) }
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                throw ServiceError(message: "声纹模型下载失败，请检查能否访问 GitHub 后重试")
            }
            let digest = SHA256.hash(data: try Data(contentsOf: tmp)).map { String(format: "%02x", $0) }.joined()
            guard digest == m.sha256 else {
                throw ServiceError(message: "声纹模型校验不通过，请重试")
            }
            try fm.moveItem(at: tmp, to: dest)
        }
        await onProgress("")
    }

    private func runShellCommand(_ exe: String, args: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let errPipe = Pipe()
                p.standardError = errPipe
                p.standardOutput = Pipe()
                do {
                    try p.run()
                    p.waitUntilExit()
                    if p.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知错误"
                        cont.resume(throwing: ServiceError(message: "环境安装失败：\(errMsg.suffix(200))"))
                    }
                } catch {
                    cont.resume(throwing: ServiceError(message: "无法启动安装程序：\(error.localizedDescription)"))
                }
            }
        }
    }

    @MainActor
    private func setState(_ newState: EngineState) {
        self.state = newState
    }

    /// 应用启动时在后台预热本地模型，让第一次按 Fn 也能秒级出字
    func preloadIfNeeded() {
        let s = AppState.shared.settings
        guard s.asrBackend == .local else { return }
        guard isEnvironmentReady else {
            refreshEnvironmentState()
            return
        }
        Task {
            try? await loadModel(modelID: s.localASRModel, hfMirror: s.hfMirror)
        }
    }

    func loadModel(modelID wanted: String, hfMirror: String = "") async throws {
        try await ensureEnvironment()
        let modelID = try await prepareModel(wanted, hfMirror: hfMirror)
        try await ensureProcessRunning(hfMirror: hfMirror)
        await setState(.loading("正在加载本地模型…"))
        let resp = try await sendCommand([
            "cmd": "load",
            "model": modelID,
        ])
        guard (resp["ok"] as? Bool) == true else {
            let msg = resp["error"] as? String ?? "模型加载失败"
            await setState(.error(msg))
            throw ServiceError(message: msg)
        }
        ioQueue.sync { self.loadedModel = modelID }
        await setState(.ready(model: modelID))
    }

    func unloadModel() async {
        let running = ioQueue.sync { self.process?.isRunning == true }
        if running {
            _ = try? await sendCommand(["cmd": "unload"])
        }
        ioQueue.sync { self.loadedModel = "" }
        await setState(isEnvironmentReady ? .stopped : .uninitialized)
    }

    /// 录入用户专属声纹（传入 1 个或多个 WAV 文件路径，提取 CAM++ 192 维声纹并保存到 voiceprint.json）
    func enrollVoiceprint(wavURLs: [URL], hfMirror: String = "", onProgress: @escaping @MainActor (String) -> Void = { _ in }) async throws -> (segments: Int, seconds: Double) {
        try await ensureEnvironment()
        try await ensureVoiceprintComponents(onProgress: onProgress)
        try await ensureProcessRunning(hfMirror: hfMirror)
        let resp = try await sendCommand([
            "cmd": "enroll_voiceprint",
            "paths": wavURLs.map(\.path),
            "save_path": AppState.shared.voiceprintURL.path,
        ])
        guard (resp["ok"] as? Bool) == true else {
            let msg = resp["error"] as? String ?? "声纹录入失败"
            throw ServiceError(message: msg)
        }
        await MainActor.run {
            AppState.shared.refreshVoiceprintStatus()
            AppState.shared.settings.voiceprintEnabled = true
        }
        let segs = resp["segments"] as? Int ?? 0
        let secs = resp["speech_seconds"] as? Double ?? 0
        return (segs, secs)
    }

    /// 本地转写音频文件（若传入已有 wav 路径则直接复用，否则落临时文件；若已启用声纹过滤则自动滤除旁人讲话）
    func transcribe(wav: Data, fileURL: URL? = nil, settings s: Settings) async throws -> String {
        try await listen(wav: wav, fileURL: fileURL, settings: s).text
    }

    /// 识别后再核对一遍：读音像常用词、词典或屏幕上文字的地方，让模型对着同一段录音判断哪个更像。
    /// 几乎不花时间，也不需要别的模型。unsure 是差一点、要结合整句话才能定的
    func listen(wav: Data, fileURL: URL? = nil, settings s: Settings, screen: String = "") async throws -> Heard {
        let raw = try await recognize(wav: wav, fileURL: fileURL, settings: s)
        guard !raw.isEmpty, s.language == "zh" || s.language == "auto" else { return Heard(text: raw) }
        let words = await MainActor.run { AppState.shared.dictionary }
        var weight = HabitStore.shared.counts
        for w in words { weight[w.word, default: 0] += 20 }   // 自己加进词典的词，当常用词看
        let hints = HabitWords.hints(in: raw, habits: HabitStore.shared.counts, words: words, screen: screen)
        guard !hints.isEmpty,
              let r = try? await sendCommand(["cmd": "score", "items": hints.map { [$0.heard, $0.word] }]),
              let scores = r["scores"] as? [Double], scores.count == hints.count else { return Heard(text: raw) }
        var done = HabitWords.settle(raw, hints, scores, weight: weight)
        // 读音也像词典里的词（多半是人名）：以词典为准，不拿普通词去干扰
        done.unsure.removeAll { h in words.contains { $0.word != h.word && !words.contains { $0.word == h.word } && HabitWords.alike($0.word, h.heard) } }
        return Heard(text: done.text, unsure: done.unsure)
    }

    struct Heard { var text: String; var unsure: [HabitWords.Hint] = [] }

    private func recognize(wav: Data, fileURL: URL?, settings s: Settings) async throws -> String {
        try await ensureEnvironment()
        let model = try await prepareModel(s.localASRModel, hfMirror: s.hfMirror)
        try await ensureProcessRunning(hfMirror: s.hfMirror)

        let targetURL: URL
        let shouldCleanup: Bool
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            targetURL = fileURL
            shouldCleanup = false
        } else {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shuoxie-\(UUID().uuidString).wav")
            try wav.write(to: tmp)
            targetURL = tmp
            shouldCleanup = true
        }
        defer {
            if shouldCleanup { try? FileManager.default.removeItem(at: targetURL) }
        }

        let needsLoad = ioQueue.sync { self.loadedModel != model }
        if needsLoad {
            await setState(.loading("正在加载本地模型…"))
        }

        var cmd: [String: Any] = [
            "cmd": "transcribe",
            "path": targetURL.path,
            "model": model,
            "language": s.language,
            "transcript_mode": s.localTranscriptMode,
        ]
        if s.voiceprintEnabled && FileManager.default.fileExists(atPath: AppState.shared.voiceprintURL.path) {
            cmd["voiceprint_path"] = AppState.shared.voiceprintURL.path
            cmd["voiceprint_threshold"] = s.voiceprintThreshold
        }

        let resp = try await sendCommand(cmd)

        guard (resp["ok"] as? Bool) == true else {
            let msg = resp["error"] as? String ?? "本地转写失败"
            await setState(.error(msg))
            throw ServiceError(message: "本地转写失败：\(msg)")
        }

        let elapsed = resp["elapsed"] as? Double
        let dropped = resp["dropped_segments"] as? Int ?? 0
        ioQueue.sync { self.loadedModel = model }
        await MainActor.run {
            self.lastElapsed = elapsed
            self.lastDroppedBystanderSegments = dropped
            self.state = .ready(model: model)
        }
        let text = (resp["text"] as? String) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 退出应用或重建进程时调用
    func stop() {
        ioQueue.sync {
            if let h = stdinHandle {
                let quitLine = "{\"cmd\":\"quit\"}\n"
                if let d = quitLine.data(using: .utf8) { try? h.write(contentsOf: d) }
                try? h.close()
                stdinHandle = nil
            }
            if let p = process {
                if p.isRunning { p.terminate() }
                process = nil
            }
            loadedModel = ""
            stdoutBuffer.removeAll()
            let waiters = pending
            pending.removeAll()
            for (_, cont) in waiters {
                cont.resume(throwing: ServiceError(message: "本地转写服务已停止"))
            }
        }
        DispatchQueue.main.async {
            self.state = self.isEnvironmentReady ? .stopped : .uninitialized
        }
    }

    private func workerEnvironment(hfMirror: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // 清理可能失效的临时代理证书环境变量，避免 httpx/ssl 报 [Errno 2] No such file or directory
        for key in ["SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "SSL_CERT_DIR", "PIP_CERT"] {
            if let p = env[key], !FileManager.default.fileExists(atPath: p) { env.removeValue(forKey: key) }
        }
        env["HF_HUB_DISABLE_XET"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        env["PYTHONUNBUFFERED"] = "1"
        let mirror = hfMirror.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mirror.isEmpty { env["HF_ENDPOINT"] = mirror }
        return env
    }

    private func ensureProcessRunning(hfMirror: String) async throws {
        let trimmedMirror = hfMirror.trimmingCharacters(in: .whitespacesAndNewlines)
        let restartNeeded = ioQueue.sync { () -> Bool in
            guard let p = self.process, p.isRunning else { return true }
            return self.activeMirror != trimmedMirror
        }
        guard restartNeeded else { return }

        stop()
        let script = try scriptURL()
        let pythonPath = venvPythonURL.path

        try ioQueue.sync {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: pythonPath)
            p.arguments = ["-u", script.path]

            p.environment = workerEnvironment(hfMirror: trimmedMirror)

            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = errPipe

            outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard let self else { return }
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                self.ioQueue.async {
                    self.handleStdoutChunk(data)
                }
            }

            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                if let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NSLog("[LocalASR] %@", text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }

            p.terminationHandler = { [weak self] proc in
                guard let self else { return }
                self.ioQueue.async {
                    if self.process === proc {
                        self.process = nil
                        self.stdinHandle = nil
                        self.loadedModel = ""
                        let waiters = self.pending
                        self.pending.removeAll()
                        for (_, cont) in waiters {
                            cont.resume(throwing: ServiceError(message: "本地转写进程意外退出（状态码 \(proc.terminationStatus)）"))
                        }
                        DispatchQueue.main.async {
                            if case .ready = self.state { self.state = .stopped }
                            else if case .loading = self.state { self.state = .error("模型加载中断") }
                        }
                    }
                }
            }

            try p.run()
            self.process = p
            self.stdinHandle = inPipe.fileHandleForWriting
            self.activeMirror = trimmedMirror
            self.stdoutBuffer.removeAll()
        }
    }

    private func handleStdoutChunk(_ data: Data) {
        stdoutBuffer.append(data)
        while let nl = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer.subdata(in: 0..<nl)
            stdoutBuffer.removeSubrange(0...nl)
            guard !lineData.isEmpty,
                  let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else { continue }

            if let event = obj["event"] as? String, event == "status" {
                let st = obj["state"] as? String ?? ""
                let msg = obj["message"] as? String ?? ""
                let model = obj["model"] as? String ?? ""
                DispatchQueue.main.async {
                    switch st {
                    case "loading": self.state = .loading(msg.isEmpty ? "正在加载模型…" : msg)
                    case "ready": self.state = .ready(model: model)
                    case "stopped": self.state = .stopped
                    default: break
                    }
                }
                continue
            }

            if let id = obj["id"] as? String, let cont = pending.removeValue(forKey: id) {
                cont.resume(returning: obj)
            }
        }
    }

    private func sendCommand(_ payload: [String: Any]) async throws -> [String: Any] {
        let id = UUID().uuidString
        var req = payload
        req["id"] = id
        var data = try JSONSerialization.data(withJSONObject: req)
        data.append(0x0A)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                ioQueue.async {
                    guard let handle = self.stdinHandle, self.process?.isRunning == true else {
                        cont.resume(throwing: ServiceError(message: "本地转写进程未运行"))
                        return
                    }
                    self.pending[id] = cont
                    do {
                        try handle.write(contentsOf: data)
                    } catch {
                        self.pending.removeValue(forKey: id)
                        cont.resume(throwing: ServiceError(message: "无法发送请求到本地转写服务：\(error.localizedDescription)"))
                    }
                }
            }
        } onCancel: {
            ioQueue.async {
                if let cont = self.pending.removeValue(forKey: id) {
                    cont.resume(throwing: CancellationError())
                }
            }
        }
    }
}
