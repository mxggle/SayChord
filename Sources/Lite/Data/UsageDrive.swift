import Foundation

/// Serial file coordination for the user-visible iCloud Drive folder. Never copy the history database.
actor UsageDrive {
    struct Result: Sendable {
        let snapshots: [UsageSnapshot]
        let pending: Bool
    }

    enum Issue: Error {
        case unavailable, changedAccount, unsafeItem, notDownloaded, conflict, invalidData
    }

    // Kept only in local preferences to avoid uploading to a different account after a sign-in change.
    static func account() -> Data? {
        guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    private func checkAccount(_ account: Data) throws {
        guard let current = FileManager.default.ubiquityIdentityToken as? NSObject else { throw Issue.unavailable }
        let stored = try NSKeyedUnarchiver.unarchivedObject(ofClasses: [type(of: current)], from: account)
        guard current.isEqual(stored) else { throw Issue.changedAccount }
    }

    func sync(database: URL, source: UUID, account: Data) throws -> Result {
        try checkAccount(account)
        let local = try History.exportUsage(from: database, source: source)
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return try exchange(local, root: root, account: account)
    }

    /// Tests use an isolated local folder. Production always supplies the pinned account.
    func exchange(_ local: UsageSnapshot, root: URL, account: Data? = nil) throws -> Result {
        let fm = FileManager.default
        let cloud = account != nil
        try Task.checkCancellation()
        guard fm.fileExists(atPath: root.path), fm.isWritableFile(atPath: root.path) else { throw Issue.unavailable }
        var folder = root
        try check(folder, directory: true, cloud: cloud)
        for component in ["SayChord", "RecordingStats"] {
            folder.appendPathComponent(component, isDirectory: true)
            if !fm.fileExists(atPath: folder.path) {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            try check(folder, directory: true, cloud: cloud)
        }
        let own = folder.appendingPathComponent(local.source.uuidString + ".json")
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var copies = [UsageSnapshot]()
        var pending = false
        // Do not create a second file while the real one is evicted on this Mac.
        for file in files where file.lastPathComponent.hasSuffix(".json.icloud") {
            let name = String(file.lastPathComponent.dropFirst().dropLast(7))
            guard UUID(uuidString: String(name.dropLast(5))) != nil else { continue }
            if cloud { try? fm.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(name)) }
            if name.caseInsensitiveCompare(own.lastPathComponent) == .orderedSame { throw Issue.notDownloaded }
            pending = true
        }
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), id != local.source else { continue }
            try Task.checkCancellation()
            do {
                let snapshot = try coordinate(file, writing: false) { url in
                    try self.read(url, source: id, cloud: cloud)
                }
                copies.append(snapshot)
            } catch Issue.notDownloaded { pending = true }
        }
        if !local.days.isEmpty || fm.fileExists(atPath: own.path) {
            let published = try coordinate(own, writing: true) { url in
                let existing = fm.fileExists(atPath: url.path) ? try self.read(url, source: local.source, cloud: cloud) : nil
                let merged = existing.map { local.combining($0) } ?? local
                if merged != existing {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    let data = try encoder.encode(merged)
                    _ = try UsageSnapshot.decode(data)
                    try Task.checkCancellation()
                    if let account { try self.checkAccount(account) }
                    try self.check(folder, directory: true, cloud: cloud)
                    try data.write(to: url, options: .atomic)
                }
                return merged
            }
            copies.append(published)
            if cloud {
                let status = try own.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
                if let error = status.ubiquitousItemUploadingError { throw error }
                if status.ubiquitousItemIsUploaded != true { pending = true }
            }
        }
        if let account { try checkAccount(account) }
        return Result(snapshots: copies, pending: pending)
    }

    private func check(_ url: URL, directory: Bool, cloud: Bool) throws {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey,
            .isUbiquitousItemKey, .ubiquitousItemIsSharedKey])
        guard info.isSymbolicLink == false, directory ? info.isDirectory == true : info.isRegularFile == true
        else { throw Issue.unsafeItem }
        if cloud {
            guard info.isUbiquitousItem == true else { throw Issue.unavailable }
            guard info.ubiquitousItemIsShared == false else { throw Issue.unsafeItem }
        }
    }

    private func read(_ url: URL, source: UUID, cloud: Bool) throws -> UsageSnapshot {
        try check(url, directory: false, cloud: cloud)
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey])
        if info.ubiquitousItemHasUnresolvedConflicts == true { throw Issue.conflict }
        if cloud, let state = info.ubiquitousItemDownloadingStatus, state != .current {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw Issue.notDownloaded
        }
        guard let size = info.fileSize, size <= 2 * 1024 * 1024 else { throw Issue.invalidData }
        let value = try UsageSnapshot.decode(Data(contentsOf: url))
        guard value.source == source else { throw Issue.invalidData }
        return value
    }

    private func coordinate<T>(_ url: URL, writing: Bool, body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Swift.Result<T, Error>?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &error) { file in
                result = Swift.Result { try body(file) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { file in
                result = Swift.Result { try body(file) }
            }
        }
        if let error { throw error }
        guard let result else { throw Issue.unavailable }
        return try result.get()
    }
}
