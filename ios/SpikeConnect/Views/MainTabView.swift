import SwiftUI

struct MainTabView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView(selection: $model.tab) {
            ChatsView(model: model)
                .tabItem {
                    Label(MainTab.chats.rawValue, systemImage: MainTab.chats.icon)
                }
                .badge(model.totalUnreadCount)
                .tag(MainTab.chats)

            AgentsView(model: model)
                .tabItem {
                    Label(MainTab.agents.rawValue, systemImage: MainTab.agents.icon)
                }
                .badge(model.waitingAgentCount)
                .tag(MainTab.agents)

            DevicesView(model: model)
                .tabItem {
                    Label(MainTab.devices.rawValue, systemImage: MainTab.devices.icon)
                }
                .tag(MainTab.devices)

            SettingsView(model: model)
                .tabItem {
                    Label(MainTab.settings.rawValue, systemImage: MainTab.settings.icon)
                }
                .tag(MainTab.settings)
        }
        .tint(SpikeColor.accent)
        .onChange(of: model.tab) { _, _ in
            Task { await model.refresh() }
        }
    }
}
