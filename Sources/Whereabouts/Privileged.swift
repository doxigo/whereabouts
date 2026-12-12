import Foundation

/// Root-owned helpers live in one folder, each with a sudoers grant scoped to
/// just that helper, so one admin prompt at setup makes every later call silent.
enum Privileged {
    static let appDir = "/Library/Application Support/Whereabouts"

    static func q(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// sudoers escapes literal spaces in command paths with a backslash.
    static func sudoersPath(_ path: String) -> String { path.replacingOccurrences(of: " ", with: "\\ ") }

    /// The account name, if it's safe to write into a sudoers rule.
    static func sudoUser() -> String? {
        let user = NSUserName()
        guard !user.isEmpty, user != "ALL",
              user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
        return user
    }

    /// Installs `helper` at `helperPath` (root:wheel 755) and `grants` at
    /// `sudoersPath`, refusing anything visudo rejects.
    static func installScript(helperPath: String, helper: String, sudoersPath: String, grants: [String]) -> String {
        """
        #!/bin/bash
        set -euo pipefail
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        umask 077
        APP_DIR=\(q(appDir))
        HELPER=\(q(helperPath))
        SUDOERS=\(q(sudoersPath))
        SUDOERS_DIR=\(q((sudoersPath as NSString).deletingLastPathComponent))
        for dir in "$APP_DIR" "$SUDOERS_DIR"; do
          [ ! -L "$dir" ] || exit 1
          if [ ! -e "$dir" ]; then /bin/mkdir -m 755 "$dir"; fi
          [ -d "$dir" ] && [ "$(/usr/bin/stat -f %u "$dir")" = 0 ] || exit 1
          mode=$(/usr/bin/stat -f %Lp "$dir")
          (( (8#$mode & 022) == 0 )) || exit 1
        done
        for file in "$HELPER" "$SUDOERS"; do
          [ ! -L "$file" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } || exit 1
        done
        STAGE=$(/usr/bin/mktemp -d "$APP_DIR/.setup.XXXXXX")
        SUDOERS_TMP=
        cleanup() {
          if [ -n "$SUDOERS_TMP" ]; then /bin/rm -f "$SUDOERS_TMP"; fi
          /bin/rm -f "$STAGE/helper" "$STAGE/previous"
          /bin/rmdir "$STAGE"
        }
        trap cleanup EXIT
        SUDOERS_TMP=$(/usr/bin/mktemp "$SUDOERS.XXXXXX")
        /bin/cat > "$STAGE/helper" <<'WA_HELPER_EOF'
        \(helper)
        WA_HELPER_EOF
        /bin/bash -n "$STAGE/helper"
        /usr/sbin/chown root:wheel "$STAGE/helper"
        /bin/chmod 755 "$STAGE/helper"
        /bin/cat > "$SUDOERS_TMP" <<'WA_SUDOERS_EOF'
        \(grants.joined(separator: "\n"))
        WA_SUDOERS_EOF
        /usr/sbin/chown root:wheel "$SUDOERS_TMP"
        /bin/chmod 440 "$SUDOERS_TMP"
        /usr/sbin/visudo -cf "$SUDOERS_TMP"
        if [ -f "$HELPER" ]; then /bin/ln "$HELPER" "$STAGE/previous"; fi
        /bin/mv -f "$STAGE/helper" "$HELPER"
        if ! /bin/mv -f "$SUDOERS_TMP" "$SUDOERS"; then
          if [ -f "$STAGE/previous" ]; then /bin/mv -f "$STAGE/previous" "$HELPER"
          else /bin/rm -f "$HELPER"; fi
          exit 1
        fi
        """
    }

    /// The AppleScript that runs `script` as root. The script travels inline: a file in the user's
    /// temp folder could be rewritten by any program running as the user while the password dialog waits.
    static func appleScript(_ script: String, prompt: String) -> String {
        func osa(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return "do shell script \(osa("/bin/bash -c " + q(script))) with prompt \(osa(prompt)) with administrator privileges"
    }

    /// Runs a script once under a single admin-password prompt. The timeout covers the prompt too,
    /// so it leaves time to fetch a password from a password manager.
    @discardableResult static func run(_ script: String, prompt: String) async throws -> String {
        try await WhereaboutsCore.run("/usr/bin/osascript", ["-e", appleScript(script, prompt: prompt)], timeout: 300)
    }

    static func isUserCanceled(_ error: Error) -> Bool {
        let text = "\(error)"
        return text.contains("-128") || text.lowercased().contains("user canceled")
    }
}
