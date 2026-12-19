// Sparkle checks the GitHub Pages appcast and installs a newer Lectern.app.
// A relaunch waits until the current recording has been saved.
import Cocoa
import Sparkle

final class LecternUpdates: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = LecternUpdates()

    private var controller: SPUStandardUpdaterController?
    private var postponedInstall: (() -> Void)?
    var isRecording: () -> Bool = { false }

    /// Starts the scheduled check. Self-tests skip this so a launch does not reach the network.
    func start() {
        guard controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    var updaterController: SPUStandardUpdaterController? { controller }

    /// A finished recording may let a postponed update relaunch the app.
    func recordingFinished() {
        guard let install = postponedInstall else { return }
        postponedInstall = nil
        install()
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard isRecording() else { return false }
        postponedInstall = installHandler
        return true
    }

    /// The up-to-date prompt offers release notes. Open the published notes page.
    func standardUserDriverShowVersionHistory(for item: SUAppcastItem) {
        let url = item.fullReleaseNotesURL ?? item.releaseNotesURL
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }
}
