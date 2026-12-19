import Foundation
import Testing

@testable import NVMCore

@Suite struct AutoUseHookTests {
    @Test func absentWhenFileUnrelated() {
        let text = "export EDITOR=vim\nalias ll='ls -la'\n"
        #expect(AutoUseHook.status(in: text) == .absent)
    }

    @Test func installAddsBlockAndIsIdempotent() {
        let original = "# user lines\nexport NVM_DIR=\"$HOME/.nvm\"\n"
        let once = AutoUseHook.install(into: original, autoInstall: true)
        #expect(AutoUseHook.status(in: once) == .installed)
        #expect(once.hasPrefix(original))
        let twice = AutoUseHook.install(into: once, autoInstall: true)
        #expect(twice == once)  // never a second copy
    }

    @Test func autoInstallToggleChangesTheMissingPinLine() {
        let install = AutoUseHook.block(autoInstall: true)
        let notify = AutoUseHook.block(autoInstall: false)
        #expect(install.contains("nvm install"))
        #expect(!install.contains("is not installed — run"))
        #expect(notify.contains("is not installed — run"))
        #expect(!notify.contains("\n      nvm install "))
    }

    @Test func removeIsExactAndKeepsUserLines() {
        let original = "# before\nexport NVM_DIR=\"$HOME/.nvm\"\n"
        let installed = AutoUseHook.install(into: original, autoInstall: true) + "export PATHextra\n"
        let removed = AutoUseHook.remove(from: installed)
        #expect(removed == original + "export PATHextra\n")
        #expect(AutoUseHook.status(in: removed) == .absent)
        // Removing again changes nothing.
        #expect(AutoUseHook.remove(from: removed) == removed)
    }

    @Test func foreignHookIsDetected() {
        #expect(AutoUseHook.status(in: "load-nvmrc() { nvm_find_nvmrc }\n") == .foreign)
        #expect(AutoUseHook.status(in: "autoload -U add-zsh-hook\nadd-zsh-hook chpwd my_prompt\n") == .foreign)
    }

    @Test func corruptedWhenOneMarkerIsMissing() {
        let installed = AutoUseHook.install(into: "# user\n", autoInstall: true)
        // Realistic loss: the end marker line is deleted, whole line gone.
        let halfBroken = installed.replacingOccurrences(of: AutoUseHook.endMarker + "\n", with: "")
        #expect(AutoUseHook.status(in: halfBroken) == .corrupted)
        // Remove on an orphaned begin marker drops the recognized body but keeps
        // the user's preceding lines.
        let cleaned = AutoUseHook.remove(from: halfBroken)
        #expect(cleaned == "# user\n")
    }

    @Test func lostEndMarkerNeverTruncatesUserLines() {
        // Regression: hook installed, user later appends their own lines AFTER
        // the block, then the end marker line gets lost. Removal used to cut to
        // EOF and ate the user's lines.
        let installed = AutoUseHook.install(into: "# before\n", autoInstall: true)
        let broken = (installed + "export PATHextra\nalias ll='ls -la'\n")
            .replacingOccurrences(of: AutoUseHook.endMarker + "\n", with: "")
        #expect(AutoUseHook.status(in: broken) == .corrupted)
        let cleaned = AutoUseHook.remove(from: broken)
        #expect(cleaned == "# before\nexport PATHextra\nalias ll='ls -la'\n")
        #expect(AutoUseHook.status(in: cleaned) == .absent)
    }

    @Test func editedCorruptedBlockOnlyLosesItsMarkerLine() {
        // Body edited past recognition: removal must not guess a range. It drops
        // the orphan marker line and leaves the rest for the user (status now foreign).
        let installed = AutoUseHook.install(into: "# before\n", autoInstall: true)
        let edited = installed
            .replacingOccurrences(of: AutoUseHook.endMarker + "\n", with: "")
            .replacingOccurrences(of: "      nvm use", with: "      nvm use --lts")
        #expect(AutoUseHook.status(in: edited) == .corrupted)
        let cleaned = AutoUseHook.remove(from: edited)
        #expect(!cleaned.contains(AutoUseHook.beginMarker))
        #expect(cleaned.contains("nvm use --lts"))  // untouched — no silent truncation
    }

    @Test func statusPrefersOurMarkersOverForeignText() {
        // Our block itself contains nvm_find_nvmrc/add-zsh-hook — installed, not foreign.
        let installed = AutoUseHook.install(into: "", autoInstall: true)
        #expect(AutoUseHook.status(in: installed) == .installed)
    }

    @Test(arguments: [true, false])
    func legacyUpgradePreservesSurroundingTextAndPolicy(autoInstall: Bool) throws {
        let before = "# before\r\nexport EDITOR=vim\n"
        let after = "# after\r\n"
        let old = before + "\n" + legacyFixture(autoInstall: autoInstall) + after
        #expect(AutoUseHook.status(in: old) == .legacy)
        let updated = try #require(AutoUseHook.upgradeLegacy(in: old))
        #expect(updated == before + "\n" + AutoUseHook.block(autoInstall: autoInstall) + after)
        #expect(AutoUseHook.upgradeLegacy(in: updated) == nil)
        #expect(AutoUseHook.remove(from: old) == before + after)
        #expect(AutoUseHook.remove(from: updated) == before + after)

        let orphan = old.replacingOccurrences(of: AutoUseHook.endMarker + "\n", with: "")
        #expect(AutoUseHook.status(in: orphan) == .corrupted)
        #expect(AutoUseHook.remove(from: orphan) == before + after)
    }

    @Test func modifiedAndDuplicateHooksAreLeftAlone() {
        let legacy = legacyFixture(autoInstall: true)
        let edited = legacy.replacingOccurrences(of: "      nvm install", with: "      nvm install --lts")
        for text in [edited, legacy + "\n" + legacy] {
            #expect(AutoUseHook.status(in: text) == .modified)
            #expect(AutoUseHook.upgradeLegacy(in: text) == nil)
            #expect(AutoUseHook.changeAutoInstall(in: text, to: false) == nil)
            #expect(AutoUseHook.remove(from: text) == text)
            #expect(AutoUseHook.install(into: text, autoInstall: false) == text)
        }
    }

    @Test func toggleReplacesCurrentBlockInPlace() throws {
        let before = "# before\n\n"
        let after = "# after\n"
        let input = before + AutoUseHook.block(autoInstall: true) + after
        let output = try #require(AutoUseHook.changeAutoInstall(in: input, to: false))
        #expect(output == before + AutoUseHook.block(autoInstall: false) + after)
    }

    @Test(arguments: [true, false])
    @MainActor
    func modelReportsActualPolicyBeforeAndAfterMigration(autoInstall: Bool) throws {
        let root = try createTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent(".zshrc")
        let old = legacyFixture(autoInstall: autoInstall)
        try old.write(to: config, atomically: true, encoding: .utf8)
        let model = NVMModel(layout: NVMLayout(nvmDir: root), cacheDirectory: root, zshrcURL: config)

        model.refreshHookStatus()
        #expect(model.hookStatus == .legacy)
        #expect(model.hookAutoInstallPolicy == autoInstall)
        #expect(try String(contentsOf: config, encoding: .utf8) == old)
        model.upgradeLegacyHook()
        #expect(model.hookStatus == .installed)
        #expect(model.hookAutoInstallPolicy == autoInstall)
        #expect(try String(contentsOf: config, encoding: .utf8) == AutoUseHook.block(autoInstall: autoInstall))

        model.reinstallHook(autoInstall: !autoInstall)
        #expect(model.hookAutoInstallPolicy == !autoInstall)
        #expect(try String(contentsOf: config, encoding: .utf8) == AutoUseHook.block(autoInstall: !autoInstall))
    }

    @Test
    @MainActor
    func policyStaysUnchangedWhenBackupFailsAndCanBeRetried() throws {
        let root = try createTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent(".zshrc")
        let original = AutoUseHook.block(autoInstall: false)
        try original.write(to: config, atomically: true, encoding: .utf8)
        // The backup path is already occupied but cannot be used as a backup.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(".zshrc.bak-nvm-app"),
            withDestinationURL: root.appendingPathComponent("missing")
        )
        let model = NVMModel(layout: NVMLayout(nvmDir: root), cacheDirectory: root, zshrcURL: config)
        model.refreshHookStatus()
        model.reinstallHook(autoInstall: true)
        #expect(model.hookAutoInstallPolicy == false)
        #expect(try String(contentsOf: config, encoding: .utf8) == original)
        if case .failed = model.hookBusy {} else { Issue.record("Expected a backup failure") }

        #expect(!model.hookBusy.isRunning)
        #expect(BusyAction.busy("Updating").isRunning)
        try FileManager.default.removeItem(at: root.appendingPathComponent(".zshrc.bak-nvm-app"))
        model.reinstallHook(autoInstall: true)
        #expect(model.hookBusy == .idle)
        #expect(model.hookAutoInstallPolicy == true)
        #expect(try String(contentsOf: config, encoding: .utf8) == AutoUseHook.block(autoInstall: true))
    }

    private func createTemporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func legacyFixture(autoInstall: Bool) -> String {
        let template = #"""
        # >>> nvm-app auto-use >>>
        autoload -U add-zsh-hook
        load-nvmrc() {
          local node_version="$(nvm version)"
          local nvmrc_path="$(nvm_find_nvmrc)"

          if [ -n "$nvmrc_path" ]; then
            local nvmrc_node_version="$(nvm version "$(cat "${nvmrc_path}")")"

            if [ "$nvmrc_node_version" = "N/A" ]; then
        @MISSING@
            elif [ "$nvmrc_node_version" != "$node_version" ]; then
              nvm use
            fi
          elif [ "$node_version" != "$(nvm version default)" ]; then
            echo "Reverting to nvm default version"
            nvm use default
          fi
        }
        add-zsh-hook chpwd load-nvmrc
        load-nvmrc
        # <<< nvm-app auto-use <<<
        """# + "\n"
        let missing = autoInstall
            ? "      nvm install"
            : #"      echo "nvm-app: pin $(cat "${nvmrc_path}") is not installed — run: nvm install""#
        return template.replacingOccurrences(of: "@MISSING@", with: missing)
    }
}
