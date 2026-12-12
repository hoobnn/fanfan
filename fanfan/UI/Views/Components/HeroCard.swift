//
//  File: HeroCard.swift / 文件：HeroCard.swift
//  Target: fanfan / 目标：fanfan
//
//  Created by haobin on 2026/5/15. / 创建者：haobin，日期：2026/5/15。
//  Description: Top popover summary for temperature and fan status. / 描述：弹出窗口顶部的温度与风扇状态摘要。
//

import SwiftUI

struct HeroCardMetrics: Equatable {
    var maxTemperature: Double
    var currentFanSpeed: Int
    var measuredRPM: [Int?]
    var maxRPM: Int
    var hasBattery: Bool
    var batteryInfo: BatteryInfo
}

struct HeroCard: View {
    var metrics: HeroCardMetrics
    var bladeCount: Int = 5
    /// Fanless Macs (e.g. MacBook Air) hide the blade and fan stats — the card / 中文：无风扇 Mac (e.g. MacBook Air) hide the blade and 风扇 stats — the 卡片
    /// then reads as a plain temperature display. / 中文：then 读取s as a plain 温度 display.
    var showsFan: Bool = true

    @Environment(\.colorScheme) private var scheme

    private var maxTemp: Double { metrics.maxTemperature }
    private var level: TemperatureLevel? { TemperatureLevel.of(maxTemp) }
    private var accent: Color { Theme.accent(for: level, scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(accent)
                            .frame(width: 4.5, height: 4.5)
                            .overlay(Circle().stroke(accent.opacity(0.25), lineWidth: 2.6))
                        Text((level?.label.uppercased() ?? "—"))
                            .font(Theme.label(10, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(Theme.text3)
                        Text("·  " + NSLocalizedString("hero.max_temp", comment: ""))
                            .font(Theme.label(10, weight: .medium))
                            .tracking(0.4)
                            .foregroundStyle(Theme.text4)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(maxTemp > 0 ? String(format: "%.0f", maxTemp) : "—")
                            .font(Theme.display(40, weight: .regular))
                            .foregroundStyle(Theme.heroText(scheme))
                            .contentTransition(.numericText())
                        Text("°C")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.text3)
                    }
                    .padding(.top, 1)
                }
                Spacer(minLength: 0)
                if showsFan {
                    FanBladeView(
                        rpm: metrics.currentFanSpeed,
                        maxRpm: Swift.max(metrics.maxRPM, 6500),
                        bladeCount: bladeCount,
                        accent: accent
                    )
                    .frame(width: 68, height: 68)
                    .background(
                        // Temperature halo — the blade quietly lights its surroundings. / 中文：温度光晕：叶片轻微照亮周围区域。
                        Circle()
                            .fill(accent.opacity(scheme == .dark ? 0.16 : 0.10))
                            .blur(radius: 12)
                            .padding(8)
                    )
                }
            }

            VStack(spacing: 3) {
                HeatBar(value: maxTemp, accent: accent, height: 3)
                HStack {
                    Text("30°").font(Theme.num(9, weight: .medium))
                    Spacer()
                    Text("50°").font(Theme.num(9, weight: .medium))
                    Spacer()
                    Text("70°").font(Theme.num(9, weight: .medium))
                    Spacer()
                    Text("90°").font(Theme.num(9, weight: .medium))
                    Spacer()
                    Text("100°").font(Theme.num(9, weight: .medium))
                }
                .foregroundStyle(Theme.text4)
            }

            if showsFan || metrics.hasBattery {
                Divider()

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                                         count: min(3, max(1, metrics.measuredRPM.count + (metrics.hasBattery ? 1 : 0)))),
                          spacing: 6) {
                    if showsFan {
                        ForEach(metrics.measuredRPM.indices, id: \.self) { index in
                            let name = String(format: NSLocalizedString("fan.number", comment: ""), index + 1)
                            let reading = metrics.measuredRPM[index].map(String.init) ?? "—"
                            stat(icon: "fanblades", title: name, value: reading, unit: "rpm")
                        }
                    }
                    if metrics.hasBattery {
                        let info = metrics.batteryInfo
                        stat(icon: info.isPluggedIn ? "powerplug" : "battery.75percent",
                             title: NSLocalizedString("popover.battery", comment: ""),
                             value: String(info.percentage), unit: "%")
                            .help(info.powerWatts.map {
                                String(format: NSLocalizedString("hero.battery_power", comment: ""), $0)
                            } ?? NSLocalizedString("popover.battery", comment: ""))
                    }
                }
            }
        }
        .padding(12)
        .themedCard()
    }

    private func stat(icon: String, title: String, value: String, unit: String) -> some View {
        VStack(spacing: 3) {
            Label(title, systemImage: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.text2)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(Theme.num(12, weight: .semibold))
                    .foregroundStyle(Theme.text1)
                    .contentTransition(.numericText())
                Text(unit)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.text2)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .accessibilityElement(children: .combine)
    }
}
