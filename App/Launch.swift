import AppKit
import SteadyCore

/// Debug-only launch variables, so that tests and screenshots repeat and never meet the owner's own data:
/// - `STEADY_STORE`: folder for saved edits, thumbnails and remembered destinations
/// - `STEADY_CAMERAS`: folders to treat as the connected cameras, separated by `:`; empty for none
/// - `STEADY_FOLDERS`: folders already open in the sidebar, separated by `:`
/// - `STEADY_TO`: the destination folder
/// - `STEADY_APPEARANCE`: `light` or `dark`
/// - `STEADY_SIZE`: the window's size, as `1200x800`
/// - `STEADY_HIDE_TOOLS`: tools to treat as not installed, separated by `,`
/// - `STEADY_MUTED`: `yes`, for clips to play without sound
/// - `STEADY_LOCKED`: `yes`, to behave as while the Mac is locked, or `no` for the opposite
/// The language is the system's own argument: `-AppleLanguages '(pt-BR)' -AppleLocale pt_BR`.
enum Launch {
    #if DEBUG
    private static let variables = ProcessInfo.processInfo.environment
    #else
    private static let variables: [String: String] = [:]
    #endif

    static let store = variables["STEADY_STORE"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    static let cameras = folders("STEADY_CAMERAS")
    static let folders = folders("STEADY_FOLDERS") ?? []
    static let destination = variables["STEADY_TO"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    static let appearance = variables["STEADY_APPEARANCE"].map { NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua) }
    static let size: NSSize? = {
        let sides = (variables["STEADY_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        return sides.count == 2 ? NSSize(width: sides[0], height: sides[1]) : nil
    }()
    static let hiddenTools = (variables["STEADY_HIDE_TOOLS"] ?? "").split(separator: ",").compactMap { Tool(rawValue: String($0)) }
    static let isMuted = variables["STEADY_MUTED"] == "yes"
    static let isLocked = variables["STEADY_LOCKED"].map { $0 == "yes" }

    private static func folders(_ name: String) -> [URL]? {
        variables[name]?.split(separator: ":").map { URL(filePath: String($0), directoryHint: .isDirectory) }
    }
}
