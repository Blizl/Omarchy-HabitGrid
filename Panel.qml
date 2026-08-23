import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// The HabitGrid panel: a chip per habit, a GitHub-style contribution graph for
// the selected one, and a +1 that logs today. Layout follows design/DESIGN.md.
//
// Everything this file knows about habits arrives as JSON from
// `bin/habitgrid view`. It never reads the habit file, never parses markdown
// and never computes a streak -- swapping the backend swaps none of this code.
Panel {
  id: root
  moduleName: "vliang.habitgrid"
  ipcTarget: "vliang.habitgrid"
  manageIpc: false // the BarWidget owns the IpcHandler

  property var anchorItem: null
  property var hostWidget: null
  // The bar's popout coordinator compares against the bar widget, never us.
  readonly property var barIdentity: hostWidget || root

  DesignTokens {
    id: tokens
    palette: root.paletteName
  }

  // ---- Model, straight from `habitgrid view` -----------------------------
  property var view: null
  property string selectedHabit: ""
  property int selectedSource: 0
  property string errorText: ""
  property bool busy: false

  // 120ms flash of the Today button: the only answer a past-year view gives
  // to a +1, and it points at the way back.
  property bool todayFlashing: false

  Timer {
    id: todayButtonFlash
    interval: tokens.quick
    onTriggered: root.todayFlashing = false
    onRunningChanged: if (running) root.todayFlashing = true
  }

  readonly property var allHabits: view && view.habits ? view.habits : []
  readonly property var grid: view && view.grid ? view.grid : null
  readonly property string today: view && view.today ? view.today : ""

  // ---- Years (DESIGN §15.2) ---------------------------------------------
  // `selectedYear` of 0 means the default rolling "Past year" view.
  property int selectedYear: 0
  readonly property var years: view && view.years ? view.years : []
  readonly property bool viewingPast: selectedYear !== 0
  readonly property bool canLogToday: !viewingPast
  readonly property string yearLabel: viewingPast ? String(selectedYear) : "Past year"
  // The stepper's list, newest first, with the rolling view at the head.
  readonly property var yearOptions: {
    var options = [0]
    for (var i = 0; i < years.length; i++) options.push(years[i])
    return options
  }
  readonly property int yearIndex: {
    for (var i = 0; i < yearOptions.length; i++) {
      if (yearOptions[i] === selectedYear) return i
    }
    return 0
  }

  // ---- Chips (DESIGN §15.5, §15.7) --------------------------------------
  readonly property int maxChips: 8
  readonly property var habits: allHabits.slice(0, maxChips)
  readonly property int hiddenChips: Math.max(0, allHabits.length - maxChips)
  readonly property int sourceCount: view && view.sources ? view.sources.length : 1
  readonly property int pullIntervalSeconds: view && view.sync && view.sync.pullIntervalSeconds
    ? view.sync.pullIntervalSeconds : 30
  readonly property string paletteName: view && view.palette ? view.palette : "github"

  readonly property var selected: habitNamed(selectedHabit, selectedSource)
  readonly property bool hasHabits: allHabits.length > 0
  readonly property bool showEmptyState: errorText !== "" || !hasHabits
  // A read-only source, or a past year, both mean "no +1 here".
  readonly property bool canIncrement: canLogToday
    && !!selected && selected.canIncrement !== false

  // Read by the bar widget for its icon colour and tooltip: only habits you
  // can actually log count towards "everything done today".
  readonly property bool allLoggedToday: {
    var loggable = 0
    for (var i = 0; i < allHabits.length; i++) {
      if (allHabits[i].canIncrement === false) continue
      loggable++
      if (allHabits[i].count < 1) return false
    }
    return loggable > 0
  }

  readonly property string summaryText: {
    if (errorText !== "") return "HabitGrid: " + errorText
    if (allHabits.length === 0) return "Habits"
    var parts = []
    for (var i = 0; i < allHabits.length; i++) {
      parts.push(allHabits[i].label + " " + countLabel(allHabits[i]))
    }
    return parts.join("  ·  ")
  }

  // ---- Where our CLI lives ----------------------------------------------
  // Bar widgets are handed `bar`, `moduleName` and `settings` and nothing
  // else, so the plugin's own directory has to be looked up (or derived from
  // this file's URL when the registry is not reachable yet).
  readonly property string pluginDir: {
    var registry = bar && bar.shell ? bar.shell.pluginRegistry : null
    var manifest = registry && registry.installedPlugins
      ? registry.installedPlugins[root.moduleName] : null
    if (manifest && manifest.__sourceDir) return String(manifest.__sourceDir)
    return fallbackPluginDir()
  }

  function fallbackPluginDir() {
    var url = String(Qt.resolvedUrl("."))
    return decodeURIComponent(url.replace(/^file:\/\//, "").replace(/\/$/, ""))
  }

  readonly property string cliPath: pluginDir + "/bin/habitgrid"

  // ---- Helpers -----------------------------------------------------------
  function habitNamed(name, source) {
    for (var i = 0; i < allHabits.length; i++) {
      if (allHabits[i].name === name && allHabits[i].source === source) return allHabits[i]
    }
    for (var j = 0; j < allHabits.length; j++) {
      if (allHabits[j].name === name) return allHabits[j]
    }
    return allHabits.length > 0 ? allHabits[0] : null
  }

  function habitIndex(name, source) {
    for (var i = 0; i < allHabits.length; i++) {
      if (allHabits[i].name === name && allHabits[i].source === source) return i
    }
    return 0
  }

  // "6 / 8" with a goal, "3" without -- and a read-only source reads the same
  // way as a goal-less habit, not as "3 commits".
  function countLabel(habit) {
    if (!habit) return ""
    return habit.goal > 0 ? habit.count + " / " + habit.goal : String(habit.count)
  }

  function statsLine(habit) {
    if (!habit) return ""
    var best = "Best " + habit.best + "d  ·  Total " + grouped(habit.total)
    // A closed year has no "current" streak to report.
    return viewingPast ? best : "Streak " + habit.streak + "d  ·  " + best
  }

  // "2025 · 287 of 365 days" -- past tense, and more use than a dead counter.
  function pastYearLine() {
    if (!grid) return String(selectedYear)
    return selectedYear + "  ·  " + grid.loggedDays + " of " + grid.windowDays + " days"
  }

  // 1564 -> "1,564". Long-running habits reach four digits within a year.
  function grouped(value) {
    var text = String(value)
    var out = ""
    for (var i = 0; i < text.length; i++) {
      if (i > 0 && (text.length - i) % 3 === 0) out += ","
      out += text.charAt(i)
    }
    return out
  }

  // ---- Actions -----------------------------------------------------------
  function refresh() {
    if (viewProcess.running) return
    var command = [root.cliPath, "view"]
    if (root.selectedHabit !== "") {
      command.push("--habit", root.selectedHabit)
      command.push("--source", String(root.selectedSource))
    }
    if (root.viewingPast) command.push("--year", String(root.selectedYear))
    viewProcess.command = command
    viewProcess.running = true
  }

  function incrementSelected() {
    if (root.selected) change("increment", root.selected)
  }

  function decrementSelected() {
    if (root.selected) change("decrement", root.selected)
  }

  function change(verb, habit) {
    // A past year flashes the way out; a read-only source says nothing,
    // because there is no other action to point at (DESIGN §15.4, §15.6).
    if (root.viewingPast) {
      todayButtonFlash.restart()
      return
    }
    if (busy || !habit || !root.canIncrement) return
    busy = true
    // The tick fires now rather than after the write, so the click always
    // feels acknowledged inside one frame.
    if (verb === "increment") graph.flashToday()
    changeProcess.command = [root.cliPath, verb, habit.name, "--source", String(habit.source)]
    changeProcess.running = true
  }

  function selectHabit(habit) {
    if (!habit) return
    if (habit.name === root.selectedHabit && habit.source === root.selectedSource) return
    root.selectedHabit = habit.name
    root.selectedSource = habit.source
    graph.clearCursor()
    refresh()
  }

  function moveSelection(delta) {
    if (allHabits.length === 0) return
    var next = habitIndex(root.selectedHabit, root.selectedSource) + delta
    if (next < 0) next = allHabits.length - 1
    if (next >= allHabits.length) next = 0
    selectHabit(allHabits[next])
  }

  // ---- Year stepping (DESIGN §15.2, §15.3) -------------------------------
  function stepYear(delta) {
    if (yearOptions.length <= 1) return
    var next = yearIndex + delta
    if (next < 0 || next >= yearOptions.length) return // inert at the ends
    root.selectedYear = yearOptions[next]
    graph.clearCursor()
    refresh()
  }

  function showPastYear() {
    if (!root.viewingPast) return
    root.selectedYear = 0
    graph.clearCursor()
    refresh()
  }

  function applyView(output, errorOutput) {
    var parsed = null
    try {
      parsed = JSON.parse(output)
    } catch (error) {
      // Hold the current render rather than blanking the grid.
      root.errorText = errorOutput.split("\n")[0] || "habitgrid produced no output"
      return
    }
    root.view = parsed
    root.errorText = parsed.error ? String(parsed.error) : ""
    if (parsed.selected) {
      root.selectedHabit = String(parsed.selected)
      root.selectedSource = parsed.selectedSource
    }
  }

  onOpenedChanged: {
    if (!opened) {
      graph.clearCursor()
      return
    }
    refresh()
    Qt.callLater(function () {
      if (root.opened) keyCatcher.forceActiveFocus()
    })
  }

  Component.onCompleted: refresh()

  // Kept running while the panel is closed too: the bar icon shows whether
  // today is done, and the file changes underneath us whenever Syncthing
  // brings something in from the phone.
  Timer {
    interval: Math.max(5, root.pullIntervalSeconds) * 1000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }

  Process {
    id: viewProcess
    running: false
    command: []
    stdout: StdioCollector { id: viewOut; waitForEnd: true }
    stderr: StdioCollector { id: viewErr; waitForEnd: true }
    // `habitgrid view` prints a JSON document even when it failed, so the
    // exit code is not interesting here -- the payload's `error` is.
    onExited: root.applyView(String(viewOut.text || ""), String(viewErr.text || ""))
  }

  Process {
    id: changeProcess
    running: false
    command: []
    stderr: StdioCollector { id: changeErr; waitForEnd: true }
    onExited: function (exitCode) {
      root.busy = false
      if (exitCode !== 0) {
        root.errorText = String(changeErr.text || "").split("\n")[0] || "the change failed"
      }
      root.refresh()
    }
  }

  implicitWidth: 0
  implicitHeight: 0

  // The whole year at full size; KeyboardPanel caps this on a small screen and
  // the graph then drops weeks off the left to fit what it is given.
  readonly property int fullWidth: tokens.weekdayLane + tokens.laneGap
    + tokens.maxWeeks * tokens.pitch - tokens.gap

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: true
    focusTarget: keyCatcher
    // fittedContentWidth sizes the *card*, so the padding and border have to
    // be added on top of the grid width or the graph loses its first weeks.
    contentWidth: panel.fittedContentWidth(
      root.fullWidth + panel.padding * 2
      + Border.left(panel.borderSpec) + Border.right(panel.borderSpec))
    contentHeight: panel.fittedContentHeight(
      root.showEmptyState ? emptyColumn.implicitHeight : contentColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      // PanelKeyCatcher already folds hjkl into its arrow signals, so h/l and
      // the left/right arrows are the same gesture: switch habit. j/k and the
      // up/down arrows walk the cell cursor, which is what keeps every value
      // in the graph reachable without a mouse.
      onMoveRequested: function (dx, dy) {
        if (root.showEmptyState) return
        if (dx !== 0) root.moveSelection(dx > 0 ? 1 : -1)
        else if (dy !== 0) graph.moveCursor(dy > 0 ? 1 : -1)
      }
      onActivateRequested: root.incrementSelected()
      // x is the undo. It is one keystroke away from nothing else in the
      // panel and carries no button, so it cannot be hit by accident, but a
      // mis-tapped +1 does not have to be fixed in Obsidian.
      onDeleteRequested: root.decrementSelected()
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }
      onTextKey: function (text) {
        // Shift+h/l step the year: same axis as h/l, bigger jump.
        if (text === "H") root.stepYear(1) // back in time
        else if (text === "L") root.stepYear(-1)
        else if (text === "0") root.showPastYear()
        else if (text === "+" || text === "=") root.incrementSelected()
        else if (text === "]") root.moveSelection(1)
        else if (text === "[") root.moveSelection(-1)
        else if (text === "w") graph.moveCursor(7)
        else if (text === "b") graph.moveCursor(-7)
        else if (text >= "1" && text <= "9") {
          var index = parseInt(text, 10) - 1
          if (index < root.allHabits.length) root.selectHabit(root.allHabits[index])
        }
      }

      // The panel paints its own copy of the card fill behind the content.
      // The shell already draws this same colour on the card, so nothing looks
      // different when still; it exists so the theme reveal -- which can only
      // snapshot this key catcher, not the shell's card -- has the whole panel
      // surface to wipe across, not just the handful of themed controls.
      Rectangle {
        anchors.fill: parent
        color: tokens.panelBg
        z: -1
      }

      // ==================================================================
      // Normal state
      // ==================================================================
      Column {
        id: contentColumn
        width: parent.width
        visible: !root.showEmptyState
        spacing: 0

        // ---- Header (DESIGN §6.1) --------------------------------------
        Item {
          width: parent.width
          height: Style.space(36)

          Column {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(3)

            Text {
              text: root.selected ? root.selected.name : ""
              color: tokens.textPrimary
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontHeading
              font.bold: true
            }

            Row {
              spacing: Style.space(7)

              // Past year: "2025 · 287 of 365 days", no counter, no meter.
              Text {
                visible: root.viewingPast
                anchors.verticalCenter: parent.verticalCenter
                text: root.pastYearLine()
                color: tokens.textSecondary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              Text {
                visible: !root.viewingPast
                anchors.verticalCenter: parent.verticalCenter
                text: "Today"
                color: tokens.textSecondary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              Text {
                visible: !root.viewingPast
                anchors.verticalCenter: parent.verticalCenter
                text: root.countLabel(root.selected)
                color: tokens.textPrimary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
                font.bold: true
                // The shell's font is monospace, so digits are already
                // tabular: the count cannot jitter as it grows.
              }

              // Goal meter: the fill is today's own level colour, so the meter
              // and today's square always agree.
              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                visible: !root.viewingPast && root.selected && root.selected.goal > 0
                width: Style.space(96)
                height: Style.space(3)
                radius: Style.space(2)
                color: tokens.levelColor(0)
                border.width: 1
                border.color: tokens.cellStroke

                Rectangle {
                  height: parent.height
                  radius: parent.radius
                  width: {
                    if (!root.selected || root.selected.goal <= 0) return 0
                    var ratio = Math.min(1, root.selected.count / root.selected.goal)
                    return Math.round(parent.width * ratio)
                  }
                  color: tokens.levelColor(root.selected ? root.selected.level : 0)

                  Behavior on width {
                    NumberAnimation { duration: tokens.meterSlide; easing.type: Easing.OutQuad }
                  }
                }
              }
            }
          }

          // A fixed-width right block: the year stepper is pinned left and the
          // button right, so a control disappearing never moves the other one.
          Item {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(220)
            height: tokens.buttonHeight

            // ---- Year stepper (DESIGN §15.2) ---------------------------
            Row {
              id: yearStepper
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              spacing: 0
              // Never rendered for someone with no finished years of data.
              visible: root.years.length > 0

              Text {
                id: yearBack
                width: Style.space(14)
                horizontalAlignment: Text.AlignHCenter
                text: "‹"
                color: root.yearIndex < root.yearOptions.length - 1
                  ? tokens.textSecondary : tokens.textMuted
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.stepYear(1)
                }
              }

              Text {
                // Fixed width: stepping must never reflow the header.
                width: Style.space(72)
                horizontalAlignment: Text.AlignHCenter
                text: root.yearLabel
                color: tokens.textSecondary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              Text {
                width: Style.space(14)
                horizontalAlignment: Text.AlignHCenter
                text: "›"
                color: root.yearIndex > 0 ? tokens.textSecondary : tokens.textMuted
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.stepYear(-1)
                }
              }
            }

            // ---- +1, or the way back out of a past year ----------------
            Text {
              anchors.right: actionButton.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              visible: root.canIncrement
              text: "+ key"
              color: tokens.textMuted
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontTiny
            }

            Rectangle {
              id: actionButton
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              // Read-only sources have no button at all; a past year swaps it
              // for the action that IS correct here rather than greying it.
              visible: root.canIncrement || root.viewingPast
              width: Math.max(Style.space(54), actionLabel.implicitWidth + Style.space(24))
              height: tokens.buttonHeight
              radius: tokens.controlRadius
              opacity: root.busy ? 0.7 : 1.0
              color: root.todayFlashing ? tokens.buttonFillHover
                   : (actionMouse.pressed ? tokens.buttonFillPress
                   : (actionMouse.containsMouse ? tokens.buttonFillHover : tokens.buttonFill))

              Behavior on color {
                ColorAnimation { duration: tokens.quick; easing.type: Easing.OutQuad }
              }

              Text {
                id: actionLabel
                anchors.centerIn: parent
                text: root.viewingPast ? "Today" : "+1"
                color: tokens.buttonLabel
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontButton
                font.bold: true
              }

              MouseArea {
                id: actionMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: !root.busy
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  if (root.viewingPast) root.showPastYear()
                  else root.incrementSelected()
                }
              }
            }
          }
        }

        Item { width: 1; height: Style.space(14) }

        // ---- Chip row (DESIGN §6.2) ------------------------------------
        Row {
          height: tokens.chipHeight
          spacing: Style.space(8)

          Repeater {
            model: root.habits
            delegate: Row {
              id: chipSlot
              required property var modelData
              required property int index
              spacing: Style.space(8)

              // A 1px rule between source groups, so a mixed row reads as two
              // lists rather than one. Only when there is more than one source.
              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.sourceCount > 1 && chipSlot.index > 0
                  && root.habits[chipSlot.index - 1].source !== chipSlot.modelData.source
                width: visible ? 1 : 0
                height: Style.space(16)
                color: tokens.border
              }

            Rectangle {
              id: chip
              readonly property var modelData: chipSlot.modelData

              readonly property bool isSelected: modelData.name === root.selectedHabit
                && modelData.source === root.selectedSource

              width: chipRow.implicitWidth + Style.space(20)
              height: tokens.chipHeight
              radius: tokens.controlRadius
              // Selected wins over hover: hovering the selected chip must not
              // change its fill.
              color: isSelected ? tokens.accentSubtle
                   : (chipMouse.pressed ? tokens.surfacePress
                   : (chipMouse.containsMouse ? tokens.surfaceHover : tokens.surface))
              border.width: 1
              border.color: isSelected ? tokens.accent : tokens.border

              Behavior on color {
                ColorAnimation { duration: tokens.quick; easing.type: Easing.OutQuad }
              }

              Row {
                id: chipRow
                anchors.centerIn: parent
                spacing: Style.space(7)

                // The status dot is why there is no "All" chip: it gives the
                // all-habits glance without inventing an aggregate number.
                Rectangle {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(6)
                  height: Style.space(6)
                  radius: Style.space(2)
                  color: tokens.levelColor(chip.modelData.level)
                  border.width: chip.modelData.level === 0 ? 1 : 0
                  border.color: tokens.cellStroke
                }

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  // The label, not the name: a GitHub source's chip says
                  // "@blizl" while its tooltip still says "contributions".
                  text: chip.modelData.label
                  color: chip.isSelected ? tokens.textPrimary : tokens.textSecondary
                  font.family: tokens.fontFamily
                  font.pixelSize: tokens.fontBody
                  font.bold: chip.isSelected
                }
              }

              MouseArea {
                id: chipMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.selectHabit(chip.modelData)
              }
            }
            }
          }

          // Everything past the eighth chip collapses here. Nothing becomes
          // unreachable: [ ] cycles every chip and 1-9 still select directly.
          Rectangle {
            visible: root.hiddenChips > 0
            width: overflowLabel.implicitWidth + Style.space(20)
            height: tokens.chipHeight
            radius: tokens.controlRadius
            color: tokens.surface
            border.width: 1
            border.color: tokens.border

            Text {
              id: overflowLabel
              anchors.centerIn: parent
              text: "+" + root.hiddenChips
              color: tokens.textMuted
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontBody
            }
          }
        }

        Item { width: 1; height: Style.space(14) }

        // ---- The graph --------------------------------------------------
        ContributionGraph {
          id: graph
          model: root.grid
          habitName: root.selected ? root.selected.name : ""
          todayDate: root.today
          paletteName: root.paletteName
          clickable: root.canIncrement
          availableWidth: contentColumn.width

          onTodayActivated: root.incrementSelected()
          onTodayDecremented: root.decrementSelected()
          onCursorMoved: root.showTooltipNow()
        }

        Item { width: 1; height: Style.space(13) }

        // ---- Footer (DESIGN §6.5) ---------------------------------------
        Item {
          width: parent.width
          height: Style.space(16)

          Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: root.selected && root.selected.total > 0
            text: root.statsLine(root.selected)
            color: tokens.textSecondary
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontStats
          }

          Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: root.selected !== null && root.selected.total === 0
            text: "No entries yet — press +1 to start."
            color: tokens.textMuted
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontStats
          }

          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            text: {
              var keys = "h l habit  ·  j k day"
              if (root.years.length > 0) keys += "  ·  H L year"
              if (root.viewingPast) return keys + "  ·  0 today"
              if (!root.canIncrement) return keys + "  ·  read-only"
              return keys + "  ·  ⏎ +1  ·  x −1"
            }
            color: tokens.textMuted
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontTiny
          }

          // The legend is not optional: it is the only thing that says what
          // the colours mean without hovering.
          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(5)

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "Less"
              color: tokens.textMuted
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontTiny
            }

            Repeater {
              model: 5
              delegate: Rectangle {
                required property int index
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(10)
                height: Style.space(10)
                radius: tokens.cellRadius
                color: tokens.levelColor(index)
                border.width: 1
                border.color: tokens.cellStroke
              }
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "More"
              color: tokens.textMuted
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontTiny
            }
          }
        }
      }

      // ==================================================================
      // Empty and error states (DESIGN §9.1)
      // ==================================================================
      Column {
        id: emptyColumn
        width: parent.width
        visible: root.showEmptyState
        spacing: Style.space(6)

        Text {
          text: root.errorText !== "" ? "HabitGrid could not read your habits"
                                      : "No habits defined yet"
          color: tokens.textPrimary
          font.family: tokens.fontFamily
          font.pixelSize: tokens.fontHeading
          font.bold: true
        }

        Text {
          width: parent.width
          text: root.errorText !== "" ? root.errorText
                                      : "Add them under ## Definitions in your habit file."
          color: root.errorText !== "" ? Color.urgent : tokens.textSecondary
          font.family: tokens.fontFamily
          font.pixelSize: tokens.fontBody
          wrapMode: Text.Wrap
        }

        Text {
          width: parent.width
          text: "Backend: " + (root.view && root.view.backend ? root.view.backend : "obsidian-markdown")
            + "  ·  configured in ~/.config/habitgrid/config.json"
          color: tokens.textMuted
          font.family: tokens.fontFamily
          font.pixelSize: tokens.fontStats
          wrapMode: Text.Wrap
        }

        Item { width: 1; height: Style.space(2) }

        // The grammar the bundled markdown backend actually parses.
        Rectangle {
          width: sample.implicitWidth + Style.space(18)
          height: sample.implicitHeight + Style.space(14)
          radius: tokens.controlRadius
          color: tokens.surface
          border.width: 1
          border.color: tokens.border

          Text {
            id: sample
            anchors.centerIn: parent
            text: "## Definitions\n\n- water | goal: 8\n- read\n\n## Log\n\n### "
              + (root.today !== "" ? root.today : "2026-08-21") + "\n\n- water: 6"
            color: tokens.textMuted
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontStats
          }
        }
      }

      // ==================================================================
      // Tooltip (DESIGN §6.6) -- a sibling of the grid, above everything
      // ==================================================================
      Item {
        id: tooltip
        visible: root.tooltipShown && root.tooltipCell !== null
        opacity: visible ? 1 : 0
        z: 100
        width: bubble.width
        height: bubble.height + arrow.height

        Behavior on opacity {
          NumberAnimation { duration: tokens.tooltipFade; easing.type: Easing.OutQuad }
        }

        // Centred on the cell, 6px above it, clamped inside the panel; the
        // arrow then slides within the bubble to stay on the cell's centre.
        readonly property real targetX: root.tooltipAnchorX - width / 2
        readonly property real clampedX: Math.max(Style.space(6),
          Math.min(keyCatcher.width - width - Style.space(6), targetX))

        x: clampedX
        y: root.tooltipAnchorY - height - Style.space(6)

        Rectangle {
          id: bubble
          width: tipRow.implicitWidth + Style.space(16)
          height: tipRow.implicitHeight + Style.space(10)
          radius: tokens.controlRadius
          color: tokens.tooltipBg
          border.width: 1
          border.color: tokens.tooltipBorder

          Row {
            id: tipRow
            anchors.centerIn: parent
            spacing: 0

            Text {
              text: root.tooltipValueText
              color: tokens.tooltipText
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontBody
              font.bold: true
            }

            Text {
              text: root.tooltipDateText
              color: tokens.tooltipDate
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontBody
            }
          }
        }

        // A rotated square peeking out from under the bubble.
        Rectangle {
          id: arrow
          width: Style.space(8)
          height: Style.space(8)
          rotation: 45
          color: tokens.tooltipBg
          border.width: 1
          border.color: tokens.tooltipBorder
          y: bubble.height - height / 2
          x: Math.max(Style.space(4),
             Math.min(bubble.width - width - Style.space(4),
                      root.tooltipAnchorX - tooltip.clampedX - width / 2))
        }
      }
    }
  }

  // ---- Tooltip state ------------------------------------------------------
  // Hover wins over the keyboard cursor; the cursor shows immediately, hover
  // waits 150ms so a fly-over does not strobe tooltips.
  readonly property var tooltipCell: graph.hoveredCell ? graph.hoveredCell : graph.focusedCell
  readonly property int tooltipColumn: graph.hoveredCell ? graph.hoveredColumn : graph.cursorColumnIndex
  readonly property int tooltipRow: graph.hoveredCell ? graph.hoveredRow : graph.cursorRowIndex
  property bool tooltipShown: false

  readonly property string tooltipValueText: graph.valueTextFor(tooltipCell)
  readonly property string tooltipDateText: graph.dateTextFor(tooltipCell)
  readonly property real tooltipAnchorX: graph.x + graph.anchorX(tooltipColumn)
  readonly property real tooltipAnchorY: graph.y + graph.anchorY(tooltipRow)

  function showTooltipNow() {
    tooltipHideTimer.stop()
    tooltipDelayTimer.stop()
    tooltipShown = true
  }

  onTooltipCellChanged: {
    if (tooltipCell === null) {
      tooltipDelayTimer.stop()
      tooltipHideTimer.restart()
      return
    }
    tooltipHideTimer.stop()
    if (tooltipShown) return // moving cell to cell updates in place
    if (graph.hoveredCell === null) tooltipShown = true // keyboard: immediate
    else tooltipDelayTimer.restart()
  }

  Timer {
    id: tooltipDelayTimer
    interval: 150
    onTriggered: root.tooltipShown = true
  }

  Timer {
    id: tooltipHideTimer
    interval: 80
    onTriggered: root.tooltipShown = false
  }
}
