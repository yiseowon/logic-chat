import Darwin
import Foundation

@MainActor
final class CodexClient {
    struct Model: Identifiable, Sendable {
        let id: String
        let name: String
        let efforts: [String]
        let defaultEffort: String?
        let isDefault: Bool

        fileprivate init?(_ payload: [String: Any], configuredModel: String?) {
            guard let id = payload["model"] as? String, !id.isEmpty else { return nil }
            self.id = id
            name = payload["displayName"] as? String ?? id
            let options = payload["supportedReasoningEfforts"] as? [[String: Any]] ?? []
            efforts = options.compactMap { $0["reasoningEffort"] as? String }
            defaultEffort = payload["defaultReasoningEffort"] as? String
            isDefault = configuredModel.map { $0 == id } ?? (payload["isDefault"] as? Bool == true)
        }
    }

    private(set) var defaultModelID: String?
    private(set) var defaultEffort: String?
    private let instructions: String?
    private let executableURL: URL?
    private var connection: Connection?
    private var reader: Task<Void, Never>?
    private var threadID: String?
    private var active: ActiveTurn?
    private var settingsOverridden = false
    private var modelDefaultEfforts: [String: String] = [:]
    private var catalogueContinuation: CheckedContinuation<[Model], Error>?
    private var catalogue: [Model] = []
    private var catalogueCursors: Set<String> = []
    private var nextRequestID = 0
    private var requests: [Int: Request] = [:]

    init(instructions: String? = nil, executableURL: URL? = nil) {
        self.instructions = instructions
        self.executableURL = executableURL
    }

    func listModels() async throws -> [Model] {
        // Catalogue discovery has its own process so the chat can start independently.
        let discovery = CodexClient(executableURL: executableURL)
        let models = try await discovery.loadModels()
        cacheModelDefaults(models)
        if threadID == nil {
            defaultModelID = discovery.defaultModelID ?? models.first(where: \.isDefault)?.id
            defaultEffort = discovery.defaultEffort
        }
        if defaultEffort == nil { defaultEffort = defaultModelID.flatMap { modelDefaultEfforts[$0] } }
        return models
    }

    private func loadModels() async throws -> [Model] {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                catalogueContinuation = continuation
                do {
                    try initialize()
                } catch {
                    disconnect(error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.disconnect(CancellationError()) }
        }
    }

    func send(_ prompt: String, model: String? = nil, effort: String? = nil,
              onUpdate: @escaping (String) -> Void) async throws -> String {
        guard active == nil else { throw Failure.busy }
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let turn = ActiveTurn(id: id, prompt: prompt, model: model, effort: effort,
                                      onUpdate: onUpdate, continuation: continuation)
                active = turn
                do {
                    if threadID != nil {
                        try startTurn(turn)
                    } else {
                        try initialize()
                    }
                } catch {
                    disconnect(error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.active?.id == id { self?.cancel() }
            }
        }
    }

    func cancel() {
        guard let turn = active, !turn.cancelled else { return }
        turn.cancelled = true
        guard threadID != nil else {
            disconnect(CancellationError())
            return
        }
        do {
            try interruptIfReady(turn)
        } catch {
            disconnect(CancellationError())
        }
    }

    func reset() {
        disconnect(CancellationError())
    }

    private func initialize() throws {
        try connect()
        try request(.initialize, [
            "clientInfo": ["name": "logic-chat", "title": "Logic Chat", "version": "1.0.0"]
        ])
    }

    private func connect() throws {
        let connection = try Connection(executable: executableURL ?? Self.findExecutable())
        self.connection = connection
        let id = connection.id
        let output = connection.output
        reader = Task { [weak self] in
            var buffer = Data()
            for await chunk in output {
                guard self?.connection?.id == id else { return }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 0x0A) {
                    self?.receive(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard self?.connection?.id == id else { return }
                }
            }
            guard self?.connection?.id == id else { return }
            if !buffer.isEmpty { self?.receive(buffer) }
            if self?.connection?.id == id { self?.disconnect(Failure.connectionEnded) }
        }
    }

    private static func findExecutable() throws -> URL {
        let bundled = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = [bundled, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            + path.split(separator: ":").map { "\($0)/codex" }
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw Failure.executableMissing
        }
        return URL(fileURLWithPath: executable)
    }

    private func request(_ kind: Request, _ params: [String: Any]) throws {
        nextRequestID += 1
        requests[nextRequestID] = kind
        try write(["id": nextRequestID, "method": kind.rawValue, "params": params])
    }

    private func write(_ message: [String: Any]) throws {
        guard let connection else { throw Failure.connectionEnded }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        do {
            try connection.input.write(contentsOf: data)
        } catch {
            throw Failure.connectionEnded
        }
    }

    private func receive(_ line: Data) {
        guard !line.isEmpty else { return }
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            disconnect(Failure.protocolError)
            return
        }
        do {
            if let method = message["method"] as? String {
                if let id = message["id"] {
                    try write(["id": id, "error": ["code": -32601, "message": "Unsupported request"]])
                } else if let params = message["params"] as? [String: Any] {
                    try receiveNotification(method, params: params)
                }
            } else if let id = message["id"] as? Int, let kind = requests.removeValue(forKey: id) {
                try receiveResponse(kind, message: message)
            }
        } catch {
            disconnect(error)
        }
    }

    private func receiveResponse(_ kind: Request, message: [String: Any]) throws {
        guard let result = message["result"] as? [String: Any] else {
            if kind == .startTurn, let turn = active {
                finish(.failure(turn.cancelled ? CancellationError() : Failure.requestFailed))
                return
            }
            if kind == .interrupt { throw CancellationError() }
            if kind == .listModels {
                if let turn = active {
                    finish(.failure(turn.cancelled ? CancellationError() : Failure.modelListFailed))
                    return
                }
                throw Failure.modelListFailed
            }
            throw Failure.requestFailed
        }
        switch kind {
        case .initialize:
            try write(["method": "initialized"])
            try request(.account, ["refreshToken": false])
        case .account:
            let account = result["account"] as? [String: Any]
            guard account?["type"] as? String == "chatgpt" else { throw Failure.signInRequired }
            guard let path = connection?.workingDirectory.path else { throw Failure.connectionEnded }
            try request(.config, ["cwd": path, "includeLayers": false])
        case .config:
            let config = result["config"] as? [String: Any]
            if catalogueContinuation != nil {
                defaultModelID = config?["model"] as? String
                defaultEffort = config?["model_reasoning_effort"] as? String
                try requestCataloguePage()
                return
            }
            guard let path = connection?.workingDirectory.path else { throw Failure.connectionEnded }
            let servers = config?["mcp_servers"] as? [String: Any] ?? [:]
            let disabledServers = servers.mapValues { _ in ["enabled": false] }
            let defaultInstructions = "You are a chat assistant for a musician working in Logic Pro. "
                + "Respond in the user's language and use the chat to reply. Avoid tools and external actions."
            let developerInstructions = [defaultInstructions, instructions].compactMap { $0 }.joined(separator: "\n\n")
            try request(.startThread, [
                "cwd": path,
                "sandbox": "read-only",
                "approvalPolicy": "never",
                "ephemeral": true,
                "developerInstructions": developerInstructions,
                "config": ["mcp_servers": disabledServers]
            ])
        case .startThread:
            guard let turn = active, let thread = result["thread"] as? [String: Any],
                  let id = thread["id"] as? String else {
                throw Failure.protocolError
            }
            threadID = id
            defaultModelID = result["model"] as? String ?? defaultModelID
            defaultEffort = result["reasoningEffort"] as? String ?? defaultModelID.flatMap { modelDefaultEfforts[$0] }
            try startTurn(turn)
        case .startTurn:
            guard let turn = active, let responseTurn = result["turn"] as? [String: Any],
                  let id = responseTurn["id"] as? String else {
                throw Failure.protocolError
            }
            turn.serverID = id
            try interruptIfReady(turn)
        case .listModels:
            try receiveCataloguePage(result)
        case .interrupt:
            break
        }
    }

    private func requestCataloguePage(cursor: String? = nil) throws {
        var params: [String: Any] = ["includeHidden": catalogueContinuation == nil, "limit": 50]
        if let cursor { params["cursor"] = cursor }
        try request(.listModels, params)
    }

    private func receiveCataloguePage(_ response: [String: Any]) throws {
        guard let rows = response["data"] as? [[String: Any]] else { throw Failure.protocolError }
        catalogue += rows.compactMap { Model($0, configuredModel: defaultModelID) }
        if let cursor = response["nextCursor"] as? String, !cursor.isEmpty {
            guard catalogueCursors.insert(cursor).inserted else { throw Failure.protocolError }
            try requestCataloguePage(cursor: cursor)
            return
        }

        var ids: Set<String> = []
        let models = catalogue.filter { ids.insert($0.id).inserted }
        catalogue.removeAll()
        catalogueCursors.removeAll()
        if let continuation = catalogueContinuation {
            catalogueContinuation = nil
            disconnect(CancellationError())
            continuation.resume(returning: models)
        } else if let turn = active {
            cacheModelDefaults(models)
            try startTurn(turn, catalogueRead: true)
        }
    }

    private func cacheModelDefaults(_ models: [Model]) {
        for model in models { modelDefaultEfforts[model.id] = model.defaultEffort }
    }

    private func startTurn(_ turn: ActiveTurn, catalogueRead: Bool = false) throws {
        guard let threadID else { throw Failure.protocolError }
        guard !turn.cancelled else {
            finish(.failure(CancellationError()))
            return
        }
        var params: [String: Any] = [
            "threadId": threadID,
            "input": [["type": "text", "text": turn.prompt, "text_elements": []]]
        ]
        let model = turn.model ?? (settingsOverridden ? defaultModelID : nil)
        if let model { params["model"] = model }
        if let effort = turn.effort {
            params["effort"] = effort
        } else if turn.model != nil || settingsOverridden {
            let configuredEffort = turn.model == nil ? defaultEffort : nil
            let targetModel = model ?? defaultModelID
            let catalogueEffort = targetModel.flatMap { modelDefaultEfforts[$0] }
            if let effort = configuredEffort ?? catalogueEffort {
                params["effort"] = effort
            } else if !catalogueRead, targetModel != nil {
                // A thread can have no configured effort, so restore its model's catalogue default.
                try requestCataloguePage()
                return
            }
        }
        try request(.startTurn, params)
        settingsOverridden = settingsOverridden || turn.model != nil || turn.effort != nil
    }

    private func interruptIfReady(_ turn: ActiveTurn) throws {
        guard turn.cancelled, !turn.interruptSent, let threadID, let turnID = turn.serverID else { return }
        turn.interruptSent = true
        try request(.interrupt, ["threadId": threadID, "turnId": turnID])
    }

    private func receiveNotification(_ method: String, params: [String: Any]) throws {
        guard let threadID, let turn = active, params["threadId"] as? String == threadID else { return }
        let detail = params["turn"] as? [String: Any]
        guard let id = (params["turnId"] ?? detail?["id"]) as? String else { return }
        if method == "turn/started", turn.serverID == nil {
            turn.serverID = id
            try interruptIfReady(turn)
        }
        guard id == turn.serverID else { return }
        switch method {
        case "item/agentMessage/delta":
            guard let itemID = params["itemId"] as? String, let delta = params["delta"] as? String else { return }
            turn.update(itemID, text: (turn.items[itemID] ?? "") + delta)
        case "item/completed":
            if let item = params["item"] as? [String: Any] { turn.completeItem(item) }
        case "turn/completed":
            if let items = detail?["items"] as? [[String: Any]] { items.forEach(turn.completeItem) }
            let status = detail?["status"] as? String
            if turn.cancelled || status == "interrupted" {
                finish(.failure(CancellationError()))
            } else if status == "completed", !turn.text.isEmpty {
                finish(.success(turn.text))
            } else if status == "completed" {
                finish(.failure(Failure.emptyReply))
            } else {
                let error = detail?["error"] as? [String: Any]
                let code = error?["codexErrorInfo"] as? String
                finish(.failure(Failure.turnFailed(code)))
            }
        default:
            break
        }
    }

    private func finish(_ result: Result<String, Error>) {
        let turn = active
        active = nil
        requests.removeAll()
        catalogue.removeAll()
        catalogueCursors.removeAll()
        turn?.continuation.resume(with: result)
    }

    private func disconnect(_ error: Error) {
        reader?.cancel()
        reader = nil
        connection = nil
        threadID = nil
        settingsOverridden = false
        let continuation = catalogueContinuation
        catalogueContinuation = nil
        continuation?.resume(throwing: error)
        finish(.failure(error))
    }

    private enum Request: String {
        case initialize
        case account = "account/read"
        case config = "config/read"
        case startThread = "thread/start"
        case startTurn = "turn/start"
        case listModels = "model/list"
        case interrupt = "turn/interrupt"
    }

    private enum Failure: LocalizedError {
        case busy, executableMissing, connectionEnded, protocolError, signInRequired, requestFailed, emptyReply
        case modelListFailed
        case turnFailed(String?)

        var errorDescription: String? {
            switch self {
            case .busy: "Codex is already answering."
            case .executableMissing: "Install ChatGPT for macOS or the Codex CLI to connect Logic Chat."
            case .connectionEnded: "The Codex connection closed. Send your message again to reconnect."
            case .protocolError: "Logic Chat received an unexpected response from Codex."
            case .signInRequired, .turnFailed("unauthorized"): "Sign in to Codex with your ChatGPT account, then try again."
            case .requestFailed: "Codex could not start the chat request. Please try again."
            case .modelListFailed: "Codex could not load the available models. Please try again."
            case .emptyReply: "Codex completed the request without a text reply."
            case .turnFailed("rateLimitExceeded"), .turnFailed("usageLimitExceeded"):
                "Codex reached your usage limit. Try again after the limit resets."
            case .turnFailed("contextWindowExceeded"): "This chat is too long for Codex. Start a new chat and try again."
            case .turnFailed: "Codex could not finish answering. Please try again."
            }
        }
    }

    private final class ActiveTurn {
        let id: UUID
        let prompt: String
        let model: String?
        let effort: String?
        let onUpdate: (String) -> Void
        let continuation: CheckedContinuation<String, Error>
        var serverID: String?
        var cancelled = false
        var interruptSent = false
        var items: [String: String] = [:]
        private var itemOrder: [String] = []
        private(set) var text = ""

        init(id: UUID, prompt: String, model: String?, effort: String?, onUpdate: @escaping (String) -> Void,
             continuation: CheckedContinuation<String, Error>) {
            self.id = id
            self.prompt = prompt
            self.model = model
            self.effort = effort
            self.onUpdate = onUpdate
            self.continuation = continuation
        }

        func update(_ itemID: String, text: String) {
            if items[itemID] == nil { itemOrder.append(itemID) }
            items[itemID] = text
            let combined = itemOrder.compactMap { items[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            guard self.text != combined else { return }
            self.text = combined
            if !cancelled { onUpdate(combined) }
        }

        func completeItem(_ item: [String: Any]) {
            guard item["type"] as? String == "agentMessage", let id = item["id"] as? String,
                  let text = item["text"] as? String else { return }
            update(id, text: text)
        }
    }

    private final class Connection {
        let id = UUID()
        let workingDirectory: URL
        let input: FileHandle
        let output: AsyncStream<Data>
        private let process = Process()
        private let stdout: FileHandle

        init(executable: URL) throws {
            workingDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("LogicChat-\(id.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            input = stdinPipe.fileHandleForWriting
            stdout = stdoutPipe.fileHandleForReading
            _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)

            process.executableURL = executable
            process.currentDirectoryURL = workingDirectory
            process.arguments = [
                "app-server", "--stdio", "--disable", "apps", "--disable", "plugins", "--disable", "hooks",
                "--disable", "shell_tool", "--disable", "multi_agent", "--disable", "multi_agent_v2",
                "--disable", "in_app_browser", "--disable", "computer_use", "-c", "web_search=\"disabled\"",
                "-c", "model_provider=\"openai\""
            ]
            var environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey: "OPENAI_API_KEY")
            environment.removeValue(forKey: "CODEX_API_KEY")
            process.environment = environment
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            output = AsyncStream { [stdout] continuation in
                stdout.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        continuation.finish()
                    } else {
                        continuation.yield(data)
                    }
                }
            }
            do {
                try process.run()
            } catch {
                throw Failure.executableMissing
            }
        }

        deinit {
            stdout.readabilityHandler = nil
            try? input.close()
            if process.isRunning { process.terminate() }
            try? stdout.close()
            try? FileManager.default.removeItem(at: workingDirectory)
        }
    }
}
