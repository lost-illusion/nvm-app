import Foundation

/// The zsh `chpwd` auto-use hook from nvm's README, written by the app as a
/// marker-delimited block so install/remove is exact and never rewrites the
/// user's own lines. Removal never reads past the block it recognizes, even
/// when a marker has been lost.
public enum AutoUseHook {
    public static let beginMarker = "# >>> nvm-app auto-use >>>"
    public static let endMarker = "# <<< nvm-app auto-use <<<"

    public enum Status: Sendable, Equatable {
        case absent       // nothing there — safe to install
        case installed    // our current intact block
        case legacy       // our intact pre-0.42.0 block
        case modified     // edited or ambiguous markers — hands off
        case corrupted    // one marker present, its pair missing
        case foreign      // user's own chpwd/nvm_find_nvmrc hook — hands off
    }

    private static let modes = [true, false]

    public static func status(in zshrc: String) -> Status {
        let markerCounts = [beginMarker, endMarker].map {
            zshrc.components(separatedBy: $0).count - 1
        }
        switch (markerCounts[0], markerCounts[1]) {
        case (1, 1):
            if modes.contains(where: { blockRange(block(autoInstall: $0), in: zshrc) != nil }) {
                return .installed
            }
            if modes.contains(where: { blockRange(legacyBlock(autoInstall: $0), in: zshrc) != nil }) {
                return .legacy
            }
            return .modified
        case (0, 1), (1, 0): return .corrupted
        case (0, 0): break
        default: return .modified
        }
        if zshrc.contains("nvm_find_nvmrc")
            || (zshrc.contains("add-zsh-hook") && zshrc.contains("chpwd")) {
            return .foreign
        }
        return .absent
    }

    public static func install(into zshrc: String, autoInstall: Bool) -> String {
        guard status(in: zshrc) == .absent else { return zshrc }  // idempotent
        return zshrc + "\n" + block(autoInstall: autoInstall)
    }

    /// The active auto-install policy, when an intact managed block can be identified.
    public static func autoInstallPolicy(in zshrc: String) -> Bool? {
        let state = status(in: zshrc)
        guard state == .installed || state == .legacy else { return nil }
        return modes.first { autoInstall in
            let known = state == .legacy ? legacyBlock(autoInstall: autoInstall) : block(autoInstall: autoInstall)
            return blockRange(known, in: zshrc) != nil
        }
    }

    /// Update only a unique, verbatim legacy block and retain its install policy.
    public static func upgradeLegacy(in zshrc: String) -> String? {
        guard status(in: zshrc) == .legacy else { return nil }
        for autoInstall in modes {
            let old = legacyBlock(autoInstall: autoInstall)
            if let range = blockRange(old, in: zshrc) {
                return zshrc.replacingCharacters(in: range, with: block(autoInstall: autoInstall))
            }
        }
        return nil
    }

    /// Change the policy of a current managed block without rewriting the rest of the file.
    public static func changeAutoInstall(in zshrc: String, to enabled: Bool) -> String? {
        guard status(in: zshrc) == .installed else { return nil }
        for autoInstall in modes {
            if let range = blockRange(block(autoInstall: autoInstall), in: zshrc) {
                return zshrc.replacingCharacters(in: range, with: block(autoInstall: enabled))
            }
        }
        return nil
    }

    public static func remove(from zshrc: String) -> String {
        let state = status(in: zshrc)
        if state == .installed || state == .legacy {
            for autoInstall in modes {
                let known = state == .legacy ? legacyBlock(autoInstall: autoInstall) : block(autoInstall: autoInstall)
                if let range = blockRange(known, in: zshrc) {
                    var start = range.lowerBound
                    if start != zshrc.startIndex {
                        let preceding = zshrc.index(before: start)
                        if zshrc[preceding] == "\n" { start = preceding }
                    }
                    var result = zshrc
                    result.removeSubrange(start..<range.upperBound)
                    return result
                }
            }
        }
        guard state == .corrupted else { return zshrc }

        // If a marker was lost, remove only the known body or the orphan marker.
        let result = zshrc
        let lines = result.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let beginIdx = trimmed.firstIndex(of: beginMarker)
        let endIdx = trimmed.firstIndex(of: endMarker)

        if let beginIdx {
            // Orphan begin marker (end marker lost). Remove only a verbatim
            // match of the known body right after it; never reach EOF blindly.
            var matchedBody: [String]?
            let knownBlocks = modes.flatMap { [block(autoInstall: $0), legacyBlock(autoInstall: $0)] }
            for known in knownBlocks {
                let body = known.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    .dropFirst()                    // begin marker
                    .dropLast(2)                    // end marker + trailing newline
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard beginIdx + body.count < lines.count else { continue }
                if Array(trimmed[(beginIdx + 1)...(beginIdx + body.count)]) == body {
                    matchedBody = body
                    break
                }
            }
            if let body = matchedBody {
                let lo = beginIdx > 0 && lines[beginIdx - 1].isEmpty ? beginIdx - 1 : beginIdx
                return removingLines(lo...beginIdx + body.count, from: result, split: lines)
            }
            // Unknown orphaned body: drop only the marker, not the user's lines.
            return removingLines(beginIdx...beginIdx, from: result, split: lines)
        }
        if let endIdx {
            return removingLines(endIdx...endIdx, from: result, split: lines)
        }
        return result
    }

    private static func removingLines(
        _ indexes: ClosedRange<Int>, from text: String, split lines: [Substring]
    ) -> String {
        let start = lines[indexes.lowerBound].startIndex
        let next = indexes.upperBound + 1
        let end = next < lines.count ? lines[next].startIndex : text.endIndex
        var result = text
        result.removeSubrange(start..<end)
        return result
    }

    private static func blockRange(_ block: String, in text: String) -> Range<String.Index>? {
        guard let range = text.range(of: block),
              range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)].isNewline
        else { return nil }
        return range
    }

    public static func block(autoInstall: Bool) -> String {
        let missingLine = autoInstall
            ? "      nvm install \"$nvmrc_version\""
            : "      echo \"nvm-app: pinned Node version is not installed — run: nvm install\""
        let lines = [
            beginMarker,
            "autoload -U add-zsh-hook is-at-least",
            "load-nvmrc() {",
            "  (( $+compstate )) && return 0",
            "  (( $+functions[nvm] && $+functions[nvm_process_nvmrc] )) || return 0",
            "  is-at-least 0.42.0 \"$(nvm --version)\" || return 0",
            "  local node_version=\"$(nvm version)\"",
            "  local nvmrc_path=\"$(nvm_find_nvmrc)\"",
            "",
            "  if [ -n \"$nvmrc_path\" ]; then",
            "    local nvmrc_version",
            "    nvmrc_version=\"$(nvm_process_nvmrc \"$nvmrc_path\")\" || return 0",
            "    local nvmrc_node_version=\"$(nvm version \"$nvmrc_version\")\"",
            "",
            "    if [ \"$nvmrc_node_version\" = \"N/A\" ]; then",
            missingLine,
            "    elif [ \"$nvmrc_node_version\" != \"$node_version\" ]; then",
            "      nvm use \"$nvmrc_version\"",
            "    fi",
            "  elif [ \"$node_version\" != \"$(nvm version default)\" ]; then",
            "    echo \"Reverting to nvm default version\"",
            "    nvm use default",
            "  fi",
            "}",
            "add-zsh-hook chpwd load-nvmrc",
            "load-nvmrc",
            endMarker,
            "",
        ]
        return lines.joined(separator: "\n")
    }

    // Preserve the exact 0.1.1 template for identifying and migrating old installations.
    // Never use it when installing a hook.
    private static func legacyBlock(autoInstall: Bool) -> String {
        let missingLine = autoInstall
            ? "      nvm install"
            : "      echo \"nvm-app: pin $(cat \"${nvmrc_path}\") is not installed — run: nvm install\""
        let lines = [
            beginMarker,
            "autoload -U add-zsh-hook",
            "load-nvmrc() {",
            "  local node_version=\"$(nvm version)\"",
            "  local nvmrc_path=\"$(nvm_find_nvmrc)\"",
            "",
            "  if [ -n \"$nvmrc_path\" ]; then",
            "    local nvmrc_node_version=\"$(nvm version \"$(cat \"${nvmrc_path}\")\")\"",
            "",
            "    if [ \"$nvmrc_node_version\" = \"N/A\" ]; then",
            missingLine,
            "    elif [ \"$nvmrc_node_version\" != \"$node_version\" ]; then",
            "      nvm use",
            "    fi",
            "  elif [ \"$node_version\" != \"$(nvm version default)\" ]; then",
            "    echo \"Reverting to nvm default version\"",
            "    nvm use default",
            "  fi",
            "}",
            "add-zsh-hook chpwd load-nvmrc",
            "load-nvmrc",
            endMarker,
            "",
        ]
        return lines.joined(separator: "\n")
    }
}
