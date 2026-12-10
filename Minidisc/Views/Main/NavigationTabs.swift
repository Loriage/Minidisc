import SwiftUI

typealias MainTab = PlayerAlbumNavigation.Tab

struct NavigationTabs {
    static let defaultsKey = "minidisc.navigationTabs"
    let maximum: Int
    let available: [MainTab]
    let visible: [MainTab]
    private let preferred: [MainTab]

    init(preference: String, lidarr: Bool, aurral: Bool, compact: Bool = true) {
        maximum = compact ? 5 : MainTab.allCases.count
        let available = MainTab.allCases.filter { ($0 != .lidarr || lidarr) && ($0 != .aurral || aurral) }
        self.available = available
        let saved = preference.split(separator: ",").compactMap { MainTab(rawValue: String($0)) }
        if saved.isEmpty {
            preferred = compact && lidarr && aurral ? available.filter { $0 != .discover } : available
        } else {
            preferred = saved
        }
        let selected = Set(preferred.filter(available.contains).prefix(maximum))
        visible = selected.isEmpty ? [.home] : available.filter(selected.contains)
    }

    func setting(_ tab: MainTab, visible enabled: Bool) -> String {
        var selection = visible
        if enabled, available.contains(tab), !selection.contains(tab), selection.count < maximum {
            selection.append(tab)
        } else if !enabled, selection.count > 1 {
            selection.removeAll { $0 == tab }
        }
        let unavailable = preferred.filter { !available.contains($0) }
        return (selection + unavailable).map(\.rawValue).joined(separator: ",")
    }
}

extension MainTab {
    var label: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .discover: "Discover"
        case .library: "Library"
        case .lidarr: "Lidarr"
        case .aurral: "Aurral"
        case .search: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .discover: "square.grid.2x2.fill"
        case .library: "music.note.square.stack.fill"
        case .lidarr: "opticaldisc.fill"
        case .aurral: "waveform.path"
        case .search: "magnifyingglass"
        }
    }
}

struct NavigationTabsSettingsView: View {
    @Environment(\.appContainer) private var container
    let compact: Bool
    @AppStorage(NavigationTabs.defaultsKey) private var preference = ""

    var body: some View {
        let tabs = NavigationTabs(preference: preference, lidarr: container?.lidarrSettings.isConnected == true,
                                  aurral: container?.aurralSettings.client(for: container?.serverState.activeConnectionVersion) != nil,
                                  compact: compact)
        Form {
            Section {
                ForEach(tabs.available, id: \.self) { tab in
                    let selected = tabs.visible.contains(tab)
                    Toggle(isOn: Binding(get: { selected }, set: { preference = tabs.setting(tab, visible: $0) })) {
                        Label(tab.label, systemImage: tab.symbol)
                    }
                    .disabled(selected ? tabs.visible.count == 1 : tabs.visible.count == tabs.maximum)
                    .accessibilityIdentifier("navigation.tabs." + tab.rawValue)
                }
            } footer: {
                if compact { Text("Choose up to five tabs. Connected integrations are available here.") }
            }
        }
        .navigationTitle(Text("Navigation bar"))
        .navigationBarTitleDisplayModeInline()
    }
}
