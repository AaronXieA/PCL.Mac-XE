//
//  MultiplayerPage.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2026/1/15.
//

import SwiftUI
import Core
import SwiftScaffolding

private struct PortOption: Hashable, CustomStringConvertible {
    let port: UInt16
    
    var description: String {
        "已探测到局域网世界（端口 \(port)）"
    }
}

struct MultiplayerPage: View {
    @ObservedObject private var manager: TerracottaManager = .shared
    @ObservedObject private var launchManager: MinecraftLaunchManager = .shared
    @State private var roomCodeInput: String = ""
    @State private var selectedPort: PortOption = .init(port: 0)
    @State private var manualPort: UInt16?
    
    var body: some View {
        CardContainer {
            content
        }
        .task {
            manager.startPolling()
            if launchManager.isRunning, case .waiting = manager.state {
                await manager.startScanning()
            }
            syncSelectedPort()
        }
        .onChange(of: manager.state) { _ in
            syncSelectedPort()
        }
        .onChange(of: launchManager.isRunning) { running in
            manualPort = nil
            selectedPort = .init(port: 0)
            if running {
                if case .waiting = manager.state {
                    Task { await manager.startScanning() }
                }
            } else if case .hostScanning = manager.state {
                Task { await manager.cancel() }
            }
        }
        .onDisappear {
            manager.stopPolling()
            if case .hostScanning = manager.state {
                Task { await manager.cancel() }
            }
        }
    }
    
    @ViewBuilder
    private var content: some View {
        switch manager.state {
        case .unavailable, .waiting, .hostScanning:
            lobbyView
        case .hostStarting(let room):
            loadingView(title: "正在创建大厅", detail: "大厅编号：\(room)\n正在建立联机网络，请稍候……")
        case .guestConnecting(let room), .guestStarting(let room, _):
            loadingView(title: "正在加入大厅", detail: "大厅编号：\(room)\n正在连接房主，请稍候……")
        case .hostOk(let room, let profiles):
            hostReadyView(room: room, profiles: profiles)
        case .guestOk(let room, let address, let latency, let connectionType, let profiles):
            guestReadyView(room: room, address: address, latency: latency, connectionType: connectionType, profiles: profiles)
        case .exception(let type):
            exceptionView(type)
        case .error(let message):
            errorView(message)
        }
    }
    
    private var playerName: String {
        let name: String = AccountViewModel().currentAccount?.profile.name ?? "PCL.Mac XE"
        return name.isEmpty ? "PCL.Mac XE" : name
    }
    
    private var detectedPorts: [UInt16] {
        if case .hostScanning(let ports) = manager.state {
            return ports
        }
        return []
    }
    
    private var portOptions: [PortOption] {
        var options: [PortOption] = detectedPorts.map(PortOption.init(port:))
        if let manualPort, !options.contains(where: { $0.port == manualPort }) {
            options.insert(.init(port: manualPort), at: 0)
        }
        return options
    }
    
    private var canCreateLobby: Bool {
        launchManager.isRunning && selectedPort.port != 0
    }
    
    private func syncSelectedPort() {
        let options: [PortOption] = portOptions
        if options.isEmpty {
            selectedPort = .init(port: 0)
        } else if !options.contains(selectedPort) {
            selectedPort = options[0]
        }
    }
    
    // MARK: - 大厅主页
    
    private var lobbyView: some View {
        VStack(spacing: 20) {
            MyTip(text: "提示：联机效果受网络环境影响较大，如果一直连接不上，可以换网络更好的玩家来创建大厅。", theme: .blue)
            joinCard
            createCard
        }
    }
    
    private var joinCard: some View {
        MyCard("加入大厅", foldable: false) {
            VStack(alignment: .leading, spacing: 10) {
                MyText("1、在下方输入好友发给你的大厅编号，然后点击“加入”。")
                MyText("2、启动游戏后进入“多人游戏”，在局域网大厅里就能看到并进入房间。")
                HStack(spacing: 8) {
                    MyTextField(text: $roomCodeInput, placeholder: "大厅编号格式类似于 U/XXXX-XXXX-XXXX-XXXX")
                        .frame(maxWidth: .infinity)
                    MyButton("清除") {
                        roomCodeInput = ""
                    }
                    .frame(width: 64, height: 26)
                    MyButton("粘贴") {
                        if let string: String = NSPasteboard.general.string(forType: .string) {
                            roomCodeInput = string.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .frame(width: 64, height: 26)
                    MyButton("加入", type: .highlight) {
                        joinLobby()
                    }
                    .frame(width: 64, height: 26)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    
    private var createCard: some View {
        MyCard("创建大厅", foldable: false) {
            VStack(alignment: .leading, spacing: 10) {
                MyText("1、进入存档后，在游戏菜单中点击“对局域网开放”。")
                MyText("2、等下方探测到局域网世界后，点击“创建”。")
                MyText("3、创建成功后把大厅编号发给好友即可。")
                HStack(spacing: 8) {
                    Group {
                        if !launchManager.isRunning {
                            statusBox("请先启动一个实例！")
                        } else if portOptions.isEmpty {
                            statusBox("正在探测局域网世界，请先在游戏里对局域网开放……")
                        } else {
                            MySelect($selectedPort, entries: portOptions)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    MyButton("手动输入") {
                        manualInputPort()
                    }
                    .frame(width: 82, height: 26)
                    MyButton("刷新") {
                        refreshScanning()
                    }
                    .frame(width: 64, height: 26)
                    MyButton("创建", type: .highlight, disabled: !canCreateLobby) {
                        createLobby()
                    }
                    .frame(width: 64, height: 26)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    
    private func statusBox(_ text: String) -> some View {
        HStack {
            MyText(text, color: .colorGray3)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(Color.white.opacity(0.5))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color.color5, lineWidth: 1.5, antialiased: false)
        )
    }
    
    // MARK: - 大厅操作
    
    private func joinLobby() {
        let code: String = roomCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard RoomCode.isValid(code: code) else {
            hint("大厅编号格式不正确！", type: .critical)
            return
        }
        roomCodeInput = code
        Task {
            await manager.join(room: code, player: playerName)
        }
    }
    
    private func createLobby() {
        guard launchManager.isRunning else {
            hint("请先启动一个实例！", type: .critical)
            return
        }
        let port: UInt16 = selectedPort.port
        guard port != 0 else { return }
        Task {
            await manager.startHosting(port: port, player: playerName)
        }
    }
    
    private func refreshScanning() {
        manualPort = nil
        selectedPort = .init(port: 0)
        Task {
            await manager.refreshScanning()
        }
    }
    
    private func manualInputPort() {
        Task {
            guard let text: String = await MessageBoxManager.shared.showInputAsync(
                title: "手动输入端口",
                placeholder: "请输入局域网端口，例如 25565"
            ) else { return }
            guard let port: UInt16 = .init(text.trimmingCharacters(in: .whitespacesAndNewlines)), port != 0 else {
                hint("端口格式不正确！", type: .critical)
                return
            }
            manualPort = port
            selectedPort = .init(port: port)
        }
    }
    
    // MARK: - 联机界面
    
    private func hostReadyView(room: String, profiles: [TerracottaProfile]) -> some View {
        VStack(spacing: 20) {
            MyCard("大厅已创建", foldable: false) {
                VStack(alignment: .leading, spacing: 8) {
                    MyText("大厅编号：\(room)（已自动复制）")
                    MyText("把大厅编号发给好友，对方在“加入大厅”里输入就能进来。", color: .colorGray3)
                    HStack {
                        MyButton("复制编号", type: .highlight) {
                            copyToPasteboard(room)
                        }
                        .frame(width: 130, height: 26)
                        MyButton("关闭大厅", type: .red) {
                            Task {
                                if profiles.count > 1 {
                                    if await MessageBoxManager.shared.showTextAsync(
                                        title: "警告",
                                        content: "你确定要关闭大厅吗？\n其他玩家会被断开连接！",
                                        level: .error,
                                        .yes(type: .red),
                                        .no()
                                    ) != 1 { return }
                                }
                                await manager.cancel()
                            }
                        }
                        .frame(width: 120, height: 26)
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            playerListView(profiles)
        }
    }
    
    private func guestReadyView(room: String, address: String, latency: Int, connectionType: String, profiles: [TerracottaProfile]) -> some View {
        let connectAddress: String = address.contains(":") ? address : "\(address):25565"
        return VStack(spacing: 20) {
            MyCard("已加入大厅", foldable: false) {
                VStack(alignment: .leading, spacing: 8) {
                    MyText("本地地址：\(connectAddress)（已自动复制）")
                    MyText("启动游戏后进入“多人游戏”，在局域网大厅中直接进入；也可以选择“直接连接”并输入这个地址。", color: .colorGray3)
                    if latency > 0 || !connectionType.isEmpty {
                        let typeName: String = connectionTypeName(connectionType)
                        MyText(
                            "延迟：\(latency > 0 ? "\(latency) ms" : "未知")" + (typeName.isEmpty ? "" : "，连接方式：\(typeName)"),
                            color: .colorGray3
                        )
                    }
                    HStack {
                        MyButton("复制地址", type: .highlight) {
                            copyToPasteboard(connectAddress)
                        }
                        .frame(width: 130, height: 26)
                        MyButton("退出大厅", type: .red) {
                            Task { await manager.cancel() }
                        }
                        .frame(width: 120, height: 26)
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            playerListView(profiles)
        }
    }
    
    private func loadingView(title: String, detail: String) -> some View {
        MyCard(title, foldable: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    MyText(detail)
                }
                HStack {
                    MyButton("取消", type: .red) {
                        Task { await manager.cancel() }
                    }
                    .frame(width: 120, height: 26)
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    
    private func playerListView(_ profiles: [TerracottaProfile]) -> some View {
        MyCard("玩家列表（\(profiles.count)）", foldable: false) {
            LazyVStack(spacing: 0) {
                if profiles.isEmpty {
                    MyText("暂无玩家信息", color: .colorGray3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    ForEach(profiles) { profile in
                        MyListItem(.init(
                            name: profile.name,
                            description: "[\(profile.kindName)] \(profile.vendor)"
                        ))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
    
    private func exceptionView(_ type: Int) -> some View {
        MyCard("联机出错", foldable: false) {
            VStack(alignment: .leading, spacing: 12) {
                MyTip(text: exceptionMessage(type), theme: .red)
                HStack {
                    MyButton("返回") {
                        Task { await manager.cancel() }
                    }
                    .frame(width: 120, height: 26)
                    Spacer()
                }
            }
        }
    }
    
    private func errorView(_ message: String) -> some View {
        MyCard("联机出错", foldable: false) {
            VStack(alignment: .leading, spacing: 12) {
                MyTip(text: message, theme: .red)
                HStack {
                    MyButton("返回") {
                        manager.dismissError()
                        Task { await manager.cancel() }
                    }
                    .frame(width: 120, height: 26)
                    Spacer()
                }
            }
        }
    }
    
    // MARK: - 辅助
    
    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        hint("复制成功！", type: .finish)
    }
    
    private func connectionTypeName(_ type: String) -> String {
        switch type.uppercased() {
        case "LOCAL": "本地"
        case "P2P": "P2P"
        case "RELAY": "中继"
        default: ""
        }
    }
    
    private func exceptionMessage(_ type: Int) -> String {
        switch type {
        case 0: "无法连接到房主，请检查房主是否仍在房间中，或尝试更换网络。"
        case 1: "与房主的连接被重置，请重试。"
        case 2: "加入方联机组件发生崩溃，请重试。"
        case 3: "房主联机组件发生崩溃，请重试。"
        case 4: "与游戏服务器的连接中断，可能已经退出了存档或关闭了局域网世界。"
        case 5: "联机中心返回了异常响应。"
        default: "发生未知错误，请重试。"
        }
    }
}
