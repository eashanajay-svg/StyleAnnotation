import Combine
import SwiftUI
import PencilKit
import UniformTypeIdentifiers

struct WorkspaceFile: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var storedFileName: String
    var drawingData: Data = PKDrawing().dataRepresentation()
    var pageDrawings: [Int: Data] = [:]

    var fileURL: URL { WorkspaceStore.filesDirectory.appendingPathComponent(storedFileName) }
    var isPDF: Bool { fileURL.pathExtension.lowercased() == "pdf" }

    var resolvedPageDrawings: [Int: Data] {
        if !pageDrawings.isEmpty {
            return pageDrawings
        }
        if !drawingData.isEmpty {
            return [0: drawingData]
        }
        return [:]
    }

    enum CodingKeys: String, CodingKey {
        case id, name, storedFileName, drawingData, pageDrawings
    }

    init(
        id: UUID = UUID(),
        name: String,
        storedFileName: String,
        drawingData: Data = PKDrawing().dataRepresentation(),
        pageDrawings: [Int: Data] = [:]
    ) {
        self.id = id
        self.name = name
        self.storedFileName = storedFileName
        self.drawingData = drawingData
        self.pageDrawings = pageDrawings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        storedFileName = try container.decode(String.self, forKey: .storedFileName)
        drawingData = try container.decodeIfPresent(Data.self, forKey: .drawingData)
            ?? PKDrawing().dataRepresentation()
        pageDrawings = try container.decodeIfPresent([Int: Data].self, forKey: .pageDrawings) ?? [:]
    }
}

struct Workspace: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var files: [WorkspaceFile] = []
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var workspaces: [Workspace] = []

    private static let rootDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("StyleAnnotation", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    static let filesDirectory: URL = {
        let directory = rootDirectory.appendingPathComponent("WorkspaceFiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    private var storeURL: URL { Self.rootDirectory.appendingPathComponent("workspaces.json") }

    init() {
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([Workspace].self, from: data) {
            workspaces = saved
        }
    }

    func createWorkspace(named name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        workspaces.insert(Workspace(name: cleanName), at: 0)
        persist()
    }

    func renameWorkspace(_ id: UUID, to name: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        workspaces[index].name = cleanName
        persist()
    }

    func deleteWorkspace(_ id: UUID) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }

        let removedWorkspace = workspaces.remove(at: index)
        guard persist() else {
            workspaces.insert(removedWorkspace, at: index)
            return
        }

        let remainingFileNames = Set(workspaces.flatMap { $0.files.map(\.storedFileName) })
        for fileName in Set(removedWorkspace.files.map(\.storedFileName)) where !remainingFileNames.contains(fileName) {
            removeStoredFileIfSafe(named: fileName)
        }
    }

    func addFiles(_ urls: [URL], to workspaceID: UUID) throws {
        guard let workspaceIndex = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        for sourceURL in urls {
            let hasAccess = sourceURL.startAccessingSecurityScopedResource()
            defer { if hasAccess { sourceURL.stopAccessingSecurityScopedResource() } }
            let fileID = UUID()
            let ext = sourceURL.pathExtension.isEmpty ? "dat" : sourceURL.pathExtension
            let storedName = "\(fileID.uuidString).\(ext)"
            let destination = Self.filesDirectory.appendingPathComponent(storedName)
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            let displayName = sourceURL.deletingPathExtension().lastPathComponent
            workspaces[workspaceIndex].files.append(WorkspaceFile(name: displayName, storedFileName: storedName))
        }
        persist()
    }

    func saveAnnotations(pageDrawings: [Int: Data], workspaceID: UUID, fileID: UUID) {
            guard let workspaceIndex = workspaces.firstIndex(where: { $0.id == workspaceID }),
                  let fileIndex = workspaces[workspaceIndex].files.firstIndex(where: { $0.id == fileID }) else { return }
            workspaces[workspaceIndex].files[fileIndex].pageDrawings = pageDrawings
            workspaces[workspaceIndex].files[fileIndex].drawingData = pageDrawings[0] ?? PKDrawing().dataRepresentation()
            persist()
        }

    private func persist() -> Bool {
        guard let data = try? JSONEncoder().encode(workspaces) else { return false }
        do {
            try data.write(to: storeURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func removeStoredFileIfSafe(named fileName: String) {
        let directory = Self.filesDirectory.standardizedFileURL
        let fileURL = directory.appendingPathComponent(fileName).standardizedFileURL
        guard fileURL.deletingLastPathComponent() == directory,
              let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// A persistent appearance selector shared by the workspace and annotation screens.
struct AppearanceMenu: View {
    @AppStorage("styleAnnotation.appearance") private var appearance = "light"

    var body: some View {
        Menu {
            Button {
                appearance = "light"
            } label: {
                Label("Light mode", systemImage: appearance == "light" ? "checkmark.circle.fill" : "sun.max")
            }
            Button {
                appearance = "dark"
            } label: {
                Label("Dark mode", systemImage: appearance == "dark" ? "checkmark.circle.fill" : "moon")
            }
        } label: {
            Label("Appearance", systemImage: appearance == "dark" ? "moon.fill" : "sun.max.fill")
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel("Choose light or dark appearance")
        .accessibilityHint("Changes the app appearance and saves your choice")
    }
}

@main
struct StyleAnnotationApp: App {
    @StateObject private var store = WorkspaceStore()
    @AppStorage("styleAnnotation.appearance") private var appearance = "light"

    var body: some Scene {
        WindowGroup {
            SplashHostView {
                WorkspaceHomeView()
            }
            .environmentObject(store)
            .preferredColorScheme(appearance == "dark" ? .dark : .light)
        }
    }
}

private struct WorkspaceHomeView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var isCreatingWorkspace = false
    @State private var newWorkspaceName = ""
    @State private var workspacePendingDeletion: Workspace?

    private var isDeleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { workspacePendingDeletion != nil },
            set: { if !$0 { workspacePendingDeletion = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.workspaces.isEmpty {
                    ContentUnavailableView {
                        Label("Your workspaces", systemImage: "folder")
                    } description: {
                        Text("Create a workspace for each class, project, or set of reading materials.")
                    } actions: {
                        Button("Create workspace") { isCreatingWorkspace = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(store.workspaces) { workspace in
                            NavigationLink(value: workspace.id) {
                                HStack(spacing: 14) {
                                    Image(systemName: "folder.fill")
                                        .font(.title2)
                                        .foregroundStyle(.tint)
                                        .frame(width: 34)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(workspace.name).font(.headline)
                                        Text("\(workspace.files.count) \(workspace.files.count == 1 ? "file" : "files")")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 6)
                            }
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") {
                                    newWorkspaceName = workspace.name
                                    isCreatingWorkspace = true
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    workspacePendingDeletion = workspace
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    workspacePendingDeletion = workspace
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("StyleAnnotation")
            .navigationDestination(for: UUID.self) { workspaceID in
                WorkspaceDetailView(workspaceID: workspaceID)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    AppearanceMenu()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { newWorkspaceName = ""; isCreatingWorkspace = true } label: {
                        Label("New workspace", systemImage: "plus")
                    }
                    .accessibilityHint("Create a named workspace for your documents")
                }
            }
            .alert("New workspace", isPresented: $isCreatingWorkspace) {
                TextField("Workspace name", text: $newWorkspaceName)
                Button("Cancel", role: .cancel) { }
                Button("Save") { store.createWorkspace(named: newWorkspaceName) }
            } message: {
                Text("Give this workspace a name you can recognize later.")
            }
            .confirmationDialog(
                "Delete workspace?",
                isPresented: isDeleteConfirmationPresented,
                titleVisibility: .visible,
                presenting: workspacePendingDeletion
            ) { workspace in
                Button("Delete \"\(workspace.name)\"", role: .destructive) {
                    store.deleteWorkspace(workspace.id)
                    workspacePendingDeletion = nil
                }
                Button("Cancel", role: .cancel) {
                    workspacePendingDeletion = nil
                }
            } message: { workspace in
                Text("This permanently deletes the workspace and its stored files. This action cannot be undone.")
            }
        }
    }
}

private struct WorkspaceDetailView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let workspaceID: UUID
    @State private var isImporterPresented = false
    @State private var importError: String?

    private var workspace: Workspace? { store.workspaces.first { $0.id == workspaceID } }

    var body: some View {
        Group {
            if let workspace {
                if workspace.files.isEmpty {
                    ContentUnavailableView {
                        Label("No files yet", systemImage: "doc.badge.plus")
                    } description: {
                        Text("Add PDFs or text files to this workspace. Your annotations are saved separately for each file.")
                    } actions: {
                        Button("Add files") { isImporterPresented = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(workspace.files) { file in
                            NavigationLink {
                                                            PencilAnnotationView(file: file) { pageDrawings in
                                                                store.saveAnnotations(pageDrawings: pageDrawings, workspaceID: workspaceID, fileID: file.id)
                                                            }
                                                        } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(file.name).font(.headline)
                                        Text(file.isPDF ? "PDF · annotations autosave" : "Text · annotations autosave")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: file.isPDF ? "doc.richtext" : "doc.text")
                                        .foregroundStyle(.tint)
                                }
                                .padding(.vertical, 5)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            } else {
                ContentUnavailableView("Workspace not found", systemImage: "folder.badge.questionmark")
            }
        }
        .navigationTitle(workspace?.name ?? "Workspace")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                AppearanceMenu()
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { isImporterPresented = true } label: { Label("Add files", systemImage: "plus") }
            }
        }
        .fileImporter(isPresented: $isImporterPresented,
                      allowedContentTypes: [.pdf, .plainText],
                      allowsMultipleSelection: true) { result in
            do {
                try store.addFiles(result.get(), to: workspaceID)
            } catch {
                importError = error.localizedDescription
            }
        }
        .alert("Unable to add files", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "Please choose a readable PDF or text file.")
        }
    }
}
