import QtQuick
import Quickshell.Io

// A process whose result is handed over once, whole: exit code, stdout and
// stderr. Exit and the end of each stream arrive in no set order, so
// `finished` waits for all three.
Process {
  id: run
  signal finished(int exitCode, string out, string err)

  property int _code: -1
  property int _pending: 0
  property string _out: ""
  property string _err: ""

  function start(command) {
    if (running) return false
    _code = -1
    _pending = 3
    _out = ""
    _err = ""
    run.command = command
    run.running = true
    return true
  }

  function _settle() {
    _pending--
    if (_pending === 0) run.finished(_code, _out, _err)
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
}
