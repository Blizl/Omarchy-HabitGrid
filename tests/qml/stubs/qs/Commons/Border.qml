pragma Singleton
import QtQuick

// Stands in for Omarchy's Border singleton. The panel only asks it how wide
// the card's border is on each side, to add it to the content width.
QtObject {
  function left(spec) {
    return 1
  }

  function right(spec) {
    return 1
  }
}
