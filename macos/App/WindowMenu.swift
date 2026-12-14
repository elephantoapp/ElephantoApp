import SwiftUI
import AppKit
import Foundation

// Shared native tab-menu cleanup used at launch and appearance changes.

/// Remove unsupported tab and fullscreen commands from the native menu.
func removeWindowTabMenuItems() {
    if let mainMenu = NSApp.mainMenu { removeUnsupportedWindowCommands(from: mainMenu) }
}

func removeUnsupportedWindowCommands(from mainMenu: NSMenu) {
    let tabCommandTitles: Set<String> = ["Show All Tabs", "Show Tab Bar"]

    func removeCommands(from menu: NSMenu) {
        for item in menu.items.reversed() {
            if tabCommandTitles.contains(item.title) || item.action == #selector(NSWindow.toggleFullScreen(_:)) {
                menu.removeItem(item)
            } else if let submenu = item.submenu {
                removeCommands(from: submenu)
            }
        }
    }

    removeCommands(from: mainMenu)
}
