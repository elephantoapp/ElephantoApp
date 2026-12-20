import SwiftUI
import AppKit
import Foundation

// Explicit folder-access recovery and the diagnostic copy used in Preferences.

enum FullDiskAccessPresentation {
    enum Status: Equatable, Sendable { case granted, denied, unverified }
    static let deniedTitle = "Access not granted"
    static let deniedDetail = "macOS denied access to protected folders. Enable Full Disk Access for this app in System Settings, then quit and reopen Elephanto and refresh."
    static let unverifiedTitle = "Access not verified"
    static let unverifiedDetail = "Elephanto could not verify access to protected folders. If Full Disk Access is already enabled for this app, quit and reopen Elephanto, then refresh."
}

struct FolderAccessNotice: View {
    let title: String
    let message: String
    let chooseAgain: (() -> Void)?
    let retryAccess: (() -> Void)?
    let openSettings: () -> Void
    var feedback: BackupController.FolderCheckFeedback? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.fill").elephantoIconHoverFeedback()
                .foregroundStyle(.orange)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text("Allow Elephanto or ElephantoWorker in System Settings → Privacy & Security → Files and Folders, then retry access.")
                    .font(.caption)
                    .foregroundStyle(ElephantoSecondaryText())
                    .fixedSize(horizontal: false, vertical: true)
                    .quickHelp(message)
            }
            Spacer(minLength: 8)
            if let chooseAgain {
                KeyboardButton("Choose Folder Again", systemImage: "folder.badge.plus", action: chooseAgain)
                    .elephantoNativeControlGlass()
                    .elephantoKeyboardFocusable()
                    .controlSize(.small)
                    .quickHelp("Choose the folder again using the macOS folder picker, then save the plan.")
            }
            if let retryAccess {
                BackupRecoveryControls(actions: [.retryAccess], isWorking: false,
                    folderCheck: feedback) { _ in retryAccess() }
            }
            KeyboardButton("Open Settings", systemImage: "gearshape", action: openSettings)
                .elephantoNativeControlGlass()
                .elephantoKeyboardFocusable()
                .controlSize(.small)
                .quickHelp("Open macOS Files and Folders permissions.")
        }
        .padding(8)
        .elephantoInlineNoticeSurface(.caution)
    }
}

extension RemindersContentView {
    @ViewBuilder
    var accessNotice: some View {
        if let message = controller.folderAccessMessage,
           selection.isDashboard && !controller.hasInstalledSchedule {
            FolderAccessNotice(
                title: controller.folderAccessTitle,
                message: message,
                chooseAgain: controller.folderAccessEndpoint == nil ? nil : {
                    ElephantoSoundPlayer.playSelected()
                    controller.chooseDeniedFolderAgain()
                },
                retryAccess: {
                    ElephantoSoundPlayer.playSelected()
                    controller.retryFolderAccess()
                },
                openSettings: {
                    ElephantoSoundPlayer.playSelected()
                    controller.openFolderAccessSettings()
                }, feedback: controller.folderCheckFeedback(for: nil)
            )
            .padding(14)
            .remindersPanel(fill: panelColor, border: borderColor)
        }
    }
}
