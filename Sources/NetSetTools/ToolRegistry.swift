import SwiftUI
import NetSetCore

@MainActor
public enum NetSetToolRegistry {
    public static var defaultModules: [any NetToolModule] {
        [
            SubnetCalcToolModule(),
            RouteManagerToolModule(),
            PortTesterToolModule(),
            PingToolModule(),
            ArpTableToolModule()
        ]
    }
}

private struct ToolPlaceholderCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let phaseNote: String
    let plannedFeatures: [String]
    let context: ToolLaunchContext
    let demoIP: IPv4AddressEntry?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: systemImage)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 52, height: 52)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(title)
                                .font(.title2.weight(.semibold))
                            Text(phaseNote)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    Text("模块化接入能力（规划功能）")
                        .font(.headline)
                    ForEach(plannedFeatures, id: \.self) { feature in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                                .padding(.top, 2)
                            Text(feature)
                                .font(.subheadline)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 10) {
                    Text("当前联动上下文（ToolLaunchContext）")
                        .font(.headline)
                    if let nic = context.selectedInterface {
                        HStack(spacing: 12) {
                            Label("\(nic.displayName) (\(nic.bsdName))", systemImage: nic.kind.symbolName)
                                .font(.subheadline.weight(.medium))
                            Text("IP 数量：\(nic.ipv4.addresses.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("路由总数：\(context.routes.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !nic.ipv4.addresses.isEmpty {
                            Text(nic.ipv4.addresses.map(\.cidrNotation).joined(separator: "  ·  "))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("未选择网卡")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let demoIP, let nic = context.selectedInterface, let apply = context.onApplyIPToInterface {
                        Button {
                            apply(nic.id, demoIP)
                        } label: {
                            Label("演示联动：向 \(nic.bsdName) 追加 \(demoIP.cidrNotation)", systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

                Spacer(minLength: 0)
            }
            .padding(24)
        }
    }
}

public struct SubnetCalcToolModule: NetToolModule {
    public let id = "subnet-calc"
    public let title = "子网掩码计算器"
    public let subtitle = "CIDR / 点分掩码双向换算、反掩码与主机段计算，支持一键填入网卡"
    public let systemImage = "function"
    public let category: ToolCategory = .calculators
    public let phaseNote = "Phase 3 接入"
    public let isImplemented = false

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(
            ToolPlaceholderCard(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                phaseNote: phaseNote,
                plannedFeatures: [
                    "CIDR（如 192.168.1.10/24）与点分掩码双向实时换算",
                    "展示网络号、广播地址、可用主机范围、反掩码（Wildcard）及二进制位视图",
                    "一键将算出的 IP/掩码添加至目标外接网卡或生成静态路由"
                ],
                context: context,
                demoIP: IPv4AddressEntry(address: "192.168.18.10", subnetMask: "255.255.255.0", label: "子网计算导入")
            )
        )
    }
}

public struct RouteManagerToolModule: NetToolModule {
    public let id = "route-manager"
    public let title = "路由表管理"
    public let subtitle = "IPv4 / IPv6 路由表展示、系统噪音过滤、静态路由增删与方案联动"
    public let systemImage = "point.3.connected.trianglepath.dotted"
    public let category: ToolCategory = .routing
    public let phaseNote = "Phase 3 接入"
    public let isImplemented = false

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(
            ToolPlaceholderCard(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                phaseNote: phaseNote,
                plannedFeatures: [
                    "自动折叠 utun / link# / 多播等系统噪音路由，高亮默认路由与 NetSet 托管路由",
                    "支持按「网段 + 网关」或「网段 + 直连出口网卡」新增静态路由",
                    "删除默认路由前强制二次确认，防止误操作导致断网",
                    "可将常用路由沉淀进设备方案，切换方案时自动增删无残留"
                ],
                context: context,
                demoIP: nil
            )
        )
    }
}

public struct PortTesterToolModule: NetToolModule {
    public let id = "port-tester"
    public let title = "端口测试"
    public let subtitle = "单端口、多端口及端口范围并发 TCP 探测，支持绑定指定源 IP / 出口网卡"
    public let systemImage = "bolt.horizontal.circle"
    public let category: ToolCategory = .diagnostics
    public let phaseNote = "Phase 3 接入"
    public let isImplemented = false

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(
            ToolPlaceholderCard(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                phaseNote: phaseNote,
                plannedFeatures: [
                    "支持 22,80,443 与 8000-8010 混合输入，内置 SSH / HTTP / Telnet / Modbus 等预设",
                    "多 IP 调试刚需：强制绑定本地源 IP 或出口网卡发起探测",
                    "返回开放 / 拒绝 / 超时状态与 TCP 握手耗时（ms）"
                ],
                context: context,
                demoIP: nil
            )
        )
    }
}

public struct PingToolModule: NetToolModule {
    public let id = "ping-tool"
    public let title = "Ping 诊断"
    public let subtitle = "连续 Ping 探测与 RTT 波动统计，支持指定出口网卡"
    public let systemImage = "waveform.path.ecg"
    public let category: ToolCategory = .diagnostics
    public let phaseNote = "Phase 3 接入"
    public let isImplemented = false

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(
            ToolPlaceholderCard(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                phaseNote: phaseNote,
                plannedFeatures: [
                    "支持按指定外接网卡 / 源地址连续 Ping，避免走错 Wi-Fi 出口",
                    "实时显示丢包率、最小 / 平均 / 最大延迟（ms）",
                    "探测通畅后可一键跳转端口测试"
                ],
                context: context,
                demoIP: nil
            )
        )
    }
}

public struct ArpTableToolModule: NetToolModule {
    public let id = "arp-table"
    public let title = "ARP 邻居表"
    public let subtitle = "快速发现直连设备 IP 与 MAC 地址，辅助定位未知出厂地址设备"
    public let systemImage = "network"
    public let category: ToolCategory = .routing
    public let phaseNote = "Phase 3 接入"
    public let isImplemented = false

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(
            ToolPlaceholderCard(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                phaseNote: phaseNote,
                plannedFeatures: [
                    "按网卡筛选本机 ARP 邻居缓存，快速识别未知直连设备的 IP 与 MAC",
                    "展示网卡厂商 OUI 提示，便于区分交换机、摄像头、PLC",
                    "支持一键复制、发起 Ping 或跳转端口测试"
                ],
                context: context,
                demoIP: nil
            )
        )
    }
}
