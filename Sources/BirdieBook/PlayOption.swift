import AppKit
import SwiftUI

/// One way to play a hole, such as going for the green in two or laying up. Each has its own colour, letter and line
/// pattern, so that they can also be told apart in black and white.
struct PlayOption {
    static let largestCount = 4

    let index: Int

    var letter: String { ["A", "B", "C", "D"][index % 4] }
    /// For maps and photos.
    var brightColour: NSColor { [.cyan, .orange, NSColor(red: 0.95, green: 0.55, blue: 1, alpha: 1), .yellow][index % 4] }
    /// For white paper and pale drawings.
    var darkColour: NSColor {
        [NSColor(red: 0.05, green: 0.30, blue: 0.75, alpha: 1), NSColor(red: 0.80, green: 0.25, blue: 0, alpha: 1),
         NSColor(red: 0.50, green: 0.10, blue: 0.60, alpha: 1), NSColor(red: 0.35, green: 0.25, blue: 0.05, alpha: 1)][index % 4]
    }
    /// Lengths of dashes and gaps. Where options share a shot, the colour of the first one shows through the gaps.
    var dashes: [CGFloat] { [[], [6, 5], [2, 4], [10, 4, 2, 4]][index % 4] }
}
