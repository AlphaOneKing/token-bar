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
                    let detected = model.detectedAgents.contains(agent)
                    HStack(spacing: 8) {
                        AgentIcon(agent, size: 14)
                        Text(agent.displayName)
                        Text(detected ? "已检测到" : "未检测到")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(detected ? Color.green : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill((detected ? Color.green : Color.secondary).opacity(0.12)))
                        Spacer()
                        Toggle("显示", isOn: Binding(
                            get: { model.enabledAgents.contains(agent) },
                            set: { model.setAgent(agent, enabled: $0) }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .disabled(!detected)
                    }
                }
                Text("只显示本机检测到的 agent；新装的工具几分钟内会自动出现。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .glassCard()

            VStack(alignment: .leading, spacing: 10) {
                Picker("菜单栏显示", selection: $settings.menuBarDisplay) {
                    ForEach(MenuBarDisplay.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                IntervalSetting()
                AppearanceSettings()
                Picker("账户信息", selection: $settings.accountDisplay) {
                    Text("显示").tag(AccountDisplay.show)
                    Text("打码").tag(AccountDisplay.mask)
                    Text("隐藏").tag(AccountDisplay.hide)
                }
                .help("截图分享时可以选“打码”或“隐藏”")
                Toggle("悬停显示详情", isOn: $settings.hoverDetailsEnabled)
                    .help("鼠标停在热力图、额度、小计或工具标签上时，在旁边显示详细信息")
                Toggle("token 数包含缓存读取", isOn: $settings.includeCacheReads)
                    .help("Claude 和 Codex 的缓存读取通常占总量的大头。关掉后只算输入、输出和缓存写入。")
                Toggle("过期时自动运行 Claude Code 续期（会用掉少量额度）", isOn: $settings.claudeAutoRenew)
                    .help("终端版 Claude Code 的登录过期时，在后台运行一次 claude 发一句很短的话让它自己续期，然后退出。最多每 6 小时一次，不会碰桌面版的登录。")
                Toggle("在 Dock 中显示", isOn: $settings.showInDock)
                    .help("关闭时只在菜单栏显示；打开后 Dock 里也有图标，点它会打开面板")
                Toggle("开机启动", isOn: $settings.launchAtLogin)
                if let error = model.loginItemError {
                    Text(error).font(.caption2).foregroundStyle(.orange)
                }
            }
            .glassCard()

            UpdateSettings()
                .glassCard()

            PriceSettings()

            Text("所有数据只在本机读取。额度来自各家未公开的接口，随时可能失效；失效时只影响额度，不影响 token 统计。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 额度刷新间隔: presets plus 自定义… with a minute stepper on the same row.
struct IntervalSetting: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var customChosen = false

    var body: some View {
        let isCustom = customChosen || QuotaInterval.isCustom(model.quotaIntervalMinutes)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker("额度刷新间隔", selection: Binding(
                    get: { isCustom ? -1 : model.quotaIntervalMinutes },
                    set: { value in
                        if value == -1 {
                            customChosen = true
                            if !QuotaInterval.isCustom(model.quotaIntervalMinutes) { model.quotaIntervalMinutes = 10 }
                        } else {
                            customChosen = false
                            model.quotaIntervalMinutes = value
                        }
                    }
                )) {
                    ForEach(QuotaInterval.presets, id: \.self) { Text("\($0) 分钟").tag($0) }
                    Text("自定义…").tag(-1)
                }
                if isCustom {
                    TextField("", value: Binding(
                        get: { model.quotaIntervalMinutes },
                        set: { model.quotaIntervalMinutes = $0 }
                    ), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 44)
                    .multilineTextAlignment(.trailing)
                    Stepper("", value: Binding(
                        get: { model.quotaIntervalMinutes },
                        set: { model.quotaIntervalMinutes = $0 }
                    ), in: QuotaInterval.range)
                    .labelsHidden()
                    Text("分钟").font(.caption)
                }
            }
            if model.quotaIntervalMinutes < 2 {
                Text("Claude 的用量接口刷新太频繁可能被限流")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 外观 and 玻璃透明度.
struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model
        Picker("外观", selection: $settings.appearance) {
            ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
        }
        HStack {
            Text("玻璃透明度")
            Slider(value: $settings.glassTransparency, in: 0...1)
            Text("\(Int((model.glassTransparency * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .frame(width: 34, alignment: .trailing)
        }
        .help("越高越通透，越低越不透明")
    }
}
