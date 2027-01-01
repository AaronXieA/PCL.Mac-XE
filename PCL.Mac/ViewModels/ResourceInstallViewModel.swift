//
//  ResourceInstallViewModel.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2026/3/19.
//

import Foundation
import Core
import ZIPFoundation

class ResourceInstallViewModel: ObservableObject {
    public typealias VersionGroup = (VersionMapKey, [ProjectVersionModel])
    public typealias VersionList = [VersionGroup]
    
    @Published public var versionList: VersionList?
    @Published public var selectedVersionGroup: VersionGroup?
    /// 版本 / 加载器筛选器命中的最佳版本（仅在筛选器开启时存在）
    @Published public var filteredVersionGroup: VersionGroup?
    /// 是否开启了版本 / 加载器筛选器
    @Published public var hasFilter: Bool = false
    @Published public var loaded: Bool = false
    
    public let project: ProjectListItemModel
    public let loadingVM: MyLoadingViewModel = .init(text: "加载中")
    
    public init(project: ProjectListItemModel) {
        self.project = project
    }
    
    public func load(
        selectedInstance: MinecraftInstance? = nil,
        filterVersion: String? = nil,
        filterLoader: ModLoader? = nil
    ) async throws {
        let selectedInstanceKey: VersionMapKey? = project.type == .modpack ? nil : selectedInstance.map { .init(loader: $0.modLoader, version: $0.version) }
        let selectedVersionType: MinecraftVersion.VersionType? = (selectedInstance?.version).flatMap { VersionManifest.shared?.version(for: $0.id) }?.type
        var selectedVersionGroup: VersionGroup? = selectedInstanceKey.map { ($0, []) }
        
        if let selected = selectedVersionGroup, project.type != .mod {
            selectedVersionGroup?.0 = .init(loader: nil, version: selected.0.version)
        }
        
        if case .curseforge(let modId, _) = project.source {
            try await loadCurseForgeVersions(
                modId: modId,
                selectedVersionGroup: selectedVersionGroup,
                filterVersion: filterVersion,
                filterLoader: filterLoader
            )
            return
        }
        
        let versions: [ModrinthVersion] = try await ModrinthAPIClient.shared.versions(ofProject: project.id, revalidate: true)
        
        // 先收集所有必装依赖的项目 id（去重），再一次性批量拉取，避免按版本逐条串行请求
        var requiredProjectIds: [String] = []
        var seenProjectIds: Set<String> = []
        for version in versions {
            for dependency in version.dependencies where dependency.isRequired {
                guard let projectId: String = dependency.projectId,
                      seenProjectIds.insert(projectId).inserted else {
                    continue
                }
                requiredProjectIds.append(projectId)
            }
        }

        var dependencyItems: [String: ProjectListItemModel] = [:]
        if !requiredProjectIds.isEmpty {
            do {
                var projects: [String: ModrinthProject] = [:]
                for project in try await ModrinthAPIClient.shared.projects(requiredProjectIds) {
                    projects[project.id] = project
                }
                for projectId in requiredProjectIds {
                    if let project = projects[projectId] {
                        dependencyItems[projectId] = .init(project)
                    } else {
                        warn("依赖 \(projectId) 在 Modrinth 上已不存在")
                    }
                }
            } catch {
                warn("批量获取依赖项目失败：\(error.localizedDescription)")
            }
        }

        var versionMap: [VersionMapKey: [ProjectVersionModel]] = [:]
        for version in versions {
            var dependencies: [ProjectVersionModel.Dependency] = []
            for dependency in version.dependencies {
                guard let projectId: String = dependency.projectId,
                      dependency.isRequired,
                      let project: ProjectListItemModel = dependencyItems[projectId] else {
                    continue
                }
                dependencies.append(.init(versionId: dependency.id, projectId: projectId, project: project))
            }
            
            var keys: [VersionMapKey] = []
            for gameVersion in version.gameVersions {
                if let type = VersionManifest.shared?.version(for: gameVersion)?.type,
                   !(type == .release || project.onlySupportsSnapshot || selectedVersionType.map { $0 != .release } ?? false) {
                    continue
                }
                if version.loaders.isEmpty && project.type != .mod {
                    keys.append(.init(loader: nil, version: .init(gameVersion)))
                    continue
                }
                for loader in version.loaders {
                    keys.append(.init(loader: loader, version: .init(gameVersion)))
                }
            }
            for key in keys {
                let value: ProjectVersionModel = .init(
                    id: version.id,
                    name: version.name,
                    version: version.versionNumber,
                    downloads: ProjectListItemModel.formatDownloads(version.downloads),
                    datePublished: ProjectListItemModel.formatLastUpdate(version.datePublished),
                    requiredDependencies: dependencies,
                    type: version.type,
                    primaryFile: (version.files.filter(\.primary).first ?? version.files.first).map {
                        .init(name: $0.name, url: $0.url, sha1: $0.sha1)
                    },
                    gameVersion: key.version.id,
                    loader: key.loader
                )
                
                if let selectedInstanceKey, selectedInstanceKey.compatible(with: key) {
                    selectedVersionGroup?.1.append(value)
                } else {
                    versionMap[key, default: []].append(value)
                }
            }
        }
        
        await finishLoad(
            versionMap: versionMap,
            selectedVersionGroup: selectedVersionGroup,
            filterVersion: filterVersion,
            filterLoader: filterLoader
        )
    }
    
    private func loadCurseForgeVersions(
        modId: Int32,
        selectedVersionGroup: VersionGroup?,
        filterVersion: String?,
        filterLoader: ModLoader?
    ) async throws {
        guard let apiKey = Secrets.shared.curseforgeApiKey, !apiKey.isEmpty else {
            throw SimpleError("缺少 CurseForge API Key，无法获取地图列表，请检查 Secrets.properties 配置。")
        }
        let client: CurseForgeAPIClient = .init(apiKey: apiKey)
        let files: [CurseForgeModFile] = try await client.files(ofMod: modId, pageSize: 50)
        let manifest: VersionManifest? = VersionManifest.shared
        var versionMap: [VersionMapKey: [ProjectVersionModel]] = [:]
        var selectedGroup: VersionGroup? = selectedVersionGroup
        
        for file in files where file.available {
            let gameVersions: [String] = (file.gameVersions ?? []).filter { version in
                if let manifest {
                    return manifest.version(for: version) != nil
                }
                return version.range(of: #"^\d+\.\d+(\.\d+)?$"#, options: .regularExpression) != nil
            }
            guard !gameVersions.isEmpty else { continue }
            
            let displayName: String = file.displayName.flatMap { $0.isEmpty ? nil : $0 }
                ?? (file.fileName as NSString).deletingPathExtension
            let versionType: ModrinthVersion.VersionType = {
                switch file.releaseType {
                case 2: .beta
                case 3: .alpha
                default: .release
                }
            }()
            let primaryFile: ProjectVersionModel.File = .init(
                name: file.fileName,
                url: file.downloadURL,
                sha1: file.checksums["sha1"]
            )
            let datePublished: String = file.fileDate.map(ProjectListItemModel.formatLastUpdate(_:)) ?? "未知"
            
            for gameVersion in gameVersions {
                let key: VersionMapKey = .init(loader: nil, version: .init(gameVersion))
                let item: ProjectVersionModel = .init(
                    id: "cf-\(file.id)",
                    name: displayName,
                    version: displayName,
                    downloads: "未知",
                    datePublished: datePublished,
                    requiredDependencies: [],
                    type: versionType,
                    primaryFile: primaryFile,
                    gameVersion: gameVersion,
                    loader: nil
                )
                if let selected = selectedGroup, selected.0.compatible(with: key) {
                    selectedGroup?.1.append(item)
                } else {
                    versionMap[key, default: []].append(item)
                }
            }
        }
        
        await finishLoad(
            versionMap: versionMap,
            selectedVersionGroup: selectedGroup,
            filterVersion: filterVersion,
            filterLoader: filterLoader
        )
    }
    
    private func finishLoad(
        versionMap: [VersionMapKey: [ProjectVersionModel]],
        selectedVersionGroup: VersionGroup?,
        filterVersion: String?,
        filterLoader: ModLoader?
    ) async {
        let versionList: VersionList = versionMap.map { ($0, $1) }.sorted(by: { $0.0 > $1.0 })
        let finalSelectedGroup: VersionGroup? = selectedVersionGroup?.1.isEmpty == true ? nil : selectedVersionGroup
        
        // 版本 / 加载器筛选：取所有分组中（含当前实例分组）按键排序最大的一个
        let hasFilter: Bool = filterVersion != nil || filterLoader != nil
        var filteredVersionGroup: VersionGroup? = nil
        if hasFilter {
            var candidates: VersionList = versionList
            if let finalSelectedGroup {
                candidates.append(finalSelectedGroup)
            }
            candidates.sort { $0.0 > $1.0 }
            for candidate in candidates {
                if let filterVersion, candidate.0.version.id != filterVersion { continue }
                if let filterLoader, candidate.0.loader != filterLoader { continue }
                filteredVersionGroup = candidate
                break
            }
        }
        
        await MainActor.run {
            self.versionList = versionList
            self.selectedVersionGroup = finalSelectedGroup
            self.filteredVersionGroup = filteredVersionGroup
            self.hasFilter = hasFilter
            self.loaded = true
        }
    }
    
    // MARK: - 地图安装
    
    private func createWorldInstallTask(
        forVersion version: ProjectVersionModel,
        file: ProjectVersionModel.File,
        to instance: MinecraftInstance
    ) -> MyTask<EmptyModel> {
        let title: String = project.title
        let versionName: String = version.version
        return .init(
            name: "资源下载 - \(title) \(versionName)",
            .init(0, "下载并解压地图") { task, _ in
                let fileManager: FileManager = .default
                let tempRoot: URL = URLConstants.tempURL.appending(path: "world-\(UUID().uuidString)")
                let tempZip: URL = tempRoot.appending(path: "world.zip")
                let extractDirectory: URL = tempRoot.appending(path: "extracted")
                let savesDirectory: URL = instance.url.appending(path: "saves")
                try fileManager.createDirectory(at: extractDirectory, withIntermediateDirectories: true)
                try fileManager.createDirectory(at: savesDirectory, withIntermediateDirectories: true)
                defer { try? fileManager.removeItem(at: tempRoot) }
                
                try await FileDownloader.shared.download(
                    url: file.url,
                    destination: tempZip,
                    sha1: file.sha1,
                    progressHandler: task.setProgress(_:)
                )
                try Task.checkCancellation()
                
                try fileManager.unzipItem(at: tempZip, to: extractDirectory)
                try Task.checkCancellation()
                
                let worldSource: URL = Self.findWorldDirectory(in: extractDirectory)
                let baseName: String = worldSource.standardizedFileURL.path == extractDirectory.standardizedFileURL.path
                    ? title
                    : worldSource.lastPathComponent
                let worldName: String = Self.uniqueWorldName(base: baseName, in: savesDirectory)
                let targetURL: URL = savesDirectory.appending(path: worldName)
                try fileManager.moveItem(at: worldSource, to: targetURL)
            }
        )
    }
    
    /// 在解压后的目录中定位地图文件夹。
    private static func findWorldDirectory(in root: URL) -> URL {
        let fileManager: FileManager = .default
        let contents: [URL] = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let directories: [URL] = contents.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        
        if contents.count == 1, let directory = directories.first {
            return directory
        }
        if fileManager.fileExists(atPath: root.appending(path: "level.dat").path) {
            return root
        }
        if let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator where url.lastPathComponent == "level.dat" {
                return url.deletingLastPathComponent()
            }
        }
        if directories.count == 1, let directory = directories.first {
            return directory
        }
        return root
    }
    
    /// 生成在 saves 目录中不重复的地图文件夹名。
    private static func uniqueWorldName(base: String, in savesDirectory: URL) -> String {
        let sanitized: String = base
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback: String = sanitized.isEmpty ? "新地图" : sanitized
        var candidate: String = fallback
        var index: Int = 2
        while FileManager.default.fileExists(atPath: savesDirectory.appending(path: candidate).path) {
            candidate = "\(fallback) (\(index))"
            index += 1
        }
        return candidate
    }
    
    /// 检查实例是否可以安装某个版本。
    /// - Parameters:
    ///   - instance: 当前实例。
    ///   - version: 选择的版本。
    /// - Throws: 如果不能安装，抛出 `InstanceCheckError`。
    public func checkInstance(_ instance: MinecraftInstance, withVersion version: ProjectVersionModel) throws {
        if project.type == .mod, let requiredLoader: ModLoader = version.loader {
            guard let loader: ModLoader = instance.modLoader else {
                throw InstanceCheckError.modLoaderMissing(name: requiredLoader)
            }
            if loader != requiredLoader {
                throw InstanceCheckError.modLoaderMismatch(required: requiredLoader, found: loader)
            }
        }
        if version.gameVersion != instance.version.id {
            throw InstanceCheckError.versionUnsupported(supported: version.gameVersion, found: instance.version.id)
        }
    }
    
    public func createInstallTask(forVersion version: ProjectVersionModel, to instance: MinecraftInstance) async throws -> MyTask<EmptyModel> {
        guard let primaryFile = version.primaryFile else {
            throw SimpleError("这个版本中没有主要文件！")
        }
        
        if project.type == .world {
            return createWorldInstallTask(forVersion: version, file: primaryFile, to: instance)
        }
        
        let saveDirectoryName = project.type.saveDirectory ?? ""
        let saveDirectoryURL = instance.url.appending(path: saveDirectoryName)
        
        return .init(
            name: "资源下载 - \(project.title) \(version.version)",
            .init(0, "下载文件") { task, model in
                try await FileDownloader.shared.download(
                    url: primaryFile.url,
                    destination: saveDirectoryURL.appending(path: primaryFile.name),
                    sha1: primaryFile.sha1,
                    progressHandler: task.setProgress(_:)
                )
            }
        )
    }
    
    public struct VersionMapKey: Hashable, Equatable, Comparable, Identifiable, CustomStringConvertible {
        public let id: UUID = .init()
        public let loader: ModLoader?
        public let version: MinecraftVersion
        
        public func compatible(with another: VersionMapKey) -> Bool {
            if another.loader != nil {
                return self.loader == another.loader && self.version == another.version
            }
            return self.version == another.version
        }
        
        public static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.version != rhs.version {
                return lhs.version < rhs.version
            } else {
                return (lhs.loader?.index ?? 0) < (rhs.loader?.index ?? 0)
            }
        }
        
        public func hash(into hasher: inout Hasher) {
            hasher.combine(loader)
            hasher.combine(version)
        }
        
        public static func == (lhs: Self, rhs: Self) -> Bool {
            return lhs.loader == rhs.loader && lhs.version == rhs.version
        }
        
        public var description: String {
            if let loader {
                return "\(loader) \(version)"
            }
            return version.description
        }
    }
    
    public enum InstanceCheckError: LocalizedError {
        case modLoaderMissing(name: ModLoader)
        case modLoaderMismatch(required: ModLoader, found: ModLoader)
        case versionUnsupported(supported: String, found: String)
        
        public var errorDescription: String? {
            switch self {
            case .modLoaderMissing(let needed):
                "这个版本需要 \(needed) 加载器，但当前选择的实例没有安装！"
            case .modLoaderMismatch(let needed, let found):
                "这个版本需要 \(needed) 加载器，但当前选择的实例安装的是 \(found)！"
            case .versionUnsupported(let supported, let found):
                "这个版本只支持 Minecraft \(supported)，但当前选择的实例版本是 \(found)！"
            }
        }
    }
}


// MARK: - 整合包相关
extension ResourceInstallViewModel {
    public func createModpackDownloadTask(_ version: ProjectVersionModel) throws -> (MyTask<EmptyModel>, URL) {
        guard let primaryFile = version.primaryFile else {
            throw SimpleError("这个版本中没有主要文件！")
        }
        
        let destination: URL = URLConstants.tempURL.appending(path: "modpack-download-\(version.id)")
        let task: MyTask<EmptyModel> = .init(
            name: "下载整合包 - \(project.title) \(version.version)",
            .init(0, "下载文件") { task, _ in
                try await FileDownloader.shared.download(
                    url: primaryFile.url,
                    destination: destination,
                    sha1: primaryFile.sha1,
                    progressHandler: task.setProgress(_:)
                )
            }
        )
        return (task, destination)
    }
    
    public func loadIndex(_ url: URL) throws -> ModrinthModpackIndex {
        do {
            let archive: Archive = try .init(url: url, accessMode: .read)
            guard let entry: Entry = archive["modrinth.index.json"] else {
                throw SimpleError("未找到整合包索引文件。")
            }
            var data: Data = .init()
            _ = try archive.extract(entry, consumer: { data += $0 })
            let index: ModrinthModpackIndex = try JSONDecoder.shared.decode(ModrinthModpackIndex.self, from: data)
            return index
        } catch let error as Archive.ArchiveError where error == .unreadableArchive {
            throw ModpackInstallError.invalidModpackFormat(underlying: SimpleError("压缩文件格式错误。"))
        } catch {
            throw ModpackInstallError.invalidModpackFormat(underlying: error)
        }
    }
    
    public enum ModpackInstallError: LocalizedError {
        case invalidModpackFormat(underlying: Error)
        
        public var errorDescription: String? {
            switch self {
            case .invalidModpackFormat(let underlying):
                "整合包格式错误：\(underlying.localizedDescription)"
            }
        }
    }
}
