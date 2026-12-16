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

    func isModelCached(_ modelID: String) -> Bool {
        let folder = "models--" + modelID.replacingOccurrences(of: "/", with: "--")
        let hub = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub")
            .appendingPathComponent(folder)
            .appendingPathComponent("snapshots")
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: hub.path) else { return false }
        return !items.isEmpty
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

    func loadModel(modelID: String, hfMirror: String = "") async throws {
        try await ensureEnvironment()
        try await ensureProcessRunning(hfMirror: hfMirror)
        await setState(.loading(isModelCached(modelID) ? "正在加载本地模型…" : "首次使用，正在下载并加载模型…"))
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
        try await ensureEnvironment()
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

        let needsLoad = ioQueue.sync { self.loadedModel != s.localASRModel }
        if needsLoad {
            await setState(.loading(isModelCached(s.localASRModel) ? "正在加载本地模型…" : "首次使用，正在下载模型权重…"))
        }

        var cmd: [String: Any] = [
            "cmd": "transcribe",
            "path": targetURL.path,
            "model": s.localASRModel,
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
        ioQueue.sync { self.loadedModel = s.localASRModel }
        await MainActor.run {
            self.lastElapsed = elapsed
            self.lastDroppedBystanderSegments = dropped
            self.state = .ready(model: s.localASRModel)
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

            var env = ProcessInfo.processInfo.environment
            // 清理可能失效的临时代理证书环境变量，避免 httpx/ssl 报 [Errno 2] No such file or directory
            for certKey in ["SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "SSL_CERT_DIR", "PIP_CERT"] {
                if let p = env[certKey], !FileManager.default.fileExists(atPath: p) {
                    env.removeValue(forKey: certKey)
                }
            }
            env["HF_HUB_DISABLE_XET"] = "1"
            env["TOKENIZERS_PARALLELISM"] = "false"
            env["PYTHONUNBUFFERED"] = "1"
            if !trimmedMirror.isEmpty {
                env["HF_ENDPOINT"] = trimmedMirror
            }
            p.environment = env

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
