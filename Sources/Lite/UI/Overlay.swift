import AppKit
import Combine
import SwiftUI

/// The capsule at the bottom of the screen. It never takes the focus.
@MainActor
final class Overlay {
    private let model: OverlayModel
    private var panel: NSPanel?
    private var wanted = false
    private var leaving: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(controller: Controller) {
        model = OverlayModel(controller: controller)
        // Let the hotkey handler start the microphone before doing any window layout.
        controller.$phase.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] phase in
            MainActor.assumeIsolated { phase == .idle ? self?.leave() : self?.show(phase) }
        }.store(in: &cancellables)
        controller.recognizer.$localState.map { $0 == .loading }.removeDuplicates().sink { [weak self] loading in
            MainActor.assumeIsolated { self?.model.isLoading = loading }
        }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.model.followApp() }
        }.store(in: &cancellables)
    }

    private func show(_ phase: Controller.Phase) {
        leaving?.cancel()
        let panel = panel ?? makePanel()
        self.panel = panel
        // A new recording moves it to the screen in use, even while an older message is still shown.
        if !wanted || phase == .preparing { place(panel) }
        model.show(phase)
        guard !wanted else { return }
        wanted = true
        panel.orderFrontRegardless()
        // The hidden pose has to be drawn once, or there is nothing to animate from.
        DispatchQueue.main.async { [self] in if wanted { model.isShown = true } }
    }

    private func leave() {
        guard wanted else { return }
        wanted = false
        model.isShown = false
        leaving = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
            // Nothing stays on screen, so nothing keeps drawing.
            model.clear()
        }
    }

    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrame(NSRect(x: area.midX - 260, y: area.minY + 24, width: 520, height: 90), display: true)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: OverlayView(model: model))
        return panel
    }
}

/// What the overlay shows. It keeps the last state while the overlay fades out.
@MainActor
final class OverlayModel: ObservableObject {
    struct App: Equatable {
        let name: String, icon: NSImage
        /// macOS hands out a new picture every time, which must not look like another app.
        static func == (a: App, b: App) -> Bool { a.name == b.name }
    }

    @Published private(set) var phase: Controller.Phase = .idle
    @Published private(set) var action: Action?
    /// Replace an outgoing result as a whole if the next dictation starts before it clears.
    private(set) var capsuleID = 0
    /// Length of the recording that is being processed.
    @Published private(set) var length = ""
    /// The app the words go to.
    @Published var app: App?
    @Published var isLoading = false
    @Published var isShown = false
    let controller: Controller

    init(controller: Controller) { self.controller = controller }

    /// Stopping and transcription share a single indicator, even for a very short tail.
    var progressLabel: String? {
        switch phase {
        case .stopping, .transcribing: isLoading ? "载入中" : "转写中"
        case .processing: "处理中"
        default: nil
        }
    }

    func show(_ new: Controller.Phase) {
        if new == .preparing, phase != .idle { capsuleID &+= 1 }
        if case .stopping(let end) = new {
            let seconds: Int
            if case .recording(let since) = phase { seconds = max(0, Int(end.timeIntervalSince(since))) }
            else { seconds = 0 }
            length = String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
        if !phase.isBusy, new.isBusy { length = ""; app = Self.frontmost() }
        phase = new
        action = controller.action
    }

    func clear() {
        phase = .idle
        app = nil
    }

    /// Spoken words go to whichever app is in front when they are ready. Text taken from an app stays with that app.
    func followApp() {
        guard phase.isBusy, phase != .processing || controller.recordedSeconds > 0 else { return }
        let front = Self.frontmost()
        if front != app { app = front }
    }

    private static func frontmost() -> App? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(), let icon = app.icon else { return nil }
        return App(name: app.localizedName ?? "", icon: icon)
    }
}

private enum Motion {
    static let arrive = Animation.easeOut(duration: 0.16)
    static let leave = Animation.easeIn(duration: 0.18)
    static var restart: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.05)),
                    removal: .opacity.animation(.easeIn(duration: 0.05)))
    }
    /// Between two states, so the capsule changes shape in one movement.
    static let change = Animation.spring(response: 0.34, dampingFraction: 0.84)
    static let pop = Animation.spring(response: 0.3, dampingFraction: 0.58)
    /// The old content is gone before the new one appears, so two texts never overlap.
    static var swap: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.09)), removal: .opacity.animation(.easeOut(duration: 0.08)))
    }
}

private enum Tint {
    static let surface = Color(red: 0.09, green: 0.09, blue: 0.10).opacity(0.94)
    static let edge = Color.white.opacity(0.14)
    static let quiet = Color.white.opacity(0.55)
    static let recording = Color.white
    static let working = Color.white.opacity(0.85)
    static let done = Color(red: 0.30, green: 0.85, blue: 0.45)
    static let warning = Color(red: 1.0, green: 0.76, blue: 0.28)
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let height: CGFloat = 42
    private static let shape = RoundedRectangle(cornerRadius: height / 2, style: .circular)

    var body: some View {
        let hidden = !model.isShown
        // Animate one fully laid-out capsule. The idle view has no width to interpolate
        // from, and arriving icons and bars should not run the in-session transitions.
        ZStack {
            if model.phase != .idle {
                ZStack { capsule.id(model.capsuleID).transition(Motion.restart) }
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .offset(y: hidden && !reduceMotion ? 4 : 0)
        .opacity(hidden ? 0 : 1)
        .animation(hidden ? Motion.leave : Motion.arrive, value: hidden)
        .padding(.bottom, 16)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }

    private var capsule: some View {
        HStack(spacing: 10) { leading; details }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, model.phase == .written ? 8 : 14)
            .padding(.vertical, 6)
            .frame(minWidth: Self.height, minHeight: Self.height)
            .background(Tint.surface, in: Self.shape)
            .clipShape(Self.shape)
            .overlay(Self.shape.strokeBorder(Tint.edge))
            .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
            .modifier(Shake(message: failure, enabled: !reduceMotion))
            .frame(maxWidth: 480, maxHeight: .infinity, alignment: .bottom)
            // Outside the frame that centres the capsule, so its place and its width change together.
            .animation(reduceMotion ? nil : Motion.change, value: model.phase)
            .animation(reduceMotion ? nil : Motion.change, value: model.isLoading)
            .animation(reduceMotion ? nil : Motion.change, value: model.app)
    }

    private var failure: String? { if case .failed(let text) = model.phase { text } else { nil } }

    /// One view for all states of a dictation, so the app icon stays put while everything next to it changes.
    @ViewBuilder private var leading: some View {
        switch model.phase {
        case .idle: EmptyView()
        case .preparing, .recording, .stopping, .transcribing, .processing, .written: target.transition(Motion.swap)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Tint.done).font(.system(size: 17)).transition(Motion.swap)
        case .notice: Image(systemName: "info.circle.fill").foregroundStyle(Tint.quiet).font(.system(size: 17)).transition(Motion.swap)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tint.warning).font(.system(size: 16)).transition(Motion.swap)
        }
    }

    private var target: some View {
        ZStack {
            if let app = model.app {
                Image(nsImage: app.icon).resizable().interpolation(.high)
                    .accessibilityLabel(app.name)
                    .id(app.name).transition(.blurReplace)
            } else {
                Image(systemName: model.progressLabel == nil ? "mic.fill" : "text.alignleft").font(.system(size: 15)).foregroundStyle(Tint.quiet).transition(.blurReplace)
            }
        }
        .frame(width: 26, height: 26)
        .overlay(alignment: .bottomTrailing) {
            if model.phase == .written {
                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Tint.done)
                    .font(.system(size: 14, weight: .bold))
                    .background(Circle().fill(Tint.surface).padding(-1))
                    .offset(x: 4, y: 4)
                    .accessibilityLabel("已写入")
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.2).combined(with: .opacity).animation(Motion.pop.delay(0.08)))
            }
        }
    }

    @ViewBuilder private var details: some View {
        switch model.phase {
        case .idle, .written:
            EmptyView()
        case .preparing, .recording, .stopping, .transcribing, .processing:
            if let action = model.action { Label(action.name, systemImage: action.icon).lineLimit(1).transition(Motion.swap) }
            time
            if let label = model.progressLabel {
                HStack(spacing: 6) {
                    WorkingIndicator(still: reduceMotion)
                    Text(label).fixedSize().contentTransition(.identity)
                }
                .foregroundStyle(Tint.working)
                .transition(.identity)
            } else {
                if model.phase == .preparing { LateText(text: "准备麦克风") }
                WaveBars(controller: model.controller, preparing: model.phase == .preparing, still: reduceMotion)
                    .transition(.identity)
            }
        case .done(let text), .notice(let text), .failed(let text):
            Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.vertical, 3).transition(Motion.swap)
        }
    }

    private var isRecording: Bool { if case .recording = model.phase { true } else { false } }

    /// Same place and width from the first moment to the end, so nothing next to it moves.
    @ViewBuilder private var time: some View {
        if isRecording || model.phase == .preparing || !model.length.isEmpty {
            ZStack {
                // The same digits in another view: fading between them would only flicker.
                switch model.phase {
                case .recording(let since): Text(since, style: .timer).transition(.identity)
                case .preparing: Text("0:00").opacity(0.45).transition(.identity)
                default: Text(model.length).opacity(0.5).transition(.identity)
                }
            }
            .monospacedDigit().transition(Motion.swap)
        }
    }
}

/// Appears only when a step takes longer than usual, so quick ones do not flicker.
private struct LateText: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Group { if shown { Text(text).foregroundStyle(Tint.quiet).transition(.opacity) } }
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.change) { shown = true }
            }
    }
}

/// One short shake for a new error.
private struct Shake: ViewModifier {
    let message: String?
    let enabled: Bool
    @State private var count = 0

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: count) { view, x in view.offset(x: x) } keyframes: { _ in
                CubicKeyframe(-6, duration: 0.06)
                CubicKeyframe(5, duration: 0.08)
                CubicKeyframe(-3, duration: 0.08)
                CubicKeyframe(0, duration: 0.09)
            }
            .onChange(of: message) { if message != nil, enabled { count += 1 } }
    }
}

/// A separate shape and label signal that the hotkey has already stopped dictation.
private struct WorkingIndicator: View {
    let still: Bool

    var body: some View {
        Group {
            if still {
                Image(systemName: "hourglass")
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
                    Circle()
                        .stroke(AngularGradient(colors: [.white.opacity(0.12), .white], center: .center), lineWidth: 2)
                        .rotationEffect(.degrees(360 * turn))
                        .transaction { $0.animation = nil }
                }
            }
        }
        .frame(width: 13, height: 13)
        .accessibilityHidden(true)
    }
}

/// Static dots while preparing, microphone level only during recording.
private struct WaveBars: View {
    let controller: Controller
    let preparing: Bool
    /// Reduce Motion: the bars keep showing the level, but nothing moves by itself.
    let still: Bool
    @State private var bars = Bars()

    private static let width: CGFloat = 3, gap: CGFloat = 2.5, height: CGFloat = 20

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: preparing)) { context in
            // Read here instead of observed, so the level does not redraw the whole capsule.
            // Leave the dots at rest until the microphone actually starts.
            let heights = bars.advance(to: context.date.timeIntervalSinceReferenceDate,
                                       level: preparing ? 0 : CGFloat(controller.level), still: still)
            Canvas { graphics, size in
                for (i, value) in heights.enumerated() {
                    let height = Self.width + (Self.height - Self.width) * value
                    let bar = CGRect(x: CGFloat(i) * (Self.width + Self.gap), y: (size.height - height) / 2, width: Self.width, height: height)
                    graphics.fill(Path(roundedRect: bar, cornerRadius: Self.width / 2), with: .foreground)
                }
            }
        }
        .foregroundStyle(preparing ? Tint.quiet : Tint.recording)
        .frame(width: CGFloat(Bars.count) * (Self.width + Self.gap) - Self.gap, height: Self.height)
        .accessibilityHidden(true)
    }
}

/// Bar heights, 0…1. They rise quickly and fall slowly, so they never jump between two level readings.
@MainActor
private final class Bars {
    // 11 bars occupy the same 58 pt as the ring and status, keeping the timer anchored.
    static let count = 11
    private var heights = [CGFloat](repeating: 0, count: count)
    private var last: TimeInterval?

    func advance(to now: TimeInterval, level: CGFloat, still: Bool) -> [CGFloat] {
        let elapsed = min(0.1, max(0.001, now - (last ?? now - 1 / 60)))
        last = now
        for i in 0..<Self.count {
            let place = Double(i) / Double(Self.count - 1)
            // Higher in the middle, with a slow drift of its own for every bar.
            let drift = still ? 1 : 0.8 + 0.2 * sin(now * (2.2 + 0.65 * Double(i)) + Double(i) * 2.1)
            let target = min(1, max(0, level)) * (0.5 + 0.5 * sin(.pi * (place * 0.8 + 0.1))) * drift
            let speed = target > heights[i] ? 0.045 : 0.16
            heights[i] += (target - heights[i]) * (1 - exp(-elapsed / speed))
        }
        return heights
    }
}
