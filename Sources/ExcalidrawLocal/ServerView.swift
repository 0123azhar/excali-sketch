import LocalCore
import SwiftUI

struct ServerView: View {
    @Bindable var model: AppModel
    let copy: (String) -> Void
    @State private var confirmRollback = false
    @State private var confirmMajorUpdate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PageHeading(title: "Server", subtitle: "Manage the Excalidraw editor on this Mac.")

            Panel {
                HStack(alignment: .center, spacing: 15) {
                    Image(systemName: "network")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Color.indigo)
                        .frame(width: 54, height: 54)
                        .background(Color.indigo.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 7) {
                        StatusLabel(running: model.isRunning)
                        HStack(spacing: 9) {
                            Text(model.settings.address)
                                .font(.system(size: 17, weight: .medium, design: .monospaced))
                                .textSelection(.enabled)
                            Button { copy(model.settings.address) } label: { Image(systemName: "document.on.document") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Copy server address")
                        }
                    }
                    Spacer()
                    if let activity = model.serverActivity {
                        ProgressView().controlSize(.small).accessibilityLabel(activity)
                    }
                    Button(model.isRunning ? "Stop Server" : "Start Server") { model.toggleServer() }
                        .buttonStyle(.bordered)
                        .disabled(model.serverActivity != nil)
                    Button("Open Editor") { model.openEditor() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.isRunning)
                }
                Text("Available on this Mac while \(AppModel.displayName) is running.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Panel {
                PanelHeading(title: "Editor Updates", icon: "arrow.down.circle")
                LabeledContent("Installed version") {
                    Text("Excalidraw \(model.version)").monospacedDigit()
                }
                #if APP_STORE
                Text("Editor updates arrive through the Mac App Store.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                #else
                if let previous = model.previousVersion {
                    LabeledContent("Previous version") {
                        Text("Excalidraw \(previous)").monospacedDigit()
                    }
                }
                HStack(spacing: 10) {
                    Button("Check for Updates") { model.checkForUpdate() }
                    if model.updateAvailable, let next = model.upstream?.version {
                        Button("Install \(next)") {
                            if model.updateIsBreaking { confirmMajorUpdate = true } else { model.installUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if model.previousVersion != nil {
                        Button("Roll Back…") { confirmRollback = true }
                    }
                    Spacer()
                    Link("Official Source", destination: URL(string: "https://github.com/excalidraw/excalidraw/releases")!)
                        .font(.callout)
                }
                .disabled(model.updateActivity != nil)
                if let activity = model.updateActivity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(activity).font(.callout)
                    }
                } else if let message = model.updateMessage {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                #endif
            }

            Panel {
                PanelHeading(title: "Startup & Port", icon: "gearshape")
                Toggle("Start server when the app opens",
                       isOn: Binding(get: { model.settings.startOnLaunch }, set: model.setAutoStart))
                Divider()
                HStack(spacing: 10) {
                    Text("Local port")
                    Spacer()
                    TextField("Local port", text: $model.portText)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 86)
                        .onSubmit { model.applyPort() }
                    Button("Apply") { model.applyPort() }
                        .disabled(model.portText == String(model.settings.port))
                }
                .disabled(model.isRunning || model.serverActivity != nil)
                if model.isRunning {
                    Text("Stop the server to change its port.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        #if !APP_STORE
        .confirmationDialog("Switch to Excalidraw \(model.previousVersion ?? "the previous version")?",
                            isPresented: $confirmRollback, titleVisibility: .visible) {
            Button("Roll Back") { model.rollBack() }
        } message: {
            Text("New editor tabs will use the selected release. Saved diagrams stay in your local library.")
        }
        .confirmationDialog("Install Excalidraw \(model.upstream?.version ?? "update")?",
                            isPresented: $confirmMajorUpdate, titleVisibility: .visible) {
            Button("Install") { model.installUpdate() }
        } message: {
            Text("This is a major Excalidraw release and may change features this app relies on. "
                + "It is checked before it replaces your current editor. If the editor misbehaves "
                + "afterwards, choose Roll Back. Saved diagrams are not affected.")
        }
        #endif
    }
}
