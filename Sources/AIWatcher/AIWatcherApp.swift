import SwiftUI
import AppKit
import DynamicNotchKit
import Combine

// Shared controller so views can trigger expand/compact
@MainActor
final class NotchController: ObservableObject {
    @Published var isExpanded = false
    var expandAction: (() -> Void)?
    var compactAction: (() -> Void)?

    func expand() {
        guard !isExpanded else { return }
        isExpanded = true
        expandAction?()
    }

    func compact() {
        guard isExpanded else { return }
        isExpanded = false
        compactAction?()
    }
}

@main
struct AIWatcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor = SessionMonitor()
    private var controller = NotchController()
    private var notch: DynamicNotch<ExpandedView, CompactLeadingView, CompactTrailingView>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        monitor.start()

        notch = DynamicNotch(
            hoverBehavior: [.keepVisible],
            style: .auto
        ) {
            ExpandedView(monitor: self.monitor, controller: self.controller)
        } compactLeading: {
            CompactLeadingView(monitor: self.monitor, controller: self.controller)
        } compactTrailing: {
            CompactTrailingView(monitor: self.monitor, controller: self.controller)
        }

        controller.expandAction = { [weak self] in
            Task { await self?.notch?.expand() }
        }
        controller.compactAction = { [weak self] in
            Task { await self?.notch?.compact() }
        }

        Task {
            await notch?.compact()
        }
    }
}

// MARK: - Compact Leading (left of notch)

struct CompactLeadingView: View {
    @ObservedObject var monitor: SessionMonitor
    @ObservedObject var controller: NotchController

    var body: some View {
        let count = monitor.needsAttentionCount
        let total = monitor.sessions.filter(\.isRunning).count
        let color: Color = count > 0 ? .orange : total > 0 ? .blue : .gray

        Image(systemName: "terminal.fill")
            .font(.system(size: 12))
            .foregroundStyle(color)
            .onHover { hovering in
                if hovering { controller.expand() }
            }
    }
}

// MARK: - Compact Trailing (right of notch)

struct CompactTrailingView: View {
    @ObservedObject var monitor: SessionMonitor
    @ObservedObject var controller: NotchController

    var body: some View {
        let count = monitor.needsAttentionCount
        let total = monitor.sessions.filter(\.isRunning).count

        Group {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.orange)
            } else if total > 0 {
                Text("\(total)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.blue)
            } else {
                Text("–")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.gray)
            }
        }
        .onHover { hovering in
            if hovering { controller.expand() }
        }
    }
}

// MARK: - Expanded View

struct ExpandedView: View {
    @ObservedObject var monitor: SessionMonitor
    @ObservedObject var controller: NotchController

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "terminal")
                    .foregroundStyle(.white)
                Text("AI Watcher")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    controller.compact()
                } label: {
                    Image(systemName: "chevron.up.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.gray)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider().background(Color.white.opacity(0.1))

            if monitor.sessions.isEmpty {
                VStack(spacing: 8) {
                    Text("No active sessions")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.gray)
                }
                .frame(height: 80)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(monitor.sessions) { session in
                            SessionRowView(session: session) {
                                monitor.dismiss(session)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 250)
            }

            Divider().background(Color.white.opacity(0.1))

            if let usage = monitor.codexUsage {
                CodexUsageView(usage: usage)
                Divider().background(Color.white.opacity(0.1))
            }

            HStack {
                if monitor.needsAttentionCount > 0 {
                    Button("Dismiss All") { monitor.dismissAll() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.gray)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.gray)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(width: 300)
        .onHover { hovering in
            if !hovering { controller.compact() }
        }
    }
}

struct CodexUsageView: View {
    let usage: CodexUsageLimits

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fiveHour = usage.fiveHour {
                usageRow("5h", icon: "clock", window: fiveHour)
            }
            if let weekly = usage.weekly {
                usageRow("Week", icon: "calendar", window: weekly)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func usageRow(_ title: String, icon: String, window: UsageWindow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
                .foregroundStyle(.gray)

            Text("\(title) \(Int(window.remainingPercent.rounded()))% left")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))

            Spacer(minLength: 12)

            if window.resetsAt > .now {
                Text("resets \(window.resetsAt, style: .relative)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.gray)
                    .lineLimit(1)
            } else {
                Text("resets soon")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.gray)
            }
        }
    }
}

// MARK: - Session Row

struct SessionRowView: View {
    let session: SessionInfo
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Text(session.projectName)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)

                    Text("·")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.gray)

                    Text(session.statusLabel)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(session.needsAttention ? .orange : .gray)
                        .lineLimit(1)

                    Text("·")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.gray)

                    Text(session.agent.displayName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.gray)
                        .lineLimit(1)
                }
            }

            Spacer()

            if session.needsAttention {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.gray)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(session.needsAttention ? Color.orange.opacity(0.15) : Color.white.opacity(0.05))
        )
    }

    var statusColor: Color {
        if !session.isRunning { return .gray }
        switch session.status {
        case .permissionNeeded, .hasQuestion:
            return .orange
        case .idle:
            return .yellow
        case .working:
            return .blue
        case .unknown:
            return .gray
        }
    }
}
