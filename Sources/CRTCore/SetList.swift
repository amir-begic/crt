import Foundation

/// The show's sets: `.crtset` files the performer switches between live, in running order.
/// Saved on this Mac (the files stay where they are).
public struct SetList: Codable, Equatable, Sendable {
    public var paths: [String]

    public init(paths: [String] = []) {
        self.paths = paths
    }

    /// Appends files that aren't in the list yet, in the order given.
    public mutating func add(_ newPaths: [String]) {
        for path in newPaths where !paths.contains(path) {
            paths.append(path)
        }
    }

    public mutating func remove(_ path: String) {
        paths.removeAll { $0 == path }
    }

    /// The set `offset` places from `current`, wrapping around the ends. With no current set
    /// (or one that isn't in the list), stepping forward gives the first set and back the last.
    public func neighbour(of current: String?, offset: Int) -> String? {
        guard !paths.isEmpty else { return nil }
        guard let current, let index = paths.firstIndex(of: current) else {
            return offset >= 0 ? paths.first : paths.last
        }
        let n = paths.count
        return paths[((index + offset) % n + n) % n]
    }

    /// Name shown for a set: its file name without the extension.
    public static func displayName(of path: String) -> String {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }
}

extension ShowPreset {
    /// `incoming` as it goes live when the show switches to it from this preset. What's under
    /// the performer's hands stays as it is: the master dimmer, deck crossfader, macro knobs and
    /// auto switch (`sceneLook(keepingGlobalsFrom:)`), autopilot on or off, and, with
    /// `keepingMIDI`, the controller mappings, so pads and knobs never change mid-show.
    public func handingOver(to incoming: ShowPreset, keepingMIDI: Bool) -> ShowPreset {
        var next = incoming
        if keepingMIDI {
            next.midiMappings = midiMappings
            next.midiPadLayout = midiPadLayout
        }
        next.autopilot.enabled = autopilot.enabled
        next.shaderParams = incoming.shaderParams.sceneLook(keepingGlobalsFrom: shaderParams)
        return next
    }

    /// The scene a set opens with: the one on the lowest scene pad.
    public var openingScene: SceneSnapshot? {
        scenes.min { $0.padIndex < $1.padIndex }
    }

    /// The clip a set opens with: its opening scene's clip, else the clip on the lowest pad.
    public var openingClipPad: Int? {
        openingScene?.clipPadIndex ?? clipSlots.map(\.padIndex).min()
    }
}
