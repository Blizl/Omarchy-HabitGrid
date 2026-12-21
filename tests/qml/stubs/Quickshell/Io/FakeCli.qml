pragma Singleton
import QtQuick

// `bin/habitgrid`, in QML, with the file in memory.
//
// It answers the commands the panel runs -- view, increment, decrement, add,
// remove, goal, rename -- with the same contract the real CLI has: `view`
// prints the whole JSON document, `increment` and `decrement` print the count
// they just wrote (bin/habitgrid `run_change`), `add` and `rename` print the
// name that was stored, and a refusal exits non-zero with a reason on stderr.
//
// Every command is recorded, so a test can assert what reached the file as
// well as what the panel drew: "five presses, five writes, none dropped" is
// only meaningful if both halves are checked.
QtObject {
  id: cli

  // How long a "subprocess" takes. 20ms is short enough to wait on and long
  // enough that a burst genuinely queues behind it.
  property int latency: 20

  property string today: "2026-08-24"
  // The chip row, in order. A rename moves a name here rather than adding
  // one, which is what makes "the habit kept its place" observable.
  property var names: ["water", "read"]
  // name -> today's count. Two habits, so a burst can be caught landing on
  // the habit it was typed at rather than the one now on screen.
  property var counts: ({ "water": 0, "read": 0 })
  property var goals: ({ "water": 8, "read": 0 })
  property bool readOnly: false
  // The two optional verbs behind `e`, separately switchable: a backend may
  // implement either, both, or neither, and the panel has to open on whatever
  // it is given.
  property bool canSetGoal: true
  property bool canRename: true
  property bool canReorder: true
  // Finished years, for the past-year view. Empty by default: most tests are
  // about today, and the stepper is not drawn without them.
  property var years: []

  // Every command line the panel ran, oldest first.
  property var calls: []
  // Just the writes, as signed steps.
  property var writes: []
  // Make the next N writes fail, the way a backend refusing one does.
  property int failWrites: 0
  // The same, for the two verbs an edit runs: a refusal is half of what the
  // edit state is for, and the two halves fail independently.
  property int failGoals: 0
  property int failRenames: 0

  function reset() {
    cli.latency = 20
    cli.names = ["water", "read"]
    cli.counts = ({ "water": 0, "read": 0 })
    cli.goals = ({ "water": 8, "read": 0 })
    cli.readOnly = false
    cli.canSetGoal = true
    cli.canRename = true
    cli.canReorder = true
    cli.years = []
    cli.calls = []
    cli.writes = []
    cli.failWrites = 0
    cli.failGoals = 0
    cli.failRenames = 0
  }

  function countOf(name) {
    var value = cli.counts[name]
    return value === undefined ? 0 : value
  }

  function setCount(name, value) {
    var next = {}
    for (var key in cli.counts) next[key] = cli.counts[key]
    next[name] = Math.max(0, value)
    cli.counts = next
  }

  // How many times a habit was written to, in either direction.
  function writeCount() {
    return cli.writes.length
  }

  function commandsFor(verb) {
    var found = []
    for (var i = 0; i < cli.calls.length; i++) {
      if (cli.calls[i].indexOf(" " + verb + " ") >= 0) found.push(cli.calls[i])
    }
    return found
  }

  // The whole of the CLI: a command line in, { code, out, err } out.
  function answer(command) {
    var argv = []
    for (var i = 0; i < command.length; i++) argv.push(String(command[i]))
    cli.calls = cli.calls.concat([argv.join(" ")])

    var verb = argv.length > 1 ? argv[1] : ""
    var name = argv.length > 2 ? argv[2] : ""
    if (verb === "view") return cli.viewAnswer(argv)
    if (verb === "increment" || verb === "decrement") return cli.changeAnswer(argv, verb)
    // The other three verbs the panel can run. They are not what these tests
    // are about, but a change gesture has to behave while one of them is in
    // flight, so they have to answer rather than error.
    if (verb === "add") {
      cli.setCount(name, 0)
      return { "code": 0, "out": name + "\n", "err": "" }
    }
    if (verb === "remove") {
      return { "code": 0, "out": name + "\n", "err": "" }
    }
    if (verb === "goal") {
      if (cli.failGoals > 0) {
        cli.failGoals--
        return { "code": 1, "out": "",
                 "err": "habitgrid: goal must be a positive whole number, like 8" }
      }
      var wanted = argv.length > 3 ? parseInt(argv[3], 10) : 0
      var next = {}
      for (var key in cli.goals) next[key] = cli.goals[key]
      next[name] = isNaN(wanted) ? 0 : wanted
      cli.goals = next
      return { "code": 0, "out": String(next[name]) + "\n", "err": "" }
    }
    if (verb === "rename") return cli.renameAnswer(argv, name)
    if (verb === "move") return cli.moveAnswer(argv, name)
    return { "code": 1, "out": "", "err": "habitgrid: unknown verb " + verb }
  }

  // The habit keeps its count, its goal and its place in the row: only the
  // name moves, which is the whole promise of the verb.
  function renameAnswer(argv, name) {
    if (cli.failRenames > 0) {
      cli.failRenames--
      return { "code": 1, "out": "", "err": "habitgrid: habit 'read' is already defined" }
    }
    var wanted = argv.length > 3 ? argv[3] : ""
    if (cli.names.indexOf(name) < 0) {
      return { "code": 1, "out": "", "err": "habitgrid: no source has a habit called " + name }
    }
    var renamed = []
    for (var i = 0; i < cli.names.length; i++) {
      renamed.push(cli.names[i] === name ? wanted : cli.names[i])
    }
    cli.names = renamed
    cli.counts = cli.movedKey(cli.counts, name, wanted)
    cli.goals = cli.movedKey(cli.goals, name, wanted)
    return { "code": 0, "out": wanted + "\n", "err": "" }
  }

  function moveAnswer(argv, name) {
    var direction = argv.length > 3 ? argv[3] : ""
    var idx = cli.names.indexOf(name)
    if (idx < 0) {
      return { "code": 1, "out": "", "err": "habitgrid: no source has a habit called " + name }
    }
    var target = direction === "left" ? idx - 1 : (direction === "right" ? idx + 1 : -1)
    if (target >= 0 && target < cli.names.length) {
      var next = cli.names.slice()
      var tmp = next[idx]
      next[idx] = next[target]
      next[target] = tmp
      cli.names = next
    }
    return { "code": 0, "out": name + "\n", "err": "" }
  }

  function movedKey(table, from, to) {
    var next = {}
    for (var key in table) next[key === from ? to : key] = table[key]
    return next
  }

  function changeAnswer(argv, verb) {
    var name = argv.length > 2 ? argv[2] : ""
    if (cli.readOnly) {
      return { "code": 1, "out": "", "err": "habitgrid: the source is read-only" }
    }
    if (cli.counts[name] === undefined) {
      return { "code": 1, "out": "", "err": "habitgrid: no such habit " + name }
    }
    if (cli.failWrites > 0) {
      cli.failWrites--
      return { "code": 1, "out": "", "err": "habitgrid: the vault is on fire" }
    }
    var step = verb === "increment" ? 1 : -1
    cli.writes = cli.writes.concat([{ "name": name, "step": step }])
    cli.setCount(name, cli.countOf(name) + step)
    // The authoritative count, on stdout, exactly as run_change prints it.
    return { "code": 0, "out": String(cli.countOf(name)) + "\n", "err": "" }
  }

  function viewAnswer(argv) {
    var wanted = ""
    for (var i = 0; i < argv.length - 1; i++) {
      if (argv[i] === "--habit") wanted = argv[i + 1]
    }
    var names = cli.names
    if (names.indexOf(wanted) < 0) wanted = names[0]

    var habits = []
    for (var h = 0; h < names.length; h++) habits.push(cli.habitFor(names[h]))

    var document = {
      "today": cli.today,
      "selected": wanted,
      "selectedSource": 0,
      "palette": "github",
      "backend": "fake",
      "canAdd": true,
      "canIncrement": !cli.readOnly,
      "error": null,
      "years": cli.years,
      "canSetGoal": cli.canSetGoal,
      "canRename": cli.canRename,
      "canReorder": cli.canReorder,
      "sources": [{ "index": 0, "backend": "fake", "canAdd": true,
                    "canRemove": true, "canSetGoal": cli.canSetGoal,
                    "canRename": cli.canRename,
                    "canReorder": cli.canReorder,
                    "canIncrement": !cli.readOnly }],
      "sync": { "pullIntervalSeconds": 30 },
      "habits": habits,
      "grid": cli.gridFor(wanted)
    }
    return { "code": 0, "out": JSON.stringify(document), "err": "" }
  }

  function habitFor(name) {
    var count = cli.countOf(name)
    var goal = cli.goals[name] === undefined ? 0 : cli.goals[name]
    return {
      "name": name,
      "label": name,
      "source": 0,
      "count": count,
      "goal": goal,
      "level": cli.levelFor(count, goal),
      "streak": count > 0 ? 1 : 0,
      "best": 3,
      "total": 12,
      "activeDays": 6,
      "canIncrement": !cli.readOnly,
      "canRemove": true,
      "canSetGoal": cli.canSetGoal,
      "canRename": cli.canRename,
      "canReorder": cli.canReorder
    }
  }

  // The backend's judgement, mirrored: a goal scales the ramp, a goal-less
  // habit is simply logged or not.
  function levelFor(count, goal) {
    if (count <= 0) return 0
    if (goal > 0) return Math.min(4, Math.ceil(4 * count / goal))
    return Math.min(4, count)
  }

  // 53 columns of 7, today at column 52 row 3, with the four days after it
  // missing the way the real grid leaves the rest of the week undrawn.
  function gridFor(name) {
    var start = new Date(2025, 7, 25)
    var weeks = []
    for (var column = 0; column < 53; column++) {
      var week = []
      for (var row = 0; row < 7; row++) {
        if (column === 52 && row > 3) break
        var day = new Date(start.getTime())
        day.setDate(start.getDate() + column * 7 + row)
        var isToday = column === 52 && row === 3
        var count = isToday ? cli.countOf(name) : 0
        week.push({
          "date": isToday ? cli.today : Qt.formatDate(day, "yyyy-MM-dd"),
          "count": count,
          "level": cli.levelFor(count, cli.goals[name] === undefined ? 0 : cli.goals[name])
        })
      }
      weeks.push(week)
    }
    return {
      "habit": name,
      "weeks": weeks,
      "months": [],
      "todayColumn": 52,
      "todayRow": 3,
      "loggedDays": 12,
      "windowDays": 365
    }
  }
}
