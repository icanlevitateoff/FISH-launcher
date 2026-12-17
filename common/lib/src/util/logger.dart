import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:reboot_common/common.dart';
import 'package:path/path.dart' as path;

final File launcherLogFile = _createLoggingFile();
final bool _isMainIsolate = Isolate.current.debugName == "main";
bool enableLoggingToConsole = true;

File _createLoggingFile() {
  final file = File(path.join(installationDirectory.path, "launcher.log"));
  file.parent.createSync(recursive: true);
  // Only the main isolate starts a new log: helper isolates (Isolate.run, compute)
  // get their own copy of this global and must append to the same file
  if(_isMainIsolate && file.existsSync()) {
    file.deleteSync();
  }
  if(!file.existsSync()) {
    file.createSync();
  }
  return file;
}

// Lines are buffered and written in batches: the game can print tens of
// thousands of lines a minute, and opening the file once per line made the
// log fall minutes behind
final StringBuffer _pending = StringBuffer();
Timer? _flushTimer;

void log(String message) {
  try {
    if(enableLoggingToConsole) {
      print(message);
    }

    final now = DateTime.now();
    final time = "${_two(now.hour)}:${_two(now.minute)}:${_two(now.second)}.${now.millisecond.toString().padLeft(3, "0")}";
    _pending.write("$time $message\n");
    if(_isMainIsolate) {
      _flushTimer ??= Timer(const Duration(milliseconds: 200), flushLog);
    }else {
      // Helper isolates can end before a timer fires
      flushLog();
    }
  }catch(error) {
    print("[LOGGER_ERROR] An error occurred while logging: $error");
  }
}

/// Writes the buffered lines to [launcherLogFile]
void flushLog() {
  _flushTimer?.cancel();
  _flushTimer = null;
  if(_pending.isEmpty) {
    return;
  }

  final text = _pending.toString();
  _pending.clear();
  try {
    final file = launcherLogFile.openSync(mode: FileMode.append);
    try {
      file.writeStringSync(text);
    } finally {
      file.closeSync();
    }
  }catch(error) {
    print("[LOGGER_ERROR] An error occurred while writing the log: $error");
  }
}

String _two(int value) => value.toString().padLeft(2, "0");
