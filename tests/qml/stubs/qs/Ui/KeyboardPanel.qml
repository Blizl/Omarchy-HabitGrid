import QtQuick

// Stands in for qs.Ui's KeyboardPanel: the card the panel's content is drawn
// in. The real one is a Wayland layer-shell surface positioned against the
// bar, which a headless test has no use for -- what the content needs from it
// is a parent of a known size and the two fitted* helpers.
Item {
  id: root

  default property alias contentItem: holder.children

  property var anchorItem: null
  property var owner: null
  property QtObject bar: null
  property bool open: false
  property bool centerOnBar: false
  property var focusTarget: null
  property int contentWidth: 0
  property int contentHeight: 0
  property int padding: 12
  property var borderSpec: ({})

  // No screen to fit inside, so the panel gets exactly what it asked for.
  function fittedContentWidth(wanted) {
    return wanted
  }

  function fittedContentHeight(wanted) {
    return wanted
  }

  width: contentWidth
  height: contentHeight

  Item {
    id: holder
    anchors.fill: parent
  }
}
