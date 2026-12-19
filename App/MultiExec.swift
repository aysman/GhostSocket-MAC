import SwiftUI

extension Notification.Name {
    static let ghostSocketMultiExecInput = Notification.Name("ghostSocketMultiExecInput")
}

enum MultiExecLayout: String, CaseIterable, Identifiable {
    // 2 panes
    case twoSideBySide
    case twoStacked
    // 3 panes
    case threeTwoTopOneBottom
    case threeOneTopTwoBottom
    case threeOneLeftTwoRight
    case threeTwoLeftOneRight
    // 4 panes
    case fourGrid2x2
    case fourColumns
    case fourRows

    var id: String { rawValue }

    var label: String {
        switch self {
        case .twoSideBySide: return "1×2"
        case .twoStacked: return "2×1"
        case .threeTwoTopOneBottom: return "2 + 1"
        case .threeOneTopTwoBottom: return "1 + 2"
        case .threeOneLeftTwoRight: return "1 | 2"
        case .threeTwoLeftOneRight: return "2 | 1"
        case .fourGrid2x2: return "2×2"
        case .fourColumns: return "1×4"
        case .fourRows: return "4×1"
        }
    }

    static func options(for count: Int) -> [MultiExecLayout] {
        switch count {
        case 2: return [.twoSideBySide, .twoStacked]
        case 3: return [.threeTwoTopOneBottom, .threeOneTopTwoBottom, .threeOneLeftTwoRight, .threeTwoLeftOneRight]
        case 4: return [.fourGrid2x2, .fourColumns, .fourRows]
        default: return []
        }
    }

    static func resolved(raw: String, count: Int) -> MultiExecLayout {
        let valid = options(for: count)
        if let match = MultiExecLayout(rawValue: raw), valid.contains(match) {
            return match
        }
        return valid.first ?? .fourGrid2x2
    }
}

struct MultiExecLayoutIcon: View {
    let layout: MultiExecLayout
    let isSelected: Bool

    private var fill: Color { isSelected ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.22) }
    private var stroke: Color { isSelected ? Color.accentColor : Color.secondary.opacity(0.55) }

    var body: some View {
        Group {
            switch layout {
            case .twoSideBySide:
                HStack(spacing: 2) { box; box }
            case .twoStacked:
                VStack(spacing: 2) { box; box }
            case .threeTwoTopOneBottom:
                VStack(spacing: 2) {
                    HStack(spacing: 2) { box; box }
                    box
                }
            case .threeOneTopTwoBottom:
                VStack(spacing: 2) {
                    box
                    HStack(spacing: 2) { box; box }
                }
            case .threeOneLeftTwoRight:
                HStack(spacing: 2) {
                    box
                    VStack(spacing: 2) { box; box }
                }
            case .threeTwoLeftOneRight:
                HStack(spacing: 2) {
                    VStack(spacing: 2) { box; box }
                    box
                }
            case .fourGrid2x2:
                VStack(spacing: 2) {
                    HStack(spacing: 2) { box; box }
                    HStack(spacing: 2) { box; box }
                }
            case .fourColumns:
                HStack(spacing: 2) { box; box; box; box }
            case .fourRows:
                VStack(spacing: 2) { box; box; box; box }
            }
        }
        .padding(4)
        .frame(width: 56, height: 38)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .stroke(stroke, lineWidth: isSelected ? 2 : 1)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
                )
        )
    }

    private var box: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(stroke.opacity(0.8), lineWidth: 0.75))
    }
}

struct MultiExecPickerSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private let maxSessions = 4

    private var eligibleSessions: [Session] {
        model.sessions.filter { $0.kind == .ssh || $0.kind == .telnet }
    }

    private var selectedSessions: [Session] {
        model.multiExecSessionIDs.compactMap { id in
            model.sessions.first { $0.id == id }
        }
    }

    private var currentLayout: MultiExecLayout {
        MultiExecLayout.resolved(raw: model.multiExecLayoutRaw, count: model.multiExecSessionIDs.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "square.grid.2x2")
                    .font(.title2)
                Text("MultiExec")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(model.multiExecSessionIDs.count) / \(maxSessions)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text("Select up to 4 open terminal sessions to tile and control simultaneously.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Divider()

            if eligibleSessions.isEmpty {
                Text("No open SSH or Telnet sessions.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(eligibleSessions) { session in
                            let isSelected = model.multiExecSessionIDs.contains(session.id)
                            let isDisabled = !isSelected && model.multiExecSessionIDs.count >= maxSessions
                            Toggle(isOn: Binding(
                                get: { isSelected },
                                set: { checked in
                                    if checked {
                                        if !model.multiExecSessionIDs.contains(session.id),
                                           model.multiExecSessionIDs.count < maxSessions {
                                            model.multiExecSessionIDs.append(session.id)
                                        }
                                    } else {
                                        model.multiExecSessionIDs.removeAll { $0 == session.id }
                                    }
                                    let resolved = MultiExecLayout.resolved(
                                        raw: model.multiExecLayoutRaw,
                                        count: model.multiExecSessionIDs.count
                                    )
                                    model.multiExecLayoutRaw = resolved.rawValue
                                }
                            )) {
                                HStack(spacing: 8) {
                                    Text(session.title)
                                        .fontWeight(.medium)
                                    Text(session.node.hostname)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(isDisabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }

            if model.multiExecSessionIDs.count >= 2 {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Layout")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        ForEach(MultiExecLayout.options(for: model.multiExecSessionIDs.count)) { layout in
                            let isSelected = currentLayout == layout
                            Button {
                                model.multiExecLayoutRaw = layout.rawValue
                            } label: {
                                VStack(spacing: 4) {
                                    MultiExecLayoutIcon(layout: layout, isSelected: isSelected)
                                    Text(layout.label)
                                        .font(.caption2)
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Slot assignment")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(Array(model.multiExecSessionIDs.indices), id: \.self) { index in
                        HStack(spacing: 8) {
                            Text("Slot \(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .leading)

                            Picker("", selection: Binding(
                                get: { model.multiExecSessionIDs[index] },
                                set: { newID in
                                    guard newID != model.multiExecSessionIDs[index] else { return }
                                    if let otherIndex = model.multiExecSessionIDs.firstIndex(of: newID) {
                                        model.multiExecSessionIDs.swapAt(index, otherIndex)
                                    } else {
                                        model.multiExecSessionIDs[index] = newID
                                    }
                                }
                            )) {
                                ForEach(selectedSessions) { session in
                                    Text(session.title).tag(session.id)
                                }
                            }
                            .labelsHidden()
                        }
                    }
                }
            }

            Divider()

            HStack {
                if model.isMultiExecActive {
                    Button("Exit MultiExec", role: .destructive) {
                        model.isMultiExecActive = false
                        model.multiExecBroadcastEnabled = false
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Start MultiExec") {
                    model.multiExecLayoutRaw = currentLayout.rawValue
                    model.multiExecBroadcastEnabled = true
                    model.isMultiExecActive = true
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.multiExecSessionIDs.count < 2)
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

struct MultiExecGridView: View {
    @ObservedObject var model: AppModel
    let fontSize: Double

    private var activeSessions: [Session] {
        model.multiExecSessionIDs.compactMap { id in
            model.sessions.first { $0.id == id }
        }
    }

    private var layout: MultiExecLayout {
        MultiExecLayout.resolved(raw: model.multiExecLayoutRaw, count: activeSessions.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .foregroundStyle(model.multiExecBroadcastEnabled ? Color.accentColor : .secondary)
                Text("MultiExec (\(activeSessions.count))")
                    .font(.caption.weight(.semibold))

                Toggle("Broadcast input", isOn: $model.multiExecBroadcastEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Spacer()

                Button("Layout & Sessions...") {
                    model.isMultiExecPickerPresented = true
                }
                .controlSize(.small)

                Button("Exit MultiExec") {
                    model.isMultiExecActive = false
                    model.multiExecBroadcastEnabled = false
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(model.multiExecBroadcastEnabled ? 0.12 : 0.04))

            Divider()

            gridContent
        }
        .onAppear { MultiExecKeyBroadcaster.shared.start(model: model) }
        .onDisappear { MultiExecKeyBroadcaster.shared.stop() }
    }

    @ViewBuilder
    private var gridContent: some View {
        let items = activeSessions
        if items.count < 2 {
            Text("Select at least 2 sessions for MultiExec.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch layout {
            case .twoSideBySide:
                HStack(spacing: 2) { pane(for: items[0]); pane(for: items[1]) }
            case .twoStacked:
                VStack(spacing: 2) { pane(for: items[0]); pane(for: items[1]) }
            case .threeTwoTopOneBottom:
                VStack(spacing: 2) {
                    HStack(spacing: 2) { pane(for: items[0]); pane(for: items[1]) }
                    pane(for: items[2])
                }
            case .threeOneTopTwoBottom:
                VStack(spacing: 2) {
                    pane(for: items[0])
                    HStack(spacing: 2) { pane(for: items[1]); pane(for: items[2]) }
                }
            case .threeOneLeftTwoRight:
                HStack(spacing: 2) {
                    pane(for: items[0])
                    VStack(spacing: 2) { pane(for: items[1]); pane(for: items[2]) }
                }
            case .threeTwoLeftOneRight:
                HStack(spacing: 2) {
                    VStack(spacing: 2) { pane(for: items[0]); pane(for: items[1]) }
                    pane(for: items[2])
                }
            case .fourGrid2x2:
                VStack(spacing: 2) {
                    HStack(spacing: 2) { pane(for: items[0]); pane(for: items[1]) }
                    HStack(spacing: 2) { pane(for: items[2]); pane(for: items[3]) }
                }
            case .fourColumns:
                HStack(spacing: 2) {
                    pane(for: items[0]); pane(for: items[1]); pane(for: items[2]); pane(for: items[3])
                }
            case .fourRows:
                VStack(spacing: 2) {
                    pane(for: items[0]); pane(for: items[1]); pane(for: items[2]); pane(for: items[3])
                }
            }
        }
    }

    private func pane(for session: Session) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.multiExecBroadcastEnabled ? Color.green : Color.secondary)
                    .frame(width: 6, height: 6)
                Text(session.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(session.node.hostname)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(nsColor: .controlBackgroundColor))

            TerminalContainer(
                session: session,
                isActive: true,
                fontSize: fontSize,
                theme: model.terminalTheme,
                cursorBlinkSpeed: model.cursorBlinkSpeed,
                optionAsMetaKey: model.optionAsMetaKey,
                scrollbackLines: model.scrollbackLines,
                onTitleChange: { newTitle in
                    model.updateTitleFromTerminal(session.id, newTitle)
                },
                onEnded: { model.sessionEnded(session.id) },
                onMultiExecInput: { _ in }
            )
        }
        .overlay(
            Rectangle()
                .stroke(model.multiExecBroadcastEnabled ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }
}

@MainActor
final class MultiExecKeyBroadcaster {
    static let shared = MultiExecKeyBroadcaster()

    private var monitor: Any?
    private var isBroadcasting = false
    private weak var model: AppModel?

    func start(model: AppModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.isBroadcasting else { return event }
            guard let model = self.model,
                  model.isMultiExecActive,
                  model.multiExecBroadcastEnabled,
                  let responder = event.window?.firstResponder as? MRNGTerminalView else {
                return event
            }

            let targetIDs = model.multiExecSessionIDs
            guard let sourceID = targetIDs.first(where: {
                TerminalHostCache.shared.entry(for: $0)?.host.content === responder
            }) else {
                return event
            }

            self.isBroadcasting = true
            defer { self.isBroadcasting = false }

            let bytes = Self.bytes(for: event)
            guard !bytes.isEmpty else { return event }

            for targetID in targetIDs where targetID != sourceID {
                guard let targetTerm = TerminalHostCache.shared.entry(for: targetID)?.host.content else {
                    continue
                }
                if targetTerm.process.running {
                    targetTerm.process.send(data: bytes[...])
                }
            }
            return event
        }
    }


    private static func bytes(for event: NSEvent) -> [UInt8] {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Handle Command shortcuts (Cmd+V broadcasts pasteboard; ignore other Cmd+... shortcuts)
        if flags.contains(.command) {
            if !flags.contains(.control),
               !flags.contains(.option),
               event.charactersIgnoringModifiers?.lowercased() == "v",
               let pasteText = NSPasteboard.general.string(forType: .string),
               !pasteText.isEmpty {
                let normalized = pasteText
                    .replacingOccurrences(of: "\r\n", with: "\r")
                    .replacingOccurrences(of: "\n", with: "\r")
                return Array(normalized.utf8)
            }
            return []
        }

        // Special keys by keyCode
        switch event.keyCode {
        case 36, 76: return [0x0D]                 // Return / Enter
        case 48:     return [0x09]                 // Tab
        case 51:     return [0x7F]                 // Backspace
        case 53:     return [0x1B]                 // Escape
        case 123:    return [0x1B, 0x5B, 0x44]     // Left arrow
        case 124:    return [0x1B, 0x5B, 0x43]     // Right arrow
        case 125:    return [0x1B, 0x5B, 0x42]     // Down arrow
        case 126:    return [0x1B, 0x5B, 0x41]     // Up arrow
        default:     break
        }
        guard let chars = event.characters, !chars.isEmpty else { return [] }
        return Array(chars.utf8)
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
