import AppKit
import AVKit
import SwiftUI

/// 再生ウインドウ（VLC の操作感 + Roon のシグナルパス）
struct PlayerWindow: View {
    @Environment(PlayerModel.self) private var player
    @Environment(MacUI.self) private var ui
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("seekStep") private var seekStep = 10

    @State private var controlsVisible = true
    @State private var overControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var panel: PlayerPanel?
    @State private var scrubTime: Double?
    @State private var hud: PlayerHUD?
    @State private var hudTask: Task<Void, Never>?
    @State private var isFullScreen = false
    @State private var sizedFor: String?
    @State private var scrollAccumulator: CGFloat = 0
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                MacVideoHost(view: player.engine?.view, generation: player.engineGeneration) {
                    player.fit = player.fit   // VLC のクロップは表示サイズに依存するので掛け直す
                }

                if let text = player.subtitleText {
                    VStack {
                        Spacer()
                        SubtitleOverlayText(text: text, scale: min(2.2, max(1, geo.size.height / 560)))
                            .padding(.horizontal, 40)
                            .padding(.bottom, showControls ? 130 : 44)
                    }
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.2), value: showControls)
                }

                if player.isBuffering && player.errorMessage == nil {
                    ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
                }

                EventCatcher(
                    onClick: { player.togglePlay(); poke() },
                    onDoubleClick: { ui.toggleFullScreen() },
                    onScroll: handleScroll,
                    onMove: { poke() },
                    onExit: { if player.isPlaying && !overControls { hide(after: 0.4) } }
                )

                controls(size: geo.size)
                    .opacity(showControls ? 1 : 0)
                    .allowsHitTesting(showControls)
                    .animation(.easeInOut(duration: 0.25), value: showControls)

                if let panel {
                    HStack {
                        Spacer()
                        PlayerPanelView(panel: panel, viewSize: geo.size, scale: NSScreen.main?.backingScaleFactor ?? 2) {
                            withAnimation(.spring(duration: 0.3)) { self.panel = nil }
                        }
                        .frame(width: 360)
                        .frame(maxHeight: max(200, geo.size.height - 200))
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))
                        .padding(.trailing, 18)
                        .padding(.top, 50)
                        .padding(.bottom, 90)
                        .onHover { overControls = $0; if $0 { poke() } }
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                overlays
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 480, minHeight: 270)
        .background(WindowAccessor { window in configure(window) })
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down, action: handleKey)
        .onAppear { focused = true; poke() }
        .onDisappear {
            // PiP 中はウインドウを閉じても再生を続ける
            if !player.pipActive { player.close() }
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        .onChange(of: player.isPresented) { _, presented in
            if !presented {
                if let w = ui.playerWindow, w.isVisible { w.close() } else { dismissWindow(id: "player") }
            }
        }
        .onChange(of: player.isPlaying) { _, playing in
            if playing { hide(after: 2.5) } else { poke(autoHide: false) }
        }
        .task(id: player.item?.id) { await fitWindowToVideo() }
        .navigationTitle(windowTitle)
        .dropDestination(for: URL.self) { urls, _ in
            player.open(urls)
            return true
        }
        .animation(.spring(duration: 0.35), value: player.toast)
        .animation(.spring(duration: 0.35), value: player.upNext?.id)
        .animation(.spring(duration: 0.35), value: player.resumedFrom)
        .animation(.spring(duration: 0.3), value: hud)
        .preferredColorScheme(.dark)
    }

    private var showControls: Bool {
        controlsVisible || !player.isPlaying || scrubTime != nil || panel != nil || player.errorMessage != nil
    }

    private var windowTitle: String {
        guard let item = player.item else { return "Kinora" }
        if let show = item.showTitle { return "\(show) — \(item.episodeLabel)" }
        return item.title
    }

    // MARK: コントロール

    private func controls(size: CGSize) -> some View {
        VStack(spacing: 0) {
            topBar
            Spacer()
            if !player.isPlaying && player.errorMessage == nil && scrubTime == nil && !player.isBuffering {
                Button { player.togglePlay() } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 34, weight: .bold))
                        .frame(width: 84, height: 84)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("再生")
            }
            Spacer()
            bottomBar(width: size.width)
        }
        .background {
            VStack {
                LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom).frame(height: 120)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 160)
            }
            .allowsHitTesting(false)
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.item?.showTitle ?? player.item?.title ?? "").font(.title3.weight(.bold)).lineLimit(1)
                Text(subtitleLine).font(.callout).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer()
            if let path = player.signalPath(viewSize: CGSize(width: 1920, height: 1080), scale: 1) {
                Button { togglePanel(.signal) } label: {
                    HStack(spacing: 7) {
                        Circle().fill(path.overall.color).frame(width: 9, height: 9).shadow(color: path.overall.color, radius: 4)
                        Text(player.engineKind == .vlc ? "libVLC" : "AVFoundation").font(.caption.weight(.bold))
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(.glass)
                .help("シグナルパス")
            }
            if player.engineKind == .avfoundation {
                RoutePickerButton(player: player.avPlayer).frame(width: 28, height: 28).help("AirPlay")
            }
            if player.supportsPiP {
                Button { player.togglePiP() } label: { Image(systemName: "pip.enter") }
                    .buttonStyle(.glass)
                    .help("ピクチャ・イン・ピクチャ")
                    .accessibilityLabel("ピクチャ・イン・ピクチャ")
            }
        }
        .padding(.leading, isFullScreen ? 24 : 84)   // 信号機ボタンを避ける
        .padding(.trailing, 18)
        .padding(.top, 12)
        .onHover { overControls = $0 }
    }

    private var subtitleLine: String {
        guard let item = player.item else { return "" }
        var parts: [String] = []
        if item.showTitle != nil { parts.append(item.episodeLabel) }
        if let c = player.currentChapter, player.chapters.count > 1 { parts.append(c.title) }
        if let f = item.format { parts.append(f.technicalSummary) }
        return parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    private func bottomBar(width: CGFloat) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text(Fmt.time(scrubTime ?? player.time)).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                MacScrubber(time: player.time, duration: player.duration, chapters: player.chapters,
                            loopA: player.loopA, loopB: player.loopB, scrubTime: $scrubTime) { player.seek(to: $0) }
                Text("-" + Fmt.time(max(0, player.duration - (scrubTime ?? player.time)))).monospacedDigit().frame(minWidth: 58, alignment: .leading)
            }
            .font(.callout)

            HStack(spacing: 6) {
                Group {
                    Button { player.skip(by: -Double(seekStep)) } label: { Image(systemName: "gobackward.\(seekStep)") }
                        .help("\(seekStep) 秒戻る（←）")
                        .accessibilityLabel("\(seekStep) 秒戻る")
                    Button { player.togglePlay() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 30)
                    }
                    .help("再生 / 一時停止（スペース）")
                    .accessibilityLabel(player.isPlaying ? "一時停止" : "再生")
                    Button { player.skip(by: Double(seekStep)) } label: { Image(systemName: "goforward.\(seekStep)") }
                        .help("\(seekStep) 秒進む（→）")
                        .accessibilityLabel("\(seekStep) 秒進む")
                    if player.canPlayNext {
                        Button { player.playNext() } label: { Image(systemName: "forward.end.fill") }
                            .help("次へ（N）")
                            .accessibilityLabel("次へ")
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 38, height: 32)

                VolumeControl().padding(.leading, 8)

                Spacer(minLength: 8)

                if player.rate != 1 {
                    Text(SignalPath.rateText(player.rate)).font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                }
                if player.loopA != nil {
                    Text(player.loopB == nil ? "A–" : "A–B").font(.caption.weight(.bold)).foregroundStyle(Theme.gold)
                }

                Group {
                    panelButton(.subtitles, "captions.bubble", "字幕（V で切り替え）")
                    panelButton(.audio, "waveform", "音声（B で切り替え）")
                    panelButton(.speed, "gauge.with.dots.needle.67percent", "再生速度")
                    if !player.chapters.isEmpty { panelButton(.chapters, "list.bullet", "チャプター") }
                    panelButton(.signal, "point.3.connected.trianglepath.dotted", "シグナルパス（I）")
                    panelButton(.more, "slider.horizontal.3", "再生オプション")
                    Button { Task { await player.takeSnapshot() } } label: { Image(systemName: "camera") }
                        .help("スナップショット（⌥⌘S）")
                        .accessibilityLabel("スナップショット")
                    Button { ui.toggleFullScreen() } label: {
                        Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .help("フルスクリーン（F）")
                    .accessibilityLabel(isFullScreen ? "フルスクリーンを解除" : "フルスクリーン")
                }
                .buttonStyle(.plain)
                .frame(width: 34, height: 32)
            }
            .font(.title3)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: min(width - 36, 1000))
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.bottom, 18)
        .onHover { overControls = $0; if $0 { poke(autoHide: false) } else { poke() } }
    }

    private func panelButton(_ p: PlayerPanel, _ icon: String, _ help: String) -> some View {
        Button { togglePanel(p) } label: {
            Image(systemName: icon).foregroundStyle(panel == p ? Theme.accent : .white)
        }
        .help(help)
        .accessibilityLabel(help.components(separatedBy: "（").first ?? help)
    }

    private func togglePanel(_ p: PlayerPanel) {
        withAnimation(.spring(duration: 0.3)) { panel = panel == p ? nil : p }
    }

    // MARK: 重ね表示

    @ViewBuilder private var overlays: some View {
        if let toast = player.toast {
            VStack {
                Text(toast).font(.callout.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 64)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.move(edge: .top).combined(with: .opacity))
        }

        if let hud {
            hudView(hud).transition(.scale(scale: 0.9).combined(with: .opacity)).allowsHitTesting(false)
        }

        if let from = player.resumedFrom {
            VStack {
                Spacer()
                HStack {
                    HStack(spacing: 12) {
                        Text("\(Fmt.time(from)) から再生").font(.callout)
                        Button("最初から") { player.seek(to: 0) }.buttonStyle(.glassProminent)
                    }
                    .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    Spacer()
                }
                .padding(.leading, 24)
                .padding(.bottom, showControls ? 140 : 24)
            }
            .transition(.opacity)
        }

        if let next = player.upNext {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    UpNextCard(item: next)
                        .padding(.trailing, 24)
                        .padding(.bottom, showControls ? 140 : 24)
                }
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }

        if let error = player.errorMessage {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                Text("再生できませんでした").font(.headline)
                Text(error).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    if player.engineKind == .vlc, player.media?.vlcOnly != true {
                        Button("AVFoundation で再試行") { player.clearError(); player.switchEngine(to: .avfoundation) }.buttonStyle(.glass)
                    } else if VLCSupport.isAvailable, player.engineKind == .avfoundation {
                        Button("libVLC で再試行") { player.clearError(); player.switchEngine(to: .vlc) }.buttonStyle(.glass)
                    }
                    Button("閉じる") { player.clearError(); player.close() }.buttonStyle(.glassProminent)
                }
            }
            .padding(28)
            .frame(maxWidth: 440)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
        }
    }

    private func hudView(_ h: PlayerHUD) -> some View {
        HStack(spacing: 12) {
            switch h {
            case .volume(let v, let muted):
                Image(systemName: muted || v == 0 ? "speaker.slash.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
                    .frame(width: 26)
                ProgressBar(fraction: muted ? 0 : Double(v)).frame(width: 160)
                Text("\(muted ? 0 : Int((v * 100).rounded()))").monospacedDigit().frame(width: 34, alignment: .trailing)
            case .seek(let delta):
                Image(systemName: delta < 0 ? "backward.fill" : "forward.fill")
                Text("\(delta > 0 ? "+" : "")\(Int(delta)) 秒 · \(Fmt.time(player.time))").monospacedDigit()
            }
        }
        .font(.headline)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
    }

    private func flashHUD(_ h: PlayerHUD) {
        hud = h
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { hud = nil }
        }
    }

    // MARK: 表示・非表示

    private func poke(autoHide: Bool = true) {
        if !controlsVisible { controlsVisible = true; setTrafficLights(visible: true) }
        if autoHide && player.isPlaying { hide(after: 2.5) } else { hideTask?.cancel() }
    }

    private func hide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, player.isPlaying, !overControls, scrubTime == nil, panel == nil else { return }
            controlsVisible = false
            setTrafficLights(visible: false)
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    private func setTrafficLights(visible: Bool) {
        guard let w = ui.playerWindow, !isFullScreen else { return }
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            w.standardWindowButton(b)?.animator().alphaValue = visible ? 1 : 0
        }
    }

    // MARK: 入力

    private func handleScroll(_ dx: CGFloat, _ dy: CGFloat, _ precise: Bool) {
        poke()
        if abs(dy) >= abs(dx) {
            // 縦スクロール: 音量（VLC と同じ）
            let step: Float = precise ? Float(dy) * 0.004 : (dy > 0 ? 0.05 : -0.05)
            player.volume = min(1, max(0, player.volume + step))
            if player.isMuted && step > 0 { player.isMuted = false }
            flashHUD(.volume(player.volume, player.isMuted))
        } else {
            // 横スクロール: シーク
            scrollAccumulator += dx
            let threshold: CGFloat = precise ? 24 : 1
            if abs(scrollAccumulator) >= threshold {
                let delta: Double = scrollAccumulator > 0 ? 5 : -5
                scrollAccumulator = 0
                player.skip(by: delta)
                flashHUD(.seek(delta))
            }
        }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let shift = press.modifiers.contains(.shift)
        guard !press.modifiers.contains(.command) else { return .ignored }
        switch press.key {
        case .space: player.togglePlay(); poke()
        case .leftArrow:
            let d = shift ? -60.0 : -Double(seekStep)
            player.skip(by: d); flashHUD(.seek(d)); poke()
        case .rightArrow:
            let d = shift ? 60.0 : Double(seekStep)
            player.skip(by: d); flashHUD(.seek(d)); poke()
        case .upArrow:
            player.volume = min(1, player.volume + 0.05); player.isMuted = false
            flashHUD(.volume(player.volume, false))
        case .downArrow:
            player.volume = max(0, player.volume - 0.05)
            flashHUD(.volume(player.volume, player.isMuted))
        case .escape:
            if panel != nil { togglePanel(panel!) } else if isFullScreen { ui.toggleFullScreen() } else { return .ignored }
        case .return:
            ui.toggleFullScreen()
        default:
            switch press.characters.lowercased() {
            case "f": ui.toggleFullScreen()
            case "m": player.isMuted.toggle(); flashHUD(.volume(player.volume, player.isMuted))
            case "v": cycleSubtitle()
            case "b": cycleAudio()
            case "]": player.setRate(min(player.engineKind == .vlc ? 4 : 2, player.rate + 0.25)); player.flash("再生速度 \(SignalPath.rateText(player.rate))")
            case "[": player.setRate(max(0.25, player.rate - 0.25)); player.flash("再生速度 \(SignalPath.rateText(player.rate))")
            case "=": player.setRate(1); player.flash("再生速度 1×")
            case "g": player.subtitleDelay -= 0.1; player.flash(String(format: "字幕の遅延 %+.1f 秒", player.subtitleDelay))
            case "h": player.subtitleDelay += 0.1; player.flash(String(format: "字幕の遅延 %+.1f 秒", player.subtitleDelay))
            case "j": player.audioDelay -= 0.1; player.flash(String(format: "音声の遅延 %+.1f 秒", player.audioDelay))
            case "k": player.audioDelay += 0.1; player.flash(String(format: "音声の遅延 %+.1f 秒", player.audioDelay))
            case "a": player.cycleFit()
            case "l": player.markLoopPoint()
            case "n": player.playNext()
            case "i": togglePanel(.signal)
            case "s": Task { await player.takeSnapshot() }
            default: return .ignored
            }
        }
        return .handled
    }

    private func cycleSubtitle() {
        var all: [SubtitleSelection] = [.off]
        all += player.subtitleTracks.map { .embedded($0.id) }
        all += player.externalSubtitles.indices.map { .external($0) }
        guard all.count > 1 else { player.flash("字幕トラックがありません"); return }
        let i = all.firstIndex(of: player.subtitleSelection) ?? 0
        let next = all[(i + 1) % all.count]
        player.selectSubtitle(next)
        switch next {
        case .off: player.flash("字幕: オフ")
        case .embedded(let id): player.flash("字幕: \(player.subtitleTracks.first { $0.id == id }?.name ?? "")")
        case .external(let n): player.flash("字幕: \(player.externalSubtitles[n].name)")
        }
    }

    private func cycleAudio() {
        let tracks = player.audioTracks
        guard tracks.count > 1 else { player.flash("音声トラックは 1 つだけです"); return }
        let i = tracks.firstIndex { $0.id == player.currentAudio } ?? -1
        let next = tracks[(i + 1) % tracks.count]
        player.selectAudio(next.id)
        player.flash("音声: \(next.name)")
    }

    // MARK: ウインドウ

    private func configure(_ window: NSWindow) {
        ui.playerWindow = window
        window.backgroundColor = .black
        window.isMovableByWindowBackground = true
        window.titlebarAppearsTransparent = true
        window.collectionBehavior.insert(.fullScreenPrimary)
        NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { isFullScreen = true }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { isFullScreen = false; setTrafficLights(visible: true) }
        }
    }

    /// 動画の縦横比にウインドウを合わせる（QuickTime / VLC と同じ）
    private func fitWindowToVideo() async {
        guard let id = player.item?.id, sizedFor != id else { return }
        var size: CGSize?
        for _ in 0..<40 {
            if let f = player.item?.format, let w = f.width, let h = f.height, w > 0, h > 0 {
                size = CGSize(width: w, height: h)
            } else if let s = player.engine?.diagnostics.presentationSize, s.width > 0 {
                size = s
            }
            if size != nil, ui.playerWindow != nil { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard let size, let window = ui.playerWindow, !isFullScreen, let screen = window.screen ?? NSScreen.main else { return }
        sizedFor = id
        let visible = screen.visibleFrame
        let maxW = visible.width * 0.8, maxH = visible.height * 0.8
        let scale = min(1, min(maxW / size.width, maxH / size.height))
        var target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        if target.width < 640 { target = CGSize(width: 640, height: (640 * size.height / size.width).rounded()) }
        window.contentAspectRatio = size
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: target))
        frame.origin = CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
        window.setFrame(frame, display: true, animate: true)
    }
}

enum PlayerHUD: Equatable {
    case volume(Float, Bool)
    case seek(Double)
}

// MARK: - 音量

private struct VolumeControl: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 6) {
            Button { player.isMuted.toggle() } label: {
                Image(systemName: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : player.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                    .frame(width: 24)
            }
            .buttonStyle(.plain)
            .help("消音（M）")
            Slider(value: Binding(get: { Double(player.isMuted ? 0 : player.volume) }, set: { player.volume = Float($0); player.isMuted = false }), in: 0...1)
                .controlSize(.small)
                .frame(width: 96)
        }
    }
}

// MARK: - シークバー（ホバーで位置とチャプターを表示）

private struct MacScrubber: View {
    let time: Double
    let duration: Double
    let chapters: [Chapter]
    let loopA: Double?
    let loopB: Double?
    @Binding var scrubTime: Double?
    var onCommit: (Double) -> Void
    @State private var hoverX: CGFloat?

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let shown = scrubTime ?? time
            let frac = duration > 0 ? CGFloat(min(1, max(0, shown / duration))) : 0
            let active = scrubTime != nil || hoverX != nil
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: active ? 7 : 4)
                if let a = loopA, duration > 0 {
                    let b = loopB ?? shown
                    Rectangle().fill(Theme.gold.opacity(0.55))
                        .frame(width: max(2, CGFloat((b - a) / duration) * w), height: 7)
                        .offset(x: CGFloat(a / duration) * w)
                }
                Capsule().fill(Theme.accent).frame(width: max(0, frac * w), height: active ? 7 : 4)
                ForEach(chapters.dropFirst()) { c in
                    if duration > 0 {
                        Rectangle().fill(.black.opacity(0.75)).frame(width: 2, height: 7).offset(x: CGFloat(c.start / duration) * w - 1)
                    }
                }
                Circle().fill(.white).frame(width: active ? 14 : 0, height: active ? 14 : 0)
                    .shadow(radius: 2)
                    .offset(x: frac * w - (active ? 7 : 0))
                if let x = scrubTime.map({ CGFloat($0 / max(duration, 0.001)) * w }) ?? hoverX, duration > 0 {
                    let t = Double(min(1, max(0, x / w))) * duration
                    VStack(spacing: 2) {
                        if let ch = chapters.last(where: { $0.start <= t }), chapters.count > 1 {
                            Text(ch.title).font(.caption.weight(.semibold)).lineLimit(1)
                        }
                        Text(Fmt.time(t)).font(.callout.weight(.bold)).monospacedDigit()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .glassEffect(.regular, in: .rect(cornerRadius: 10))
                    .fixedSize()
                    .position(x: min(max(60, x), w - 60), y: -30)
                    .allowsHitTesting(false)
                }
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hoverX = min(max(0, p.x), w)
                case .ended: hoverX = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard duration > 0 else { return }
                        scrubTime = Double(min(1, max(0, v.location.x / w))) * duration
                    }
                    .onEnded { _ in
                        if let s = scrubTime { onCommit(s) }
                        scrubTime = nil
                    }
            )
        }
        .frame(height: 22)
        .animation(.easeOut(duration: 0.12), value: hoverX == nil && scrubTime == nil)
    }
}

// MARK: - AppKit との橋渡し

/// エンジンの NSView を載せる
struct MacVideoHost: NSViewRepresentable {
    let view: NSView?
    let generation: Int
    var onLayout: () -> Void

    final class Container: NSView {
        weak var hosted: NSView?
        var onLayout: (() -> Void)?
        private var lastSize: CGSize = .zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            hosted?.frame = bounds
            if bounds.size != lastSize {
                lastSize = bounds.size
                onLayout?()
            }
        }

        // クリック・スクロールは上の EventCatcher が受ける
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ c: Container, context: Context) {
        c.onLayout = onLayout
        guard c.hosted !== view else { return }
        c.hosted?.removeFromSuperview()
        if let view {
            view.frame = c.bounds
            view.autoresizingMask = [.width, .height]
            c.addSubview(view)
        }
        c.hosted = view
        c.needsLayout = true
    }
}

/// クリック・ダブルクリック・スクロール・マウス移動を受け取る透明なビュー
struct EventCatcher: NSViewRepresentable {
    var onClick: () -> Void
    var onDoubleClick: () -> Void
    var onScroll: (CGFloat, CGFloat, Bool) -> Void
    var onMove: () -> Void
    var onExit: () -> Void

    final class CatcherView: NSView {
        var parent: EventCatcher?
        private var pendingClick: DispatchWorkItem?
        private var downEvent: NSEvent?
        private var dragged = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            downEvent = event
            dragged = false
            if event.clickCount == 2 {
                pendingClick?.cancel()
                parent?.onDoubleClick()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            // 映像をドラッグするとウインドウを動かす
            guard !dragged, let downEvent else { return }
            dragged = true
            pendingClick?.cancel()
            window?.performDrag(with: downEvent)
        }

        override func mouseUp(with event: NSEvent) {
            guard !dragged, event.clickCount == 1 else { return }
            let work = DispatchWorkItem { [weak self] in self?.parent?.onClick() }
            pendingClick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
        }

        override func scrollWheel(with event: NSEvent) {
            let inv: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
            // 指（ホイール）を上に動かすと正、右に動かすと正になるよう揃える
            parent?.onScroll(-event.scrollingDeltaX * inv, event.scrollingDeltaY * inv, event.hasPreciseScrollingDeltas)
        }

        override func mouseMoved(with event: NSEvent) { parent?.onMove() }
        override func mouseEntered(with event: NSEvent) { parent?.onMove() }
        override func mouseExited(with event: NSEvent) { parent?.onExit() }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.parent = self
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.parent = self }
}

/// SwiftUI のビューが載っている NSWindow を取得する
struct WindowAccessor: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.onWindow = onWindow
        return p
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}
