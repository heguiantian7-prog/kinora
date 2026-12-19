import SwiftUI

enum PlayerPanel: String, Identifiable {
    case audio, subtitles, speed, chapters, signal, more
    var id: String { rawValue }
}

struct PlayerPanelView: View {
    let panel: PlayerPanel
    let viewSize: CGSize
    let scale: CGFloat
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 30, height: 30) }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch panel {
                    case .audio: AudioPanel()
                    case .subtitles: SubtitlePanel()
                    case .speed: SpeedPanel()
                    case .chapters: ChapterPanel(onClose: onClose)
                    case .signal: SignalPathPanel(viewSize: viewSize, scale: scale)
                    case .more: MorePanel()
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 18)
            }
        }
    }

    private var title: String {
        switch panel {
        case .audio: "音声"
        case .subtitles: "字幕"
        case .speed: "再生速度"
        case .chapters: "チャプター"
        case .signal: "シグナルパス"
        case .more: "再生オプション"
        }
    }
}

private struct OptionRow: View {
    let title: String
    var detail: String?
    let selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent).opacity(selected ? 1 : 0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(selected ? .semibold : .regular))
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(selected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }
}

/// ±ボタンで調整する遅延
private struct DelayControl: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Button { value -= 0.1 } label: { Image(systemName: "minus").frame(width: 30, height: 30) }.buttonStyle(.glass).buttonBorderShape(.circle)
            Text(String(format: "%+.1f 秒", value)).font(.subheadline.weight(.semibold)).monospacedDigit().frame(width: 70)
                .onTapGesture(count: 2) { value = 0 }
            Button { value += 0.1 } label: { Image(systemName: "plus").frame(width: 30, height: 30) }.buttonStyle(.glass).buttonBorderShape(.circle)
        }
    }
}

// MARK: - 音声

private struct AudioPanel: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        @Bindable var player = player
        PanelSection(title: "音声トラック") {
            if player.audioTracks.isEmpty { Text("音声トラックの情報がありません").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(player.audioTracks) { t in
                OptionRow(title: t.name, selected: player.currentAudio == t.id) { player.selectAudio(t.id) }
            }
        }
        if player.supportsDelays {
            PanelSection(title: "同期") {
                DelayControl(title: "音声の遅延", value: $player.audioDelay)
            }
        }
    }
}

// MARK: - 字幕

private struct SubtitlePanel: View {
    @Environment(PlayerModel.self) private var player
    @AppStorage("subtitleSize") private var size = 22.0
    @State private var importing = false

    var body: some View {
        @Bindable var player = player
        PanelSection(title: "字幕トラック") {
            OptionRow(title: "オフ", selected: player.subtitleSelection == .off) { player.selectSubtitle(.off) }
            ForEach(player.subtitleTracks) { t in
                OptionRow(title: t.name, selected: player.subtitleSelection == .embedded(t.id)) { player.selectSubtitle(.embedded(t.id)) }
            }
            ForEach(Array(player.externalSubtitles.enumerated()), id: \.offset) { i, doc in
                OptionRow(title: doc.name, detail: "外部ファイル · \(doc.cues.count) 行", selected: player.subtitleSelection == .external(i)) {
                    player.selectSubtitle(.external(i))
                }
            }
            Button { importing = true } label: { Label("字幕ファイルを追加…", systemImage: "plus") .font(.subheadline) }
                .padding(.top, 4)
        }
        if player.supportsDelays || !player.externalSubtitles.isEmpty {
            PanelSection(title: "同期") {
                DelayControl(title: "字幕の遅延", value: $player.subtitleDelay)
            }
        }
        if player.engineKind == .avfoundation || !player.externalSubtitles.isEmpty {
            PanelSection(title: "文字サイズ") {
                Slider(value: $size, in: 14...40, step: 1)
            }
        }
        Text(player.engineKind == .vlc ? "libVLC: ASS/SSA のスタイルや PGS・VobSub の画像字幕もそのまま描画します。" : "SRT・WebVTT・ASS・SAMI を読み込めます。文字コードは自動判別（UTF-8 / Shift_JIS など）。")
            .font(.caption).foregroundStyle(.secondary)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .text, .plainText]) { result in
                if case .success(let url) = result { Task { await player.addSubtitleFile(url) } }
            }
    }
}

// MARK: - 速度

private struct SpeedPanel: View {
    @Environment(PlayerModel.self) private var player
    private let presets: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3, 4]

    var body: some View {
        let cols = [GridItem(.adaptive(minimum: 64), spacing: 8)]
        LazyVGrid(columns: cols, spacing: 8) {
            ForEach(presets, id: \.self) { r in
                Button { player.setRate(r) } label: {
                    Text(SignalPath.rateText(r)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(player.rate == r ? Theme.accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(player.engineKind == .avfoundation && r > 2)
            }
        }
        PanelSection(title: "微調整  \(String(format: "%.2f×", player.rate))") {
            Slider(value: Binding(get: { Double(player.rate) }, set: { player.setRate(Float(($0 * 20).rounded() / 20)) }),
                   in: 0.25...(player.engineKind == .vlc ? 4 : 2))
        }
        Text("音程を保ったまま速度を変えます。").font(.caption).foregroundStyle(.secondary)
    }
}

// MARK: - チャプター

private struct ChapterPanel: View {
    @Environment(PlayerModel.self) private var player
    var onClose: () -> Void

    var body: some View {
        ForEach(player.chapters) { c in
            Button {
                player.jump(to: c)
                onClose()
            } label: {
                HStack {
                    Text("\(c.id + 1)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.secondary).frame(width: 24)
                    Text(c.title).font(.subheadline.weight(player.currentChapter == c ? .bold : .regular)).lineLimit(1)
                    Spacer()
                    Text(Fmt.time(c.start)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.vertical, 8).padding(.horizontal, 10)
                .background(player.currentChapter == c ? Theme.accent.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - シグナルパス（Roon 風）

struct SignalPathPanel: View {
    let viewSize: CGSize
    let scale: CGFloat
    @Environment(PlayerModel.self) private var player

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let path = player.signalPath(viewSize: viewSize, scale: scale) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Circle().fill(path.overall.color).frame(width: 14, height: 14).shadow(color: path.overall.color, radius: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(path.overall.label).font(.title3.weight(.bold)).foregroundStyle(path.overall.color)
                            Text(path.overall.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    stages("映像", path.video)
                    if !path.audio.isEmpty { stages("音声", path.audio) }
                    legend
                }
            }
        }
    }

    private func stages(_ title: String, _ list: [SignalStage]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 8)
            ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        ZStack {
                            Circle().fill(s.quality.color.opacity(0.18)).frame(width: 30, height: 30)
                            Image(systemName: s.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(s.quality.color)
                        }
                        if i < list.count - 1 {
                            Rectangle().fill(LinearGradient(colors: [s.quality.color, list[i + 1].quality.color], startPoint: .top, endPoint: .bottom))
                                .frame(width: 2).frame(minHeight: 14, maxHeight: .infinity)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).font(.subheadline.weight(.semibold))
                        Text(s.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 5).padding(.bottom, 12)
                }
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach([PathQuality.faithful, .enhanced, .highQuality, .degraded], id: \.self) { q in
                HStack(spacing: 8) {
                    Circle().fill(q.color).frame(width: 8, height: 8)
                    Text(q.label).font(.caption2.weight(.semibold))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - その他

private struct MorePanel: View {
    @Environment(PlayerModel.self) private var player

    private let ratios: [(String, String?)] = [("自動", nil), ("16:9", "16:9"), ("4:3", "4:3"), ("2.35:1", "235:100"), ("1:1", "1:1"), ("16:10", "16:10")]

    var body: some View {
        @Bindable var player = player
        PanelSection(title: "再生エンジン") {
            Picker("エンジン", selection: Binding(get: { player.engineKind }, set: { player.switchEngine(to: $0) })) {
                Text("AVFoundation").tag(EngineKind.avfoundation)
                if VLCSupport.isAvailable { Text("libVLC").tag(EngineKind.vlc) }
            }
            .pickerStyle(.segmented)
            Text(player.engineKind == .vlc
                 ? "libVLC \(VLCSupport.version): ほぼすべての形式に対応。PiP は使えません。"
                 : "AVFoundation: ハードウェアデコード・HDR・PiP・AirPlay に対応。")
                .font(.caption).foregroundStyle(.secondary)
        }
        PanelSection(title: "表示") {
            ForEach(VideoFit.allCases, id: \.self) { f in
                OptionRow(title: f.label, selected: player.fit == f) { player.fit = f }
            }
        }
        if player.engineKind == .vlc {
            PanelSection(title: "アスペクト比") {
                FlowLayout(spacing: 6) {
                    ForEach(ratios, id: \.0) { label, value in
                        Button { player.aspectOverride = value } label: {
                            Text(label).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                                .background(player.aspectOverride == value ? Theme.accent : Color.white.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        PanelSection(title: "リピート") {
            Toggle("この動画をくり返す", isOn: $player.repeatOne).font(.subheadline)
            HStack {
                Button(player.loopA == nil ? "A 地点を設定" : player.loopB == nil ? "B 地点を設定" : "A-B を解除") { player.markLoopPoint() }
                    .buttonStyle(.glass)
                if let a = player.loopA {
                    Text("A \(Fmt.time(a))\(player.loopB.map { " → B \(Fmt.time($0))" } ?? "")").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        if let item = player.item, let media = player.media {
            PanelSection(title: "ファイル") {
                Text(item.fileName).font(.caption).textSelection(.enabled)
                Text(media.sourceLabel).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 次のエピソード

struct UpNextCard: View {
    let item: MediaItem
    @Environment(PlayerModel.self) private var player

    var body: some View {
        HStack(spacing: 12) {
            LandscapeArt(item: item, showProgress: false).frame(width: 120)
            VStack(alignment: .leading, spacing: 4) {
                Text("次のエピソード").font(.caption2.weight(.heavy)).foregroundStyle(Theme.accent)
                Text(item.episodeLabel).font(.subheadline.weight(.semibold)).lineLimit(2)
                HStack(spacing: 8) {
                    Button { player.playUpNext() } label: { Label("再生", systemImage: "play.fill").font(.caption.weight(.bold)) }
                        .buttonStyle(.glassProminent)
                    Button { player.dismissUpNext() } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                        .buttonStyle(.glass)
                }
            }
        }
        .padding(10)
        .frame(width: 330)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

// MARK: - シークバー
