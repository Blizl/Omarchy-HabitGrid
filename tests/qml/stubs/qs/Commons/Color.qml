pragma Singleton
import QtQuick

// Stands in for Omarchy's Color singleton, on a dark theme -- the branch
// DesignTokens takes when Color.background is dark.
QtObject {
  property color foreground: "#CACCCC"
  property color background: "#101315"
  property color accent: "#7AA2F7"
  property color urgent: "#E06C75"

  readonly property QtObject tooltip: QtObject {
    property color background: "#181C20"
    property color border: "#2A2F36"
    property color text: "#CACCCC"
  }

  // The card the shell paints behind a popup. DesignTokens copies it so the
  // panel can crossfade its own background on a theme change.
  readonly property QtObject popups: QtObject {
    property color background: "#141719"
  }
}
