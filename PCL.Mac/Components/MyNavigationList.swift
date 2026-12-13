//
//  MyNavigationList.swift
//  PCL.Mac XE
//
//  Created by AnemoFlower on 2025/12/5.
//

import SwiftUI

struct MyNavigationList: View {
    @ObservedObject private var router: AppRouter = .shared
    private let routes: [Route]
    private let performRefresh: ((AppRoute) -> Void)?
    
    init(_ routes: Route..., performRefresh: ((AppRoute) -> Void)? = nil) {
        self.init(routeList: routes, performRefresh: performRefresh)
    }
    
    init(routeList: [Route], performRefresh: ((AppRoute) -> Void)? = nil) {
        self.routes = routeList
        self.performRefresh = performRefresh
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(routes.enumerated()), id: \.element.route) { index, route in
                RouteView(route: route, index: index, refresh: performRefresh)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: SidebarItemFrameKey.self,
                                value: [route.route: proxy.frame(in: .named("sidebar"))]
                            )
                        }
                    }
                    .onTapGesture {
                        if router.last != route.route {
                            router.removeLast()
                            router.append(route.route)
                        }
                    }
            }
        }
    }
    
    struct Route {
        let route: AppRoute
        let image: ImageResource?
        let text: String
        
        init(_ route: AppRoute, _ image: ImageResource?, _ text: String) {
            self.route = route
            self.image = image
            self.text = text
        }
    }
}

private struct RouteView: View {
    @ObservedObject private var router: AppRouter = .shared
    @State private var hovered: Bool = false
    @State private var selected: Bool
    @State private var lastRefresh: Date = .distantPast
    
    /// 逐项入场动画的位移与淡入状态，与 PCL CE 的 MyPageLeft 一致，时长不同。
    @State private var entered: Bool = false
    @State private var fadedIn: Bool = false
    
    private let route: AppRoute
    private let image: ImageResource?
    private let label: String
    private let refresh: ((AppRoute) -> Void)?
    private let appearDelay: TimeInterval
    
    init(route: MyNavigationList.Route, index: Int, refresh: ((AppRoute) -> Void)?) {
        self.route = route.route
        self.image = route.image
        self.label = route.text
        self.refresh = refresh
        self._selected = State(initialValue: AppRouter.shared.last == route.route)
        
        // PCL CE：每项延迟 Max(15 - id, 7) * 2 毫秒，逐项累加。
        var delay: TimeInterval = 0
        for i in 0..<index {
            delay += Double(max(15 - i, 7)) * 0.002
        }
        self.appearDelay = delay
    }
    
    var body: some View {
        HStack(spacing: 11) {
            // 选中提示条由 AppSidebarView 统一绘制并滑动，这里只保留占位。
            Spacer()
                .frame(width: 4, height: 24)
            if let image {
                Image(image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
            }
            Text(label)
                .font(.custom("PCLEnglish", size: 14))
            if selected, hovered, let refresh {
                Spacer(minLength: 0)
                Image(.iconRefresh)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13)
                    .contentShape(.rect)
                    .onTapGesture {
                        if Date.now.timeIntervalSince(lastRefresh) > 0.5 {
                            lastRefresh = Date.now
                            refresh(route)
                        }
                    }
                    .padding(.trailing, 6)
            }
        }
        .frame(height: 32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? Color.color2.opacity(0.1) : .clear)
        .foregroundStyle(selected ? Color.color3 : .color1)
        .contentShape(Rectangle())
        .offset(x: entered ? 0 : -25)
        .opacity(fadedIn ? 1 : 0)
        .onHover { hovered = $0 }
        .animation(.easeInOut(duration: 0.2), value: hovered)
        .animation(PCLAnimation.fluentEaseOut(0.2), value: selected)
        .animation(PCLAnimation.backEaseOut(0.3), value: entered)
        .animation(PCLAnimation.fluentEaseOut(0.1), value: fadedIn)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + appearDelay) {
                fadedIn = true
                entered = true
            }
        }
        .onChange(of: router.last) { newValue in
            selected = newValue == route
        }
    }
}

#Preview {
    MyNavigationList(
        .init(.launch, .iconLaunchPage, "启动")
    )
    .frame(width: 150)
    .padding()
    .background(.white)
}
