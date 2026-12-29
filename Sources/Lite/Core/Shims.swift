import AppKit
import Foundation

// Small stand-ins for the parts of TypeWhisper the ported Core files refer to.

enum AppConstants {
    static let loggerSubsystem = "dev.local.typewhisper-lite"
    static let isRunningTests = NSClassFromString("XCTestCase") != nil
    static let appSupportDirectory: URL = {
        if let override = ProcessInfo.processInfo.environment["LITE_DATA_DIR"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if isRunningTests {
            return FileManager.default.temporaryDirectory.appendingPathComponent("typewhisper-lite-tests", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TypeWhisperLite", isDirectory: true)
    }()
}

func localizedAppText(
    _ english: String, de _: String, ja _: String? = nil, zh chinese: String? = nil, es _: String? = nil, ru _: String? = nil
) -> String {
    chinese ?? english
}

enum WorkflowHotkeyBehavior: String, Codable, Hashable, Sendable {
    case startDictation
    case processSelectedText
}

enum WorkflowHotkeyRecordingMode: String, Codable, Hashable, Sendable {
    case hybrid
    case toggle
    case pushToTalk

    /// The global shortcut slot whose press and release handling this mode shares.
    var slotType: HotkeySlotType {
        switch self {
        case .hybrid: .hybrid
        case .toggle: .toggle
        case .pushToTalk: .pushToTalk
        }
    }
}

/// Whether 100 ms of the 16 kHz recording is speech, judged by its level.
enum DictationSpeechActivity {
    static let framesPerSecond = 10
    static let frameSampleCount = Int(AudioRecordingService.targetSampleRate) / framesPerSecond
    static let speechRMSFloor: Float = 0.004

    static func frameContainsSpeech(_ frame: ArraySlice<Float>) -> Bool {
        guard !frame.isEmpty else { return false }
        return sqrt(frame.reduce(Float(0)) { $0 + $1 * $1 } / Float(frame.count)) >= speechRMSFloor
    }
}

/// Clipboard content that the app it came from marked as confidential, for example a password.
enum ConfidentialClipboard {
    static let markerTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.ConcealedType"),
        .init("com.agilebits.onepassword"),
    ]

    static func isMarked(_ pasteboard: NSPasteboard) -> Bool {
        let itemTypes = (pasteboard.pasteboardItems ?? []).flatMap(\.types)
        return !markerTypes.isDisjoint(with: itemTypes + (pasteboard.types ?? []))
    }
}

/// Lite has no rules per website, so the browser is never asked for its URL.
final class BrowserURLResolver: @unchecked Sendable {
    func activeURL(for _: String) async -> URL? { nil }
    func activeBrowserInfo(for _: String) async -> (url: URL?, title: String?) { (nil, nil) }
}

enum SupportedMeetingBrowser {
    static let safari = "com.apple.Safari"
    static let automaticURLBundleIdentifiers: Set<String> = [
        safari, "company.thebrowser.Browser", "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium", "com.bookry.wavebox",
    ]
    static let reminderOnlyBundleIdentifiers: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "app.zen-browser.zen",
    ]
}
