#if DEBUG
import AppKit
import CodexBarCore
import CoreGraphics

/// Runs before settings, credential access, or provider startup.
@MainActor
enum MenuBarLayoutNativeProof {
    static func runIfRequested() -> Bool {
        guard let index = CommandLine.arguments.firstIndex(of: "--menu-layout-proof") else { return false }
        let arguments = CommandLine.arguments
        guard arguments.indices.contains(index + 1),
              let fixture = Fixture(rawValue: arguments[index + 1]),
              let output = ProcessInfo.processInfo.environment["CODEXBAR_OPENAI_PROOF_DIR"]
        else {
            print("Missing synthetic fixture or capture directory")
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Delegate(fixture: fixture, output: URL(fileURLWithPath: output, isDirectory: true))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        return true
    }

    private enum Fixture: String {
        case billing
        case admin

        var label: String {
            switch self {
            case .billing: "OpenAI Prepaid"
            case .admin: "OpenAI Admin API"
            }
        }

        var expectedBalance: String {
            switch self {
            case .billing: "$99.89"
            case .admin: "–"
            }
        }

        func snapshot(now: Date) -> UsageSnapshot {
            let cost: ProviderCostSnapshot = switch self {
            case .billing:
                .init(used: 91.11, limit: 191, currencyCode: "USD", period: "API credits", balance: 99.89, updatedAt: now)
            case .admin:
                .init(used: 25.50, limit: 0, currencyCode: "USD", period: "Today", updatedAt: now)
            }
            return UsageSnapshot(
                primary: nil,
                secondary: nil,
                providerCost: cost,
                updatedAt: now,
                identity: ProviderIdentitySnapshot(
                    providerID: .openai,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: self == .billing ? "API balance: $99.89" : "Admin API"))
        }
    }

    @MainActor
    private final class Delegate: NSObject, NSApplicationDelegate {
        private let fixture: Fixture
        private let output: URL
        private let itemName = "codexbar-openai-synthetic-proof"
        private var item: NSStatusItem?

        init(fixture: Fixture, output: URL) {
            self.fixture = fixture
            self.output = output
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            let now = Date()
            let snapshot = self.fixture.snapshot(now: now)
            let data = MenuBarLayoutRenderData(
                provider: .openai,
                iconKey: "openai-synthetic-proof",
                providerName: self.fixture.label,
                accountLabel: nil,
                laneLabels: MenuBarLayoutLaneLabels(provider: .openai, snapshot: snapshot),
                primary: nil,
                secondary: nil,
                tertiary: nil,
                session: nil,
                weekly: nil,
                scopedWeekly: nil,
                scopedWeeklyTitle: nil,
                automatic: nil,
                automaticText: nil,
                sessionPace: nil,
                weeklyPace: nil,
                automaticPace: nil,
                runsOut: nil,
                balance: MenuBarLayoutBalanceResolver.balance(provider: .openai, snapshot: snapshot),
                costToday: nil,
                cost30d: nil,
                metrics: .unavailable)
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            self.item = item
            item.autosaveName = self.itemName
            item.isVisible = true
            guard let button = item.button else { self.fail("Missing native status item button") }
            let rendered = MenuBarLayoutRenderer().render(
                layout: MenuBarLayout(lines: [[.providerName, .separatorDot, .balance]]),
                data: data,
                icon: nil,
                options: MenuBarLayoutRenderOptions(
                    size: .regular,
                    highContrast: false,
                    showUsed: true,
                    conditionals: [],
                    appearanceName: button.effectiveAppearance.name.rawValue,
                    isDebugApp: false,
                    now: now))
            let title = rendered.attributedTitle.string
            guard title.hasPrefix(self.fixture.label), title.hasSuffix(self.fixture.expectedBalance) else {
                self.fail("Unexpected production renderer title: \(title)")
            }
            item.length = StatusItemController.applyMenuBarLayoutContent(rendered, for: button, gap: .regular)
            print("Native status item renderer: \(title)")
            Task { @MainActor in
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(500))
                    if let bounds = self.captureBounds(for: button), self.capture(bounds) {
                        exit(0)
                    }
                }
                self.fail("Native menu bar crop did not contain visible text for \(self.fixture.label)")
            }
        }

        private func captureBounds(for button: NSStatusBarButton) -> CGRect? {
            let display = CGDisplayBounds(CGMainDisplayID())
            let menuBar = CGRect(x: display.minX, y: display.minY, width: display.width, height: 48)
            let hosted = MenuBarStatusItemWindowProbe.snapshots(matching: [self.itemName])
                .first { $0.isOnscreen && $0.isWithinDisplayBounds && menuBar.contains($0.bounds) }
            if let bounds = hosted?.bounds, bounds.width >= 45, bounds.height >= 12 {
                return bounds.integral
            }
            guard self.item?.isVisible == true, let window = button.window, window.isVisible,
                  let primary = NSScreen.screens.first
            else { return nil }
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            let bounds = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            guard bounds.width >= 45, bounds.height >= 12, menuBar.contains(bounds) else { return nil }
            return bounds.integral
        }

        private func capture(_ bounds: CGRect) -> Bool {
            let region = [bounds.minX, bounds.minY, bounds.width, bounds.height].map { String(Int($0)) }.joined(separator: ",")
            let file = self.output.appendingPathComponent("openai-balance-\(self.fixture.rawValue).png")
            try? FileManager.default.removeItem(at: file)
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-R\(region)", file.path]
            do {
                try capture.run()
                capture.waitUntilExit()
            } catch {
                self.fail("Could not start screencapture: \(error)")
            }
            guard capture.terminationStatus == 0, FileManager.default.fileExists(atPath: file.path) else {
                return false
            }
            guard let png = try? Data(contentsOf: file), let bitmap = NSBitmapImageRep(data: png),
                  let center = bitmap.colorAt(x: 0, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            else { return false }
            // The runner can briefly return an entirely blank region for a newly launched status item.
            var contrastingPixels = 0
            for y in 2..<max(2, bitmap.pixelsHigh - 2) {
                for x in 2..<max(2, bitmap.pixelsWide - 2) {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if abs(pixel.greenComponent - center.greenComponent) >= 0.30 { contrastingPixels += 1 }
                }
            }
            guard contrastingPixels >= 30 else { return false }
            print("Captured native menu bar region \(region)")
            return true
        }

        private func fail(_ message: String) -> Never {
            print(message)
            exit(1)
        }
    }
}
#endif
