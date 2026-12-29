import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick

// The panel behind the bar's items, the macOS bar's sketchybar/panel.html in
// QML. bar-backends/panels.py describes what each panel shows; the two pages
// only draw it, with the same sizes, so a change to one belongs in the other.
Scope {
    id: root

    required property var overlayController
    // The bar items panels open under when no click names one, by widget, and
    // `fallback` for an item that is hidden while it has nothing to report.
    required property var anchors
    required property int barHeight
    // Panels the bar describes itself, by widget; bar-panels describes the rest.
    required property var ownModels
    // A line above the rows while a widget's data cannot be refreshed.
    required property var warnings
    // Beside the calendar: past notifications, and the weather above the events.
    required property var notificationService
    required property var weatherService
    required property var clockService
    readonly property string overlayName: "panel"

    property bool shown: false
    property string widget: ""
    property var targetScreen: null
    property real anchorRight: 0 // the right edge of the bar item
    property var models: ({})
    property string error: ""
    property string selected: ""
    property string shownMonth: "" // yyyy-mm, of the calendar
    property string picked: "" // yyyy-mm-dd, or none

    property var readQueue: []
    property var runQueue: [] // {command, rowId, fromField}, the first one running
    // Rows whose command is done but whose model is not read yet.
    property var settling: [] // {widget, rowId}
    readonly property var busyRows: runQueue.concat(settling).map(run => run.rowId)

    // The bar's own services refresh the data behind a panel: on opening it, on
    // its refresh button, and after one of its commands.
    signal updateRequested(string widget)
    // A command of one of the bar's own models.
    signal ownCommand(string widget, string action)

    readonly property var model: ownModels[widget] ?? models[widget] ?? ({ title: "Loading…" })
    readonly property var field: model.input ?? (model.search ? { placeholder: model.search } : null)
    readonly property var presets: field?.presets ?? []
    readonly property var lines: (warnings[widget] ? [{ text: warnings[widget], tone: "muted" }] : []).concat(model.lines ?? [])
    // The calendar grows out of the bar's centre and lies in the middle of the
    // screen; the other panels hang under their item.
    readonly property bool central: widget === "clock"
    readonly property bool weatherShown: central && weatherService.available
    readonly property string weatherText: {
        if (!weatherShown)
            return "";
        const today = `${weatherService.words.charAt(0).toUpperCase()}${weatherService.words.slice(1)}, ${Math.round(weatherService.temperature)} °C`;
        const next = weatherService.daily[1];
        return next ? `${today}. Tomorrow ${Math.round(next.max)} °C, at night ${Math.round(next.min)} °C.` : today;
    }
    readonly property var words: model.search ? fold(input.text).split(/\s+/).filter(word => word !== "") : []
    // Headings and rows in the order they are drawn.
    readonly property var entries: {
        const drawn = [];
        for (const section of (model.sections ?? []).filter(section => listed(section))) {
            const rows = section.rows.filter(row => matches(row));
            if (rows.length === 0)
                continue;
            if (section.title)
                drawn.push({
                    heading: section.title,
                    note: words.length > 0 ? String(rows.length) : section.note ?? "",
                    tone: section.tone ?? "subdued"
                });
            drawn.push(...rows);
        }
        return drawn;
    }
    readonly property string emptyText: entries.length > 0 ? "" : words.length > 0 ? "Nothing matches" : picked !== "" ? `Nothing on ${dayText(picked)}` : model.empty ?? ""

    // The calendar. Days are handled as yyyy-mm-dd in UTC, away from clock
    // changes.
    readonly property var calendar: model.calendar ?? null
    readonly property var monthNames: ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    readonly property var weekdayNames: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    readonly property string firstDrawnDay: shownMonth === "" ? "" : dayAt(`${shownMonth}-01`, -weekday(`${shownMonth}-01`))
    readonly property var datedDays: calendar ? (model.sections ?? []).map(section => section.date) : []
    readonly property string footerText: words.length > 0 ? "" : model.footer ?? ""

    onEntriesChanged: {
        const rows = entries.filter(entry => entry.id !== undefined);
        if (!rows.some(row => row.id === selected))
            selected = words.length > 0 && rows.length > 0 ? rows[0].id : "";
    }

    function toneColor(tone: var): color {
        return ({ accent: "@accent@", muted: "@muted@", subdued: "@subdued@" })[tone] ?? "@text@";
    }

    function fold(text: string): string {
        return text.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    }

    function matches(row: var): bool {
        if (words.length === 0)
            return !row.hidden || picked !== "";
        const text = fold([row.title, row.detail, row.meta, row.keywords].filter(part => part).join(" "));
        return words.every(word => text.includes(word));
    }

    function dayAt(day: string, by: int): string {
        return new Date(Date.parse(`${day}T00:00:00Z`) + by * 86400000).toISOString().slice(0, 10);
    }

    function weekday(day: string): int {
        return (new Date(`${day}T00:00:00Z`).getUTCDay() + 6) % 7;
    }

    function dayText(day: string): string {
        return `${weekdayNames[weekday(day)]} ${Number(day.slice(8))} ${monthNames[Number(day.slice(5, 7)) - 1].slice(0, 3)}`;
    }

    function listed(section: var): bool {
        if (!calendar)
            return true;
        if (picked !== "")
            return section.date === picked;
        return section.date >= calendar.today && section.date <= calendar.until;
    }

    // Picks a day, or with "" goes back to today and what comes up.
    function pick(day: string): void {
        const month = (day || calendar.today).slice(0, 7);
        if (month < calendar.first || month > calendar.last)
            return;
        picked = day;
        shownMonth = month;
        list.contentY = 0;
    }

    function turnMonth(by: int): void {
        const index = Number(shownMonth.slice(0, 4)) * 12 + Number(shownMonth.slice(5)) - 1 + by;
        const month = `${Math.floor(index / 12)}-${String(index % 12 + 1).padStart(2, "0")}`;
        if (month >= calendar.first && month <= calendar.last)
            shownMonth = month;
    }

    onCalendarChanged: if (calendar && shownMonth === "") shownMonth = calendar.today.slice(0, 7)

    function isOpen(name: string): bool {
        return shown && widget === name;
    }

    function open(name: string, item: var): void {
        overlayController.claim(overlayName);
        widget = name;
        const anchor = item ?? (anchors[name]?.visible ? anchors[name] : anchors.fallback);
        targetScreen = anchor.QsWindow.window.screen;
        anchorRight = anchor.mapToItem(null, anchor.width, 0).x;
        error = "";
        input.text = "";
        selected = "";
        picked = "";
        shownMonth = calendar ? calendar.today.slice(0, 7) : "";
        list.contentY = 0;
        shown = true;
        focusField();
        updateRequested(name);
        refresh(name);
    }

    // Also when a panel opened before its contents were read gets its field.
    onFieldChanged: if (shown && !input.activeFocus) focusField()

    function focusField(): void {
        Qt.callLater(() => (field ? input : keys).forceActiveFocus());
    }

    function close(): void {
        if (!shown)
            return;
        shown = false;
        settling = [];
        overlayController.release(overlayName);
    }

    function toggle(name: string, item: var): void {
        if (isOpen(name))
            close();
        else
            open(name, item);
    }

    function refresh(name: string): void {
        if (name in ownModels || readQueue.includes(name))
            return;
        readQueue = readQueue.concat([name]);
        readNext();
    }

    function readNext(): void {
        if (reader.busy || readQueue.length === 0)
            return;
        reader.busy = true;
        reader.widget = readQueue[0];
        readQueue = readQueue.slice(1);
        reader.exec(["@barPanels@", reader.widget]);
    }

    function applyModel(name: string, text: string): void {
        // Nothing is printed while the data is being fetched anew.
        if (text === "")
            return;
        settling = settling.filter(run => run.widget !== name);
        if (text === reader.texts[name])
            return;
        reader.texts[name] = text;
        models = Object.assign({}, models, { [name]: JSON.parse(text) });
    }

    function run(command: var, rowId: string, closes: bool, fromField: bool): void {
        // A second Enter or click while the first is still under way: Notion
        // takes seconds, and would get the task twice.
        const same = JSON.stringify(command);
        if (runQueue.some(run => JSON.stringify(run.command) === same) || (rowId !== "" && !closes && busyRows.includes(rowId)))
            return;
        error = "";
        if (command[0] in ownModels && ["log", "retry", "htop"].includes(command[1])) {
            if (closes)
                close();
            ownCommand(command[0], command[1]);
        } else if (closes) {
            close();
            Quickshell.execDetached(["@barPanels@"].concat(command));
        } else if (command.length === 1) {
            updateRequested(command[0]);
            refresh(command[0]);
        } else {
            runQueue = runQueue.concat([{ command: command, rowId: rowId, fromField: fromField }]);
            runNext();
        }
    }

    function runNext(): void {
        if (runner.running || runQueue.length === 0)
            return;
        runner.errorText = "";
        runner.exec(["@barPanels@"].concat(runQueue[0].command));
    }

    function finishRun(exitCode: int, message: string): void {
        const finished = runQueue[0];
        const name = finished.command[0];
        runQueue = runQueue.slice(1);
        if (exitCode === 0) {
            // Unless something else has been typed since.
            if (finished.fromField && isOpen(name) && input.text.trim() === finished.command[finished.command.length - 1])
                input.text = "";
            settling = settling.concat([{ widget: name, rowId: finished.rowId }]);
            updateRequested(name);
            refresh(name);
        } else if (isOpen(name)) {
            error = message.trim() || "That did not work";
        }
        runNext();
    }

    function runRow(row: var): void {
        if (row?.command)
            run(row.command, row.id, row.closes ?? false, false);
    }

    function submit(): void {
        const text = input.text.trim();
        if (model.input && text !== "")
            run(model.input.command.concat([text]), "", false, true);
        else
            runRow(entries.find(entry => entry.id === selected));
    }

    function step(by: int): void {
        const rows = entries.filter(entry => entry.command !== undefined);
        if (rows.length === 0)
            return;
        const at = rows.findIndex(row => row.id === selected);
        selected = rows[at < 0 ? (by > 0 ? 0 : rows.length - 1) : (at + by + rows.length) % rows.length].id;
        list.reveal(entries.findIndex(entry => entry.id === selected));
    }

    Connections {
        target: root.overlayController

        function onDismissRequested(except: string): void {
            if (except !== root.overlayName)
                root.close();
        }
    }

    // Read every panel once, so that the first opening has something to show.
    Component.onCompleted: ["timers", "ai", "todos", "work", "clock"].forEach(name => refresh(name))

    Process {
        id: reader

        // Not `running`, which stays false for a process started while the bar
        // is still loading.
        property bool busy: false
        property string widget: ""
        property var texts: ({})

        stdout: StdioCollector {
            onStreamFinished: root.applyModel(reader.widget, this.text.trim())
        }
        onExited: Qt.callLater(() => {
            busy = false;
            root.readNext();
        })
    }

    Process {
        id: runner

        property string errorText: ""

        stderr: StdioCollector {
            onStreamFinished: runner.errorText = this.text
        }
        onExited: exitCode => Qt.callLater(() => root.finishRun(exitCode, runner.errorText))
    }

    Timer {
        interval: root.widget === "timers" ? 1000 : 30000
        repeat: true
        running: root.isOpen("timers") || root.isOpen("clock")
        onTriggered: root.refresh(root.widget)
    }

    // Text with the page's line height of 1.3.
    component Label: Text {
        color: "@text@"
        textFormat: Text.PlainText
        lineHeightMode: Text.FixedHeight
        lineHeight: 1.3 * font.pixelSize
        verticalAlignment: Text.AlignVCenter
        font.family: "@fontFamily@"
        font.pixelSize: 13
    }

    component GlyphButton: Rectangle {
        id: glyphButton

        property string glyph: ""
        property string label: ""
        property color tint: "@subdued@"
        signal pressed

        width: 28
        height: 28
        radius: 8
        color: glyphMouse.containsMouse ? "@accentSurface@" : "transparent"
        Accessible.role: Accessible.Button
        Accessible.name: label
        Accessible.onPressAction: pressed()

        Text {
            anchors.centerIn: parent
            text: glyphButton.glyph
            color: glyphButton.tint
            font.family: "@fontFamily@"
            font.pixelSize: 13
        }

        MouseArea {
            id: glyphMouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: glyphButton.pressed()
        }
    }

    // Covers a screen below its bar, so that a click anywhere closes the panel
    // and one on another bar item opens that item's.
    component Backdrop: PanelWindow {
        id: backdrop

        visible: root.shown
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"
        anchors.top: true
        anchors.bottom: true
        anchors.left: true
        anchors.right: true
        WlrLayershell.namespace: "tom-panel"
        WlrLayershell.layer: WlrLayer.Overlay

        mask: Region {
            y: root.barHeight
            width: backdrop.width
            height: backdrop.height - root.barHeight
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onPressed: root.close()
        }
    }

    Variants {
        model: Quickshell.screens.filter(screen => screen !== root.targetScreen)

        Backdrop {
            required property var modelData

            screen: modelData
        }
    }

    Backdrop {
        id: window

        screen: root.targetScreen ?? Quickshell.screens[0]
        WlrLayershell.keyboardFocus: root.shown ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

        Rectangle {
            id: card

            // The centre's date stays in place at the top of its sheet.
            readonly property bool inBar: root.central && window.width >= 1700
            readonly property real head: inBar ? 30 : 0
            readonly property bool beside: root.central && window.width > 1000
            // Everything but the rows; they scroll when the rest is too tall.
            readonly property real fixedHeight: 26 + head + header.height
                + (root.weatherShown ? 10 + weather.height : 0)
                + (root.field ? 10 + form.height : 0)
                + (root.presets.length > 0 ? 10 + presetRow.height : 0)
                + (root.calendar ? 10 + calendarColumn.height : 0)
                + (root.error !== "" ? 10 + errorLine.height : 0)
                + (root.lines.length > 0 ? 10 + lineColumn.height : 0)
                + (root.entries.length > 0 ? 10 : 0)
                + (root.emptyText !== "" ? 10 + emptyLine.height : 0)
                + (root.footerText !== "" ? 10 + footerLine.height : 0)

            x: root.central ? (window.width - width) / 2 : Math.max(8, Math.min(root.anchorRight, window.width - 8) - width)
            y: inBar ? 3 : root.barHeight + 5
            width: beside ? 800 : root.model.wide ? 460 : 380
            height: fixedHeight + list.height
            radius: root.central ? 20 : 18
            color: Look.sheet
            border.width: 1
            border.color: Look.hair

            // Unfolds from the bar.
            transformOrigin: Item.Top
            opacity: root.shown ? 1 : 0
            scale: root.shown ? 1 : 0.94
            transform: Translate {
                y: root.shown ? 0 : -14

                Behavior on y {
                    NumberAnimation { duration: 340; easing.type: Easing.OutQuint }
                }
            }
            Behavior on opacity {
                NumberAnimation { duration: 180 }
            }
            Behavior on scale {
                NumberAnimation { duration: 340; easing.type: Easing.OutQuint }
            }

            // Keeps clicks between the controls from reaching the backdrop.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
            }

            Item {
                id: keys

                anchors.fill: parent
                Keys.onPressed: event => {
                    const control = event.modifiers === Qt.ControlModifier;
                    const days = ({ [Qt.Key_Left]: -1, [Qt.Key_Right]: 1, [Qt.Key_Up]: -7, [Qt.Key_Down]: 7 })[event.key];
                    if (event.key === Qt.Key_Escape)
                        root.close();
                    else if (root.calendar && days !== undefined)
                        root.pick(root.dayAt(root.picked || root.calendar.today, days));
                    else if (root.calendar && (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown))
                        root.turnMonth(event.key === Qt.Key_PageUp ? -1 : 1);
                    else if (root.calendar && event.key === Qt.Key_Home)
                        root.pick("");
                    else if (event.key === Qt.Key_Down || (control && event.key === Qt.Key_N))
                        root.step(1);
                    else if (event.key === Qt.Key_Up || (control && event.key === Qt.Key_P))
                        root.step(-1);
                    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                        root.submit();
                    else
                        return;
                    event.accepted = true;
                }

                Item {
                    x: 15
                    width: parent.width - 30
                    height: 30
                    visible: card.inBar

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: Qt.formatDateTime(root.clockService.date, "ddd d MMM")
                        color: Look.subdued
                        font.weight: Font.DemiBold
                    }
                    RollingText {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: Qt.formatDateTime(root.clockService.date, "HH:mm")
                        size: 13
                        weight: Font.Bold
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.close()
                    }
                }

                NotificationHistory {
                    x: 392
                    y: card.head + 13
                    width: parent.width - x - 13
                    height: parent.height - y - 13
                    visible: card.beside
                    service: root.notificationService
                }

                Column {
                    x: 13
                    y: card.head + 13
                    width: (card.beside ? 380 : parent.width) - 26
                    spacing: 10

                    Item {
                        id: header

                        width: parent.width
                        height: root.model.refresh ? refreshButton.height : title.height

                        Label {
                            id: title

                            x: 4
                            width: status.x - 12
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.model.title
                            elide: Text.ElideRight
                            font.pixelSize: 15
                            font.weight: Font.DemiBold
                        }

                        Label {
                            id: status

                            x: (root.model.refresh ? refreshButton.x - 8 : parent.width - 4) - width
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.model.status ?? ""
                            color: root.toneColor(root.model.tone ?? "subdued")
                        }

                        GlyphButton {
                            id: refreshButton

                            x: parent.width - 4 - width
                            visible: root.model.refresh !== undefined
                            glyph: "󰑐"
                            label: "Refresh"
                            onPressed: root.run(root.model.refresh, "", false, false)
                        }
                    }

                    Rectangle {
                        id: form

                        width: parent.width
                        height: 40
                        visible: root.field !== null
                        radius: 10
                        color: "@field@"
                        border.width: input.activeFocus ? 1 : 0
                        border.color: "@accent@"

                        TextInput {
                            id: input

                            anchors.left: parent.left
                            anchors.right: root.field?.button ? submitButton.left : parent.right
                            anchors.leftMargin: 12
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            color: "@text@"
                            selectionColor: "@accent@"
                            selectedTextColor: "#11111b"
                            selectByMouse: true
                            clip: true
                            font.family: "@fontFamily@"
                            font.pixelSize: 14
                            onTextEdited: if (root.model.search) list.contentY = 0
                        }

                        Text {
                            anchors.fill: input
                            visible: input.text === ""
                            text: root.field?.placeholder ?? ""
                            color: "@subdued@"
                            elide: Text.ElideRight
                            font: input.font
                        }

                        Rectangle {
                            id: submitButton

                            anchors.right: parent.right
                            anchors.rightMargin: 5
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.field?.button !== undefined
                            width: submitText.implicitWidth + 30
                            height: 30
                            radius: 8
                            color: "@accentSurface@"
                            border.width: 1
                            border.color: "@border@"

                            Text {
                                id: submitText

                                anchors.centerIn: parent
                                text: root.field?.button ?? ""
                                color: "@accent@"
                                font.family: "@fontFamily@"
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.submit()
                            }
                        }
                    }

                    Row {
                        id: presetRow

                        width: parent.width
                        height: 28
                        visible: root.presets.length > 0
                        spacing: 6

                        Repeater {
                            model: root.presets

                            Rectangle {
                                required property string modelData

                                width: (presetRow.width - 6 * (root.presets.length - 1)) / root.presets.length
                                height: 28
                                radius: 8
                                color: presetMouse.containsMouse ? "@accentSurface@" : "@field@"
                                border.width: 1
                                border.color: "@border@"

                                Text {
                                    anchors.centerIn: parent
                                    text: parent.modelData
                                    color: "@text@"
                                    font.family: "@fontFamily@"
                                    font.pixelSize: 12
                                }

                                MouseArea {
                                    id: presetMouse

                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.run(root.field.command.concat([parent.modelData]), "", false, false)
                                }
                            }
                        }
                    }

                    Column {
                        id: calendarColumn

                        width: parent.width
                        visible: root.calendar !== null

                        Item {
                            width: parent.width
                            height: 28

                            GlyphButton {
                                visible: root.calendar !== null && root.shownMonth > root.calendar.first
                                glyph: "󰅁"
                                label: "Previous month"
                                onPressed: root.turnMonth(-1)
                            }

                            Label {
                                anchors.centerIn: parent
                                text: root.shownMonth === "" ? "" : `${root.monthNames[Number(root.shownMonth.slice(5)) - 1]} ${root.shownMonth.slice(0, 4)}`
                                font.weight: Font.DemiBold

                                MouseArea {
                                    anchors.fill: parent
                                    anchors.margins: -6
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pick("")
                                }
                            }

                            GlyphButton {
                                x: parent.width - width
                                visible: root.calendar !== null && root.shownMonth < root.calendar.last
                                glyph: "󰅂"
                                label: "Next month"
                                onPressed: root.turnMonth(1)
                            }
                        }

                        Item {
                            width: 1
                            height: 4
                        }

                        Row {
                            Repeater {
                                model: root.weekdayNames

                                Text {
                                    required property string modelData

                                    width: calendarColumn.width / 7
                                    height: 18
                                    text: modelData.slice(0, 2)
                                    color: "@subdued@"
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    font.family: "@fontFamily@"
                                    font.pixelSize: 11
                                }
                            }
                        }

                        Grid {
                            columns: 7

                            Repeater {
                                model: 42

                                Rectangle {
                                    id: dayCell

                                    required property int index
                                    readonly property string day: root.firstDrawnDay === "" ? "" : root.dayAt(root.firstDrawnDay, index)
                                    readonly property bool today: root.calendar !== null && day === root.calendar.today
                                    readonly property bool otherMonth: day.slice(0, 7) !== root.shownMonth

                                    width: calendarColumn.width / 7
                                    height: 30
                                    radius: 8
                                    opacity: otherMonth ? 0.5 : 1
                                    color: dayMouse.containsMouse || (day !== "" && day === root.picked) ? "@accentSurface@" : "transparent"
                                    border.width: day !== "" && day === root.picked ? 1 : 0
                                    border.color: "@accent@"

                                    Text {
                                        id: dayNumber

                                        anchors.centerIn: parent
                                        text: Number(dayCell.day.slice(8))
                                        color: dayCell.today ? "@accent@" : dayCell.otherMonth ? "@subdued@" : "@text@"
                                        font.family: "@fontFamily@"
                                        font.pixelSize: 13
                                        font.weight: dayCell.today ? Font.DemiBold : Font.Normal
                                    }

                                    Rectangle {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        y: 22
                                        width: 4
                                        height: 4
                                        visible: root.datedDays.includes(dayCell.day)
                                        radius: 2
                                        color: dayNumber.color
                                    }

                                    MouseArea {
                                        id: dayMouse

                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.pick(dayCell.day === root.picked ? "" : dayCell.day)
                                    }
                                }
                            }
                        }
                    }

                    // Open-Meteo's licence asks for a link wherever its data is shown.
                    Column {
                        id: weather

                        x: 4
                        width: parent.width - 8
                        visible: root.weatherShown

                        Label {
                            width: parent.width
                            text: root.weatherText
                            wrapMode: Text.Wrap
                        }
                        Label {
                            text: "Weather data by Open-Meteo.com, CC BY 4.0"
                            color: creditMouse.containsMouse ? Look.accent : Look.subdued
                            font.pixelSize: 10
                            font.underline: creditMouse.containsMouse

                            MouseArea {
                                id: creditMouse

                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.run(["clock", "open", "https://open-meteo.com/"], "", true, false)
                            }
                        }
                    }

                    Label {
                        id: errorLine

                        x: 4
                        width: parent.width - 8
                        visible: root.error !== ""
                        text: root.error
                        color: "@muted@"
                        wrapMode: Text.Wrap
                        font.pixelSize: 12
                    }

                    Column {
                        id: lineColumn

                        x: 4
                        width: parent.width - 8
                        visible: root.lines.length > 0
                        spacing: 4

                        Repeater {
                            model: root.lines

                            Label {
                                required property var modelData

                                width: lineColumn.width
                                text: modelData.text
                                color: root.toneColor(modelData.tone)
                                wrapMode: Text.Wrap
                                font.pixelSize: 12
                            }
                        }
                    }

                    Flickable {
                        id: list

                        function reveal(index: int): void {
                            const entry = repeater.itemAt(index);
                            if (entry)
                                contentY = Math.max(entry.y + entry.height - height, Math.min(contentY, entry.y));
                        }

                        width: parent.width
                        height: Math.min(contentHeight, Math.min(640, window.height - card.y - 8) - card.fixedHeight)
                        visible: root.entries.length > 0
                        contentHeight: entryColumn.height
                        boundsBehavior: Flickable.StopAtBounds
                        clip: true

                        Column {
                            id: entryColumn

                            width: parent.width

                            // Counted, not listed: a model read again every
                            // second then updates the rows in place and does
                            // not replace the one under the pointer.
                            Repeater {
                                id: repeater

                                model: root.entries.length

                                Item {
                                    id: entry

                                    required property int index
                                    readonly property var entryData: root.entries[index] ?? ({})
                                    readonly property bool isHeading: entryData.heading !== undefined
                                    readonly property color tint: root.toneColor(entryData.tone)

                                    width: entryColumn.width
                                    height: isHeading ? heading.y + heading.height + 4 : row.height

                                    Item {
                                        id: heading

                                        y: entry.index > 0 ? 12 : 0
                                        width: parent.width
                                        height: 15.6
                                        visible: entry.isHeading

                                        Label {
                                            x: 4
                                            text: entry.entryData.heading ?? ""
                                            color: entry.tint
                                            font.pixelSize: 12
                                            font.weight: Font.DemiBold
                                        }

                                        Label {
                                            x: parent.width - 4 - width
                                            text: entry.entryData.note ?? ""
                                            color: "@subdued@"
                                            font.pixelSize: 12
                                        }
                                    }

                                    Rectangle {
                                        id: row

                                        readonly property var check: entry.entryData.check
                                        readonly property var buttons: entry.entryData.buttons ?? []
                                        readonly property bool done: check?.done ?? false
                                        readonly property bool hasMeter: entry.entryData.fraction !== undefined

                                        width: parent.width
                                        height: Math.max(38, main.height + 10)
                                        visible: !entry.isHeading
                                        radius: 10
                                        opacity: root.busyRows.includes(entry.entryData.id) ? 0.45 : 1
                                        color: mainMouse.containsMouse || (root.selected !== "" && root.selected === entry.entryData.id)
                                            ? "@accentSurface@" : "transparent"

                                        MouseArea {
                                            id: mainMouse

                                            x: main.x
                                            width: main.width
                                            height: parent.height
                                            hoverEnabled: true
                                            cursorShape: entry.entryData.command ? Qt.PointingHandCursor : Qt.ArrowCursor
                                            // The pointer and the arrow keys move one highlight, not two.
                                            onPositionChanged: root.selected = ""
                                            onClicked: root.runRow(entry.entryData)
                                        }

                                        Row {
                                            x: 8
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 10

                                            Rectangle {
                                                width: 18
                                                height: 18
                                                visible: row.check !== undefined
                                                radius: 5
                                                color: row.done || checkMouse.containsMouse ? "@accentSurface@" : "transparent"
                                                border.width: 1
                                                border.color: entry.tint
                                                Accessible.role: Accessible.CheckBox
                                                Accessible.name: row.check?.label ?? ""
                                                Accessible.checked: row.done

                                                Text {
                                                    anchors.centerIn: parent
                                                    visible: row.done || checkMouse.containsMouse
                                                    text: "󰄬"
                                                    color: entry.tint
                                                    font.family: "@fontFamily@"
                                                    font.pixelSize: 12
                                                }

                                                MouseArea {
                                                    id: checkMouse

                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.run(row.check.command, entry.entryData.id, false, false)
                                                }
                                            }

                                            Text {
                                                width: 18
                                                anchors.verticalCenter: parent.verticalCenter
                                                visible: entry.entryData.icon !== undefined
                                                text: entry.entryData.icon ?? ""
                                                color: entry.tint
                                                horizontalAlignment: Text.AlignHCenter
                                                font.family: "@fontFamily@"
                                                font.pixelSize: 15
                                            }
                                        }

                                        Item {
                                            id: main

                                            x: 8 + (row.check ? 28 : 0) + (entry.entryData.icon ? 28 : 0)
                                            width: parent.width - x - 8 - 38 * row.buttons.length
                                            height: name.height + (row.hasMeter ? 12 : 0) + (detail.text !== "" ? detail.height : 0)
                                            anchors.verticalCenter: parent.verticalCenter

                                            Label {
                                                id: name

                                                width: meta.text === "" ? parent.width : meta.x - 12
                                                text: entry.entryData.title ?? ""
                                                color: row.done ? "@subdued@" : "@text@"
                                                elide: Text.ElideRight
                                                // The narrow panels are short enough to give
                                                // a long title a second line.
                                                wrapMode: root.model.wide ? Text.NoWrap : Text.Wrap
                                                maximumLineCount: root.model.wide ? 1 : 2
                                                font.weight: Font.DemiBold
                                                font.strikeout: row.done
                                            }

                                            Label {
                                                id: meta

                                                x: parent.width - width
                                                y: 2
                                                text: entry.entryData.meta ?? ""
                                                color: entry.tint
                                                font.pixelSize: 11
                                            }

                                            Rectangle {
                                                y: name.height + 5
                                                width: parent.width
                                                height: 4
                                                visible: row.hasMeter
                                                radius: 2
                                                color: "@field@"

                                                Rectangle {
                                                    width: parent.width * (entry.entryData.fraction ?? 0)
                                                    height: 4
                                                    radius: 2
                                                    color: entry.tint

                                                    Behavior on width {
                                                        NumberAnimation { duration: 600; easing.type: Easing.OutQuint }
                                                    }
                                                }
                                            }

                                            Label {
                                                id: detail

                                                y: parent.height - height
                                                width: parent.width
                                                visible: text !== ""
                                                text: entry.entryData.detail ?? ""
                                                color: root.toneColor(entry.entryData.detailTone ?? "subdued")
                                                elide: Text.ElideRight
                                                wrapMode: maximumLineCount > 1 ? Text.Wrap : Text.NoWrap
                                                maximumLineCount: entry.entryData.detailLines ?? 1
                                                font.pixelSize: 11
                                            }
                                        }

                                        Row {
                                            x: parent.width - 8 - width
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 10

                                            Repeater {
                                                model: row.buttons.length

                                                GlyphButton {
                                                    required property int index
                                                    readonly property var button: row.buttons[index] ?? ({})

                                                    glyph: button.icon ?? ""
                                                    label: button.label ?? ""
                                                    tint: root.toneColor(button.tone ?? "subdued")
                                                    onPressed: root.run(button.command, entry.entryData.id, false, false)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Label {
                        id: emptyLine

                        width: parent.width
                        height: 45
                        visible: root.emptyText !== ""
                        text: root.emptyText
                        color: "@subdued@"
                        horizontalAlignment: Text.AlignHCenter
                    }

                    Label {
                        id: footerLine

                        x: 4
                        width: parent.width - 8
                        visible: root.footerText !== ""
                        text: root.footerText
                        color: "@subdued@"
                        wrapMode: Text.Wrap
                        font.pixelSize: 12
                    }
                }
            }
        }
    }
}
