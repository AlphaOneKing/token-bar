# Token bar

一个 macOS 菜单栏应用：看 Claude Code、Codex、Antigravity 的订阅额度、重置卡，以及三家每天用了多少 token、按 API 价折算多少钱。

- 自动识别本机装了哪些 agent（Claude Code / Codex / Antigravity），只显示装了的；只有一个时直接显示它
- 菜单栏图标显示当前 agent 的剩余额度（也可以改成今日 token 数）
- 点开是液态玻璃（Liquid Glass）弹窗：一排标签一键切换 agent（单色图标 + 名字 + 当前用量细条），下面是额度条、今天 / 本周 / 累计小计，以及每天 / 每周 / 累计总量三种热力图
- token 数全部来自本机日志，额度来自各家 CLI 的登录状态和本机运行的 Antigravity；数据不发往除各家官方服务器以外的任何地方

## 系统要求

- macOS 26（Tahoe）或更新：液态玻璃 API 只在 macOS 26 上有
- Xcode 26（从 App Store 安装，装好后打开一次并同意许可）
- Apple Silicon 或 Intel 均可

## 构建与运行

### 方式一：用 Xcode 运行（改代码、调试时用）

1. 在终端里拿到代码：
   ```bash
   git clone https://github.com/AlphaOneKing/token-bar.git
   cd token-bar
   ```
2. 用 Xcode 打开这个 Swift 包：
   ```bash
   open Package.swift
   ```
   第一次打开时 Xcode 会解析包，等左侧文件树出现即可。
3. 窗口顶部的 scheme 选 **TokenBar**，运行目标选 **My Mac**。
4. 按 **⌘R**。菜单栏右上角会出现图标（没有 Dock 图标，这是正常的）。
5. 停止运行：在 Xcode 里按 **⌘.**，或者点弹窗右下角的电源按钮。

### 方式二：打包成 .app（日常使用）

```bash
cd token-bar
./Scripts/build-app.sh
open build/TokenBar.app
```

想长期使用就拷到“应用程序”：`cp -R build/TokenBar.app /Applications/`，然后在弹窗的“设置”里打开“开机启动”。

### 第一次运行会遇到的提示

- **Claude 登录从哪里读**：先读正在运行的 Claude 桌面版里 Claude Code 的登录（从它的进程环境变量读取，只读、只放在内存里）；桌面版没在运行时，再用终端版 `claude` 存在钥匙串里的登录（通过系统 `security` 工具读取，一般不会弹窗）。
- **额度读取失败**：卡片会显示“额度读取失败”和原因，旧数字变淡并标出上次更新时间。Claude 的话打开桌面版 Claude Code，或在终端运行一次 `claude`；Codex 运行一次 `codex`。Token bar 只读取令牌，从不自己续期 Claude 和 Codex 的令牌，避免把这两个 CLI 登出。
- **可选：过期时自动运行 Claude Code 续期**（设置里，默认关闭）：终端版登录过期时，在后台运行一次 `claude -p` 发一个很短的请求让它自己续期，最多每 6 小时一次，会用掉少量额度。

## 核对数据

自带一个命令行诊断工具，打印最近 14 天每天的 token 和各家额度：

```bash
swift run tokenbar-cli            # 最近 14 天 + 额度
swift run tokenbar-cli 30         # 最近 30 天
swift run tokenbar-cli --no-quota # 不联网，只看日志
swift run tokenbar-cli --only antigravity  # 只看一家（claude、codex、antigravity）
```

Claude Code 的数字可以和 `npx ccusage@latest daily` 对比。

运行单元测试：

```bash
swift test
```

只装了 Command Line Tools（没有 Xcode）时，`swift test` 找不到测试宏插件，改用：

```bash
swift build --target TokenBarCoreTests -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib && swift test --skip-build
```

## 数据从哪里来

| Agent | 每日 token | 订阅额度 |
| --- | --- | --- |
| Claude Code | `~/.claude/projects/**/*.jsonl`、`~/.config/claude/projects` | `api.anthropic.com/api/oauth/usage`，令牌取自桌面版 Claude Code 进程或钥匙串 `Claude Code-credentials` |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl`、`~/.codex/archived_sessions` | `chatgpt.com/backend-api/wham/usage`，令牌取自 `~/.codex/auth.json`；失败时用日志里最近一次的额度快照 |
| Antigravity | `~/.gemini/antigravity/conversations/*.db`、`~/.gemini/antigravity-cli/conversations/*.db` 的 `gen_metadata` 表（protobuf，字段布局参考 [CodexBar](https://github.com/steipete/CodexBar) 的 Antigravity 本地读取，MIT），先复制到临时目录再读，只含本机 | 本机 Antigravity 语言服务（`language_server`）的 `RetrieveUserQuotaSummary`，只连 127.0.0.1；访问令牌取自该进程自己的启动参数或环境变量。Antigravity 关着时显示上一次读到的额度 |

重置卡：Claude Code 来自同一个 `oauth/usage` 接口的 `cedar_ember=1`（完整重置和 Fable 重置），Codex 来自 `wham/usage` 和 `wham/rate-limit-reset-credits`。Token bar 只读取，从不使用重置卡。

额度接口都是各家没有公开文档的内部接口，可能随时变化；变化时只有那一家的额度会显示错误，token 统计不受影响。

统计口径：

- “总计”= 输入 + 输出 + 缓存读取 + 缓存写入，和 ccusage 一致。Claude 和 Codex 的缓存读取往往占大头，可以在设置里关掉“token 数包含缓存读取”。
- Claude Code 同一条消息会在日志里出现多次（续接会话时也会被复制），按 `message.id + requestId` 去重。
- Codex 的输入 token 本身包含缓存部分，这里拆开成“输入”和“缓存读”。
- 日期按本机时区划分。

## 代码结构

```
Sources/TokenBarCore/   数据层：日志解析、额度接口、热力图计算（不依赖界面，有单元测试）
Sources/TokenBar/       菜单栏应用（SwiftUI，macOS 26 液态玻璃）
Sources/tokenbar-cli/   诊断命令行工具
Tests/                  单元测试
Scripts/build-app.sh    打包成 .app
```

加一家新的 agent：在 `AgentID` 里加一个 case，写一个解析器，在 `LogLocations` 里加日志目录，再写一个额度客户端。

## 第三方说明

Antigravity 本地数据的读取方式参考了 [CodexBar](https://github.com/steipete/CodexBar)（MIT 许可），许可全文见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
