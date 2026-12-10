#if os(macOS)
import AppKit

enum MenuBarDisplay: String {
    case icon, nowPlaying, titleOnly, hidden
}

enum MenuBarPresentation: Equatable {
    case icon(hasTrack: Bool)
    case track(title: String, artist: String, artwork: URL?)
    case titleOnly(String)
    case hidden
}

@MainActor
final class MenuBarController {
    private var item: NSStatusItem?
    private var artworkTask: Task<Void, Never>?

    func update(_ presentation: MenuBarPresentation, makeMenu: () -> NSMenu) {
        artworkTask?.cancel()
        if presentation == .hidden {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }

        if item == nil {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item?.menu = makeMenu()
        }
        guard let button = item?.button else { return }
        button.setAccessibilityLabel(nil)
        switch presentation {
        case .icon(let hasTrack):
            button.title = ""
            button.toolTip = "Scrobblrr"
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: hasTrack ? "music.note" : "music.note.slash", accessibilityDescription: "Scrobblrr")
        case .titleOnly(let title):
            button.image = nil
            button.imagePosition = .noImage
            button.title = shortened(title)
            button.toolTip = title
        case .track(let title, let artist, let url):
            let label = [title, artist].filter { !$0.isEmpty }.joined(separator: " · ")
            button.title = shortened(label)
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.imagePosition = .imageLeading
            button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            guard let url else { return }
            artworkTask = Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      !Task.isCancelled, let image = NSImage(data: data) else { return }
                let size = NSSize(width: 16, height: 16)
                button.image = NSImage(size: size, flipped: false) { bounds in
                    NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).addClip()
                    let side = min(image.size.width, image.size.height)
                    let crop = NSRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2,
                                      width: side, height: side)
                    image.draw(in: bounds, from: crop, operation: .sourceOver, fraction: 1)
                    return true
                }
            }
        case .hidden:
            break
        }
    }

    private func shortened(_ text: String, limit: Int = 30) -> String {
        text.count > limit ? String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : text
    }
}
#endif
