import Foundation

/// Public, domain-agnostic path safety and filename sanitization utilities for Vault v2.
public enum VaultV2PathSafety {
    private static let illegalFilenameScalars = CharacterSet(charactersIn: "*?\"<>|")
    private static let separatorScalars = CharacterSet(charactersIn: "/\\:")

    /// Rejects absolute paths, path traversal, backslashes, empty segments, and ASCII control characters.
    public static func validateRelative(_ path: String) throws {
        try ProjectPaths.validateRelative(path)
    }

    /// Validates a single filesystem entry name (no separators, colons, control chars, or dot-only names).
    public static func validateFilenameComponent(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty,
              !trimmed.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(":"),
              !ProjectPaths.containsControlCharacter(name),
              name.utf8.count <= 255
        else {
            throw ProjectStoreError.invalidFilename(name)
        }
    }

    /// Converts an arbitrary human document or folder title into a clean, cross-tool-safe filename stem.
    /// Preserves Unicode (including Korean Hangul) while removing path separators, control chars, and dotfile prefixes.
    public static func sanitizeFilename(
        _ title: String,
        fallback: String = "Untitled",
        maxUTF8Bytes: Int = 120
    ) -> String {
        var transformed = ""
        transformed.reserveCapacity(title.count)

        for scalar in title.unicodeScalars {
            if scalar.value <= 0x1F || scalar.value == 0x7F {
                transformed.append(" ")
            } else if separatorScalars.contains(scalar) {
                transformed.append("-")
            } else if illegalFilenameScalars.contains(scalar) {
                continue
            } else {
                transformed.unicodeScalars.append(scalar)
            }
        }

        // Collapse repeated whitespace to a single space.
        var collapsed = ""
        var previousWasSpace = false
        for character in transformed {
            if character.isWhitespace {
                if !previousWasSpace {
                    collapsed.append(" ")
                    previousWasSpace = true
                }
            } else {
                collapsed.append(character)
                previousWasSpace = false
            }
        }

        // Trim leading/trailing whitespace, dots, and dashes to prevent hidden dotfiles or traversal-like stems.
        let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-"))
        var cleaned = collapsed.trimmingCharacters(in: trimChars)

        // Truncate safely at grapheme cluster boundaries within the UTF-8 byte budget.
        let limit = max(1, min(maxUTF8Bytes, 240))
        if cleaned.utf8.count > limit {
            var truncated = ""
            var byteCount = 0
            for character in cleaned {
                let charBytes = String(character).utf8.count
                if byteCount + charBytes > limit { break }
                truncated.append(character)
                byteCount += charBytes
            }
            cleaned = truncated.trimmingCharacters(in: trimChars)
        }

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }

    /// Resolves a validated relative path under `root`, rejecting any symlink along the path.
    public static func checked(_ relative: String, under root: URL) throws -> URL {
        try ProjectPaths.checked(relative, under: root)
    }

    /// Rejects a symbolic link at `url`, including broken symlinks.
    public static func rejectSymlink(_ url: URL) throws {
        try ProjectPaths.rejectSymlink(url)
    }

    /// Verifies that `url` resides strictly inside `root` without traversing any symbolic link,
    /// returning the validated relative path.
    public static func checkedRelativePath(for url: URL, under root: URL) throws -> String {
        try ProjectPaths.rejectSymlink(root)
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let standardizedRoot = root.standardizedFileURL
        let standardizedURL = url.standardizedFileURL

        let relative: String
        let canonicalPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let standardizedPrefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot
            .path + "/"

        if standardizedURL.path.hasPrefix(canonicalPrefix) {
            relative = String(standardizedURL.path.dropFirst(canonicalPrefix.count))
        } else if standardizedURL.path.hasPrefix(standardizedPrefix) {
            relative = String(standardizedURL.path.dropFirst(standardizedPrefix.count))
        } else {
            throw ProjectStoreError.unsafePath(url.path)
        }

        try validateRelative(relative)
        _ = try ProjectPaths.checked(relative, under: canonicalRoot)
        return relative
    }
}
