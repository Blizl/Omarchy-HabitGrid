import QtQuick
import qs.Commons

// A GitHub-style contribution graph: columns are weeks (Sunday at the top),
// squares are days, colour is how much of the goal was met.
//
// This component draws a *finished* model and nothing else. `bin/habitgrid`
// has already decided every square's date, count and 0-4 level, so there is no
// habit-file knowledge, no date arithmetic and no goal maths in here.
//
// Geometry, cell states and the palette follow design/DESIGN.md §2, §4, §6.4.
Item {
  id: root

  // The `grid` object from `habitgrid view`: weeks, months, todayColumn, ...
  property var model: null
  property string habitName: ""
  property string todayDate: ""
  // Named paletteName, not palette: Item already has a `palette` property.
  property string paletteName: "github"

  // The width the panel can spare. Cells never shrink and the grid never
  // scrolls; whole weeks are dropped off the left instead (DESIGN §2).
  property int availableWidth: 808

  // Flat day index of the keyboard cursor (column * 7 + row), or -1 for none.
  property int cursorIndex: -1

  // False for a read-only source or a past year: the grid still hovers and
  // still shows values, but nothing in it is a control.
  property bool clickable: true

  signal todayActivated
  signal todayDecremented
  signal cursorMoved

  DesignTokens {
    id: tokens
    palette: root.paletteName
  }

  readonly property var allWeeks: model && model.weeks ? model.weeks : []
  readonly property var months: model && model.months ? model.months : []

  readonly property int visibleWeeks: {
    if (allWeeks.length === 0) return 0
    var lane = tokens.weekdayLane + tokens.laneGap
    var fits = Math.floor((availableWidth - lane + tokens.gap) / tokens.pitch)
    var wanted = Math.max(tokens.minWeeks, Math.min(fits, tokens.maxWeeks))
    return Math.min(wanted, allWeeks.length)
  }

  // Dropping weeks off the left shifts every model column by this much.
  readonly property int firstWeek: allWeeks.length - visibleWeeks

  readonly property int gridWidth: visibleWeeks > 0
    ? visibleWeeks * tokens.pitch - tokens.gap : 0
  readonly property int gridHeight: 7 * tokens.pitch - tokens.gap

  implicitWidth: tokens.weekdayLane + tokens.laneGap + gridWidth
  implicitHeight: tokens.monthStrip + tokens.monthGap + gridHeight

  // ---- Reading the model -------------------------------------------------

  function cellAt(column, row) {
    var week = allWeeks[column]
    // `|| null` rather than returning week[row] raw: an out-of-range row --
    // the -1 the hover starts on, a future slot a short week never filled --
    // hands back `undefined`, and every caller here tests against null.
    return (week && week[row]) || null
  }

  function indexOf(column, row) {
    return column * 7 + row
  }

  // Bindable forms of the cursor position, so the panel's tooltip re-evaluates
  // whenever the cursor moves.
  readonly property int cursorColumnIndex: Math.floor(cursorIndex / 7)
  readonly property int cursorRowIndex: cursorIndex % 7
  readonly property var focusedCell: cursorIndex < 0
    ? null : cellAt(cursorColumnIndex, cursorRowIndex)

  function cursorColumn() {
    return cursorColumnIndex
  }

  function cursorRow() {
    return cursorRowIndex
  }

  function cursorCell() {
    return focusedCell
  }

  // Today is the last real day; the cursor never lands on a future slot.
  function todayIndex() {
    if (!model) return -1
    return indexOf(model.todayColumn, model.todayRow)
  }

  function moveCursor(deltaDays) {
    if (todayIndex() < 0) return
    var from = cursorIndex < 0 ? todayIndex() : cursorIndex
    cursorIndex = Math.max(0, Math.min(todayIndex(), from + deltaDays))
    cursorMoved()
  }

  function cursorToToday() {
    cursorIndex = todayIndex()
    cursorMoved()
  }

  function cursorToStart() {
    cursorIndex = 0
    cursorMoved()
  }

  function clearCursor() {
    cursorIndex = -1
  }

  function cursorIsToday() {
    var cell = cursorCell()
    return cell !== null && cell.date === todayDate
  }

  // ---- Tooltip text (DESIGN §6.6) ---------------------------------------
  // "3 × water · Tue, Aug 12 2026" / "No water · Sun, Aug 10 2026"

  function valueTextFor(cell) {
    if (!cell) return ""
    if (cell.count <= 0) return "No " + habitName
    return cell.count + " × " + habitName
  }

  function dateTextFor(cell) {
    if (!cell) return ""
    // Built from the ISO parts, never by adding milliseconds to a timestamp:
    // millisecond date arithmetic slips a day across a DST boundary.
    var parts = cell.date.split("-")
    var when = new Date(parseInt(parts[0], 10), parseInt(parts[1], 10) - 1,
                        parseInt(parts[2], 10))
    return "  ·  " + Qt.formatDate(when, "ddd, MMM d yyyy")
  }

  // ---- Cell painting (DESIGN §6.4) --------------------------------------

  // Set for 120ms after an increment: the "it registered" tick, which has to
  // fire even when the count changes without the level changing.
  property int flashIndex: -1

  function flashToday() {
    if (todayIndex() < 0) return
    flashIndex = todayIndex()
    flashTimer.restart()
  }

  Timer {
    id: flashTimer
    interval: tokens.quick
    onTriggered: root.flashIndex = -1
  }

  // The change gesture on today's cell: bigger means more, smaller means less
  // (docs/design/desktop-feedback-spec.md §5.2). `step` is the signed change,
  // as passed to the CLI. The motion is performed by `pulseGhost`, a stand-in
  // that sits over the grid so the real cell never moves -- it is defined down
  // in `gridArea`, beside the keyboard cursor's ring.
  //
  // Deliberately silent on a refused press: the count owns refusal (§2.2), so
  // if this moved, something was written. `flashToday()` remains the cell's
  // standalone cue and stays callable on its own.
  function pulseToday(step) {
    // No today on screen -- a past year, or no model yet -- so nothing to
    // pulse. The same guard flashToday() uses.
    if (todayIndex() < 0) return
    // Restarting is always safe: the scale animations carry only `to:`, so
    // they resume from wherever the ghost currently is and never jump. The
    // reset only matters if a gesture was interrupted from outside (the panel
    // closing mid-flight), which would otherwise leave a stale scale behind.
    if (!pulseUp.running && !pulseDown.running) pulseGhost.scale = 1.0
    if (step > 0) {
      pulseDown.stop()
      pulseUp.restart()
    } else {
      pulseUp.stop()
      pulseDown.restart()
    }
  }

  function fillFor(cell) {
    return cell ? tokens.levelColor(cell.level) : "transparent"
  }

  // Precedence, lowest first: level, today, hover, keyboard cursor, flash.
  function strokeFor(cell, column, row) {
    if (!cell) return "transparent" // the future is not drawn at all
    var index = indexOf(column, row)
    if (flashIndex === index) return tokens.textPrimary
    if (cursorIndex === index) return tokens.focusRing
    if (hover.column === column && hover.row === row) return tokens.cellStrokeHover
    if (cell.date === todayDate) return tokens.textSecondary
    return tokens.cellStroke
  }

  // ---- Hover state, read by the panel's tooltip --------------------------
  readonly property var hoveredCell: hover.cell
  readonly property int hoveredColumn: hover.column
  readonly property int hoveredRow: hover.row

  // Where a tooltip should point, in this component's coordinates.
  function anchorX(column) {
    return tokens.weekdayLane + tokens.laneGap
      + (column - firstWeek) * tokens.pitch + tokens.cell / 2
  }

  function anchorY(row) {
    return tokens.monthStrip + tokens.monthGap + row * tokens.pitch
  }

  Column {
    spacing: 0

    // ---- Month strip ----------------------------------------------------
    Item {
      width: root.implicitWidth
      height: tokens.monthStrip

      Repeater {
        model: root.months
        delegate: Text {
          required property var modelData
          // Positioned in model coordinates so labels slide with the grid
          // when a narrow panel drops weeks off the left.
          readonly property int column: modelData.column - root.firstWeek
          visible: column >= 0 && column < root.visibleWeeks
          x: tokens.weekdayLane + tokens.laneGap + column * tokens.pitch
          anchors.bottom: parent.bottom
          text: modelData.label
          color: tokens.textSecondary
          font.family: tokens.fontFamily
          font.pixelSize: tokens.fontTiny
        }
      }
    }

    Item {
      width: 1
      height: tokens.monthGap
    }

    // ---- Weekday lane and the grid itself -------------------------------
    Row {
      spacing: tokens.laneGap

      Column {
        width: tokens.weekdayLane
        spacing: tokens.gap

        Repeater {
          model: 7
          delegate: Item {
            required property int index
            width: tokens.weekdayLane
            height: tokens.cell

            Text {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              // Rows 1, 3 and 5 only: labelling every row is a wall of text.
              text: ["", "Mon", "", "Wed", "", "Fri", ""][index]
              color: tokens.textSecondary
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontTiny
            }
          }
        }
      }

      Item {
        id: gridArea
        width: root.gridWidth
        height: root.gridHeight

        Row {
          spacing: tokens.gap

          Repeater {
            model: root.visibleWeeks
            delegate: Column {
              id: weekColumn
              required property int index
              readonly property int column: index + root.firstWeek
              spacing: tokens.gap

              Repeater {
                model: 7
                delegate: Rectangle {
                  required property int index
                  readonly property var cell: root.cellAt(weekColumn.column, index)

                  width: tokens.cell
                  height: tokens.cell
                  radius: tokens.cellRadius
                  color: root.fillFor(cell)
                  // Every drawn cell carries an inset stroke, so a level-1
                  // square still reads as a square against the panel.
                  border.width: cell ? 1 : 0
                  border.color: root.strokeFor(cell, weekColumn.column, index)

                  Behavior on color {
                    ColorAnimation { duration: tokens.quick; easing.type: Easing.OutQuad }
                  }
                }
              }
            }
          }
        }

        // The keyboard cursor's outer ring, drawn over the cells.
        Rectangle {
          visible: root.cursorIndex >= 0 && root.cursorColumn() >= root.firstWeek
          x: (root.cursorColumn() - root.firstWeek) * tokens.pitch - 2
          y: root.cursorRow() * tokens.pitch - 2
          width: tokens.cell + 4
          height: tokens.cell + 4
          radius: tokens.cellRadius + 2
          color: "transparent"
          border.width: 1
          border.color: tokens.alpha(tokens.focusRing, 0.45)
        }

        // The change gesture's stand-in for today's cell, drawn over the grid
        // and driven by root.pulseToday(). Scaling the real cell in place gets
        // it clipped by the neighbour painted after it, and reaching for `z`
        // inside a Repeater delegate to fix that is fiddly; a ghost avoids
        // both and leaves all 371 cells untouched. Same trick as the ring
        // above. At full swell the 11px square reaches 16px and overlaps its
        // 3px gaps, so it also has to sit above that ring -- hence the z.
        Rectangle {
          id: pulseGhost

          readonly property var todayCell: root.model
            ? root.cellAt(root.model.todayColumn, root.model.todayRow) : null

          // Nothing to see between gestures, and nothing to see at all when
          // today is off the window (a past year): the panel does not pulse
          // there, but a year step landing mid-gesture must not strand this.
          visible: (pulseUp.running || pulseDown.running) && todayCell !== null
          // Positioned in model coordinates, like the month labels, so it
          // still lands exactly on today when a narrow panel drops weeks off
          // the left -- including mid-animation.
          x: (root.model ? root.model.todayColumn - root.firstWeek : 0) * tokens.pitch
          y: (root.model ? root.model.todayRow : 0) * tokens.pitch
          width: tokens.cell
          height: tokens.cell
          radius: tokens.cellRadius
          // Mirrors the cell's current, truthful fill. It never predicts the
          // new level: that is a backend judgement, not arithmetic (§7).
          color: root.fillFor(todayCell)
          // The registration stroke, held for the whole gesture rather than
          // flashToday()'s 120ms -- which is why the tick underneath it is
          // never seen while the ghost is up.
          border.width: 1
          border.color: tokens.textPrimary
          transformOrigin: Item.Center
          z: 2
        }

        SequentialAnimation {
          id: pulseUp

          NumberAnimation {
            target: pulseGhost
            property: "scale"
            to: tokens.pulseSwell
            duration: tokens.gestureOut
            easing.type: Easing.OutQuad
          }

          NumberAnimation {
            target: pulseGhost
            property: "scale"
            to: 1.0
            duration: tokens.gestureIn
            easing.type: Easing.OutQuad
          }
        }

        SequentialAnimation {
          id: pulseDown

          NumberAnimation {
            target: pulseGhost
            property: "scale"
            to: tokens.pulseDip
            duration: tokens.gestureOut
            easing.type: Easing.OutQuad
          }

          NumberAnimation {
            target: pulseGhost
            property: "scale"
            to: 1.0
            duration: tokens.gestureIn
            easing.type: Easing.OutQuad
          }
        }

        // One MouseArea for the whole grid: 371 squares must not mean 371
        // MouseAreas, and the hit target is the full pitch rect anyway, not
        // the painted 11px (DESIGN §11).
        MouseArea {
          id: hover
          anchors.fill: parent
          hoverEnabled: true
          acceptedButtons: Qt.LeftButton | Qt.RightButton

          property int column: -1
          property int row: -1
          readonly property var cell: root.cellAt(column, row)
          readonly property bool onToday: cell !== null && cell.date === root.todayDate

          cursorShape: onToday && root.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor

          function track(x, y) {
            var localColumn = Math.floor(x / tokens.pitch)
            var localRow = Math.floor(y / tokens.pitch)
            if (localColumn < 0 || localColumn >= root.visibleWeeks
                || localRow < 0 || localRow >= 7) {
              column = -1
              row = -1
              return
            }
            column = localColumn + root.firstWeek
            row = localRow
          }

          onPositionChanged: function (mouse) { track(mouse.x, mouse.y) }
          onEntered: track(mouseX, mouseY)
          onExited: {
            column = -1
            row = -1
          }

          // Only today is clickable. Older days are read-only: back-dating
          // belongs in the phone app, not in a stray click.
          onClicked: function (mouse) {
            if (!onToday) return
            if (mouse.button === Qt.RightButton) root.todayDecremented()
            else root.todayActivated()
          }
        }
      }
    }
  }
}
