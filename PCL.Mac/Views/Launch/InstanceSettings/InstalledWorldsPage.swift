//
//  InstalledWorldsPage.swift
//  PCL.Mac XE
//

import SwiftUI
import Core

/// 实例管理中的地图页面，展示实例 saves 目录下的地图并提供地图下载入口。
struct InstalledWorldsPage: View {
    @EnvironmentObject private var instanceManager: InstanceManager
    @State private var worlds: [World] = []
    @State private var loaded: Bool = false
    
    private let id: String
    private let loadingVM: MyLoadingViewModel = .init(text: "加载中")
    
    init(instanceManager: InstanceManager, id: String) {
        self.id = id
    }
    
    private var instance: MinecraftInstance? {
        instanceManager.currentRepository.instance(named: id)
    }
    
    var body: some View {
        CardContainer {
            MyCard(nil) {
                HStack(spacing: 12) {
                    MyButton("打开文件夹") {
                        guard let instance else { return }
                        let savesDirectory: URL = instance.url.appending(path: "saves")
                        try? FileManager.default.createDirectory(at: savesDirectory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(savesDirectory)
                    }
                    .frame(width: 110)
                    MyButton("下载地图", type: .highlight) {
                        openMapDownload()
                    }
                    .frame(width: 110)
                    Spacer(minLength: 0)
                }
                .frame(height: 40)
            }
            .cardIndex(1)
            
            if !loaded {
                MyLoading(viewModel: loadingVM)
                    .cardIndex(2)
            } else if worlds.isEmpty {
                MyCard(nil) {
                    VStack(spacing: 8) {
                        MyText("这个实例还没有任何地图", size: 17, color: .colorGray2)
                        MyText("点击上方的“下载地图”，为这个实例下载一张地图吧！", color: .colorGray3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                }
                .cardIndex(2)
            } else {
                MyCard(nil) {
                    VStack(spacing: 0) {
                        ForEach(worlds) { world in
                            WorldListItem(world: world)
                        }
                    }
                }
                .cardIndex(2)
            }
        }
        .task(id: id) {
            loadingVM.reset()
            reload()
        }
    }
    
    private func reload() {
        guard let instance else {
            worlds = []
            loaded = true
            return
        }
        let savesDirectory: URL = instance.url.appending(path: "saves")
        let urls: [URL] = (try? FileManager.default.contentsOfDirectory(
            at: savesDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]
        )) ?? []
        worlds = urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let modified: Date? = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return World(name: url.lastPathComponent, url: url, modified: modified)
        }
        .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        loaded = true
    }
    
    private func openMapDownload() {
        guard let instance else { return }
        ResourcesSearchViewModel.shared(for: .world).installTarget = .init(id: instance.id, name: instance.name)
        AppRouter.shared.setDownloadPage(.worldDownload)
    }
    
    private struct World: Identifiable {
        let id: UUID = .init()
        let name: String
        let url: URL
        let modified: Date?
    }
    
    private struct WorldListItem: View {
        private let world: World
        
        init(world: World) {
            self.world = world
        }
        
        var body: some View {
            MyListItem { hovered in
                HStack(spacing: 10) {
                    Image(systemName: "map")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .foregroundStyle(Color.color3)
                    VStack(alignment: .leading, spacing: 2) {
                        MyText(world.name, size: 15)
                        MyText("最后修改：\(world.modified.map(Self.dateFormatter.string(from:)) ?? "未知")", size: 12, color: .colorGray3)
                    }
                    Spacer(minLength: 0)
                    if hovered {
                        ListItemButton(.resource(.btnOpen)) {
                            NSWorkspace.shared.open(world.url)
                        }
                        .padding(.trailing, 6)
                    }
                }
            }
            .onTapGesture {
                NSWorkspace.shared.open(world.url)
            }
        }
        
        private static let dateFormatter: DateFormatter = {
            let formatter: DateFormatter = .init()
            formatter.dateFormat = "yyyy/MM/dd HH:mm"
            return formatter
        }()
    }
}
