//
//  ModpackImportTask.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2026/3/23.
//

import Foundation
import ZIPFoundation

public enum ModpackImportTask {
    public static func create(
        modpackDirectory: URL,
        index: ModpackIndex,
        repository: MinecraftRepository,
        name: String,
        completion: (@MainActor (MinecraftInstance) -> Void)? = nil
    ) -> MyTask<Model> {
        let minecraftInstallTask: MyTask<Model> = MinecraftInstallTask.create(
            name: name,
            version: index.minecraftVersion,
            repository: repository,
            modLoader: index.modLoader.map { .init(type: $0.0, version: $0.1) },
            completion: completion
        )
        var subTasks: [MyTask<Model>.SubTask] = minecraftInstallTask.subTasks
        
        subTasks.insert(
            contentsOf: [
                .init(6, "下载整合包所需文件") { task, model in
                    let progressHandler = await ConcurrentProgressHandler(totalHandler: task.setProgress(_:))
                    
                    let fetchProgressHandler = await progressHandler.handler(withMultiplier: 0.2)
                    let total = Double(index.files.count)
                    var completed = 0.0
                    var downloadItems: [DownloadItem] = []
                    
                    await progressHandler.startCalculate()
                    
                    try await withThrowingTaskGroup(of: DownloadItem?.self) { group in
                        for file in index.files {
                            group.addTask {
                                try await file.fetchInfo()
                                guard let url = file.url, let path = file.path else { return nil }
                                return .init(url: url, destination: model.runningDirectory.appending(path: path), checksums: file.checksums ?? [:])
                            }
                        }
                        for try await item in group {
                            if let item {
                                downloadItems.append(item)
                            }
                            completed += 1
                            await fetchProgressHandler(completed / total)
                        }
                    }
                    
                    let downloadProgressHandler = await progressHandler.handler(withMultiplier: 0.8)
                    try await FileDownloader.shared.download(files: downloadItems, progressHandler: downloadProgressHandler)
                },
                .init(7, "应用整合包修改") { task, model in
                    for dirName in index.overridesDirectories {
                        let overridesDirectory: URL = modpackDirectory.appending(path: dirName)
                        if FileManager.default.fileExists(atPath: overridesDirectory.path) {
                            do {
                                try apply(overridesDirectory, to: model.runningDirectory)
                            } catch {
                                throw Error.failedToApplyOverrides(underlying: error)
                            }
                        }
                    }
                }
            ],
            at: subTasks.count - 2
        )
        
        return .init(
            name: "整合包安装：\(index.name)",
            model: minecraftInstallTask.model,
            subTasks
        )
    }
    
    public typealias Model = MinecraftInstallTask.Model
    
    public enum Error: LocalizedError {
        case failedToCreateEnumerator
        case failedToApplyOverrides(underlying: Swift.Error)
        
        public var errorDescription: String? {
            switch self {
            case .failedToCreateEnumerator:
                "创建文件枚举器失败。"
            case .failedToApplyOverrides(let underlying):
                "应用整合包修改失败：\(underlying.localizedDescription)"
            }
        }
    }
    
    fileprivate static func apply(_ source: URL, to destination: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else {
            throw Error.failedToCreateEnumerator
        }
        
        for case let fileURL as URL in enumerator {
            if try fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == false {
                let dest: URL = destination.appending(path: fileURL.pathComponents.dropFirst(source.pathComponents.count).joined(separator: "/"))
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                log("正在拷贝文件 \(fileURL.lastPathComponent)")
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: fileURL, to: dest)
            }
        }
    }
}

public enum SimpleModpackImportTask {
    public static func create(
        modpackDirectory: URL,
        index: ModpackIndex,
        repository: MinecraftRepository,
        name: String,
        completion: (@MainActor (MinecraftInstance) -> Void)? = nil
    ) -> MyTask<Model> {
        let runningDirectory = repository.versionsDirectory.appending(path: name)
        
        return .init(
            name: "整合包安装：\(index.name)",
            .init(0, "拷贝整合包文件") { task, model in
                try FileManager.default.createDirectory(at: runningDirectory, withIntermediateDirectories: true)
                
                for dirName in index.overridesDirectories {
                    let overridesDirectory = modpackDirectory.appending(path: dirName)
                    if FileManager.default.fileExists(atPath: overridesDirectory.path) {
                        do {
                            try ModpackImportTask.apply(overridesDirectory, to: runningDirectory)
                        } catch {
                            throw ModpackImportTask.Error.failedToApplyOverrides(underlying: error)
                        }
                    }
                }
            },
            .init(1, "__completion", display: false) { task, model in
                if let sourceName = index.overridesDirectories.first.map({ URL(fileURLWithPath: $0).lastPathComponent }),
                   sourceName != name {
                    renameInstanceFiles(in: runningDirectory, from: sourceName, to: name)
                }
                try? FileManager.default.removeItem(at: runningDirectory.appending(path: ".incomplete"))
                try await repository.load()
                guard let instance = repository.instance(named: name) else {
                    try? FileManager.default.removeItem(at: runningDirectory)
                    throw SimpleError("该实例无法被加载。")
                }
                await MainActor.run {
                    completion?(instance)
                }
            }
        ) { _ in
            try? FileManager.default.removeItem(at: runningDirectory)
        }
    }
    
    public typealias Model = EmptyModel
    
    /// 当实例名与压缩包中的名称不一致时，重命名客户端清单与本体，并同步更新清单中的 `id`。
    private static func renameInstanceFiles(in directory: URL, from oldName: String, to newName: String) {
        let fileManager: FileManager = .default
        
        let oldManifestURL: URL = directory.appending(path: "\(oldName).json")
        let newManifestURL: URL = directory.appending(path: "\(newName).json")
        if fileManager.fileExists(atPath: oldManifestURL.path) {
            if let data = try? Data(contentsOf: oldManifestURL),
               var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                object["id"] = newName
                if let newData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                    try? newData.write(to: oldManifestURL, options: .atomic)
                }
            }
            try? fileManager.moveItem(at: oldManifestURL, to: newManifestURL)
        }
        
        let oldJarURL: URL = directory.appending(path: "\(oldName).jar")
        let newJarURL: URL = directory.appending(path: "\(newName).jar")
        if fileManager.fileExists(atPath: oldJarURL.path) {
            try? fileManager.moveItem(at: oldJarURL, to: newJarURL)
        }
    }
}
