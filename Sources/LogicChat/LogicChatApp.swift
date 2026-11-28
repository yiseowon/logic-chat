import AppKit
import SwiftUI

@MainActor
private final class ChatModel: ObservableObject {
    enum ModelList {
        case waiting
        case loading
        case loaded([CodexClient.Model])
        case failed
    }

    struct Clip {
        let title: String
        let bars: Int
        let url: URL
    }

    struct Message: Identifiable {
        let id = UUID()
        let isUser: Bool
        var text: String
        var clip: Clip?
        var isError = false
    }

    @Published var draft = ""
    @Published private(set) var messages: [Message] = []
    @Published private(set) var sending = false
    @Published private(set) var modelList: ModelList = .waiting
    @Published private(set) var selectedModelID = UserDefaults.standard.string(forKey: "logicChat.model")
    @Published private(set) var selectedEffort = UserDefaults.standard.string(forKey: "logicChat.effort")
    private let client = CodexClient(instructions: CompositionResponse.instructions)

    var activeModel: CodexClient.Model? {
        guard case .loaded(let models) = modelList else { return nil }
        if let id = selectedModelID { return models.first { $0.id == id } }
        return models.first { $0.id == client.defaultModelID } ?? models.first(where: \.isDefault)
    }

    var effectiveEffort: String? {
        selectedEffort ?? (selectedModelID == nil ? client.defaultEffort : nil) ?? activeModel?.defaultEffort
    }

    func loadModels() async {
        switch modelList {
        case .loading, .loaded: return
        case .waiting, .failed: modelList = .loading
        }
        do {
            let models = try await client.listModels()
            modelList = .loaded(models)
            if let id = selectedModelID, !models.contains(where: { $0.id == id }) {
                chooseModel(nil)
            } else if let effort = selectedEffort, activeModel?.efforts.contains(effort) != true {
                chooseEffort(nil)
            }
        } catch is CancellationError {
            modelList = .waiting
        } catch {
            modelList = .failed
        }
    }

    func chooseModel(_ id: String?) {
        guard selectedModelID != id else { return }
        selectedModelID = id
        UserDefaults.standard.set(id, forKey: "logicChat.model")
        chooseEffort(nil)
    }

    func chooseEffort(_ effort: String?) {
        selectedEffort = effort
        UserDefaults.standard.set(effort, forKey: "logicChat.effort")
    }

    func send() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !prompt.isEmpty else { return }
        let modelID = selectedModelID
        let effort = selectedEffort
        draft = ""
        messages.append(Message(isUser: true, text: prompt))
        let index = messages.count
        messages.append(Message(isUser: false, text: ""))
        sending = true

        Task {
            defer { sending = false }
            do {
                let result = try await client.send(prompt, model: modelID, effort: effort) { [weak self] raw in
                    self?.messages[index].text = CompositionResponse(raw).text
                }
                let response = CompositionResponse(result, complete: true)
                messages[index].text = response.text
                if let melody = response.melody {
                    do {
                        let url = try LogicMIDI.temporaryFile(for: melody)
                        messages[index].clip = Clip(title: melody.title, bars: melody.bars, url: url)
                    } catch {
                        showAttachmentError(at: index)
                    }
                } else if response.hasInvalidMelody {
                    showAttachmentError(at: index)
                } else if response.text.isEmpty {
                    messages[index].text = "Codex에서 표시할 답변을 받지 못했어요."
                    messages[index].isError = true
                }
            } catch is CancellationError {
                if messages[index].text.isEmpty { messages[index].text = "응답을 중지했어요." }
            } catch {
                messages[index].text = error.localizedDescription
                messages[index].isError = true
            }
        }
    }

    func cancel() { client.cancel() }

    private func showAttachmentError(at index: Int) {
        let note = "MIDI를 만들 수 없었어요. 같은 요청을 다시 보내 주세요."
        messages[index].text = [messages[index].text, note].filter { !$0.isEmpty }.joined(separator: "\n")
        messages[index].isError = true
    }
}

private struct ChatView: View {
    @ObservedObject var model: ChatModel
    @FocusState private var composerFocused: Bool
    private let example = "lofi한 메인멜로디 8마디 만들어줘"
    private let bottom = "chat-bottom"

    var body: some View {
        VStack(spacing: 0) {
            if model.messages.isEmpty {
                Spacer()
                Button {
                    model.draft = example
                    composerFocused = true
                } label: {
                    Label(example, systemImage: "music.note")
                        .font(.callout)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
                .buttonStyle(.plain)
                .accessibilityHint("입력창에 예시를 채웁니다")
                Spacer()
            } else {
                transcript
            }
            Divider()
            composer
        }
        .frame(minWidth: 220, minHeight: 260)
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await model.loadModels() }
    }

    private var transcript: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(model.messages) { message in
                        bubble(message)
                    }
                    Color.clear.frame(height: 1).id(bottom)
                }
                .padding(14)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages.count) { _, _ in scroll.scrollTo(bottom, anchor: .bottom) }
            .onChange(of: model.sending) { _, _ in scroll.scrollTo(bottom, anchor: .bottom) }
            .onChange(of: model.messages.last?.text) { _, _ in
                if model.sending { scroll.scrollTo(bottom, anchor: .bottom) }
            }
        }
    }

    private func bubble(_ message: ChatModel.Message) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if message.text.isEmpty && message.clip == nil {
                ProgressView().controlSize(.small).accessibilityLabel("Codex 응답 중")
            } else if !message.text.isEmpty {
                Text(message.text)
                    .font(.callout)
                    .foregroundStyle(message.isError ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let clip = message.clip {
                clipView(clip)
            }
        }
        .padding(.vertical, message.isUser ? 7 : 2)
        .padding(.horizontal, message.isUser ? 10 : 0)
        .background {
            if message.isUser {
                RoundedRectangle(cornerRadius: 11).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.46))
            }
        }
        .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
        .accessibilityElement(children: .contain)
    }

    private func clipView(_ clip: ChatModel.Clip) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.title).font(.callout.weight(.medium)).lineLimit(1)
                Text("\(clip.bars)마디 · Logic으로 드래그")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onDrag { LogicMIDI.dragProvider(for: clip.url) }
        .help("Logic Pro 트랙 영역으로 MIDI를 드래그하세요")
        .contextMenu {
            Button("Finder에서 보기") {
                NSWorkspace.shared.activateFileViewerSelecting([clip.url])
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("메시지 입력…", text: $model.draft)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($composerFocused)
                .onSubmit(model.send)
                .padding(.horizontal, 3)
                .padding(.vertical, 4)
            HStack(spacing: 8) {
                modelMenu
                Spacer()
                sendButton
            }
        }
        .padding(10)
    }

    private var modelMenu: some View {
        let modelName = model.activeModel?.name ?? model.selectedModelID ?? "CLI 기본"
        let label = model.effectiveEffort.map { "\(modelName) · \(effortName($0))" } ?? modelName
        return Menu {
            Menu("모델") {
                menuChoice("CLI 기본", selected: model.selectedModelID == nil) {
                    model.chooseModel(nil)
                }
                switch model.modelList {
                case .loaded(let models):
                    if !models.isEmpty { Divider() }
                    ForEach(models) { choice in
                        menuChoice(choice.name, selected: model.selectedModelID == choice.id) {
                            model.chooseModel(choice.id)
                        }
                    }
                case .waiting, .loading:
                    Text("모델을 불러오는 중…")
                case .failed:
                    Button("모델 목록 다시 불러오기") {
                        Task { await model.loadModels() }
                    }
                }
            }
            Menu("추론 강도") {
                menuChoice("기본", selected: model.selectedEffort == nil) { model.chooseEffort(nil) }
                if let efforts = model.activeModel?.efforts, !efforts.isEmpty {
                    Divider()
                    ForEach(efforts, id: \.self) { effort in
                        menuChoice(effortName(effort), selected: model.selectedEffort == effort) {
                            model.chooseEffort(effort)
                        }
                    }
                }
            }
        } label: {
            Text(label)
                .font(.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("모델 및 추론 강도")
        .accessibilityLabel("모델 및 추론 강도")
        .accessibilityValue(label)
        .accessibilityIdentifier("model-settings")
    }

    private var sendButton: some View {
        Button {
            if model.sending { model.cancel() } else { model.send() }
        } label: {
            Image(systemName: model.sending ? "stop.fill" : "arrow.up")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 24, height: 20)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(!model.sending && model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel(model.sending ? "응답 중지" : "전송")
    }

    private func menuChoice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func effortName(_ effort: String) -> String {
        effort == "xhigh" ? "XHigh" : effort.capitalized
    }
}

private final class ChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ChatAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let attachment = LogicAttachment()
    private let model = ChatModel()
    private var panel: ChatPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = ChatPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 720),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        window.title = "Codex"
        window.minSize = NSSize(width: 230, height: 300)
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: ChatView(model: model))
        window.delegate = self
        panel = window
        attachment.start(window: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        attachment.stop()
        model.cancel()
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.makeKeyAndOrderFront(nil)
        return true
    }
}

@main
struct LogicChatApp {
    @MainActor
    static func main() async {
        if CommandLine.arguments.contains("--check-codex") {
            let client = CodexClient(instructions: CompositionResponse.instructions)
            do {
                let raw = try await client.send("lofi한 메인멜로디 8마디 만들어줘") { _ in }
                let response = CompositionResponse(raw, complete: true)
                guard let melody = response.melody, melody.bars == 8 else {
                    throw NSError(domain: "LogicChat", code: 1, userInfo: [NSLocalizedDescriptionKey: "Codex 응답에서 8마디 MIDI를 찾지 못했습니다."])
                }
                let data = try LogicMIDI.data(for: melody)
                print("Codex → \(melody.bars) bars, \(melody.notes.count) notes → \(data.count) MIDI bytes")
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = ChatAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
