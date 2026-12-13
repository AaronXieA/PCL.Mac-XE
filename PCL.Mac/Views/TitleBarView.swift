//
//  TitleBarView.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2025/11/10.
//

import SwiftUI
import Core

struct TitleBarView: View {
    @ObservedObject private var router: AppRouter = .shared
    
    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(.blue)
            Group {
                if router.isSubPage {
                    HStack {
                        WindowButton(.btnBack) {
                            router.removeLast()
                        }
                        MyText(router.title, size: 16, color: .white)
                    }
                    .transition(.opacity)
                } else {
                    rootNavigation
                        .transition(.opacity)
                }
            }
            .padding(.leading, 65)
        }
        .frame(height: 48)
        .animation(PCLAnimation.fluentEaseOut(0.2), value: router.isSubPage)
    }
    
    private var rootNavigation: some View {
        ZStack(alignment: .leading) {
            HStack {
                Image(.iconTitleLogo)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .frame(height: 19)
                MyTag("XE", labelColor: .color2)
                
                if Metadata.debugMode {
                    MyTag("Debug", backgroundColor: Color(0x9BF00B))
                }
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                PageTabBar()
                Spacer(minLength: 0)
            }
        }
    }
}

private struct PageTabItem {
    let label: String
    let icon: ImageResource
    let route: AppRoute
}

private enum TabBarMetrics {
    static let width: CGFloat = 78
    static let height: CGFloat = 27
    static let spacing: CGFloat = 8
}

private struct PageTabBar: View {
    private static let pages: [PageTabItem] = [
        .init(label: "启动", icon: .iconLaunchPage, route: .launch),
        .init(label: "下载", icon: .iconDownloadPage, route: .download),
        .init(label: "联机", icon: .iconMultiplayerPage, route: .multiplayer),
        .init(label: "设置", icon: .iconSettingsPage, route: .settings),
        .init(label: "更多", icon: .iconMorePage, route: .more)
    ]
    
    @ObservedObject private var router: AppRouter = .shared
    @State private var hoveredIndex: Int?
    
    private var selectedIndex: Int {
        Self.pages.firstIndex { $0.route == router.root } ?? 0
    }
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let hoveredIndex, hoveredIndex != selectedIndex {
                pill(at: hoveredIndex, color: .white.opacity(0.25))
                    .transition(.opacity)
            }
            pill(at: selectedIndex, color: .white)
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            HStack(spacing: TabBarMetrics.spacing) {
                ForEach(Self.pages.indices, id: \.self) { index in
                    PageButton(page: Self.pages[index], index: index, hoveredIndex: $hoveredIndex)
                }
            }
        }
        // 选中滑块以 FluentEaseOut 滑动并改变宽度，与 PCL CE 的 SegmentedControl 一致。
        .animation(PCLAnimation.fluentEaseOut(0.26), value: selectedIndex)
        .animation(.easeInOut(duration: 0.2), value: hoveredIndex)
    }
    
    private func pill(at index: Int, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 13)
            .fill(color)
            .frame(width: TabBarMetrics.width, height: TabBarMetrics.height)
            .offset(x: CGFloat(index) * (TabBarMetrics.width + TabBarMetrics.spacing))
    }
}

private struct PageButton: View {
    @ObservedObject private var router: AppRouter = .shared
    @Binding private var hoveredIndex: Int?
    @State private var pressed: Bool = false
    private let page: PageTabItem
    private let index: Int
    
    init(page: PageTabItem, index: Int, hoveredIndex: Binding<Int?>) {
        self.page = page
        self.index = index
        self._hoveredIndex = hoveredIndex
    }
    
    private var isRoot: Bool { router.root == page.route }
    
    var body: some View {
        HStack(spacing: 7) {
            Image(page.icon)
                .resizable()
                .scaledToFit()
                .frame(width: 16)
                .foregroundStyle(foregroundColor)
            MyText(page.label, color: foregroundColor)
        }
        .frame(width: TabBarMetrics.width, height: TabBarMetrics.height)
        .contentShape(Rectangle())
        .scaleEffect(pressed ? 0.94 : 1)
        .onHover { hovered in
            if hovered {
                hoveredIndex = index
            } else if hoveredIndex == index {
                hoveredIndex = nil
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    pressed = true
                    if router.root != page.route {
                        router.setRoot(page.route)
                    }
                }
                .onEnded { _ in
                    pressed = false
                }
        )
        .animation(.easeOut(duration: 0.12), value: pressed)
        .animation(PCLAnimation.fluentEaseOut(0.26), value: isRoot)
    }
    
    private var foregroundColor: Color {
        isRoot ? .color2 : .white
    }
}
