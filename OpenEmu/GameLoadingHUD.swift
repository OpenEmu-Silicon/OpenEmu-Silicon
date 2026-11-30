// Copyright (c) 2026, OpenEmu Team
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//     * Redistributions of source code must retain the above copyright
//       notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above copyright
//       notice, this list of conditions and the following disclaimer in the
//       documentation and/or other materials provided with the distribution.
//     * Neither the name of the OpenEmu Team nor the
//       names of its contributors may be used to endorse or promote products
//       derived from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY OpenEmu Team ''AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL OpenEmu Team BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

import Cocoa

/// A small "Getting <game> ready" card with a spinner, shown while a game is starting.
///
/// Starting a game can take many seconds (the first start of a game compiles its graphics shaders, and big disc
/// images take a while to open) and the window only appears at the end, so without this nothing on screen changes and
/// it looks as if the click did nothing. That makes people start the game a second time.
///
/// The card only appears if the start takes longer than `showDelay`, so quick starts show nothing. It floats above
/// everything, including a full screen app such as big picture, and does not take the keyboard focus.
@MainActor
final class GameLoadingHUD {

    /// A start shorter than this shows nothing.
    static let showDelay: TimeInterval = 0.6

    /// After this long the card adds a line saying that a long first start is normal.
    static let hintDelay: TimeInterval = 8

    private let title: String
    private var panel: NSPanel?
    private var detailLabel: NSTextField?
    private var showTimer: Timer?
    private var hintTimer: Timer?
    private var finished = false

    /// Starts counting. Call `end()` when the game has started or failed to start.
    static func begin(gameTitle: String) -> GameLoadingHUD {
        let hud = GameLoadingHUD(title: gameTitle)
        hud.showTimer = Timer(timeInterval: showDelay, repeats: false) { [weak hud] _ in
            MainActor.assumeIsolated { hud?.show() }
        }
        // Common modes, so the card still appears while a menu or an alert has the run loop.
        RunLoop.main.add(hud.showTimer!, forMode: .common)
        return hud
    }

    private init(title: String) {
        self.title = title
    }

    /// Removes the card, or stops it from ever appearing. Safe to call more than once.
    func end() {
        finished = true
        showTimer?.invalidate()
        hintTimer?.invalidate()
        showTimer = nil
        hintTimer = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        detailLabel = nil
    }

    // MARK: - Card

    private func show() {
        guard !finished, panel == nil else { return }
        // An alert or sheet is up (for example a missing BIOS): the card would sit on top of the question.
        guard NSApp.modalWindow == nil else { return }

        let size = NSSize(width: 340, height: 118)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        // Joins every Space and may sit over a full screen app, so it shows over big picture too.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.masksToBounds = true

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.isIndeterminate = true
        spinner.controlSize = .regular
        spinner.startAnimation(nil)

        let titleLabel = NSTextField(labelWithString: Self.headline(for: title))
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.maximumNumberOfLines = 1

        let detail = NSTextField(labelWithString: NSLocalizedString("This can take a moment.", comment: "Shown while a game is starting"))
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.maximumNumberOfLines = 2
        detail.lineBreakMode = .byWordWrapping
        detail.preferredMaxLayoutWidth = size.width - 40
        detailLabel = detail

        let stack = NSStackView(views: [spinner, titleLabel, detail])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: background.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -20),
        ])

        panel.contentView = background
        panel.setAccessibilityRole(.window)
        panel.setAccessibilityLabel(Self.headline(for: title))

        let screen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        }
        panel.orderFrontRegardless()
        self.panel = panel

        hintTimer = Timer(timeInterval: Self.hintDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.detailLabel?.stringValue = NSLocalizedString("The first start of a game can take up to a minute.",
                                                                    comment: "Shown when a game is slow to start")
            }
        }
        RunLoop.main.add(hintTimer!, forMode: .common)
    }

    /// The game's name without the region, language and revision tags: "Zelda (USA) (En,Fr,Es) (Rev 1)" becomes "Zelda".
    static func shortName(_ title: String) -> String {
        let withoutTags = title.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        let trimmed = withoutTags.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    private static func headline(for title: String) -> String {
        let name = shortName(title)
        if name.isEmpty { return NSLocalizedString("Getting your game ready…", comment: "Shown while a game is starting") }
        return String(format: NSLocalizedString("Getting %@ ready…", comment: "Shown while a game is starting; %@ is the game's name"), name)
    }
}
