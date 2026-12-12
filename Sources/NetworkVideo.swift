import Foundation
import SwiftUI
import AVFoundation
import AppKit
import CoreImage
import ImageIO

func V(_ ru: String, _ en: String) -> String {
    UserDefaults.standard.string(forKey: "interfaceLanguage") == "en" ? en : ru
}
struct LANInterface: Codable, Identifiable, Equatable { var name: String; var address: String; var id: String { address } }
struct VideoServiceState: Codable {
    var interfaces: [LANInterface] = []
    var ip = ""
    var receiverReady = false
    var receiverStarting = false
    var rtmpURL = ""
    var hlsURL = ""
    var sharing = false
    var shareMode = ""
    var viewerURL = ""
    var recording = false
    var recordingPending = false
    var lastFile = ""
    var error = ""
}
final class NetworkVideoModel: ObservableObject {
    @Published var state = VideoServiceState()
    @Published var selectedIP = ""
    @Published var busy = false
    @Published var available = false
    @Published var error = ""
    @Published var playing = false
    @Published var waiting = false
    let player = AVPlayer()
    private var process: Process?
    private var timer: Timer?
    private var observation: NSKeyValueObservation?
    private var playerURL = ""
    private var lastRetry = Date.distantPast
    private let token = UUID().uuidString + UUID().uuidString
    private let session: URLSession
    private let frameLock = NSLock()
    private var sendFrames = false
    private var postingFrame = false
    private var polling = false
    private var shuttingDown = false
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
        player.isMuted = true
        startService()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    private func startService() {
        guard let resource = Bundle.main.resourceURL else { return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/node")
        p.arguments = [resource.appendingPathComponent("Video/server.mjs").path]
        var env = ProcessInfo.processInfo.environment
        env["AERO_CONTROL_TOKEN"] = token
        env["AERO_PARENT_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        p.environment = env
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async {
            guard let self, !self.shuttingDown else { return }
            self.available = false; self.error = V("Сервис Wi-Fi остановлен. Перезапустите программу.", "Wi-Fi service stopped. Restart the app.")
        }}
        do { try p.run(); process = p } catch { self.error = error.localizedDescription }
    }
    private func request(_ endpoint: String, data: [String: Any]? = nil, completion: @escaping (Data?, Error?) -> Void) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:8770" + endpoint)!)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let data { req.httpMethod = "POST"; req.httpBody = try? JSONSerialization.data(withJSONObject: data); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        session.dataTask(with: req) { data, response, error in
            var failure = error
            if let response = response as? HTTPURLResponse, response.statusCode != 200 {
                let msg = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }?["error"] ?? "Network service unavailable"
                failure = NSError(domain: "AeroVideo", code: response.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            DispatchQueue.main.async { completion(data, failure) }
        }.resume()
    }
    func refresh() {
        guard !polling, !shuttingDown else { return }; polling = true
        request("/status") { [weak self] data, failure in
            guard let self else { return }; self.polling = false
            guard failure == nil, let data, let value = try? JSONDecoder().decode(VideoServiceState.self, from: data) else { self.available = false; return }
            self.available = true; self.state = value
            if !value.interfaces.contains(where: { $0.address == self.selectedIP }), !value.receiverReady, !value.sharing { self.selectedIP = value.interfaces.first?.address ?? "" }
            self.frameLock.lock(); self.sendFrames = value.sharing && value.shareMode == "hdmi"; self.frameLock.unlock()
            if !value.receiverReady { self.player.pause(); self.player.replaceCurrentItem(with: nil); self.playerURL = ""; self.playing = false; self.waiting = false }
            else if self.playerURL != value.hlsURL || (self.player.currentItem?.status == .failed && Date().timeIntervalSince(self.lastRetry) > 3) { self.loadPlayer(value.hlsURL) }
            self.playing = self.player.timeControlStatus == .playing
            self.waiting = value.receiverReady && !self.playing
        }
    }
    private func loadPlayer(_ address: String) {
        guard let url = URL(string: address) else { return }
        lastRetry = Date(); playerURL = address
        let item = AVPlayerItem(url: url); item.preferredForwardBufferDuration = 2
        player.replaceCurrentItem(with: item); player.play()
    }
    func action(_ path: String, _ data: [String: Any] = [:]) {
        guard !busy, !shuttingDown else { return }; busy = true; error = ""
        request(path, data: data) { [weak self] _, failure in
            guard let self else { return }; self.busy = false
            if let failure { self.error = failure.localizedDescription }; self.refresh()
        }
    }
    func startReceiver() { action("/receiver/start", ["ip": selectedIP]) }
    func stopReceiver() { action("/receiver/stop") }
    func startSharing(network: Bool) { action("/share/start", ["ip": selectedIP, "mode": network ? "rtmp" : "hdmi"]) }
    func stopSharing() { frameLock.lock(); sendFrames = false; frameLock.unlock(); action("/share/stop") }
    func record(folder: URL) { action(state.recording ? "/record/stop" : "/record/start", ["folder": folder.path]) }
    func acceptsFrame() -> Bool { frameLock.lock(); defer { frameLock.unlock() }; return sendFrames && !postingFrame }
    func postJPEG(_ data: Data) {
        frameLock.lock(); guard sendFrames && !postingFrame else { frameLock.unlock(); return }; postingFrame = true; frameLock.unlock()
        var req = URLRequest(url: URL(string: "http://127.0.0.1:8770/frame")!); req.httpMethod = "POST"; req.httpBody = data; req.timeoutInterval = 2
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization"); req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        session.dataTask(with: req) { [weak self] _, _, _ in guard let self else { return }; self.frameLock.lock(); self.postingFrame = false; self.frameLock.unlock() }.resume()
    }
    func shutdown(completion: @escaping () -> Void) {
        shuttingDown = true; timer?.invalidate(); player.pause()
        frameLock.lock(); sendFrames = false; frameLock.unlock()
        request("/shutdown", data: [:]) { [weak self] _, _ in
            if self?.process?.isRunning == true { self?.process?.terminate() }
            completion()
        }
    }
    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
}
final class FrameRelay: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    weak var network: NetworkVideoModel?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var previous = Date.distantPast
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let network, network.acceptsFrame() else { return }
        let now = Date()
        guard now.timeIntervalSince(previous) >= 0.1 else { return }
        previous = now
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        autoreleasepool {
            let image = CIImage(cvPixelBuffer: buffer)
            let scale = min(1, min(1280 / image.extent.width, 720 / image.extent.height))
            let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if let data = context.jpegRepresentation(of: scaled, colorSpace: CGColorSpaceCreateDeviceRGB(), options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.65]) { network.postJPEG(data) }
        }
    }
}
struct NetworkPreview: NSViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    let windowController: ViewerWindowController
    func makeNSView(context: Context) -> NetworkPlayerView {
        let view = NetworkPlayerView(); view.wantsLayer = true; view.layer?.backgroundColor = NSColor.black.cgColor; view.layer?.masksToBounds = true
        view.layer?.addSublayer(view.playerLayer); view.playerLayer.player = player
        view.windowChanged = { [weak windowController] window in windowController?.window = window }
        return view
    }
    func updateNSView(_ view: NetworkPlayerView, context: Context) { view.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect }
}
final class NetworkPlayerView: NSView {
    let playerLayer = AVPlayerLayer()
    var windowChanged: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); windowChanged?(window) }
    override func layout() { super.layout(); playerLayer.frame = bounds }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); if event.clickCount == 2 { window?.toggleFullScreen(nil) } }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 && window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) } else { super.keyDown(with: event) } }
}
