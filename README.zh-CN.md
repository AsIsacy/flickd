# flickd

[English](README.md) | 简体中文

极简、原生 Swift 编写的 macOS 轻量效率工具（`LSUIElement` 无 Dock 图标、空闲 CPU `0.0%`），提供可选的纯 AppKit 菜单栏图标（亦支持 `--headless` 纯后台无图标运行），用于替代 BetterTouchTool 的两个核心日常功能：

1. **触控板三指轻扫手势（按 App 生效）**：默认在 **Google Chrome** 与 **Safari** 下生效：
   - 三指向右轻扫 → `⇧⌘[`（上一个标签页）
   - 三指向左轻扫 → `⇧⌘]`（下一个标签页）
   - 三指向上轻扫 → `⌘T`（新建标签页）
   - 三指向下轻扫 → `⌘W`（关闭当前标签页）
2. **外接普通鼠标独立反转滚轮**：仅对非连续滚轮（`scrollWheelEventIsContinuous == 0`）反转垂直滚动，不影响触控板与 Magic Mouse 的自然滚动方向。

## 特点

- **纯原生 AppKit、极致轻量**：无 Electron、无 SwiftUI 窗口、无多余子进程。
- **彻底解决 Chrome 三指切标签页误触两指前进/后退**：结合 `MultitouchSupport` 原始触控点数与 `CGEventTap` 滚轮阶段状态机（45 ms 落指延迟缓冲、`kCGScrollPhaseCancelled` 取消事件注入、抬手惯性抑制），三指切标签页不再触发浏览器两指后退，同时完全保留正常的双指左右滑手势。技术调研详见 [docs/gesture-conflict-research.md](docs/gesture-conflict-research.md)。
- **可选菜单栏图标（中英文自动适配）**：提供纯 AppKit `NSStatusItem` 菜单，包含运行状态与触控板数量、手势/鼠标反转开关、`SMAppService` 登录时启动、打开/重载配置、查看日志、**隐藏菜单栏图标**（再次打开 `Flickd.app` 会自动唤醒并恢复菜单栏图标；也可使用 `--headless` 无界面模式启动）。
- **多实例保护与休眠自恢复**：`flock` 单实例锁防止重复运行；监听 IOKit `AppleMultitouchDevice` 热插拔与 `NSWorkspace` 休眠唤醒事件自动重挂触控板与 `CGEventTap`，支持 `SIGHUP` 热加载配置。

## 环境要求

- macOS 13.0+（Apple Silicon 或 Intel）
- 如需源码编译：Xcode Command Line Tools（`swiftc`）
- **系统设置 → 触控板 → 更多手势**：将调度中心与切换全屏 App 设为 **四指**（或关闭），避免与三指手势冲突。

## 安装与常用命令

### 方式一：直接下载预编译通用版 Release（Apple Silicon & Intel 通用）

```bash
curl -fsSL https://raw.githubusercontent.com/AsIsacy/flickd/main/install.sh | bash
```

也可以前往 [GitHub Releases](https://github.com/AsIsacy/flickd/releases) 手动下载 `Flickd-v*-macos-universal.zip`，解压后执行 `./install.sh`（或直接将 `Flickd.app` 拖入 `/Applications`）。

> **说明**：预编译包采用开源 ad-hoc 签名（未做付费 Apple 公证），`install.sh` 会自动清理浏览器下载附加的隔离属性（`xattr -dr com.apple.quarantine /Applications/Flickd.app`），并自动清理旧版 `~/Applications/Flickd.app` 与 LaunchAgent，同时完整保留 `~/.config/flickd/config.json`。

卸载：

```bash
curl -fsSL https://raw.githubusercontent.com/AsIsacy/flickd/main/install.sh | bash -s -- --uninstall
```

### 方式二：从源码编译安装

```bash
git clone https://github.com/AsIsacy/flickd.git && cd flickd
make test       # 运行自动化单元测试与手势冲突仿真测试
make install    # 编译、打包 /Applications/Flickd.app、签名、清理旧版并启动
make status     # 查看运行状态与内存占用
make reload     # 热加载 ~/.config/flickd/config.json（发送 SIGHUP）
make restart    # 重启 /Applications/Flickd.app
make logs       # 查看 ~/Library/Logs/flickd.log
make uninstall  # 退出并移除 /Applications/Flickd.app（保留 config.json）
```

### 授予辅助功能权限与开机自启

1. 首次从图形界面启动 `/Applications/Flickd.app` 时，应用会自动请求辅助功能权限并预填充至 **系统设置 → 隐私与安全性 → 辅助功能（设备控制和数据访问）**。
2. 若尚未授权，菜单栏图标会显示醒目的黄色警告标记，点击菜单顶部提示即可直接跳转至对应系统设置页。授权后 `flickd` 会在 3 秒内自动激活，无需重启。
3. 可直接在菜单栏点击 **登录时启动**（基于 macOS 原生 `SMAppService.mainApp`）。

### 命令行参数（无头模式 / 调试 / 自定义配置）

```text
/Applications/Flickd.app/Contents/MacOS/flickd [--headless] [--debug] [--prompt-accessibility] [--config <path>] [--unregister-login-item] [--help]
```

- `--headless`：后台静默运行，不创建菜单栏图标（仍受单实例锁保护；之后从 Finder/Spotlight 打开 `Flickd.app` 时会自动唤醒显示菜单栏图标）。
- `-d, --debug`：在 `~/Library/Logs/flickd.log` 中输出详细调试日志。
- `--prompt-accessibility`：在 `--headless` 模式下也主动触发辅助功能权限弹窗。
- `-c, --config <path>`：指定自定义配置文件路径。
- `--unregister-login-item`：注销 `SMAppService` 登录时启动项并立即退出（卸载时自动调用）。

## 配置文件

编辑 `~/.config/flickd/config.json`（也可在菜单栏点击 **打开配置文件…**），然后点击 **重新加载配置** 或运行 `make reload`（`pkill -HUP flickd`）：

| 配置项 | 默认值 | 说明 |
|---|---:|---|
| `gesturesEnabled` | `true` | 触控板手势总开关 |
| `reverseMouseScroll` | `true` | 是否反转外接普通鼠标垂直滚轮 |
| `reverseMouseHorizontalScroll` | `false` | 是否反转外接普通鼠标水平滚轮 |
| `swipeFingers` | `3` | 手势指数量（`2`～`5`） |
| `swipeThreshold` | `0.05` | 触发阈值（触控板归一化距离 `0.0`～`1.0`），越小越灵敏 |
| `axisDominance` | `1.6` | 主轴方向比，防止斜向滑动误触 |
| `maxSwipeDuration` | `0.75` | 单次滑动最长耗时（秒），防止手指搭在触控板上慢漂移误触 |
| `suppressScrollDuringSwipe` | `true` | 三指及以上滑动时抑制浏览器两指滚动后退误触 |
| `landingSkewWindow` | `0.045` | 落指时间差缓冲窗口（秒），等待第三指落下 |
| `postSwipeCooldown` | `0.20` | 抬手冷却时间（秒），抑制残留及惯性滚轮事件 |
| `apps` | Chrome / Safari | 按 `CFBundleIdentifier` 映射 `left` / `right` / `up` / `down` 快捷键 |

## 许可协议

[MIT](LICENSE)
