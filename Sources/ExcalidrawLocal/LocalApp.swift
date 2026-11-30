import AppKit
import LocalCore
import SwiftUI

@main
struct LocalApp: App {
    @State private var model = AppModel()
    #if APP_STORE
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some Scene {
        Window(AppModel.displayName, id: "main") {
            MainView(model: model)
                .frame(minWidth: 810, minHeight: 620)
                .task { await model.load() }
        }
        .defaultSize(width: 1010, height: 690)
        .commands {
            #if APP_STORE
            CommandGroup(after: .help) {
                Button("Privacy Policy") { openWindow(id: "privacy-policy") }
                Button("Contact Support") {
                    if let url = URL(string: "mailto:azargastudios@gmail.com?subject=Excali%20Sketch%20support") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            #endif
            CommandMenu("Editor") {
                Button("Open Editor") { model.openEditor() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(!model.isRunning)
                Button(model.isRunning ? "Stop Server" : "Start Server") { model.toggleServer() }
                    .disabled(model.serverActivity != nil)
                Divider()
                Button("Import Diagram…") { model.importDiagram() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
        #if APP_STORE
        Window("Privacy Policy", id: "privacy-policy") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Privacy Policy").font(.largeTitle).accessibilityAddTraits(.isHeader)
                    Text(privacyPolicy).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .frame(minWidth: 440, minHeight: 320)
        }
        .defaultSize(width: 650, height: 470)
        #endif
    }

    #if APP_STORE
    private var privacyPolicy: String {
        guard let url = Bundle.main.url(forResource: "Privacy", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "For privacy questions, email azargastudios@gmail.com."
        }
        return text.split(separator: "\n", maxSplits: 1).last?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? text
    }
    #endif
}

enum Section: String, CaseIterable, Identifiable {
    case server = "Server"
    case diagrams = "Diagrams"
    case integrations = "MCP Setup"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .server: "server.rack"
        case .diagrams: "square.on.square"
        case .integrations: "point.3.connected.trianglepath.dotted"
        }
    }
}

struct MainView: View {
    let model: AppModel
    @State private var selection: Section? = .server
    @State private var copyNotice = ""

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 39, height: 39)
                        .background(.indigo.gradient, in: RoundedRectangle(cornerRadius: 11))
                        .accessibilityHidden(true)
                    Text(AppModel.displayName)
                        .font(.system(size: 15, weight: .semibold))
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 18)
                List(Section.allCases, selection: $selection) { item in
                    Label(item.rawValue, systemImage: item.symbol)
                        .tag(item)
                }
                .listStyle(.sidebar)
                VStack(alignment: .leading, spacing: 5) {
                    StatusLabel(running: model.isRunning)
                    Text(model.settings.address)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(16)
            }
            .navigationSplitViewColumnWidth(min: 176, ideal: 196)
        } detail: {
            VStack(spacing: 0) {
                if let message = model.errorMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(message)
                            .textSelection(.enabled)
                        Spacer(minLength: 6)
                        Button { model.errorMessage = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss error")
                    }
                    .padding(12)
                    .background(.orange.opacity(0.09))
                }
                ScrollView {
                    Group {
                        switch selection ?? .server {
                        case .server: ServerView(model: model, copy: copy)
                        case .diagrams: DiagramsView(model: model)
                        case .integrations: IntegrationsView(model: model, copy: copy)
                        }
                    }
                    .frame(maxWidth: 800)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 30)
                    .frame(maxWidth: .infinity)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.openEditor() } label: { Label("Open Editor", systemImage: "arrow.up.right") }
                        .disabled(!model.isRunning)
                        .help("Open the editor in your browser")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(.indigo)
        .overlay(alignment: .bottomTrailing) {
            if !copyNotice.isEmpty {
                Label(copyNotice, systemImage: "checkmark.circle.fill")
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .shadow(radius: 5, y: 2)
                    .padding(20)
                    .transition(.opacity)
                    .task(id: copyNotice) {
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { withAnimation { copyNotice = "" } }
                    }
            }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        withAnimation { copyNotice = "Copied to Clipboard" }
    }
}

struct StatusLabel: View {
    let running: Bool

    var body: some View {
        Label(running ? "Server running" : "Server stopped", systemImage: running ? "circle.fill" : "circle")
            .font(.caption.weight(.semibold))
            .foregroundStyle(running ? Color(nsColor: .systemGreen) : .secondary)
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 32, weight: .semibold, design: .default)).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 15) { content }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.08))
                    .allowsHitTesting(false)
            }
    }
}

struct PanelHeading: View {
    let title: String
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }
}
