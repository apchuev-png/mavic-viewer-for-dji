import SwiftUI
import AVFoundation
import AppKit
import WebKit

final class CaptureModel: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    let movie = AVCaptureMovieFileOutput()
    let frameOutput = AVCaptureVideoDataOutput()
    let frameRelay = FrameRelay()
    @Published var sharingSupported = false
    let queue = DispatchQueue(label: "mavic.capture")
    @Published var devices: [AVCaptureDevice] = []
    @Published var selected = ""
    @Published var status = "Выберите устройство видеозахвата"
    @Published var running = false
    @Published var recording = false
    @Published var busy = false
    @Published var requestingPermission = false
    @Published var recordingPending = false
    @Published var folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
    @Published var saved: URL?
    @Published var started: Date?
    var observers: [NSObjectProtocol] = []
    var onFinished: (() -> Void)?
    var shuttingDown = false

    override init() {
        super.init()
        refresh()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if name == AVCaptureDevice.wasDisconnectedNotification,
                   let device = note.object as? AVCaptureDevice, device.uniqueID == self.selected {
                    self.stop()
                    self.status = "Устройство отключено. Подключите его и нажмите «Просмотр»."
                }
                self.refresh()
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
            self?.stop()
            self?.status = (note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "Ошибка видеозахвата"
        })
    }
    func refresh() {
        devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
        if !devices.contains(where: { $0.uniqueID == selected }) {
            selected = devices.first(where: { $0.localizedName.localizedCaseInsensitiveContains("capture") })?.uniqueID ?? devices.first?.uniqueID ?? ""
        }
    }
    func start() {
        guard !shuttingDown, !busy, !running, !recordingPending, !selected.isEmpty else { return }
        busy = true
        requestingPermission = AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
        status = requestingPermission
            ? "Ожидаю разрешения macOS. Нажмите «Разрешить» в запросе доступа к камере."
            : "Подключаю видеозахват…"
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            DispatchQueue.main.async {
                self.requestingPermission = false
                guard !self.shuttingDown else { return }
                guard allowed else {
                    self.busy = false
                    self.status = "Разрешите доступ к камере: Системные настройки → Конфиденциальность и безопасность → Камера."
                    return
                }
                self.status = "Подключаю видеозахват…"
                let id = self.selected
                self.queue.async {
                    do {
                        guard let device = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices.first(where: { $0.uniqueID == id }) else {
                            throw NSError(domain: "Capture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Устройство не найдено"])
                        }
                        let input = try AVCaptureDeviceInput(device: device)
                        self.session.beginConfiguration()
                        for old in self.session.inputs { self.session.removeInput(old) }
                        if self.session.canSetSessionPreset(.hd1920x1080) { self.session.sessionPreset = .hd1920x1080 }
                        guard self.session.canAddInput(input) else {
                            self.session.commitConfiguration()
                            throw NSError(domain: "Capture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Не удалось подключить видеовход"])
                        }
                        self.session.addInput(input)
                        if !self.session.outputs.contains(self.movie) {
                            guard self.session.canAddOutput(self.movie) else {
                                self.session.commitConfiguration()
                                throw NSError(domain: "Capture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Запись с этого устройства недоступна"])
                            }
                            self.session.addOutput(self.movie)
                        }
                        if !self.session.outputs.contains(self.frameOutput) {
                            self.frameOutput.alwaysDiscardsLateVideoFrames = true
                            self.frameOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                            self.frameOutput.setSampleBufferDelegate(self.frameRelay, queue: DispatchQueue(label: "aero.frames"))
                            if self.session.canAddOutput(self.frameOutput) { self.session.addOutput(self.frameOutput) }
                        }
                        let canShare = self.session.outputs.contains(self.frameOutput)
                        DispatchQueue.main.async { self.sharingSupported = canShare }
                        self.movie.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
                        self.session.commitConfiguration()
                        self.session.startRunning()
                        let ok = self.session.isRunning
                        DispatchQueue.main.async {
                            self.running = ok
                            self.busy = false
                            self.status = ok ? "Видеозахват подключен • \(device.localizedName)" : "Не удалось запустить видеозахват"
                        }
                    } catch {
                        DispatchQueue.main.async { self.busy = false; self.status = error.localizedDescription }
                    }
                }
            }
        }
    }
    func stop(completion: (() -> Void)? = nil) {
        running = false
        busy = true
        queue.async {
            if self.movie.isRecording { self.movie.stopRecording() }
            self.session.stopRunning()
            DispatchQueue.main.async {
                self.running = false
                // Finalizing a recording remains locked until the file delegate finishes.
                if !self.recordingPending { self.busy = false }
                completion?()
            }
        }
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Выбрать папку")
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }
    func toggleRecord() {
        guard !busy, running || recording else { return }
        busy = true
        if recording {
            status = "Сохраняю запись…"
            queue.async { self.movie.stopRecording() }
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let url = folder.appendingPathComponent("Aero_\(formatter.string(from: Date()))_\(UUID().uuidString.prefix(6)).mov")
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            catch { busy = false; status = error.localizedDescription; return }
            recordingPending = true
            status = "Начинаю запись…"
            queue.async { self.movie.startRecording(to: url, recordingDelegate: self) }
        }
    }
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.recording = true; self.busy = false; self.started = Date()
            self.status = "Идет запись видео без звука"
        }
    }
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            self.recording = false; self.recordingPending = false; self.busy = false; self.started = nil
            let success = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true)
            if success {
                self.saved = outputFileURL
                self.status = "Сохранено: \(outputFileURL.lastPathComponent)"
            } else {
                self.status = "Ошибка записи: \(error!.localizedDescription). Проверьте файл в выбранной папке."
            }
            self.onFinished?(); self.onFinished = nil
        }
    }
}

final class PreviewView: NSView {
    var preview: AVCaptureVideoPreviewLayer?
    var windowChanged: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); windowChanged?(window) }
    override func layout() { super.layout(); preview?.frame = bounds }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { window?.toggleFullScreen(nil) }
        else { super.mouseDown(with: event) }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, window?.styleMask.contains(.fullScreen) == true {
            window?.toggleFullScreen(nil)
        } else { super.keyDown(with: event) }
    }
}
struct Preview: NSViewRepresentable {
    let session: AVCaptureSession
    let fill: Bool
    let windowController: ViewerWindowController
    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.windowChanged = { [weak windowController] window in windowController?.window = window }
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        view.layer?.addSublayer(layer)
        view.preview = layer
        return view
    }
    func updateNSView(_ nsView: PreviewView, context: Context) {
        nsView.preview?.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: CaptureModel?
    var network: NetworkVideoModel?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.shuttingDown { return .terminateLater }
        if model.recordingPending || network?.state.recording == true || network?.state.recordingPending == true {
            let alert = NSAlert()
            alert.messageText = L("Завершить запись и закрыть приложение?")
            alert.addButton(withTitle: L("Остаться"))
            alert.addButton(withTitle: L("Завершить и закрыть"))
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        model.shuttingDown = true
        var sessionStopped = false
        var networkStopped = network == nil
        var replied = false
        let finish: () -> Void = {
            guard sessionStopped, networkStopped, !model.recordingPending, !replied else { return }
            replied = true
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        network?.shutdown { networkStopped = true; finish() }
        model.onFinished = finish
        model.stop {
            sessionStopped = true
            finish()
        }
        // Keep the main run loop free for AVFoundation while its queue stops capture.
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
final class TelemetryWebModel: NSObject, ObservableObject, WKNavigationDelegate {
    let webView = WKWebView()
    @Published var error: String?
    override init() {
        super.init()
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        reload()
    }
    func reload() {
        error = nil
        let language = UserDefaults.standard.string(forKey: "interfaceLanguage") == "en" ? "en" : "ru"
        webView.configuration.userContentController.removeAllUserScripts()
        let script = "try { localStorage.setItem('mavic-language', '\(language)'); } catch {}"
        webView.configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.load(URLRequest(url: URL(string: "http://127.0.0.1:8766/")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8))
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        decisionHandler(url?.scheme == "http" && url?.host == "127.0.0.1" && url?.port == 8766 ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = "Сервис телеметрии недоступен" }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = "Не удалось загрузить телеметрию" }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reload() }
}
struct TelemetryWebView: NSViewRepresentable {
    let model: TelemetryWebModel
    func makeNSView(context: Context) -> WKWebView { model.webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
struct TelemetryPanel: View {
    @AppStorage("interfaceLanguage") private var language = "ru"
    @StateObject private var web = TelemetryWebModel()
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(L("Телеметрия DJI Pilot 2"), systemImage: "gauge.with.dots.needle.67percent")
                Spacer()
                Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help(L("Перезагрузить дашборд")).accessibilityLabel(L("Обновить телеметрию"))
            }.padding(12)
            Divider()
            ZStack {
                TelemetryWebView(model: web)
                if let error = web.error {
                    VStack(spacing: 16) {
                        Image(systemName: "wifi.exclamationmark").font(.largeTitle)
                        Text(L(error)).font(.headline)
                        Text(L("Проверьте локальный сервис на Mac и повторите подключение."))
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L("Повторить подключение")) { web.reload() }
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(NSColor.windowBackgroundColor))
                }
            }
        }.frame(minWidth: 360, idealWidth: 460)
        .onChange(of: language) { _, _ in web.reload() }
    }
}
final class ViewerWindowController: ObservableObject {
    weak var window: NSWindow?
    func toggleFullScreen(enterOnly: Bool = false) {
        guard let window else { return }
        if enterOnly && window.styleMask.contains(.fullScreen) { return }
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { window.toggleFullScreen(nil) }
    }
}
struct ContentView: View {
    @ObservedObject var model: CaptureModel
    @ObservedObject var network: NetworkVideoModel
    @AppStorage("videoSource") private var source = "hdmi"
    @AppStorage("djiProfile") private var profile = "mavic3e"
    @AppStorage("interfaceLanguage") private var language = "ru"
    @State private var fullScreen = false
    @StateObject private var windowController = ViewerWindowController()
    @AppStorage("showTelemetry") private var showTelemetry = true
    @AppStorage("fillVideoFrame") private var fillVideoFrame = false
    private var wifiControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker(V("Локальная сеть", "Local network"), selection: $network.selectedIP) {
                    if network.state.interfaces.isEmpty { Text(V("Сеть не найдена", "No network found")).tag("") }
                    ForEach(network.state.interfaces) { item in Text(item.name + " · " + item.address).tag(item.address) }
                }.frame(maxWidth: 330).disabled(network.state.sharing || network.state.receiverReady || network.busy)
                Button(network.state.sharing ? V("Остановить раздачу", "Stop sharing") : V("Поделиться по Wi-Fi", "Share over Wi-Fi")) {
                    if network.state.sharing { network.stopSharing() } else { network.startSharing(network: source == "rtmp") }
                }.disabled(!network.available || network.busy || network.selectedIP.isEmpty || (!network.state.sharing && (source == "hdmi" ? !model.running || !model.sharingSupported : !network.state.receiverReady)))
                if network.state.sharing { Button(V("Копировать ссылку", "Copy link")) { network.copy(network.state.viewerURL) } }
                Spacer()
            }
            if network.state.receiverReady {
                HStack {
                    Text("RTMP: " + network.state.rtmpURL).font(.caption).lineLimit(1).textSelection(.enabled)
                    Button(V("Копировать RTMP", "Copy RTMP")) { network.copy(network.state.rtmpURL) }
                }
                Text(V("В DJI Pilot 2 откройте настройки трансляции, выберите RTMP и вставьте этот адрес. Для совместимости используйте H.264.", "In DJI Pilot 2, open livestream settings, select RTMP and paste this address. Use H.264 for compatibility.")).font(.caption).foregroundStyle(.secondary)
            }
            if network.state.sharing {
                Text(network.state.viewerURL).font(.caption).textSelection(.enabled)
                Text(source == "hdmi" ? V("Просмотр в браузере · 720p, до 10 кадров/с · ссылка дает доступ к видео", "Browser viewing · 720p, up to 10 fps · the link grants video access") : V("Просмотр в браузере · HLS · ссылка дает доступ к видео", "Browser viewing · HLS · the link grants video access")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var languageButton: some View {
        Button(language == "ru" ? "EN" : "RU") { language = language == "ru" ? "en" : "ru" }
            .help(language == "ru" ? "Switch to English" : "Переключить на русский")
            .accessibilityLabel(language == "ru" ? "Switch to English" : "Переключить на русский")
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "video.fill").foregroundStyle(.cyan)
                Text("MAVIC VIEWER FOR DJI").font(.headline)
                Spacer()
                languageButton
                if let start = model.started {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    Text(start, style: .timer).monospacedDigit().frame(width: 90)
                }
                Button(L("Заполнить экран")) {
                    fillVideoFrame = true
                    showTelemetry = false
                    windowController.toggleFullScreen(enterOnly: true)
                }.help(L("Видео на весь экран с сохранением пропорций; края могут обрезаться"))
                Toggle(isOn: $showTelemetry) { Label(L("Телеметрия"), systemImage: "gauge.with.dots.needle.67percent") }
                    .toggleStyle(.button).keyboardShortcut("t", modifiers: [.command, .shift]).disabled(profile == "hdmi")
                Button { windowController.toggleFullScreen() } label: {
                    Label(L("На весь экран"), systemImage: "arrow.up.left.and.arrow.down.right")
                }.keyboardShortcut("f", modifiers: [.command, .control])
                    .help(L("На весь экран: Control-Command-F или двойной щелчок по видео"))
            }.padding(18).frame(height: fullScreen ? 0 : nil).clipped().allowsHitTesting(!fullScreen).zIndex(2)
            HSplitView {
            ZStack {
                if source == "rtmp" {
                    NetworkPreview(player: network.player, fill: fillVideoFrame, windowController: windowController)
                } else {
                    Preview(session: model.session, fill: fillVideoFrame, windowController: windowController)
                }
                if source == "rtmp" && !network.playing {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi").font(.largeTitle)
                        Text(network.state.receiverReady ? V("Ожидание трансляции DJI", "Waiting for DJI stream") : V("Прием по Wi-Fi выключен", "Wi-Fi reception is off"))
                        Text(V("Выберите локальную сеть и нажмите «Принимать RTMP».", "Select a local network and click Receive RTMP.")).font(.caption)
                    }.padding(20).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                }
                if source == "hdmi" && !model.running {
                    VStack(spacing: 12) {
                        Image(systemName: "video.badge.waveform").font(.system(size: 44)).foregroundStyle(.cyan)
                        Text(V("Видео DJI", "DJI video")).font(.title2)
                        Text(model.busy ? L(model.status) : L("Выберите USB-видеозахват и нажмите «Просмотр»")).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.padding(30).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 18))
                }
            }.frame(minWidth: 400, minHeight: 360)
                .overlay(alignment: .topTrailing) {
                    if fullScreen {
                        HStack(spacing: 12) {
                            languageButton
                            if let start = model.started {
                                Image(systemName: "record.circle.fill").foregroundStyle(.red)
                                Text(start, style: .timer).monospacedDigit()
                            }
                            Button(fillVideoFrame ? L("Показать весь кадр") : L("Заполнить экран")) { fillVideoFrame.toggle() }
                            Button(showTelemetry ? L("Скрыть телеметрию") : L("Телеметрия")) { showTelemetry.toggle() }
                            Button(L("Выйти из полного экрана · Esc")) { windowController.toggleFullScreen() }
                        }.padding(12).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12)).padding(16)
                    }
                }
                if showTelemetry && profile != "hdmi" { TelemetryPanel() }
            }.clipped().zIndex(0)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker(V("Профиль DJI", "DJI profile"), selection: $profile) {
                        Text("DJI Mavic 3 Enterprise").tag("mavic3e")
                        Text(V("DJI Pilot 2 · другие модели", "DJI Pilot 2 · other models")).tag("pilot2")
                        Text(V("DJI · только видео", "DJI · video only")).tag("hdmi")
                    }.frame(maxWidth: 330)
                    Picker(V("Видео", "Video"), selection: $source) {
                        Text("HDMI / USB").tag("hdmi")
                        Text("DJI Pilot 2 · Wi-Fi / RTMP").tag("rtmp")
                    }.frame(maxWidth: 360)
                    .disabled(model.busy || model.running || model.recordingPending || network.state.receiverReady || network.state.sharing || network.busy)
                    Spacer()
                }
                if profile == "pilot2" {
                    Text(V("Совместимость зависит от модели и версии Pilot 2. Недоступные показатели скрываются.", "Compatibility depends on the model and Pilot 2 version. Unavailable fields are hidden.")).font(.caption).foregroundStyle(.secondary)
                }
                if source == "hdmi" {
                HStack {
                    Picker(L("Источник"), selection: $model.selected) {
                        if model.devices.isEmpty { Text(L("Видеозахват не найден")).tag("") }
                        ForEach(model.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }.frame(maxWidth: 380).disabled(model.running || model.busy || model.recording)
                    Button(L("Обновить")) { model.refresh() }.disabled(model.running || model.busy || model.recording)
                    Button(model.running ? L("Отключить") : L("Просмотр")) {
                        if model.running { model.stop(); model.status = "Просмотр остановлен" }
                        else { model.start() }
                    }
                        .disabled(model.busy || model.recording || model.selected.isEmpty)
                    Spacer()
                    Button(model.recording ? L("Остановить запись") : L("Начать запись")) { model.toggleRecord() }
                        .buttonStyle(.borderedProminent).tint(model.recording ? .red : .blue)
                        .disabled(!model.running || model.busy)
                }
                } else {
                    HStack {
                        Button(network.state.receiverReady ? V("Остановить прием", "Stop receiver") : V("Принимать RTMP", "Receive RTMP")) {
                            if network.state.receiverReady { network.stopReceiver() } else { network.startReceiver() }
                        }.disabled(!network.available || network.busy || network.selectedIP.isEmpty || network.state.recording)
                        Text(network.playing ? V("Сетевое видео воспроизводится", "Network video is playing") : V("HLS · задержка несколько секунд", "HLS · several seconds of latency")).font(.caption)
                        Spacer()
                        Button(network.state.recording ? L("Остановить запись") : L("Начать запись")) { network.record(folder: model.folder) }
                            .disabled(!network.state.receiverReady || network.busy || (!network.playing && !network.state.recording))
                            .tint(network.state.recording ? .red : .blue).buttonStyle(.borderedProminent)
                    }
                }
                wifiControls
                HStack {
                    Button(L("Папка записи…")) { model.chooseFolder() }.disabled(model.recording || model.busy || network.state.recording)
                    Text(model.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Показать записи")) { NSWorkspace.shared.open(model.folder) }
                }
                if source == "hdmi" { Text(L(model.status)).font(.callout).textSelection(.enabled) }
                if network.state.recording { Text(V("Идет запись сетевого видео", "Recording network video")).foregroundStyle(.red) }
                if !network.state.lastFile.isEmpty { Text(V("Сохранено: ", "Saved: ") + network.state.lastFile).font(.caption).textSelection(.enabled) }
                if !network.error.isEmpty || !network.state.error.isEmpty { Text(network.error.isEmpty ? network.state.error : network.error).foregroundStyle(.orange).textSelection(.enabled) }
                Text(V("DJI · HDMI или Wi-Fi · запись без звука · локальная сеть", "DJI · HDMI or Wi-Fi · silent recording · local network"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(18).frame(height: fullScreen ? 0 : nil).clipped().allowsHitTesting(!fullScreen).zIndex(2)
        }.frame(minWidth: 1000, minHeight: 760).preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in fullScreen = false }
        .onChange(of: model.running) { _, running in if !running && network.state.shareMode == "hdmi" { network.stopSharing() } }
        .onExitCommand {
            if fullScreen { windowController.toggleFullScreen() }
        }
    }
}
@main struct MavicViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var model = CaptureModel()
    @StateObject var network = NetworkVideoModel()
    var body: some Scene {
        WindowGroup("Mavic Viewer for DJI") {
            ContentView(model: model, network: network).onAppear { delegate.model = model; delegate.network = network; model.frameRelay.network = network }
        }.defaultSize(width: 1440, height: 1000)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
