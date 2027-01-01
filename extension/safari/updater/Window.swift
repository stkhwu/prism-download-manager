import AppKit
import SwiftUI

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
        guard case let .ready(plan) = phase, plan.needsUpdate || plan.needsRepair else { return }
        let title = plan.needsRepair ? "Restoring Safari support" : "Updating to Prism \(plan.latest)"
        phase = .installing(title, 0, "Preparing Prism…")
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
        .frame(width: 488)
        .tint(accent)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).lineSpacing(2)
    }

    @ViewBuilder private var details: some View {
        switch session.phase {
        case .checking:
            heading("Checking for updates…")
            ProgressView().progressViewStyle(.linear).accessibilityLabel("Checking Prism releases")
        case let .ready(plan):
            if plan.needsUpdate || plan.needsRepair {
                heading(plan.needsUpdate ? "Prism \(plan.latest) is available" : "Restore Safari downloads")
                Label(plan.needsRepair ? "Prism \(plan.current) is missing its extension"
                      : "Installed version \(plan.current)", systemImage: "safari")
                    .font(.subheadline.weight(.medium))
                Text("The updater will back up Prism, then install the official Prism \(plan.latest) app with the Safari extension bundled in this updater.")
                    .lineSpacing(2)
                Label("The stock app removes the Safari controls in Prism settings. To keep them, cancel and rebuild Prism from source.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                note("Wait for downloads to finish first. Prism will quit and reopen.")
            } else {
                heading("Prism is up to date")
                if plan.hasSafari {
                    Label("Prism \(plan.current) includes your Safari extension.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } else {
                    note("Prism \(plan.current) is newer than the available release. Safari support can be restored when a matching release is available.")
                }
            }
        case let .installing(title, fraction, message):
            heading(title)
            ProgressView(value: fraction).progressViewStyle(.linear).accessibilityLabel("Update progress")
            note(message)
        case let .finished(version, receipt):
            heading("Prism \(version) is ready")
            Label("Safari extension embedded", systemImage: "checkmark.circle.fill")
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
            Button(plan.needsRepair ? "Restore Safari" : "Update") { session.install() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        case .failed:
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
