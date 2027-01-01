//
//  MinecraftLaunchManager.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2026/2/6.
//

import Foundation
import Core
import Combine
import ZIPFoundation
import AppKit

class MinecraftLaunchManager: ObservableObject {
    public static let shared: MinecraftLaunchManager = .init()
    
    @Published public var isLaunching: Bool = false
    @Published public var progress: Double = 0
    @Published public var currentStage: String? = nil
    @Published public var instanceName: String?
    @Published public var gameProcess: Process?
    @Published public private(set) var isRunning: Bool = false
    /// 游戏多开是否已开启。每次启动后会重置为 false。
    @Published public var isMultiLaunchEnabled: Bool = false
    public let loadingViewModel: MyLoadingViewModel = .init(text: "正在启动游戏")
    
    private var runningProcesses: [Process] = []
    private var task: MyTask<MinecraftLaunchTask.Model>? {
        didSet {
            isLaunching = task != nil
            subscribeToTask()
        }
    }
    private var cancellables: [AnyCancellable] = []
    
    /// 开始启动游戏。
    /// - Parameters:
    ///   - instance: 目标游戏实例。
    ///   - account: 使用的账号。
    ///   - repository: 实例所在的游戏仓库。
    @MainActor
    public func launch(
        _ instance: MinecraftInstance,
        using account: Account,
        in repository: MinecraftRepository
    ) {
        if isLaunching { return }
        if isRunning && !isMultiLaunchEnabled { return }
        if isMultiLaunchEnabled {
            // 每次启动后自动关闭多开
            isMultiLaunchEnabled = false
        }
        self.loadingViewModel.text = "正在启动游戏"
        let task: MyTask<MinecraftLaunchTask.Model> = MinecraftLaunchTask.create(for: instance, using: account, in: repository) { launcher, process in
            self.gameProcess = process
            self.runningProcesses.append(process)
            self.isRunning = true
            process.terminationHandler = { [weak self] process in
                log("游戏进程已退出，退出代码：\(process.terminationStatus)")
                if ![0, 9, 15, 128 + 9, 128 + 15].contains(process.terminationStatus) {
                    log("游戏非正常退出")
                    self?.onGameCrash(instance: instance, options: launcher.options, logURL: launcher.logURL)
                } else {
                    try? FileManager.default.removeItem(at: launcher.logURL)
                }
                DispatchQueue.main.async {
                    self?.runningProcesses.removeAll { $0 === process }
                    self?.isRunning = !(self?.runningProcesses.isEmpty ?? true)
                    if self?.gameProcess === process {
                        self?.gameProcess = nil
                    }
                }
            }
            self.loadingViewModel.text = "已启动游戏"
        }
        TaskManager.shared.execute(task: task, display: false) { _ in
            self.task = nil
            self.currentStage = nil
            self.instanceName = nil
            self.progress = 0
        }
        self.instanceName = instance.name
        self.task = task
    }
    
    /// 取消当前启动任务。
    @MainActor
    public func cancel() {
        if let task {
            TaskManager.shared.cancel(task.id)
        }
    }
    
    public func stop() {
        if let gameProcess {
            gameProcess.terminate()
            self.gameProcess = nil
        }
    }
    
    private func onGameCrash(instance: MinecraftInstance, options: LaunchOptions, logURL: URL) {
        hint("检测到 Minecraft 发生崩溃，崩溃分析已开始……", type: .critical)
        let analysis: CrashAnalysisResult = CrashAnalyzer.analyze(
            instance: instance,
            options: options,
            gameLogURL: logURL
        )
        let canRollbackMods: Bool = analysis.isModRelated && ModUpdateService.hasUpdateWithoutManualChanges(for: instance)
        var content: String = analysis.message
        var buttons: [MessageBoxModel.Button] = [
            .no(label: "返回"),
            .yes(label: "导出崩溃报告")
        ]
        if canRollbackMods {
            content += "\n\n你刚刚一键更新了Mod，很有可能是PCL.Mac XE不小心给你升级错误了。不好意思……"
            buttons.insert(.init(id: 2, label: "撤回Mod", type: .red), at: 1)
        }
        MessageBoxManager.shared.showText(
            title: "Minecraft 发生崩溃",
            content: content,
            level: .error,
            buttons: buttons
        ) { result in
            if result == 2 {
                do {
                    let count: Int = try ModUpdateService.rollbackLatest(for: instance)
                    hint("已撤回 Mod 更新，恢复 \(count) 个 Mod。", type: .finish)
                } catch {
                    err("撤回 Mod 更新失败：\(error.localizedDescription)")
                    hint("撤回 Mod 更新失败：\(error.localizedDescription)", type: .critical)
                }
                return
            }
            if result == 1 {
                let dateFormatter: DateFormatter = .init()
                dateFormatter.dateFormat = "yyyy_MM_dd_HH_mm_SS"
                let fileName: String = "崩溃报告-\(dateFormatter.string(from: .now)).zip"
                let panel = NSSavePanel()
                panel.title = "选择报告位置"
                panel.allowedContentTypes = [.zip]
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = fileName
                panel.beginSheetModal(for: NSApplication.shared.windows.first!) { result in
                    guard let url: URL = panel.url else { return }
                    do {
                        try self.exportCrashReport(
                            for: instance,
                            to: url,
                            with: fileName,
                            options: options,
                            logURL: logURL,
                            analysis: analysis
                        )
                        log("导出崩溃报告成功")
                    } catch {
                        err("导出崩溃报告失败：\(error.localizedDescription)")
                        hint("导出崩溃报告失败：\(error.localizedDescription)", type: .critical)
                    }
                }
            }
        }
    }
    
    private func exportCrashReport(
        for instance: MinecraftInstance,
        to destination: URL,
        with fileName: String,
        options: LaunchOptions,
        logURL: URL,
        analysis: CrashAnalysisResult
    ) throws {
        let reportURL: URL = URLConstants.tempURL.appending(path: fileName)
        try FileManager.default.createDirectory(at: reportURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: reportURL) }
        
        let launcherInfo: LauncherInfo = .init(
            launcher: "PCL.Mac XE",
            launcherVersion: Metadata.displayVersion,
            minecraftVersion: instance.version.id,
            javaVersion: options.javaRuntime.version,
            javaArchitecture: options.javaRuntime.architecture.rawValue,
            instanceName: instance.name
        )
        
        try JSONEncoder.shared.encode(launcherInfo).write(to: reportURL.appending(path: "launcher-info.json"))
        
        // 先写入分析结果与已读取到的日志
        let analysisText: String = analysis.reasons.isEmpty
            ? "未命中已知崩溃规则。"
            : analysis.reasons.joined(separator: "\n\n")
        try analysisText.write(
            to: reportURL.appending(path: "crash-analysis.txt"),
            atomically: true,
            encoding: .utf8
        )
        for (name, content) in analysis.logFiles where name != "game-log.log" {
            try content.write(
                to: reportURL.appending(path: name),
                atomically: true,
                encoding: .utf8
            )
        }
        
        if FileManager.default.fileExists(atPath: logURL.path) {
            try FileManager.default.moveItem(at: logURL, to: reportURL.appending(path: "game-log.log"))
        } else if let content = analysis.logFiles["game-log.log"] {
            try content.write(
                to: reportURL.appending(path: "game-log.log"),
                atomically: true,
                encoding: .utf8
            )
        }
        
        // 分析时没找到的新崩溃报告，再兜底复制一份
        let crashReportDirectory: URL = instance.url.appending(path: "crash-reports")
        if !FileManager.default.fileExists(atPath: reportURL.appending(path: "crash-report.txt").path),
           FileManager.default.fileExists(atPath: crashReportDirectory.path) {
            let crashReports: [URL] = try FileManager.default.contentsOfDirectory(at: crashReportDirectory, includingPropertiesForKeys: [.contentModificationDateKey])
            if let latestCrashReport: URL = crashReports
                .filter({ (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false })
                .max(by: { lhs, rhs in
                    let lDate: Date? = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    let rDate: Date? = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    return (lDate ?? .distantPast) < (rDate ?? .distantPast)
                }) {
                try FileManager.default.copyItem(at: latestCrashReport, to: reportURL.appending(path: "crash-report.txt"))
            }
        }
        try FileManager.default.zipItem(at: reportURL, to: destination, shouldKeepParent: false)
    }
    
    private func subscribeToTask() {
        cancellables.removeAll()
        guard let task else { return }
        task.$currentTaskOrdinal
            .map { [weak self] ordinal in
                guard let ordinal else {
                    return nil
                }
                return self?.stageString(for: ordinal)
            }
            .receive(on: DispatchQueue.main)
            .assign(to: \.currentStage, on: self)
            .store(in: &cancellables)
        
        task.$progress
            .receive(on: DispatchQueue.main)
            .assign(to: \.progress, on: self)
            .store(in: &cancellables)
    }
    
    private func stageString(for ordinal: Int) -> String {
        switch ordinal {
        case 0: "检查 Java"
        case 1: "刷新账号"
        case 2: "预检查"
        case 3: "检查资源完整性"
        case 4: "检查 Authlib Injector"
        case 5: "启动游戏"
        case 6: "等待游戏窗口出现"
        default: "\(ordinal)"
        }
    }
    
    private init() {}
    
    private struct LauncherInfo: Codable {
        public let launcher: String
        public let launcherVersion: String
        public let minecraftVersion: String
        public let javaVersion: String
        public let javaArchitecture: String
        public let instanceName: String
    }
}
