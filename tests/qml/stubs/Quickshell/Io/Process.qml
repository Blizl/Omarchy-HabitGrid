import QtQuick

// Stands in for Quickshell.Io's Process. Nothing is spawned: the command is
// handed to FakeCli, which answers it after FakeCli.latency milliseconds --
// long enough to be a round trip the panel has to stay responsive across,
// short enough for a test to wait on.
//
// `running` is cleared before `exited` is emitted, exactly as the real Process
// does it, because the panel's handler pumps the next queued write from inside
// that handler and would otherwise find the process still busy.
QtObject {
  id: process

  property bool running: false
  property var command: []
  property var stdout: null
  property var stderr: null

  signal exited(int exitCode)

  onRunningChanged: {
    if (process.running) timer.restart()
  }

  property Timer timer: Timer {
    interval: FakeCli.latency
    onTriggered: {
      var answer = FakeCli.answer(process.command)
      if (process.stdout) process.stdout.text = answer.out
      if (process.stderr) process.stderr.text = answer.err
      process.running = false
      process.exited(answer.code)
    }
  }
}
