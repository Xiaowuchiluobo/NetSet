# NetSet

NetSet 是一款面向 macOS 网络工程师与设备调试场景的原生 **Swift + SwiftUI** 菜单栏常驻网络管理工作台，支持 **macOS 13.0+（Ventura 及以上）** 与 **Apple Silicon（`arm64`）+ Intel（`x86_64`）** 双架构。

## 核心功能

### 1. 单网卡纯静态多 IP 管理
- 快捷输入框支持 `IP`、`IP/CIDR`、`IP 掩码` 格式，按 **回车** 即可快速添加静态副 IP。
- 支持主 / 副 IP 切换、删除与一键复制；默认网关可留空，避免外接调试网卡劫持 Wi-Fi 外网默认路由。
- 自动识别物理设备是否已接入（`isHardwarePresent`），区分「已连接 / 未插入网线 / 未接入设备 / 已禁用」，防止对未插入的历史 USB 网卡误执行 `ifconfig`。
- 支持 USB / Thunderbolt 外接调试网卡重插检测与一键 / 自动恢复绑定方案的静态 IP 及关联路由。

### 2. 设备方案与系统位置一键切换
- 支持自定义多 IP + 关联静态路由的「设备方案」，切换方案**仅作用于目标外接调试口**，不中断 Wi-Fi 外网连接。
- 同时支持 macOS 原生「系统位置（Location）」切换、新建与删除。

### 3. 一次授权，永久免密
- 内置特权后台服务 `NetSetHelper`（`LaunchDaemon` + Unix Domain Socket + Peer UID / BundleID 校验）。
- 首次点击「启用免密」完成一次管理员授权后，日常增删静态 IP、切换设备方案与维护静态路由均无需反复输入密码（未安装时自动回退为单次密码授权）。

### 4. Wi-Fi 射频监测与网络切换
- 基于 `CoreWLAN` 实时读取 RSSI、噪底、SNR、协商速率、PHY 模式（Wi-Fi 4/5/6）、信道 / 频段 / 频宽、安全协议与国家码。
- 支持扫描附近与已保存热点（按 SSID 聚合多 AP，优先显示当前连接与已保存网络），支持一键切换、输入密码连接个人网络及开关 Wi-Fi 电源。
- 菜单栏弹窗与主窗口检查器均集成快捷切换入口；因 macOS 隐私限制，点击「显示 SSID / 授权定位」授予定位权限后可显示当前连接网络的 SSID 与 BSSID（射频指标未授权时同样实时可见）。

### 5. 状态栏矢量图标与实时网速
- 自定义模板矢量 Hub 图标（`isTemplate = true`，自动适配浅色 / 深色模式；接入外接调试口时右下角显示角标）。
- 通过内核 `NET_RT_IFLIST2` 64 位字节计数零权限实时采集 `↑ / ↓` 网速，避免 VPN 虚拟口重复统计。
- 菜单栏弹窗内置「状态栏显示设置」，可切换 **图标 + 实时网速 / 仅图标** 以及统计范围（**全部物理网卡 / 仅外接调试口 / 仅 Wi-Fi**）。

### 6. 模块化网络诊断工具箱
| 工具 | 说明 |
| --- | --- |
| **子网掩码计算器** | CIDR / 掩码互转、网络地址、广播地址、可用主机范围、子网划分，支持一键下发到网卡 |
| **路由表管理** | IPv4 / IPv6 路由查看、NetSet 托管路由标记、按网关或直连出口网卡增删路由、保存到设备方案 |
| **端口测试** | 支持单端口 / 多端口 / 端口范围并发 TCP 扫描，并内置 **连续 TCPing** 模式（实时时延柱状图、KPI 统计、自动滚动日志及源 IP `bind()` 绑定） |
| **Ping 诊断** | 实时 RTT 波动柱状图与日志输出，支持绑定出口网卡（`-b`）或源 IP（`-S`） |
| **网段通断测试** | CIDR / IP 范围并发探测（默认双包 `-n -o` 避免首包丢失误判），支持列表 / 色块矩阵双视图及 ARP MAC / 厂商富化 |
| **ARP 邻居表** | 邻居表检索、OUI 厂商识别，并支持跨工具联动跳转至 Ping / 端口测试 |

## 安装与使用（Release DMG）

1. 前往 [Releases](https://github.com/Xiaowuchiluobo/NetSet/releases) 下载 `NetSet-0.1.0-universal.dmg`。
2. 双击打开 DMG，将 `NetSet.app` 拖入 **「应用程序（Applications）」**。
3. 当前版本采用本地 ad-hoc 签名（未经过 Apple 公证）。如通过网络下载后首次打开提示「已损坏 / 无法验证开发者」，执行以下命令去除隔离属性即可正常打开：
   ```bash
   xattr -dr com.apple.quarantine /Applications/NetSet.app
   ```
4. 首次打开后，可按需：
   - 点击 **「启用免密」** 授权一次后台服务；
   - 点击 Wi-Fi 卡片上的 **「显示 SSID」** 或 **「授权定位」** 以显示当前连接的 Wi-Fi 名称与 BSSID。

## 从源码构建、测试与打包

环境要求：**macOS 13.0+**、**Xcode / Swift 6.0+**。

```bash
# 编译
swift build

# 运行单元测试（160 项）
swift test

# 打包本地调试版 build/NetSet.app
./scripts/bundle-app.sh

# 编译 Release Universal 双架构并生成 DMG（build/NetSet-0.1.0-universal.dmg）
./scripts/package-dmg.sh
```

## 模块架构

| Target | 职责 |
| --- | --- |
| `NetSetCore` | 领域模型、协议契约（`NetworkServiceProtocol` / `WiFiServiceProtocol` / `NetToolModule`）与 IPv4 校验工具 |
| `NetSetEngine` | macOS 系统网络读写、`SCDynamicStore` 监听、特权命令构建与执行、免密 Helper 客户端/安装器、`CoreWLAN` Wi-Fi 与流量监控 |
| `NetSetHelper` | 独立的 `root` `LaunchDaemon` 可执行程序，通过 Unix Socket 接收经校验的白名单网络操作 |
| `NetSetMock` | 内存态演示数据源（`MockNetworkService` / `MockWiFiService`），支持在界面中一键切换 Real / Mock 模式 |
| `NetSetTools` | 可插拔网络诊断工具模块（子网计算、路由管理、端口扫描与连续 TCPing、Ping、网段通断测试、ARP 邻居表） |
| `NetSetUI` | SwiftUI 主工作台、菜单栏弹窗、状态栏矢量网速渲染器与 Wi-Fi 控件 |
| `NetSetApp` | macOS 应用程序入口，装配菜单栏常驻窗口与主工作台 |
