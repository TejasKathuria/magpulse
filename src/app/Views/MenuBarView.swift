import SwiftUI
import AppKit
import Combine

public final class MenuBarIconAnimator: ObservableObject {
    @Published public private(set) var currentImage: NSImage

    private var timer: Timer?
    private var phase: Double = 0.0
    private var cancellables = Set<AnyCancellable>()
    private let manager = MagpulseManager.shared

    public init() {
        self.currentImage = MenuBarIconAnimator.makeIdleImage()

        Publishers.CombineLatest4(
            manager.$isMasterEnabled,
            manager.$isPulsing,
            manager.$isTesting,
            manager.$isShowingCompletionGreen
        )
        .combineLatest(manager.$selectedColor, manager.$batteryIsCharging)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] state, _, _ in
            let (enabled, pulsing, testing, completionGreen) = state
            self?.updateAnimationState(
                pulsing: enabled && (pulsing || testing),
                solidGreen: enabled && completionGreen
            )
        }
        .store(in: &cancellables)
    }

    deinit {
        timer?.invalidate()
    }

    private func updateAnimationState(pulsing: Bool, solidGreen: Bool) {
        if pulsing {
            if timer == nil {
                phase = 0.0
                let interval = 0.05 // 20 fps while active, 0 fps when idle
                timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                    guard let self = self else { return }
                    let speed = max(0.5, self.manager.pulseSpeed)
                    self.phase = (self.phase + (interval / speed)).truncatingRemainder(dividingBy: 1.0)
                    let b = (1.0 - cos(2.0 * .pi * self.phase)) / 2.0
                    let intensity = CGFloat(0.25 + 0.75 * pow(b, 1.8))
                    self.currentImage = MenuBarIconAnimator.makeGlowingImage(
                        color: self.manager.effectivePulseColor,
                        intensity: intensity
                    )
                }
            }
            let b = (1.0 - cos(2.0 * .pi * phase)) / 2.0
            let intensity = CGFloat(0.25 + 0.75 * pow(b, 1.8))
            currentImage = MenuBarIconAnimator.makeGlowingImage(
                color: manager.effectivePulseColor,
                intensity: intensity
            )
        } else if solidGreen {
            timer?.invalidate()
            timer = nil
            phase = 0.0
            currentImage = MenuBarIconAnimator.makeGlowingImage(
                color: .green,
                intensity: 1.0
            )
        } else {
            timer?.invalidate()
            timer = nil
            phase = 0.0
            currentImage = MenuBarIconAnimator.makeIdleImage()
        }
    }

    private static func makeIdleImage() -> NSImage {
        let img = NSImage(systemSymbolName: "bolt.horizontal", accessibilityDescription: "Magpulse")
            ?? NSImage(size: NSSize(width: 18, height: 18))
        img.isTemplate = true
        return img
    }

    private static func makeGlowingImage(color: PulseColor, intensity: CGFloat) -> NSImage {
        let size = NSSize(width: 24, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let baseColor: NSColor
            let coreColor: NSColor
            switch color {
            case .amber, .progress, .syncWithBattery:
                baseColor = NSColor(calibratedRed: 1.0, green: 0.58, blue: 0.05, alpha: 1.0)
                coreColor = NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.35, alpha: 1.0)
            case .green:
                baseColor = NSColor(calibratedRed: 0.15, green: 0.90, blue: 0.35, alpha: 1.0)
                coreColor = NSColor(calibratedRed: 0.55, green: 1.0, blue: 0.65, alpha: 1.0)
            }

            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
            guard let symbol = NSImage(systemSymbolName: "bolt.horizontal.fill", accessibilityDescription: "Magpulse")?
                .withSymbolConfiguration(symbolConfig) else {
                return true
            }

            let symSize = symbol.size
            let drawRect = NSRect(
                x: (rect.width - symSize.width) / 2.0,
                y: (rect.height - symSize.height) / 2.0,
                width: symSize.width,
                height: symSize.height
            )

            // Tinted symbol image
            let tinted = NSImage(size: symSize, flipped: false) { symRect in
                symbol.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                let fillCol = baseColor.blended(withFraction: intensity * 0.45, of: coreColor) ?? baseColor
                fillCol.withAlphaComponent(0.6 + 0.4 * intensity).setFill()
                symRect.fill(using: .sourceAtop)
                return true
            }

            // Soft outer glow
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = baseColor.withAlphaComponent(0.55 + 0.45 * intensity)
            shadow.shadowBlurRadius = 2.5 + 4.5 * intensity
            shadow.shadowOffset = .zero
            shadow.set()

            tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            // Draw a second pass for a stronger, crisp neon-like glow
            tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 0.85 * intensity)
            NSGraphicsContext.restoreGraphicsState()

            return true
        }
        image.isTemplate = false
        return image
    }
}

public struct MenuBarView: View {
    @ObservedObject var manager: MagpulseManager

    public var body: some View {
        VStack {
            // Status Header
            HStack {
                Circle()
                    .fill(manager.isMasterEnabled && (manager.isPulsing || manager.isTesting || manager.isShowingCompletionGreen) ? manager.effectivePulseColor.displayColor : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(.vertical, 4)

            Divider()

            // Toggle Master
            Button(action: {
                manager.isMasterEnabled.toggle()
            }) {
                HStack {
                    Image(systemName: manager.isMasterEnabled ? "checkmark.circle.fill" : "circle")
                    Text(manager.isMasterEnabled ? "Magpulse: Enabled" : "Magpulse: Disabled")
                }
            }

            // Quick Color switch
            Menu("Color: \(manager.selectedColor.rawValue)") {
                Button("Amber / Orange") {
                    manager.selectedColor = .amber
                }
                Button("Green") {
                    manager.selectedColor = .green
                }
                Button("Sync with Battery") {
                    manager.selectedColor = .syncWithBattery
                }
                Button("Based on Progress") {
                    manager.selectedColor = .progress
                }
            }

            // Test Pulse
            Button("Test Pulse (5s)") {
                manager.triggerTestPulse(duration: 5.0)
            }
            .disabled(!manager.isMasterEnabled)

            Divider()

            // Open Window
            Button("Open Magpulse Settings...") {
                NSApp.activate(ignoringOtherApps: true)
                for window in NSApp.windows {
                    window.makeKeyAndOrderFront(nil)
                }
            }

            Divider()

            // Quit
            Button("Quit Magpulse") {
                manager.stopPulsing()
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private var statusText: String {
        if !manager.isMasterEnabled {
            return "Magpulse Disabled"
        }
        if manager.isTesting {
            return "Testing MagSafe LED..."
        }
        if manager.isShowingCompletionGreen {
            return "Task complete — Green (6s)"
        }
        if manager.isPulsing {
            if let agent = manager.activeAgentId {
                return "Active: \(agent)"
            }
            return "Pulsing MagSafe LED"
        }
        return "Idle (Monitoring)"
    }
}
