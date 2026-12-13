//
//  Sidebar.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2025/11/9.
//

import SwiftUI

protocol Sidebar: View {
    var width: CGFloat { get }
}

/// 侧边栏中各个导航项在侧边栏坐标系中的位置，用于统一绘制可滑动的选中提示条。
struct SidebarItemFrameKey: PreferenceKey {
    static var defaultValue: [AppRoute: CGRect] = [:]
    
    static func reduce(value: inout [AppRoute: CGRect], nextValue: () -> [AppRoute: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct EmptySidebar: Sidebar {
    let width: CGFloat = 0
    
    var body: some View {
        EmptyView()
    }
}
