import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
import CoreAudio
#endif

// libVLC: iOS は MobileVLCKit、macOS は VLCKit（同じパッケージの別スライス）。ここで一度だけ取り込む。
#if canImport(MobileVLCKit)
@_exported import MobileVLCKit
#elseif canImport(VLCKit)
@_exported import VLCKit
#endif

// MARK: - UIKit / AppKit の差を吸収する型

#if canImport(UIKit)
typealias PlatformImage = UIImage
typealias PlatformView = UIView
#else
typealias PlatformImage = NSImage
typealias PlatformView = NSView
#endif

extension PlatformImage {
    static func make(cgImage: CGImage) -> PlatformImage {
        #if canImport(UIKit)
        UIImage(cgImage: cgImage)
        #else
        NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
        #endif
    }

    var cgImageValue: CGImage? {
        #if canImport(UIKit)
        cgImage
        #else
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    /// 画素数（メモリ見積もり用）
    var pixelCount: Int {
        guard let cg = cgImageValue else { return Int(size.width * size.height) }
        return cg.width * cg.height
    }

    func jpeg(quality: CGFloat) -> Data? {
        #if canImport(UIKit)
        jpegData(compressionQuality: quality)
        #else
        guard let cg = cgImageValue else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: quality])
        #endif
    }

    func png() -> Data? {
        #if canImport(UIKit)
        pngData()
        #else
        guard let cg = cgImageValue else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

enum Platform {
    #if os(macOS)
    static let isMac = true
    static let deviceName = "この Mac"
    static let deviceIcon = "desktopcomputer"
    #else
    static let isMac = false
    static let deviceName = "この iPhone"
    static let deviceIcon = "iphone"
    #endif

    @MainActor static var pasteboardString: String? {
        #if canImport(UIKit)
        UIPasteboard.general.string
        #else
        NSPasteboard.general.string(forType: .string)
        #endif
    }

    @MainActor static func reveal(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        #endif
    }
}

// MARK: - SwiftUI の小さな差

extension View {
    /// URL 入力欄
    func urlInput() -> some View {
        #if os(iOS)
        keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    /// ID・キーなど自動補正しない入力欄
    func plainInput() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// シート内のフォームを Mac でも適切な大きさにする
    func sheetSize(width: CGFloat = 480, height: CGFloat = 520) -> some View {
        #if os(macOS)
        frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height).formStyle(.grouped)
        #else
        self
        #endif
    }
}

/// 端末ごとに変わる寸法
enum Metrics {
    #if os(macOS)
    static let poster: CGFloat = 150
    static let posterGridMin: CGFloat = 150
    static let posterGridMax: CGFloat = 200
    static let landscape: CGFloat = 260
    static let heroHeight: CGFloat = 560
    static let detailHeader: CGFloat = 420
    static let detailPoster: CGFloat = 200
    static let personPhoto: CGFloat = 92
    static let hPadding: CGFloat = 28
    #else
    static let poster: CGFloat = 112
    static let posterGridMin: CGFloat = 104
    static let posterGridMax: CGFloat = 150
    static let landscape: CGFloat = 220
    static let heroHeight: CGFloat = 520
    static let detailHeader: CGFloat = 300
    static let detailPoster: CGFloat = 110
    static let personPhoto: CGFloat = 76
    static let hPadding: CGFloat = 16
    #endif
}

// MARK: - 表示先・音声出力の情報（シグナルパス用）

struct DisplayInfo {
    var name: String
    var icon: String
    var pixels: CGSize
    var maxHz: Int
    var edrHeadroom: CGFloat

    var supportsEDR: Bool { edrHeadroom > 1.01 }

    @MainActor static var current: DisplayInfo {
        #if os(iOS)
        guard let s = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.screen }).first else {
            return DisplayInfo(name: "内蔵ディスプレイ", icon: "iphone.gen3", pixels: .zero, maxHz: 60, edrHeadroom: 1)
        }
        let n = s.nativeBounds.size
        return DisplayInfo(name: "内蔵ディスプレイ", icon: "iphone.gen3",
                           pixels: CGSize(width: max(n.width, n.height), height: min(n.width, n.height)),
                           maxHz: s.maximumFramesPerSecond, edrHeadroom: s.potentialEDRHeadroom)
        #else
        let s = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix("player") == true })?.screen
            ?? NSApp.keyWindow?.screen ?? NSScreen.main
        guard let s else { return DisplayInfo(name: "ディスプレイ", icon: "display", pixels: .zero, maxHz: 60, edrHeadroom: 1) }
        let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let builtIn = id.map { CGDisplayIsBuiltin($0) != 0 } ?? false
        var px = CGSize(width: s.frame.width * s.backingScaleFactor, height: s.frame.height * s.backingScaleFactor)
        if let id, let mode = CGDisplayCopyDisplayMode(id) {
            px = CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        }
        return DisplayInfo(name: builtIn ? "内蔵ディスプレイ · \(s.localizedName)" : s.localizedName,
                           icon: builtIn ? "laptopcomputer" : "display",
                           pixels: px, maxHz: s.maximumFramesPerSecond,
                           edrHeadroom: s.maximumPotentialExtendedDynamicRangeColorComponentValue)
        #endif
    }
}

struct AudioOutputInfo {
    enum Kind { case builtInSpeaker, headphones, bluetooth, airPlay, hdmi, usb, other }
    var name: String
    var kind: Kind
    var channels: Int
    var sampleRate: Double
    var spatial = false

    static var current: [AudioOutputInfo] {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        return session.currentRoute.outputs.map { out in
            let kind: Kind = switch out.portType {
            case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: .bluetooth
            case .airPlay: .airPlay
            case .HDMI: .hdmi
            case .builtInSpeaker: .builtInSpeaker
            case .headphones: .headphones
            case .usbAudio: .usb
            default: .other
            }
            let ch = kind == .hdmi ? session.maximumOutputNumberOfChannels : session.outputNumberOfChannels
            return AudioOutputInfo(name: kind == .builtInSpeaker ? "内蔵スピーカー" : out.portName, kind: kind,
                                   channels: ch, sampleRate: session.sampleRate, spatial: out.isSpatialAudioEnabled)
        }
        #else
        return CoreAudioOutput.defaultDevice().map { [$0] } ?? []
        #endif
    }
}

#if os(macOS)
/// CoreAudio から既定の出力デバイスを読む
private enum CoreAudioOutput {
    static func defaultDevice() -> AudioOutputInfo? {
        var id = AudioDeviceID(0)
        guard get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &id), id != 0 else { return nil }

        var name: Unmanaged<CFString>?
        var addr = address(kAudioObjectPropertyName)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let deviceName = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr
            ? (name?.takeRetainedValue() as String?) ?? "出力デバイス" : "出力デバイス"

        var transport = UInt32(0)
        _ = get(id, kAudioDevicePropertyTransportType, &transport)
        var rate = Float64(0)
        _ = get(id, kAudioDevicePropertyNominalSampleRate, &rate, scope: kAudioObjectPropertyScopeOutput)

        var kind: AudioOutputInfo.Kind
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            var source = UInt32(0)
            let hasSource = get(id, kAudioDevicePropertyDataSource, &source, scope: kAudioObjectPropertyScopeOutput)
            kind = hasSource && source == 0x6864706E /* 'hdpn' */ ? .headphones : .builtInSpeaker
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: kind = .bluetooth
        case kAudioDeviceTransportTypeAirPlay: kind = .airPlay
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: kind = .hdmi
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt: kind = .usb
        default: kind = .other
        }
        return AudioOutputInfo(name: deviceName, kind: kind, channels: outputChannels(id), sampleRate: rate)
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var addr = address(selector, scope: scope)
        guard AudioObjectHasProperty(object, &addr) else { return false }
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) } == noErr
    }

    private static func outputChannels(_ id: AudioDeviceID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 2 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 2 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        let n = list.reduce(0) { $0 + Int($1.mNumberChannels) }
        return n > 0 ? n : 2
    }
}
#endif
