import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The HabitGrid panel: a chip per habit, a GitHub-style contribution graph for
// the selected one, a +1 that logs today and a + that names a new habit.
// Layout follows design/DESIGN.md.
//
// Everything this file knows about habits arrives as JSON from
// `bin/habitgrid view`. It never reads the habit file, never parses markdown
// and never computes a streak -- swapping the backend swaps none of this code.
Panel {
  id: root
  moduleName: "io.github.blizl.habitgrid"
  ipcTarget: "io.github.blizl.habitgrid"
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
  // A modal operation is in flight: `add`, `remove`, `rename` or `goal` -- and
  // an edit that changes both halves holds it across the pair, because it is
  // one operation. Logging is deliberately NOT one of them: presses stay
  // accepted while a write runs (the write queue below), so nothing about a
  // burst dims the +1 button.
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
  // All habits live in a horizontally scrollable strip (`chipFlick`) so long
  // lists never overflow the panel edge and every habit stays clickable.
  readonly property var habits: allHabits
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

  // ---- The optimistic count and the write queue --------------------------
  // The panel is otherwise a pure view of `habitgrid view`. This is the only
  // local state, and it exists so the header can answer a keypress in the same
  // frame instead of a subprocess round-trip later
  // (docs/design/desktop-feedback-spec.md §3).

  // Presses that have happened but are not yet visible in `view`.
  property int pendingDelta: 0
  // Steps still to be written, oldest first: { name, source, step }. Each CLI
  // call is +-1 -- there is no batch verb -- so a burst is a run of them. Each
  // entry carries its own habit, because a burst still draining when the
  // selection moves has to keep landing where it was typed.
  property var changeQueue: []
  // The step `changeProcess` is running right now, so its reported count can be
  // matched against the habit on screen before it is believed.
  property var changeTarget: null
  // Whether a write is out. `changeProcess.running` answers the same question
  // everywhere except the one place the queue has to ask it -- from inside
  // that process's own exit handler, where what the flag reads is the
  // subprocess's business rather than ours.
  property bool writing: false
  // True from the last write's exit until the view that includes it lands.
  property bool reconciling: false
  // How much of pendingDelta that view accounts for. It is NOT all of it: a
  // press landing while the view is in flight is not in the file the view
  // read, and has to survive the reconciliation or the header loses it.
  property int reconciledDelta: 0
  // The last count the backend actually reported on stdout.
  property int truthCount: -1

  // A burst longer than this is a stuck key, not a human. Past it presses are
  // refused visibly rather than queued invisibly.
  readonly property int maxQueued: 25

  // What the header shows. Never negative: the backend floors at 0 and so must
  // the prediction, or the count reads -1 for a round trip.
  readonly property int displayCount: root.selected
    ? Math.max(0, root.selected.count + pendingDelta) : 0
  readonly property string liveLabel: countLabelFor(displayCount)

  // What the header is currently *displaying*. Deliberately not bound to
  // liveLabel: the gesture owns these, and a refresh landing mid-roll would
  // otherwise snap the digits and eat the animation.
  property int shownCount: 0
  property string shownLabel: ""

  // When the last accepted press landed, for the burst gate (spec §2.3).
  property real lastPressMs: -1e9

  // ---- Adding a habit ----------------------------------------------------
  // The + does not belong to the selected habit, it belongs to wherever a new
  // habit could go: it needs a source that takes new definitions (`canAdd`),
  // and a past year is not somewhere you add anything.
  readonly property bool canAdd: !!view && view.canAdd === true && canLogToday
    && !editing
  // True while the inline name field is open; it owns the keyboard until then.
  property bool adding: false
  property string addErrorText: ""

  // ---- Editing a habit (goal and name) -----------------------------------
  // `e` edits the habit on screen, so like deleting -- and unlike the + -- it
  // asks the *selected* chip's source. A past year is not somewhere you edit
  // anything, and the add field already holding the keyboard rules this out.
  // Either half is enough to have something to edit: a backend that can
  // retarget but not rename opens on the goal alone, and vice versa.
  readonly property bool canEdit: canLogToday && !adding && !!selected
    && (selected.canSetGoal === true || selected.canRename === true)
  // True while the inline fields are open; they own the keyboard until then.
  property bool editing: false
  // Which field holds the keyboard: "goal" or "title".
  property string editFocus: "goal"
  // Pinned at `e` rather than read live, like the habit below: a poll landing
  // mid-edit must not take a field away from under the caret.
  property bool editGoalEnabled: false
  property bool editTitleEnabled: false
  // The habit being edited, pinned when `e` was pressed -- the panel keeps
  // polling the file while the fields are open, and an Enter meant for `water`
  // must not land on whatever the selection drifted to.
  property string editTargetHabit: ""
  property int editTargetSource: 0
  // A refusal sits beside the field it refuses (DESIGN §6.7), and there are
  // two fields here, so there are two slots.
  property string editGoalError: ""
  property string editTitleError: ""
  // The goal queued behind a rename, or null. A two-part edit writes the name
  // first and then sets the goal against the name it now has.
  property var editGoalPending: null

  // ---- Deleting a habit --------------------------------------------------
  // The opposite of the +: deleting is always about one habit in particular,
  // so it asks the *selected* chip's source, not the panel. A past year is not
  // somewhere you rearrange the habit list, and a half-typed new habit is
  // already holding the keyboard.
  readonly property bool canDelete: canLogToday && !adding && !editing
    && !!selected && selected.canRemove === true
  // Reordering shifts the selected habit within its own source (Shift+Left/Right
  // or Ctrl+Left/Right/h/l). Like deleting and editing, it asks the selected
  // chip's source and stays off in past-year or inline-input modes.
  readonly property bool canReorder: canLogToday && !adding && !editing
    && !!selected && selected.canReorder === true
  property var moveQueue: []
  // True only between `d` and the answer to it. Nothing is written until Enter.
  property bool confirmingDelete: false
  property string deleteErrorText: ""
  // The habit the question is about, pinned when it was asked. The panel keeps
  // polling the file while it waits, and an Enter meant for `water` must not
  // land on whatever the selection fell back to when `water` went away.
  property string deleteTargetHabit: ""
  property int deleteTargetSource: 0
  // Which chip to land on afterwards, decided before the habit disappears.
  property string afterDeleteHabit: ""
  property int afterDeleteSource: 0
  // PanelKeyCatcher emits returnRequested() and then activateRequested() for
  // one Enter. A confirmation consumed by the first must not fall through to
  // the +1 in the second.
  property bool enterConsumed: false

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

  // The same label for a count the file has not caught up with yet: the header
  // renders the optimistic number against the selected habit's real goal.
  function countLabelFor(value) {
    if (!root.selected) return ""
    return root.selected.goal > 0 ? value + " / " + root.selected.goal : String(value)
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
  // A refresh asked for while one is already running: the view in flight was
  // started before whatever asked for this one, so it cannot answer for it.
  // Ask again the moment it lands.
  property bool refreshWanted: false
  // The habit the view in flight was asked about, so an answer to a question
  // the panel has moved on from can be told apart from a current one.
  property string viewHabit: ""

  function refresh() {
    if (viewProcess.running) {
      root.refreshWanted = true
      return
    }
    root.refreshWanted = false
    root.viewHabit = root.selectedHabit
    var command = [root.cliPath, "view"]
    if (root.selectedHabit !== "") {
      command.push("--habit", root.selectedHabit)
      // A negative source means "whichever source has this name" -- the state
      // a habit is in between being created and the view coming back.
      if (root.selectedSource >= 0) command.push("--source", String(root.selectedSource))
    }
    if (root.viewingPast) command.push("--year", String(root.selectedYear))
    viewProcess.command = command
    viewProcess.running = true
  }

  // ---- Logging today (docs/design/desktop-feedback-spec.md §4) -----------
  // Every way of logging -- the +1 button, Enter, Space, +, =, x, a click on
  // today's square -- arrives here. A press is never dropped: it moves the
  // header in the same frame and is queued for the file.
  function incrementSelected() { requestChange(1) }

  function decrementSelected() { requestChange(-1) }

  function requestChange(step) {
    // Whatever the pending question was about, it was not this -- and the
    // count the roll is about to move is hidden underneath it.
    root.cancelDelete()
    // The edit fields have taken the very line the roll speaks in. Acting
    // somewhere else abandons an open field everywhere in this panel already
    // (selectHabit, stepYear); this is the same rule, not a new one.
    root.cancelEdit()
    // A past year flashes the way out; a read-only source says nothing,
    // because there is no other action to point at (DESIGN §15.4, §15.6).
    if (root.viewingPast) {
      todayButtonFlash.restart()
      return
    }
    if (!root.selected || !root.canIncrement) return
    // `add`, `remove` and `goal` are modal, and the keyboard is already theirs.
    if (root.busy) return

    // Refused at the floor. Decided locally and instantly -- the panel knows
    // the count, so there is nothing to wait for and nothing to spawn. It has
    // to test the *optimistic* count: two fast `x` presses at 1 must refuse the
    // second, and selected.count is still 1 when it arrives.
    if (step < 0 && root.displayCount <= 0) {
      refuseCount()
      return
    }
    // A stuck key, not a person.
    if (root.changeQueue.length >= root.maxQueued) {
      refuseCount()
      return
    }

    // ---- The burst gate (spec §2.3): one rule for both channels ----
    // A press inside a running gesture and within 70ms of the previous one is
    // a held key rather than a second decision: take its value, leave the
    // motion alone. Anything slower restarts both channels together.
    var now = Date.now()
    var inFlight = countRoll.running || countRollShort.running
    var absorbed = inFlight && (now - root.lastPressMs) < tokens.coalesce
    root.lastPressMs = now

    root.pendingDelta += step
    root.changeQueue = root.changeQueue.concat([{
      "name": root.selected.name,
      "source": root.selected.source,
      "step": step
    }])

    if (absorbed) {
      // The departure absorbs for free -- its ScriptAction reads displayCount
      // live. The arrival already has the digits on screen, so sync in place.
      if (countRollShort.running || countRoll.arriving) syncShownInPlace()
    } else {
      playGesture(step)
    }

    pumpChanges()
  }

  // Both channels, fired together, from one instant (spec §5).
  function playGesture(step) {
    // The registration tick, in BOTH directions now. It is subsumed by the
    // ghost while the ghost is up, and is deliberately kept: it is the
    // documented contract (DESIGN §6.4) and the cell's standalone cue if the
    // pulse is ever suppressed.
    graph.flashToday()
    graph.pulseToday(step) // the cell
    rollCount(step) // the count
  }

  // One CLI call at a time, in order.
  function pumpChanges() {
    if (root.writing || root.changeQueue.length === 0) return
    var next = root.changeQueue[0]
    root.changeQueue = root.changeQueue.slice(1)
    root.changeTarget = next
    root.writing = true
    changeProcess.command = [root.cliPath,
                             next.step > 0 ? "increment" : "decrement",
                             next.name, "--source", String(next.source)]
    changeProcess.running = true
  }

  // How much of the queue is still owed to this habit.
  function queuedFor(habit) {
    var total = 0
    for (var i = 0; i < root.changeQueue.length; i++) {
      var entry = root.changeQueue[i]
      if (entry.name === habit.name && entry.source === habit.source) total += entry.step
    }
    return total
  }

  // `habitgrid increment` prints the count it just wrote, which is the
  // authoritative answer ~150ms ahead of the view that will carry it. Folding
  // it in early means a guess the backend did not honour is corrected at the
  // first possible moment -- and visibly, through catchUp(), never silently.
  function adoptTruth(reported) {
    if (!root.selected || !root.changeTarget) return
    if (root.changeTarget.name !== root.selected.name) return
    if (root.changeTarget.source !== root.selected.source) return
    // Mid-burst the reported count is one of several truths in flight and is
    // *supposed* to lag the header. Only the last one is the answer.
    if (root.queuedFor(root.selected) !== 0) return
    root.pendingDelta = reported - root.selected.count
    root.catchUp()
  }

  // ---- The count channel: the roll (spec §5.3) ---------------------------
  // The header's digits are not bound to the live value -- they render
  // shownLabel, and only these functions write it. That is what keeps a
  // refresh landing at an awkward moment from clobbering the animation.

  function rollCount(step) {
    countRefuse.stop()
    if (countRoll.arriving || countRollShort.running) {
      // Replaying the departure from opacity 0 would hide the digits for
      // another 100ms; re-enter instead.
      countRoll.stop()
      countRollShort.stop()
      countRollShort.step = step
      countRollShort.start()
      return
    }
    countRoll.stop()
    countRoll.step = step
    countRoll.start()
  }

  // The hit, at +100ms: the digits swap at the same instant the cell reaches
  // its extreme. displayCount is read *here*, live, which is what makes a
  // press absorbed during the departure free.
  function swapCount(up) {
    root.shownCount = root.displayCount
    root.shownLabel = root.liveLabel
    countText.anchors.verticalCenterOffset = up ? tokens.rollTravel : -tokens.rollTravel
    // Arrive from the ramp's "logged" green going up, from its empty end going
    // down. Tokens, not hexes, so this survives palette: "theme".
    countText.color = up ? tokens.levelColor(4) : tokens.textMuted
  }

  // An absorbed press during the arrival: the digits are already on screen, so
  // correct the value without touching the animation.
  function syncShownInPlace() {
    root.shownCount = root.displayCount
    root.shownLabel = root.liveLabel
  }

  // A ColorAnimation writing countText.color breaks its binding to
  // tokens.textPrimary, which would leave the count stale after an
  // `omarchy theme set`. Restore it at the end of every gesture.
  function restoreCountColor() {
    countText.color = Qt.binding(function () { return tokens.textPrimary })
  }

  // Refused: the count sinks toward the floor and springs back, digits
  // unchanged. The cell says nothing at all (spec §2.2), so "if the cell
  // moved, something was written" stays true.
  function refuseCount() {
    settleCount()
    countRefuse.restart()
  }

  // Roll to the truth if what is displayed is stale: the safety net for a
  // prediction the backend did not honour, and for an edit made elsewhere.
  function catchUp() {
    if (root.viewingPast) return
    if (countRoll.running || countRollShort.running) return
    if (root.shownCount !== root.displayCount) {
      playGesture(root.displayCount > root.shownCount ? 1 : -1)
      return
    }
    // The same number wearing a different label: the goal beside it moved.
    // Relabel in place -- retargeting a goal is not a count event and has no
    // business rolling the digits.
    if (root.shownLabel !== root.liveLabel) root.shownLabel = root.liveLabel
  }

  // Put a running gesture to bed and leave the digits at rest. A roll stopped
  // before its swap would otherwise leave the old number on screen, so the
  // value is brought up to date in place: the motion is what is being
  // cancelled here, never the press it was carrying.
  function settleCount() {
    countRoll.stop()
    countRollShort.stop()
    countRefuse.stop()
    countRoll.arriving = false
    countText.anchors.verticalCenterOffset = 0
    countText.opacity = 1
    restoreCountColor()
    syncShownInPlace()
  }

  // Habit switch, year step, panel open or close: this is a different number
  // now, not the same number that moved. Snap, never roll -- and drop the
  // prediction with it, because an offset against the habit that just left the
  // screen means nothing against the one that replaced it, and neither does a
  // reconciliation waiting on it. Any writes it stands for are already queued
  // and still land.
  function snapCount() {
    root.pendingDelta = 0
    root.reconciledDelta = 0
    root.reconciling = false
    settleCount()
  }

  onSelectedHabitChanged: {
    snapCount()
    Qt.callLater(function () { if (chipFlick) chipFlick.ensureSelectedVisible() })
  }
  onSelectedSourceChanged: {
    snapCount()
    Qt.callLater(function () { if (chipFlick) chipFlick.ensureSelectedVisible() })
  }
  onSelectedYearChanged: snapCount()

  // The full roll. Leg 1 takes the old value out in the direction of travel,
  // the ScriptAction between them swaps the digits at the hit, leg 2 brings
  // the new value in from the opposite side and settles it.
  SequentialAnimation {
    id: countRoll

    property int step: 1
    // Read by the burst gate: during the arrival the digits are already on
    // screen and an absorbed press has to be synced in place.
    property bool arriving: false
    readonly property bool up: step > 0

    ScriptAction { script: countRoll.arriving = false }

    ParallelAnimation {
      NumberAnimation {
        target: countText
        property: "anchors.verticalCenterOffset"
        to: countRoll.up ? -tokens.rollTravel : tokens.rollTravel
        duration: tokens.gestureOut
        easing.type: Easing.OutQuad
      }

      NumberAnimation {
        target: countText
        property: "opacity"
        to: 0
        duration: tokens.gestureOut
        easing.type: Easing.OutQuad
      }
    }

    ScriptAction {
      script: {
        root.swapCount(countRoll.up)
        countRoll.arriving = true
      }
    }

    ParallelAnimation {
      NumberAnimation {
        target: countText
        property: "anchors.verticalCenterOffset"
        to: 0
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }

      NumberAnimation {
        target: countText
        property: "opacity"
        to: 1
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }

      ColorAnimation {
        target: countText
        property: "color"
        to: tokens.textPrimary
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }
    }

    ScriptAction {
      script: {
        countRoll.arriving = false
        root.restoreCountColor()
        root.catchUp()
      }
    }
  }

  // Leg 2 only, for a deliberate press that restarts the roll during its
  // arrival. Its tail finishes ~100ms before the cell's, which is deliberate:
  // the cell owns the beat and the count follows it (spec §2.1).
  SequentialAnimation {
    id: countRollShort

    property int step: 1
    readonly property bool up: step > 0

    ScriptAction { script: root.swapCount(countRollShort.up) }

    ParallelAnimation {
      NumberAnimation {
        target: countText
        property: "anchors.verticalCenterOffset"
        to: 0
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }

      NumberAnimation {
        target: countText
        property: "opacity"
        to: 1
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }

      ColorAnimation {
        target: countText
        property: "color"
        to: tokens.textPrimary
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }
    }

    ScriptAction {
      script: {
        root.restoreCountColor()
        root.catchUp()
      }
    }
  }

  // The stalled half-roll: the same vocabulary as the roll, one notch short of
  // completing. No error colour -- a refused undo is not an error.
  SequentialAnimation {
    id: countRefuse

    ParallelAnimation {
      NumberAnimation {
        target: countText
        property: "anchors.verticalCenterOffset"
        to: Style.space(3)
        duration: tokens.gestureOut
        easing.type: Easing.OutQuad
      }

      ColorAnimation {
        target: countText
        property: "color"
        to: tokens.textMuted
        duration: tokens.gestureOut
        easing.type: Easing.OutQuad
      }
    }

    ParallelAnimation {
      NumberAnimation {
        target: countText
        property: "anchors.verticalCenterOffset"
        to: 0
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }

      ColorAnimation {
        target: countText
        property: "color"
        to: tokens.textPrimary
        duration: tokens.gestureIn
        easing.type: Easing.OutQuad
      }
    }

    ScriptAction { script: root.restoreCountColor() }
  }

  function selectHabit(habit) {
    if (!habit) return
    // Whatever the confirmation or the open edit fields were about, it was not
    // this chip -- and both are pinned to a habit that is about to stop being
    // the one on screen.
    root.cancelDelete()
    root.cancelEdit()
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

  function moveHabit(delta) {
    if (!root.canReorder || root.busy || delta === 0) return
    var idx = habitIndex(root.selectedHabit, root.selectedSource)
    if (idx < 0) return
    var targetIdx = idx + (delta > 0 ? 1 : -1)
    if (targetIdx < 0 || targetIdx >= allHabits.length) return
    var current = allHabits[idx]
    var neighbor = allHabits[targetIdx]
    // Habits only swap within the same owning source.
    if (!current || !neighbor || current.source !== neighbor.source) return

    root.cancelDelete()
    root.cancelEdit()

    // Swap optimistically so rapid Shift+Left/Right taps feel instantaneous.
    var reordered = allHabits.slice()
    reordered[idx] = neighbor
    reordered[targetIdx] = current
    var nextView = {}
    for (var key in root.view) nextView[key] = root.view[key]
    nextView.habits = reordered
    root.view = nextView
    Qt.callLater(chipFlick.ensureSelectedVisible)

    root.moveQueue = root.moveQueue.concat([{
      "name": current.name,
      "source": current.source,
      "direction": delta > 0 ? "right" : "left"
    }])
    root.pumpMoves()
  }

  function pumpMoves() {
    if (moveProcess.running || root.moveQueue.length === 0) return
    var step = root.moveQueue[0]
    root.moveQueue = root.moveQueue.slice(1)
    moveProcess.command = [
      root.cliPath, "move", step.name, step.direction,
      "--source", String(step.source)
    ]
    moveProcess.running = true
  }

  // ---- Adding a habit ----------------------------------------------------
  // The + opens a chip you type into; Enter creates the habit, Escape (or
  // anything else taking the keyboard) backs out. Nothing is written until
  // Enter, and `habitgrid add` is the only judge of what a valid name is.
  function beginAdd() {
    root.cancelDelete()
    root.cancelEdit()
    if (!root.canAdd || root.adding) return
    root.addErrorText = ""
    root.adding = true
    // The field has to exist before it can be given the keyboard.
    Qt.callLater(function () {
      if (!root.adding) return
      if (root.showEmptyState) emptyNameField.begin()
      else chipNameField.begin()
    })
  }

  // Close the field and hand the keyboard back -- without this the panel is
  // left with no focused item and stops answering keys at all.
  function closeAdd() {
    root.adding = false
    root.addErrorText = ""
    Qt.callLater(function () {
      if (root.opened && !root.adding) keyCatcher.forceActiveFocus()
    })
  }

  function cancelAdd() {
    if (root.adding) root.closeAdd()
  }

  // One field, two values: `water | goal: 8`, or the shorthand `water | 8`.
  // A habit name may not contain a `|` (SPEC forbids it, because a log line
  // would be ambiguous), so the first pipe is unambiguously the separator and
  // nothing has to be escaped. Both spellings are written to the file in
  // SPEC's canonical form -- the backend normalises, not the user.
  function parseHabitInput(raw) {
    var text = String(raw)
    var pipe = text.indexOf("|")
    if (pipe < 0) return { "name": text.trim(), "goal": "", "hasGoal": false }
    var goal = text.substring(pipe + 1).trim()
    // Case-insensitive on the way in, canonical lowercase on the way out:
    // someone who types `Goal: 8` has said what they meant.
    var labelled = /^goal[ \t]*:[ \t]*([\s\S]*)$/i.exec(goal)
    if (labelled) goal = labelled[1].trim()
    // A pipe with nothing usable after it is a goal that was meant and not
    // finished: passing it on gets the backend's "goal must be a positive
    // whole number" beside the field, which is the syntax lesson.
    return { "name": text.substring(0, pipe).trim(), "goal": goal, "hasGoal": true }
  }

  function commitAdd(input) {
    var wanted = root.parseHabitInput(input)
    if (wanted.name === "" && !wanted.hasGoal) {
      root.cancelAdd() // Enter on an empty field is the same as backing out
      return
    }
    if (root.busy || addProcess.running) return
    root.busy = true
    root.addErrorText = ""
    var command = [root.cliPath, "add", wanted.name]
    if (wanted.hasGoal) command.push("--goal", wanted.goal)
    addProcess.command = command
    addProcess.running = true
  }

  // ---- Editing a habit ---------------------------------------------------
  // `e` turns the two things a habit *is* into fields, each where it is
  // already being read: the name in the header's heading, and the goal half of
  // the Today line below it (`6 / [8]`). There is nothing to find and nothing
  // to explain. The goal takes the keyboard first, because it is the edit
  // people come for; the arrows and Tab move between the two, Enter saves both
  // at once, Escape backs out of both, an empty goal takes the goal off, and
  // nothing is written until Enter -- `habitgrid` is the only judge of what a
  // name or a goal may be.
  function beginEdit() {
    root.cancelDelete()
    if (!root.canEdit || root.editing) return
    root.editGoalError = ""
    root.editTitleError = ""
    root.editGoalPending = null
    root.editTargetHabit = root.selected.name
    root.editTargetSource = root.selected.source
    root.editGoalEnabled = root.selected.canSetGoal === true
    root.editTitleEnabled = root.selected.canRename === true
    // The goal field is about to stand where the roll's digits are. Put any
    // gesture to bed first, so the editor gets a still line rather than one
    // caught mid-arc -- but keep the value it was showing: a write in flight is
    // still in flight (docs/design/desktop-feedback-spec.md §5.3).
    root.settleCount()
    // Prefilled with what is already in the file, so `e Enter` is a no-op and
    // changing 8 to 10 is two keystrokes rather than a retype.
    var currentGoal = root.selected.goal > 0 ? String(root.selected.goal) : ""
    var currentName = root.selected.name
    root.editFocus = root.editGoalEnabled ? "goal" : "title"
    root.editing = true
    // The fields have to exist before they can be given the keyboard. Both are
    // seeded; the transfer at the end decides which one holds it.
    Qt.callLater(function () {
      if (!root.editing) return
      if (root.editGoalEnabled) goalField.begin(currentGoal)
      if (root.editTitleEnabled) titleField.begin(currentName)
      root.transferEditFocus(root.editFocus)
    })
  }

  // Close the fields and hand the keyboard back -- without this the panel is
  // left with no focused item and stops answering keys at all.
  function closeEdit() {
    root.editing = false
    root.editGoalError = ""
    root.editTitleError = ""
    root.editGoalPending = null
    Qt.callLater(function () {
      if (root.opened && !root.editing && !root.adding) keyCatcher.forceActiveFocus()
    })
  }

  function cancelEdit() {
    if (root.editing) root.closeEdit()
  }

  // The habit the open fields are about, or null once it is no longer there.
  function editTarget() {
    if (!root.editing) return null
    var habit = root.habitNamed(root.editTargetHabit, root.editTargetSource)
    // habitNamed falls back to the first chip; that is the wrong answer here.
    return habit && habit.name === root.editTargetHabit ? habit : null
  }

  // Hand the keyboard to one of the two fields. Neither closes on the way, so
  // whatever was typed into the one being left is still in it when it comes
  // back, and nothing is written by moving between them.
  function transferEditFocus(which) {
    root.editFocus = which
    if (which === "title") titleField.takeFocus()
    else goalField.takeFocus()
  }

  // Focus left one of the fields. Whether that was a transfer or an exit is
  // decided a beat later, once whatever took the keyboard has it: a click into
  // the sibling field is a transfer, exactly like an arrow, and anything else
  // is the same as Escape -- which is what every single-field editor in this
  // panel does with a lost focus, unchanged.
  function settleEditFocus() {
    Qt.callLater(function () {
      if (!root.editing) return // Escape, or a commit, already closed it
      if (titleField.editing) {
        root.editFocus = "title"
        return
      }
      if (goalField.editing) {
        root.editFocus = "goal"
        return
      }
      root.cancelEdit()
    })
  }

  // "6 /", the part of the count label the goal field is not standing in for.
  // It reads the optimistic count for the habit on screen, so an edit opened
  // seconds after a +1 does not show the number the file has not caught up to.
  function goalCountPrefix() {
    var habit = root.editTarget()
    if (!habit) return "0 /"
    var onScreen = root.selected && habit.name === root.selected.name
      && habit.source === root.selected.source
    return String(onScreen ? root.displayCount : habit.count) + " /"
  }

  // Enter is "save the edit", never "save this field": both fields are read
  // here, whichever one it was pressed in.
  function commitEdit() {
    var habit = root.editTarget()
    if (!habit) {
      root.cancelEdit() // the habit left the file while we were typing
      return
    }
    var newName = root.editTitleEnabled ? String(titleField.name).trim() : ""
    // Exact, not folded: `Water` and `water` are two names to the file and to
    // every log line in it, so repairing a capitalisation IS a change.
    var titleChanged = root.editTitleEnabled && newName !== habit.name

    var wantedGoal = root.editGoalEnabled ? String(goalField.name).trim() : ""
    // "0" and an empty field are one request -- take the goal away -- so one
    // has to read as the other, or clearing an already goal-less habit would
    // spend a write saying nothing.
    if (wantedGoal === "0") wantedGoal = ""
    var currentGoal = habit.goal > 0 ? String(habit.goal) : ""
    var goalChanged = root.editGoalEnabled && wantedGoal !== currentGoal

    // `e Enter` on an untouched pair asks for the state the habit is already
    // in: back out rather than spend a write on it.
    if (!titleChanged && !goalChanged) {
      root.cancelEdit()
      return
    }
    if (root.busy || renameProcess.running || goalProcess.running) return
    root.busy = true
    root.editGoalError = ""
    root.editTitleError = ""

    // The name first, then the goal against the name it now has. A refused
    // rename aborts before anything at all is written, so a failure has one
    // clean shape; and writing the goal against the NEW name means there is
    // exactly one name transition and the second write can never race the old
    // spelling.
    if (titleChanged) {
      root.editGoalPending = goalChanged ? wantedGoal : null
      renameProcess.command = [root.cliPath, "rename", habit.name, newName,
                               "--source", String(habit.source)]
      renameProcess.running = true
      return
    }
    // The empty field is passed on as it was typed; the CLI reads it, like a
    // 0, as "take the goal away".
    goalProcess.command = [root.cliPath, "goal", habit.name, wantedGoal,
                           "--source", String(habit.source)]
    goalProcess.running = true
  }

  // ---- Deleting a habit --------------------------------------------------
  // `d` asks; only Enter answers. One keystroke never deletes anything, and
  // the question names the habit it is about, because "deleting can be a big
  // deal" -- even though this one is not: the log keeps every count, so
  // re-adding the name brings the whole grid back.
  function beginDelete() {
    if (!root.canDelete || root.confirmingDelete) return
    root.deleteErrorText = ""
    root.deleteTargetHabit = root.selected.name
    root.deleteTargetSource = root.selected.source
    root.confirmingDelete = true
  }

  function cancelDelete() {
    root.confirmingDelete = false
    root.deleteErrorText = ""
  }

  // The habit a pending question is about, or null once it is no longer there.
  function deleteTarget() {
    if (!root.confirmingDelete) return null
    var habit = root.habitNamed(root.deleteTargetHabit, root.deleteTargetSource)
    // habitNamed falls back to the first chip; that is the wrong answer here.
    return habit && habit.name === root.deleteTargetHabit ? habit : null
  }

  // While the question is up, the only key that deletes is Enter: every other
  // key is taken as "keep", puts the question away, and does nothing else.
  // Returns whether it swallowed the keystroke.
  function dismissConfirm() {
    if (!root.confirmingDelete) return false
    root.cancelDelete()
    return true
  }

  function confirmDelete() {
    var habit = root.deleteTarget()
    root.confirmingDelete = false
    if (!habit || root.busy || removeProcess.running) return
    // Decided before the chip goes: the next one along, the previous one when
    // it was the last, and nothing at all when it was the only one.
    var neighbour = root.neighbourOf(habit)
    root.afterDeleteHabit = neighbour ? neighbour.name : ""
    root.afterDeleteSource = neighbour ? neighbour.source : 0
    root.busy = true
    root.deleteErrorText = ""
    removeProcess.command = [root.cliPath, "remove", habit.name,
                             "--source", String(habit.source)]
    removeProcess.running = true
  }

  function neighbourOf(habit) {
    var index = habitIndex(habit.name, habit.source)
    if (index + 1 < allHabits.length) return allHabits[index + 1]
    if (index > 0) return allHabits[index - 1]
    return null
  }

  // "habitgrid: habitgrid-obsidian-markdown: habit 'water' is already defined"
  // is a command line's answer. Beside the field there is room for the reason
  // and no room for the chain of programs that produced it.
  function errorReason(text) {
    var line = String(text || "").split("\n")[0]
    while (/^[A-Za-z0-9_.-]+: /.test(line)) line = line.replace(/^[A-Za-z0-9_.-]+: /, "")
    return line.trim()
  }

  // ---- Year stepping (DESIGN §15.2, §15.3) -------------------------------
  function stepYear(delta) {
    root.cancelDelete()
    // A past year is not somewhere either of them belongs, and the stepper is
    // still clickable while a field is open.
    root.cancelEdit()
    if (yearOptions.length <= 1) return
    var next = yearIndex + delta
    if (next < 0 || next >= yearOptions.length) return // inert at the ends
    root.selectedYear = yearOptions[next]
    graph.clearCursor()
    refresh()
  }

  function showPastYear() {
    root.cancelDelete()
    root.cancelEdit()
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
    // Only a view that answers the question still on screen may move the
    // selection. One asked about a habit the user has since stepped away from
    // would drag the chips back to it -- which is what a habit switch during
    // an in-flight view used to do.
    if (parsed.selected && root.viewHabit === root.selectedHabit) {
      root.selectedHabit = String(parsed.selected)
      root.selectedSource = parsed.selectedSource
    }
    // A pull can arrive while the panel is waiting for an answer. If the habit
    // it asked about has left the file in the meantime -- deleted in Obsidian,
    // synced away from the phone -- neither the question nor the edit fields
    // have a subject any more.
    if (root.confirmingDelete && root.deleteTarget() === null) root.cancelDelete()
    if (root.editing && root.editTarget() === null) root.cancelEdit()

    // `pendingDelta` is an offset against selected.count, so only a view that
    // already contains the writes it stands for may spend it
    // (docs/design/desktop-feedback-spec.md §4). Two things have to be true:
    // this view was started by the write's own refresh -- a view already in
    // flight predates the write, and `refreshWanted` is exactly that case --
    // and only the part of the prediction that was written by then is spent.
    if (root.reconciling && !root.refreshWanted) {
      root.reconciling = false
      root.pendingDelta -= root.reconciledDelta
      root.reconciledDelta = 0
    }
    // If the guess was wrong -- an edit made in Obsidian or on the phone, or a
    // write the backend refused for a reason the panel could not predict --
    // correct it VISIBLY, with the same gesture. A silent correction is the
    // bug this design exists to fix. Deferred while a roll is running: that
    // roll's closing ScriptAction calls this again.
    root.catchUp()
  }

  onOpenedChanged: {
    if (!opened) {
      graph.clearCursor()
      // A half-typed habit does not survive the panel closing, and neither
      // does a half-typed name or goal, or an unanswered "delete this?" --
      // none of them must be waiting for an Enter the next time it opens.
      root.adding = false
      root.addErrorText = ""
      root.editing = false
      root.editGoalError = ""
      root.editTitleError = ""
      root.editGoalPending = null
      root.cancelDelete()
      // A gesture must not still be half-finished the next time the panel
      // opens. The writes it stands for keep draining either way.
      root.snapCount()
      return
    }
    refresh()
    // Whatever the header was left showing, this is a fresh look at the
    // number: snap to it, and let the refresh roll if the file moved on.
    root.snapCount()
    Qt.callLater(function () {
      if (root.opened) keyCatcher.forceActiveFocus()
    })
  }

  Component.onCompleted: {
    refresh()
    snapCount()
  }

  // Kept running while the panel is closed too: the bar icon shows whether
  // today is done, and the file changes underneath us whenever Syncthing
  // brings something in from the phone.
  Timer {
    interval: Math.max(5, root.pullIntervalSeconds) * 1000
    running: true
    repeat: true
    onTriggered: {
      // The poll must stand aside while a prediction is live: a `view` that
      // predates the write would double-count the offset it is holding.
      if (root.pendingDelta !== 0 || root.writing) return
      root.refresh()
    }
  }

  Process {
    id: viewProcess
    running: false
    command: []
    stdout: StdioCollector { id: viewOut; waitForEnd: true }
    stderr: StdioCollector { id: viewErr; waitForEnd: true }
    // `habitgrid view` prints a JSON document even when it failed, so the
    // exit code is not interesting here -- the payload's `error` is.
    onExited: {
      root.applyView(String(viewOut.text || ""), String(viewErr.text || ""))
      if (root.refreshWanted) root.refresh()
    }
  }

  Process {
    id: addProcess
    running: false
    command: []
    stdout: StdioCollector { id: addOut; waitForEnd: true }
    stderr: StdioCollector { id: addErr; waitForEnd: true }
    onExited: function (exitCode) {
      root.busy = false
      if (exitCode !== 0) {
        // Stay open with what was typed: the fix is usually one character.
        root.addErrorText = root.errorReason(addErr.text) || "could not add that habit"
        return
      }
      // `habitgrid add` prints the name it stored, which is what to select.
      // The source is not known here, and -1 means "match by name" -- the
      // next view comes back with the real one.
      root.selectedHabit = String(addOut.text || "").split("\n")[0].trim()
      root.selectedSource = -1
      root.closeAdd()
      graph.clearCursor()
      root.refresh()
    }
  }

  Process {
    id: removeProcess
    running: false
    command: []
    stderr: StdioCollector { id: removeErr; waitForEnd: true }
    onExited: function (exitCode) {
      root.busy = false
      if (exitCode !== 0) {
        // Beside the habit it was about, not in the panel's error state: that
        // state replaces everything, and the habit is still perfectly fine.
        root.deleteErrorText = root.errorReason(removeErr.text) || "could not delete that habit"
        return
      }
      // An empty name means there is nothing left to select, and `refresh`
      // then asks for the panel's default -- which is the empty state.
      root.selectedHabit = root.afterDeleteHabit
      root.selectedSource = root.afterDeleteSource
      graph.clearCursor()
      root.refresh()
    }
  }

  Process {
    id: renameProcess
    running: false
    command: []
    stdout: StdioCollector { id: renameOut; waitForEnd: true }
    stderr: StdioCollector { id: renameErr; waitForEnd: true }
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        // A refused rename never reaches the file, so both halves of the edit
        // are still pending and the goal write is not attempted at all. Stay
        // open with what was typed, beside the field that was turned down.
        root.busy = false
        root.editGoalPending = null
        root.editTitleError = root.errorReason(renameErr.text) || "could not rename that habit"
        root.transferEditFocus("title")
        return
      }
      // `habitgrid rename` prints the name it stored, which is the one every
      // pin -- and the goal write behind this one -- has to use from here on.
      var stored = String(renameOut.text || "").split("\n")[0].trim()
      if (root.selectedHabit === root.editTargetHabit
          && root.selectedSource === root.editTargetSource) {
        root.selectedHabit = stored // the source did not move, only the name
      }
      root.editTargetHabit = stored
      var pending = root.editGoalPending
      root.editGoalPending = null
      if (pending !== null) {
        // `busy` stays true: the edit is one operation, and it is not over.
        goalProcess.command = [root.cliPath, "goal", stored, String(pending),
                               "--source", String(root.editTargetSource)]
        goalProcess.running = true
        return
      }
      root.busy = false
      root.closeEdit()
      root.refresh()
    }
  }

  Process {
    id: goalProcess
    running: false
    command: []
    stderr: StdioCollector { id: goalErr; waitForEnd: true }
    onExited: function (exitCode) {
      root.busy = false
      if (exitCode !== 0) {
        // Stay open with what was typed, beside the field: like a refused
        // name, the fix for a refused goal is usually one character.
        //
        // Behind a rename this is the partial-success state, and the refresh
        // is what makes it an honest one: the new name is already in the file,
        // the pin already follows it, so the chip row and the title field show
        // the habit as it now is and only the goal is still open beside its
        // reason. Escape from here discards the goal change and nothing else,
        // which is correct -- the rename is already real.
        root.editGoalError = root.errorReason(goalErr.text) || "could not change that goal"
        root.transferEditFocus("goal")
        root.refresh()
        return
      }
      // The count label and the meter are drawn from the view, so the new goal
      // arrives the same way every other number in the panel does.
      root.closeEdit()
      root.refresh()
    }
  }

  Process {
    id: moveProcess
    running: false
    command: []
    stderr: StdioCollector { id: moveErr; waitForEnd: true }
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        // Drop any queued moves behind a failed reorder and resync from truth.
        root.moveQueue = []
        root.refresh()
        return
      }
      if (root.moveQueue.length > 0) {
        root.pumpMoves()
        return
      }
      root.refresh()
    }
  }

  Process {
    id: changeProcess
    running: false
    command: []
    // `habitgrid increment` prints the count it wrote; the panel used to throw
    // that away and wait for the whole view instead.
    stdout: StdioCollector { id: changeOut; waitForEnd: true }
    stderr: StdioCollector { id: changeErr; waitForEnd: true }
    onExited: function (exitCode) {
      root.writing = false
      if (exitCode !== 0) {
        root.errorText = String(changeErr.text || "").split("\n")[0] || "the change failed"
        // Give up on the rest of the burst rather than replaying it into an
        // error, and let the view say what is actually in the file.
        root.changeQueue = []
        root.changeTarget = null
        root.pendingDelta = 0
        root.reconciledDelta = 0
        root.reconciling = true
        root.refresh()
        return
      }
      var reported = parseInt(String(changeOut.text || "").trim(), 10)
      if (!isNaN(reported)) {
        root.truthCount = reported
        root.adoptTruth(reported)
      }
      // One call at a time: the next step goes now, and only the last one is
      // followed by the refresh that repaints the grid and the stats.
      if (root.changeQueue.length > 0) {
        root.pumpChanges()
        return
      }
      root.changeTarget = null
      // Everything pressed so far is now in the file, so that much of the
      // prediction is what the next view will carry.
      root.reconciledDelta = root.pendingDelta
      root.reconciling = true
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
      // While either inline field is open it owns every key: `x` has to be an
      // x, not the undo, `8` has to be a digit rather than the eighth chip,
      // and Enter has to be "save" rather than "+1".
      //
      // The delete confirmation deliberately does NOT block: it has no field
      // to hand the keyboard to, and blocking would send Enter and Escape --
      // the only two keys it is waiting for -- to nothing at all. It guards
      // each action instead, below.
      blocked: root.adding || root.editing
      reorderableSideways: true

      // PanelKeyCatcher already folds hjkl into its arrow signals, so h/l and
      // the left/right arrows are the same gesture: switch habit. Shift+Left/
      // Right (and Ctrl+Left/Right/h/l via reorderableSideways) reorder the
      // selected habit within its source. j/k and up/down walk the cell cursor.
      onReorderSidewaysRequested: function (dx) {
        if (root.dismissConfirm()) return
        if (root.showEmptyState) return
        if (dx !== 0) root.moveHabit(dx > 0 ? 1 : -1)
      }
      onMoveRequested: function (dx, dy) {
        if (root.dismissConfirm()) return
        if (root.showEmptyState) return
        if (dx !== 0) {
          if (keyCatcher.shiftHeld) root.moveHabit(dx > 0 ? 1 : -1)
          else root.moveSelection(dx > 0 ? 1 : -1)
        } else if (dy !== 0) graph.moveCursor(dy > 0 ? 1 : -1)
      }
      onActivateRequested: {
        // Enter has already been dealt with by onReturnRequested; what is left
        // here is Space, which is a +1 and never a confirmation.
        if (root.enterConsumed) {
          root.enterConsumed = false
          return
        }
        if (root.dismissConfirm()) return
        root.incrementSelected()
      }
      // Enter, and only Enter, answers the delete question. Space arrives as
      // an activate alone, so the two keys the panel treats as one everywhere
      // else part company for exactly this one decision.
      onReturnRequested: {
        root.enterConsumed = false
        if (!root.confirmingDelete) return
        root.confirmDelete()
        root.enterConsumed = true
      }
      // x is the undo. It is one keystroke away from nothing else in the
      // panel and carries no button, so it cannot be hit by accident, but a
      // mis-tapped +1 does not have to be fixed in Obsidian.
      onDeleteRequested: {
        if (root.dismissConfirm()) return
        root.decrementSelected()
      }
      onCloseRequested: {
        // Escape closes the question before it closes the panel.
        if (root.dismissConfirm()) return
        root.close()
      }
      onTabRequested: function (direction) {
        if (root.dismissConfirm()) return
        root.switchPanel(direction)
      }
      onTextKey: function (text) {
        if (root.dismissConfirm()) return
        // Shift+h/l step the year: same axis as h/l, bigger jump.
        if (text === "H") root.stepYear(1) // back in time
        else if (text === "L") root.stepYear(-1)
        else if (text === "0") root.showPastYear()
        else if (text === "+" || text === "=") root.incrementSelected()
        else if (text === "]") root.moveSelection(1)
        else if (text === "[") root.moveSelection(-1)
        else if (text === "w") graph.moveCursor(7)
        else if (text === "b") graph.moveCursor(-7)
        else if (text === "n") root.beginAdd() // same as clicking the +
        else if (text === "e") root.beginEdit() // edit the habit in place
        else if (text === "d") root.beginDelete() // asks; Enter answers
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
          // Two stacked 26px chips and the 3px between them do not fit 36px,
          // so the card grows 20px for the duration of a rename and shrinks
          // back after (KeyboardPanel recomputes its height on its own).
          height: root.editing && root.editTitleEnabled
            ? Style.space(56) : Style.space(36)

          Column {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(3)

            Text {
              visible: !(root.editing && root.editTitleEnabled)
              text: root.selected ? root.selected.name : ""
              color: tokens.textPrimary
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontHeading
              font.bold: true
            }

            // The name, editable. The heading becoming a bordered, filled chip
            // IS the "this can be typed into" signal -- the panel's vocabulary
            // for that is borders and fills, and it has exactly one idiom for a
            // small control (DESIGN §6.2). Which of the two chips holds the
            // keyboard is said the same way the chip row says "selected".
            Row {
              visible: root.editing && root.editTitleEnabled
              height: tokens.chipHeight
              spacing: Style.space(8)

              HabitNameField {
                id: titleField
                anchors.verticalCenter: parent.verticalCenter
                paletteName: root.paletteName
                // Only with a goal field beside it is there anywhere to go.
                navigable: root.editGoalEnabled
                placeholder: "name"
                // The name budget from a 64-character line, less the 16 a goal
                // may also be carrying, so one never eats into the other.
                maximumLength: 48
                width: Style.space(170)

                onAccepted: root.commitEdit()
                onCancelled: root.cancelEdit()
                onNavigateRequested: root.transferEditFocus("goal")
                onFocusLost: root.settleEditFocus()
              }

              // Why the reason for a refused name sits here and not in the
              // panel's error state: that state replaces the whole panel, and
              // the fix is one character away in the field beside it.
              Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.editTitleError !== ""
                text: root.editTitleError
                color: Commons.Color.urgent
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontStats
              }
            }

            Row {
              spacing: Style.space(7)

              // ---- "Delete water?" ---------------------------------------
              // The question takes over the line that normally counts today,
              // directly under the name of the habit it is about: the one
              // place in the panel that is already about the selected habit,
              // and impossible to answer without having read.
              Text {
                visible: root.confirmingDelete
                anchors.verticalCenter: parent.verticalCenter
                text: "Delete " + root.deleteTargetHabit + "?"
                color: Commons.Color.urgent
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
                font.bold: true
              }

              // The reassurance is half the answer: this deletes a habit, not
              // a year of history, and saying so is what makes it a small
              // enough decision to take with one key.
              Text {
                visible: root.confirmingDelete
                anchors.verticalCenter: parent.verticalCenter
                text: "its history stays in the file"
                color: tokens.textSecondary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              // What went wrong, in the slot the question was in.
              Text {
                visible: !root.confirmingDelete && root.deleteErrorText !== ""
                anchors.verticalCenter: parent.verticalCenter
                text: root.deleteErrorText
                color: Commons.Color.urgent
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              // Past year: "2025 · 287 of 365 days", no counter, no meter.
              Text {
                visible: root.viewingPast && !root.confirmingDelete
                anchors.verticalCenter: parent.verticalCenter
                text: root.pastYearLine()
                color: tokens.textSecondary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              Text {
                visible: !root.viewingPast && !root.confirmingDelete
                anchors.verticalCenter: parent.verticalCenter
                text: "Today"
                color: tokens.textSecondary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
              }

              // Today's count. While the goal is being edited it keeps the
              // count and the slash and hands only the goal digits to the
              // field beside it, so `6 / 8` becomes `6 / [8]`: the edit
              // happens in the place the goal is read.
              Text {
                id: countText
                objectName: "countText"
                visible: !root.viewingPast && !root.confirmingDelete
                anchors.verticalCenter: parent.verticalCenter
                // shownLabel, NOT liveLabel: the change gesture owns these
                // digits, and swaps them at the top of its own arc (§5.3).
                // While the goal is being retyped the line is not a count at
                // all, so the roll steps aside for the field.
                text: root.editing && root.editGoalEnabled
                  ? root.goalCountPrefix() : root.shownLabel
                color: tokens.textPrimary
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
                font.bold: true
                // The shell's font is monospace, so digits are already
                // tabular: the count cannot jitter as it grows, and the roll
                // cannot change the label's width mid-gesture.
              }

              // The goal itself, editable. Narrow, because four digits is more
              // than any daily goal needs and a wider field would read as
              // somewhere to write a sentence.
              HabitNameField {
                id: goalField
                anchors.verticalCenter: parent.verticalCenter
                visible: root.editing && root.editGoalEnabled
                paletteName: root.paletteName
                // Only with a name field above it is there anywhere to go.
                navigable: root.editTitleEnabled
                placeholder: "goal"
                maximumLength: 4
                width: Style.space(62)

                onAccepted: root.commitEdit()
                onCancelled: root.cancelEdit()
                onNavigateRequested: root.transferEditFocus("title")
                onFocusLost: root.settleEditFocus()
              }

              // Why the reason for a refused goal sits here and not in the
              // panel's error state: that state replaces the whole panel, and
              // the fix is one character away in the field beside it.
              Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.editing && root.editGoalError !== ""
                text: root.editGoalError
                color: Commons.Color.urgent
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontStats
              }

              // Goal meter: the fill is today's own level colour, so the meter
              // and today's square always agree. It steps aside while the goal
              // it measures against is being retyped.
              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                visible: !root.viewingPast && !root.confirmingDelete
                  && !root.editing
                  && root.selected && root.selected.goal > 0
                width: Style.space(96)
                height: Style.space(3)
                radius: Style.space(2)
                color: tokens.levelColor(0)
                border.width: 1
                border.color: tokens.cellStroke

                Rectangle {
                  objectName: "goalMeterFill"
                  height: parent.height
                  radius: parent.radius
                  // The width is optimistic so the bar grows on the keystroke
                  // with the number; the colour stays truthful, because a
                  // level is a backend judgement and not arithmetic (§7).
                  width: {
                    if (!root.selected || root.selected.goal <= 0) return 0
                    var ratio = Math.min(1, root.displayCount / root.selected.goal)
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
        Item {
          id: chipBar
          width: parent.width
          height: tokens.chipHeight

          Flickable {
            id: chipFlick
            objectName: "chipFlick"
            anchors.left: parent.left
            anchors.right: root.adding
              ? (addErrorLabel.visible ? addErrorLabel.left : chipNameField.left)
              : parent.right
            anchors.rightMargin: root.adding ? Style.space(8) : 0
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            clip: true
            contentWidth: chipList.implicitWidth
            contentHeight: height
            flickableDirection: Flickable.HorizontalFlick
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentWidth > width

            readonly property real maxContentX: Math.max(0, contentWidth - width)

            Behavior on contentX {
              enabled: !chipFlick.dragging && !chipFlick.flicking
              NumberAnimation {
                duration: typeof Style.duration === "function"
                  ? Style.duration(tokens.meterSlide) : tokens.meterSlide
                easing.type: Easing.OutCubic
              }
            }

            function clampContentX(value) {
              return Math.max(0, Math.min(maxContentX, value))
            }

            function scrollBy(delta) {
              if (maxContentX <= 0) return
              contentX = clampContentX(contentX + delta)
            }

            function ensureSelectedVisible() {
              if (maxContentX <= 0) {
                if (contentX !== 0) contentX = 0
                return
              }
              var idx = root.habitIndex(root.selectedHabit, root.selectedSource)
              if (idx < 0 || idx >= chipRepeater.count) return
              var item = chipRepeater.itemAt(idx)
              if (!item) return
              var pad = Style.space(16)
              var leftEdge = item.x
              var rightEdge = item.x + item.width
              if (leftEdge - pad < contentX) {
                contentX = clampContentX(leftEdge - pad)
              } else if (rightEdge + pad > contentX + width) {
                contentX = clampContentX(rightEdge + pad - width)
              }
            }

            onWidthChanged: {
              if (contentX > maxContentX) contentX = maxContentX
              Qt.callLater(ensureSelectedVisible)
            }
            onContentWidthChanged: {
              if (contentX > maxContentX) contentX = maxContentX
              Qt.callLater(ensureSelectedVisible)
            }

            WheelHandler {
              acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
              onWheel: function (event) {
                if (chipFlick.maxContentX <= 0) {
                  event.accepted = false
                  return
                }
                var delta = 0
                if (event.pixelDelta.x !== 0) delta = -event.pixelDelta.x
                else if (event.angleDelta.x !== 0) delta = -(event.angleDelta.x / 120) * Style.space(64)
                else if (event.angleDelta.y !== 0) delta = -(event.angleDelta.y / 120) * Style.space(64)
                if (delta !== 0) {
                  chipFlick.scrollBy(delta)
                  event.accepted = true
                }
              }
            }

            Row {
              id: chipList
              height: tokens.chipHeight
              spacing: Style.space(8)

              Repeater {
                id: chipRepeater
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
                    // The chip a pending "delete this?" is about. The question is
                    // in the header, but the thing that would disappear is here,
                    // and it says so rather than making you match the two up.
                    readonly property bool doomed: root.confirmingDelete
                      && modelData.name === root.deleteTargetHabit
                      && modelData.source === root.deleteTargetSource

                    width: chipRow.implicitWidth + Style.space(20)
                    height: tokens.chipHeight
                    radius: tokens.controlRadius
                    // Selected wins over hover: hovering the selected chip must not
                    // change its fill.
                    color: doomed ? tokens.alpha(Commons.Color.urgent, 0.14)
                         : (isSelected ? tokens.accentSubtle
                         : (chipMouse.pressed ? tokens.surfacePress
                         : (chipMouse.containsMouse ? tokens.surfaceHover : tokens.surface)))
                    border.width: 1
                    border.color: doomed ? Commons.Color.urgent
                                : (isSelected ? tokens.accent : tokens.border)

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
                        textFormat: Text.PlainText
                        // The label, not the name: a GitHub source's chip says
                        // "@blizl" while its tooltip still says "contributions".
                        text: chip.modelData.label
                        color: chip.doomed ? Commons.Color.urgent
                             : (chip.isSelected ? tokens.textPrimary : tokens.textSecondary)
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
            }
          }

          // Subtle edge fades tell the user when more habits sit off-screen.
          Rectangle {
            anchors.left: chipFlick.left
            anchors.top: chipFlick.top
            anchors.bottom: chipFlick.bottom
            width: Style.space(22)
            visible: opacity > 0
            opacity: chipFlick.contentX > 1 ? 1 : 0
            Behavior on opacity {
              NumberAnimation {
                duration: typeof Style.duration === "function"
                  ? Style.duration(tokens.quick) : tokens.quick
                easing.type: Easing.OutQuad
              }
            }
            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0; color: tokens.panelBg }
              GradientStop { position: 1.0; color: tokens.alpha(tokens.panelBg, 0) }
            }
          }

          Rectangle {
            anchors.right: chipFlick.right
            anchors.top: chipFlick.top
            anchors.bottom: chipFlick.bottom
            width: Style.space(22)
            visible: opacity > 0
            opacity: chipFlick.contentX < chipFlick.maxContentX - 1 ? 1 : 0
            Behavior on opacity {
              NumberAnimation {
                duration: typeof Style.duration === "function"
                  ? Style.duration(tokens.quick) : tokens.quick
                easing.type: Easing.OutQuad
              }
            }
            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0; color: tokens.alpha(tokens.panelBg, 0) }
              GradientStop { position: 1.0; color: tokens.panelBg }
            }
          }

          // Why the reason for a refused name sits here and not in the panel's
          // error state: that state replaces the whole panel, and the fix for
          // "already defined" is one character away in the field beside it.
          Text {
            id: addErrorLabel
            anchors.right: chipNameField.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            visible: root.adding && root.addErrorText !== ""
            textFormat: Text.PlainText
            text: root.addErrorText
            color: Commons.Color.urgent
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontStats
          }

          // A new habit is named where habits live -- at the end of the chip
          // row, on the same right edge as the + that opened it.
          HabitNameField {
            id: chipNameField
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.adding
            paletteName: root.paletteName
            width: Style.space(170)

            onAccepted: function (name) { root.commitAdd(name) }
            onCancelled: root.cancelAdd()
            // A single field has nowhere to hand the keyboard on to, so
            // losing it is the same as Escape -- clicking a chip ends the add
            // rather than leaving a live-looking field behind.
            onFocusLost: root.cancelAdd()
          }
        }

        Item { width: 1; height: Style.space(14) }

        // ---- The graph --------------------------------------------------
        Item {
          id: graphBlock
          width: parent.width
          height: graph.implicitHeight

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

          // ---- New habit -------------------------------------------------
          // A quiet + at the end of the graph, on the same right edge as the
          // +1 button above it and the legend below. It is a glyph rather than
          // a button because nothing here should compete with +1 (DESIGN §12),
          // and it sits in the month strip's line so the grid keeps every one
          // of its 53 weeks.
          Text {
            anchors.right: graph.right
            anchors.top: graph.top
            width: Style.space(14)
            height: tokens.monthStrip
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            visible: root.canAdd && !root.adding
            text: "+"
            color: addMouse.containsMouse ? tokens.textPrimary : tokens.textMuted
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontBody

            Behavior on color {
              ColorAnimation { duration: tokens.quick; easing.type: Easing.OutQuad }
            }

            MouseArea {
              id: addMouse
              anchors.fill: parent
              // Reach up into the gap above the graph: 14px of glyph is not a
              // hit target, and there is nothing else up there to hit.
              anchors.topMargin: -Style.space(8)
              anchors.leftMargin: -Style.space(6)
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.beginAdd()
            }
          }
        }

        Item { width: 1; height: Style.space(13) }

        // ---- Footer (DESIGN §6.5) ---------------------------------------
        Item {
          width: parent.width
          height: Style.space(16)

          Text {
            id: footerStats
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: root.selected && root.selected.total > 0
            textFormat: Text.PlainText
            text: root.statsLine(root.selected)
            color: tokens.textSecondary
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontStats
          }

          Text {
            id: footerEmpty
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: root.selected !== null && root.selected.total === 0
            textFormat: Text.PlainText
            text: "No entries yet — press +1 to start."
            color: tokens.textMuted
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontStats
          }

          Text {
            id: footerKeys
            anchors.left: footerStats.visible ? footerStats.right : footerEmpty.right
            anchors.leftMargin: Style.space(10)
            anchors.right: footerLegend.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: {
              // While a field is open, or the question is up, the only keys
              // that matter are the two that answer them.
              if (root.confirmingDelete) return "⏎ delete  ·  esc keep"
              if (root.adding) return "⏎ create  ·  esc cancel"
              if (root.editing) {
                // With both fields open the line also names the one the
                // arrows would reach, which is the half not in hand.
                if (root.editTitleEnabled && root.editGoalEnabled) {
                  return root.editFocus === "goal"
                    ? "⏎ save  ·  esc cancel  ·  ↑↓ name  ·  empty clears"
                    : "⏎ save  ·  esc cancel  ·  ↑↓ goal"
                }
                return root.editTitleEnabled
                  ? "⏎ save  ·  esc cancel"
                  : "⏎ save  ·  esc cancel  ·  empty clears"
              }
              var keys = "h l habit  ·  j k day"
              if (root.years.length > 0) keys += "  ·  H L year"
              if (root.viewingPast) return keys + "  ·  0 today"
              if (!root.canIncrement) keys += "  ·  read-only"
              else keys += "  ·  ⏎ +1  ·  x −1"
              if (root.canAdd) keys += "  ·  n new"
              // "goal" when the goal is all `e` can reach; a backend that can
              // only rename still reads "edit", since a name is not a goal.
              if (root.canEdit) {
                keys += root.selected.canRename === true ? "  ·  e edit" : "  ·  e goal"
              }
              return root.canDelete ? keys + "  ·  d delete" : keys
            }
            color: root.confirmingDelete ? Commons.Color.urgent : tokens.textMuted
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontTiny
          }

          // The legend is not optional: it is the only thing that says what
          // the colours mean without hovering.
          Row {
            id: footerLegend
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
              : (root.canAdd ? "Name one below, or add it under ## Definitions in your habit file."
                             : "Add them under ## Definitions in your habit file.")
          color: root.errorText !== "" ? Commons.Color.urgent : tokens.textSecondary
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

        Item { width: 1; height: Style.space(6); visible: root.canAdd }

        // DESIGN §9.1's button row, holding the one button this panel can
        // honour: writing a habit into the file is the only part of "set this
        // up" it knows how to do. With no chip row to put the + at the end of,
        // the empty state has to carry its own way in.
        Item {
          width: parent.width
          height: tokens.chipHeight
          visible: root.canAdd

          Rectangle {
            visible: !root.adding
            width: emptyAddLabel.implicitWidth + Style.space(20)
            height: tokens.chipHeight
            radius: tokens.controlRadius
            color: emptyAddMouse.pressed ? tokens.surfacePress
                 : (emptyAddMouse.containsMouse ? tokens.surfaceHover : tokens.surface)
            border.width: 1
            border.color: tokens.border

            Behavior on color {
              ColorAnimation { duration: tokens.quick; easing.type: Easing.OutQuad }
            }

            Text {
              id: emptyAddLabel
              anchors.centerIn: parent
              text: "+  new habit"
              color: tokens.textPrimary
              font.family: tokens.fontFamily
              font.pixelSize: tokens.fontBody
            }

            MouseArea {
              id: emptyAddMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.beginAdd()
            }
          }

          HabitNameField {
            id: emptyNameField
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: root.adding
            paletteName: root.paletteName
            width: Style.space(170)

            onAccepted: function (name) { root.commitAdd(name) }
            onCancelled: root.cancelAdd()
            // A single field has nowhere to hand the keyboard on to, so
            // losing it is the same as Escape -- clicking a chip ends the add
            // rather than leaving a live-looking field behind.
            onFocusLost: root.cancelAdd()
          }

          Text {
            anchors.left: emptyNameField.right
            anchors.leftMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            visible: root.adding && root.addErrorText !== ""
            text: root.addErrorText
            color: Commons.Color.urgent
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
  // The graph sits inside its own block (it shares the row with the + button),
  // so a cell's panel coordinates are the block's plus the graph's own.
  readonly property real tooltipAnchorX: graphBlock.x + graph.x + graph.anchorX(tooltipColumn)
  readonly property real tooltipAnchorY: graphBlock.y + graph.y + graph.anchorY(tooltipRow)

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
