import AppKit
import SwiftUI

struct RecentChangesView: View {
    @ObservedObject var store: RecentChangesStore
    let openFileInFinder: (FileChange) -> Void
    @State private var hoveredPosition: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recent Changes")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, 16)

            let changes = store.snapshot
            if changes.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        // Reuse a bounded set of positions as new events replace old ones.
                        ForEach(0..<RecentChangesStore.capacity, id: \.self) { position in
                            if position < changes.count {
                                let change = changes[position]
                                Button {
                                    openFileInFinder(change)
                                } label: {
                                    FileChangeRow(change: change, isHovered: hoveredPosition == position)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Click to reveal in Finder")
                                .onHover { hovering in
                                    if hovering {
                                        hoveredPosition = position
                                    } else if hoveredPosition == position {
                                        hoveredPosition = nil
                                    }
                                }
                                .onDisappear {
                                    if hoveredPosition == position {
                                        hoveredPosition = nil
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: min(CGFloat(changes.count) * 36, 216))
            }
        }
        .background {
            MenuWindowVisibility { visible in
                store.setPresented(visible)
                if !visible, hoveredPosition != nil {
                    hoveredPosition = nil
                }
            }
        }
    }

    private var emptyState: some View {
        HStack {
            Spacer()
            VStack(spacing: 4) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.title2)
                    .foregroundColor(.secondary)
                Text("No recent changes")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 20)
            Spacer()
        }
    }
}

struct FileChangeRow: View {
    let change: FileChange
    let isHovered: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: change.operation.icon)
                .foregroundColor(change.operation.color)
                .font(.system(size: 12))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                // Profile name + filename on same line
                HStack(spacing: 0) {
                    if !change.profileName.isEmpty {
                        Text(change.profileName)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 50, alignment: .leading)  // Compact profile name
                            .fixedSize(horizontal: false, vertical: false)

                        Text(" - ")
                            .font(.system(size: 11, weight: .medium))
                            .fixedSize()
                    }

                    Text(change.fileName)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)  // Give filename more space
                }

                Text(change.directory)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            Spacer()

            Text(change.timestamp, formatter: Self.timeFormatter)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isHovered ? Color.primary.opacity(0.1) : Color.primary.opacity(0.03))
        .cornerRadius(4)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

@MainActor
struct MenuWindowAttachment {
    private var generation: UInt64 = 0

    mutating func begin() -> UInt64 {
        generation &+= 1
        return generation
    }

    mutating func invalidate() {
        generation &+= 1
    }

    func ifCurrent(_ attachment: UInt64, read: () -> Void) {
        guard attachment == generation else { return }
        read()
    }
}

@MainActor
private struct MenuWindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        Probe(onChange: onChange)
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.dismantle()
    }

    final class Probe: NSView {
        var onChange: (Bool) -> Void
        private var isPresented = false
        private var isDismantled = false
        private var attachment = MenuWindowAttachment()

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow {
                detach()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !isDismantled, let window else { return }
            let mountedAttachment = attachment.begin()
            let notifications: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.willCloseNotification
            ]
            for name in notifications {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowVisibilityChanged), name: name, object: window
                )
            }
            // A window can already be ordered in when SwiftUI mounts this view.
            // Recheck after the mount transaction, where state can be published.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.attachment.ifCurrent(mountedAttachment) {
                    self.report(window.isVisible)
                }
            }
        }

        func dismantle() {
            isDismantled = true
            detach()
        }

        private func detach() {
            attachment.invalidate()
            NotificationCenter.default.removeObserver(self)
            report(false)
        }

        @objc private func windowVisibilityChanged(_ notification: Notification) {
            guard let window, notification.object as? NSWindow === window else { return }
            report(notification.name != NSWindow.willCloseNotification && window.isVisible)
        }

        private func report(_ visible: Bool) {
            guard visible != isPresented else { return }
            isPresented = visible
            onChange(visible)
        }
    }
}

#Preview {
    RecentChangesView(store: RecentChangesStore(), openFileInFinder: { _ in })
        .frame(width: 320)
}
