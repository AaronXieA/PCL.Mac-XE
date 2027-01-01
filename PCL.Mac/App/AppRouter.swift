//
//  AppRouter.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2025/11/9.
//

import SwiftUI
import Core

enum AppRoute: Identifiable, Hashable, Equatable {
    // 根页面
    case launch, download, multiplayer, settings, more, tasks
    
    // 启动页面的子页面
    case instanceList(repositoryId: UUID), instanceSettings(id: String)
    
    // 实例设置页面的子页面
    case instanceConfig(id: String), installedResources(id: String, type: ResourceType)
    
    // 下载页面的子页面
    case minecraftDownload, minecraftInstallOptions(version: VersionManifest.Version), modDownload, resourcepackDownload, shaderpackDownload, modpackDownload, worldDownload, favorites
    case projectInstall(project: ProjectListItemModel, target: InstallTarget, filterVersion: String?, filterLoader: ModLoader?)
    
    // 联机页面的子页面
    case multiplayerSub, multiplayerSettings
    
    // 设置页面的子页面
    case launcherSettings, javaSettings, otherSettings
    
    // 更多页面的子页面
    case about, toolbox
    
    var id: String { stringValue }
    
    var stringValue: String {
        switch self {
        default: String(describing: self)
        }
    }
}

@MainActor
class AppRouter: ObservableObject {
    static let shared: AppRouter = .init()
    private static let rootRoutes: [AppRoute] = [.launch, .download, .multiplayer, .settings, .more]
    
    @Published private(set) var path: [AppRoute] = [.launch]
    
    /// 当前子页面的标题
    var title: String {
        switch last {
        case .tasks: "任务列表"
        case .instanceList: "实例列表"
        case .instanceSettings(let id), .instanceConfig(let id), .installedResources(let id, _): "实例设置 - \(id)"
        case .minecraftInstallOptions(let version): "游戏安装 - \(version.id)"
        case .projectInstall(let project, _, _, _): "资源下载 - \(project.title)"
        default: "错误：当前页面（\(last)）没有标题，请报告此问题！"
        }
    }
    
    /// 当前页面是不是子页面（需要显示返回键和标题，隐藏导航按钮）
    var isSubPage: Bool {
        switch last {
        case .tasks: true
        case .instanceList: true
        case .instanceSettings, .instanceConfig, .installedResources: true
        case .minecraftInstallOptions: true
        case .projectInstall: true
        default: false
        }
    }
    
    var last: AppRoute { path[path.count - 1] }
    var root: AppRoute { path[0] }
    
    func setRoot(_ newRoot: AppRoute) {
        path = [newRoot]
        // 各根页面的默认子页面
        if newRoot == .download { append(.minecraftDownload) }
        if newRoot == .multiplayer { append(.multiplayerSub) }
        if newRoot == .settings { append(.launcherSettings) }
        if newRoot == .more { append(.about) }
    }
    
    func append(_ route: AppRoute) {
        path.append(route)
        if case .instanceSettings(let id) = route { append(.instanceConfig(id: id)) }
    }
    
    /// 直接切换到下载页面的指定子页面。
    func setDownloadPage(_ route: AppRoute) {
        path = [.download, route]
    }
    
    func removeLast() {
        if path.count > 1 {
            path.removeLast()
            if case .instanceSettings = last { removeLast() }
        }
    }
    
    private init() {}
}

struct AppRouterView: View {
    @ObservedObject private var router: AppRouter = .shared
    @EnvironmentObject private var instanceManager: InstanceManager
    
    var body: some View {
        switch router.last {
        case .launch:
            LaunchPage()
        case .minecraftDownload:
            MinecraftDownloadPage()
        case .minecraftInstallOptions(let version):
            MinecraftInstallOptionsPage(instanceManager: instanceManager, version: version)
        case .modDownload:
            ResourcesSearchPage(type: .mod)
        case .resourcepackDownload:
            ResourcesSearchPage(type: .resourcepack)
        case .shaderpackDownload:
            ResourcesSearchPage(type: .shader)
        case .modpackDownload:
            ResourcesSearchPage(type: .modpack)
        case .worldDownload:
            ResourcesSearchPage(type: .world)
        case .favorites:
            FavoritesPage()
        case .projectInstall(let project, let target, let filterVersion, let filterLoader):
            ResourceInstallPage(
                instanceManager: instanceManager,
                project: project,
                target: target,
                filterVersion: filterVersion,
                filterLoader: filterLoader
            )
            .id("\(project.id)-\(target.name)-\(filterVersion ?? "")-\(filterLoader?.rawValue ?? "")")
        case .tasks:
            TasksPage()
        case .instanceList(let repositoryId):
            InstanceListPage(instanceManager: instanceManager, repositoryId: repositoryId)
                .id(repositoryId)
        case .multiplayerSub:
            MultiplayerPage()
        case .multiplayerSettings:
            MultiplayerSettingsPage()
        case .launcherSettings:
            LauncherSettingsPage()
        case .javaSettings:
            JavaSettingsPage()
        case .otherSettings:
            OtherSettingsPage()
        case .about:
            AboutPage()
        case .toolbox:
            ToolboxPage()
        case .instanceConfig(let id):
            InstanceConfigPage(instanceManager: instanceManager, id: id)
        case .installedResources(let id, let type):
            if type == .world {
                InstalledWorldsPage(instanceManager: instanceManager, id: id)
                    .id(router.last)
            } else {
                InstalledResourcesPage(instanceManager: instanceManager, id: id, type: type)
                    .id(router.last)
            }
        default:
            Spacer()
        }
    }
}

struct AppSidebarView: View {
    @EnvironmentObject private var instanceManager: InstanceManager
    @ObservedObject private var router: AppRouter = .shared
    @ObservedObject private var backgroundManager: BackgroundManager = .shared
    @State private var width: CGFloat = 0
    /// 各导航项在侧边栏坐标系中的位置，供选中提示条跨分组滑动。
    @State private var itemFrames: [AppRoute: CGRect] = [:]
    
    init() {}
    
    var sidebar: any Sidebar {
        switch router.last {
        case .launch: LaunchSidebar(instanceManager: instanceManager)
        case .instanceList: InstanceListSidebar(instanceManager: instanceManager)
        case .instanceSettings(let id), .instanceConfig(let id), .installedResources(let id, _): InstanceSettingsSidebar(id: id)
        case .minecraftDownload, .modDownload, .resourcepackDownload, .shaderpackDownload, .modpackDownload, .worldDownload, .favorites: DownloadSidebar()
        case .multiplayer, .multiplayerSub, .multiplayerSettings: MultiplayerSidebar()
        case .settings, .launcherSettings, .javaSettings, .otherSettings: SettingsSidebar()
        case .more, .about, .toolbox: MoreSidebar()
        case .tasks: TasksSidebar()
        default: EmptySidebar()
        }
    }
    
    /// 当前侧边栏的类型标识，切换时重新播放逐项入场动画。
    private var identity: String {
        switch router.last {
        case .tasks: "tasks"
        case .instanceList: "instance-list"
        case .instanceSettings, .instanceConfig, .installedResources: "instance-settings"
        case .minecraftDownload, .modDownload, .resourcepackDownload, .shaderpackDownload, .modpackDownload, .worldDownload, .favorites: "download"
        case .multiplayer, .multiplayerSub, .multiplayerSettings: "multiplayer"
        case .settings, .launcherSettings, .javaSettings, .otherSettings: "settings"
        case .more, .about, .toolbox: "more"
        default: "launch"
        }
    }
    
    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(backgroundManager.image != nil ? Color.colorBg1 : .white)
                .frame(width: width)
                .shadow(radius: 2)
                .zIndex(10)
            
            AnyView(sidebar)
                .frame(width: sidebar.width)
                .id(identity)
                .transition(.opacity)
                .zIndex(11)
        }
        .overlay(alignment: .topLeading) {
            if let frame = itemFrames[router.last] {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.color3)
                    .frame(width: 4, height: 24)
                    .offset(x: frame.minX, y: frame.minY + (frame.height - 24) / 2)
                    .animation(PCLAnimation.fluentEaseOut(0.22), value: frame.minY)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "sidebar")
        .onPreferenceChange(SidebarItemFrameKey.self) { frames in
            if frames != itemFrames {
                itemFrames = frames
            }
        }
        .animation(PCLAnimation.fluentEaseOut(0.12), value: identity)
        .onAppear {
            width = sidebar.width
        }
        .onChange(of: sidebar.width) { newWidth in
            withAnimation(.spring(response: 0.16, dampingFraction: 1.0)) {
                width = newWidth
            }
        }
        .onChange(of: identity) { _ in
            // 清除上一侧边栏残留的位置信息，避免提示条定位到旧页面。
            itemFrames = [:]
            withAnimation(.spring(response: 0.16, dampingFraction: 1.0)) {
                width = sidebar.width
            }
        }
    }
}
