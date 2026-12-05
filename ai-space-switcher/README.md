# AI Space Switcher

一个用于 macOS 的轻量全局快捷键启动器，用来在多个 AI 应用（含全屏空间）之间瞬间切换。

纯 Swift / AppKit，单文件 `swiftc` 即可编译，不需要 Xcode 工程、Electron 或 WebView。

## 特性

- **键盘优先**：`Option + 数字` 直接切换应用；使用 Carbon `RegisterEventHotKey`，不需要辅助功能权限。
- **不重复开窗**：优先激活已运行的实例；未运行时才调用 LaunchServices 启动。
- **全屏空间可用**：全局热键由系统接收，不依赖当前前台应用。
- **无悬浮遮挡**：当前版本不创建悬浮条或悬浮圆点，仅保留菜单栏入口。
- **配置驱动**：应用名称、路径、Bundle ID、快捷键都在 `~/.ai_switcher_config.json` 中。
- **单文件实现**：主要逻辑集中在 `AISpaceSwitcher.swift`，没有第三方运行时依赖。

## 快捷键

默认配置：

| 快捷键 | 应用 |
| --- | --- |
| `Option + ·` | Gemini（Chrome PWA） |
| `Option + 1` | DeepSeek Harness |
| `Option + 2` | Muse |
| `Option + 3` | Cursor |

`·` 指 Mac 键盘数字 `1` 左边那颗键。实现使用物理键位 `kVK_ANSI_Grave`，不受输入法或键盘布局影响。

## 系统要求

- macOS 13 或更高版本
- Swift 工具链（安装 Xcode Command Line Tools 即可）：

```bash
xcode-select --install
swiftc --version
```

## 构建与安装

```bash
git clone https://github.com/ccjh11/ccjh11.git
cd ccjh11/ai-space-switcher
./build.sh
```

脚本会：

1. 编译 `AISpaceSwitcher.swift`；
2. 生成 AppIcon；
3. 组装 `~/Applications/AISpaceSwitcher.app`；
4. 做本地 ad-hoc 签名。

> `build.sh` 会先停止正在运行的旧实例，再替换 `~/Applications` 下的 App。

启动：

```bash
open "$HOME/Applications/AISpaceSwitcher.app"
```

首次启动会在 `~/.ai_switcher_config.json` 创建默认配置。默认路径和 Chrome PWA Bundle ID 以作者环境为示例，请按下面的配置章节替换成你自己的应用。

## 配置

```json
{
  "apps": [
    {
      "name": "Cursor",
      "shortLabel": "Cu",
      "appPath": "/Applications/Cursor.app",
      "bundleIdentifier": "com.todesktop.230313mzl4w4u92",
      "hotkey": "3"
    },
    {
      "name": "Gemini",
      "shortLabel": "Ge",
      "appPath": "~/Applications/Chrome Apps.localized/Gemini.app",
      "bundleIdentifier": "com.google.Chrome.app.<your-pwa-id>",
      "hotkey": "grave"
    }
  ],
  "side": "right"
}
```

- `hotkey`: `1` 到 `9`，或 `grave`（数字 1 左边的键）。
- `appPath`: 支持 `~`；Chrome PWA 的真实目录通常是 `~/Applications/Chrome Apps.localized/`。
- `bundleIdentifier`: `.app/Contents/Info.plist` 里的 `CFBundleIdentifier`。
- 菜单顺序按 `apps` 数组顺序。
- `side` 是旧版悬浮条的方向字段，当前不显示悬浮条，保留不影响热键。
- 修改配置后，从菜单栏选择「重载配置」即可生效。
- 旧版 `hotkeyIndex` 字段仍可读取，保存时会迁移为 `hotkey`。

## 设计说明

- App 以 `LSUIElement` 方式运行，不显示 Dock 图标，只保留菜单栏图标。
- 全局热键使用 Carbon `RegisterEventHotKey`，避开需要辅助功能权限的 `CGEventTap`。
- 激活已运行应用时使用 `NSRunningApplication.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])`。
- 未运行时才调用 `NSWorkspace.shared.openApplication`，并禁止创建新实例。
- 后台常驻时持有 `ProcessInfo` activity，避免 App Nap 或自动终止让热键监听失去响应。
- 悬浮条代码仍保留在源码中，由 `floatingPanelEnabled = false` 关闭，可按需重新启用。

## 开机自启

打开「系统设置 → 通用 → 登录项与扩展」，在「登录时打开」中添加：

```text
~/Applications/AISpaceSwitcher.app
```

## 限制

- 本项目针对 macOS，未提供 Windows / Linux 版本。
- 默认配置面向作者常用应用，不是开箱即用的通用应用清单。
- 全局热键被其他应用占用时，菜单会显示注册失败提示；修改 `hotkey` 后重载配置即可。
- 应用名称与图标归各自权利人所有，本项目与这些厂商无隶属关系。

## License

[MIT](LICENSE)
