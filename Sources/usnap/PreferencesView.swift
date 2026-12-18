import AppKit
import SwiftUI
import UsnapCore

struct PreferencesView: View {
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            // Native macOS Settings Brand Header with Flash.svg emblem
            HStack(spacing: 14) {
                UsnapBrandIcon()
                    .frame(width: 44, height: 44)
                    .shadow(color: Color(red: 0.91, green: 0.98, blue: 0.05).opacity(0.22), radius: 8, y: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("usnap")
                        .font(.system(size: 16, weight: .bold))
                    Text("Ultra-lightweight screenshot & markup for Mac")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Check for Updates") {
                    UpdateService.shared.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text("v\(UpdateService.shared.currentVersion)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .padding(.horizontal, 20)
            .padding(.top, 34)
            .padding(.bottom, 6)

            Form {
                Section("Capture & Saving") {
                    LabeledContent("Save Folder") {
                        HStack(spacing: 8) {
                            Text(shortPath(settings.saveDirectoryPath))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundColor(.secondary)
                            Button("Choose…") {
                                chooseSaveFolder()
                            }
                            .controlSize(.small)
                        }
                    }

                    Picker("Default Format", selection: $settings.defaultFormat) {
                        ForEach(ExportFormat.allCases) { fmt in
                            Text(fmt.label.uppercased()).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Redaction Style", selection: $settings.blurStyle) {
                        Text("Pixelate").tag(BlurStyle.pixelate)
                        Text("Gaussian Blur").tag(BlurStyle.gaussian)
                    }
                    .pickerStyle(.segmented)

                    Toggle("Copy annotated image to clipboard on Save", isOn: $settings.copyOnSave)
                    Toggle("Play shutter sound on capture", isOn: $settings.playCaptureSound)
                }

                Section("Keyboard Shortcuts") {
                    shortcutRow("Capture Area / Square", keys: ["⌥", "⌘", "5"])
                    shortcutRow("Capture Fullscreen", keys: ["⌥", "⌘", "6"])
                    shortcutRow("Open from Clipboard", keys: ["⌥", "⌘", "V"])
                    shortcutRow("Copy Marked Image", keys: ["⌘", "C"])
                    shortcutRow("Quick Save / Save As", keys: ["⌘", "S"])
                    LabeledContent("Annotation Tools") {
                        Text("A Arrow · R Rect · T Text · C Callout · B Blur · K Crop")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 500, height: 645)
        .background(.ultraThinMaterial)
        .preferredColorScheme(.dark)
    }

    private func shortcutRow(_ title: String, keys: [String]) -> some View {
        LabeledContent(title) {
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { k in
                    Text(k)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.primary)
                        .frame(minWidth: 20, minHeight: 20)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.white.opacity(0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(Color.white.opacity(0.16), lineWidth: 0.7)
                        )
                }
            }
        }
    }

    private func shortPath(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = settings.saveDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveDirectoryPath = url.path
        }
    }
}

/// Exact Flash.svg vector mark (neon lime #E8FA0C split circle on pure black #000000)
struct UsnapBrandIcon: View {
    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            let squircle = Path(roundedRect: rect, cornerRadius: size.width * 0.23, style: .continuous)
            ctx.fill(squircle, with: .color(.black))

            let scale = size.width / 1024.0
            let lime = Color(red: 232.0 / 255.0, green: 250.0 / 255.0, blue: 12.0 / 255.0)

            var p1 = Path()
            p1.move(to: CGPoint(x: 704 * scale, y: 207.474 * scale))
            p1.addArc(
                center: CGPoint(x: 512 * scale, y: 512 * scale),
                radius: 360 * scale,
                startAngle: .radians(atan2(207.474 - 512, 704 - 512)),
                endAngle: .radians(atan2(844.500 - 512, 374 - 512)),
                clockwise: false
            )
            p1.addLine(to: CGPoint(x: 320 * scale, y: 872 * scale))
            p1.addLine(to: CGPoint(x: 748 * scale, y: 452 * scale))
            p1.addLine(to: CGPoint(x: 546 * scale, y: 452 * scale))
            p1.closeSubpath()

            var p2 = Path()
            p2.move(to: CGPoint(x: 320 * scale, y: 816.526 * scale))
            p2.addArc(
                center: CGPoint(x: 512 * scale, y: 512 * scale),
                radius: 360 * scale,
                startAngle: .radians(atan2(816.526 - 512, 320 - 512)),
                endAngle: .radians(atan2(179.500 - 512, 650 - 512)),
                clockwise: false
            )
            p2.addLine(to: CGPoint(x: 704 * scale, y: 152 * scale))
            p2.addLine(to: CGPoint(x: 276 * scale, y: 572 * scale))
            p2.addLine(to: CGPoint(x: 478 * scale, y: 572 * scale))
            p2.closeSubpath()

            ctx.fill(p1, with: .color(lime))
            ctx.fill(p2, with: .color(lime))
            let rim = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: size.width * 0.22, style: .continuous)
            ctx.stroke(rim, with: .color(.white.opacity(0.18)), lineWidth: 1)
        }
    }
}
