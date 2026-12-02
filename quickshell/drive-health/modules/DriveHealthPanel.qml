import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import "../components/Bloom.js" as Bloom

// Drive health panel — SMART via udisks2 (no root), disk space, live throughput,
// read/write speed test, and SMART self-test. Adapted from uthman_dotfiles.
PanelWindow {
    id: root

    property var colors
    property bool open: false

    // --- drive identity ---
    property string devName: ""
    property string model: ""
    property string sizeStr: ""
    // --- SMART (udisks, no root) ---
    property bool smartOk: false
    property bool failing: false
    property real tempC: 0
    property bool hasTemp: false
    property real powerHours: 0
    property bool hasHours: false
    property string selftest: ""
    property int lifeLeftPct: -1
    property bool hasLifeLeft: lifeLeftPct >= 0
    property real yearsLeftEst: -1
    property bool hasYearsLeft: yearsLeftEst >= 0
    // --- space: [{mp, pct, usedGb, totalGb}] ---
    property var parts: []
    // --- throughput ---
    property real readKBs: 0
    property real writeKBs: 0
    property var rHist: []
    property var wHist: []
    property real lastRSectors: -1
    property real lastWSectors: -1
    // --- speed test ---
    property bool speedBusy: false
    property string speedMsg: ""
    property real writeMBs: 0
    property real readMBs: 0
    property real liveWriteMBs: 0
    property real liveReadMBs: 0
    property real vortexPhase: 0
    property string speedFile: ""
    // --- self-test ---
    property bool selfBusy: false
    property string selfMsg: ""
    property string note: ""
    property string wearNote: ""
    readonly property string noteText: root.failing ? root.note : (root.note !== "" ? root.note : root.wearNote)

    anchors { top: true; bottom: true; left: true; right: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    focusable: true
    visible: root.open || closeAnim.running
    WlrLayershell.namespace: "qs-drive-health"
    WlrLayershell.layer: WlrLayer.Overlay

    function fmtGb(b) { return (b / 1073741824).toFixed(1) + "G" }
    function fmtHours(h) {
        if (h < 1) return "—"
        if (h < 24) return Math.round(h) + "h"
        if (h < 24 * 365) return Math.round(h / 24) + "d"
        return (h / 24 / 365).toFixed(1) + "y"
    }
    function fmtRate(kbs) {
        if (kbs >= 1024) return (kbs / 1024).toFixed(1) + " MB/s"
        return Math.round(kbs) + " KB/s"
    }

    function refreshStatic() {
        staticProc.command = ["sh", "-c", "lsblk -J -b -o NAME,MODEL,SIZE,TYPE -e 7,11,254 2>/dev/null; echo '---DF---'; df -B1 --output=target,used,avail / /home 2>/dev/null | tail -n +2"]
        staticProc.running = true
    }
    Process {
        id: staticProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                try {
                    var segs = text.split("---DF---")
                    var blk = JSON.parse(segs[0]).blockdevices || []
                    var disk = null
                    for (var i = 0; i < blk.length; i++) {
                        if (blk[i].type === "disk") { disk = blk[i]; break }
                    }
                    if (!disk && blk.length > 0) disk = blk[0]
                    if (disk) {
                        root.devName = disk.name || ""
                        root.model = String(disk.model || "").trim() || root.devName
                        root.sizeStr = disk.size ? (parseFloat(disk.size) / 1073741824).toFixed(1) + " GB" : ""
                        statView.path = ""
                        statView.path = "/sys/block/" + root.devName + "/stat"
                    }
                    var rows = []
                    if (segs.length > 1) {
                        var lines = segs[1].trim().split("\n")
                        for (var j = 0; j < lines.length; j++) {
                            var f = lines[j].trim().split(/\s+/)
                            if (f.length < 3) continue
                            var used = parseFloat(f[1]), avail = parseFloat(f[2])
                            var tot = used + avail
                            if (!(tot > 0)) continue
                            var dup = false
                            for (var k = 0; k < rows.length; k++) {
                                if (rows[k].mp !== f[0] && rows[k].totalGb === root.fmtGb(tot) && rows[k].usedGb === root.fmtGb(used)) { dup = true; break }
                            }
                            if (!dup) rows.push({ mp: f[0], pct: Math.round(100 * used / tot), usedGb: root.fmtGb(used), totalGb: root.fmtGb(tot) })
                        }
                    }
                    root.parts = rows
                } catch (e) {}
            }
        }
    }

    function refreshSmart() {
        smartProc.command = ["sh", "-c",
            "P=$(busctl --system call org.freedesktop.UDisks2 /org/freedesktop/UDisks2 org.freedesktop.DBus.ObjectManager GetManagedObjects 2>/dev/null | grep -oE '/org/freedesktop/UDisks2/drives/[A-Za-z0-9_]+' | head -1); " +
            "if [ -z \"$P\" ]; then echo SMART_NONE; exit 0; fi; " +
            "F=$(busctl --system get-property org.freedesktop.UDisks2 \"$P\" org.freedesktop.UDisks2.Drive.Ata SmartFailing 2>/dev/null | awk '{print $2}'); " +
            "T=$(busctl --system get-property org.freedesktop.UDisks2 \"$P\" org.freedesktop.UDisks2.Drive.Ata SmartTemperature 2>/dev/null | awk '{print $2}'); " +
            "H=$(busctl --system get-property org.freedesktop.UDisks2 \"$P\" org.freedesktop.UDisks2.Drive.Ata SmartPowerOnSeconds 2>/dev/null | awk '{print $2}'); " +
            "S=$(busctl --system get-property org.freedesktop.UDisks2 \"$P\" org.freedesktop.UDisks2.Drive.Ata SmartSelftestStatus 2>/dev/null | awk '{print $2}' | tr -d '\"'); " +
            "echo \"SMART $F $T $H $S\""]
        smartProc.running = true
    }
    Process {
        id: smartProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var line = text.trim().split("\n").pop() || ""
                if (line.indexOf("SMART ") !== 0) {
                    root.smartOk = false
                    root.note = "SMART unavailable (is udisks2 running?)"
                    return
                }
                var p = line.split(/\s+/)
                root.smartOk = true
                root.failing = p[1] === "true"
                var k = parseFloat(p[2])
                root.hasTemp = k > 0
                root.tempC = root.hasTemp ? k - 273.15 : 0
                var s = parseFloat(p[3])
                root.hasHours = s > 0
                root.powerHours = root.hasHours ? s / 3600 : 0
                root.selftest = p.length > 4 ? p[4] : ""
                if (root.selfBusy && root.selftest !== "" && root.selftest !== "inprogress") {
                    root.selfBusy = false
                    root.selfMsg = "self-test: " + root.selftest
                }
                root.note = root.failing ? "DRIVE REPORTS FAILURE — back up now" : ""
            }
        }
    }

    function runSelftest() {
        if (root.selfBusy) return
        root.selfBusy = true
        root.selfMsg = "self-test running…"
        selfProc.command = ["sh", "-c",
            "P=$(busctl --system call org.freedesktop.UDisks2 /org/freedesktop/UDisks2 org.freedesktop.DBus.ObjectManager GetManagedObjects 2>/dev/null | grep -oE '/org/freedesktop/UDisks2/drives/[A-Za-z0-9_]+' | head -1); " +
            "if [ -z \"$P\" ]; then echo SELF_NONE; exit 0; fi; " +
            "busctl --system call org.freedesktop.UDisks2 \"$P\" org.freedesktop.UDisks2.Drive.Ata SmartSelftestStart sa{sv} short 0 >/dev/null 2>&1 && echo SELF_STARTED || echo SELF_DENIED"]
        selfProc.running = true
    }
    Process {
        id: selfProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var t = text
                if (t.indexOf("SELF_STARTED") === -1) {
                    root.selfBusy = false
                    root.selfMsg = t.indexOf("SELF_NONE") !== -1 ? "no drive found" : "couldn't start self-test"
                }
            }
        }
    }
    Timer {
        interval: 10000
        running: root.open && root.selfBusy
        repeat: true
        onTriggered: root.refreshSmart()
    }

    function refreshWear() {
        wearProc.command = ["python3", "-c",
            "import json,subprocess,re\n" +
            "try:\n" +
            "  p=subprocess.run(['busctl','--system','call','org.freedesktop.UDisks2','/org/freedesktop/UDisks2','org.freedesktop.DBus.ObjectManager','GetManagedObjects'],capture_output=True,text=True)\n" +
            "  m=re.search(r'/org/freedesktop/UDisks2/drives/[A-Za-z0-9_]+',p.stdout)\n" +
            "  if not m:\n    print('WEAR -1 -1'); raise SystemExit\n" +
            "  path=m.group(0)\n" +
            "  r=subprocess.run(['busctl','--system','--json=short','call','org.freedesktop.UDisks2',path,'org.freedesktop.UDisks2.Drive.Ata','SmartGetAttributes','a{sv}','0'],capture_output=True,text=True)\n" +
            "  d=json.loads(r.stdout); attrs=d['data'][0]\n" +
            "  wear_ids={169,177,202,231,232,233}\n" +
            "  wear_name_ids={230,234,251}\n" +
            "  life=None\n" +
            "  poh=None\n" +
            "  for a in attrs:\n" +
            "    aid=a[0]; name=str(a[1]).lower(); val=a[3]; raw=a[6]\n" +
            "    if aid==9 and isinstance(raw,int) and raw>0: poh=raw/3600.0\n" +
            "    is_wear = aid in wear_ids or (aid in wear_name_ids and any(k in name for k in ['life','wear','percent','remain','spare']))\n" +
            "    if is_wear and isinstance(val,int) and 0<=val<=100:\n" +
            "      life=val if life is None or val<life else life\n" +
            "  yrs=-1\n" +
            "  if life is not None and poh and poh>0:\n" +
            "    used=100-life\n" +
            "    if used>0: yrs=(life/used)*(poh/(24*365))\n" +
            "    elif used==0: yrs=-2\n" +
            "  print(f'WEAR {life if life is not None else -1} {yrs}')\n" +
            "except Exception:\n  print('WEAR -1 -1')"]
        wearProc.running = true
    }
    Process {
        id: wearProc
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var line = text.trim().split("\n").pop() || ""
                var m = line.match(/^WEAR\s+(-?[0-9.]+)\s+(-?[0-9.]+)/)
                if (!m) return
                var life = parseFloat(m[1])
                var yrs = parseFloat(m[2])
                root.lifeLeftPct = life >= 0 ? Math.round(life) : -1
                if (yrs === -2) root.yearsLeftEst = 999 // essentially unused
                else root.yearsLeftEst = yrs >= 0 ? yrs : -1
                root.wearNote = root.lifeLeftPct < 0 ? "No wear/life-left SMART attribute reported by this drive" : ""
            }
        }
    }

    Timer {
        interval: 1000
        running: root.open
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (root.devName !== "") {
                statView.path = ""
                statView.path = "/sys/block/" + root.devName + "/stat"
            }
        }
    }
    FileView {
        id: statView
        printErrors: false
        onLoaded: {
            var f = text().trim().split(/\s+/)
            if (f.length < 10) return
            var rs = parseFloat(f[2]), ws = parseFloat(f[6])
            if (root.lastRSectors >= 0 && rs >= root.lastRSectors && ws >= root.lastWSectors) {
                root.readKBs = (rs - root.lastRSectors) * 512 / 1024
                root.writeKBs = (ws - root.lastWSectors) * 512 / 1024
                var rh = root.rHist.slice(); rh.push(root.readKBs); if (rh.length > 50) rh.shift(); root.rHist = rh
                var wh = root.wHist.slice(); wh.push(root.writeKBs); if (wh.length > 50) wh.shift(); root.wHist = wh
            }
            root.lastRSectors = rs
            root.lastWSectors = ws
        }
    }
    Timer { interval: 5000; running: root.open; repeat: true; onTriggered: root.refreshSmart() }

    onOpenChanged: {
        if (open) {
            root.lastRSectors = -1
            root.refreshStatic()
            root.refreshSmart()
            root.refreshWear()
            openAnim.restart()
        } else closeAnim.restart()
    }

    Timer { interval: 30000; running: root.open; repeat: true; onTriggered: root.refreshWear() }

    function runSpeed() {
        if (root.speedBusy) return
        root.speedBusy = true
        root.speedMsg = "testing…"
        root.writeMBs = 0; root.readMBs = 0; root.liveWriteMBs = 0; root.liveReadMBs = 0
        var f = Quickshell.env("HOME") + "/.cache/drive-speed-test.tmp"
        var q = function (s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
        root.speedFile = f
        writeProc.command = ["sh", "-c", "dd if=/dev/zero of=" + q(f) + " bs=1M count=1024 oflag=direct status=progress"]
        writeProc.running = true
    }
    Process {
        id: writeProc
        stderr: StdioCollector {
            waitForEnd: false
            onTextChanged: {
                var hits = text.match(/([0-9.]+)\s+([GM])B\/s/g)
                if (hits && hits.length > 0) {
                    var last = hits[hits.length - 1].split(" ")[0]
                    root.liveWriteMBs = parseFloat(last) * (hits[hits.length - 1].indexOf("GB/s") !== -1 ? 1024 : 1)
                }
            }
        }
        onExited: function (code) {
            if (code === 0) {
                var q2 = function (s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }
                readProc.command = ["sh", "-c", "dd if=" + q2(root.speedFile) + " of=/dev/null bs=1M iflag=direct status=progress; rm -f " + q2(root.speedFile)]
                readProc.running = true
            } else {
                root.speedBusy = false
                root.speedMsg = "write test failed (disk full?)"
            }
        }
    }
    Process {
        id: readProc
        stderr: StdioCollector {
            waitForEnd: false
            onTextChanged: {
                var hits = text.match(/([0-9.]+)\s+([GM])B\/s/g)
                if (hits && hits.length > 0) {
                    var last = hits[hits.length - 1].split(" ")[0]
                    root.liveReadMBs = parseFloat(last) * (hits[hits.length - 1].indexOf("GB/s") !== -1 ? 1024 : 1)
                }
            }
        }
        onExited: function (rcode) {
            root.speedBusy = false
            if (rcode === 0 && root.liveReadMBs > 0) {
                root.writeMBs = root.liveWriteMBs; root.readMBs = root.liveReadMBs
                root.speedMsg = "write " + Math.round(root.writeMBs) + " MB/s · read " + Math.round(root.readMBs) + " MB/s"
            } else {
                root.speedMsg = "test failed"
            }
        }
    }

    Rectangle { anchors.fill: parent; color: "transparent"; MouseArea { anchors.fill: parent; onClicked: root.open = false } }

    Rectangle {
        id: card
        width: 680
        height: 620
        anchors.centerIn: parent
        radius: 16
        color: colors.alpha(colors.surface, 0.52)
        border.width: 1
        border.color: colors.alpha(colors.outline, 0.15)
        clip: true
        focus: root.open

        ParallelAnimation {
            id: openAnim
            NumberAnimation { target: card; property: "opacity"; from: 0; to: 1; duration: Bloom.normal; easing.type: Easing.Bezier; easing.bezierCurve: Bloom.out }
            NumberAnimation { target: card; property: "scale"; from: Bloom.panelScale; to: 1; duration: Bloom.panel; easing.type: Easing.Bezier; easing.bezierCurve: Bloom.spring }
        }
        ParallelAnimation {
            id: closeAnim
            NumberAnimation { target: card; property: "opacity"; to: 0; duration: Bloom.close; easing.type: Easing.Bezier; easing.bezierCurve: Bloom.out }
            NumberAnimation { target: card; property: "scale"; to: Bloom.panelScale; duration: Bloom.close; easing.type: Easing.Bezier; easing.bezierCurve: Bloom.out }
        }

        Rectangle { anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right; height: 1; color: colors.alpha(colors.primary, 0.12) }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 16
            spacing: 10

            RowLayout {
                Layout.fillWidth: true; spacing: 10
                Rectangle {
                    Layout.preferredWidth: 26; Layout.preferredHeight: 26; radius: 13
                    color: colors.alpha(colors.primary, 0.15); border.width: 1; border.color: colors.alpha(colors.primary, 0.3)
                    Text { anchors.centerIn: parent; text: "󰋊"; color: colors.primary; font.family: colors.fontSans; font.pixelSize: 12 }
                }
                Text { text: "DRIVE HEALTH"; color: colors.foreground; font.family: colors.fontSans; font.pixelSize: 12; font.weight: Font.ExtraBold; font.letterSpacing: 1.3 }
                Rectangle {
                    visible: root.devName !== ""
                    Layout.preferredWidth: devTxt.implicitWidth + 16; Layout.preferredHeight: 20; radius: 10
                    color: colors.alpha(colors.secondary, 0.14); border.width: 1; border.color: colors.alpha(colors.secondary, 0.35)
                    Text { id: devTxt; anchors.centerIn: parent; text: "/dev/" + root.devName; color: colors.secondary; font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold }
                }
                Item { Layout.fillWidth: true }
                Text { text: "R refresh"; color: colors.alpha(colors.outline, 0.45); font.family: colors.fontSans; font.pixelSize: 8 }
                Rectangle {
                    width: 28; height: 28; radius: 14
                    color: closeMa.containsMouse ? colors.alpha(colors.surfaceVariant, 0.6) : colors.alpha(colors.surface, 0.6)
                    border.width: 1; border.color: colors.alpha(colors.outline, 0.15)
                    Text { anchors.centerIn: parent; text: "󰅖"; color: colors.foreground; font.family: colors.fontSans; font.pixelSize: 12 }
                    MouseArea { id: closeMa; anchors.fill: parent; hoverEnabled: true; onClicked: root.open = false }
                }
            }

            Text {
                visible: root.noteText !== ""
                Layout.fillWidth: true; horizontalAlignment: Text.AlignHCenter
                text: root.noteText
                color: root.failing ? colors.error : colors.secondary
                font.family: colors.fontSans; font.pixelSize: 9; font.weight: Font.Bold; elide: Text.ElideRight
            }

            Rectangle {
                Layout.fillWidth: true; Layout.preferredHeight: 72; radius: 14
                color: colors.alpha(colors.surface, 0.45)
                border.width: 1; border.color: root.failing ? colors.alpha(colors.error, 0.35) : colors.alpha(colors.outline, 0.1)
                RowLayout {
                    anchors.fill: parent; anchors.leftMargin: 16; anchors.rightMargin: 16; spacing: 16
                    ColumnLayout {
                        spacing: 3; Layout.fillWidth: true
                        Text {
                            text: !root.smartOk ? "NO DATA" : root.failing ? "FAILING" : "HEALTHY"
                            color: !root.smartOk ? colors.alpha(colors.outline, 0.6) : root.failing ? colors.error : colors.secondary
                            font.family: colors.fontSans; font.pixelSize: 16; font.weight: Font.ExtraBold
                        }
                        Text {
                            text: root.model !== "" ? root.model + "  ·  " + root.sizeStr : "detecting drive…"
                            color: colors.alpha(colors.outline, 0.55); font.family: colors.fontSans; font.pixelSize: 9
                            elide: Text.ElideRight; Layout.fillWidth: true
                        }
                    }
                    Row {
                        spacing: 16; Layout.alignment: Qt.AlignVCenter
                        Column { spacing: 2
                            Text { text: "TEMP"; color: colors.alpha(colors.outline, 0.5); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 1.1; anchors.horizontalCenter: parent.horizontalCenter }
                            Text { text: root.hasTemp ? Math.round(root.tempC) + "°C" : "—"; color: colors.foreground; font.family: colors.fontSans; font.pixelSize: 14; font.weight: Font.ExtraBold; anchors.horizontalCenter: parent.horizontalCenter }
                        }
                        Column { spacing: 2
                            Text { text: "POWER ON"; color: colors.alpha(colors.outline, 0.5); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 1.1; anchors.horizontalCenter: parent.horizontalCenter }
                            Text { text: root.hasHours ? root.fmtHours(root.powerHours) : "—"; color: colors.foreground; font.family: colors.fontSans; font.pixelSize: 14; font.weight: Font.ExtraBold; anchors.horizontalCenter: parent.horizontalCenter }
                        }
                        Column { spacing: 2
                            Text { text: "SELF-TEST"; color: colors.alpha(colors.outline, 0.5); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 1.1; anchors.horizontalCenter: parent.horizontalCenter }
                            Text { text: root.selftest !== "" ? root.selftest : "—"; color: root.selftest === "success" ? colors.secondary : colors.foreground; font.family: colors.fontSans; font.pixelSize: 12; font.weight: Font.ExtraBold; anchors.horizontalCenter: parent.horizontalCenter }
                        }
                        Column { spacing: 2
                            Text { text: "LIFE LEFT"; color: colors.alpha(colors.outline, 0.5); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 1.1; anchors.horizontalCenter: parent.horizontalCenter }
                            Text {
                                text: root.hasLifeLeft ? (root.lifeLeftPct + "%") : "N/A"
                                color: !root.hasLifeLeft ? colors.alpha(colors.outline, 0.55)
                                     : root.lifeLeftPct <= 10 ? colors.error
                                     : root.lifeLeftPct <= 25 ? "#f5c46b"
                                     : colors.secondary
                                font.family: colors.fontSans; font.pixelSize: 14; font.weight: Font.ExtraBold; anchors.horizontalCenter: parent.horizontalCenter
                            }
                        }
                        Column { spacing: 2
                            Text { text: "EST. YEARS"; color: colors.alpha(colors.outline, 0.5); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 1.1; anchors.horizontalCenter: parent.horizontalCenter }
                            Text {
                                text: root.hasYearsLeft ? (root.yearsLeftEst >= 100 ? "100y+" : (root.yearsLeftEst >= 10 ? Math.round(root.yearsLeftEst) + "y" : root.yearsLeftEst.toFixed(1) + "y")) : "N/A"
                                color: !root.hasYearsLeft ? colors.alpha(colors.outline, 0.55)
                                     : root.yearsLeftEst <= 1 ? colors.error
                                     : root.yearsLeftEst <= 2 ? "#f5c46b"
                                     : colors.foreground
                                font.family: colors.fontSans; font.pixelSize: 14; font.weight: Font.ExtraBold; anchors.horizontalCenter: parent.horizontalCenter
                            }
                        }
                    }
                }
            }

            Text { text: "STORAGE"; color: colors.alpha(colors.outline, 0.6); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 2 }
            Repeater {
                model: root.parts
                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true; spacing: 10
                    Text { text: modelData.mp; color: colors.alpha(colors.foreground, 0.7); font.family: colors.fontSans; font.pixelSize: 9; Layout.preferredWidth: 50; elide: Text.ElideRight }
                    Rectangle {
                        Layout.fillWidth: true; height: 8; radius: 4; color: colors.alpha(colors.surfaceVariant, 0.4)
                        Rectangle {
                            width: parent.width * Math.min(100, modelData.pct) / 100; height: parent.height; radius: 4
                            color: modelData.pct > 90 ? colors.error : colors.primary
                            Behavior on width { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
                        }
                    }
                    Text { text: modelData.pct + "%"; color: modelData.pct > 90 ? colors.error : colors.alpha(colors.outline, 0.6); font.family: colors.fontSans; font.pixelSize: 9; font.weight: Font.Bold; Layout.preferredWidth: 30; horizontalAlignment: Text.AlignRight }
                    Text { text: modelData.usedGb + " / " + modelData.totalGb; color: colors.alpha(colors.outline, 0.5); font.family: colors.fontSans; font.pixelSize: 8 }
                }
            }

            Rectangle {
                Layout.fillWidth: true; Layout.preferredHeight: 120; radius: 12
                color: colors.alpha(colors.surface, 0.35); border.width: 1; border.color: colors.alpha(colors.outline, 0.08)
                ColumnLayout {
                    anchors.fill: parent; anchors.margins: 10; spacing: 4
                    RowLayout {
                        Layout.fillWidth: true
                        Text { text: "THROUGHPUT"; color: colors.alpha(colors.outline, 0.6); font.family: colors.fontSans; font.pixelSize: 8; font.weight: Font.Bold; font.letterSpacing: 1; Layout.fillWidth: true }
                        Text { text: "↓ " + root.fmtRate(root.readKBs) + "   ↑ " + root.fmtRate(root.writeKBs); color: colors.alpha(colors.foreground, 0.7); font.family: colors.fontSans; font.pixelSize: 9; font.weight: Font.Bold }
                    }
                    Canvas {
                        id: ioChart
                        Layout.fillWidth: true; Layout.fillHeight: true
                        antialiasing: true
                        Connections { target: root; function onRHistChanged() { ioChart.requestPaint() } }
                        onPaint: {
                            var ctx = getContext("2d"), W = width, H = height
                            ctx.clearRect(0, 0, W, H)
                            var all = root.rHist.concat(root.wHist), maxV = 10
                            for (var i = 0; i < all.length; i++) if (all[i] > maxV) maxV = all[i]
                            maxV *= 1.15
                            ctx.strokeStyle = colors.alpha(colors.outline, 0.06); ctx.lineWidth = 0.5
                            for (var g = 0; g < 4; g++) { var gy = H - (g / 3) * H; ctx.beginPath(); ctx.moveTo(0, gy); ctx.lineTo(W, gy); ctx.stroke() }
                            function drawSmooth(hist, strokeColor, fillColor) {
                                if (hist.length < 2) return
                                var n = hist.length, pts = []
                                for (var j = 0; j < n; j++) pts.push({ x: (j / (n - 1)) * W, y: H - (hist[j] / maxV) * (H - 4) })
                                ctx.beginPath(); ctx.moveTo(pts[0].x, H); ctx.lineTo(pts[0].x, pts[0].y)
                                for (var k = 1; k < pts.length; k++) { var cpx = (pts[k - 1].x + pts[k].x) / 2; ctx.bezierCurveTo(cpx, pts[k - 1].y, cpx, pts[k].y, pts[k].x, pts[k].y) }
                                ctx.lineTo(pts[pts.length - 1].x, H); ctx.closePath()
                                var grad = ctx.createLinearGradient(0, 0, 0, H); grad.addColorStop(0, fillColor); grad.addColorStop(1, "transparent")
                                ctx.fillStyle = grad; ctx.fill()
                                ctx.beginPath(); ctx.moveTo(pts[0].x, pts[0].y)
                                for (var l = 1; l < pts.length; l++) { var cpx2 = (pts[l - 1].x + pts[l].x) / 2; ctx.bezierCurveTo(cpx2, pts[l - 1].y, cpx2, pts[l].y, pts[l].x, pts[l].y) }
                                ctx.strokeStyle = strokeColor; ctx.lineWidth = 1.8; ctx.lineJoin = "round"; ctx.stroke()
                            }
                            drawSmooth(root.rHist, colors.secondary, colors.alpha(colors.secondary, 0.12))
                            drawSmooth(root.wHist, colors.primary, colors.alpha(colors.primary, 0.12))
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true; spacing: 10
                Rectangle {
                    width: 104; height: 28; radius: 14
                    color: root.speedBusy ? colors.alpha(colors.surfaceVariant, 0.4) : speedMa.containsMouse ? colors.alpha(colors.primary, 0.2) : colors.alpha(colors.primary, 0.08)
                    border.width: 1; border.color: colors.alpha(colors.primary, 0.3)
                    Text { anchors.centerIn: parent; text: root.speedBusy ? "testing…" : "speed test"; color: colors.primary; font.family: colors.fontSans; font.pixelSize: 9; font.weight: Font.Bold }
                    MouseArea { id: speedMa; anchors.fill: parent; hoverEnabled: true; onClicked: root.runSpeed() }
                }
                Text {
                    text: root.speedBusy ? ("write " + Math.round(root.liveWriteMBs) + " MB/s · read " + Math.round(root.liveReadMBs) + " MB/s") : root.speedMsg
                    color: colors.alpha(colors.foreground, 0.8); font.family: colors.fontSans; font.pixelSize: 10; elide: Text.ElideRight; Layout.fillWidth: true
                }
                Rectangle {
                    width: 104; height: 28; radius: 14
                    color: root.selfBusy ? colors.alpha(colors.surfaceVariant, 0.4) : selfMa.containsMouse ? colors.alpha(colors.tertiary, 0.2) : colors.alpha(colors.tertiary, 0.08)
                    border.width: 1; border.color: colors.alpha(colors.tertiary, 0.3)
                    Text { anchors.centerIn: parent; text: root.selfBusy ? "testing…" : "self-test"; color: colors.tertiary; font.family: colors.fontSans; font.pixelSize: 9; font.weight: Font.Bold }
                    MouseArea { id: selfMa; anchors.fill: parent; hoverEnabled: true; onClicked: root.runSelftest() }
                }
                Text { text: root.selfMsg; color: colors.alpha(colors.foreground, 0.8); font.family: colors.fontSans; font.pixelSize: 10; elide: Text.ElideRight; Layout.preferredWidth: 160 }
            }
        }

        Keys.onEscapePressed: root.open = false
        Keys.onPressed: (e) => {
            if (e.key === Qt.Key_R) { root.refreshStatic(); root.refreshSmart(); root.refreshWear(); e.accepted = true }
        }
    }
}
