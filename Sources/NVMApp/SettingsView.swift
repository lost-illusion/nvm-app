import AppKit
import NVMCore
import SwiftUI

struct SettingsView: View {
    let model: NVMModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("hookAutoInstall") private var newHookAutoInstall = true

    private var installedHookPolicy: Binding<Bool> {
        Binding(
            get: { model.hookAutoInstallPolicy ?? false },
            set: { value in
                guard model.hookStatus == .installed, value != model.hookAutoInstallPolicy else { return }
                model.reinstallHook(autoInstall: value)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Picker("Theme", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                .onChange(of: appearance) { _, value in applyAppearance(value) }

                Section("Terminal auto-use") {
                    LabeledContent("~/.zshrc hook", value: hookStatusLine)

                    if model.hookAutoInstallPolicy != nil {
                        Toggle("Install a missing pinned version automatically on cd", isOn: installedHookPolicy)
                            .disabled(model.hookStatus != .installed || model.hookBusy.isRunning)
                    } else if model.hookStatus == .absent {
                        Toggle("Install a missing pinned version automatically on cd", isOn: $newHookAutoInstall)
                    }

                    HStack {
                        if model.hookStatus == .legacy {
                            Button("Update Hook") { model.upgradeLegacyHook() }
                                .help("Backs up ~/.zshrc and replaces only the recognized legacy block")
                        } else {
                            Button("Install") { model.installHook(autoInstall: newHookAutoInstall) }
                                .disabled(model.hookStatus != .absent || !model.hasNvmInZshrc)
                                .help(model.hasNvmInZshrc
                                      ? "Adds the nvm auto-use block to ~/.zshrc"
                                      : "~/.zshrc does not source nvm.sh — add that first")
                        }
                        Button("Remove") { model.removeHook() }
                            .disabled(model.hookStatus != .installed && model.hookStatus != .legacy
                                      && model.hookStatus != .corrupted)
                    }
                    .disabled(model.hookBusy.isRunning)

                    if let message = hookMessageLine {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                    if !model.hasNvmInZshrc {
                        Label("Your ~/.zshrc doesn't source nvm.sh, so the hook would fail on cd.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text("Requires nvm 0.42.0 or later. Open a new zsh window for changes to take effect.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .onAppear { model.refreshHookStatus() }

                Section("Terminal button") {
                    Text("The terminal icon on installed versions and pinned folders opens "
                         + "a shell with that version active: a new tab in Terminal's front "
                         + "window when Terminal is already open, a new window when it isn't. "
                         + "Folder buttons cd into the folder first.")
                        .font(.callout)
                    Text("First use asks for Automation permission (System Settings → "
                         + "Privacy & Security → Automation → Node Versions → Terminal). "
                         + "Reset the prompt with: tccutil reset AppleEvents com.illusion.nvm-app")
                        .font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Section("Health") {
                    if problems.isEmpty {
                        Label("No setup problems found", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    ForEach(problems) { check in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: check.severity == .error
                                  ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(check.severity == .error ? Color.red : Color.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(check.title).font(.callout.weight(.semibold))
                                Text(check.detail).font(.caption).foregroundStyle(.secondary)
                                if let fix = check.fix {
                                    Text(fix).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    Button("Re-run checks") { Task { await model.refreshHealth() } }
                }

                Section("Version data") {
                    LabeledContent("nvm", value: model.nvmVersionLabel ?? "—")
                    LabeledContent("NVM_DIR", value: model.layout.nvmDir.path)
                    LabeledContent("Catalog cache", value: cacheLine)
                }
            }
            .formStyle(.grouped)
            Spacer()
        }
        .frame(maxWidth: 620, alignment: .leading)
        .padding(.leading, 16)
    }

    private var problems: [HealthCheck] {
        model.healthChecks.filter { $0.severity != .ok }
    }

    private var hookStatusLine: String {
        switch model.hookStatus {
        case .absent: "not installed"
        case .installed: "installed"
        case .legacy: "legacy hook — update recommended"
        case .modified: "edited or duplicate block — review manually"
        case .corrupted: "partial block — press Remove, then Install"
        case .foreign: "your own chpwd hook already exists"
        }
    }

    private var hookMessageLine: String? {
        switch model.hookBusy {
        case .busy(let label): label
        case .failed(let message): message
        case .idle: nil
        }
    }

    private var cacheLine: String {
        guard let fetchedAt = model.distFetchedAt else { return "not fetched yet" }
        return fetchedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

/// Applies the persisted theme choice to the whole app (nil = follow system).
@MainActor
func applyAppearance(_ name: String) {
    switch name {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: NSApp.appearance = nil
    }
}
