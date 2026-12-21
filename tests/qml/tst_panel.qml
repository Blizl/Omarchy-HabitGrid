import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons

// The panel's half of "pulse & roll": the optimistic count, the write queue,
// the burst gate, the refusal, and what the gesture does around the panel's
// other states (docs/design/desktop-feedback-spec.md §3-§7, §11).
//
// This drives the real Panel.qml. Everything below it is stubbed --
// Quickshell's Process by a FakeCli that keeps the habit file in memory, and
// qs.Ui's window types by items of a known size -- so what is under test is
// the panel's own logic, at real animation speeds.
TestCase {
  id: suite
  name: "Gesture"
  when: windowShown
  width: 1000
  height: 500
  visible: true

  property var panel: null

  // The roll's two forms, so a test can count gestures rather than guess at
  // them from the pixels.
  SignalSpy { id: rolls; signalName: "started" }
  SignalSpy { id: shortRolls; signalName: "started" }

  // ---- Reaching into the panel -------------------------------------------
  // Only two objects are named in Panel.qml (countText, goalMeterFill); the
  // rest are found by a property nothing else carries.

  function walk(node, visit) {
    if (!node) return
    visit(node)
    var kids = node.data !== undefined ? node.data : node.children
    for (var i = 0; kids && i < kids.length; i++) walk(kids[i], visit)
  }

  function findAll(test) {
    var found = []
    walk(suite.panel, function (node) {
      if (test(node)) found.push(node)
    })
    return found
  }

  function named(name) {
    return findAll(function (node) { return node.objectName === name })[0]
  }

  function countText() { return named("countText") }
  function meterFill() { return named("goalMeterFill") }
  // The four HabitNameFields differ only in what they say when empty, which
  // is enough to tell the edit state's two apart from the add field's two.
  function fieldSaying(placeholder) {
    return findAll(function (n) { return n.placeholder === placeholder })[0]
  }
  function goalField() { return fieldSaying("goal") }
  function titleField() { return fieldSaying("name") }
  function ghost() { return findAll(function (n) { return n.todayCell !== undefined })[0] }
  function graph() { return findAll(function (n) { return n.habitName !== undefined })[0] }
  function keys() { return findAll(function (n) { return n.blocked !== undefined })[0] }
  function fullRoll() { return findAll(function (n) { return n.arriving !== undefined })[0] }
  function shortRoll() {
    return findAll(function (n) {
      return n.up !== undefined && n.arriving === undefined
    })[0]
  }

  function gestures() { return rolls.count + shortRolls.count }

  // ---- Lifecycle ----------------------------------------------------------

  function openPanel() {
    // Bring the panel up on an instant CLI and let it go quiet -- creation
    // and opening each ask for a view -- so a test's own latency applies only
    // to what the test does.
    var latency = FakeCli.latency
    FakeCli.latency = 1
    var component = Qt.createComponent(Qt.resolvedUrl("Panel.qml"))
    verify(component.status === Component.Ready, component.errorString())
    suite.panel = component.createObject(suite, {})
    verify(suite.panel !== null, "the panel was created")
    suite.panel.open()
    tryVerify(function () { return suite.panel.selected !== null }, 2000,
              "the first view landed")
    wait(40)
    FakeCli.latency = latency
    rolls.target = fullRoll()
    shortRolls.target = shortRoll()
    rolls.clear()
    shortRolls.clear()
  }

  // Long enough for a gesture (250ms), a write and the refresh behind it.
  function settle() {
    wait(500)
  }

  function init() {
    FakeCli.reset()
  }

  function cleanup() {
    if (suite.panel) {
      suite.panel.destroy()
      suite.panel = null
    }
    wait(1)
  }

  // ---- The gesture, both directions --------------------------------------

  function test_a_plus_rolls_the_count_up_and_swells_the_cell() {
    openPanel()
    compare(countText().text, "0 / 8")

    suite.panel.incrementSelected()
    // The header has answered inside this frame -- before any subprocess.
    compare(suite.panel.pendingDelta, 1)
    compare(suite.panel.displayCount, 1)
    compare(suite.panel.selected.count, 0, "and the file has not moved yet")
    verify(ghost().visible, "the cell is moving: something was written")
    compare(countText().text, "0 / 8", "the digits swap at the hit, not before")

    wait(160)
    compare(countText().text, "1 / 8")

    settle()
    compare(suite.panel.shownLabel, "1 / 8")
    compare(FakeCli.writes.length, 1)
    compare(FakeCli.countOf("water"), 1)
    compare(suite.panel.pendingDelta, 0, "the prediction was spent by the view")
    compare(countText().anchors.verticalCenterOffset, 0)
    compare(countText().opacity, 1)
  }

  function test_an_x_rolls_the_count_down() {
    FakeCli.setCount("water", 2)
    openPanel()

    suite.panel.decrementSelected()
    compare(suite.panel.displayCount, 1)
    verify(ghost().visible)
    wait(160)
    compare(countText().text, "1 / 8")
    settle()
    compare(FakeCli.countOf("water"), 1)
    compare(suite.panel.shownLabel, "1 / 8")
  }

  function test_the_hit_is_one_beat_in_two_places() {
    openPanel()
    suite.panel.incrementSelected()

    var swapAt = -1
    var peak = 0
    var peakAt = -1
    for (var elapsed = 10; elapsed <= 220; elapsed += 10) {
      wait(10)
      if (swapAt < 0 && countText().text === "1 / 8") swapAt = elapsed
      if (ghost().scale > peak) {
        peak = ghost().scale
        peakAt = elapsed
      }
    }
    verify(swapAt >= 70 && swapAt <= 150, "the digits swapped at ~" + swapAt + "ms")
    verify(Math.abs(swapAt - peakAt) <= 40,
           "digits at " + swapAt + "ms, ghost's extreme at " + peakAt + "ms")
    settle()
  }

  function test_the_tick_fires_in_both_directions() {
    // It is subsumed by the ghost, and kept anyway: the contract, and the
    // cell's only cue if the pulse is ever suppressed (spec §5.6).
    FakeCli.setCount("water", 2)
    openPanel()
    compare(graph().flashIndex, -1)
    suite.panel.decrementSelected()
    compare(graph().flashIndex, graph().todayIndex(), "x ticks too, and used not to")
    settle()
  }

  // ---- Refusal ------------------------------------------------------------

  function test_an_x_at_zero_is_refused_without_spawning_anything() {
    openPanel()
    suite.panel.decrementSelected()
    compare(suite.panel.pendingDelta, 0)
    compare(suite.panel.changeQueue.length, 0)
    compare(countText().text, "0 / 8", "the digits never change on a refusal")
    compare(ghost().visible, false, "and the cell does not move at all")
    compare(graph().flashIndex, -1, "no tick either")

    wait(90)
    verify(countText().anchors.verticalCenterOffset > 0,
           "the count sank toward the floor")
    wait(300)
    compare(countText().anchors.verticalCenterOffset, 0, "and sprang back")
    compare(countText().text, "0 / 8")
    compare(FakeCli.commandsFor("decrement").length, 0, "no subprocess was spawned")
    compare(FakeCli.writes.length, 0)
  }

  function test_the_floor_is_tested_against_the_optimistic_count() {
    // Count 1, two fast x: the first commits, the second is refused. If the
    // check read selected.count it would still say 1 and write twice.
    FakeCli.setCount("water", 1)
    openPanel()

    suite.panel.decrementSelected()
    suite.panel.decrementSelected()
    compare(suite.panel.pendingDelta, -1, "only the first press was taken")
    compare(suite.panel.displayCount, 0)

    settle()
    compare(FakeCli.writes.length, 1)
    compare(FakeCli.countOf("water"), 0)
    compare(suite.panel.shownLabel, "0 / 8")
  }

  function test_a_stuck_key_is_refused_rather_than_queued_invisibly() {
    FakeCli.latency = 400 // nothing drains while the burst is being typed
    openPanel()

    for (var press = 0; press < 30; press++) suite.panel.incrementSelected()
    compare(suite.panel.changeQueue.length, suite.panel.maxQueued)
    // 25 waiting plus the one already in flight: everything past that was
    // refused, visibly, instead of being swallowed.
    compare(suite.panel.pendingDelta, suite.panel.maxQueued + 1)

    FakeCli.latency = 1
    tryVerify(function () { return suite.panel.changeQueue.length === 0 }, 4000)
    tryVerify(function () { return FakeCli.writes.length === 26 }, 4000)
  }

  // ---- The burst gate -----------------------------------------------------

  function test_deliberate_presses_each_get_their_own_gesture() {
    openPanel()
    for (var press = 1; press <= 5; press++) {
      suite.panel.incrementSelected()
      compare(suite.panel.displayCount, press, "the number is right from frame one")
      wait(120)
    }
    compare(gestures(), 5, "five presses, five gestures")

    tryVerify(function () { return FakeCli.writes.length === 5 }, 3000)
    settle()
    compare(FakeCli.countOf("water"), 5)
    compare(suite.panel.shownLabel, "5 / 8")
    compare(suite.panel.pendingDelta, 0)
  }

  function test_a_held_key_pumps_instead_of_strobing() {
    // Auto-repeat: ~30ms apart. The gate absorbs them into the running
    // gesture, which caps the motion at a steady pump while the number stays
    // continuously correct and every press still reaches the file.
    openPanel()
    for (var press = 1; press <= 30; press++) {
      suite.panel.incrementSelected()
      compare(suite.panel.displayCount, press)
      wait(30)
    }
    verify(gestures() >= 2 && gestures() <= 8,
           "30 presses over ~900ms produced " + gestures() + " gestures, wanted ~4")

    tryVerify(function () { return FakeCli.writes.length === 30 }, 5000)
    settle()
    compare(FakeCli.countOf("water"), 30, "and not one press was dropped")
    compare(suite.panel.shownLabel, "30 / 8")
    compare(countText().opacity, 1, "the digits are not left dim")
    compare(countText().anchors.verticalCenterOffset, 0)
  }

  function test_a_press_absorbed_during_the_arrival_is_still_shown() {
    // A run of presses 60ms apart: the second is absorbed during the
    // departure, which the swap picks up for free, and the third lands after
    // the swap -- with the digits already on screen, so it has to be synced
    // in place rather than animated (spec §2.4).
    openPanel()
    suite.panel.incrementSelected()
    wait(60)
    suite.panel.incrementSelected()
    wait(60)
    verify(fullRoll().arriving, "the roll is in its arrival leg")
    compare(countText().text, "2 / 8", "the swap read both presses")

    suite.panel.incrementSelected()
    compare(gestures(), 1, "absorbed: the motion did not restart")
    compare(countText().text, "3 / 8", "and the value was synced in place")
    tryVerify(function () { return FakeCli.countOf("water") === 3 }, 3000)
  }

  // ---- Optimism, and where it stops --------------------------------------

  function test_the_grid_never_moves_optimistically() {
    FakeCli.latency = 300
    openPanel()
    var levelBefore = suite.panel.selected.level

    suite.panel.incrementSelected()
    compare(suite.panel.displayCount, 1, "the counter never waits")
    compare(suite.panel.selected.count, 0, "the grid still says what the file says")
    compare(suite.panel.selected.level, levelBefore)
    compare(suite.panel.grid.weeks[52][3].count, 0)

    FakeCli.latency = 1
    tryVerify(function () { return suite.panel.selected.count === 1 }, 3000)
    compare(suite.panel.grid.weeks[52][3].count, 1)
  }

  function test_a_change_that_moves_no_colour_still_moves() {
    // Goal 30 at count 1: 1 -> 2 leaves the level, the cell colour, the meter
    // colour and the chip dot exactly where they were. This is the case the
    // whole design exists for.
    FakeCli.goals = ({ "water": 30, "read": 0 })
    FakeCli.setCount("water", 1)
    openPanel()
    var levelBefore = suite.panel.selected.level

    suite.panel.incrementSelected()
    verify(ghost().visible, "the cell moved")
    wait(160)
    compare(countText().text, "2 / 30", "and the number said which way")
    settle()
    compare(suite.panel.selected.level, levelBefore, "with no colour change at all")
  }

  function test_the_meter_grows_on_the_keystroke_and_colours_on_the_truth() {
    FakeCli.latency = 400
    FakeCli.setCount("water", 3)
    openPanel()
    var widthBefore = meterFill().width
    var colourBefore = meterFill().color

    suite.panel.incrementSelected()
    wait(200) // the bar's own 140ms slide
    verify(meterFill().width > widthBefore, "the bar grew with the number")
    compare(suite.panel.selected.count, 3, "while the file still says 3")
    compare(meterFill().color, colourBefore, "the colour waits for the backend")
    FakeCli.latency = 1
    tryVerify(function () { return suite.panel.selected.count === 4 }, 3000)
  }

  function test_logging_no_longer_makes_the_panel_busy() {
    // `busy` means a modal operation now, and a burst must not dim the very
    // control being pressed.
    FakeCli.latency = 200
    openPanel()
    suite.panel.incrementSelected()
    compare(suite.panel.busy, false)
    tryVerify(function () { return FakeCli.writes.length === 1 }, 2000)
  }

  function test_the_reported_count_is_believed_before_the_view_lands() {
    // The CLI prints the count it wrote. When something else moved the file in
    // the meantime, that answer arrives a whole view ahead of the correction.
    FakeCli.latency = 200
    openPanel()
    suite.panel.incrementSelected()
    FakeCli.setCount("water", 5) // an edit from the phone, mid-write

    tryVerify(function () { return suite.panel.truthCount === 6 }, 2000)
    compare(suite.panel.selected.count, 0, "the view has not landed yet")
    compare(suite.panel.displayCount, 6, "but the header already says 6")
    FakeCli.latency = 1
    tryVerify(function () { return suite.panel.selected.count === 6 }, 3000)
  }

  function test_an_edit_made_elsewhere_is_corrected_visibly() {
    openPanel()
    FakeCli.setCount("water", 4)
    suite.panel.refresh()

    tryVerify(function () { return suite.panel.displayCount === 4 }, 2000)
    verify(gestures() > 0, "the correction played the gesture rather than snapping")
    settle()
    compare(suite.panel.shownLabel, "4 / 8")
  }

  function test_a_failed_write_gives_up_the_burst_and_tells_the_truth() {
    FakeCli.latency = 300
    FakeCli.failWrites = 1
    openPanel()
    suite.panel.incrementSelected()
    suite.panel.incrementSelected()

    tryVerify(function () { return suite.panel.errorText !== "" }, 2000,
              "the backend's reason reached the panel")
    compare(suite.panel.changeQueue.length, 0, "the rest of the burst was dropped")
    compare(suite.panel.pendingDelta, 0)

    FakeCli.latency = 1
    tryVerify(function () { return suite.panel.shownLabel === "0 / 8" }, 3000,
              "and the header went back to what is in the file")
    compare(FakeCli.countOf("water"), 0)
  }

  // ---- Around the panel's other states ------------------------------------

  function test_switching_habit_snaps_the_count_and_keeps_the_queue_on_target() {
    FakeCli.latency = 200
    openPanel()
    suite.panel.incrementSelected()
    wait(40) // mid-gesture

    suite.panel.selectHabit(suite.panel.allHabits[1])
    compare(countText().anchors.verticalCenterOffset, 0, "nothing is left mid-arc")
    compare(countText().opacity, 1)
    compare(suite.panel.pendingDelta, 0, "the prediction did not follow the habit")

    FakeCli.latency = 1
    tryVerify(function () { return suite.panel.selected.name === "read" }, 3000)
    settle()
    compare(FakeCli.countOf("water"), 1, "the write landed where it was typed")
    compare(FakeCli.countOf("read"), 0)
    compare(suite.panel.shownLabel, "0", "and a goal-less habit reads as one number")
  }

  function test_closing_the_panel_mid_gesture_strands_nothing() {
    openPanel()
    suite.panel.incrementSelected()
    wait(40)
    suite.panel.close()

    compare(countText().anchors.verticalCenterOffset, 0)
    compare(countText().opacity, 1)
    settle()
    compare(FakeCli.countOf("water"), 1, "the write still landed")

    suite.panel.open()
    tryVerify(function () { return suite.panel.shownLabel === "1 / 8" }, 2000)
    compare(countText().anchors.verticalCenterOffset, 0)
    compare(countText().opacity, 1)
  }

  function test_a_past_year_flashes_the_way_back_and_does_nothing_else() {
    FakeCli.years = [2025]
    openPanel()
    suite.panel.stepYear(1)
    tryVerify(function () { return suite.panel.viewingPast }, 2000)
    rolls.clear()
    shortRolls.clear()

    suite.panel.incrementSelected()
    verify(suite.panel.todayFlashing, "the Today button flashed")
    compare(FakeCli.writes.length, 0, "and nothing was written")
    compare(gestures(), 0, "no roll")
    compare(ghost().visible, false, "no pulse")
    compare(graph().flashIndex, -1, "no tick")
  }

  function test_a_read_only_source_stays_silent() {
    FakeCli.readOnly = true
    openPanel()
    suite.panel.incrementSelected()
    compare(FakeCli.writes.length, 0)
    compare(gestures(), 0)
    compare(ghost().visible, false)
    compare(suite.panel.todayFlashing, false, "there is no other action to point at")
  }

  function test_the_goal_editor_takes_the_line_and_hands_it_back() {
    FakeCli.latency = 400
    openPanel()
    suite.panel.incrementSelected()
    wait(40)
    suite.panel.beginEdit()

    compare(countText().anchors.verticalCenterOffset, 0, "the editor gets a still line")
    compare(countText().opacity, 1)
    compare(countText().text, "1 /", "which is the count, optimistically")
    compare(suite.panel.pendingDelta, 1, "and the write is still in flight")

    suite.panel.cancelEdit()
    compare(countText().text, "1 / 8", "the roll has its digits back")
    FakeCli.latency = 1
    tryVerify(function () { return FakeCli.countOf("water") === 1 }, 3000)
  }

  function test_logging_while_editing_abandons_it_and_rolls() {
    openPanel()
    suite.panel.beginEdit()
    verify(suite.panel.editing)
    wait(20)
    goalField().name = "12"
    titleField().name = "hydrate"

    suite.panel.incrementSelected()
    compare(suite.panel.editing, false,
            "acting elsewhere abandons an open field, as it does everywhere else")
    compare(FakeCli.commandsFor("rename").length, 0, "and neither half was written")
    compare(FakeCli.commandsFor("goal").length, 0)
    verify(ghost().visible, "and the gesture plays normally")
    wait(160)
    compare(countText().text, "1 / 8")
    settle()
  }

  function test_a_goal_change_relabels_without_rolling() {
    FakeCli.setCount("water", 3)
    openPanel()
    rolls.clear()
    shortRolls.clear()

    suite.panel.beginEdit()
    wait(20)
    goalField().name = "12"
    suite.panel.commitEdit()
    tryVerify(function () { return suite.panel.shownLabel === "3 / 12" }, 3000)
    compare(gestures(), 0, "retargeting a goal is not a count event")
  }

  // ---- The edit state: goal and name together (DESIGN §6.9) ---------------

  function test_e_opens_the_edit_state_on_the_goal() {
    openPanel()
    keys().textKey("e")
    verify(suite.panel.editing, "`e` opened the edit")
    compare(suite.panel.editFocus, "goal", "the goal is the edit people come for")
    wait(20)
    verify(goalField().editing, "and it holds the keyboard")
    verify(!titleField().editing, "while the name waits, editable, beside it")
    compare(goalField().name, "8", "both fields start on what is in the file")
    compare(titleField().name, "water")
    compare(countText().text, "0 /", "the count keeps its half of the line")
    compare(FakeCli.commandsFor("rename").length, 0, "nothing was spawned by opening it")
    compare(FakeCli.commandsFor("goal").length, 0)
  }

  function test_arrows_and_tab_move_between_the_fields_without_cancelling() {
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    goalField().name = "12"
    titleField().name = "hydrate"

    for (var i = 0; i < 4; i++) {
      var key = [Qt.Key_Down, Qt.Key_Up, Qt.Key_Tab, Qt.Key_Backtab][i]
      keyClick(key)
      wait(20)
      compare(suite.panel.editFocus, "title", "key " + i + " crossed to the name")
      verify(titleField().editing)
      keyClick(key)
      wait(20)
      compare(suite.panel.editFocus, "goal", "key " + i + " crossed back")
      verify(goalField().editing)
    }

    verify(suite.panel.editing, "eight crossings and the edit is still open")
    compare(goalField().name, "12", "with everything typed still in the fields")
    compare(titleField().name, "hydrate")
    compare(FakeCli.commandsFor("rename").length, 0,
            "and nothing written by moving between them")
    compare(FakeCli.commandsFor("goal").length, 0)
  }

  function test_the_unfocused_field_wears_the_plain_border() {
    openPanel()
    // DesignTokens eases the whole palette in over 420ms on creation, and the
    // ring itself fades on over 120ms. Both have to be finished before these
    // are sampled, or the value read is a frame of a fade and never arrives
    // anywhere again.
    wait(500)
    suite.panel.beginEdit()
    wait(300)
    // Compared as strings throughout: a colour taken off a property is a live
    // handle on it, and both of these are about to animate to each other's
    // value -- and one of the two tokens is computed rather than a literal, so
    // it does not survive Qt.colorEqual against its own written-out form.
    var ring = String(goalField().border.color)
    var plain = String(titleField().border.color)
    verify(ring !== plain, "the focused field is told apart from the other")

    suite.panel.transferEditFocus("title")
    wait(300) // the ring's 120ms fade across, with room to spare
    compare(String(titleField().border.color), ring, "the ring arrived on the name")
    compare(String(goalField().border.color), plain,
            "and left the goal wearing the plain border")
  }

  function test_esc_closes_both_fields_and_writes_nothing() {
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    goalField().name = "12"
    titleField().name = "hydrate"

    keyClick(Qt.Key_Escape)
    wait(20)
    compare(suite.panel.editing, false, "one Escape closed the pair")
    compare(FakeCli.commandsFor("rename").length, 0)
    compare(FakeCli.commandsFor("goal").length, 0)
    compare(suite.panel.selected.name, "water", "and the habit is as it was")
    compare(suite.panel.selected.goal, 8)
  }

  function test_enter_with_nothing_changed_spawns_nothing() {
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    suite.panel.commitEdit()
    compare(suite.panel.editing, false, "`e` then Enter backs out")
    compare(FakeCli.commandsFor("rename").length, 0,
            "without spending a write on saying nothing")
    compare(FakeCli.commandsFor("goal").length, 0)
  }

  function test_a_rename_lands_before_the_goal_and_against_the_new_name() {
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    titleField().name = "hydrate"
    goalField().name = "12"
    suite.panel.commitEdit()

    tryVerify(function () { return !suite.panel.editing }, 3000, "the edit closed")
    var renames = FakeCli.commandsFor("rename")
    var goals = FakeCli.commandsFor("goal")
    compare(renames.length, 1)
    compare(goals.length, 1)
    compare(renames[0], suite.panel.cliPath + " rename water hydrate --source 0")
    compare(goals[0], suite.panel.cliPath + " goal hydrate 12 --source 0",
            "the goal went against the name the habit now has")
    verify(FakeCli.calls.indexOf(renames[0]) < FakeCli.calls.indexOf(goals[0]),
           "and the name went first")

    tryVerify(function () { return suite.panel.selected.name === "hydrate" }, 3000)
    compare(suite.panel.selected.goal, 12)
    compare(suite.panel.allHabits[0].name, "hydrate", "the habit kept its place")
  }

  function test_a_refused_rename_stops_the_goal_write() {
    FakeCli.failRenames = 1
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    titleField().name = "read"
    goalField().name = "12"
    suite.panel.commitEdit()

    tryVerify(function () { return suite.panel.editTitleError !== "" }, 3000,
              "the reason landed beside the name")
    compare(suite.panel.editTitleError, "habit 'read' is already defined")
    compare(suite.panel.editing, true, "with the edit still open on what was typed")
    compare(suite.panel.editFocus, "title", "and the keyboard on the field to fix")
    compare(suite.panel.busy, false)
    compare(FakeCli.commandsFor("goal").length, 0,
            "nothing was written, so the goal write never went")
    compare(suite.panel.selected.goal, 8)
  }

  function test_a_goal_refusal_after_a_rename_keeps_the_new_name() {
    FakeCli.failGoals = 1
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    titleField().name = "hydrate"
    goalField().name = "12"
    suite.panel.commitEdit()

    tryVerify(function () { return suite.panel.editGoalError !== "" }, 3000,
              "the reason landed beside the goal")
    compare(suite.panel.editing, true, "and only the goal is still unsaved")
    compare(suite.panel.editFocus, "goal")
    compare(suite.panel.editTargetHabit, "hydrate", "the pin followed the rename")
    tryVerify(function () { return suite.panel.selected.name === "hydrate" }, 3000,
              "the new name is already real, and the chips say so")
    compare(titleField().name, "hydrate")
    compare(suite.panel.selected.goal, 8, "while the goal is what it always was")

    suite.panel.cancelEdit()
    compare(suite.panel.selected.name, "hydrate", "Escape discards only the goal")
  }

  function test_a_backend_without_canRename_keeps_the_goal_only_flow() {
    FakeCli.canRename = false
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    compare(suite.panel.editTitleEnabled, false)
    compare(titleField().visible, false, "there is no name field to reach")
    verify(goalField().editing, "and the goal has the keyboard, as it always did")

    goalField().name = "12"
    suite.panel.commitEdit()
    tryVerify(function () { return suite.panel.selected.goal === 12 }, 3000)
    compare(FakeCli.commandsFor("rename").length, 0, "with no rename anywhere near it")
    compare(FakeCli.commandsFor("goal")[0],
            suite.panel.cliPath + " goal water 12 --source 0")
  }

  function test_a_backend_with_only_canRename_opens_on_the_name() {
    FakeCli.canSetGoal = false
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    compare(suite.panel.editFocus, "title", "the only field there is takes the keyboard")
    verify(titleField().editing)
    compare(goalField().visible, false)
    compare(countText().text, "0 / 8", "the count line stays a count line")

    titleField().name = "hydrate"
    suite.panel.commitEdit()
    tryVerify(function () { return suite.panel.selected.name === "hydrate" }, 3000)
    compare(FakeCli.commandsFor("goal").length, 0)
  }

  function test_the_pinned_habit_leaving_the_file_withdraws_the_edit() {
    openPanel()
    suite.panel.beginEdit()
    wait(20)
    titleField().name = "hydrate"

    // Renamed on the phone while the field was open: the habit the edit was
    // pinned to is not in the file any more.
    FakeCli.names = ["stretch", "read"]
    FakeCli.counts = ({ "stretch": 0, "read": 0 })
    FakeCli.goals = ({ "stretch": 8, "read": 0 })
    suite.panel.refresh()

    tryVerify(function () { return !suite.panel.editing }, 3000,
              "the edit went with the habit it was about")
    compare(FakeCli.commandsFor("rename").length, 0, "and wrote nothing on the way out")
  }

  // ---- The keys -----------------------------------------------------------

  function test_enter_is_one_plus_one_and_space_is_another() {
    openPanel()
    // One Enter reaches both signals; the panel must not count it twice.
    keys().returnRequested()
    keys().activateRequested()
    compare(suite.panel.displayCount, 1)
    wait(120)
    keys().activateRequested() // Space arrives alone
    compare(suite.panel.displayCount, 2)
    tryVerify(function () { return FakeCli.writes.length === 2 }, 3000)
    compare(FakeCli.countOf("water"), 2)
  }

  function test_enter_during_a_delete_confirmation_answers_the_question() {
    openPanel()
    suite.panel.beginDelete()
    verify(suite.panel.confirmingDelete)

    keys().returnRequested()
    keys().activateRequested()
    compare(suite.panel.confirmingDelete, false, "the question was answered")
    compare(suite.panel.pendingDelta, 0, "and Enter was not also a +1")
    compare(FakeCli.commandsFor("increment").length, 0)
    compare(gestures(), 0)
  }

  function test_x_during_a_delete_confirmation_only_dismisses_it() {
    FakeCli.setCount("water", 2)
    openPanel()
    suite.panel.beginDelete()

    keys().deleteRequested()
    compare(suite.panel.confirmingDelete, false)
    compare(suite.panel.pendingDelta, 0, "and nothing was undone")
    compare(FakeCli.writes.length, 0)
  }

  function test_the_plus_keys_and_the_today_cell_all_log() {
    openPanel()
    keys().textKey("+")
    compare(suite.panel.displayCount, 1)
    wait(120)
    keys().textKey("=")
    compare(suite.panel.displayCount, 2)
    wait(120)
    graph().todayActivated() // a click on today's square
    compare(suite.panel.displayCount, 3)
    wait(120)
    graph().todayDecremented() // and a right-click on it
    compare(suite.panel.displayCount, 2)
    tryVerify(function () { return FakeCli.writes.length === 4 }, 4000)
    compare(FakeCli.countOf("water"), 2)
  }

  // ---- The colour binding -------------------------------------------------
  //
  // A theme change no longer lands in one frame: DesignTokens crossfades the
  // palette over ~420ms, so these wait for the new colour to arrive rather
  // than reading it immediately. What is under test is unchanged -- that the
  // count still follows the theme after a gesture has animated its colour.

  function arrivesRed(what) {
    tryVerify(function () {
      var colour = countText().color
      return colour.r > 0.9 && colour.g < 0.1
    }, 2000, what)
  }

  function test_the_colour_binding_survives_a_gesture() {
    // A ColorAnimation writing countText.color breaks its binding; if it were
    // not restored, the count would sit at the old theme's foreground after an
    // `omarchy theme set`.
    openPanel()
    suite.panel.incrementSelected()
    settle()

    Commons.Color.foreground = "#FF0000"
    arrivesRed("the count followed the theme")
    Commons.Color.foreground = "#CACCCC"
  }

  function test_the_colour_binding_survives_a_refusal() {
    openPanel()
    suite.panel.decrementSelected() // refused at zero
    settle()

    Commons.Color.foreground = "#FF0000"
    arrivesRed("the count followed the theme after a refusal")
    Commons.Color.foreground = "#CACCCC"
  }

  // ---- The theme crossfade ------------------------------------------------

  function test_the_theme_crossfade_can_be_turned_off() {
    // The panel eases the whole palette across on `omarchy theme set`; a user
    // who wants the old instant switch sets HABITGRID_THEME_TRANSITION=none,
    // which has to reach DesignTokens as a zero duration (a Behavior with
    // duration 0 would still queue a frame, so the flag disables it outright).
    var tokens = createTemporaryObject(
      Qt.createComponent(Qt.resolvedUrl("DesignTokens.qml")), suite)
    verify(tokens !== null, "DesignTokens was created")
    compare(tokens.themeFadeMs, 420, "the crossfade is on by default")

    Quickshell.environment = { "HABITGRID_THEME_TRANSITION": "none" }
    compare(tokens.themeFadeMs, 0, "the override turns the crossfade off")
    Quickshell.environment = ({})
  }

  // The palette the panel draws is a copy of the shell's, refreshed by one
  // handler; if that handler stopped firing, every colour would freeze on the
  // theme that happened to be current when the panel was built.
  function test_the_whole_palette_follows_a_theme_change() {
    var tokens = createTemporaryObject(
      Qt.createComponent(Qt.resolvedUrl("DesignTokens.qml")), suite)
    Quickshell.environment = { "HABITGRID_THEME_TRANSITION": "none" }

    Commons.Color.background = "#FFFFFF"
    compare(tokens.themeBackground, Qt.color("#FFFFFF"),
            "the surface colour followed the theme")
    verify(!tokens.dark, "a white background is read as a light theme")

    Commons.Color.background = "#101315"
    compare(tokens.themeBackground, Qt.color("#101315"))
    Quickshell.environment = ({})
  }

  // ---- Scrollable chip strip ----------------------------------------------

  function chipFlick() { return named("chipFlick") }

  function test_many_habits_scroll_inside_clipped_strip_and_follow_selection() {
    FakeCli.names = [
      "exercise", "hair care", "gaming", "personal coding",
      "wife night", "read books", "manga", "Sleep before 11pm",
      "hydration", "meditation"
    ]
    FakeCli.counts = ({})
    FakeCli.goals = ({})
    for (var i = 0; i < FakeCli.names.length; i++) {
      FakeCli.counts[FakeCli.names[i]] = 0
      FakeCli.goals[FakeCli.names[i]] = 0
    }
    openPanel()

    var flick = chipFlick()
    verify(flick !== null, "chipFlick exists")
    compare(flick.clip, true, "chipFlick clips overflowing chips")
    compare(suite.panel.habits.length, FakeCli.names.length,
            "every habit is rendered in the scrollable strip")
    tryVerify(function () { return flick.contentWidth > flick.width }, 2000,
              "many habits overflow into scrollable contentWidth")
    compare(flick.interactive, true, "horizontal drag/flick is enabled when overflowing")

    // Selecting the last habit auto-scrolls it into view.
    suite.panel.selectHabit(suite.panel.allHabits[FakeCli.names.length - 1])
    tryVerify(function () { return flick.contentX > 0 }, 2000,
              "selecting an off-screen habit scrolled the strip right")
    tryVerify(function () {
      return flick.contentX >= flick.maxContentX - 24
    }, 2000, "the last chip is scrolled into view")

    // Selecting the first habit scrolls back to the start.
    suite.panel.selectHabit(suite.panel.allHabits[0])
    tryVerify(function () { return flick.contentX <= 1 }, 2000,
              "selecting the first habit scrolled back to the left edge")

    // scrollBy clamps cleanly within [0, maxContentX].
    flick.scrollBy(99999)
    tryVerify(function () {
      return Math.abs(flick.contentX - flick.maxContentX) < 1
    }, 2000, "scrollBy clamps at maxContentX")
    flick.scrollBy(-99999)
    tryVerify(function () { return flick.contentX <= 1 }, 2000,
              "scrollBy clamps at 0")

    // Opening the add field narrows chipFlick so chips never collide with the input.
    var fullWidth = flick.width
    suite.panel.beginAdd()
    tryVerify(function () { return flick.width < fullWidth - 100 }, 2000,
              "adding a habit shrinks the chip viewport to make room for the input")
    suite.panel.cancelAdd()
  }

  function test_shift_and_ctrl_arrows_reorder_habits_and_keep_shift_hl_for_years() {
    FakeCli.names = ["water", "exercise", "read"]
    FakeCli.counts = ({ "water": 0, "exercise": 0, "read": 0 })
    FakeCli.goals = ({ "water": 8, "exercise": 1, "read": 1 })
    FakeCli.years = [2025]
    openPanel()

    compare(suite.panel.selectedHabit, "water")
    // Shift+Right shifts "water" past "exercise" optimistically and persists it.
    keyClick(Qt.Key_Right, Qt.ShiftModifier)
    compare(suite.panel.allHabits[0].name, "exercise",
            "Shift+Right moves selected habit right immediately")
    compare(suite.panel.allHabits[1].name, "water")
    compare(suite.panel.selectedHabit, "water", "selection follows the moved habit")
    tryVerify(function () {
      return FakeCli.names[0] === "exercise" && FakeCli.names[1] === "water"
    }, 2000, "Shift+Right persisted the move through habitgrid move")

    // Ctrl+Right shifts "water" to the end.
    keyClick(Qt.Key_Right, Qt.ControlModifier)
    tryVerify(function () {
      return FakeCli.names[2] === "water"
    }, 2000, "Ctrl+Right moves selected habit right")

    // Shift+Left shifts "water" back left.
    keyClick(Qt.Key_Left, Qt.ShiftModifier)
    tryVerify(function () {
      return FakeCli.names[1] === "water" && FakeCli.names[2] === "read"
    }, 2000, "Shift+Left moves selected habit left")

    // Shift+H still steps to the previous year rather than reordering.
    keyClick("H")
    tryVerify(function () { return suite.panel.viewingPast }, 2000,
              "Shift+H still steps the year")
  }
}
