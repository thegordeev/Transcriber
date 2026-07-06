import Cocoa
import SwiftUI
import Combine

/// Управляет плавающей pill-панелью записи.
/// Figma: капсула 116×28, SF Compact Display Medium 10px.
class RecordingPanelController: ObservableObject {
    private var window: NSWindow?
    private var hostingView: NSHostingView<RecordingPanelView>?
    private let appState: AppState
    private let onStop: () -> Void

    @Published var panelState: PanelState = .recording

    enum PanelState: Equatable {
        case recording
        case processing
        case done(String)
        case error(String)
        case cancelled
    }

    init(appState: AppState, onStop: @escaping () -> Void) {
        self.appState = appState
        self.onStop = onStop
    }

    func show() {
        panelState = .recording

        if window == nil {
            let panelView = RecordingPanelView(
                appState: appState,
                panelController: self,
                onStop: onStop
            )
            createWindow(with: panelView)
        }

        window?.orderFront(nil)
        window?.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            window?.animator().alphaValue = 1
        }
    }

    func showProcessing() {
        panelState = .processing
    }

    func showDone(_ message: String = "Готово!") {
        panelState = .done(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.hide()
        }
    }

    func showError(_ message: String) {
        panelState = .error(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.hide()
        }
    }

    /// Запись отменена — аудио выброшено, никуда не отправлено
    func showCancelled() {
        panelState = .cancelled
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.hide()
        }
    }

    func hide() {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            window?.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.window?.orderOut(nil)
        })
    }

    private func createWindow(with view: RecordingPanelView) {
        // Figma: pill 116×28 + запас для теней
        let panelWidth: CGFloat = 140
        let panelHeight: CGFloat = 48

        guard let screen = NSScreen.main else { return }
        let screenFrame = screen.visibleFrame
        let x = screenFrame.midX - panelWidth / 2
        let y = screenFrame.minY + 48

        let frame = NSRect(x: x, y: y, width: panelWidth, height: panelHeight)

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: view)
        hosting.layer?.backgroundColor = .clear
        panel.contentView = hosting

        self.window = panel
        self.hostingView = hosting
    }
}

// MARK: - Figma colors

private let accentPurple = Color(red: 128/255, green: 134/255, blue: 243/255)
private let accentPurpleDark = Color(red: 99/255, green: 107/255, blue: 228/255)
private let processingGray = Color(red: 181/255, green: 182/255, blue: 184/255)
private let errorOrange = Color(red: 243/255, green: 91/255, blue: 20/255)

// MARK: - Pill background

private struct PillBG: ViewModifier {
    let color: Color
    func body(content: Content) -> some View {
        content
            .frame(width: 116, height: 28)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 80).fill(color)
                    RoundedRectangle(cornerRadius: 80).fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.455), Color.white.opacity(0.63)],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 80))
            .shadow(color: .black.opacity(0.05), radius: 2, y: 2)
            .shadow(color: .black.opacity(0.04), radius: 6, y: 6)
    }
}

// MARK: - Main View

struct RecordingPanelView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var panelController: RecordingPanelController
    var onStop: () -> Void

    // Figma: SF Compact Display Medium 10px
    private let pillFont = Font.custom("SFCompactDisplay-Medium", size: 10)

    var body: some View {
        switch panelController.panelState {
        case .recording:
            recordingPill
        case .processing:
            textPill(bg: processingGray, text: "Обработка...", indicator: AnyView(dotsCircle))
        case .done(let msg):
            textPill(bg: accentPurple, text: msg, indicator: AnyView(checkCircle))
        case .error(let msg):
            textPill(bg: errorOrange, text: msg, indicator: AnyView(errorCircle))
        case .cancelled:
            textPill(bg: processingGray, text: "Отменено", indicator: AnyView(cancelCircle))
        }
    }

    // MARK: - Recording pill

    private var recordingPill: some View {
        HStack(spacing: 6) {
            // Timer (Figma: left:8)
            Text(formatDuration(appState.recordingDuration))
                .font(pillFont)
                .foregroundColor(.white)
                .fixedSize()

            // Bars — заполняют всё между таймером и кнопкой
            TalkingMeter(level: appState.audioLevel)
                .frame(height: 16)

            // Кнопка отмены (Figma: 20×20, left:92 → right:4):
            // запись выбрасывается, ничего не отправляется на распознавание
            Button(action: onStop) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color(red: 133/255, green: 139/255, blue: 246/255), accentPurpleDark],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .frame(width: 20, height: 20)
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            .help("Отменить запись (без распознавания)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .modifier(PillBG(color: accentPurple))
    }

    // MARK: - Text pill (processing / done / error)

    private func textPill(bg: Color, text: String, indicator: AnyView) -> some View {
        HStack(spacing: 0) {
            Text(text)
                .font(pillFont)
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 4)
            indicator
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .modifier(PillBG(color: bg))
    }

    // MARK: - Indicators (Figma: 20×20 circles)

    private var checkCircle: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(
                    colors: [Color(red: 133/255, green: 139/255, blue: 246/255), accentPurpleDark],
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(width: 20, height: 20)
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.white)
        }
    }

    private var dotsCircle: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.45, green: 0.45, blue: 0.47))
                .frame(width: 20, height: 20)
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.white).frame(width: 3, height: 3)
                }
            }
        }
    }

    private var cancelCircle: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.45, green: 0.45, blue: 0.47))
                .frame(width: 20, height: 20)
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.white)
        }
    }

    private var errorCircle: some View {
        ZStack {
            Circle()
                .fill(errorOrange)
                .frame(width: 20, height: 20)
            Text("!")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.white)
        }
    }

    private func formatDuration(_ d: TimeInterval) -> String {
        String(format: "%d:%02d", Int(d) / 60, Int(d) % 60)
    }
}

// MARK: - Talking Meter
// Figma: 11 баров, gap 3px, flex ширина, высота 16px.
// Тишина: все 2px. Макс: все 16px. Каждый бар — отдельная "частота".

struct TalkingMeter: View {
    let level: Float

    private let barCount = 11
    private let gap: CGFloat = 3
    private let minH: CGFloat = 2
    private let maxH: CGFloat = 16

    // Seed для стабильных рандомных множителей на каждый бар
    // Меняются при каждом обновлении level через @State
    @State private var seeds: [UInt64] = (0..<11).map { _ in UInt64.random(in: 0..<UInt64.max) }

    var body: some View {
        let boosted = min(max(CGFloat(level) * 3.0, 0), 1)

        HStack(spacing: gap) {
            ForEach(0..<barCount, id: \.self) { i in
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 1)
                    .frame(height: barH(index: i, base: boosted))
            }
        }
        .onChange(of: level) { _ in
            // Обновляем seeds чтобы бары двигались независимо
            seeds = (0..<barCount).map { _ in UInt64.random(in: 0..<UInt64.max) }
        }
        .animation(.easeOut(duration: 0.07), value: level)
    }

    private func barH(index: Int, base: CGFloat) -> CGFloat {
        guard base > 0.01 else { return minH }
        // Используем seed для детерминированного но разного множителя
        let seed = index < seeds.count ? seeds[index] : 0
        let factor = CGFloat(seed % 1000) / 1000.0 * 0.7 + 0.3 // 0.3...1.0
        return minH + (maxH - minH) * base * factor
    }
}
