import Foundation
import PlatformSupport

/// Claude Code's editor extension runs its own bundled binary, which neither
/// the PATH shim nor the launcher sees. Its `claudeCode.environmentVariables`
/// setting reaches that binary, so while following Claude Desktop the login's
/// folder is kept there. (`claudeProcessWrapper` would do it too, but the
/// extension switches features off when one is set.)
struct EditorLogin {
    static let settingKey = "claudeCode.environmentVariables"
    static let loginVariable = "CLAUDE_SECURESTORAGE_CONFIG_DIR"

    /// Each editor's data folder under `appData`, and its extensions folder in
    /// the home directory.
    private static let editors = [
        (data: "Code", home: ".vscode"),
        (data: "Code - Insiders", home: ".vscode-insiders"),
        (data: "Cursor", home: ".cursor"),
        (data: "Windsurf", home: ".windsurf"),
        (data: "VSCodium", home: ".vscode-oss"),
    ]

    let home: URL
    let loginsDir: URL
    private var fm: FileManager { .default }

    /// Point every editor that has the extension at `slot`'s login; nil takes
    /// our entry out. Writes only what changes, and never a file it can't read.
    func point(at slot: String?) {
        let folder = slot.map { loginsDir.appendingPathComponent($0) }
        for editor in Self.editors {
            let user = PlatformPaths.appData(home: home).appendingPathComponent("\(editor.data)/User")
            guard fm.fileExists(atPath: user.path) else { continue }
            let wanted = hasExtension(editor.home) ? folder.map(path) : nil
            try? update(user.appendingPathComponent("settings.json"), login: wanted)
        }
    }

    private func hasExtension(_ folder: String) -> Bool {
        let extensions = home.appendingPathComponent("\(folder)/extensions")
        let names = (try? fm.contentsOfDirectory(atPath: extensions.path)) ?? []
        return names.contains { $0.hasPrefix("anthropic.claude-code-") }
    }

    /// Spelled as the shim spells it: Claude Code keys the login on this text.
    private func path(_ url: URL) -> String { PlatformPaths.nativePath(url) ?? url.path }

    private func update(_ link: URL, login: String?) throws {
        let file = link.resolvingSymlinksInPath()
        var bytes: [UInt8]
        if fm.fileExists(atPath: file.path) {
            bytes = [UInt8](try Data(contentsOf: file))
        } else {
            guard login != nil else { return }
            bytes = Array("{\n}\n".utf8)
        }
        var plain = JSONC.plain(bytes)
        if plain.allSatisfy(JSONC.isSpace) {
            bytes = Array("{\n}\n".utf8)
            plain = bytes
        }
        guard let settings = (try? JSONSerialization.jsonObject(with: Data(plain))) as? [String: Any] else { return }

        let range = JSONC.valueRange(of: Self.settingKey, in: plain)
        // The extension reads a list of name and value, or a plain object.
        let old = settings[Self.settingKey] ?? [Any]()
        guard settings[Self.settingKey] == nil || range != nil else { return }
        let ours = path(loginsDir)
        func isOurs(_ name: String?, _ value: Any?) -> Bool {
            name == Self.loginVariable && (value as? String)?.hasPrefix(ours) == true
        }
        // A config dir or login the user chose themselves wins, as in the shim.
        func isChoice(_ name: String?) -> Bool { name == Self.loginVariable || name == "CLAUDE_CONFIG_DIR" }
        func json(_ object: Any) throws -> String {
            let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
            return String(decoding: try JSONSerialization.data(withJSONObject: object, options: options), as: UTF8.self)
        }
        func block(_ open: String, _ lines: [String], _ close: String) -> String {
            lines.isEmpty ? open + close : open + "\n        " + lines.joined(separator: ",\n        ") + "\n    " + close
        }

        let value: String
        if let list = old as? [[String: Any]] {
            var wanted = list.filter { !isOurs($0["name"] as? String, $0["value"]) }
            if let login, !wanted.contains(where: { isChoice($0["name"] as? String) }) {
                wanted.append(["name": Self.loginVariable, "value": login])
            }
            guard !(wanted as NSArray).isEqual(to: list) else { return }
            value = block("[", try wanted.map(json), "]")
        } else if let map = old as? [String: Any] {
            var wanted = map.filter { !isOurs($0.key, $0.value) }
            if let login, !wanted.keys.contains(where: { isChoice($0) }) { wanted[Self.loginVariable] = login }
            guard !(wanted as NSDictionary).isEqual(to: map) else { return }
            value = block("{", try wanted.sorted { $0.key < $1.key }.map { "\(try json($0.key)): \(try json($0.value))" }, "}")
        } else {
            return
        }

        if let range {
            bytes.replaceSubrange(range, with: Array(value.utf8))
        } else {
            guard let brace = plain.firstIndex(of: UInt8(ascii: "{")) else { return }
            let entry = "\n    \"\(Self.settingKey)\": \(value)" + (settings.isEmpty ? "" : ",")
            bytes.insert(contentsOf: Array(entry.utf8), at: brace + 1)
        }
        try Data(bytes).write(to: file, options: .atomic)
    }
}

/// Editor settings are JSON with comments and trailing commas. Only one
/// top-level value is ever rewritten, so everything else stays as written.
enum JSONC {
    static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }

    /// Comments and trailing commas blanked, so offsets still match the file.
    static func plain(_ bytes: [UInt8]) -> [UInt8] {
        let quote = UInt8(ascii: "\""), slash = UInt8(ascii: "/"), star = UInt8(ascii: "*")
        var out = bytes
        var i = 0
        while i < out.count {
            if out[i] == quote {
                i = endOfString(out, i)
            } else if out[i] == slash, i + 1 < out.count, out[i + 1] == slash {
                while i < out.count, out[i] != 10 { out[i] = 32; i += 1 }
            } else if out[i] == slash, i + 1 < out.count, out[i + 1] == star {
                out[i] = 32; out[i + 1] = 32; i += 2
                while i < out.count {
                    if out[i] == star, i + 1 < out.count, out[i + 1] == slash {
                        out[i] = 32; out[i + 1] = 32; i += 2
                        break
                    }
                    if out[i] != 10 { out[i] = 32 }
                    i += 1
                }
            } else {
                i += 1
            }
        }
        i = 0
        while i < out.count {
            if out[i] == quote { i = endOfString(out, i); continue }
            if out[i] == UInt8(ascii: ",") {
                var next = i + 1
                while next < out.count, isSpace(out[next]) { next += 1 }
                if next < out.count, out[next] == UInt8(ascii: "}") || out[next] == UInt8(ascii: "]") { out[i] = 32 }
            }
            i += 1
        }
        return out
    }

    /// The bytes holding the top-level object's value for `key`, the last one
    /// if it is written twice. Takes `plain` output that parsed.
    static func valueRange(of key: String, in plain: [UInt8]) -> Range<Int>? {
        let name = Array("\"\(key)\"".utf8)
        var depth = 0, i = 0
        var found: Range<Int>?
        while i < plain.count {
            switch plain[i] {
            case UInt8(ascii: "\""):
                let end = endOfString(plain, i)
                var next = end
                while next < plain.count, isSpace(plain[next]) { next += 1 }
                if depth == 1, next < plain.count, plain[next] == UInt8(ascii: ":"), plain[i..<end].elementsEqual(name) {
                    next += 1
                    while next < plain.count, isSpace(plain[next]) { next += 1 }
                    found = next..<endOfValue(plain, next)
                }
                i = end
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            default: break
            }
            i += 1
        }
        return found
    }

    /// The index after the string starting at `start`.
    private static func endOfString(_ bytes: [UInt8], _ start: Int) -> Int {
        var i = start + 1
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "\\") { i += 2; continue }
            if bytes[i] == UInt8(ascii: "\"") { return i + 1 }
            i += 1
        }
        return bytes.count
    }

    private static func endOfValue(_ bytes: [UInt8], _ start: Int) -> Int {
        var depth = 0, i = start
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "\""):
                i = endOfString(bytes, i)
                if depth == 0 { return i }
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return i }
                depth -= 1
                if depth == 0 { return i + 1 }
            case UInt8(ascii: ","), 32, 9, 10, 13:
                if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return i
    }
}
