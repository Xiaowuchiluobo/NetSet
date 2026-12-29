import SwiftUI
import NetSetCore

struct LocationsWorkspaceView: View {
    @ObservedObject var controller: NetSetAppController

    @State private var newLocationName = ""
    @State private var locationToDelete: NetworkLocation?

    private var locations: [NetworkLocation] {
        controller.snapshot?.locations ?? []
    }

    private var canCreate: Bool {
        let trimmed = newLocationName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && !locations.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                CardSurface {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeaderLabel(
                            title: "macOS 原生系统位置（Location）",
                            subtitle: "影响全局所有网卡、代理与 DNS 设置",
                            systemImage: "mappin.and.ellipse"
                        )
                        Text("提示：切换系统位置会同步修改 macOS 网络偏好设置；如果你只想单独切换外接调试口而不中断 Wi-Fi，请使用「设备方案」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            TextField("新建位置名称，如：客户现场 / 机房离线", text: $newLocationName)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 320)
                            Button {
                                let name = newLocationName.trimmingCharacters(in: .whitespacesAndNewlines)
                                Task {
                                    await controller.createLocation(name: name)
                                    if controller.errorMessage == nil {
                                        newLocationName = ""
                                    }
                                }
                            } label: {
                                Label("创建位置", systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canCreate)
                        }
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14)], spacing: 14) {
                    ForEach(locations) { location in
                        let isActive = location.id == controller.snapshot?.activeLocationID
                        CardSurface(highlightColor: isActive ? .green : nil) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(alignment: .top) {
                                    Image(systemName: isActive ? "checkmark.circle.fill" : "mappin.circle")
                                        .font(.title2)
                                        .foregroundStyle(isActive ? .green : .secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(location.name)
                                            .font(.headline)
                                        Text(location.interfaceSummary.isEmpty ? "自定义网络位置" : location.interfaceSummary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isActive {
                                        StatusPill(text: "使用中", color: .green, showDot: true)
                                    }
                                }

                                HStack {
                                    if !isActive {
                                        Button("切换到此位置") {
                                            Task { await controller.switchLocation(to: location.id) }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    } else {
                                        Text("当前系统活动位置")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Button(role: .destructive) {
                                        locationToDelete = location
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(isActive)
                                    .help(isActive ? "不能删除当前使用中的位置" : "删除此位置")
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .confirmationDialog(
            "确认删除位置「\(locationToDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { locationToDelete != nil },
                set: { if !$0 { locationToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除位置", role: .destructive) {
                if let loc = locationToDelete {
                    Task { await controller.deleteLocation(id: loc.id) }
                }
                locationToDelete = nil
            }
            Button("取消", role: .cancel) {
                locationToDelete = nil
            }
        }
    }
}
