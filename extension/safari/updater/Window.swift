import AppKit
import SwiftUI

private extension Plan {
    var safariStatus: String {
        switch (hasSafari, hasSettings) {
        case (true, true): return "Safari extension and settings included"
        case (true, false): return "Safari settings missing"
        case (false, true): return "Safari extension missing"
        case (false, false): return "Safari extension and settings missing"
        }
    }
}

@main
struct PrismSafariUpdaterApp: App {
    @NSApplicationDelegateAdaptor(UpdateSession.self) private var session

    var body: some Scene {
        Window("Prism Safari Updater", id: "updater") {
            UpdatePanel(session: session)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

@MainActor
private final class UpdateSession: NSObject, NSApplicationDelegate, ObservableObject {
    enum Phase {
        case checking
        case ready(Plan)
        case installing(String, Double, String)
        case finished(String, Receipt)
        case failed(String, String)
    }

    @Published private(set) var phase = Phase.checking
    private var started = false

    var installing: Bool {
        if case .installing = phase { return true }
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        check()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        installing ? .terminateCancel : .terminateNow
    }

    func check() {
        guard !installing else { return }
        if case .checking = phase, started { return }
        started = true
        phase = .checking
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let plan = try Updater.check()
                DispatchQueue.main.async { self.phase = .ready(plan) }
            } catch {
                DispatchQueue.main.async {
                    self.phase = .failed("Couldn’t check for updates", error.localizedDescription)
                }
            }
        }
    }

    func install() {
        guard case let .ready(plan) = phase, plan.needsUpdate || plan.canRebuild else { return }
        let title = plan.needsRepair ? "Restoring Safari support" : "Building Prism \(plan.latest)"
        phase = .installing(title, 0, "Preparing the source build…")
        // macOS 14 predates SwiftUI’s windowDismissBehavior.
        let window = NSApp.mainWindow
        if #unavailable(macOS 15) { window?.styleMask.remove(.closable) }
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Phase
            do {
                let receipt = try Updater.install(plan) { fraction, message in
                    DispatchQueue.main.async {
                        guard self.installing else { return }
                        self.phase = .installing(title, min(1, max(0, fraction)), message)
                    }
                }
                outcome = .finished(plan.latest, receipt)
            } catch {
                outcome = .failed("Couldn’t finish the update", error.localizedDescription)
            }
            DispatchQueue.main.async {
                self.phase = outcome
                if #unavailable(macOS 15) { window?.styleMask.insert(.closable) }
                NSApp.activate()
            }
        }
    }
}

private struct UpdatePanel: View {
    @ObservedObject var session: UpdateSession
    private let accent = Color(red: 0.37, green: 0.33, blue: 0.88)
    private let icon = NSWorkspace.shared.icon(forFile: "/Applications/Prism.app")

    var body: some View {
        if #available(macOS 15, *) {
            panel.windowDismissBehavior(session.installing ? .disabled : .enabled)
                .windowFullScreenBehavior(.disabled)
        } else {
            panel
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: icon).resizable().frame(width: 74, height: 74).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    details
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 5)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            if !session.installing {
                Divider()
                HStack(spacing: 10) {
                    actions
                }
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
        }
        .frame(width: 520)
        .tint(accent)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).lineSpacing(2)
    }

    @ViewBuilder private func offer(_ plan: Plan) -> some View {
        if plan.needsUpdate {
            heading("Prism \(plan.latest) is available")
        } else if plan.needsRepair {
            heading("Restore Safari support")
        } else {
            heading("Prism is up to date")
        }
        Label("Prism \(plan.current) · \(plan.safariStatus)", systemImage: "safari")
            .font(.subheadline.weight(.medium))

        if plan.needsUpdate || plan.canRebuild {
            if plan.needsUpdate || plan.needsRepair {
                Text("Build Prism \(plan.latest) from official source with Prism for Safari and the Safari row in Settings → Browser integration.")
                    .lineSpacing(2)
            } else {
                Text("Both Safari features are installed. Use Update here when a new version is available. Prism’s own Restart & update replaces the custom build.")
                    .lineSpacing(2)
            }
            note(plan.needsUpdate || plan.needsRepair
                 ? "Finish downloads first. The build takes a few minutes. Once it passes checks, the updater backs up Prism and restarts it."
                 : "Rebuild is optional. It rebuilds this version from source, saves a backup and restarts Prism. Finish downloads first.")
            Label("macOS may ask for approval.", systemImage: "lock")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            note("This Mac has a newer version than the latest release. A matching release is needed to rebuild Prism.")
        }
    }

    @ViewBuilder private var details: some View {
        switch session.phase {
        case .checking:
            heading("Checking for updates…")
            ProgressView().progressViewStyle(.linear).accessibilityLabel("Checking Prism releases")
        case let .ready(plan):
            offer(plan)
        case let .installing(title, fraction, message):
            heading(title)
            ProgressView(value: fraction).progressViewStyle(.linear).accessibilityLabel("Update progress")
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                note(message)
            }
        case let .finished(version, receipt):
            heading("Prism \(version) is ready")
            Label("Safari extension and settings included", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
            if !receipt.reopened { Text("Open Prism from Applications to finish.") }
            note("If the toolbar button is missing, enable Prism for Safari in Safari → Settings → Extensions.")
        case let .failed(title, message):
            heading(title)
            ViewThatFits(in: .vertical) {
                Text(message).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(message).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 152)
            }
            .frame(maxHeight: 152, alignment: .topLeading)
            .textSelection(.enabled)
        }
    }

    private func close(_ title: String) -> some View {
        Button(title) { NSApp.terminate(nil) }
    }

    @ViewBuilder private var actions: some View {
        switch session.phase {
        case .checking:
            Spacer()
            close("Cancel").keyboardShortcut(.cancelAction)
        case let .ready(plan) where plan.needsUpdate || plan.needsRepair:
            Spacer()
            close("Cancel").keyboardShortcut(.cancelAction)
            Button(plan.needsUpdate ? "Update" : "Restore Safari") { session.install() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        case let .ready(plan) where plan.canRebuild:
            Spacer()
            Button("Rebuild") { session.install() }
            close("Done").buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        case .failed:
            if FileManager.default.fileExists(atPath: Updater.logURL.path) {
                Button("Show Log") { NSWorkspace.shared.activateFileViewerSelecting([Updater.logURL]) }
            }
            Spacer()
            close("Close").keyboardShortcut(.cancelAction)
            Button("Check Again") { session.check() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        case let .finished(_, receipt):
            Button("Show Backup") { NSWorkspace.shared.activateFileViewerSelecting([receipt.backup]) }
            Spacer()
            close("Done").buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        default:
            Spacer()
            close("Done").buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
    }
}
