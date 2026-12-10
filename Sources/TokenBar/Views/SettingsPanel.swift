import SwiftUI
import TokenBarCore

/// Settings shown inside the popover (a separate window would open behind
/// other apps, since Token bar has no Dock icon).
struct SettingsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    withAnimation(.smooth(duration: 0.2)) { model.showingSettings = false }
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                .buttonStyle(.glass)
                Spacer()
                Text("设置").font(.headline)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("显示哪些 agent").font(.subheadline.weight(.semibold))
                ForEach(AgentID.allCases) { agent in
                    Toggle(agent.displayName, isOn: Binding(
                        get: { model.enabledAgents.contains(agent) },
                        set: { model.setAgent(agent, enabled: $0) }
                    ))
                }
            }
            .glassCard()

            VStack(alignment: .leading, spacing: 10) {
                Picker("菜单栏显示", selection: $settings.menuBarDisplay) {
                    ForEach(MenuBarDisplay.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                Picker("额度刷新间隔", selection: $settings.quotaIntervalMinutes) {
                    Text("2 分钟").tag(2)
                    Text("5 分钟").tag(5)
                    Text("15 分钟").tag(15)
                }
                Toggle("悬停显示详情", isOn: $settings.hoverDetailsEnabled)
                    .help("鼠标停在热力图、额度、小计或工具标签上时，在旁边显示详细信息")
                Toggle("token 数包含缓存读取", isOn: $settings.includeCacheReads)
                    .help("Claude 和 Codex 的缓存读取通常占总量的大头。关掉后只算输入、输出和缓存写入。")
                Toggle("开机启动", isOn: $settings.launchAtLogin)
                if let error = model.loginItemError {
                    Text(error).font(.caption2).foregroundStyle(.orange)
                }
            }
            .glassCard()

            PriceSettings()

            Text("所有数据只在本机读取。额度来自各家未公开的接口，随时可能失效；失效时只影响额度，不影响 token 统计。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
