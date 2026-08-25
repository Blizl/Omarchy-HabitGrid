pragma Singleton
import QtQuick

// Stands in for Omarchy's Style singleton. Scale 1, so Style.space(n) is n --
// which is what design/DESIGN.md's numbers are quoted at.
QtObject {
  function space(size) {
    return Math.round(size)
  }

  readonly property var font: ({
    "family": "monospace",
    "subtitle": 13,
    "body": 12,
    "bodySmall": 11,
    "caption": 10
  })
}
