import Quickshell
import Quickshell.Io
import QtQuick
import "components"
import "modules"

ShellRoot {
    id: root

    Colors { id: palette }

    Process {
        id: themeSync
        command: ["sh", "-c", "$HOME/.local/bin/sync-caelestia-colors"]
    }

    Timer {
        interval: 5000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: themeSync.running = true
    }

    DriveHealthPanel {
        id: drives
        colors: palette
    }

    IpcHandler {
        target: "drives"

        function toggle(): void { drives.open = !drives.open }
        function show(): void { drives.open = true }
        function hide(): void { drives.open = false }
    }
}
