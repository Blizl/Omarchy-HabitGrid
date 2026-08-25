import QtQuick

// Stands in for Quickshell.Io's StdioCollector: the buffer a Process fills
// with one stream's output.
QtObject {
  property string text: ""
  property bool waitForEnd: true
}
