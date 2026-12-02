import LocalCore
import SwiftUI

struct DiagramsView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PageHeading(title: "Diagrams", subtitle: "Open and export drawings saved by the editor and connected clients.")

            HStack {
                Button("Import…", systemImage: "square.and.arrow.down") { model.importDiagram() }
                Button("Refresh", systemImage: "arrow.clockwise") { model.refreshDiagrams() }
                Button("Show in Finder", systemImage: "folder") { model.revealLibrary() }
                Spacer()
                Button("New Diagram", systemImage: "plus") { model.openEditor() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.isRunning)
            }

            if model.diagrams.isEmpty {
                Panel {
                    ContentUnavailableView("No Saved Diagrams", systemImage: "square.on.square",
                                           description: Text("Import an .excalidraw file or save a diagram from the editor."))
                        .frame(maxWidth: .infinity)
                }
            } else {
                Panel {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        ForEach(model.diagrams) { diagram in
                            diagramRow(diagram)
                            if diagram.id != model.diagrams.last?.id { Divider() }
                        }
                    }
                }
                if model.nextDiagramOffset != nil {
                    Button("Load More") { model.refreshDiagrams(more: true) }
                }
            }
        }
        .task { model.refreshDiagrams() }
    }

    private func diagramRow(_ diagram: DiagramSummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "scribble")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.indigo)
                .frame(width: 37, height: 37)
                .background(Color.indigo.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(diagram.title).font(.headline).lineLimit(1)
                Text("\(diagram.elementCount) elements · \(diagram.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu("Export") {
                Button("Excalidraw File…") { model.exportDiagram(diagram) }
                Divider()
                Text("C4 model diagrams")
                Button("Architecture Document (Markdown)…") { model.exportC4(diagram, format: .document) }
                Button("Structurizr DSL…") { model.exportC4(diagram, format: .structurizr) }
                Button("C4-PlantUML…") { model.exportC4(diagram, format: .plantuml) }
                Button("Mermaid…") { model.exportC4(diagram, format: .mermaid) }
                Button("Model JSON…") { model.exportC4(diagram, format: .json) }
            }
            .fixedSize()
            Button("Open") { model.openEditor(diagram.id) }.disabled(!model.isRunning)
        }
    }
}
