import SwiftUI
import TypelessSwitchboardCore

// MARK: - v4.0.0 界面架构
//
// 导航从「5 个平级 tab」改成「侧边栏 + 6 个页面」：
//   总览 / 会员 / 号池 / 额度守护 / 注册与邮箱 / 自检排障
//
// 核心原则：**会员是会员，号池是号池**。
//   * 会员页只放「仍在 3 天 Pro 试用期」的号 —— 当前用的会员号、会员备用号、轮换规则；
//   * 号池页只放免费档的号（试用过期后自动转入这里）—— 搜索、筛选、详情、批处理工具；
//   * 两者不再混在同一个列表里，用户一眼就能看出「我现在用的是不是会员号」。

enum SwitchboardTab: String, Hashable, CaseIterable, Identifiable {
    case overview
    case membership
    case pool
    case egress
    case quotaGuard
    case registration
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "总览"
        case .membership: return "会员"
        case .pool: return "号池"
        case .egress: return "独立出口"
        case .quotaGuard: return "额度守护"
        case .registration: return "注册与邮箱"
        case .diagnostics: return "自检排障"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .membership: return "crown.fill"
        case .pool: return "person.3.fill"
        case .egress: return "lock.shield.fill"
        case .quotaGuard: return "shield.lefthalf.filled"
        case .registration: return "envelope.badge.fill"
        case .diagnostics: return "stethoscope"
        }
    }

    var subtitle: String {
        switch self {
        case .overview: return "现在用的是什么号 · 还剩多少 · 下一步"
        case .membership: return "3 天 Pro 试用号 · 到期换新 · 备用会员号"
        case .pool: return "免费号（2000 字/周）· 过期会员也落在这里"
        case .egress: return "每号独立节点与端口 · 浏览器/注册出口 IP 隔离"
        case .quotaGuard: return "自动巡检 · 阈值 · 实时监听"
        case .registration: return "MoeMail · 注册新会员号"
        case .diagnostics: return "权限 · 日志 · 排障"
        }
    }
}

// MARK: - 设计系统（卡片 / 配额条 / 统计块 / 状态标签）

/// 统一卡片容器：干净的白底（深色模式自动适配）、14pt 圆角、细边 + 轻阴影。
struct SettingsCard<Content: View>: View {
    let title: String
    let symbolName: String
    var footnote: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbolName)
                .font(.headline)
                .foregroundStyle(.primary)

            content

            if let footnote, !footnote.isEmpty {
                Text(footnote)
                    .font(.caption2)
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
    }
}

/// 页面标题条。
struct TabHeading: View {
    let title: String
    let subtitle: String
    let symbolName: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbolName)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(
                    LinearGradient(
                        colors: [Color.indigo, Color.purple],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.weight(.bold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }
}

/// 一行「标签 = 值」的只读信息行。
struct InfoLine: View {
    let label: String
    let value: String
    var color: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .foregroundStyle(color)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

/// 一行可换行的提示文本。
struct NoteLine: View {
    let text: String
    var color: Color = .secondary
    var lineLimit: Int = 3

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .lineLimit(lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 圆角配额进度条（替代系统 ProgressView，更细、更好看）。
struct QuotaBar: View {
    let progress: Double
    var tint: Color = .green
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(0, min(progress, 1)) * geo.size.width)
            }
        }
        .frame(height: height)
    }
}

/// 小统计块：大数字 + 标题 + 副标题。
struct StatCard: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    let symbolName: String
    var tint: Color = .indigo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)
                    .background(tint.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text(value)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
    }
}

/// 状态小标签。
struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

/// 侧边栏导航项。
struct SidebarItem: View {
    let tab: SwitchboardTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 22)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
