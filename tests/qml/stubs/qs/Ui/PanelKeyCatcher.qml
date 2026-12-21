import QtQuick

// Stands in for qs.Ui's PanelKeyCatcher: the shell's key dispatcher, which
// turns keystrokes into the semantic signals a panel answers.
//
// The mapping below mirrors the real component's, because the tests press
// keys rather than calling signals by hand -- Enter having to reach BOTH
// returnRequested and activateRequested is exactly the sort of thing the
// panel's delete confirmation gets wrong if nobody presses the key. That the
// real component still emits these signals is checked elsewhere: plugin_test.sh
// type-checks Panel.qml against the installed qs.Ui with qmllint.
Item {
  id: root

  property bool blocked: false
  property bool reorderableSideways: false
  property bool shiftHeld: false

  signal moveRequested(int dx, int dy)
  signal reorderSidewaysRequested(int dx)
  signal activateRequested
  signal returnRequested
  signal closeRequested
  signal deleteRequested
  signal tabRequested(int direction)
  signal textKey(string text)

  focus: true
  Keys.priority: Keys.BeforeItem
  Keys.onReleased: function (event) {
    if (event.key === Qt.Key_Shift) root.shiftHeld = false
  }
  Keys.onPressed: function (event) {
    root.shiftHeld = event.key === Qt.Key_Shift || !!(event.modifiers & Qt.ShiftModifier)
    if (root.blocked) return

    if (event.key === Qt.Key_Escape) {
      root.closeRequested()
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      root.tabRequested((event.modifiers & Qt.ShiftModifier)
                        || event.key === Qt.Key_Backtab ? -1 : 1)
      event.accepted = true
      return
    }
    if (root.reorderableSideways && (event.modifiers & Qt.ControlModifier)) {
      if (event.key === Qt.Key_Right || event.key === Qt.Key_L) {
        root.reorderSidewaysRequested(1)
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Left || event.key === Qt.Key_H) {
        root.reorderSidewaysRequested(-1)
        event.accepted = true
        return
      }
    }
    if (event.key === Qt.Key_Down || event.text === "j") {
      root.moveRequested(0, 1)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Up || event.text === "k") {
      root.moveRequested(0, -1)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Right || event.text === "l") {
      root.moveRequested(1, 0)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Left || event.text === "h") {
      root.moveRequested(-1, 0)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      root.returnRequested()
      root.activateRequested()
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Space) {
      root.activateRequested()
      event.accepted = true
      return
    }
    if (event.text === "x" || event.text === "X") {
      root.deleteRequested()
      event.accepted = true
      return
    }
    if (event.text && event.text.length === 1) {
      root.textKey(event.text)
    }
  }
}
