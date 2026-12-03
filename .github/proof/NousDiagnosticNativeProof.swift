#if DEBUG
import AppKit
import CodexBarCore
import SwiftUI

@MainActor
enum MenuBarLayoutNativeProof {
    static func runIfRequested() -> Bool {
        guard CommandLine.arguments.contains("--menu-layout-proof") else { return false }
        guard CommandLine.arguments.count == 5 else {
            print("Expected a synthetic case, an isolated home, and an output PNG")
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = Delegate(
            scenario: CommandLine.arguments[2],
            home: URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true),
            output: CommandLine.arguments[4])
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        return true
    }

    @MainActor
    private final class Delegate: NSObject, NSApplicationDelegate {
        let scenario: String
        let home: URL
        let output: String
        private var window: NSWindow?

        init(scenario: String, home: URL, output: String) {
            self.scenario = scenario
            self.home = home
            self.output = output
        }

        func applicationDidFinishLaunching(_: Notification) {
            Task { @MainActor in
                do { try await self.capture() } catch {
                    print("Proof failed: \(error.localizedDescription)")
                    exit(1)
                }
            }
        }

        private func capture() async throws {
            let rejectedHost = self.scenario == "rejected-host"
            let host = rejectedHost ? "stored.example" : "portal.nousresearch.com"
            let auth = """
            {"providers":{"nous":{"access_token":"fixture-token","portal_base_url":"https://\(host)"}}}
            """
            try Data(auth.utf8).write(to: self.home.appendingPathComponent("auth.json"))
            let environment = ["HOME": self.home.path, "HERMES_HOME": self.home.path]
            let browser = BrowserDetection(cacheTTL: 0)
            let requestContext = ProviderFetchContext(
                runtime: .app,
                sourceMode: .api,
                includeCredits: false,
                webTimeout: 1,
                webDebugDumpHTML: false,
                verbose: true,
                env: environment,
                settings: nil,
                fetcher: UsageFetcher(environment: environment),
                claudeFetcher: ClaudeUsageFetcher(browserDetection: browser, environment: environment),
                browserDetection: browser)
            let transport = ProviderHTTPTransportHandler { request in
                guard let url = request.url,
                      url.absoluteString == "https://portal.nousresearch.com/api/oauth/account",
                      let response = HTTPURLResponse(
                          url: url,
                          statusCode: 200,
                          httpVersion: nil,
                          headerFields: ["Content-Type": "application/json"])
                else { throw URLError(.badURL) }
                let body = """
                {"subscription":{"plan":"Ultra","monthly_credits":220,"credits_remaining":55},
                 "purchased_credits_remaining":19.25,
                 "paid_service_access":{"has_active_subscription":true,"total_usable_credits":74.25}}
                """
                return (Data(body.utf8), response)
            }
            let result = try await NousDiagnosticProofBridge.fetch(requestContext, transport: transport)
            guard result.usage.primary?.usedPercent == 75,
                  let metadata = ProviderDefaults.metadata[.nous] else { throw URLError(.cannotParseResponse) }
            let model = UsageMenuCardView.Model.make(.init(
                provider: .nous,
                metadata: metadata,
                snapshot: result.usage,
                credits: nil,
                creditsError: nil,
                dashboardError: nil,
                tokenSnapshot: nil,
                tokenError: nil,
                account: AccountInfo(email: nil, plan: result.usage.loginMethod(for: .nous)),
                isRefreshing: false,
                lastError: result.diagnostic,
                usageBarsShowUsed: false,
                resetTimeDisplayStyle: .absolute,
                tokenCostUsageEnabled: false,
                showOptionalCreditsAndExtraUsage: true,
                hidePersonalInfo: true,
                usesLiveSubtitle: false,
                now: result.usage.updatedAt))
            let shouldWarn = self.scenario == "before" || rejectedHost
            guard (model.subtitleStyle == .error) == shouldWarn else {
                print("Unexpected subtitle style: \(model.subtitleStyle), text: \(model.subtitleText)")
                throw URLError(.cannotDecodeContentData)
            }
            if shouldWarn {
                let expected = rejectedHost ? "rejectedStoredHost=stored.example" : "credential=hermes"
                guard model.subtitleText.contains(expected) else { throw URLError(.cannotDecodeContentData) }
            }
            print("Proof \(self.scenario): quota=75% used, warning=\(shouldWarn), subtitle=\(model.subtitleText)")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 355),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false)
            self.window = window
            window.title = "CodexBar – Nous Portal (synthetic data)"
            window.appearance = NSAppearance(named: .aqua)
            let view = UsageMenuCardView(model: model, width: 380)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .padding(20)
                .frame(width: 420, height: 355, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
            window.contentView = NSHostingView(rootView: view)
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            try await Task.sleep(for: .seconds(2))
            guard window.isVisible, let screen = window.screen, screen.frame.contains(window.frame) else {
                throw URLError(.resourceUnavailable)
            }
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), self.output]
            try capture.run()
            capture.waitUntilExit()
            guard capture.terminationStatus == 0, FileManager.default.fileExists(atPath: self.output) else {
                throw URLError(.cannotCreateFile)
            }
            exit(0)
        }
    }
}
#endif
