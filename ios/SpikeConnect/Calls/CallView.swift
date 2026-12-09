import SwiftUI
#if canImport(WebRTC)
import WebRTC
#endif

/// Full-screen Voice & Video call UI matching Spike Connect's quiet-ink design.
/// Adapts cleanly to both portrait and compact-height landscape orientations.
struct CallView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject var calls: CallManager

    private var isCompactLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            SpikeColor.markBg.ignoresSafeArea()

            if let ui = calls.ui {
                #if canImport(WebRTC)
                if ui.video, let remote = calls.remoteVideoTrack {
                    RTCVideoSurface(track: remote)
                        .ignoresSafeArea()
                }
                #endif

                if isCompactLandscape && !ui.video {
                    // Landscape voice-call layout: identity on left, controls on right
                    HStack(spacing: 40) {
                        VStack(spacing: 14) {
                            AvatarView(text: ui.name, size: 88)
                                .overlay(
                                    Circle()
                                        .stroke(SpikeColor.mark.opacity(ui.status == "connected" ? 0.6 : 0.25), lineWidth: 2)
                                )
                            callHeader(ui)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 20) {
                            if ui.incoming && ui.status == "ringing" {
                                incomingControls
                            } else {
                                activeControls(ui, compact: true)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 36)
                    .padding(.vertical, 20)
                } else {
                    VStack(spacing: 0) {
                        callHeader(ui)
                            .padding(.top, isCompactLandscape ? 16 : 44)

                        Spacer()

                        if !ui.video {
                            AvatarView(text: ui.name, size: 112)
                                .overlay(
                                    Circle()
                                        .stroke(SpikeColor.mark.opacity(ui.status == "connected" ? 0.6 : 0.25), lineWidth: 2)
                                )
                            Spacer()
                        }

                        if ui.incoming && ui.status == "ringing" {
                            incomingControls
                        } else {
                            activeControls(ui, compact: isCompactLandscape)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, isCompactLandscape ? 18 : 36)
                }

                // Picture-in-picture local camera preview
                #if canImport(WebRTC)
                if ui.video, !ui.camOff, let local = calls.localVideoTrack {
                    VStack {
                        HStack {
                            Spacer()
                            RTCVideoSurface(track: local, mirror: true)
                                .frame(width: isCompactLandscape ? 140 : 108, height: isCompactLandscape ? 92 : 156)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(.white.opacity(0.25), lineWidth: 1)
                                )
                                .padding(.trailing, 16)
                                .padding(.top, 16)
                        }
                        Spacer()
                    }
                }
                #endif
            }
        }
        .preferredColorScheme(.dark)
    }

    private func callHeader(_ ui: CallUIState) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(ui.name)
                    .font(SpikeFont.semibold(isCompactLandscape ? 22 : 24))
                    .foregroundStyle(.white)
                if ui.verified {
                    VerifiedBadge(size: 18)
                }
            }

            statusLine(ui)

            if !ui.code.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(SpikeColor.mark)
                    Text("Call code: \(ui.code)")
                        .font(SpikeFont.monoMedium(13))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(.white.opacity(0.12)))
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private func statusLine(_ ui: CallUIState) -> some View {
        if ui.reconnecting {
            Text("Reconnecting…")
                .font(SpikeFont.medium(15))
                .foregroundStyle(SpikeColor.amberBorder)
        } else if ui.status == "connected", let connectedAt = ui.connectedAt {
            TimelineView(.periodic(from: connectedAt, by: 1)) { ctx in
                let secs = max(0, Int(ctx.date.timeIntervalSince(connectedAt)))
                Text(String(format: "%02d:%02d", secs / 60, secs % 60))
                    .font(SpikeFont.monoMedium(15))
                    .foregroundStyle(SpikeColor.mark)
            }
        } else {
            let label = switch ui.status {
            case "calling": "Calling…"
            case "ringing": ui.video ? "Incoming video call…" : "Incoming call…"
            case "connecting": "Connecting…"
            default: ui.status.capitalized
            }
            Text(label)
                .font(SpikeFont.regular(15))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    private var incomingControls: some View {
        HStack(spacing: 48) {
            callCircleButton(
                icon: "phone.down.fill",
                label: "Decline",
                bg: SpikeColor.danger,
                fg: .white
            ) {
                calls.declineIncomingCall()
            }

            callCircleButton(
                icon: "phone.fill",
                label: "Accept",
                bg: SpikeColor.teal,
                fg: .white
            ) {
                calls.acceptIncomingCall()
            }
        }
    }

    private func activeControls(_ ui: CallUIState, compact: Bool = false) -> some View {
        Group {
            if compact && ui.video {
                // Single horizontal bar in landscape video calls so video stays unobstructed
                HStack(spacing: 18) {
                    callCircleButton(icon: ui.muted ? "mic.slash.fill" : "mic.fill", label: ui.muted ? "Unmute" : "Mute", bg: ui.muted ? .white : .white.opacity(0.16), fg: ui.muted ? SpikeColor.markBg : .white, size: 50) { calls.toggleMute() }
                    callCircleButton(icon: ui.speakerOn ? "speaker.wave.3.fill" : "speaker.wave.1.fill", label: "Speaker", bg: ui.speakerOn ? .white : .white.opacity(0.16), fg: ui.speakerOn ? SpikeColor.markBg : .white, size: 50) { calls.toggleSpeaker() }
                    callCircleButton(icon: ui.camOff ? "video.slash.fill" : "video.fill", label: ui.camOff ? "Cam off" : "Camera", bg: ui.camOff ? .white : .white.opacity(0.16), fg: ui.camOff ? SpikeColor.markBg : .white, size: 50) { calls.toggleCamera() }
                    callCircleButton(icon: "arrow.triangle.2.circlepath.camera.fill", label: "Flip", bg: .white.opacity(0.16), fg: .white, size: 50) { calls.flipCamera() }
                    callCircleButton(icon: "phone.down.fill", label: "End", bg: SpikeColor.danger, fg: .white, size: 54) { calls.hangup() }
                }
            } else {
                VStack(spacing: compact ? 16 : 24) {
                    HStack(spacing: 24) {
                        callCircleButton(
                            icon: ui.muted ? "mic.slash.fill" : "mic.fill",
                            label: ui.muted ? "Unmute" : "Mute",
                            bg: ui.muted ? .white : .white.opacity(0.16),
                            fg: ui.muted ? SpikeColor.markBg : .white,
                            size: compact ? 52 : 58
                        ) {
                            calls.toggleMute()
                        }

                        callCircleButton(
                            icon: ui.speakerOn ? "speaker.wave.3.fill" : "speaker.wave.1.fill",
                            label: "Speaker",
                            bg: ui.speakerOn ? .white : .white.opacity(0.16),
                            fg: ui.speakerOn ? SpikeColor.markBg : .white,
                            size: compact ? 52 : 58
                        ) {
                            calls.toggleSpeaker()
                        }

                        if ui.video {
                            callCircleButton(
                                icon: ui.camOff ? "video.slash.fill" : "video.fill",
                                label: ui.camOff ? "Cam off" : "Camera",
                                bg: ui.camOff ? .white : .white.opacity(0.16),
                                fg: ui.camOff ? SpikeColor.markBg : .white,
                                size: compact ? 52 : 58
                            ) {
                                calls.toggleCamera()
                            }

                            callCircleButton(
                                icon: "arrow.triangle.2.circlepath.camera.fill",
                                label: "Flip",
                                bg: .white.opacity(0.16),
                                fg: .white,
                                size: compact ? 52 : 58
                            ) {
                                calls.flipCamera()
                            }
                        }
                    }

                    callCircleButton(
                        icon: "phone.down.fill",
                        label: "End",
                        bg: SpikeColor.danger,
                        fg: .white,
                        size: compact ? 58 : 68
                    ) {
                        calls.hangup()
                    }
                }
            }
        }
    }

    private func callCircleButton(
        icon: String,
        label: String,
        bg: Color,
        fg: Color,
        size: CGFloat = 58,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(fg)
                    .frame(width: size, height: size)
                    .background(Circle().fill(bg))
                Text(label)
                    .font(SpikeFont.regular(12))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .buttonStyle(.plain)
    }
}

#if canImport(WebRTC)
struct RTCVideoSurface: UIViewRepresentable {
    let track: RTCVideoTrack
    var mirror: Bool = false

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFill
        if mirror {
            view.transform = CGAffineTransform(scaleX: -1, y: 1)
        }
        track.add(view)
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {}

    static func dismantleUIView(_ uiView: RTCMTLVideoView, coordinator: ()) {}
}
#endif
