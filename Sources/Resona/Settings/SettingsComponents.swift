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
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let statusText, !statusText.isEmpty {
                Text(statusText)
                    .font(.caption2.weight(.semibold))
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
        .padding(.vertical, 2)
    }
}

/// Clearly framed, unmistakably editable text field for grouped macOS Settings forms.
struct SettingsInputField: View {
    let title: String
    @Binding var text: String
    var prompt: String = ""
    var monospaced: Bool = false

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(monospaced ? .callout.monospaced() : .callout)
                .focused($isFocused)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Color(nsColor: .textBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            isFocused ? Theme.accent : Color.primary.opacity(0.16),
                            lineWidth: isFocused ? 1.5 : 1
                        )
                )
        }
        .padding(.vertical, 2)
    }
}

/// Clearly framed secret / API-key input with reveal/hide eye toggle.
struct SettingsSecretField: View {
    let title: String
    @Binding var text: String
    var prompt: String = "••••••••"

    @State private var revealed = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Circle()
                    .fill(text.isEmpty ? Color.secondary.opacity(0.35) : Color.green)
                    .frame(width: 6, height: 6)
                Spacer()
            }
            HStack(spacing: 8) {
                Group {
                    if revealed {
                        TextField(prompt, text: $text)
                    } else {
                        SecureField(prompt, text: $text)
                    }
                }
                .textFieldStyle(.plain)
                .font(.callout.monospaced())
                .focused($isFocused)

                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isFocused ? Theme.accent : Color.primary.opacity(0.16),
                        lineWidth: isFocused ? 1.5 : 1
                    )
            )
        }
        .padding(.vertical, 2)
    }
}

/// Clearly framed directory / file path editor with Finder browse button.
struct SettingsPathField: View {
    let title: String
    @Binding var path: String
    var placeholder: String = ""
    var chooseFiles: Bool = false
    var chooseDirectories: Bool = true
    let chooseButtonTitle: String
    var resetTitle: String? = nil
    var onReset: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField(placeholder, text: $path)
                    .textFieldStyle(.plain)
                    .font(.caption.monospaced())
                    .focused($isFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(
                                isFocused ? Theme.accent : Color.primary.opacity(0.16),
                                lineWidth: isFocused ? 1.5 : 1
                            )
                    )

                Button(chooseButtonTitle) {
                    pickPath()
                }
                .buttonStyle(SoftButtonStyle())
                .controlSize(.small)

                if let resetTitle, let onReset, !path.isEmpty {
                    Button(resetTitle, action: onReset)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
