import AppKit
import SwiftUI

/// Top summary banner giving every settings page a consistent visual anchor
/// and live status pill.
struct SettingsPageHeader: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    var statusText: String? = nil
    var statusColor: Color = .secondary

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .font(Theme.TypeScale.pageSubtitleTitle)
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.TypeScale.pageSubtitleTitle)
                Text(subtitle)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let statusText, !statusText.isEmpty {
                Text(statusText)
                    .font(Theme.TypeScale.metaCaptionSemibold)
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(statusColor.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule().stroke(statusColor.opacity(0.28), lineWidth: 1)
                    )
                    .fixedSize()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }
}

/// Unified scroll canvas for all settings pages: owns `ScrollViewReader`
/// directly around `ScrollView` so both top anchor-bar quick jumps and sidebar
/// search jumps scroll reliably without nesting issues.
struct SettingsPageCanvas<Content: View>: View {
    var scrollRequest: SettingsScrollRequest? = nil
    var page: String = ""
    var onScrollConsumed: ((Int) -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    content()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 880, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .onAppear { dispatchScroll(proxy: proxy) }
            .onChange(of: scrollRequest) { _, _ in
                dispatchScroll(proxy: proxy)
            }
        }
    }

    private func dispatchScroll(proxy: ScrollViewProxy) {
        guard let request = scrollRequest, request.page == page else { return }
        let anchor: UnitPoint = request.targetID.hasPrefix("section.") ? .top : .center
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeInOut(duration: 0.22)) {
                proxy.scrollTo(request.targetID, anchor: anchor)
            }
            onScrollConsumed?(request.nonce)
        }
    }
}

/// Grouped settings card with optional external header + privacy badge.
struct SettingsCard<Content: View, Header: View>: View {
    let content: Content
    let header: Header

    init(
        @ViewBuilder content: () -> Content,
        @ViewBuilder header: () -> Header
    ) {
        self.content = content()
        self.header = header()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Theme.surface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
        }
    }
}

extension SettingsCard where Header == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() })
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        Divider().opacity(0.45)
    }
}

/// Standard settings row separating the left Key label from the right Control.
struct SettingsControlRow<Control: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.TypeScale.listRowRegular)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 2)
    }
}

/// AppKit-backed single-line text / secret field:
/// - Never wraps onto multiple lines
/// - Scrolls horizontally cleanly for long URLs, API keys, and file paths
/// - Never pushes window width past bounds
/// - Focuses cleanly when clicking anywhere in the surrounding bordered box
struct SettingsNativeTextField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    var isSecure: Bool = false
    var monospaced: Bool = false
    @Binding var isFocused: Bool
    var onSubmit: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> PaddedFieldContainer {
        let field: NSTextField = isSecure ? NSSecureTextField() : NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.placeholderString = prompt
        field.font = monospaced
            ? Theme.TypeScale.settingsMonoNS
            : Theme.TypeScale.settingsFieldNS
        field.textColor = .labelColor
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.stringValue = text
        context.coordinator.textField = field
        return PaddedFieldContainer(field: field)
    }

    func updateNSView(_ nsView: PaddedFieldContainer, context: Context) {
        let field = nsView.field
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.placeholderString != prompt {
            field.placeholderString = prompt
        }
        let targetFont: NSFont = monospaced
            ? Theme.TypeScale.settingsMonoNS
            : Theme.TypeScale.settingsFieldNS
        if field.font != targetFont {
            field.font = targetFont
        }
    }

    final class PaddedFieldContainer: NSView {
        let field: NSTextField

        init(field: NSTextField) {
            self.field = field
            super.init(frame: .zero)
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(field)
            super.mouseDown(with: event)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsNativeTextField
        weak var textField: NSTextField?

        init(parent: SettingsNativeTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            DispatchQueue.main.async {
                self.parent.isFocused = true
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            DispatchQueue.main.async {
                self.parent.isFocused = false
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)),
               let onSubmit = parent.onSubmit {
                onSubmit()
                return true
            }
            return false
        }
    }
}

/// Clickable outer box for a single-line input field so clicking padding anywhere
/// immediately brings focus into the underlying NSTextField.
private struct SettingsInputBox<Trailing: View>: View {
    @Binding var text: String
    let prompt: String
    let isSecure: Bool
    let monospaced: Bool
    @Binding var isFocused: Bool
    var onSubmit: (() -> Void)? = nil
    @ViewBuilder let trailing: () -> Trailing

    @State private var boxID = UUID()

    var body: some View {
        HStack(spacing: 4) {
            SettingsNativeTextField(
                text: $text,
                prompt: prompt,
                isSecure: isSecure,
                monospaced: monospaced,
                isFocused: $isFocused,
                onSubmit: onSubmit
            )
            .id("\(boxID.uuidString)-\(isSecure)")
            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)

            trailing()
                .padding(.trailing, 8)
        }
        .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isFocused ? Theme.accent : Color.primary.opacity(0.22),
                    lineWidth: isFocused ? 1.5 : 1
                )
        )
        .contentShape(Rectangle())
    }
}

/// Separated two-column input row: plain label on the left, dedicated wide single-line
/// bordered box on the right. Never squeezes key and value into the same box.
struct SettingsInputField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    var monospaced: Bool = false
    var labelWidth: CGFloat = 152

    @State private var isFocused = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(title)
                .font(Theme.TypeScale.listRowRegular)
                .foregroundStyle(.primary)
                .frame(width: labelWidth, alignment: .leading)

            SettingsInputBox(
                text: $text,
                prompt: prompt,
                isSecure: false,
                monospaced: monospaced,
                isFocused: $isFocused
            ) {
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Separated two-column secret/API-key row: label + configured dot on left,
/// dedicated wide single-line bordered box with reveal toggle on right.
struct SettingsSecretField: View {
    let title: String
    @Binding var text: String
    var prompt: String = "••••••••"
    var labelWidth: CGFloat = 152

    @State private var revealed = false
    @State private var isFocused = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 6) {
                Text(title)
                    .font(Theme.TypeScale.listRowRegular)
                    .foregroundStyle(.primary)
                Circle()
                    .fill(text.isEmpty ? Color.secondary.opacity(0.35) : Color.green)
                    .frame(width: 6, height: 6)
            }
            .frame(width: labelWidth, alignment: .leading)

            SettingsInputBox(
                text: $text,
                prompt: prompt,
                isSecure: !revealed,
                monospaced: true,
                isFocused: $isFocused
            ) {
                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
        .padding(.vertical, 2)
    }
}

/// Separated two-column path editor: label on left, wide single-line path box +
/// Finder Browse/Reset buttons on right.
struct SettingsPathField: View {
    let title: String
    @Binding var path: String
    var placeholder: String = ""
    var chooseFiles: Bool = false
    var chooseDirectories: Bool = true
    let chooseButtonTitle: String
    var resetTitle: String? = nil
    var onReset: (() -> Void)? = nil
    var labelWidth: CGFloat = 152

    @State private var isFocused = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(title)
                .font(Theme.TypeScale.listRowRegular)
                .foregroundStyle(.primary)
                .frame(width: labelWidth, alignment: .leading)

            HStack(spacing: 8) {
                SettingsInputBox(
                    text: $path,
                    prompt: placeholder,
                    isSecure: false,
                    monospaced: true,
                    isFocused: $isFocused
                ) {
                    if !path.isEmpty {
                        Button {
                            path = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(Theme.TypeScale.toolbarActionRegular)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }

                Button(chooseButtonTitle) {
                    pickPath()
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
                .fixedSize()

                if let resetTitle, let onReset, !path.isEmpty {
                    Button(resetTitle, action: onReset)
                        .buttonStyle(.plain)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func pickPath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = chooseFiles
        panel.canChooseDirectories = chooseDirectories
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = chooseDirectories
        if !path.isEmpty {
            let expanded = NSString(string: path).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded)
        }
        if panel.runModal() == .OK, let url = panel.url {
            path = url.path
        }
    }
}

/// Shared shortcut display + record + reset row (used by Memo & Pet Summon hotkeys).
struct SettingsHotKeyRecorderRow: View {
    let title: String
    let tokens: [String]
    let isRecording: Bool
    let recordLabel: String
    let recordingLabel: String
    let resetLabel: String
    let onToggleRecord: () -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(Theme.TypeScale.listRowRegular)
            Spacer()
            HStack(spacing: 4) {
                ForEach(tokens, id: \.self) { token in
                    Text(token)
                        .font(Theme.TypeScale.toolbarCode.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Theme.subtleFill,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                }
            }
            Button(isRecording ? recordingLabel : recordLabel, action: onToggleRecord)
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
            Button(resetLabel, action: onReset)
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)
        }
    }
}
