//
//  FavoritesManager.swift
//  PCL.Mac XE
//

import Foundation
import Combine
import Core

/// 管理下载页收藏夹中的资源。
@MainActor
final class FavoritesManager: ObservableObject {
    public static let shared: FavoritesManager = .init()
    
    @Published public private(set) var items: [ProjectListItemModel] = []
    
    private let fileURL: URL = URLConstants.applicationSupportURL.appending(path: "favorites.json")
    
    private init() {
        load()
    }
    
    public func isFavorite(_ project: ProjectListItemModel) -> Bool {
        items.contains { $0.id == project.id }
    }
    
    public func toggle(_ project: ProjectListItemModel) {
        if isFavorite(project) {
            items.removeAll { $0.id == project.id }
        } else {
            items.append(project)
        }
        save()
    }
    
    public func remove(_ project: ProjectListItemModel) {
        items.removeAll { $0.id == project.id }
        save()
    }
    
    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ProjectListItemModel].self, from: data) else {
            return
        }
        items = decoded
    }
    
    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data: Data = try JSONEncoder().encode(items)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            err("保存收藏夹失败：\(error.localizedDescription)")
        }
    }
}
