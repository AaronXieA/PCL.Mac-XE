//
//  CrashAnalyzer.swift
//  PCL.Mac XE
//
//  基于 PCL2 的崩溃分析规则整理移植。
//

import Foundation
import Core

struct CrashAnalysisResult {
    /// 直接展示给用户的崩溃分析结果。
    let message: String
    /// 命中的原因文本，便于导出。
    let reasons: [String]
    /// 分析时读取到的日志文件，键为报告内文件名。
    let logFiles: [String: String]
    /// 是否检测到与 Mod 相关的错误。
    let isModRelated: Bool
}

final class CrashAnalyzer {
    private enum CrashReason: CaseIterable, Hashable {
        case javaArguments
        case extractedMod
        case missingMixinBootstrap
        case outOfMemory
        case usingJDK
        case noOpenGL
        case usingOpenJ9
        case javaTooHigh
        case javaIncompatible
        case specialModName
        case pixelFormat
        case shortOutput
        case graphicsDriver
        case manualDebugCrash
        case openGL1282
        case fileValidation
        case certainMod
        case suspectedMod
        case modConfig
        case modMixinFailed
        case modLoaderError
        case modInitFailed
        case stackKeyword
        case optifineWorld
        case specificBlock
        case specificEntity
        case textureTooLarge
        case noLogs
        case java32Bit
        case duplicateMod
        case incompatibleMods
        case optifineForge
        case fabricError
        case fabricSolution
        case forgeError
        case oldForgeNewJava
        case multipleForge
        case tooManyMods
        case nightConfigBug
        case shadersModWithOptifine
        case incompleteForge
        case modNeedsJava11
        case missingDependency
        case modResolution
        case unknown
    }

    /// 判断为 Mod 相关错误的原因集合。
    private static let modRelatedReasons: Set<CrashReason> = [
        .extractedMod, .specialModName, .certainMod, .suspectedMod, .modConfig,
        .modMixinFailed, .modLoaderError, .modInitFailed, .duplicateMod,
        .incompatibleMods, .missingDependency, .modResolution, .tooManyMods,
        .nightConfigBug, .stackKeyword, .shadersModWithOptifine, .optifineForge,
        .forgeError, .fabricError
    ]

    private let instance: MinecraftInstance
    private let options: LaunchOptions
    private let gameLogURL: URL
    private let fileManager: FileManager = .default

    private var logMc: String = ""
    private var logMcDebug: String = ""
    private var logCrash: String = ""
    private var logHs: String = ""
    private var rawFiles: [String: String] = [:]
    private var crashReasons: [CrashReason: [String]] = [:]

    private var logAll: String { logMc + logHs + logCrash }

    init(instance: MinecraftInstance, options: LaunchOptions, gameLogURL: URL) {
        self.instance = instance
        self.options = options
        self.gameLogURL = gameLogURL
    }

    static func analyze(
        instance: MinecraftInstance,
        options: LaunchOptions,
        gameLogURL: URL
    ) -> CrashAnalysisResult {
        CrashAnalyzer(instance: instance, options: options, gameLogURL: gameLogURL).run()
    }

    private func run() -> CrashAnalysisResult {
        collectLogs()
        analyzeCrit1()
        if crashReasons.isEmpty { analyzeCrit2() }
        if crashReasons.isEmpty { analyzeStackKeywords() }
        if crashReasons.isEmpty { analyzeCrit3() }

        if crashReasons.isEmpty {
            add(.unknown)
        }

        let reasons: [String] = CrashReason.allCases.compactMap { reason in
            guard crashReasons[reason] != nil else { return nil }
            return resultText(for: reason, additional: crashReasons[reason] ?? [])
        }
        var message: String = reasons.joined(separator: "\n\n此外，")
        if !crashReasons.keys.contains(.noLogs) {
            message += "\n\n你可以查看错误报告了解错误具体是如何发生的。"
            message += "\n如果要寻求帮助，请把错误报告文件发给对方，而不是发送这个窗口的照片或者截图。"
        }
        let isModRelated: Bool = crashReasons.keys.contains { Self.modRelatedReasons.contains($0) }
        return CrashAnalysisResult(message: message, reasons: reasons, logFiles: rawFiles, isModRelated: isModRelated)
    }

    // MARK: - 日志收集

    private func collectLogs() {
        let gameLog: String = readText(gameLogURL) ?? ""
        if !gameLog.isEmpty {
            rawFiles["game-log.log"] = gameLog
        }
        let latestLogURL: URL = instance.url.appending(path: "logs/latest.log")
        let latestLog: String = readText(latestLogURL) ?? ""
        if !latestLog.isEmpty {
            rawFiles["latest.log"] = latestLog
        }
        // 优先使用 latest.log，避免和启动器捕获的 stdout 重复分析
        logMc = latestLog.isEmpty ? gameLog : latestLog

        if let text = readText(instance.url.appending(path: "logs/debug.log")), !text.isEmpty {
            logMcDebug = text
            rawFiles["debug.log"] = text
        }
        if let report = latestCrashReport() {
            logCrash = report.0
            rawFiles[report.1] = report.0
        }
        if let hsErr = latestHsErr() {
            logHs = hsErr.0
            rawFiles[hsErr.1] = hsErr.0
        }
        log("崩溃分析：读取日志 \(rawFiles.count) 个")
    }

    private func readText(_ url: URL, maxBytes: Int = 2_000_000) -> String? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            if size > maxBytes {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(size - maxBytes))
                let data = try handle.readToEnd() ?? Data()
                return String(decoding: data, as: UTF8.self)
            }
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private func latestCrashReport() -> (String, String)? {
        let directory: URL = instance.url.appending(path: "crash-reports")
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]
        ) else { return nil }

        let candidates = urls.compactMap { url -> (URL, Date)? in
            guard url.pathExtension.lowercased() == "txt",
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { return nil }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (url, date)
        }
        guard let newest = candidates.max(by: { $0.1 < $1.1 }) else { return nil }
        // 太旧的崩溃报告不属于本次启动，避免误报
        guard Date().timeIntervalSince(newest.1) < 300 else { return nil }
        guard let text = readText(newest.0), !text.isEmpty else { return nil }
        return (text, "crash-report.txt")
    }

    private func latestHsErr() -> (String, String)? {
        let directories: [URL] = [instance.url, URLConstants.tempURL]
        var newest: (URL, Date)?
        for directory in directories {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]
            ) else { continue }
            for url in urls {
                guard url.lastPathComponent.lowercased().hasPrefix("hs_err"),
                      url.pathExtension.lowercased() == "log",
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                else { continue }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if Date().timeIntervalSince(date) < 300, date > (newest?.1 ?? .distantPast) {
                    newest = (url, date)
                }
            }
        }
        guard let newest, let text = readText(newest.0), !text.isEmpty else { return nil }
        return (text, "hs_err.log")
    }

    // MARK: - 精准匹配

    private func analyzeCrit1() {
        if logMc.isEmpty && logHs.isEmpty && logCrash.isEmpty {
            add(.noLogs)
            return
        }

        if !logCrash.isEmpty {
            if logCrash.contains("Unable to make protected final java.lang.Class java.lang.ClassLoader.defineClass") {
                add(.javaTooHigh)
            }
            if logCrash.contains("Failed loading config file ") {
                let modID = firstMatch(#"Failed loading config file .+ for modid ([^\n]+)"#, in: logCrash)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let config = firstMatch(#"Failed loading config file (.+?) of type"#, in: logCrash)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                add(.modConfig, [modID, config])
            }
        }

        if !logMc.isEmpty {
            if logMc.contains("Unrecognized option:") { add(.javaArguments) }
            if logMc.contains("Found multiple arguments for option fml.forgeVersion, but you asked for only one") {
                add(.multipleForge)
            }
            if logMc.contains("The driver does not appear to support OpenGL") { add(.noOpenGL) }
            if logMc.contains("java.lang.ClassCastException: java.base/jdk")
                || logMc.contains("java.lang.ClassCastException: class jdk.") {
                add(.usingJDK)
            }
            for pattern in [
                "java.lang.NoSuchMethodError: 'void net.minecraft.client.renderer.texture.SpriteContents.<init>",
                "java.lang.NoSuchMethodError: 'java.lang.String com.mojang.blaze3d.systems.RenderSystem.getBackendDescription",
                "java.lang.NoSuchMethodError: 'void net.minecraft.client.renderer.block.model.BakedQuad.<init>",
                "java.lang.NoSuchMethodError: 'void net.minecraftforge.client.gui.overlay.ForgeGui.renderSelectedItemName",
                "java.lang.NoSuchMethodError: 'void net.minecraft.server.level.DistanceManager",
                "java.lang.NoSuchMethodError: 'net.minecraft.network.chat.FormattedText net.minecraft.client.gui.Font.ellipsize"
            ] where logMc.contains(pattern) {
                add(.optifineForge)
                break
            }
            if logMc.contains("Open J9 is not supported")
                || logMc.contains("OpenJ9 is incompatible")
                || logMc.contains(".J9VMInternals.") {
                add(.usingOpenJ9)
            }
            for pattern in [
                "java.lang.NoSuchFieldException: ucp",
                "because module java.base does not export",
                "java.lang.ClassNotFoundException: jdk.nashorn.api.scripting.NashornScriptEngineFactory",
                "java.lang.ClassNotFoundException: java.lang.invoke.LambdaMetafactory"
            ] where logMc.contains(pattern) {
                add(.javaTooHigh)
                break
            }
            if logMc.contains("The directories below appear to be extracted jar files. Fix this before you continue.")
                || logMc.contains("Extracted mod jars found, loading will NOT continue") {
                add(.extractedMod)
            }
            if logMc.contains("java.lang.ClassNotFoundException: org.spongepowered.asm.launch.MixinTweaker") {
                add(.missingMixinBootstrap)
            }
            if logMc.contains("Couldn't set pixel format") { add(.pixelFormat) }
            if logMc.contains("java.lang.OutOfMemoryError") || logMc.contains("an out of memory error") {
                add(.outOfMemory)
            }
            if logMc.contains("java.lang.RuntimeException: Shaders Mod detected. Please remove it, OptiFine has built-in support for shaders.") {
                add(.shadersModWithOptifine)
            }
            if logMc.contains("java.lang.NoSuchMethodError: sun.security.util.ManifestEntryVerifier")
                || logMc.contains("java.lang.NoSuchMethodError: 'void sun.security.util.ManifestEntryVerifier") {
                add(.oldForgeNewJava)
            }
            if logMc.contains("1282: Invalid operation") { add(.openGL1282) }
            if logMc.contains("signer information does not match signer information of other classes in the same package") {
                add(.fileValidation, [firstMatch(#"class "([^']+)"'s signer information"#, in: logMc)])
            }
            if logMc.contains("Maybe try a lower resolution resourcepack?") { add(.textureTooLarge) }
            if logMc.contains("java.lang.NoSuchMethodError: net.minecraft.world.server.ChunkManager$ProxyTicketManager.shouldForceTicks(J)Z")
                && logMc.contains("OptiFine") {
                add(.optifineWorld)
            }
            if logMc.contains("com.electronwill.nightconfig.core.io.ParsingException: Not enough data available")
                && crashReasons[.modConfig] == nil {
                add(.nightConfigBug)
            }
            if logMc.contains("Cannot find launch target fmlclient, unable to launch")
                || (logMc.contains("Invalid paths argument, contained no existing paths")
                    && logMc.contains("libraries/net/minecraftforge/fmlcore")) {
                add(.incompleteForge)
            }
            if logMc.contains("Invalid module name: '' is not a Java identifier") { add(.specialModName) }
            if logMc.contains("has been compiled by a more recent version of the Java Runtime (class file version 55.0), this version of the Java Runtime only recognizes class file versions up to")
                || logMc.contains("java.lang.RuntimeException: java.lang.NoSuchMethodException: no such method: sun.misc.Unsafe.defineAnonymousClass")
                || logMc.contains("The requested compatibility level JAVA_11 could not be set") {
                add(.modNeedsJava11)
            }
            if logMc.contains("Unsupported class file major version")
                || logMc.contains("Unsupported major.minor version")
                || logMc.contains("Level is not supported by the active JRE or ASM version") {
                add(.javaIncompatible)
            }
            if logMc.contains("Invalid maximum heap size") {
                add(.java32Bit)
            }
            if logMc.contains("Could not reserve enough space") {
                if logMc.contains("for 1048576KB object heap") {
                    add(.java32Bit)
                } else {
                    add(.outOfMemory)
                }
            }
            let caughtMod = firstMatch(#"Caught exception from ([^\n]+)"#, in: logMc)
            if !caughtMod.isEmpty {
                add(.certainMod, [cleanModName(caughtMod)])
            }
            if logMc.contains("DuplicateModsFoundException") {
                add(.duplicateMod, allMatches(#"[\w.\-+]+\.jar"#, in: logMc, options: [.caseInsensitive]))
            }
            if logMc.contains("Found a duplicate mod") {
                add(.duplicateMod, allMatches(#"[\w.\-+]+\.jar"#, in: logMc, options: [.caseInsensitive]))
            }
            if logMc.contains("Found duplicate mods") {
                add(.duplicateMod, allMatches(#"(?<=Mod ID: ')[\w]+?(?=' from mod files:)"#, in: logMc))
            }
            if logMc.contains("ModResolutionException: Duplicate") {
                add(.duplicateMod, allMatches(#"[\w.\-+]+\.jar"#, in: logMc, options: [.caseInsensitive]))
            }
            if logMc.contains("Incompatible mods found!") {
                add(.incompatibleMods, [between("Incompatible mods found!", "\tat ", in: logMc)
                    .replacingOccurrences(of: "更多信息：", with: "")
                    .replacingOccurrences(of: "Some of your mods are incompatible with the game or each other!", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)])
            }
            if logMc.contains("Missing or unsupported mandatory dependencies:") {
                add(.missingDependency, missingDependencies(from: logMc))
            }
        }

        if !logHs.isEmpty {
            if logHs.contains("The system is out of physical RAM or swap space") { add(.outOfMemory) }
            if logHs.contains("Out of Memory Error") { add(.outOfMemory) }
            if logHs.contains("EXCEPTION_ACCESS_VIOLATION") {
                if logHs.contains("# C  [ig") || logHs.contains("# C  [atio") || logHs.contains("# C  [nvoglv") {
                    add(.graphicsDriver)
                }
            }
        }

        if !logCrash.isEmpty {
            if logCrash.contains("maximum id range exceeded") { add(.tooManyMods) }
            if logCrash.contains("java.lang.OutOfMemoryError") { add(.outOfMemory) }
            if logCrash.contains("Pixel format not accelerated") { add(.pixelFormat) }
            if logCrash.contains("Manually triggered debug crash") { add(.manualDebugCrash) }
            if logCrash.contains("has mods that were not found") && logCrash.contains("optifine") {
                add(.optifineForge)
            }
            if logCrash.contains("-- MOD ") {
                let section = between("-- MOD ", "Failure message:", in: logCrash)
                if section.lowercased().contains(".jar") {
                    add(.certainMod, [firstMatch(#"Mod File: ([^\n]+)"#, in: logCrash).trimmingCharacters(in: .whitespacesAndNewlines)])
                } else {
                    add(.modLoaderError, [between("Failure message: ", "\tMod ", in: logCrash)
                        .replacingOccurrences(of: "\t", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)])
                }
            }
            if logCrash.contains("Multiple entries with same key: ") {
                add(.certainMod, [cleanModName(firstMatch(#"Multiple entries with same key: ([^=]+)"#, in: logCrash))])
            }
            if logCrash.contains("LoaderExceptionModCrash: Caught exception from ") {
                add(.certainMod, [cleanModName(firstMatch(#"LoaderExceptionModCrash: Caught exception from ([^\n]+)"#, in: logCrash))])
            }
        }
    }

    private func analyzeCrit2() {
        if !logMc.isEmpty {
            if analyzeMixin(logMc) {
                // Mixin 已命中时不再继续追加通用原因
            }
            if logMc.contains("An exception was thrown, the game will display an error screen and halt.") {
                add(.forgeError, [firstMatch(#"the game will display an error screen and halt\.[\n\r]+[^\n]+?Exception: ([\s\S]+?)(?=\n\tat)"#, in: logMc)])
            }
            if logMc.contains("A potential solution has been determined:") {
                add(.fabricSolution, fabricSolutions(from: logMc, marker: "A potential solution has been determined:"))
            }
            if logMc.contains("A potential solution has been determined, this may resolve your problem:") {
                add(.fabricSolution, fabricSolutions(from: logMc, marker: "A potential solution has been determined, this may resolve your problem:"))
            }
            if logMc.contains("确定了一种可能的解决方法，这样做可能会解决你的问题：") {
                add(.fabricSolution, fabricSolutions(from: logMc, marker: "确定了一种可能的解决方法，这样做可能会解决你的问题："))
            }
            if logMc.contains("due to errors, provided by ") && crashReasons[.modMixinFailed] == nil {
                add(.certainMod, [cleanModName(firstMatch(#"due to errors, provided by '([^']+)"#, in: logMc))])
            }
        }

        if !logCrash.isEmpty {
            _ = analyzeMixin(logCrash)
            if logCrash.contains("Suspected Mod") {
                let section = between("Suspected Mod", "Stacktrace", in: logCrash)
                if !section.hasPrefix("s: None") {
                    let suspects = allMatches(#"(?<=\n\t[^(\t]+\()[^)\n]+"#, in: section)
                    if !suspects.isEmpty {
                        add(.suspectedMod, suspects.map(cleanModName))
                    }
                }
            }
        }
    }

    private func analyzeCrit3() {
        if !logMc.isEmpty {
            if !(logMc.contains("at net.") || logMc.contains("INFO]")),
               logHs.isEmpty, logCrash.isEmpty, logMc.count < 100 {
                add(.shortOutput, [String(logMc.prefix(200))])
            }
            if logMc.contains("Mod resolution failed") { add(.modResolution) }
            if logMc.contains("Failed to create mod instance.") {
                let modID = firstMatch(#"Failed to create mod instance\. ModID: ([^,]+)"#, in: logMc)
                let modID2 = firstMatch(#"Failed to create mod instance\. ModId ([^\n]+?)(?= for )"#, in: logMc)
                add(.modInitFailed, [cleanModName(modID.isEmpty ? modID2 : modID)])
            }
        }
        if !logCrash.isEmpty {
            if logCrash.contains("\tBlock location: World: ") {
                add(.specificBlock, [
                    firstMatch(#"\tBlock: Block\{([^\}]+)"#, in: logCrash)
                    + " " + firstMatch(#"\tBlock location: World: (\([^\)]+\))"#, in: logCrash)
                ])
            }
            if logCrash.contains("\tEntity's Exact location: ") {
                add(.specificEntity, [
                    firstMatch(#"\tEntity Type: ([^\n]+?)(?= \()"#, in: logCrash)
                    + " (" + firstMatch(#"\tEntity's Exact location: ([^\n]+)"#, in: logCrash) + ")"
                ])
            }
        }
    }

    /// PCL2 的堆栈分析过于复杂，这里保留“从堆栈中提取可疑关键词”的简化实现。
    private func analyzeStackKeywords() {
        let combined: String = logCrash + "\n" + logMc
        guard combined.contains("forge") || combined.contains("fabric")
                || combined.contains("quilt") || combined.contains("neoforge") else { return }
        let frames = allMatches(#"^\s*at\s+([a-zA-Z_][\w]*\.[a-zA-Z_][\w.]*)\."#, in: combined, options: [.caseInsensitive])
        let ignored: Set<String> = [
            "java", "sun", "javax", "jdk", "oolloo", "org.lwjgl", "com.sun",
            "net.minecraftforge", "paulscode.sound", "com.mojang", "net.minecraft",
            "cpw.mods", "com.google", "org.apache", "org.spongepowered", "net.fabricmc",
            "com.mumfrey", "com.electronwill.nightconfig", "it.unimi.dsi"
        ]
        var words: [String] = []
        for frame in frames where !ignored.contains(where: { frame.hasPrefix($0) }) {
            let parts = frame.split(separator: ".").map(String.init)
            for part in parts.prefix(4) where part.count > 2 && !part.hasPrefix("func_") {
                if !["com", "org", "net", "asm", "fml", "mod", "jar", "sun", "lib", "map", "gui", "dev", "nio", "api",
                     "core", "init", "mods", "main", "file", "game", "load", "read", "done", "util", "tile", "item",
                     "base", "fake", "oshi", "impl", "data", "pool", "task", "forge", "setup", "block", "model",
                     "mixin", "event", "netty", "world", "lwjgl", "fabric", "common", "server", "config", "mixins",
                     "compat", "loader", "launch", "script", "entity", "client", "plugin", "mojang", "shader", "events",
                     "github", "recipe", "render", "packet", "preinit", "preload", "machine", "reflect", "channel",
                     "general", "handler", "content", "systems", "modules", "service", "scripts", "network", "fastutil",
                     "optifine", "internal", "platform", "override", "fabricmc", "neoforge", "external", "injection",
                     "listeners", "scheduler", "minecraft", "universal", "multipart", "neoforged", "microsoft",
                     "transformer", "transformers", "minecraftforge", "blockentity", "spongepowered", "electronwill",
                     "concurrent"].contains(part.lowercased()) {
                    words.append(part)
                }
            }
        }
        words = Array(Set(words)).sorted()
        if !words.isEmpty && words.count <= 10 {
            add(.stackKeyword, words)
        }
    }

    // MARK: - 结果文本

    private func resultText(for reason: CrashReason, additional: [String]) -> String {
        let values = additional.filter { !$0.isEmpty }
        switch reason {
        case .javaArguments:
            return "由于 Java 参数有误，导致游戏无法继续运行。\n请检查实例设置中的 Java 虚拟机参数和游戏参数是否有误。"
        case .extractedMod:
            return "由于 Mod 文件被解压了，导致游戏无法继续运行。\n请删除 Mod 文件夹中已被解压的 Mod，只保留 .jar 文件，然后再启动游戏。"
        case .missingMixinBootstrap:
            return "由于缺失 MixinBootstrap，导致游戏崩溃。\n请尝试安装 MixinBootstrap；如果安装后仍然崩溃，可以尝试在文件名前添加英文感叹号。"
        case .outOfMemory:
            return "Minecraft 内存不足，导致其无法继续运行。\n这很可能是因为电脑内存不足、游戏分配的内存不足，或是配置要求过高。\n\n请尝试在实例设置中增加分配给游戏的内存，并删除配置要求较高的材质、Mod、光影。\n如果仍然不行，请在启动游戏前尽量关闭其他软件。"
        case .usingJDK:
            return "游戏似乎因为使用 JDK，或 Java 版本过高而崩溃。\n请在实例设置中改用合适的 Java，然后再启动游戏。"
        case .noOpenGL, .graphicsDriver, .pixelFormat:
            if logAll.lowercased().contains("hd graphics ") {
                return "你的显卡驱动存在问题，或未使用独立显卡，导致游戏无法正常运行。\n\n如果你的电脑存在独立显卡，请使用独立显卡启动游戏。\n如果问题依然存在，请尝试升级显卡驱动，或回退到出厂版本。"
            }
            return "你的显卡驱动存在问题，导致游戏无法正常运行。\n\n请尝试升级显卡驱动到最新版本，或回退到出厂版本，然后再启动游戏。"
        case .usingOpenJ9:
            return "游戏因为使用 OpenJ9 而崩溃。\n请在实例设置中改用非 OpenJ9 的 Java，然后再启动游戏。"
        case .javaTooHigh:
            return "游戏似乎因为你所使用的 Java 版本过高而崩溃。\n请在实例设置中改用较低版本的 Java，然后再启动游戏。"
        case .javaIncompatible:
            return "游戏不兼容你当前使用的 Java。\n请在实例设置中改用合适版本的 Java，然后再启动游戏。"
        case .specialModName:
            return "由于有 Mod 的名称包含特殊字符，导致游戏崩溃。\n请尝试修改 Mod 文件名，让它只包含英文字母、数字、减号（-）、下划线（_）和小数点（.）。"
        case .shortOutput:
            return "程序返回了以下信息：\n\(values.first ?? "（空）")"
        case .manualDebugCrash:
            return "* 事实上，你的游戏没有任何问题，这是你自己触发的调试崩溃。"
        case .openGL1282:
            return "你所使用的光影或材质导致游戏出现了一些问题。\n请尝试删除最近添加的光影或资源包。"
        case .fileValidation:
            return "部分文件或内容校验失败，导致游戏出现了问题。\n\n请尝试删除游戏（包括 Mod）并重新下载，或尝试在重新下载时使用 VPN。"
        case .certainMod:
            if values.count == 1 {
                return "名为 \(values[0]) 的 Mod 导致了游戏出错。\n你可以尝试禁用此 Mod，然后观察游戏是否还会崩溃。"
            }
            return "以下 Mod 导致了游戏出错：\n - \(values.joined(separator: "\n - "))\n\n你可以尝试依次禁用上述 Mod，然后观察游戏是否还会崩溃。"
        case .suspectedMod:
            if values.count == 1 {
                return "PCL.Mac XE 怀疑名为 \(values[0]) 的 Mod 导致了游戏出错，但不能完全确定。\n你可以尝试禁用此 Mod，然后观察游戏是否还会崩溃。"
            }
            return "PCL.Mac XE 怀疑以下 Mod 导致了游戏出错，但不能完全确定：\n - \(values.joined(separator: "\n - "))\n\n你可以尝试依次禁用上述 Mod，然后观察游戏是否还会崩溃。"
        case .modConfig:
            if values.count >= 2 && !values[1].isEmpty {
                return "名为 \(values[0]) 的 Mod 导致了游戏出错：\n其配置文件 \(values[1]) 存在异常，无法读取。\n请删除或修复该配置文件后重试。"
            }
            return "名为 \(values.first ?? "未知") 的 Mod 配置文件存在异常，导致游戏出错。"
        case .modMixinFailed:
            if values.count == 1 {
                return "名为 \(values[0]) 的 Mod 注入失败，导致游戏出错。\n这一般代表它与其他 Mod 或当前环境不兼容，或是它存在 Bug。\n你可以尝试禁用它，然后观察游戏是否还会崩溃。"
            }
            return "部分 Mod 注入失败，导致游戏出错。\n这一般代表部分 Mod 与其他 Mod 或当前环境不兼容，或是它们存在 Bug。\n你可以尝试逐步禁用 Mod，定位导致崩溃的 Mod。"
        case .modLoaderError:
            return "Mod 加载器提供了以下错误信息：\n\(values.first ?? "（无详细信息）")\n\n请根据上述信息进行对应处理。"
        case .modInitFailed:
            if values.isEmpty {
                return "有 Mod 初始化失败，导致游戏无法继续加载。\n请逐步禁用 Mod，定位导致崩溃的 Mod。"
            }
            return "名为 \(values[0]) 的 Mod 初始化失败，导致游戏无法继续加载。\n你可以尝试禁用它，然后观察游戏是否还会崩溃。"
        case .stackKeyword:
            if values.count == 1 {
                return "你的游戏遇到了一些问题，PCL.Mac XE 找到了一个可疑的关键词：\(values[0])。\n\n如果你知道某个关键词对应的 Mod，那么有可能就是它引起的错误。"
            }
            return "你的游戏遇到了一些问题，PCL.Mac XE 找到了以下可疑的关键词：\n - \(values.joined(separator: "\n - "))\n\n如果你知道某个关键词对应的 Mod，那么有可能就是它引起的错误。"
        case .optifineWorld:
            return "你所使用的 OptiFine 可能导致了游戏出现问题。\n该问题只在特定 OptiFine 版本中出现，可以尝试更换 OptiFine 版本。"
        case .specificBlock:
            return "游戏似乎因为方块 \(values.first ?? "未知") 出现了问题。\n\n你可以创建一个新世界，观察游戏是否还会崩溃。"
        case .specificEntity:
            return "游戏似乎因为实体 \(values.first ?? "未知") 出现了问题。"
        case .textureTooLarge:
            return "你所使用的材质分辨率过高，或显卡配置不足，导致游戏无法继续运行。\n请尝试移除高清材质，或更新显卡驱动。"
        case .noLogs:
            return "你的游戏出现了一些问题，但 PCL.Mac XE 未能找到相关记录文件，因此无法进行分析。\n请点击“导出崩溃报告”把报告发给他人，而不是发送此窗口的截图。"
        case .java32Bit:
            return "你似乎正在使用 32 位 Java，或分配的内存超过了 Java 能处理的范围，导致游戏无法启动。\n请在实例设置中改用 64 位 Java，并检查分配的内存大小。"
        case .duplicateMod:
            if values.count >= 2 {
                return "你重复安装了多个相同的 Mod：\n - \(values.joined(separator: "\n - "))\n\n每个 Mod 只能出现一次，请删除重复的 Mod，然后再启动游戏。"
            }
            return "你可能重复安装了多个相同的 Mod，导致游戏出错。\n每个 Mod 只能出现一次，请删除重复的 Mod，然后再启动游戏。"
        case .incompatibleMods:
            if let message = values.first {
                return "你所安装的 Mod 不兼容：\n\(message)\n\n请根据上述信息进行对应处理。"
            }
            return "你所安装的 Mod 不兼容，Mod 加载器可能已经提供了错误信息，请查看错误报告。"
        case .optifineForge:
            return "由于 OptiFine 与当前版本的 Forge 不兼容，导致了游戏崩溃。\n\n请前往 OptiFine 官网查看它所兼容的 Forge 版本，并严格按照对应版本重新安装游戏。"
        case .fabricError:
            return "Fabric 提供了以下错误信息：\n\(values.first ?? "（无详细信息）")"
        case .fabricSolution:
            if !values.isEmpty {
                return "Fabric 提供了以下解决方案：\n - \(values.joined(separator: "\n - "))\n\n请根据上述信息进行对应处理。"
            }
            return "Fabric 可能已经提供了解决方案，请查看错误报告中的日志信息。"
        case .forgeError:
            return "Forge 提供了以下错误信息：\n\(values.first ?? "（无详细信息）")\n\n请根据上述信息进行对应处理。"
        case .oldForgeNewJava:
            return "由于低版本 Forge 与当前 Java 不兼容，导致了游戏崩溃。\n\n请尝试更新 Forge，或换用较低版本的 Java。"
        case .multipleForge:
            return "可能由于其他启动器修改了 Forge 版本，当前版本的文件存在异常，导致了游戏崩溃。\n请尝试重新全新安装 Forge。"
        case .tooManyMods:
            return "你所安装的 Mod 过多，超出了游戏的 ID 限制，导致了游戏崩溃。\n请尝试安装 JEID 等修复 Mod，或删除部分大型 Mod。"
        case .nightConfigBug:
            return "由于 Night Config 存在问题，导致了游戏崩溃。\n你可以尝试安装 Night Config Fixes 模组，这或许能解决此问题。"
        case .shadersModWithOptifine:
            return "无需同时安装 OptiFine 和 Shaders Mod，OptiFine 已经集成了 Shaders Mod 的功能。\n删除 Shaders Mod 后，游戏即可正常运行。"
        case .incompleteForge:
            return "由于安装的 Forge 文件丢失，导致游戏无法正常运行。\n请重新安装一次相同版本的 Forge。"
        case .modNeedsJava11:
            return "你所安装的部分 Mod 似乎需要使用 Java 11 启动。\n请在实例设置中改用 Java 11，然后再启动游戏。"
        case .missingDependency:
            if !values.isEmpty {
                return "由于未安装正确的前置 Mod，导致游戏退出。\n缺失的依赖项：\n - \(values.joined(separator: "\n - "))\n\n请根据上述信息进行对应处理。"
            }
            return "由于未安装正确的前置 Mod，导致游戏退出。\n请根据错误报告中的日志信息进行对应处理。"
        case .modResolution:
            return "Mod 解析失败，通常是因为缺少前置、Mod 版本不匹配，或 Mod 之间冲突。\n请查看错误报告中的详细依赖信息。"
        case .unknown:
            return "很抱歉，PCL.Mac XE 无法确定这次崩溃的具体原因。\n\n如果要寻求帮助，请点击“导出崩溃报告”，把报告文件发给他人，而不是发送这个窗口的照片或者截图。"
        }
    }

    // MARK: - 工具

    private func add(_ reason: CrashReason, _ additional: [String] = []) {
        var values = crashReasons[reason] ?? []
        for value in additional {
            let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty && !values.contains(cleaned) {
                values.append(cleaned)
            }
        }
        crashReasons[reason] = values
    }

    private func analyzeMixin(_ text: String) -> Bool {
        let isMixin = text.contains("Mixin prepare failed ")
            || text.contains("Mixin apply failed ")
            || text.contains("MixinApplyError")
            || text.contains("MixinTransformerError")
            || text.contains("mixin.injection.throwables.")
            || text.contains(".json] FAILED during )")
        guard isMixin else { return false }

        var names: [String] = []
        let fromMod = firstMatch(#"from mod ([^.\/ ]+)(?=\] from)"#, in: text)
        if !fromMod.isEmpty {
            names.append(cleanModName(fromMod))
        }
        if names.isEmpty {
            let forMod = firstMatch(#"for mod ([^.\/ ]+)(?= failed)"#, in: text)
            if !forMod.isEmpty {
                names.append(cleanModName(forMod))
            }
        }
        if names.isEmpty {
            let jsonNames = allMatches(#"(?<=^[^\t]+[ \[{(])([^ \[{(]+\.[^ ]+)(?=\.json)"#,
                                       in: text,
                                       options: [.caseInsensitive, .anchorsMatchLines])
            names.append(contentsOf: jsonNames.map {
                cleanModName($0.replacingOccurrences(of: "mixins", with: "mixin")
                    .replacingOccurrences(of: ".mixin", with: "")
                    .replacingOccurrences(of: "mixin.", with: ""))
            })
        }
        add(.modMixinFailed, names)
        return true
    }

    private func fabricSolutions(from text: String, marker: String) -> [String] {
        guard let range = text.range(of: marker) else { return [] }
        let tail = String(text[range.upperBound...])
        var result: [String] = []
        for line in tail.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") {
                result.append(String(trimmed.dropFirst(2)))
            } else if !trimmed.isEmpty && !result.isEmpty {
                break
            }
        }
        return result
    }

    private func missingDependencies(from text: String) -> [String] {
        guard let range = text.range(of: "Missing or unsupported mandatory dependencies:") else { return [] }
        let tail = String(text[range.upperBound...])
        var result: [String] = []
        for line in tail.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !result.isEmpty { break }
                continue
            }
            if line.hasPrefix("\t") || line.hasPrefix("  ") {
                result.append(trimmed)
            } else if !result.isEmpty {
                break
            }
        }
        return Array(Set(result)).sorted()
    }

    private func cleanModName(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "\r", with: "")
        if let range = value.range(of: ".jar", options: .caseInsensitive) {
            let end = value.index(range.upperBound, offsetBy: 0)
            let prefix = value[..<end]
            if let slash = prefix.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
                value = String(prefix[prefix.index(after: slash)...])
            } else {
                value = String(prefix)
            }
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func firstMatch(_ pattern: String, in text: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        allMatchGroups(pattern, in: text, options: options).first.flatMap { $0.count > 1 ? $0[1] : $0.first } ?? ""
    }

    private func allMatches(_ pattern: String, in text: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> [String] {
        allMatchGroups(pattern, in: text, options: options).compactMap { $0.count > 1 ? $0[1] : $0.first }
    }

    private func allMatchGroups(_ pattern: String, in text: String, options: NSRegularExpression.Options) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : nsText.substring(with: range)
            }
        }
    }

    private func between(_ start: String, _ end: String, in text: String) -> String {
        guard let startRange = text.range(of: start) else { return "" }
        let tail = text[startRange.upperBound...]
        guard let endRange = tail.range(of: end) else { return String(tail) }
        return String(tail[..<endRange.lowerBound])
    }
}
