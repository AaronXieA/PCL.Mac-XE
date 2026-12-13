//
//  ModpackViewModel.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2026/3/23.
//

import Foundation
import AppKit
import UniformTypeIdentifiers
import Core

class ModpackViewModel: ObservableObject {
    private let instanceManager: InstanceManager
    
    init(instanceManager: InstanceManager) {
        self.instanceManager = instanceManager
    }
    
    @MainActor
    public func importModpack(at url: URL, repository: MinecraftRepository) async {
        let curseforgeClient: CurseForgeAPIClient? = Secrets.shared.curseforgeApiKey.map { .init(apiKey: $0) }
        let service = ModpackImportService(curseforgeClient: curseforgeClient, modpackURL: url)
        
        let handleUnknownError: (Error) -> Void = { (error: Error) in
            MessageBoxManager.shared.showText(
                title: "发生未知错误",
                content: "\(error.localizedDescription)\n\n若要寻求帮助，请将完整日志报告发送给他人，而不是发送关于此页面的图片。",
                level: .error
            )
        }
        
        do {
            let index = try service.load()
            guard await MessageBoxManager.shared.showTextAsync(
                title: "整合包信息",
                content: "格式：\(index.format)\n名称：\(index.name)\n版本：\(index.version)\n作者：\(index.author ?? "未知")\n描述：\(index.description ?? "空")\n依赖：\(index.dependencyInfo)\n\n是否继续安装？",
                level: .info,
                .no(),
                .yes(label: "继续")
            ) == 1 else { return }
            
            guard let name = await MessageBoxManager.shared.showInputAsync(
                title: "导入整合包 - 输入实例名",
                initialContent: index.name
            ) else { return }
            
            
            let completion: @MainActor (MinecraftInstance) -> Void = { instance in
                self.instanceManager.switchInstance(to: instance, in: repository)
            }
            
            if index.format == .simple {
                let task = try service.createSimpleImportTask(name: name, repository: repository, completion: completion)
                TaskManager.shared.execute(task: task)
            } else {
                let task = try service.createImportTask(name: name, repository: repository, completion: completion)
                TaskManager.shared.execute(task: task)
            }
            
            AppRouter.shared.append(.tasks)
        } catch let error as ModpackImportService.LoadError {
            switch error {
            case .extractFailed(_):
                MessageBoxManager.shared.showText(
                    title: "解压整合包失败",
                    content: "\(error.localizedDescription)",
                    level: .error
                )
            case .unsupportedModLoader(let name):
                MessageBoxManager.shared.showText(
                    title: "不支持的模组加载器",
                    content: "很抱歉，PCL.Mac XE 暂时不支持安装这个整合包使用的 \(name) 加载器……",
                    level: .error
                )
            case .unknownFormat:
                MessageBoxManager.shared.showText(
                    title: "不支持的整合包格式",
                    content: "很抱歉，PCL.Mac XE 目前只支持导入 Modrinth、CurseForge、MCBBS、MultiMC 和普通压缩包格式的整合包，不支持这个整合包使用的格式……",
                    level: .error
                )
            case .missingCurseforgeClient:
                hint("缺少 CurseForge API Key，无法导入 CurseForge / MCBBS 整合包，请尝试从官方渠道重新下载 PCL.Mac XE！", type: .critical)
            default:
                handleUnknownError(error)
            }
        } catch let error as ModpackImportService.ImportError {
            switch error {
            case .invalidName(let underlying):
                hint("该名称无效：\(underlying.localizedDescription)", type: .critical)
            case .extractFailed(_):
                MessageBoxManager.shared.showText(
                    title: "解压整合包失败",
                    content: "\(error.localizedDescription)",
                    level: .error
                )
            default:
                handleUnknownError(error)
            }
        } catch {} // 不知道为什么必须加个 catch 兜底，上面的两个 catch 明明已经覆盖到所有声明了
    }
    
    /// 将实例导出为整合包。
    @MainActor
    func exportModpack(_ instance: MinecraftInstance) async {
        let formats: [ModpackExportFormat] = ModpackExportFormat.allCases
        let items: [ListItem] = formats.map { format in
            .init(image: .system("shippingbox"), name: format.localizedName, description: format.formatDescription)
        }
        guard let selected = await MessageBoxManager.shared.showListAsync(title: "选择整合包格式", items: items),
              formats.indices.contains(selected) else {
            return
        }
        let format: ModpackExportFormat = formats[selected]
        
        guard let name = await MessageBoxManager.shared.showInputAsync(
            title: "导出整合包 - 输入名称",
            initialContent: instance.name
        )?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return
        }
        
        let panel: NSSavePanel = .init()
        panel.title = "导出整合包"
        panel.nameFieldStringValue = "\(name).\(format.fileExtension)"
        panel.canCreateDirectories = true
        if let type = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        
        let curseforgeClient: CurseForgeAPIClient? = Secrets.shared.curseforgeApiKey.flatMap { key in
            key.isEmpty ? nil : .init(apiKey: key)
        }
        let model: ExportTaskModel = .init(
            instance: instance,
            format: format,
            destination: destination,
            configuration: .init(
                name: name,
                summary: "由 PCL.Mac XE 从实例 \(instance.name) 导出。"
            ),
            curseforgeClient: curseforgeClient
        )
        let task: MyTask<ExportTaskModel> = .init(
            name: "导出整合包：\(name)",
            model: model,
            .init(0, "导出整合包") { subTask, model in
                let service: ModpackExportService = .init(instance: model.instance, curseforgeClient: model.curseforgeClient)
                model.result = try await service.export(
                    format: model.format,
                    to: model.destination,
                    configuration: model.configuration
                ) { progress, _ in
                    subTask.setProgress(progress)
                }
            }
        )
        TaskManager.shared.execute(task: task, display: false) { error in
            if let error, !error.isCancellationError {
                MessageBoxManager.shared.showText(
                    title: "导出整合包失败",
                    content: error.localizedDescription,
                    level: .error,
                    .yes(label: "关闭")
                )
                return
            }
            guard let result = model.result else { return }
            var content: String = "已导出到：\n\(result.url.path)\n\n共 \(result.totalMods) 个 Mod，成功匹配 \(result.matchedMods) 个。"
            if model.format == .curseforge, model.curseforgeClient == nil, result.totalMods > 0 {
                content += "\n\n未配置 CurseForge API Key，所有 Mod 都已放入 overrides 文件夹。整合包仍可正常使用，但无法作为在线依赖显示。"
            }
            MessageBoxManager.shared.showText(
                title: "导出整合包成功",
                content: content,
                level: .info,
                .init(id: 0, label: "关闭", type: .normal),
                .init(id: 1, label: "在访达中显示", type: .highlight)
            ) { button in
                if button == 1 {
                    NSWorkspace.shared.activateFileViewerSelecting([result.url])
                }
            }
        }
        AppRouter.shared.append(.tasks)
    }
}

private final class ExportTaskModel: TaskModel {
    let instance: MinecraftInstance
    let format: ModpackExportFormat
    let destination: URL
    let configuration: ModpackExportConfiguration
    let curseforgeClient: CurseForgeAPIClient?
    var result: ModpackExportResult?
    
    init(
        instance: MinecraftInstance,
        format: ModpackExportFormat,
        destination: URL,
        configuration: ModpackExportConfiguration,
        curseforgeClient: CurseForgeAPIClient?
    ) {
        self.instance = instance
        self.format = format
        self.destination = destination
        self.configuration = configuration
        self.curseforgeClient = curseforgeClient
    }
}
