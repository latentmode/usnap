import AppKit
import CoreGraphics
import SwiftUI

struct OnboardingView: View {
    let onTakeFirstShot: () -> Void
    let onDone: () -> Void

    @State private var hasScreenPermission: Bool = CGPreflightScreenCaptureAccess()
    @State private var didRequestOnce: Bool = false

    private let brandLime = Color(red: 232.0 / 255.0, green: 250.0 / 255.0, blue: 12.0 / 255.0)

    var body: some View {
        VStack(spacing: 18) {
            // Header
            VStack(spacing: 10) {
                UsnapBrandIcon()
                    .frame(width: 54, height: 54)
                    .shadow(color: brandLime.opacity(0.22), radius: 10, y: 2)

                VStack(spacing: 4) {
                    Text("Welcome to usnap")
                        .font(.system(size: 19, weight: .bold))
                    Text("Lives quietly in your menu bar at 0% CPU.")
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.top, 26)

            // Step 1: Screen Recording Permission Card
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    Image(systemName: hasScreenPermission ? "checkmark.circle.fill" : "record.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(hasScreenPermission ? .green : .orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screen Recording Permission")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(hasScreenPermission
                             ? "Ready to capture any area or screen."
                             : "Required by macOS to capture pixels inside your selection.")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    Text(hasScreenPermission ? "Granted" : "Required")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(hasScreenPermission ? .green : .orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill((hasScreenPermission ? Color.green : Color.orange).opacity(0.16))
                        )
                }

                if !hasScreenPermission {
                    HStack(spacing: 8) {
                        Button("Grant Permission") {
                            didRequestOnce = true
                            _ = CGRequestScreenCaptureAccess()
                            refreshPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button("Open System Settings") {
                            openScreenRecordingSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Spacer()
                    }

                    if didRequestOnce {
                        Text("Toggle usnap on in System Settings → Privacy & Security → Screen & System Audio Recording. If macOS prompts to reopen, click Quit & Reopen.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
            )

            // Step 2: Quick Cheat Sheet
            VStack(spacing: 8) {
                shortcutRow("Capture area / square", keys: ["⌥", "⌘", "5"])
                Divider().opacity(0.4)
                shortcutRow("Open from clipboard", keys: ["⌥", "⌘", "V"])
                Divider().opacity(0.4)
                shortcutRow("Copy marked image", keys: ["⌘", "C"])
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )

            Spacer(minLength: 2)

            // Footer Actions
            HStack {
                Button("Done") {
                    onDone()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Spacer()

                Button {
                    onTakeFirstShot()
                } label: {
                    Label("Take First Screenshot", systemImage: "camera.viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(.bottom, 16)
        }
        .padding(.horizontal, 20)
        .frame(width: 420, height: didRequestOnce && !hasScreenPermission ? 430 : 390)
        .background(.ultraThinMaterial)
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermission()
        }
        .task {
            // Poll gently ONLY while onboarding window is visible and permission is still missing
            while !Task.isCancelled && !hasScreenPermission {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                refreshPermission()
            }
        }
    }

    private func refreshPermission() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
    }

    private func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systemsettings:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func shortcutRow(_ label: String, keys: [String]) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(.primary.opacity(0.9))
            Spacer()
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { k in
                    Text(k)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .frame(minWidth: 20, minHeight: 20)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.white.opacity(0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7)
                        )
                }
            }
        }
    }
}
