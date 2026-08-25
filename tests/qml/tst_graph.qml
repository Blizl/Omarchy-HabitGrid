import QtQuick
import QtTest
import Quickshell.Io

// The cell channel of the change gesture: ContributionGraph's pulse ghost
// (docs/design/desktop-feedback-spec.md §5.2). Behaviour, not pixels -- the
// scale the ghost reaches, when it reaches it, and what it does when a second
// press lands mid-flight.
TestCase {
  id: suite
  name: "Pulse"
  when: windowShown
  width: 900
  height: 300
  visible: true

  // DesignTokens at scale 1, quoted rather than imported: a test that reads
  // the same expression the code does cannot catch the code changing.
  readonly property int cell: 11
  readonly property int pitch: 14
  readonly property real swell: 1.45
  readonly property real dip: 1.0 / 1.45

  ContributionGraph {
    id: graph
    model: FakeCli.gridFor("water")
    habitName: "water"
    todayDate: FakeCli.today
    availableWidth: 808
  }

  // The ghost carries no id the outside can reach; it is the only object in
  // the graph with a `todayCell`.
  function findWith(node, property) {
    if (!node) return null
    if (node[property] !== undefined) return node
    var kids = node.children
    for (var i = 0; kids && i < kids.length; i++) {
      var hit = findWith(kids[i], property)
      if (hit) return hit
    }
    return null
  }

  function ghost() {
    return findWith(graph, "todayCell")
  }

  // Walk the gesture, reporting the extreme scale and roughly when it happened.
  function sample(steps, every) {
    var high = 0
    var low = 99
    var highAt = -1
    var lowAt = -1
    for (var i = 1; i <= steps; i++) {
      wait(every)
      var scale = ghost().scale
      if (scale > high) {
        high = scale
        highAt = i * every
      }
      if (scale < low) {
        low = scale
        lowAt = i * every
      }
    }
    return { "high": high, "low": low, "highAt": highAt, "lowAt": lowAt }
  }

  function init() {
    graph.model = FakeCli.gridFor("water")
    graph.availableWidth = 808
    graph.pulseToday(1)
    graph.pulseToday(-1)
    wait(300) // let anything from the previous test settle
  }

  function test_the_ghost_stands_exactly_on_todays_cell() {
    var stand = ghost()
    verify(stand !== null, "the graph has a pulse ghost")
    compare(stand.x, (52 - graph.firstWeek) * suite.pitch)
    compare(stand.y, 3 * suite.pitch)
    compare(stand.width, suite.cell)
    compare(stand.height, suite.cell)
  }

  function test_nothing_is_drawn_between_gestures() {
    compare(ghost().visible, false)
    compare(ghost().scale, 1.0)
  }

  function test_the_ghost_sits_above_the_keyboard_cursors_ring() {
    // At full swell an 11px square reaches 16px and overlaps its 3px gaps, so
    // it has to be painted over its neighbours and over the ring.
    compare(ghost().z, 2)
  }

  function test_an_increment_swells_the_cell() {
    graph.pulseToday(1)
    compare(ghost().visible, true)
    var walk = sample(14, 20)
    verify(walk.high > 1.40 && walk.high <= suite.swell,
           "peaked at " + walk.high + ", wanted ~" + suite.swell)
    verify(walk.highAt >= 60 && walk.highAt <= 160,
           "peaked at ~" + walk.highAt + "ms, wanted ~100ms")
    compare(ghost().scale, 1.0)
    compare(ghost().visible, false)
  }

  function test_a_decrement_dips_the_cell() {
    graph.pulseToday(-1)
    compare(ghost().visible, true)
    var walk = sample(14, 20)
    verify(walk.low < 0.72 && walk.low >= suite.dip,
           "bottomed at " + walk.low + ", wanted ~" + suite.dip)
    verify(walk.lowAt >= 60 && walk.lowAt <= 160,
           "bottomed at ~" + walk.lowAt + "ms, wanted ~100ms")
    compare(ghost().scale, 1.0)
    compare(ghost().visible, false)
  }

  function test_a_dip_travels_as_far_as_a_swell() {
    // Which is what defining the dip as the reciprocal buys: the two are the
    // same multiplicative distance from rest, in opposite directions.
    fuzzyCompare(suite.swell * suite.dip, 1.0, 0.0001)
  }

  function test_a_press_mid_flight_never_makes_the_ghost_jump() {
    graph.pulseToday(1)
    wait(60)
    var before = ghost().scale
    verify(before > 1.0, "the swell is under way")
    graph.pulseToday(-1)
    // The scale animations carry only a `to:`, so the reversal picks up
    // exactly where the swell had got to instead of snapping back to rest.
    fuzzyCompare(ghost().scale, before, 0.001)
    wait(16)
    verify(ghost().scale < before, "and heads for the dip from there")
    wait(300)
    compare(ghost().scale, 1.0)
    compare(ghost().visible, false)
  }

  function test_a_past_year_has_no_today_to_pulse() {
    var past = FakeCli.gridFor("water")
    past.todayColumn = -1
    past.todayRow = -1
    graph.model = past
    graph.pulseToday(1)
    compare(ghost().visible, false)
    compare(ghost().scale, 1.0)
    compare(FakeCli.calls.length, 0, "and nothing was written")
  }

  function test_the_registration_tick_stands_on_its_own() {
    // The ghost subsumes it while a gesture runs, but it is the contract and
    // the cell's cue if the pulse is ever suppressed, so it stays callable.
    compare(graph.flashIndex, -1)
    graph.flashToday()
    compare(graph.flashIndex, 52 * 7 + 3)
    compare(ghost().visible, false, "a tick is not a pulse")
    wait(200)
    compare(graph.flashIndex, -1)
  }

  function test_the_ghost_follows_a_grid_that_dropped_weeks() {
    // A narrow panel drops whole weeks off the left; the ghost is positioned
    // in model coordinates, so it still lands on today.
    graph.availableWidth = 500
    verify(graph.firstWeek > 0, "weeks were dropped")
    graph.pulseToday(1)
    wait(40)
    compare(ghost().x, (52 - graph.firstWeek) * suite.pitch)
    verify(ghost().visible)
    wait(300)
  }
}
