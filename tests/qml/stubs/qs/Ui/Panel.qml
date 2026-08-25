import QtQuick

// Stands in for qs.Ui's Panel base type: the open/close lifecycle a plugin
// popup inherits. The real one owns a PanelController and an IpcHandler, both
// of which need a running shell; here `opened` is simply writable, so a test
// can open and close the panel the way the bar would.
Item {
  id: root

  property QtObject bar: null
  property string moduleName: ""
  property var settings: ({})
  property string ipcTarget: ""
  property bool manageIpc: true
  property bool popoutSwitching: false
  property bool popoutSwitchClosing: false
  property bool opened: false
  readonly property color barForeground: "#FFFFFF"

  // Recorded rather than acted on: there is no bar to switch panels within.
  property int switchedPanels: 0

  function open() {
    root.opened = true
  }

  function close() {
    root.opened = false
  }

  function toggle() {
    root.opened = !root.opened
  }

  function closeForPopoutSwitch() {
    root.close()
  }

  function switchPanel(direction) {
    root.switchedPanels++
    return false
  }

  function setting(name, fallback) {
    var value = root.settings ? root.settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }
}
