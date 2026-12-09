import AVFoundation
import CallKit
import CryptoKit
import Foundation
import SwiftUI
#if canImport(WebRTC)
import WebRTC
#endif

/// What the call screen displays, matching Android's `CallUi` (`Calls.kt`).
struct CallUIState: Equatable {
    let callId: String
    let name: String
    let incoming: Bool
    /// "calling", "ringing", "connecting", "connected"
    var status: String
    var connectedAt: Date? = nil
    var muted: Bool = false
    var speakerOn: Bool = false
    var held: Bool = false
    var reconnecting: Bool = false
    var code: String = ""
    var verified: Bool = false
    var video: Bool = false
    var camOff: Bool = false
}

struct IceServerDTO: Decodable {
    let urls: [String]
    let username: String
    let credential: String
}

/// Manages Voice & Video Calls (ADR 0028):
/// - Rust engine (`spike-app`) carries all E2EE signalling (`call_wait`, `call_start`, `call_accept`, `call_ice`, …).
/// - `CallManager` owns WebRTC media, AVAudioSession, and CallKit integration.
@MainActor
final class CallManager: NSObject, ObservableObject {
    static let shared = CallManager()

    @Published var ui: CallUIState?
    @Published var lastEndedNotice: String?
    @Published var callsRelayOnly: Bool = UserDefaults.standard.bool(forKey: "spike_calls_relay_only") {
        didSet { UserDefaults.standard.set(callsRelayOnly, forKey: "spike_calls_relay_only") }
    }

    #if canImport(WebRTC)
    @Published var localVideoTrack: RTCVideoTrack?
    @Published var remoteVideoTrack: RTCVideoTrack?

    private var factory: RTCPeerConnectionFactory?
    private var pc: RTCPeerConnection?
    private var localAudioTrack: RTCAudioTrack?
    private var videoCapturer: RTCCameraVideoCapturer?
    private var videoSource: RTCVideoSource?
    private var usingFrontCamera = true
    #endif

    private let callController = CXCallController()
    private lazy var provider: CXProvider = {
        let cfg = CXProviderConfiguration()
        cfg.supportsVideo = true
        cfg.maximumCallsPerCallGroup = 1
        cfg.maximumCallGroups = 1
        cfg.supportedHandleTypes = [.generic]
        let p = CXProvider(configuration: cfg)
        p.setDelegate(self, queue: nil)
        return p
    }()

    private var activeCallUUID: UUID?
    private var pendingOfferSDP: String?
    private var pendingRemoteICE: [String] = []
    private var localICEBuffer: [String] = []
    private var remoteDescriptionSet = false
    private var signallingReady = false
    private var iceFlushTask: Task<Void, Never>?
    private var waitLoopTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var restarted = false

    private weak var appModel: AppModel?

    private override init() {
        super.init()
    }

    func attach(model: AppModel) {
        self.appModel = model
    }

    #if DEBUG
    func setDemoUI(_ state: CallUIState?) {
        self.ui = state
    }
    #endif

    func startListening() {
        guard waitLoopTask == nil else { return }
        waitLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    let events = try await Bridge.shared.arr("call_wait", args: ["ms": 15_000])
                    if Task.isCancelled { break }
                    for ev in events {
                        await self.handleEvent(ev)
                    }
                } catch {
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: .milliseconds(1500))
                }
            }
        }
    }

    func stopListening() {
        waitLoopTask?.cancel()
        waitLoopTask = nil
        endLocal(notice: nil)
    }

    // MARK: - Outgoing & Incoming Actions

    func startCall(to name: String, video: Bool, verified: Bool) {
        guard ui == nil else { return }
        Task {
            let micOk = await requestAudioPermission()
            guard micOk else {
                appModel?.showNotice("Microphone permission is required for calls.")
                return
            }
            if video {
                _ = await requestCameraPermission()
            }

            let uuid = UUID()
            activeCallUUID = uuid
            signallingReady = false
            restarted = false
            ui = CallUIState(
                callId: uuid.uuidString,
                name: name,
                incoming: false,
                status: "calling",
                speakerOn: video,
                verified: verified,
                video: video
            )

            // Report outgoing call to CallKit (best-effort; Simulator may reject CXStartCallAction silently).
            let handle = CXHandle(type: .generic, value: name)
            let startAction = CXStartCallAction(call: uuid, handle: handle)
            startAction.isVideo = video
            callController.request(CXTransaction(action: startAction)) { _ in }

            do {
                let servers = await fetchIceServers()
                try setupPeerConnection(video: video, iceServers: servers)
                let offerSDP = try await createOffer(video: video)
                let startedCallId = try await Bridge.shared.str("call_start", args: [
                    "name": name,
                    "video": video,
                    "sdp": offerSDP,
                ])
                if var cur = ui {
                    cur = CallUIState(
                        callId: startedCallId,
                        name: cur.name,
                        incoming: false,
                        status: "calling",
                        speakerOn: cur.speakerOn,
                        verified: cur.verified,
                        video: cur.video
                    )
                    ui = cur
                }
                signallingReady = true
                flushICE()
            } catch let err as BridgeError {
                endLocal(notice: err.message)
            } catch {
                endLocal(notice: error.localizedDescription)
            }
        }
    }

    func acceptIncomingCall() {
        guard var current = ui, current.incoming, let offer = pendingOfferSDP else { return }
        current.status = "connecting"
        ui = current

        Task {
            let micOk = await requestAudioPermission()
            guard micOk else {
                declineIncomingCall()
                appModel?.showNotice("Microphone permission is required to answer calls.")
                return
            }
            if current.video {
                _ = await requestCameraPermission()
            }
            do {
                let servers = await fetchIceServers()
                try setupPeerConnection(video: current.video, iceServers: servers)
                try await setRemoteSDP(type: "offer", sdp: offer)
                let answerSDP = try await createAnswer(video: current.video)
                _ = try await Bridge.shared.call("call_accept", args: ["sdp": answerSDP])
                signallingReady = true
                updateSASCode()
                flushICE()
                drainPendingRemoteICE()
                if let uuid = activeCallUUID {
                    provider.reportOutgoingCall(with: uuid, connectedAt: Date())
                }
            } catch let err as BridgeError {
                endLocal(notice: err.message)
            } catch {
                endLocal(notice: error.localizedDescription)
            }
        }
    }

    func declineIncomingCall() {
        Task {
            _ = try? await Bridge.shared.call("call_decline", args: ["all": false])
        }
        endLocal(notice: nil)
    }

    func hangup() {
        Task {
            _ = try? await Bridge.shared.call("call_hangup")
        }
        endLocal(notice: nil)
    }

    func toggleMute() {
        guard var cur = ui else { return }
        cur.muted.toggle()
        ui = cur
        #if canImport(WebRTC)
        localAudioTrack?.isEnabled = !cur.muted
        #endif
    }

    func toggleSpeaker() {
        guard var cur = ui else { return }
        cur.speakerOn.toggle()
        ui = cur
        configureAudioRoute(speaker: cur.speakerOn)
    }

    func toggleCamera() {
        guard var cur = ui, cur.video else { return }
        cur.camOff.toggle()
        ui = cur
        #if canImport(WebRTC)
        localVideoTrack?.isEnabled = !cur.camOff
        #endif
    }

    func flipCamera() {
        #if canImport(WebRTC)
        guard ui?.video == true else { return }
        usingFrontCamera.toggle()
        startCameraCapture(front: usingFrontCamera)
        #endif
    }

    /// Called by `PushManager` when a PushKit VoIP push wakes the app (Apple requires immediate CallKit report).
    func reportIncomingVoIPCall(uuid: UUID, callerName: String, hasVideo: Bool, completion: @escaping () -> Void) {
        activeCallUUID = uuid
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: callerName)
        update.localizedCallerName = callerName
        update.hasVideo = hasVideo
        update.supportsHolding = false
        provider.reportNewIncomingCall(with: uuid, update: update) { _ in
            completion()
        }
    }

    // MARK: - Rust Signalling Events

    private func handleEvent(_ ev: [String: Any]) async {
        guard let type = ev["type"] as? String else { return }
        switch type {
        case "ring":
            let callId = ev["call"] as? String ?? UUID().uuidString
            let name = ev["name"] as? String ?? "Unknown"
            let video = ev["video"] as? Bool ?? false
            let sdp = ev["sdp"] as? String ?? ""
            let glare = ev["glare"] as? Bool ?? false

            pendingOfferSDP = sdp
            let verified = appModel?.overview?.contacts.first(where: { $0.name == name })?.verified ?? false
            ui = CallUIState(
                callId: callId,
                name: name,
                incoming: true,
                status: "ringing",
                speakerOn: video,
                verified: verified,
                video: video
            )

            if glare {
                acceptIncomingCall()
            } else {
                let uuid = activeCallUUID ?? UUID()
                activeCallUUID = uuid
                let update = CXCallUpdate()
                update.remoteHandle = CXHandle(type: .generic, value: name)
                update.localizedCallerName = name
                update.hasVideo = video
                provider.reportNewIncomingCall(with: uuid, update: update) { _ in }
            }

        case "stop_ringing":
            if ui?.status == "ringing" {
                endLocal(notice: nil)
            }

        case "connect":
            let sdp = ev["sdp"] as? String ?? ""
            if var cur = ui {
                cur.status = "connecting"
                ui = cur
            }
            do {
                try await setRemoteSDP(type: "answer", sdp: sdp)
                updateSASCode()
                drainPendingRemoteICE()
            } catch {
                endLocal(notice: "Could not connect media: \(error.localizedDescription)")
            }

        case "remote_ice":
            let candidates = ev["candidates"] as? [String] ?? []
            if remoteDescriptionSet {
                addRemoteICE(candidates)
            } else {
                pendingRemoteICE.append(contentsOf: candidates)
            }

        case "restart":
            let sdp = ev["sdp"] as? String ?? ""
            do {
                try await setRemoteSDP(type: "offer", sdp: sdp)
                let answer = try await createAnswer(video: ui?.video ?? false)
                _ = try await Bridge.shared.call("call_restart_answer", args: ["sdp": answer])
                updateSASCode()
                drainPendingRemoteICE()
            } catch {
                // Keep call alive until timeout
            }

        case "restart_answer":
            let sdp = ev["sdp"] as? String ?? ""
            try? await setRemoteSDP(type: "answer", sdp: sdp)
            updateSASCode()
            drainPendingRemoteICE()

        case "restart_ask":
            await performICERestart()

        case "ended":
            let result = ev["result"] as? String ?? "completed"
            let notice: String? = switch result {
            case "declined": "Call declined."
            case "busy": "Line busy."
            case "no_answer": "No answer."
            case "failed": "Call failed to connect."
            case "answered_elsewhere": "Answered on another device."
            default: nil
            }
            endLocal(notice: notice)

        default:
            break
        }
    }

    private func endLocal(notice: String?) {
        iceFlushTask?.cancel()
        iceFlushTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil

        if let uuid = activeCallUUID {
            provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
            let endAction = CXEndCallAction(call: uuid)
            callController.request(CXTransaction(action: endAction)) { _ in }
            activeCallUUID = nil
        }

        #if canImport(WebRTC)
        videoCapturer?.stopCapture()
        videoCapturer = nil
        videoSource = nil
        localVideoTrack = nil
        remoteVideoTrack = nil
        localAudioTrack = nil
        pc?.close()
        pc = nil
        #endif

        pendingOfferSDP = nil
        pendingRemoteICE.removeAll()
        localICEBuffer.removeAll()
        remoteDescriptionSet = false
        signallingReady = false
        restarted = false
        ui = nil

        if let notice {
            lastEndedNotice = notice
            appModel?.showNotice(notice)
        }
    }

    // MARK: - WebRTC Implementation

    private func fetchIceServers() async -> [IceServerDTO] {
        (try? await Bridge.shared.decode([IceServerDTO].self, command: "call_ice_servers")) ?? []
    }

    private func setupPeerConnection(video: Bool, iceServers: [IceServerDTO]) throws {
        #if canImport(WebRTC)
        if factory == nil {
            RTCInitializeSSL()
            factory = RTCPeerConnectionFactory(
                encoderFactory: RTCDefaultVideoEncoderFactory(),
                decoderFactory: RTCDefaultVideoDecoderFactory()
            )
        }
        guard let factory else {
            throw BridgeError(message: "Could not initialize WebRTC.")
        }

        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.iceServers = iceServers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        if !iceServers.isEmpty && callsRelayOnly {
            config.iceTransportPolicy = .relay
        }

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw BridgeError(message: "Could not create peer connection.")
        }
        self.pc = peer
        remoteDescriptionSet = false
        pendingRemoteICE.removeAll()
        localICEBuffer.removeAll()

        let audioSource = factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let audioTrack = factory.audioTrack(with: audioSource, trackId: "audio0")
        peer.add(audioTrack, streamIds: ["spike"])
        self.localAudioTrack = audioTrack

        if video {
            let vSource = factory.videoSource()
            let vTrack = factory.videoTrack(with: vSource, trackId: "video0")
            peer.add(vTrack, streamIds: ["spike"])
            self.videoSource = vSource
            self.localVideoTrack = vTrack
            self.videoCapturer = RTCCameraVideoCapturer(delegate: vSource)
            usingFrontCamera = true
            startCameraCapture(front: true)
        }

        configureAudioRoute(speaker: video)
        #else
        throw BridgeError(message: "WebRTC.xcframework is not linked. Run ./ios/fetch-webrtc.sh and rebuild.")
        #endif
    }

    #if canImport(WebRTC)
    private func startCameraCapture(front: Bool) {
        guard let capturer = videoCapturer else { return }
        let devices = RTCCameraVideoCapturer.captureDevices()
        let desired: AVCaptureDevice.Position = front ? .front : .back
        guard let device = devices.first(where: { $0.position == desired }) ?? devices.first else { return }
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        let format = formats.first(where: {
            let dim = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return dim.width >= 1280 && dim.height >= 720
        }) ?? formats.last
        guard let format else { return }
        let fps = format.videoSupportedFrameRateRanges.first?.maxFrameRate ?? 30
        capturer.startCapture(with: device, format: format, fps: min(Int(fps), 30))
    }
    #endif

    private func createOffer(video: Bool, iceRestart: Bool = false) async throws -> String {
        #if canImport(WebRTC)
        guard let pc else { throw BridgeError(message: "No active peer connection.") }
        var mandatory: [String: String] = [
            "OfferToReceiveAudio": "true",
            "OfferToReceiveVideo": video ? "true" : "false",
        ]
        if iceRestart {
            mandatory["IceRestart"] = "true"
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: mandatory, optionalConstraints: nil)
        let desc: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.offer(for: constraints) { sdp, err in
                if let err { cont.resume(throwing: err) }
                else if let sdp { cont.resume(returning: sdp) }
                else { cont.resume(throwing: BridgeError(message: "Empty SDP offer.")) }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(desc) { err in
                if let err { cont.resume(throwing: err) }
                else { cont.resume(returning: ()) }
            }
        }
        return desc.sdp
        #else
        throw BridgeError(message: "WebRTC unavailable.")
        #endif
    }

    private func createAnswer(video: Bool) async throws -> String {
        #if canImport(WebRTC)
        guard let pc else { throw BridgeError(message: "No active peer connection.") }
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "true",
                "OfferToReceiveVideo": video ? "true" : "false",
            ],
            optionalConstraints: nil
        )
        let desc: RTCSessionDescription = try await withCheckedThrowingContinuation { cont in
            pc.answer(for: constraints) { sdp, err in
                if let err { cont.resume(throwing: err) }
                else if let sdp { cont.resume(returning: sdp) }
                else { cont.resume(throwing: BridgeError(message: "Empty SDP answer.")) }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(desc) { err in
                if let err { cont.resume(throwing: err) }
                else { cont.resume(returning: ()) }
            }
        }
        return desc.sdp
        #else
        throw BridgeError(message: "WebRTC unavailable.")
        #endif
    }

    private func setRemoteSDP(type: String, sdp: String) async throws {
        #if canImport(WebRTC)
        guard let pc else { return }
        let sdpType: RTCSdpType = (type == "offer") ? .offer : .answer
        let desc = RTCSessionDescription(type: sdpType, sdp: sdp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(desc) { err in
                if let err { cont.resume(throwing: err) }
                else { cont.resume(returning: ()) }
            }
        }
        remoteDescriptionSet = true
        #endif
    }

    private func addRemoteICE(_ candidates: [String]) {
        #if canImport(WebRTC)
        guard let pc else { return }
        for sdp in candidates {
            let c = RTCIceCandidate(sdp: sdp, sdpMLineIndex: 0, sdpMid: "0")
            pc.add(c) { _ in }
        }
        #endif
    }

    private func drainPendingRemoteICE() {
        let queued = pendingRemoteICE
        pendingRemoteICE.removeAll()
        addRemoteICE(queued)
    }

    private func flushICE() {
        guard signallingReady, !localICEBuffer.isEmpty else { return }
        let batch = Array(localICEBuffer.prefix(16))
        localICEBuffer.removeFirst(min(16, localICEBuffer.count))
        Task {
            _ = try? await Bridge.shared.call("call_ice", args: ["candidates": batch])
            if !self.localICEBuffer.isEmpty {
                self.flushICE()
            }
        }
    }

    private func performICERestart() async {
        guard let cur = ui, !restarted else { return }
        restarted = true
        if cur.incoming {
            _ = try? await Bridge.shared.call("call_restart_ask")
        } else if let sdp = try? await createOffer(video: cur.video, iceRestart: true) {
            _ = try? await Bridge.shared.call("call_restart", args: ["sdp": sdp])
        }
    }

    // MARK: - 4-digit SAS Call Verification Code (matches Android Calls.kt)

    static func computeSASCode(localSDP: String?, remoteSDP: String?) -> String {
        guard let a = extractFingerprint(localSDP),
              let b = extractFingerprint(remoteSDP),
              !a.isEmpty, !b.isEmpty else {
            return ""
        }
        let joined = [a, b].sorted().joined(separator: "|")
        let digest = Array(SHA256.hash(data: Data(joined.utf8)))
        let v: UInt32 = (UInt32(digest[0]) << 24)
            | (UInt32(digest[1]) << 16)
            | (UInt32(digest[2]) << 8)
            | UInt32(digest[3])
        return String(format: "%04u", v % 10_000)
    }

    private static func extractFingerprint(_ sdp: String?) -> String? {
        guard let sdp else { return nil }
        for line in sdp.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("a=fingerprint:sha-256 ") {
                return String(trimmed.dropFirst("a=fingerprint:sha-256 ".count)).uppercased()
            }
        }
        return nil
    }

    private func updateSASCode() {
        #if canImport(WebRTC)
        let code = Self.computeSASCode(
            localSDP: pc?.localDescription?.sdp,
            remoteSDP: pc?.remoteDescription?.sdp
        )
        if !code.isEmpty, var cur = ui {
            cur.code = code
            ui = cur
        }
        #endif
    }

    // MARK: - Audio & Permissions

    private func configureAudioRoute(speaker: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: speaker ? .videoChat : .voiceChat,
                options: [.allowBluetooth, .allowBluetoothA2DP]
            )
            try session.setActive(true)
            try session.overrideOutputAudioPort(speaker ? .speaker : .none)
        } catch {
            // Non-fatal on Simulator
        }
    }

    private func requestAudioPermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }

    private func requestCameraPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .video) { ok in cont.resume(returning: ok) }
            }
        default: return false
        }
    }
}

// MARK: - CXProviderDelegate

extension CallManager: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in
            self.endLocal(notice: nil)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor in
            self.acceptIncomingCall()
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor in
            if self.ui?.status == "ringing" {
                self.declineIncomingCall()
            } else {
                self.hangup()
            }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor in
            if var cur = self.ui {
                cur.muted = action.isMuted
                self.ui = cur
                #if canImport(WebRTC)
                self.localAudioTrack?.isEnabled = !action.isMuted
                #endif
            }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        #if canImport(WebRTC)
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        #endif
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        #if canImport(WebRTC)
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
        #endif
    }
}

// MARK: - RTCPeerConnectionDelegate

#if canImport(WebRTC)
extension CallManager: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let sdp = candidate.sdp
        Task { @MainActor in
            self.localICEBuffer.append(sdp)
            self.iceFlushTask?.cancel()
            self.iceFlushTask = Task {
                try? await Task.sleep(for: .milliseconds(50))
                if !Task.isCancelled {
                    self.flushICE()
                }
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        if let videoTrack = rtpReceiver.track as? RTCVideoTrack {
            Task { @MainActor in
                self.remoteVideoTrack = videoTrack
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor in
            switch newState {
            case .connected:
                self.reconnectTask?.cancel()
                self.restarted = false
                if var cur = self.ui {
                    cur.reconnecting = false
                    cur.status = "connected"
                    if cur.connectedAt == nil { cur.connectedAt = Date() }
                    self.ui = cur
                }
                self.updateSASCode()
            case .disconnected:
                if var cur = self.ui, cur.connectedAt != nil {
                    cur.reconnecting = true
                    self.ui = cur
                    self.reconnectTask?.cancel()
                    self.reconnectTask = Task {
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled {
                            await self.performICERestart()
                        }
                    }
                }
            case .failed:
                if self.ui?.connectedAt != nil && !self.restarted {
                    await self.performICERestart()
                } else {
                    _ = try? await Bridge.shared.call("call_fail")
                    self.endLocal(notice: "Call failed: the devices could not connect.")
                }
            default:
                break
            }
        }
    }
}
#endif
