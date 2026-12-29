import QtQuick

// Keeps Pulse ticking while `active`, or with `slow` its slower hand.
QtObject {
    id: root

    property bool active: false
    property bool slow: false
    property bool counted: false

    function settle(want: bool): void {
        if (want === counted)
            return;
        counted = want;
        if (slow)
            Pulse.slowHolders += want ? 1 : -1;
        else
            Pulse.holders += want ? 1 : -1;
    }

    onActiveChanged: settle(active)
    Component.onCompleted: settle(active)
    Component.onDestruction: settle(false)
}
