import SwiftUI
import BFGCore

struct ContentView: View {
    @EnvironmentObject private var transport: BLETransport
    @EnvironmentObject private var session: VehicleSession

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    connectionCard
                    if session.isAuthenticated {
                        meterCard
                        profileCard
                    }
                    logCard
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("BFG 电量")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - Connection

    private var connectionCard: some View {
        Card(title: "连接车辆") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Circle()
                        .fill(session.isAuthenticated ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(session.authState.displayText)
                        .font(.subheadline)
                }

                if let vehicle = transport.connectedVehicle {
                    Text(VehicleModelCatalog.describe(serial: vehicle.serial ?? vehicle.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !session.isAuthenticated {
                    Button {
                        if transport.isScanning {
                            transport.stopScan()
                        } else {
                            transport.startScan()
                        }
                    } label: {
                        Label(
                            transport.isScanning ? "停止扫描" : "扫描车辆",
                            systemImage: "antenna.radiowaves.left.and.right"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    ForEach(transport.discovered) { vehicle in
                        Button {
                            Task {
                                await session.connectAndAuthenticate(
                                    vehicle: vehicle,
                                    allowPairing: true
                                )
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(VehicleModelCatalog.describe(
                                        serial: vehicle.serial ?? vehicle.name
                                    ))
                                    .font(.subheadline.weight(.medium))
                                    Text(vehicle.name)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(vehicle.rssi) dBm")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    Button("断开连接", role: .destructive) {
                        transport.disconnect()
                    }
                    .buttonStyle(.bordered)
                }

                if let error = session.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: - Meter

    private var meterCard: some View {
        Card(title: "计量模块") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(session.stateOfCharge.map { "\($0)" } ?? "—")
                        .font(.system(size: 56, weight: .semibold, design: .rounded))
                    Text("%")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                if let profile = session.currentProfile {
                    HStack {
                        Text("当前档位")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(profile.descriptionText)
                            .fontWeight(.medium)
                    }
                    .font(.subheadline)

                    Text(String(format: "profile = 0x%02X", profile.raw))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Button {
                    Task { await session.readMeter() }
                } label: {
                    Label("刷新读数", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Profile

    @State private var selectedVoltage = 72
    @State private var selectedChoice: BFGProfileChoice?
    @State private var showWriteConfirm = false

    private var profileCard: some View {
        Card(title: "容量与电压档位") {
            VStack(alignment: .leading, spacing: 14) {
                Picker("额定电压", selection: $selectedVoltage) {
                    Text("72V").tag(72)
                    Text("60V").tag(60)
                    Text("48V").tag(48)
                }
                .pickerStyle(.segmented)

                let choices = BFGProfiles.choices(forNominalVoltage: selectedVoltage)
                Menu {
                    ForEach(choices) { choice in
                        Button(choice.capacityText) {
                            selectedChoice = choice
                        }
                    }
                } label: {
                    HStack {
                        Text("目标容量")
                        Spacer()
                        Text(selectedChoice?.capacityText ?? "选择")
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    showWriteConfirm = true
                } label: {
                    Label("写入并回读校验", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedChoice == nil)
                .confirmationDialog(
                    "写入会改变计量模块的容量档位",
                    isPresented: $showWriteConfirm,
                    titleVisibility: .visible
                ) {
                    Button("确认写入", role: .destructive) {
                        guard let choice = selectedChoice else { return }
                        Task {
                            do {
                                try await session.writeProfile(choice.profile)
                            } catch {
                                await MainActor.run {
                                    session.lastError = error.localizedDescription
                                }
                            }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("写入后电量与续航的换算基准会改变。若数值不对，可随时改回原档位。")
                }

                Text("容量表最大 55Ah。若实际电池为 60Ah，选择最接近的档位，实际续航会比显示略长。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Log

    @State private var logExpanded = false

    private var logCard: some View {
        Card(title: "运行日志") {
            VStack(alignment: .leading, spacing: 8) {
                if logExpanded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(session.log.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption2.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(height: 220)
                }
                Button(logExpanded ? "收起" : "展开") {
                    logExpanded.toggle()
                }
                .font(.caption)
            }
        }
    }
}

private struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}
