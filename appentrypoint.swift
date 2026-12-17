// xcode: set sdk=iOS

import Combine
import SwiftUI
import PencilKit
import UniformTypeIdentifiers

struct WorkspaceFile: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var storedFileName: String
    var drawingData: Data = PKDrawing().dataRepresentation()
    var notes: [SavedStickyNote] = []

    var fileURL: URL { WorkspaceStore.filesDirectory.appendingPathComponent(storedFileName) }
    var isPDF: Bool { fileURL.pathExtension.lowercased() == "pdf" }
}

struct SavedStickyNote: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var text = ""
    var drawingData = PKDrawing().dataRepresentation()
    var handwritingEnabled = true
    var offsetX = 0.0
    var offsetY = 0.0
    var width = 210.0
    var height = 190.0
}

struct Workspace: Codable, Identifiable, Equatable {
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

    func saveAnnotations(drawingData: Data, notes: [SavedStickyNote], workspaceID: UUID, fileID: UUID) {
        guard let workspaceIndex = workspaces.firstIndex(where: { $0.id == workspaceID }),
              let fileIndex = workspaces[workspaceIndex].files.firstIndex(where: { $0.id == fileID }) else { return }
        workspaces[workspaceIndex].files[fileIndex].drawingData = drawingData
        workspaces[workspaceIndex].files[fileIndex].notes = notes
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
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { appearance = "light" }
            } label: {
                Label("Light mode", systemImage: appearance == "light" ? "checkmark.circle.fill" : "sun.max")
            }
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { appearance = "dark" }
            } label: {
                Label("Dark mode", systemImage: appearance == "dark" ? "checkmark.circle.fill" : "moon")
            }
        } label: {
            ZStack {
                Circle()
                    .fill(.regularMaterial)
                    .frame(width: 34, height: 34)
                Image(systemName: appearance == "dark" ? "moon.fill" : "sun.max.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce, value: appearance)
            }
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
            WorkspaceHomeView()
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
    @State private var workspacePendingRename: Workspace?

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
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(.tint.opacity(0.12))
                                            .frame(width: 46, height: 46)
                                        Image(systemName: "folder.fill")
                                            .font(.title3)
                                            .foregroundStyle(.tint)
                                            .symbolRenderingMode(.hierarchical)
                                    }
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(workspace.name).font(.headline)
                                        let fileCount = workspace.files.count
                                        let fileLabel = fileCount == 1 ? "file" : "files"
                                        Text("\(fileCount) \(fileLabel)")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 8)
                            }
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(.regularMaterial)
                                    .padding(.vertical, 3)
                            )
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") {
                                    newWorkspaceName = workspace.name
                                    workspacePendingRename = workspace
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
                        .onDelete { offsets in
                            if let index = offsets.first {
                                workspacePendingDeletion = store.workspaces[index]
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .animation(.spring(response: 0.38, dampingFraction: 0.78), value: store.workspaces)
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
            .alert(workspacePendingRename == nil ? "New workspace" : "Rename workspace", isPresented: Binding(
                get: { isCreatingWorkspace || workspacePendingRename != nil },
                set: { if !$0 { isCreatingWorkspace = false; workspacePendingRename = nil } }
            )) {
                TextField("Workspace name", text: $newWorkspaceName)
                Button("Cancel", role: .cancel) { }
                Button(workspacePendingRename == nil ? "Create" : "Rename") {
                    if let workspacePendingRename {
                        store.renameWorkspace(workspacePendingRename.id, to: newWorkspaceName)
                        self.workspacePendingRename = nil
                    } else {
                        store.createWorkspace(named: newWorkspaceName)
                        isCreatingWorkspace = false
                    }
                }
            } message: {
                Text(workspacePendingRename == nil ? "Give this workspace a name you can recognize later." : "Enter a new name for this workspace.")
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
        .background(AppCanvasBackground())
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
                                PencilAnnotationView(file: file) { drawing, notes in
                                    store.saveAnnotations(drawingData: drawing, notes: notes, workspaceID: workspaceID, fileID: file.id)
                                }
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(file.name).font(.headline)
                                        Text(file.isPDF ? "PDF  ·  Annotations autosave" : "Text  ·  Annotations autosave")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(file.isPDF ? Color.red.opacity(0.10) : Color.indigo.opacity(0.10))
                                            .frame(width: 44, height: 44)
                                        Image(systemName: file.isPDF ? "doc.richtext" : "doc.text")
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(file.isPDF ? .red : .indigo)
                                    }
                                }
                                .padding(.vertical, 7)
                            }
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(.regularMaterial)
                                    .padding(.vertical, 3)
                            )
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .animation(.spring(response: 0.38, dampingFraction: 0.78), value: workspace.files)
                }
            } else {
                ContentUnavailableView("Workspace not found", systemImage: "folder.badge.questionmark")
            }
        }
        .background(AppCanvasBackground())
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

/// Soft background used throughout the app.
struct AppCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.07, green: 0.08, blue: 0.16), Color(red: 0.12, green: 0.10, blue: 0.20)]
                    : [Color(red: 0.94, green: 0.96, blue: 1.0), Color(red: 0.91, green: 0.88, blue: 0.98)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(Color.indigo.opacity(0.12))
                .frame(width: 260, height: 260)
                .offset(x: 170, y: -360)
                .blur(radius: 18)

            Circle()
                .fill(Color.cyan.opacity(0.10))
                .frame(width: 220, height: 220)
                .offset(x: -190, y: 380)
                .blur(radius: 16)
        }
        .ignoresSafeArea()
    }
}

struct AppCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.08), radius: 16, x: 0, y: 8)
    }
}

extension View {
    func appCard() -> some View {
        modifier(AppCardModifier())
    }
}
