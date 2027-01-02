//
//  TerracottaManager.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2027/1/2.
//

import Foundation
import AppKit
import Core
import SwiftScaffolding
import Combine

struct TerracottaProfile: Identifiable, Equatable {
    let name: String
    let machineId: String
    let vendor: String
    let kind: String
    
    var id: String { machineId.isEmpty ? name : machineId }
    var isHost: Bool { kind.uppercased() == "HOST" }
    var kindName: String { isHost ? "房主" : "成员" }
}

enum TerracottaState: Equatable {
    case unavailable
    case waiting
    case hostScanning(ports: [UInt16])
    case hostStarting(room: String)
    case hostOk(room: String, profiles: [TerracottaProfile])
    case guestConnecting(room: String)
    case guestStarting(room: String, difficulty: String)
    case guestOk(room: String, address: String, latency: Int, connectionType: String, profiles: [TerracottaProfile])
    case exception(type: Int)
    case error(String)
}

@MainActor
final class TerracottaManager: ObservableObject {
    public static let shared: TerracottaManager = .init()
    
    @Published public private(set) var state: TerracottaState = .unavailable
    
    private var process: Process?
    private var logHandle: FileHandle?
    private var ownsDaemon: Bool = false
    private var port: UInt16?
    private var pollTask: Task<Void, Never>?
    private var isShuttingDown: Bool = false
    
    private var helperURL: URL? {
        Bundle.main.resourceURL?.appending(path: "terracotta-exe")
    }
    
    private var lockURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "terracotta/terracotta.lock")
    }
    
    private var logURL: URL {
        URLConstants.logsDirectoryURL.appending(path: "terracotta.log")
    }
    
    private init() {}
    
    // MARK: - 轮询
    
    public func startPolling() {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    try await self.ensureDaemon()
                    try await self.refreshState()
                } catch {
                    if self.port == nil {
                        self.state = .error("无法连接陶瓦联机服务：\(error.localizedDescription)")
                    }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }
    
    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
    
    public func refreshState() async throws {
        let data: Data = try await request(path: "/state")
        let newState: TerracottaState = try parseState(data)
        if newState != state {
            // 保留错误提示，等待用户手动关闭，避免刚显示就被轮询覆盖
            if case .error = state, case .waiting = newState { return }
            setState(newState)
        }
    }
    
    public func dismissError() {
        if case .error = state {
            state = .waiting
        }
    }
    
    // MARK: - 操作
    
    /// 仅探测局域网世界，不自动创建大厅。
    public func startScanning() async {
        do {
            state = .waiting
            try await ensureDaemon()
            _ = try await request(path: "/state/scanning-only")
            try await refreshState()
        } catch {
            state = .error("探测局域网世界失败：\(error.localizedDescription)")
        }
    }
    
    /// 停止当前探测或大厅状态并重新探测局域网世界。
    public func refreshScanning() async {
        await cancel()
        await startScanning()
    }
    
    /// 使用指定端口创建大厅。
    public func startHosting(port: UInt16, player: String) async {
        do {
            state = .waiting
            try await ensureDaemon()
            _ = try await request(path: "/state/hosting", query: [
                .init(name: "port", value: String(port)),
                .init(name: "player", value: player)
            ])
            try await refreshState()
        } catch {
            state = .error("创建大厅失败：\(error.localizedDescription)")
        }
    }
    
    public func join(room: String, player: String) async {
        let code: String = room.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard RoomCode.isValid(code: code) else {
            state = .error("大厅编号格式不正确，正确的格式类似于 U/XXXX-XXXX-XXXX-XXXX。")
            return
        }
        do {
            state = .waiting
            try await ensureDaemon()
            // 加入前先退出探测状态，否则后台会拒绝加入请求
            _ = try? await request(path: "/state/ide")
            _ = try await request(path: "/state/guesting", query: [
                .init(name: "room", value: code),
                .init(name: "player", value: player)
            ])
            try await refreshState()
        } catch {
            state = .error("加入大厅失败：\(error.localizedDescription)")
        }
    }
    
    public func cancel() async {
        do {
            state = .waiting
            try await ensureDaemon()
            _ = try await request(path: "/state/ide")
            try await refreshState()
        } catch {
            state = .error("关闭房间失败：\(error.localizedDescription)")
        }
    }
    
    /// 应用退出时调用，停止由本应用拉起的陶瓦后台进程。
    public func shutdown() {
        isShuttingDown = true
        stopPolling()
        if ownsDaemon {
            process?.terminationHandler = nil
            process?.terminate()
            process = nil
            ownsDaemon = false
        }
        try? logHandle?.close()
        logHandle = nil
        port = nil
    }
    
    // MARK: - 后台进程
    
    private func ensureDaemon() async throws {
        if let port, await isDaemonAlive(port: port) {
            return
        }
        if let existing: UInt16 = readPortFromLock(), await isDaemonAlive(port: existing) {
            port = existing
            return
        }
        guard let helperURL, FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw SimpleError("找不到陶瓦联机组件 terracotta-exe，请重新安装应用。")
        }
        // 清理可能残留的锁文件
        try? FileManager.default.removeItem(at: lockURL)
        try launchDaemon(at: helperURL)
        
        let deadline: Date = .now.addingTimeInterval(15)
        while Date() < deadline {
            if let newPort: UInt16 = readPortFromLock(), await isDaemonAlive(port: newPort) {
                port = newPort
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        throw SimpleError("陶瓦联机服务启动超时。")
    }
    
    private func launchDaemon(at helperURL: URL) throws {
        let fileManager: FileManager = .default
        try fileManager.createDirectory(at: URLConstants.logsDirectoryURL, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: logURL.path) {
            try? fileManager.removeItem(at: logURL)
        }
        fileManager.createFile(atPath: logURL.path, contents: nil)
        let handle: FileHandle = try FileHandle(forWritingTo: logURL)
        
        let process: Process = .init()
        process.executableURL = helperURL
        process.arguments = ["--daemon"]
        process.currentDirectoryURL = fileManager.homeDirectoryForCurrentUser
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                self?.handleDaemonExit(proc)
            }
        }
        try process.run()
        self.process = process
        self.logHandle = handle
        self.ownsDaemon = true
    }
    
    private func handleDaemonExit(_ proc: Process) {
        guard ownsDaemon, process === proc else { return }
        ownsDaemon = false
        process = nil
        port = nil
        try? logHandle?.close()
        logHandle = nil
        if !isShuttingDown {
            log("陶瓦联机服务已退出（退出码 \(proc.terminationStatus)），稍后将自动尝试重连")
        }
    }
    
    private func readPortFromLock() -> UInt16? {
        guard let data: Data = try? Data(contentsOf: lockURL), data.count >= 2 else {
            return nil
        }
        let value: UInt16 = (UInt16(data[0]) << 8) | UInt16(data[1])
        return value == 0 ? nil : value
    }
    
    private func isDaemonAlive(port: UInt16) async -> Bool {
        guard let url: URL = url(port: port, path: "/meta", query: []) else { return false }
        var request: URLRequest = .init(url: url)
        request.timeoutInterval = 1.5
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
    
    // MARK: - HTTP 与状态解析
    
    private func request(path: String, query: [URLQueryItem] = []) async throws -> Data {
        guard let port else {
            throw SimpleError("陶瓦联机服务尚未启动。")
        }
        guard let url: URL = url(port: port, path: path, query: query) else {
            throw SimpleError("无效的请求地址。")
        }
        var request: URLRequest = .init(url: url)
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http: HTTPURLResponse = response as? HTTPURLResponse else {
            throw SimpleError("陶瓦联机服务没有响应。")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SimpleError("陶瓦联机服务返回错误（\(http.statusCode)）。")
        }
        return data
    }
    
    private func url(port: UInt16, path: String, query: [URLQueryItem]) -> URL? {
        var components: URLComponents = .init()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
        }
        return components.url
    }
    
    private func parseState(_ data: Data) throws -> TerracottaState {
        guard let object: [String: Any] = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state: String = object["state"] as? String else {
            throw SimpleError("无法解析陶瓦联机状态。")
        }
        switch state {
        case "waiting":
            return .waiting
        case "host-scanning":
            let ports: [UInt16] = (object["avaliable_mc_ports"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.uint16Value }
            return .hostScanning(ports: ports)
        case "host-starting":
            return .hostStarting(room: object["room"] as? String ?? "")
        case "host-ok":
            return .hostOk(
                room: object["room"] as? String ?? "",
                profiles: decodeProfiles(object["profiles"])
            )
        case "guest-connecting":
            return .guestConnecting(room: object["room"] as? String ?? "")
        case "guest-starting":
            return .guestStarting(
                room: object["room"] as? String ?? "",
                difficulty: object["difficulty"] as? String ?? "UNKNOWN"
            )
        case "guest-ok":
            return .guestOk(
                room: object["room"] as? String ?? "",
                address: object["url"] as? String ?? "127.0.0.1",
                latency: (object["latency"] as? NSNumber)?.intValue ?? 0,
                connectionType: object["connection_type"] as? String ?? "",
                profiles: decodeProfiles(object["profiles"])
            )
        case "exception":
            return .exception(type: (object["type"] as? NSNumber)?.intValue ?? -1)
        default:
            return .waiting
        }
    }
    
    private func decodeProfiles(_ value: Any?) -> [TerracottaProfile] {
        guard let array: [[String: Any]] = value as? [[String: Any]] else { return [] }
        return array.compactMap { item in
            guard let name: String = item["name"] as? String else { return nil }
            return .init(
                name: name,
                machineId: item["machine_id"] as? String ?? "",
                vendor: item["vendor"] as? String ?? "",
                kind: item["kind"] as? String ?? "GUEST"
            )
        }
    }
    
    private func setState(_ newState: TerracottaState) {
        state = newState
        switch newState {
        case .hostOk(let room, _):
            copyToPasteboard(room)
            hint("大厅已创建，大厅编号已复制！", type: .finish)
        case .guestOk(_, let address, _, _, _):
            let connectAddress: String = address.contains(":") ? address : "\(address):25565"
            copyToPasteboard(connectAddress)
            hint("已加入大厅，连接地址已复制！", type: .finish)
        default:
            break
        }
    }
    
    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
