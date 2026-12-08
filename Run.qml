import QtQuick
import Quickshell
import Quickshell.Io

// A process whose result is handed over once, whole: exit code, stdout and
// stderr. Exit and the end of each stream arrive in no set order, so
// `finished` waits for all three.
//
// A run that outlasts `timeout` is killed and finishes with exit code -1 and
// "timed out" on stderr, so one hung `cf` can't wedge whatever waits on it.
// `cf` resolves directory-bound auth profiles and project config from its
// working directory, so every run starts in $HOME, not wherever the shell was
// started.
Process {
  id: run
  signal finished(int exitCode, string out, string err)

  property int timeout: 30000
  // True from start() until `finished` has been emitted.
  readonly property bool busy: _pending > 0

  property int _code: -1
  property int _pending: 0
  property bool _timedOut: false
  property string _out: ""
  property string _err: ""

  workingDirectory: Quickshell.env("HOME") || "/"

  function start(command) {
    if (running || busy) return false
    _code = -1
    _pending = 3
    _timedOut = false
    _out = ""
    _err = ""
    run.command = command
    run.running = true
    run.watchdog.restart()
    return true
  }

  function _emit() {
    run.watchdog.stop()
    run.grace.stop()
    _pending = 0
    if (_timedOut) run.finished(-1, "", "timed out")
    else run.finished(_code, _out, _err)
  }

  function _settle() {
    if (_pending <= 0) return
    _pending--
    if (_pending === 0) _emit()
  }

  stdout: StdioCollector {
    waitForEnd: true
    onStreamFinished: { run._out = String(text || "").slice(0, 4194304); run._settle() }
  }
  stderr: StdioCollector {
    waitForEnd: true
    onStreamFinished: { run._err = String(text || "").slice(0, 8192); run._settle() }
  }
  onExited: function(exitCode) { run._code = exitCode; run._settle() }

  readonly property Timer watchdog: Timer {
    interval: run.timeout
    onTriggered: {
      if (!run.busy) return
      run._timedOut = true
      if (run.running) run.running = false
      run.grace.restart()
    }
  }

  // A killed process normally reports its exit at once; if it doesn't, finish
  // anyway so the caller is never left waiting.
  readonly property Timer grace: Timer {
    interval: 2000
    onTriggered: if (run.busy) run._emit()
  }
}
