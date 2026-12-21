import Combine
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseStorage
import GoogleSignIn
import SwiftUI
import UIKit

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var user: FirebaseAuth.User?
    @Published private(set) var isSyncing = false
    @Published private(set) var errorMessage: String?

    private let syncOwnerKey = "styleAnnotation.firebaseSyncOwner"
    private var authListener: AuthStateDidChangeListenerHandle?
    private var pendingSyncTask: Task<Void, Never>?
    private weak var queuedWorkspaceStore: WorkspaceStore?
    private var syncRequestedWhileRunning = false

    init() {
        guard FirebaseApp.app() != nil else { return }
        user = Auth.auth().currentUser
        authListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor in
                self?.user = user
            }
        }
    }

    var isConfigured: Bool {
        FirebaseApp.app() != nil
    }

    static func configureFirebaseIfAvailable() {
        guard FirebaseApp.app() == nil,
              let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path) else { return }
        FirebaseApp.configure(options: options)
    }

    func handleOpenURL(_ url: URL) {
        _ = GIDSignIn.sharedInstance.handle(url)
    }

    func signIn() async throws {
        guard let clientID = FirebaseApp.app()?.options.clientID else {
            throw AccountError.firebaseNotConfigured
        }
        guard let presenter = Self.presentingViewController() else {
            throw AccountError.noPresentationContext
        }

        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
        guard let idToken = result.user.idToken?.tokenString else {
            throw AccountError.missingGoogleToken
        }

        let credential = GoogleAuthProvider.credential(
            withIDToken: idToken,
            accessToken: result.user.accessToken.tokenString
        )
        let authResult = try await Auth.auth().signIn(with: credential)
        user = authResult.user
    }

    func signOut() throws {
        guard !isSyncing else { throw AccountError.syncInProgress }
        pendingSyncTask?.cancel()
        pendingSyncTask = nil
        queuedWorkspaceStore = nil
        syncRequestedWhileRunning = false
        try Auth.auth().signOut()
        GIDSignIn.sharedInstance.signOut()
        user = nil
    }

    func scheduleSync(workspaceStore: WorkspaceStore) {
        guard user != nil else { return }
        queuedWorkspaceStore = workspaceStore
        pendingSyncTask?.cancel()
        pendingSyncTask = Task { [weak self, weak workspaceStore] in
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return
            }
            guard let self, let workspaceStore, !Task.isCancelled else { return }
            self.pendingSyncTask = nil
            do {
                try await self.sync(workspaceStore: workspaceStore)
            } catch is CancellationError {
                // A newer sync request superseded this scheduled request.
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func reportError(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func dismissError() {
        errorMessage = nil
    }

    func sync(workspaceStore: WorkspaceStore) async throws {
        guard let uid = user?.uid else { throw AccountError.notSignedIn }

        if isSyncing {
            queuedWorkspaceStore = workspaceStore
            syncRequestedWhileRunning = true
            return
        }

        // Never merge one account's cloud data into another account's local workspace store.
        if let previousUID = UserDefaults.standard.string(forKey: syncOwnerKey), previousUID != uid {
            throw AccountError.accountMismatch
        }

        pendingSyncTask?.cancel()
        pendingSyncTask = nil
        isSyncing = true
        defer {
            isSyncing = false
            if syncRequestedWhileRunning, let queuedWorkspaceStore {
                syncRequestedWhileRunning = false
                scheduleSync(workspaceStore: queuedWorkspaceStore)
            }
        }

        let workspaceCollection = Firestore.firestore()
            .collection("users")
            .document(uid)
            .collection("workspaces")

        let snapshot = try await workspaceCollection.getDocuments()
        try Task.checkCancellation()

        var remoteWorkspaces: [UUID: CloudWorkspace] = [:]
        for document in snapshot.documents {
            guard let id = UUID(uuidString: document.documentID) else { continue }
            remoteWorkspaces[id] = CloudWorkspace(document: document)
        }

        let localWorkspaces = Dictionary(
            uniqueKeysWithValues: workspaceStore.workspaces.map { ($0.id, $0) }
        )
        let localDeletions = workspaceStore.deletionTimestamps
        let workspaceIDs = Set(remoteWorkspaces.keys)
            .union(localWorkspaces.keys)
            .union(localDeletions.keys)

        for id in workspaceIDs {
            try Task.checkCancellation()

            let local = localWorkspaces[id]
            let remote = remoteWorkspaces[id]
            let localDeletion = localDeletions[id]

            // A local deletion wins timestamp ties, preventing a deleted workspace from reappearing.
            if let localDeletion, remote.map({ localDeletion >= $0.updatedAt }) ?? true {
                try await writeTombstone(localDeletion, for: id, in: workspaceCollection)
                try await deleteRemoteFiles(uid: uid, workspaceID: id)
                continue
            }

            if let remote, remote.isDeleted {
                if let local, local.updatedAt > remote.updatedAt {
                    try await upload(local, uid: uid, to: workspaceCollection)
                } else {
                    try workspaceStore.applyRemoteDeletion(of: id, at: remote.updatedAt)
                    try await deleteRemoteFiles(uid: uid, workspaceID: id)
                }
                continue
            }

            if let local, let remote {
                if local.updatedAt > remote.updatedAt {
                    try await upload(local, uid: uid, remoteFileNames: Set(remote.fileNames), to: workspaceCollection)
                } else {
                    try await download(remote, workspaceID: id, uid: uid, into: workspaceStore)
                }
            } else if let local {
                try await upload(local, uid: uid, to: workspaceCollection)
            } else if let remote {
                try await download(remote, workspaceID: id, uid: uid, into: workspaceStore)
            }
        }

        // Record ownership only after a complete successful first sync.
        UserDefaults.standard.set(uid, forKey: syncOwnerKey)
        errorMessage = nil
    }

    private func upload(
        _ workspace: Workspace,
        uid: String,
        remoteFileNames: Set<String> = [],
        to collection: CollectionReference
    ) async throws {
        let storageRoot = Storage.storage().reference()
            .child("users/\(uid)/workspaces/\(workspace.id.uuidString)")
        let currentFileNames = Set(workspace.files.map(\.storedFileName))

        guard currentFileNames.count == workspace.files.count else {
            throw AccountError.invalidCloudData
        }

        // Upload every current file. Firebase Storage replaces an object at the same path,
        // so same-name files are refreshed instead of silently retaining old content.
        for file in workspace.files {
            try Task.checkCancellation()
            guard Self.isSafeFileName(file.storedFileName),
                  FileManager.default.fileExists(atPath: file.fileURL.path) else {
                throw AccountError.missingLocalFile(file.storedFileName)
            }
            try await storageRoot.child("files/\(file.storedFileName)")
                .putFileAsync(from: file.fileURL)
        }

        let manifestData = try JSONEncoder().encode(workspace)
        let manifestPath = "users/\(uid)/workspaces/\(workspace.id.uuidString)/manifest.json"
        try await Storage.storage().reference()
            .child(manifestPath)
            .putDataAsync(manifestData, metadata: nil)

        try await collection.document(workspace.id.uuidString).setData([
            "isDeleted": false,
            "updatedAt": Timestamp(date: workspace.updatedAt),
            "manifestPath": manifestPath,
            "fileNames": workspace.files.map(\.storedFileName),
        ])

        // Remove files no longer referenced by the new manifest only after the new manifest
        // and Firestore metadata have been written successfully.
        for obsoleteName in remoteFileNames.subtracting(currentFileNames) {
            guard Self.isSafeFileName(obsoleteName) else { throw AccountError.invalidCloudData }
            try await storageRoot.child("files/\(obsoleteName)").delete()
        }
    }

    private func download(
        _ cloudWorkspace: CloudWorkspace,
        workspaceID: UUID,
        uid: String,
        into workspaceStore: WorkspaceStore
    ) async throws {
        let expectedPath = "users/\(uid)/workspaces/\(workspaceID.uuidString)/manifest.json"
        guard cloudWorkspace.manifestPath == expectedPath,
              cloudWorkspace.fileNames.allSatisfy(Self.isSafeFileName) else {
            throw AccountError.invalidCloudData
        }

        let manifestData = try await Storage.storage().reference()
            .child(expectedPath)
            .data(maxSize: 100 * 1024 * 1024)
        let workspace = try JSONDecoder().decode(Workspace.self, from: manifestData)
        guard workspace.id == workspaceID else { throw AccountError.invalidCloudData }

        let manifestFileNames = workspace.files.map(\.storedFileName)
        guard Set(manifestFileNames).count == manifestFileNames.count,
              manifestFileNames.allSatisfy(Self.isSafeFileName),
              Set(manifestFileNames) == Set(cloudWorkspace.fileNames) else {
            throw AccountError.invalidCloudData
        }

        for file in workspace.files {
            try Task.checkCancellation()
            let path = "users/\(uid)/workspaces/\(workspaceID.uuidString)/files/\(file.storedFileName)"
            let destination = file.fileURL
            let parentDirectory = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: parentDirectory,
                withIntermediateDirectories: true
            )

            let temporaryURL = parentDirectory
                .appendingPathComponent("\(UUID().uuidString).download")
            defer { try? FileManager.default.removeItem(at: temporaryURL) }

            // Always download when the remote workspace is newer. File existence alone
            // does not prove that the local copy contains the latest bytes.
            try await Storage.storage().reference().child(path).writeAsync(toFile: temporaryURL)

            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporaryURL)
            } else {
                try FileManager.default.moveItem(at: temporaryURL, to: destination)
            }
        }

        try workspaceStore.applyRemoteWorkspace(workspace)
    }

    private func writeTombstone(
        _ date: Date,
        for id: UUID,
        in collection: CollectionReference
    ) async throws {
        try await collection.document(id.uuidString).setData([
            "isDeleted": true,
            "updatedAt": Timestamp(date: date),
            "manifestPath": FieldValue.delete(),
            "fileNames": [],
        ], merge: true)
    }

    private func deleteRemoteFiles(uid: String, workspaceID: UUID) async throws {
        let folder = Storage.storage().reference()
            .child("users/\(uid)/workspaces/\(workspaceID.uuidString)")
        try await deleteContents(of: folder)
    }

    private func deleteContents(of reference: StorageReference) async throws {
        let result = try await reference.listAll()
        for item in result.items {
            try Task.checkCancellation()
            try await item.delete()
        }
        for prefix in result.prefixes {
            try await deleteContents(of: prefix)
        }
    }

    private static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty &&
        URL(fileURLWithPath: name).lastPathComponent == name &&
        !name.contains("..") &&
        !name.contains("/") &&
        !name.contains("\\")
    }

    private static func presentingViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .rootViewController
    }
}

private struct CloudWorkspace {
    let updatedAt: Date
    let isDeleted: Bool
    let manifestPath: String?
    let fileNames: [String]

    init(document: QueryDocumentSnapshot) {
        let data = document.data()
        updatedAt = (data["updatedAt"] as? Timestamp)?.dateValue() ?? Date(timeIntervalSince1970: 0)
        isDeleted = data["isDeleted"] as? Bool ?? false
        manifestPath = data["manifestPath"] as? String
        fileNames = data["fileNames"] as? [String] ?? []
    }
}

private enum AccountError: LocalizedError {
    case firebaseNotConfigured
    case noPresentationContext
    case missingGoogleToken
    case notSignedIn
    case accountMismatch
    case invalidCloudData
    case missingLocalFile(String)
    case syncInProgress

    var errorDescription: String? {
        switch self {
        case .firebaseNotConfigured:
            return "Firebase is not configured. Add the Firebase iOS configuration file to the app target."
        case .noPresentationContext:
            return "Google sign-in could not find an active app window."
        case .missingGoogleToken:
            return "Google did not return an identity token."
        case .notSignedIn:
            return "Sign in with Google before syncing."
        case .accountMismatch:
            return "This device's local workspaces are linked to a different Google account. Sign in with the original account to avoid mixing data. Account switching requires a separate local workspace store."
        case .invalidCloudData:
            return "The cloud workspace data is invalid or does not belong to this account."
        case .missingLocalFile(let name):
            return "The local file '\(name)' is missing, so it cannot be uploaded."
        case .syncInProgress:
            return "Wait for the current sync to finish before signing out."
        }
    }
}

struct AccountMenu: View {
    @EnvironmentObject private var accountStore: AccountStore
    @EnvironmentObject private var workspaceStore: WorkspaceStore

    var body: some View {
        Menu {
            if let user = accountStore.user {
                Text(user.email ?? "Google account")
                Button("Sync now", systemImage: "arrow.triangle.2.circlepath", action: sync)
                    .disabled(accountStore.isSyncing)
                Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    do {
                        try accountStore.signOut()
                    } catch {
                        accountStore.reportError(error)
                    }
                }
                .disabled(accountStore.isSyncing)
            } else if accountStore.isConfigured {
                Button("Sign in with Google", systemImage: "person.crop.circle.badge.checkmark", action: signIn)
            } else {
                Text("Add GoogleService-Info.plist and enable Google sign-in in Firebase to connect an account.")
            }
        } label: {
            Label(
                accountStore.user == nil ? "Account" : "Google account",
                systemImage: accountStore.isSyncing
                    ? "arrow.triangle.2.circlepath"
                    : accountStore.errorMessage == nil ? "person.crop.circle" : "exclamationmark.triangle"
            )
            .labelStyle(.iconOnly)
        }
        .accessibilityLabel(accountStore.user == nil ? "Account" : "Google account")
        .alert("Account or sync error", isPresented: Binding(
            get: { accountStore.errorMessage != nil },
            set: { if !$0 { accountStore.dismissError() } }
        )) {
            Button("OK", role: .cancel) { accountStore.dismissError() }
        } message: {
            Text(accountStore.errorMessage ?? "")
        }
    }

    private func signIn() {
        Task {
            do {
                try await accountStore.signIn()
                try await accountStore.sync(workspaceStore: workspaceStore)
            } catch {
                accountStore.reportError(error)
            }
        }
    }

    private func sync() {
        Task {
            do {
                try await accountStore.sync(workspaceStore: workspaceStore)
            } catch {
                accountStore.reportError(error)
            }
        }
    }
}
