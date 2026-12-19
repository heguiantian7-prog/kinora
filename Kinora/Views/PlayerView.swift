import MediaPlayer
import SwiftUI

private enum GestureHUD: Equatable {
    case seek(delta: Double, target: Double)
    case brightness(Double)
    case volume(Double)
}

struct PlayerScreen: View {
    @Environment(PlayerModel.self) private var player
    @Environment(\.displayScale) private var displayScale
    @AppStorage("seekStep") private var seekStep = 10
    @AppStorage("gesturesEnabled") private var gesturesEnabled = true

    @State private var controlsVisible = true
    @State private var hideToken = 0
    @State private var panel: PlayerPanel?
    @State private var scrubTime: Double?
    @State private var hud: GestureHUD?
    @State private var dragMode: DragMode?
    @State private var dragStartValue: Double = 0
    @State private var doubleTapFeedback: (left: Bool, id: Int)?
    @State private var volume = SystemVolume()

    private enum DragMode { case seek, brightness, volume }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                VideoHost(view: player.engine?.view, generation: player.engineGeneration) {
                    player.fit = player.fit // VLC: 画面サイズが変わったらクロップを計算し直す
                }
                .ignoresSafeArea()

                gestureLayer(size: geo.size)

                if let text = player.subtitleText {
                    VStack {
                        Spacer()
                        SubtitleOverlayText(text: text, scale: geo.size.width > geo.size.height ? 1 : 0.8)
                            .padding(.horizontal, 40)
                            .padding(.bottom, controlsVisible && !player.isLocked ? 118 : 28)
                    }
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.2), value: controlsVisible)
                }

                if player.isBuffering && !(hud != nil) {
                    ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
                }

                if let fb = doubleTapFeedback { doubleTapRipple(left: fb.left, size: geo.size).id(fb.id) }

                if controlsVisible {
                    if player.isLocked { lockedOverlay } else { controls(size: geo.size).transition(.opacity) }
                }

                if let hud { hudView(hud).allowsHitTesting(false) }

                overlays(size: geo.size)

                if let panel {
                    HStack {
                        Spacer()
                        PlayerPanelView(panel: panel, viewSize: geo.size, scale: displayScale) { self.panel = nil }
                            .frame(width: min(360, geo.size.width * 0.9))
                            .frame(maxHeight: .infinity)
                            .glassEffect(.regular, in: .rect(cornerRadius: 26))
                            .padding(10)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                    .background {
                        Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { withAnimation(.spring(duration: 0.3)) { self.panel = nil } }
                    }
                }

                if let error = player.errorMessage { errorCard(error) }
            }
            .background { VolumeViewHost(volume: volume).frame(width: 1, height: 1).opacity(0.01) }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .animation(.spring(duration: 0.3), value: panel)
        .task(id: hideToken) {
            try? await Task.sleep(for: .seconds(4))
            if player.isPlaying && panel == nil && scrubTime == nil { controlsVisible = false }
        }
        .onChange(of: panel) { poke() }
    }

    private func poke() {
        hideToken += 1
    }

    // MARK: - ジェスチャー

    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { v in
                        guard !player.isLocked else { return }
                        let x = v.location.x / size.width
                        if x < 0.35 { player.skip(by: -Double(seekStep)); showDoubleTap(left: true) }
                        else if x > 0.65 { player.skip(by: Double(seekStep)); showDoubleTap(left: false) }
                        else { player.cycleFit() }
                    }
                    .exclusively(before: SpatialTapGesture(count: 1).onEnded { _ in
                        controlsVisible.toggle()
                        if controlsVisible { poke() }
                    })
            )
            .simultaneousGesture(dragGesture(size: size), including: gesturesEnabled ? .all : .none)
            .simultaneousGesture(
                MagnifyGesture().onEnded { v in
                    guard !player.isLocked else { return }
                    if v.magnification > 1.15, player.fit != .fill { player.fit = .fill; player.flash(VideoFit.fill.label) }
                    if v.magnification < 0.87, player.fit != .fit { player.fit = .fit; player.flash(VideoFit.fit.label) }
                }
            )
    }

    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { v in
                guard !player.isLocked, panel == nil else { return }
                if dragMode == nil {
                    // 端からのスワイプはシステム操作に譲る
                    if v.startLocation.y < 30 || v.startLocation.y > size.height - 30 { return }
                    if abs(v.translation.width) > abs(v.translation.height) {
                        dragMode = .seek
                        dragStartValue = player.time
                    } else if v.startLocation.x < size.width / 2 {
                        dragMode = .brightness
                        dragStartValue = ScreenBrightness.value
                    } else {
                        dragMode = .volume
                        dragStartValue = Double(AVAudioSession.sharedInstance().outputVolume)
                    }
                }
                switch dragMode {
                case .seek:
                    // 画面幅いっぱいで 90 秒（長い動画ほど少し速く）
                    let span = max(90, min(player.duration * 0.1, 300))
                    let delta = Double(v.translation.width / size.width) * span
                    let target = min(max(0, dragStartValue + delta), max(0, player.duration - 1))
                    hud = .seek(delta: target - dragStartValue, target: target)
                case .brightness:
                    let value = min(1, max(0, dragStartValue - Double(v.translation.height / (size.height * 0.8))))
                    ScreenBrightness.value = value
                    hud = .brightness(value)
                case .volume:
                    let value = min(1, max(0, dragStartValue - Double(v.translation.height / (size.height * 0.8))))
                    volume.set(Float(value))
                    hud = .volume(value)
                case nil: break
                }
            }
            .onEnded { _ in
                if case .seek(_, let target) = hud { player.seek(to: target) }
                dragMode = nil
                withAnimation(.easeOut(duration: 0.3).delay(0.3)) { hud = nil }
            }
    }

    private func showDoubleTap(left: Bool) {
        let id = (doubleTapFeedback?.id ?? 0) + 1
        doubleTapFeedback = (left, id)
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            if doubleTapFeedback?.id == id { doubleTapFeedback = nil }
        }
    }

    private func doubleTapRipple(left: Bool, size: CGSize) -> some View {
        HStack {
            if !left { Spacer() }
            ZStack {
                Ellipse().fill(.white.opacity(0.12)).frame(width: size.width * 0.38, height: size.height * 1.4)
                VStack(spacing: 6) {
                    Image(systemName: left ? "gobackward" : "goforward").font(.system(size: 30, weight: .semibold))
                    Text("\(seekStep) 秒").font(.caption.weight(.bold))
                }
            }
            .offset(x: left ? -size.width * 0.06 : size.width * 0.06)
            if left { Spacer() }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: - コントロール

    private func controls(size: CGSize) -> some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 130)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).frame(height: 170)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar(compact: size.width < 600)
                Spacer()
                bottomBar(compact: size.width < 600)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            centerButtons(compact: size.width < 600)
        }
    }

    private func topBar(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            Button { player.close() } label: { Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).frame(width: 40, height: 40) }
                .buttonStyle(.glass).buttonBorderShape(.circle)
                .accessibilityLabel("閉じる")

            VStack(alignment: .leading, spacing: 2) {
                Text(titleText).font(.headline).lineLimit(1)
                if let sub = subtitleLine { Text(sub).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            }
            Spacer(minLength: 8)

            Button { withAnimation { panel = .signal } } label: {
                HStack(spacing: 6) {
                    Circle().fill(signalQuality.color).frame(width: 9, height: 9)
                        .shadow(color: signalQuality.color, radius: 4)
                    if !compact { Text(player.engineKind == .vlc ? "libVLC" : "AVF").font(.caption.weight(.bold)) }
                }
                .padding(.horizontal, compact ? 4 : 12).frame(height: 40)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("シグナルパス")

            RoutePickerButton().frame(width: 40, height: 40).glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("出力先を選択")

            if player.supportsPiP {
                iconButton("pip.enter") { player.togglePiP() }
                    .accessibilityLabel("ピクチャ・イン・ピクチャ")
            }
            if !compact {
                iconButton(player.orientationLocked ? "lock.rotation" : "lock.rotation.open", active: player.orientationLocked) {
                    player.orientationLocked.toggle()
                    Orientation.lockCurrent(player.orientationLocked)
                    player.flash(player.orientationLocked ? "画面の向きを固定" : "画面の向きの固定を解除")
                }
                .accessibilityLabel(player.orientationLocked ? "画面の向きの固定を解除" : "画面の向きを固定")
            }
        }
    }

    private func centerButtons(compact: Bool) -> some View {
        HStack(spacing: compact ? 26 : 56) {
            Button { player.skip(by: -Double(seekStep)); poke() } label: {
                Image(systemName: "gobackward.\(seekStep)").font(.system(size: 28, weight: .medium)).frame(width: 64, height: 64)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .accessibilityLabel("\(seekStep) 秒戻る")

            Button { player.togglePlay(); poke() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38, weight: .semibold)).frame(width: 84, height: 84)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .accessibilityLabel(player.isPlaying ? "一時停止" : "再生")

            Button { player.skip(by: Double(seekStep)); poke() } label: {
                Image(systemName: "goforward.\(seekStep)").font(.system(size: 28, weight: .medium)).frame(width: 64, height: 64)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .accessibilityLabel("\(seekStep) 秒進む")
        }
        .opacity(player.isBuffering ? 0.5 : 1)
    }

    private func bottomBar(compact: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text(Fmt.time(scrubTime ?? player.time)).monospacedDigit()
                Scrubber(time: player.time, duration: player.duration, chapters: player.chapters,
                         loopA: player.loopA, loopB: player.loopB, scrubTime: $scrubTime) { t in
                    player.seek(to: t)
                    poke()
                }
                Text("-" + Fmt.time(max(0, player.duration - (scrubTime ?? player.time)))).monospacedDigit()
            }
            .font(.caption.weight(.semibold))

            if compact {
                ScrollView(.horizontal, showsIndicators: false) { toolRow }
            } else {
                toolRow
            }
        }
    }

    private var toolRow: some View {
            HStack(spacing: 6) {
                toolButton("lock", label: nil) { player.isLocked = true; player.flash("画面をロックしました") }
                    .accessibilityLabel("画面をロック")
                toolButton("gauge.with.dots.needle.50percent", label: player.rate == 1 ? nil : SignalPath.rateText(player.rate), active: player.rate != 1) { panel = .speed }
                    .accessibilityLabel("再生速度")
                toolButton("waveform", label: nil) { panel = .audio }
                    .accessibilityLabel("音声トラック")
                toolButton(subtitleIcon, label: nil, active: player.subtitleSelection != .off) { panel = .subtitles }
                    .accessibilityLabel("字幕")
                if !player.chapters.isEmpty {
                    toolButton("list.bullet.rectangle", label: nil) { panel = .chapters }
                        .accessibilityLabel("チャプター")
                }
                toolButton(player.fit.icon, label: nil, active: player.fit != .fit) { player.cycleFit() }
                    .accessibilityLabel("表示サイズ")
                toolButton("repeat", label: abLabel, active: player.loopA != nil) { player.markLoopPoint() }
                    .accessibilityLabel("A-B リピート")
                sleepMenu
                    .accessibilityLabel("スリープタイマー")
                toolButton("camera", label: nil) { Task { await player.takeSnapshot() } }
                    .accessibilityLabel("スナップショット")
                toolButton("ellipsis", label: nil) { panel = .more }
                    .accessibilityLabel("再生オプション")
                Spacer()
                if let item = player.item, let next = nextEpisode(item) {
                    Button { player.play(next, from: 0) } label: {
                        Label("次へ", systemImage: "forward.end.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 6)
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel("次のエピソード")
                }
            }
    }

    @Environment(LibraryStore.self) private var library
    private func nextEpisode(_ item: MediaItem) -> MediaItem? { item.kind == .episode ? library.nextEpisode(after: item) : nil }

    private var sleepMenu: some View {
        Menu {
            Button("15 分") { player.setSleepTimer(.minutes(15)) }
            Button("30 分") { player.setSleepTimer(.minutes(30)) }
            Button("45 分") { player.setSleepTimer(.minutes(45)) }
            Button("60 分") { player.setSleepTimer(.minutes(60)) }
            Button("90 分") { player.setSleepTimer(.minutes(90)) }
            Button("この動画の終わり") { player.setSleepTimer(.endOfItem) }
            if player.sleepTimer != nil { Button("オフ", role: .destructive) { player.setSleepTimer(nil) } }
        } label: {
            toolLabel(player.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill", label: sleepLabel, active: player.sleepTimer != nil)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded { poke() })
    }

    private var sleepLabel: String? {
        switch player.sleepTimer {
        case .minutes: player.sleepDeadline.map { Fmt.time(max(0, $0.timeIntervalSinceNow)) }
        case .endOfItem: "終了時"
        case nil: nil
        }
    }

    private var abLabel: String? {
        if player.loopB != nil { return "A-B" }
        if player.loopA != nil { return "A" }
        return nil
    }

    private var subtitleIcon: String { player.subtitleSelection == .off ? "captions.bubble" : "captions.bubble.fill" }

    private func toolButton(_ icon: String, label: String?, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            poke()
        } label: { toolLabel(icon, label: label, active: active) }
        .buttonStyle(.plain)
    }

    private func toolLabel(_ icon: String, label: String?, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold))
            if let label { Text(label).font(.caption.weight(.bold)).monospacedDigit() }
        }
        .foregroundStyle(active ? Theme.accent : .white)
        .frame(minWidth: 40, minHeight: 36)
        .padding(.horizontal, label == nil ? 0 : 6)
        .contentShape(Rectangle())
    }

    private func iconButton(_ icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button { action(); poke() } label: {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).frame(width: 40, height: 40)
                .foregroundStyle(active ? Theme.accent : .white)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle)
    }

    private var lockedOverlay: some View {
        VStack {
            Spacer()
            Button {
                player.isLocked = false
                poke()
            } label: {
                Label("ロック解除", systemImage: "lock.open.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 8)
            }
            .buttonStyle(.glass)
            .padding(.bottom, 24)
        }
    }

    private var titleText: String {
        guard let item = player.item else { return "" }
        if item.kind == .episode { return library.show(for: item)?.title ?? item.showTitle ?? item.title }
        return item.title
    }

    private var subtitleLine: String? {
        guard let item = player.item else { return nil }
        var parts: [String] = []
        if item.kind == .episode { parts.append(item.episodeLabel) }
        if let ch = player.currentChapter, player.chapters.count > 1 { parts.append(ch.title) }
        if parts.isEmpty, let b = item.format?.badges.prefix(3), !b.isEmpty { parts.append(b.joined(separator: " · ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var signalQuality: PathQuality {
        player.signalPath(viewSize: CGSize(width: 1000, height: 560), scale: displayScale)?.overall ?? .faithful
    }

    // MARK: - HUD・通知

    private func hudView(_ hud: GestureHUD) -> some View {
        Group {
            switch hud {
            case .seek(let delta, let target):
                VStack(spacing: 4) {
                    Text((delta >= 0 ? "+" : "-") + Fmt.time(abs(delta))).font(.system(size: 30, weight: .bold)).monospacedDigit()
                    Text("\(Fmt.time(target)) / \(Fmt.time(player.duration))").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.horizontal, 26).padding(.vertical, 14)
            case .brightness(let v): levelHUD(icon: v > 0.5 ? "sun.max.fill" : "sun.min.fill", value: v)
            case .volume(let v): levelHUD(icon: v == 0 ? "speaker.slash.fill" : v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill", value: v)
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private func levelHUD(icon: String, value: Double) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 28)
            ProgressBar(fraction: value).frame(width: 140)
            Text("\(Int(value * 100))").font(.footnote.weight(.bold)).monospacedDigit().frame(width: 30)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private func overlays(size: CGSize) -> some View {
        ZStack {
            if let toast = player.toast {
                VStack {
                    Text(toast).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, controlsVisible ? 70 : 20)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if let from = player.resumedFrom {
                VStack {
                    Spacer()
                    HStack {
                        HStack(spacing: 12) {
                            Text("\(Fmt.time(from)) から再開").font(.subheadline.weight(.semibold))
                            Button("最初から") { player.seek(to: 0) }.font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        Spacer()
                    }
                    .padding(.leading, 20)
                    .padding(.bottom, controlsVisible ? 120 : 24)
                }
                .transition(.opacity)
            }

            if let next = player.upNext {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        UpNextCard(item: next)
                            .padding(.trailing, 20)
                            .padding(.bottom, controlsVisible ? 120 : 24)
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: player.toast)
        .animation(.spring(duration: 0.35), value: player.upNext?.id)
        .animation(.spring(duration: 0.35), value: player.resumedFrom)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
            Text("再生できませんでした").font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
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
        .frame(maxWidth: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}

// MARK: - 次のエピソード

struct Scrubber: View {
    let time: Double
    let duration: Double
    let chapters: [Chapter]
    let loopA: Double?
    let loopB: Double?
    @Binding var scrubTime: Double?
    var onCommit: (Double) -> Void

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let shown = scrubTime ?? time
            let frac = duration > 0 ? CGFloat(min(1, max(0, shown / duration))) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: scrubTime == nil ? 4 : 8)
                if let a = loopA, duration > 0 {
                    let b = loopB ?? shown
                    Rectangle().fill(Theme.gold.opacity(0.5))
                        .frame(width: max(2, CGFloat((b - a) / duration) * w), height: 8)
                        .offset(x: CGFloat(a / duration) * w)
                }
                Capsule().fill(Theme.accent).frame(width: max(0, frac * w), height: scrubTime == nil ? 4 : 8)
                ForEach(chapters.dropFirst()) { c in
                    if duration > 0 {
                        Rectangle().fill(.black.opacity(0.7)).frame(width: 2, height: 8).offset(x: CGFloat(c.start / duration) * w - 1)
                    }
                }
                Circle().fill(.white).frame(width: scrubTime == nil ? 14 : 20, height: scrubTime == nil ? 14 : 20)
                    .shadow(radius: 3)
                    .offset(x: frac * w - (scrubTime == nil ? 7 : 10))
                if let s = scrubTime {
                    VStack(spacing: 2) {
                        if let ch = chapters.last(where: { $0.start <= s }), chapters.count > 1 {
                            Text(ch.title).font(.caption2.weight(.semibold)).lineLimit(1)
                        }
                        Text(Fmt.time(s)).font(.callout.weight(.bold)).monospacedDigit()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .glassEffect(.regular, in: .rect(cornerRadius: 10))
                    .fixedSize()
                    .position(x: min(max(50, frac * w), w - 50), y: -26)
                }
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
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
        .frame(height: 28)
        .animation(.easeOut(duration: 0.15), value: scrubTime == nil)
    }
}

// MARK: - 映像ビューのホスト

struct VideoHost: UIViewRepresentable {
    let view: UIView?
    let generation: Int
    var onLayout: () -> Void

    final class Container: UIView {
        weak var hosted: UIView?
        var onLayout: (() -> Void)?
        private var lastSize: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
            if bounds.size != lastSize {
                lastSize = bounds.size
                onLayout?()
            }
        }
    }

    func makeUIView(context: Context) -> Container {
        let c = Container()
        c.backgroundColor = .black
        return c
    }

    func updateUIView(_ c: Container, context: Context) {
        c.onLayout = onLayout
        guard c.hosted !== view else { return }
        c.hosted?.removeFromSuperview()
        if let view {
            view.frame = c.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            c.addSubview(view)
        }
        c.hosted = view
    }
}

// MARK: - 明るさ・音量

@MainActor
enum ScreenBrightness {
    private static var screen: UIScreen? {
        (UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene)?.screen
    }
    static var value: Double {
        get { Double(screen?.brightness ?? 0.5) }
        set { screen?.brightness = CGFloat(newValue) }
    }
}

/// MPVolumeView のスライダーを使って音量を変える（システムの音量 HUD も出ない）
@MainActor
final class SystemVolume {
    let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 10, height: 10))
    func set(_ v: Float) {
        guard let slider = view.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(v, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

struct VolumeViewHost: UIViewRepresentable {
    let volume: SystemVolume
    func makeUIView(context: Context) -> MPVolumeView { volume.view }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
