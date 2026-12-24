<div align="center">

<img src="assets/logo.svg" alt="MacDischarge" width="76" height="76">

# MacDischarge

**面向 Apple Silicon MacBook 的精准插电放电、区间循环与限充保护工具。**

纯原生 Swift + C 架构：root SMC 守护进程、基于 `CDHash` 的 IPC 鉴权、硬件温控断电保护与自适应菜单栏浮窗。

[English](README.md) | **简体中文** · [AI 指南](docs/ai-guide.md) · [`llms.txt`](llms.txt) · [安全策略](SECURITY.md)

[![CI](https://github.com/eatingDream/mac-discharge/actions/workflows/ci.yml/badge.svg)](https://github.com/eatingDream/mac-discharge/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/eatingDream/mac-discharge?color=12151E)](https://github.com/eatingDream/mac-discharge/releases/latest)
![macOS](https://img.shields.io/badge/macOS-13%2B%20%7C%2027%20Verified-12151E?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-12151E?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.9%2B-12151E?logo=swift&logoColor=white)
[![License: MITNC-1.0](https://img.shields.io/badge/license-MITNC--1.0-12151E)](LICENSE)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-discharge-dark-zh.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/mac-discharge-light-zh.png">
  <img src="docs/images/mac-discharge-dark-zh.png" alt="MacDischarge 菜单栏面板" width="348">
</picture>

</div>

## 定位与边界

- **它是什么**：零第三方依赖的纯 Swift + C 原生菜单栏应用、CLI 与独立 root 守护进程，提供可控阻断放电、`[min% ~ max%]` 电量区间循环与正常模式充电上限（`50–100%`）。
- **它不是什么**：不是风扇控制、CPU 降频或屏幕亮度调节工具，也不是 Electron 套壳；零 Python 与外部包依赖，可与 `Clam Guard` 及只读 SMC 监控工具安全共存。

## 核心特性

| | |
| :--- | :--- |
| **前后台严格解耦** | 仅 `/usr/local/libexec/mac-discharge-daemon` 拥有 `AppleSMC` 与 `SleepGuard` 权限；`MacDischarge.app` 与 `mac-discharge` 零 `IOKit.framework` 与 `smc_open` 链接。 |
| **`LOCAL_PEERTOKEN` + `CDHash` 鉴权** | 变更类 Unix Socket 指令基于内核 `audit_token_t` 校验 SHA-256 `CDHash`（核对 root 属主的 `allowed_clients.json`），防止未授权本地进程越权控制。 |
| **三模式控电与交互电池条** | 主面板配备**「启用控电」**总开关、可拖拽区间电池条，以及**「区间循环」**（下限 `10–80%`、上限 `30–100%`，间距 `>= 20%`，配**「立即放电 / 立即回充」**快捷按钮）、**「充电上限」**（`50–100%`，默认 `95%`）、**「充满 100%」**切换；设置页集中提供充放电阈值步进微调与**「合盖保持唤醒」**开关。 |
| **实时遥测与电池健康度** | 主面板聚焦电池/适配器/整机功率、USB-C PD 握手、剩余时间、SMC/防休眠状态、电池温度（`°C`）与 36 点功率趋势图；设置页展示**系统健康度**（`NominalChargeCapacity`）、**真实健康度**（`AppleRawMaxCapacity`）与循环次数。 |
| **硬件温控熔断保护** | 持续读取 `AppleSmartBatteryPack` 电池温度（`0.01 °C`）与 `ProcessInfo.thermalState`；达到 `>= 45 °C`、`.critical` 或合盖 `.serious` 时立即恢复外电，回落至 `<= 41 °C` 方可重开。 |
| **`<0.03%` 事件驱动低功耗** | 基于 `IOPSNotification`、`IORegisterForSystemPower` 与聚合定时器（闲置 `30s` / 活跃 `5s` / 近下限 `2s`），配合 SMC `KEYINFO` 与 USB-PD 缓存消除轮询开销。 |
| **与 `Clam Guard` 无冲突共存** | 非抢占式 `SleepGuard` 严格记录外部 `SleepDisabled` 归属权，并在菜单栏面板与 CLI 实时显示本机托管、待命与外部开启状态——绝不在退出时误清 `Clam Guard` 锁，也不在外部恢复休眠后强行写回。 |

## 系统与硬件兼容性

**硬件要求**：仅支持 **Apple Silicon 芯片的 MacBook**（**M1 / M2 / M3 / M4 / M5**，`arm64`）。  
**不支持** Intel Mac（含 T2 机型，`x86_64`）以及无内置电池的台式 Mac（Mac mini / Mac Studio / iMac / Mac Pro）——本项目依赖 Apple Silicon 专属 `AppleSMC` 控制键（`CHIE`/`CH0I`/`CH0J`、`CH0C`/`CH0B`/`CHTE`）、小端序 SMC 遥测数据及 USB-C PD IOKit 服务。

| macOS 版本 | 芯片架构 | 适配状态 | 说明 |
| :--- | :--- | :--- | :--- |
| **macOS 27（Golden Gate）** | Apple Silicon（`arm64`） | **已真机验证（`27.2.1`）** | 在 M1 Pro 真机上实测通过（`CHIE` 阻断外电、USB-C PD 握手遥测、macOS 27 统一菜单栏浮窗、`26/26` 项单测与 `MAC_DISCHARGE_LIVE_HW=1 ./scripts/test.sh` 全部通过）。在固件收紧 `CH0C`/`CH0B`/`CHTE` 的机型上，自动回退为 `CHIE` 区间循环 / 限充维持。 |
| **macOS 15（Sequoia）** | Apple Silicon（`arm64`） | **CI 验证 · API/ABI 兼容** | GitHub Actions（`macos-15`）持续编译与单元测试通过；AppleSMC 键集完全兼容。 |
| **macOS 13（Ventura）– macOS 14（Sonoma）、macOS 26（Tahoe）** | Apple Silicon（`arm64`） | **API 与 AppleSMC ABI 兼容** | 最低部署目标为 `macOS 13.0`（`minos 13.0`），运行时自动探测旧版（`CH0I`/`CH0J`、`CH0B`/`CH0C`）与 Tahoe+（`CHIE`、4 字节 `CHTE`）控制键；macOS 14+ 启用 120Hz `CADisplayLink` 动效，macOS 13 自动回退 60Hz 定时器。*（上述版本尚未真机实测，欢迎提交反馈。）* |
| **macOS 12（Monterey）及更早** | 全部 | **不支持** | 低于 `macOS 13.0` 部署目标（缺少 `NSHostingController.sizingOptions`），且系统已停止安全维护。 |
| **任意 macOS** | Intel（`x86_64` / T2） | **不支持** | SMC 键体系（`BCLM`）、多字节大端序格式与电源控制器接口均不兼容。 |

## 快速开始

运行环境：Apple Silicon MacBook（`arm64`），macOS 13+。

### 方式 A：预编译发行版（推荐）

无需安装 Xcode 或编译器。直接从 [GitHub Releases](https://github.com/eatingDream/mac-discharge/releases/latest) 下载最新 `arm64` 预编译压缩包（内含 `MacDischarge.app`、`bin/{mac-discharge,mac-discharge-daemon}` 与 `scripts/{install,uninstall}.sh`）并运行安装脚本：

```sh
# 1. 下载最新 arm64 发布包（例如 mac-discharge-v2.5.2-macos-arm64.tar.gz）
TAG="$(basename "$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/eatingDream/mac-discharge/releases/latest)")"
curl -fLO "https://github.com/eatingDream/mac-discharge/releases/download/${TAG}/mac-discharge-${TAG}-macos-arm64.tar.gz"

# 2. 解压到独立目录（压缩包内文件位于根目录）并安装
mkdir -p mac-discharge && tar -xzf "mac-discharge-${TAG}-macos-arm64.tar.gz" -C mac-discharge
cd mac-discharge && ./scripts/install.sh
```

> 若通过浏览器而非 `curl` 下载压缩包，由于预编译产物采用 ad-hoc 签名（`install.sh` 会在修改系统前执行 `codesign --verify --strict`），请先对解压目录清除隔离属性再安装：`xattr -dr com.apple.quarantine mac-discharge`。

### 方式 B：从源码构建

需要 Xcode 命令行工具（`swift`、`clang`）：

```sh
# 1. 运行确定性单元测试
./scripts/test.sh

# 2. 编译签名 arm64 发布产物并校验前后台解耦与二进制纯净度
./scripts/build.sh

# 3. 安装 root 守护进程、CDHash 白名单、~/Applications/MacDischarge.app 与 CLI
./scripts/install.sh
```

常用终端命令（`~/.local/bin/mac-discharge`）：

```sh
mac-discharge status [--json] [--lang auto|zh|en]          # 查看电量、功率、温度、PD 握手与服务状态
mac-discharge on --min 20 --max 80 [--clamshell-keep-awake on] # 开启区间控制并立即阻断外电放电
mac-discharge mode normal --normal-max 95                   # 切换至正常充电并设置 95% 上限
mac-discharge discharge                                     # 在区间控制内立即开始放电
mac-discharge recharge                                      # 在区间控制内立即恢复充电至上限
mac-discharge full-charge                                   # 临时满充至 100%（保留已保存上限）
mac-discharge off                                           # 关闭阻断与限充，恢复正常供电
mac-discharge upgrade [--check] [--yes] [--no-launch] [--json] # 通过已授权守护进程免密校验升级官方 Release
mac-discharge version                                       # 比对 CLI 与守护进程握手版本信息
```

菜单栏「设置」页内置**自动更新**开关（默认开启，每 6 小时后台检查 GitHub Releases），发现新版后由已授权守护进程自动完成归档与代码签名校验、原子替换、放电状态无缝交接与免密重启。

## 面向 AI Agent

> **Agent 提示**：完整 CLI 参数矩阵、`PowerStatus` JSON 结构、IPC v2 Socket 协议与 AppleSMC 键表见 [`llms.txt`](llms.txt) 与 [`docs/ai-guide.md`](docs/ai-guide.md)；仓库架构与测试门禁见 [`AGENTS.md`](AGENTS.md)。

## 安全保护与卸载

- **故障闭环保护**：当电池电量不可读、温度传感器缺失或超限（`10–85 °C`）、触发温控熔断（`>= 45 °C`）或 `SleepGuard` 异常时，立即恢复外接供电（`CHIE=0x00`）并仅释放自身持有的防休眠锁。
- **安装路径布局**：
  - `/usr/local/libexec/mac-discharge-daemon` 与 `/Library/LaunchDaemons/com.macdischarge.daemon.plist`（root 守护进程）
  - `/Library/Application Support/MacDischarge/allowed_clients.json`（root 属主客户端 `CDHash` 白名单）
  - `~/Applications/MacDischarge.app` 与 `~/.local/bin/mac-discharge`（纯用户态前台与 CLI）
- **可验证卸载**：`./scripts/uninstall.sh` 会先通过 `restore_and_stop`（离线回退 `--emergency-restore`）恢复外接供电与系统休眠，再卸载 `com.macdischarge.daemon` 并清理所有已安装文件：

```sh
./scripts/uninstall.sh
```

## 相关文档与协议

- [AI 使用指南（`docs/ai-guide.md`）](docs/ai-guide.md) · [LLM 索引（`llms.txt`）](llms.txt) · [开发者指南（`AGENTS.md`）](AGENTS.md)
- [安全策略](SECURITY.md) · [贡献指南](CONTRIBUTING.md) · [更新日志](CHANGELOG.md)
- 基于 [MITNC-1.0 License](LICENSE) 发布。
