//
//  ModpackImportService.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2026/5/2.
//

import Foundation
import ZIPFoundation

public class ModpackImportService {
    private let curseforgeClient: CurseForgeAPIClient?
    private var modpackURL: URL
    private var index: ModpackIndex?
    private var tempDirectory: URL
    
    public init(curseforgeClient: CurseForgeAPIClient? = nil, modpackURL: URL, index: ModpackIndex? = nil) {
        self.curseforgeClient = curseforgeClient
        self.modpackURL = modpackURL
        self.index = index
        self.tempDirectory = URLConstants.tempURL.appending(path: "modpack-import-\(modpackURL.lastPathComponent.sha1)")
    }
    
    @discardableResult
    public func load() throws(LoadError) -> ModpackIndex {
        log("正在尝试加载整合包 \(modpackURL.lastPathComponent)")
        
        do {
            try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        } catch {
            throw .failedToCreateDirectory(underlying: error)
        }
        
        let archive: Archive
        do {
            archive = try .init(url: modpackURL, accessMode: .read)
        } catch {
            throw .extractFailed(underlying: error)
        }
        
        if let modpackEntry = archive["modpack.mrpack"] ?? archive["modpack.zip"] { // 包含启动器的整合包
            let nestedModpackURL = tempDirectory.appending(path: modpackEntry.path)
            let nestedArchive: Archive
            do {
                if !FileManager.default.fileExists(atPath: nestedModpackURL.path) {
                    _ = try archive.extract(modpackEntry, to: nestedModpackURL, allowUncontainedSymlinks: false)
                }
                nestedArchive = try .init(url: nestedModpackURL, accessMode: .read)
                self.modpackURL = nestedModpackURL
            } catch {
                throw .extractFailed(underlying: error)
            }
            let index = try loadIndex(from: nestedArchive)
            self.index = index
            return index
        }
        let index = try loadIndex(from: archive)
        self.index = index
        return index
    }
    
    public func createImportTask(
        name: String,
        repository: MinecraftRepository,
        completion: (@MainActor (MinecraftInstance) -> Void)? = nil
    ) throws(ImportError) -> MyTask<ModpackImportTask.Model> {
        guard let index else { throw .notLoaded }
        guard index.format != .simple && index.minecraftVersion != nil else { throw .incorrectTaskType }
        
        let (instanceName, modpackDirectory) = try prepareTask(name: name, repository: repository)
        
        return ModpackImportTask.create(
            modpackDirectory: modpackDirectory,
            index: index,
            repository: repository,
            name: instanceName,
            completion: completion
        )
    }
    
    public func createSimpleImportTask(
        name: String,
        repository: MinecraftRepository,
        completion: (@MainActor (MinecraftInstance) -> Void)? = nil
    ) throws(ImportError) -> MyTask<SimpleModpackImportTask.Model> {
        guard let index else { throw .notLoaded }
        guard index.format == .simple else { throw .incorrectTaskType }
        
        let (instanceName, modpackDirectory) = try prepareTask(name: name, repository: repository)
        
        return SimpleModpackImportTask.create(
            modpackDirectory: modpackDirectory,
            index: index,
            repository: repository,
            name: instanceName,
            completion: completion
        )
    }
    
    
    private func loadIndex(from archive: Archive) throws(LoadError) -> ModpackIndex {
        if let modrinthIndexEntry = archive["modrinth.index.json"] {
            let index: ModrinthModpackIndex = try decodeIndex(from: modrinthIndexEntry, in: archive)
            let modLoader: (ModLoader, String)? = try index.dependencies.modLoader().map(parseModLoader(_:))
            
            return .init(
                format: .modrinth,
                name: index.name,
                version: index.versionId,
                author: nil,
                description: index.summary,
                minecraftVersion: .init(index.dependencies.minecraft),
                modLoader: modLoader,
                files: index.files.compactMap { file in
                    guard file.env?[.client] != .unsupported, let url = file.downloads.first else { return nil }
                    return ModpackIndex.RegularFile(url: url, path: file.path, checksums: file.hashes)
                },
                overridesDirectories: ["overrides", "client-overrides"]
            )
        } else if let curseforgeIndexEntry = archive["manifest.json"] {
            guard let curseforgeClient else { throw .missingCurseforgeClient }
            
            let index: CurseForgeModpackIndex = try decodeIndex(from: curseforgeIndexEntry, in: archive)
            let modLoader: (ModLoader, String)? = try index.modLoader.map(parseModLoader(_:))
            
            return .init(
                format: archive["mcbbs.metadata"] != nil ? .mcbbs : .curseforge,
                name: index.name,
                version: index.version,
                author: index.author,
                description: nil,
                minecraftVersion: .init(index.minecraftVersion),
                modLoader: modLoader,
                files: index.files.map { ModpackIndex.CurseForgeFile(client: curseforgeClient, file: $0) },
                overridesDirectories: index.overridesDirectory.map { [$0] } ?? []
            )
        } else if let mmcPackEntry = archive.first(where: { $0.path == "mmc-pack.json" || $0.path.hasSuffix("/mmc-pack.json") }) {
            return try loadMultiMCIndex(from: mmcPackEntry, in: archive)
        }
        
        for entry in archive where entry.path.hasSuffix("/") {
            guard let range = entry.path.range(of: ".minecraft/versions/") else { continue }
            let remaining = entry.path[range.upperBound...]
            let parts = remaining.split(separator: "/")
            guard !parts.isEmpty else { continue }
            
            let instanceName = String(parts[0])
            let instancePath = String(entry.path[..<range.upperBound]) + instanceName
            return .init(
                format: .simple,
                name: instanceName,
                version: "未知",
                author: nil,
                description: "这只是一个包含 .minecraft 的压缩包，所以 PCL.Mac XE 无法获取它的信息，但依然可以导入它。",
                minecraftVersion: nil,
                modLoader: nil,
                files: [],
                overridesDirectories: [instancePath]
            )
        }
        
        throw .unknownFormat
    }
    
    private func parseModLoader(_ loader: (String, String)) throws(LoadError) -> (ModLoader, String) {
        guard let modLoader = ModLoader(rawValue: loader.0) else {
            throw .unsupportedModLoader(name: loader.0.capitalized)
        }
        return (modLoader, loader.1)
    }
    
    /// 解析 MultiMC / Prism Launcher 格式的整合包。
    private func loadMultiMCIndex(from entry: Entry, in archive: Archive) throws(LoadError) -> ModpackIndex {
        let index: MultiMCModpackIndex = try decodeIndex(from: entry, in: archive)
        guard let minecraftVersion = index.components.first(where: { $0.uid == "net.minecraft" })?.version else {
            throw .unknownFormat
        }
        
        let modLoader: (ModLoader, String)?
        if let component = index.components.first(where: { $0.uid == "net.fabricmc.fabric-loader" }), let version = component.version {
            modLoader = (.fabric, version)
        } else if let component = index.components.first(where: { $0.uid == "net.neoforged" || $0.uid == "net.neoforged.neoforge" }), let version = component.version {
            modLoader = (.neoforge, stripMinecraftVersionPrefix(version, minecraftVersion: minecraftVersion))
        } else if let component = index.components.first(where: { $0.uid == "net.minecraftforge" }), let version = component.version {
            modLoader = (.forge, stripMinecraftVersionPrefix(version, minecraftVersion: minecraftVersion))
        } else if index.components.contains(where: { $0.uid == "org.quiltmc.quilt-loader" }) {
            throw .unsupportedModLoader(name: "Quilt")
        } else if index.components.contains(where: { $0.uid == "com.mumfrey.liteloader" || $0.uid == "org.multimc.liteloader" }) {
            throw .unsupportedModLoader(name: "LiteLoader")
        } else {
            modLoader = nil
        }
        
        let parentPath: String = String(entry.path.dropLast("mmc-pack.json".count))
        var overridesDirectories: [String] = []
        for candidate in ["minecraft", ".minecraft"] {
            if archive.contains(where: { $0.path == parentPath + candidate || $0.path.hasPrefix(parentPath + candidate + "/") }) {
                overridesDirectories.append(parentPath + candidate)
            }
        }
        guard !overridesDirectories.isEmpty else { throw .unknownFormat }
        
        var name: String = parentPath.isEmpty ? "" : URL(fileURLWithPath: String(parentPath.dropLast())).lastPathComponent
        if let instanceConfigEntry = archive.first(where: { $0.path == parentPath + "instance.cfg" }),
           let data = try? archive.extract(instanceConfigEntry),
           let text = String(data: data, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let trimmed: String = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("name=") else { continue }
                let value: String = String(trimmed.dropFirst("name=".count))
                if !value.isEmpty {
                    name = value.replacingOccurrences(of: "\\", with: "")
                }
                break
            }
        }
        if name.isEmpty {
            name = "MultiMC 整合包"
        }
        
        return .init(
            format: .multimc,
            name: name,
            version: "未知",
            author: nil,
            description: "MultiMC / Prism Launcher 整合包。",
            minecraftVersion: .init(minecraftVersion),
            modLoader: modLoader,
            files: [],
            overridesDirectories: overridesDirectories
        )
    }
    
    /// 去掉 MultiMC 组件版本中可能存在的 Minecraft 版本前缀（如 `1.20.1-47.2.0`）。
    private func stripMinecraftVersionPrefix(_ version: String, minecraftVersion: String) -> String {
        let prefix: String = minecraftVersion + "-"
        return version.hasPrefix(prefix) ? String(version.dropFirst(prefix.count)) : version
    }
    
    private func decodeIndex<T: Decodable>(from entry: Entry, in archive: Archive) throws(LoadError) -> T {
        var data: Data
        do {
            data = try archive.extract(entry)
        } catch {
            throw .extractFailed(underlying: error)
        }
        do {
            let index: T = try JSONDecoder.shared.decode(T.self, from: data)
            log("成功解析 \(entry.path)")
            return index
        } catch {
            throw .failedToDecodeIndex(underlying: error)
        }
    }
    
    private func prepareTask(name: String, repository: MinecraftRepository) throws(ImportError) -> (String, URL) {
        let instanceName: String
        do {
            instanceName = try repository.checkInstanceName(name, trim: true)
        } catch {
            throw .invalidName(underlying: error)
        }
        
        let modpackDirectory = tempDirectory.appending(path: "modpack")
        if !FileManager.default.fileExists(atPath: modpackDirectory.path) {
            do {
                try FileManager.default.unzipItem(at: self.modpackURL, to: modpackDirectory)
            } catch {
                throw .extractFailed(underlying: error)
            }
        }
        return (instanceName, modpackDirectory)
    }
    
    public enum LoadError: LocalizedError {
        case missingCurseforgeClient
        case failedToCreateDirectory(underlying: Error)
        case extractFailed(underlying: Error)
        case failedToDecodeIndex(underlying: Error)
        case unsupportedModLoader(name: String)
        case unknownFormat
        
        public var errorDescription: String? {
            switch self {
            case .missingCurseforgeClient:
                "内部错误：正在加载 CurseForge 整合包，但没有传入 CurseForgeAPIClient"
            case .failedToCreateDirectory(let underlying):
                "创建临时目录失败：\(underlying.localizedDescription)"
            case .extractFailed(let underlying):
                "解压整合包文件失败：\(underlying.localizedDescription)"
            case .failedToDecodeIndex(let underlying):
                "解析整合包索引失败：\(underlying.localizedDescription)"
            case .unsupportedModLoader(let name):
                "不支持的模组加载器：\(name)"
            case .unknownFormat:
                "未知或不支持的整合包格式。"
            }
        }
    }
    
    public enum ImportError: LocalizedError {
        case notLoaded
        case incorrectTaskType
        case invalidName(underlying: MinecraftRepository.NameCheckError)
        case extractFailed(underlying: Error)
        
        public var errorDescription: String? {
            switch self {
            case .notLoaded:
                "内部错误：尝试创建整合包导入任务，但没有加载它。"
            case .incorrectTaskType:
                "内部错误：错误的任务类型"
            case .invalidName(let underlying):
                "无效的实例名：\(underlying.localizedDescription)"
            case .extractFailed(let underlying):
                "解压整合包文件失败：\(underlying.localizedDescription)"
            }
        }
    }
}


public extension ModpackImportService {
    static func isModpack(_ url: URL) -> Bool {
        let service = ModpackImportService(modpackURL: url)
        do {
            _ = try service.load()
        } catch {
            if case .extractFailed = error {
                return false
            } else if case .unknownFormat = error {
                return false
            } else if case .failedToDecodeIndex = error {
                return false
            }
        }
        return true
    }
}
