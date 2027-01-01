//
//  FavoritesPage.swift
//  PCL.Mac XE
//

import SwiftUI
import Core

struct FavoritesPage: View {
    @ObservedObject private var favorites: FavoritesManager = .shared
    
    var body: some View {
        CardContainer {
            MyCard(nil) {
                HStack(spacing: 10) {
                    MyText("收藏夹", size: 19, color: .color3)
                    MyText("共 \(favorites.items.count) 项", color: .colorGray2)
                    Spacer(minLength: 0)
                }
                .frame(height: 30)
            }
            
            if favorites.items.isEmpty {
                MyCard(nil) {
                    VStack(spacing: 8) {
                        MyText("收藏夹里还没有内容", size: 17, color: .colorGray2)
                        MyText("在资源详情页点击“收藏”，即可把喜欢的模组、资源包、光影包、地图等加入收藏夹。", color: .colorGray3)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                }
                .cardIndex(1)
            } else {
                MyCard(nil) {
                    VStack(spacing: 0) {
                        ForEach(favorites.items) { project in
                            FavoriteRow(project: project)
                        }
                    }
                }
                .cardIndex(1)
            }
        }
    }
}

private struct FavoriteRow: View {
    @ObservedObject private var favorites: FavoritesManager = .shared
    private let project: ProjectListItemModel
    @State private var hovered: Bool = false
    
    init(project: ProjectListItemModel) {
        self.project = project
    }
    
    var body: some View {
        HStack(spacing: 4) {
            ProjectListItemView(project: project)
                .contentShape(Rectangle())
                .onTapGesture {
                    AppRouter.shared.append(.projectInstall(
                        project: project,
                        target: .current,
                        filterVersion: nil,
                        filterLoader: nil
                    ))
                }
            if hovered {
                ListItemButton(.system("trash"), scale: 0.9) {
                    favorites.remove(project)
                    hint("已从收藏夹移除 \(project.title)。", type: .finish)
                }
                .padding(.trailing, 12)
                .help("取消收藏")
            }
        }
        .onHover { hovered = $0 }
    }
}
