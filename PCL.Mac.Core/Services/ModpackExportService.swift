//
//  ModpackExportService.swift
//  PCL.Mac XE
//

import Foundation
import ZIPFoundation

/// 整合包导出格式。
public enum ModpackExportFormat: String, CaseIterable {
    /// 包含完整实例文件的普通压缩包。
    case zip
    /// CurseForge 规范的整合包。
    case curseforge
    /// Modrinth 规范的整合包（`.mrpack`）。
    case modrinth
    
    public var localizedName: String {
        switch self {
        case .zip: "普通压缩包"
        case .curseforge: "CurseForge 整合包"
        case .modrinth: "Modrinth 整合包"
        }
    }
    
    public var formatDescription: String {
        switch self {
        case .zip: "完整实例压缩包，可直接导入 PCL.Mac XE 或手动解压使用"
        case .curseforge: "符合 CurseForge 规范，可在 CurseForge 启动器中使用"
        case .modrinth: "符合 Modrinth 规范（.mrpack），可在支持 Modrinth 的启动器中使用"
        }
    }
    
    public var fileExtension: String {
        switch self {
        case .zip, .curseforge: "zip"
        case .modrinth: "mrpack"
        }
    }
}

/// 整合包导出时的元数据。
public struct ModpackExportConfiguration {
    public let name: String
    public let version: String
    public let author: String?
    public let summary: String?
    
    public init(name: String, version: String = "1.0.0", author: String? = nil, summary: String? = nil) {
        self.name = name
        self.version = version
        self.author = author
        self.summary = summary
    }
}

/// 整合包导出结果。
public struct ModpackExportResult {
    /// 生成的整合包文件。
    public let url: URL
    /// 实例中的 Mod 总数。
    public let totalMods: Int
    /// 成功匹配到远端资源站的 Mod 数量。
    public let matchedMods: Int
}

/// 将实例导出为整合包。
public final class ModpackExportService {
    private struct ExportedFile {
        let url: URL
        let relativePath: String
    }
    
    private struct ModrinthFileEntry {
        let relativePath: String
        let sha1: String
        let sha512: String
        let size: Int
        let downloadURL: URL
    }
    
    private struct CurseForgeFileEntry {
        let projectId: Int
        let fileId: Int
    }
    
    private let instance: MinecraftInstance
    private let curseforgeClient: CurseForgeAPIClient?
    
    public init(instance: MinecraftInstance, curseforgeClient: CurseForgeAPIClient? = nil) {
        self.instance = instance
        self.curseforgeClient = curseforgeClient
    }
    
    /// 导出整合包。
    /// - Parameters:
    ///   - format: 导出格式。
    ///   - destination: 目标文件路径。
    ///   - configuration: 整合包元数据。
    ///   - progress: 进度回调，参数为进度（0~1）与当前状态描述。
    public func export(
        format: ModpackExportFormat,
        to destination: URL,
        configuration: ModpackExportConfiguration,
        progress: @escaping @MainActor (Double, String) -> Void
    ) async throws -> ModpackExportResult {
        let fileManager: FileManager = .default
        let stagingDirectory: URL = URLConstants.tempURL.appending(path: "modpack-export-\(UUID().uuidString)")
        do {
            try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        } catch {
            throw ExportError.failedToCreateDirectory(underlying: error)
        }
        defer { try? fileManager.removeItem(at: stagingDirectory) }
        
        await progress(0.01, "正在扫描实例文件")
        let files: [ExportedFile] = collectFiles(for: format)
        let modFiles: [ExportedFile] = files.filter { isModFile($0.relativePath) }
        
        let loaderVersion: String? = self.loaderVersion()
        if format != .zip, instance.modLoader != nil, loaderVersion == nil {
            throw ExportError.missingModLoaderVersion
        }
        
        var modrinthEntries: [ModrinthFileEntry] = []
        var curseforgeEntries: [CurseForgeFileEntry] = []
        var matchedPaths: Set<String> = []
        
        if format != .zip, !modFiles.isEmpty {
            await progress(0.05, "正在计算文件哈希")
            var hashedFiles: [(file: ExportedFile, sha1: String)] = []
            for (index, file) in modFiles.enumerated() {
                if let sha1 = try? FileUtils.sha1(of: file.url) {
                    hashedFiles.append((file, sha1))
                }
                await progress(0.05 + 0.25 * Double(index + 1) / Double(modFiles.count), "正在计算文件哈希")
            }
            
            switch format {
            case .modrinth:
                await progress(0.3, "正在匹配 Modrinth 资源")
                modrinthEntries = await matchModrinth(hashedFiles, matchedPaths: &matchedPaths)
            case .curseforge:
                await progress(0.3, "正在匹配 CurseForge 资源")
                curseforgeEntries = await matchCurseForge(hashedFiles, matchedPaths: &matchedPaths)
            case .zip:
                break
            }
        }
        
        await progress(0.62, "正在准备整合包文件")
        do {
            try prepareFiles(files, format: format, matchedPaths: matchedPaths, stagingDirectory: stagingDirectory)
        } catch let error as ExportError {
            throw error
        } catch {
            throw ExportError.failedToCopyFile(underlying: error)
        }
        
        switch format {
        case .zip:
            break
        case .curseforge:
            let manifest: [String: Any] = buildCurseForgeManifest(
                configuration: configuration,
                loaderVersion: loaderVersion,
                entries: curseforgeEntries
            )
            try writeJSON(manifest, to: stagingDirectory.appending(path: "manifest.json"))
        case .modrinth:
            let index: [String: Any] = buildModrinthIndex(
                configuration: configuration,
                loaderVersion: loaderVersion,
                entries: modrinthEntries
            )
            try writeJSON(index, to: stagingDirectory.appending(path: "modrinth.index.json"))
        }
        
        await progress(0.68, "正在写入压缩包")
        try await createArchive(from: stagingDirectory, to: destination) { value in
            progress(0.68 + value * 0.31, "正在写入压缩包")
        }
        await progress(1, "导出完成")
        
        return .init(url: destination, totalMods: modFiles.count, matchedMods: matchedPaths.count)
    }
    
    // MARK: - 文件收集
    
    private func collectFiles(for format: ModpackExportFormat) -> [ExportedFile] {
        let root: URL = instance.url.standardizedFileURL
        let rootPath: String = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ) else {
            return []
        }
        
        var files: [ExportedFile] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { continue }
            let path: String = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath) else { continue }
            let relativePath: String = String(path.dropFirst(rootPath.count))
            
            if values.isDirectory == true {
                if shouldExcludeDirectory(relativePath, format: format) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values.isSymbolicLink != true else { continue }
            if shouldExcludeFile(relativePath, format: format) { continue }
            files.append(.init(url: url, relativePath: relativePath))
        }
        return files.sorted { $0.relativePath < $1.relativePath }
    }
    
    private func shouldExcludeDirectory(_ relativePath: String, format: ModpackExportFormat) -> Bool {
        let top: String = relativePath.split(separator: "/").first.map(String.init) ?? relativePath
        var excluded: Set<String> = [".pcl", "logs", "crash-reports", "natives", ".git"]
        if format != .zip {
            excluded.formUnion(["saves", ".parent"])
        }
        return excluded.contains(top)
    }
    
    private func shouldExcludeFile(_ relativePath: String, format: ModpackExportFormat) -> Bool {
        let components: [String] = relativePath.split(separator: "/").map(String.init)
        guard let top: String = components.first else { return true }
        if components.contains(".DS_Store") { return true }
        if top.hasPrefix("hs_err_pid") { return true }
        
        var excluded: Set<String> = [".clconfig.json", ".clmetadata.json", ".incomplete", "PCL-icon.png"]
        if format != .zip {
            excluded.formUnion([".parent", "\(instance.name).json", "\(instance.name).jar"])
        }
        return excluded.contains(top) || excluded.contains(relativePath)
    }
    
    private func isModFile(_ relativePath: String) -> Bool {
        let lowered: String = relativePath.lowercased()
        return lowered.hasPrefix("mods/") && lowered.hasSuffix(".jar")
    }
    
    // MARK: - 远端匹配
    
    private func matchModrinth(
        _ files: [(file: ExportedFile, sha1: String)],
        matchedPaths: inout Set<String>
    ) async -> [ModrinthFileEntry] {
        let hashes: [String] = Array(Set(files.map(\.sha1)))
        var versions: [String: ModrinthVersion] = [:]
        for chunk in hashes.chunked(into: 100) {
            if let result = try? await ModrinthAPIClient.shared.versions(ofHashes: chunk) {
                versions.merge(result) { current, _ in current }
            }
        }
        
        var entries: [ModrinthFileEntry] = []
        for item in files {
            guard let version = versions[item.sha1] else { continue }
            guard let versionFile = version.files.first(where: { $0.sha1 == item.sha1 })
                    ?? version.files.first(where: { $0.primary })
                    ?? version.files.first else {
                continue
            }
            guard let sha512 = try? FileUtils.sha512(of: item.file.url) else { continue }
            let size: Int = (try? FileManager.default.attributesOfItem(atPath: item.file.url.path)[.size] as? NSNumber)?.intValue ?? 0
            entries.append(.init(
                relativePath: item.file.relativePath,
                sha1: item.sha1,
                sha512: sha512,
                size: size,
                downloadURL: versionFile.url
            ))
            matchedPaths.insert(item.file.relativePath)
        }
        return entries
    }
    
    private func matchCurseForge(
        _ files: [(file: ExportedFile, sha1: String)],
        matchedPaths: inout Set<String>
    ) async -> [CurseForgeFileEntry] {
        guard let curseforgeClient else { return [] }
        
        var fingerprintToPath: [UInt32: String] = [:]
        for item in files {
            if let fingerprint = try? FileUtils.curseForgeFingerprint(of: item.file.url) {
                fingerprintToPath[fingerprint] = item.file.relativePath
            }
        }
        guard !fingerprintToPath.isEmpty else { return [] }
        
        var matches: [CurseForgeFingerprintMatch] = []
        for chunk in Array(fingerprintToPath.keys).chunked(into: 500) {
            if let result = try? await curseforgeClient.matches(fingerprints: chunk) {
                matches.append(contentsOf: result)
            }
        }
        guard !matches.isEmpty else { return [] }
        
        var sha1ToPath: [String: String] = [:]
        for item in files {
            sha1ToPath[item.sha1] = item.file.relativePath
        }
        
        var seenFileIds: Set<Int> = []
        var entries: [CurseForgeFileEntry] = []
        for match in matches {
            guard let sha1 = match.file.checksums["sha1"],
                  let path = sha1ToPath[sha1],
                  !seenFileIds.contains(Int(match.file.id)) else {
                continue
            }
            seenFileIds.insert(Int(match.file.id))
            entries.append(.init(projectId: Int(match.file.modId), fileId: Int(match.file.id)))
            matchedPaths.insert(path)
        }
        return entries
    }
    
    // MARK: - 文件准备
    
    private func prepareFiles(
        _ files: [ExportedFile],
        format: ModpackExportFormat,
        matchedPaths: Set<String>,
        stagingDirectory: URL
    ) throws {
        let fileManager: FileManager = .default
        let root: URL = format == .zip
            ? stagingDirectory.appending(path: ".minecraft/versions/\(instance.name)")
            : stagingDirectory.appending(path: "overrides")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        
        let filesToCopy: [ExportedFile] = format == .zip
            ? files
            : files.filter { !matchedPaths.contains($0.relativePath) }
        
        for file in filesToCopy {
            let destination: URL = root.appending(path: file.relativePath)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: file.url, to: destination)
        }
    }
    
    // MARK: - 清单生成
    
    private func buildModrinthIndex(
        configuration: ModpackExportConfiguration,
        loaderVersion: String?,
        entries: [ModrinthFileEntry]
    ) -> [String: Any] {
        var dependencies: [String: String] = ["minecraft": instance.version.id]
        if let loader = instance.modLoader, let loaderVersion {
            switch loader {
            case .fabric: dependencies["fabric-loader"] = loaderVersion
            case .forge: dependencies["forge"] = loaderVersion
            case .neoforge: dependencies["neoforge"] = loaderVersion
            }
        }
        
        let files: [[String: Any]] = entries.map { entry in
            [
                "path": entry.relativePath,
                "hashes": ["sha1": entry.sha1, "sha512": entry.sha512],
                "env": ["client": "required", "server": "required"],
                "downloads": [entry.downloadURL.absoluteString],
                "fileSize": entry.size
            ]
        }
        
        return [
            "formatVersion": 1,
            "game": "minecraft",
            "versionId": configuration.version,
            "name": configuration.name,
            "summary": configuration.summary ?? "",
            "files": files,
            "dependencies": dependencies
        ]
    }
    
    private func buildCurseForgeManifest(
        configuration: ModpackExportConfiguration,
        loaderVersion: String?,
        entries: [CurseForgeFileEntry]
    ) -> [String: Any] {
        var minecraft: [String: Any] = ["version": instance.version.id]
        if let loader = instance.modLoader, let loaderVersion {
            minecraft["modLoaders"] = [["id": "\(loader.rawValue)-\(loaderVersion)", "primary": true]]
        } else {
            minecraft["modLoaders"] = []
        }
        
        let files: [[String: Any]] = entries.map { entry in
            ["projectID": entry.projectId, "fileID": entry.fileId, "required": true]
        }
        
        var manifest: [String: Any] = [
            "minecraft": minecraft,
            "manifestType": "minecraftModpack",
            "manifestVersion": 1,
            "name": configuration.name,
            "version": configuration.version,
            "files": files,
            "overrides": "overrides"
        ]
        if let author = configuration.author, !author.isEmpty {
            manifest["author"] = author
        }
        return manifest
    }
    
    private func writeJSON(_ object: [String: Any], to url: URL) throws {
        do {
            let data: Data = try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try data.write(to: url)
        } catch {
            throw ExportError.failedToWriteManifest(underlying: error)
        }
    }
    
    // MARK: - 压缩
    
    private func createArchive(
        from directory: URL,
        to destination: URL,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let fileManager: FileManager = .default
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw ExportError.failedToCreateDirectory(underlying: error)
        }
        
        let archive: Archive
        do {
            archive = try .init(url: destination, accessMode: .create)
        } catch {
            throw ExportError.failedToCreateArchive(underlying: error)
        }
        
        let rootPath: String = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        var items: [(url: URL, path: String, isDirectory: Bool)] = []
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ) else {
            throw ExportError.failedToEnumerateFiles
        }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { continue }
            guard values.isSymbolicLink != true else { continue }
            let path: String = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath) else { continue }
            items.append((url, String(path.dropFirst(rootPath.count)), values.isDirectory == true))
        }
        items.sort { $0.path < $1.path }
        
        let total: Double = Double(max(items.count, 1))
        for (index, item) in items.enumerated() {
            do {
                if item.isDirectory {
                    let provider: (Int64, Int) throws -> Data = { _, _ in Data() }
                    try archive.addEntry(
                        with: item.path + "/",
                        type: .directory,
                        uncompressedSize: Int64(0),
                        provider: provider
                    )
                } else {
                    try archive.addEntry(with: item.path, relativeTo: directory, compressionMethod: .deflate)
                }
            } catch {
                throw ExportError.failedToCreateArchive(underlying: error)
            }
            if index % 20 == 0 {
                await progress(Double(index) / total)
            }
        }
    }
    
    // MARK: - 加载器版本
    
    private func loaderVersion() -> String? {
        guard let modLoader = instance.modLoader else { return nil }
        let libraries: [ClientManifest.Library] = instance.manifest.libraries
        let minecraftVersion: String = instance.version.id
        
        func strip(_ version: String) -> String {
            let prefix: String = minecraftVersion + "-"
            return version.hasPrefix(prefix) ? String(version.dropFirst(prefix.count)) : version
        }
        
        switch modLoader {
        case .fabric:
            return libraries.first(where: { $0.groupId == "net.fabricmc" && $0.artifactId == "fabric-loader" })?.version
        case .forge:
            return libraries.first(where: { $0.artifactId == "forge" }).map { strip($0.version) }
        case .neoforge:
            if let version = libraries.first(where: { $0.artifactId == "neoforge" })?.version {
                return version
            }
            return libraries.first(where: { $0.artifactId == "forge" }).map { strip($0.version) }
        }
    }
    
    public enum ExportError: LocalizedError {
        case failedToCreateDirectory(underlying: Error)
        case failedToCopyFile(underlying: Error)
        case failedToCreateArchive(underlying: Error)
        case failedToWriteManifest(underlying: Error)
        case failedToEnumerateFiles
        case missingModLoaderVersion
        
        public var errorDescription: String? {
            switch self {
            case .failedToCreateDirectory(let underlying):
                "创建临时目录失败：\(underlying.localizedDescription)"
            case .failedToCopyFile(let underlying):
                "复制实例文件失败：\(underlying.localizedDescription)"
            case .failedToCreateArchive(let underlying):
                "写入整合包失败：\(underlying.localizedDescription)"
            case .failedToWriteManifest(let underlying):
                "写入整合包清单失败：\(underlying.localizedDescription)"
            case .failedToEnumerateFiles:
                "无法读取实例目录中的文件。"
            case .missingModLoaderVersion:
                "无法确定该实例的模组加载器版本，无法导出 CurseForge / Modrinth 整合包。请尝试先启动一次该实例。"
            }
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
