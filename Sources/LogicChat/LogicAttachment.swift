import AppKit
import CoreGraphics

/// Positions the companion beside the visible Logic window.
@MainActor
final class LogicAttachment {
    private static let logicBundleID = "com.apple.logic10"
    private static let gap: CGFloat = 8

    private weak var window: NSWindow?
    private var timer: Timer?
    private var preferredWidth: CGFloat = 0

    func start(window: NSWindow) {
        stop()
        self.window = window
        preferredWidth = window.frame.width
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior.subtract([.moveToActiveSpace, .fullScreenPrimary])
        window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
        if #available(macOS 13, *) {
            window.collectionBehavior.subtract([.primary, .auxiliary])
            window.collectionBehavior.insert(.canJoinAllApplications)
        }

        refresh()
        let timer = Timer(timeInterval: 0.18, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                self.refresh()
            }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
        window = nil
    }

    private func refresh() {
        guard let window, !window.isMiniaturized else { return }

        let foreground = NSWorkspace.shared.frontmostApplication
        let companionIsActive = foreground?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let logicIsActive = foreground?.bundleIdentifier == Self.logicBundleID
        guard companionIsActive || logicIsActive else {
            if window.isVisible { window.orderOut(nil) }
            return
        }

        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let logicApps = NSRunningApplication.runningApplications(withBundleIdentifier: Self.logicBundleID)
        let logicPIDs = Set(logicApps.filter { !$0.isHidden }.map(\.processIdentifier))
        let logic = Self.frontmostLogicFrame(pids: logicPIDs, primaryTop: primary.frame.maxY)

        let frame: CGRect?
        if let logic, let screen = Self.display(containing: logic, in: screens) {
            frame = Self.panelFrame(for: logic, on: screen.visibleFrame, width: preferredWidth)
        } else if companionIsActive {
            let visibleFrame = (window.screen ?? NSScreen.main ?? primary).visibleFrame
            frame = Self.panelFrame(for: visibleFrame, on: visibleFrame, width: preferredWidth)
        } else {
            frame = nil
        }

        guard let frame else {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        if window.frame != frame {
            window.setFrame(frame, display: true)
        }
        if !window.isVisible {
            window.orderFrontRegardless()
        }
    }

    private static func frontmostLogicFrame(pids: Set<pid_t>, primaryTop: CGFloat) -> CGRect? {
        guard !pids.isEmpty,
              let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]]
        else { return nil }

        // Core Graphics returns front-to-back order. Use normal-sized, normal-layer windows
        // to avoid moving the companion to Logic's menus, tooltips, or small dialogs.
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  pids.contains(pid),
                  window[kCGWindowLayer as String] as? Int == 0,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 420, rect.height >= 250
            else { continue }

            // Quartz starts at the primary display's top-left. AppKit starts at its bottom-left.
            return CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
        }
        return nil
    }

    private static func display(containing frame: CGRect, in screens: [NSScreen]) -> NSScreen? {
        screens.filter { $0.frame.intersects(frame) }.max {
            let first = $0.frame.intersection(frame)
            let second = $1.frame.intersection(frame)
            return first.width * first.height < second.width * second.height
        }
    }

    static func panelFrame(for logic: CGRect, on screen: CGRect, width: CGFloat) -> CGRect? {
        let visibleLogic = logic.intersection(screen)
        guard !visibleLogic.isEmpty, width > 0 else { return nil }

        let width = min(width, screen.width)
        let outside = visibleLogic.minX - width - gap
        let originX = outside >= screen.minX
            ? outside
            : min(visibleLogic.minX, screen.maxX - width)
        return CGRect(x: originX, y: visibleLogic.minY, width: width, height: visibleLogic.height)
    }
}
