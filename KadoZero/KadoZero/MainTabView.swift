//
//  MainTabView.swift
//  KadoZero
//

import SwiftUI

struct MainTabView: View {
    @Bindable var session: SessionStore

    var body: some View {
        TabView {
            ChatListView(session: session)
                .tabItem { Label("トーク", systemImage: "bubble.left.and.bubble.right.fill") }

            FriendListView(session: session)
                .tabItem { Label("友だち", systemImage: "person.2.fill") }

            SettingsView(session: session)
                .tabItem { Label("設定", systemImage: "gearshape.fill") }
        }
        .tint(KZTheme.brandDeep)
    }
}
