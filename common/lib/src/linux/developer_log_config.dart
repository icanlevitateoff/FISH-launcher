import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:reboot_common/src/linux/proton.dart';
import 'package:reboot_common/src/util/logger.dart';

/// Log verbosity a client gets in Developer mode. Shipping clients (26.30)
/// drop -LogCmds and -ini, so it goes into the user Engine.ini in the prefix.
const Map<String, String> kDeveloperLogCategories = {
  "LogFort": "Verbose",
  "LogFortPlayerRegistration": "VeryVerbose",
  "LogProfileSys": "Verbose",
};

const String _kSection = "[Core.Log]";

File get developerLogConfigFile => File(path.join(
    ProtonSettings.prefixDirectory.path,
    "drive_c", "users", "steamuser", "AppData", "Local",
    "FortniteGame", "Saved", "Config", "WindowsClient", "Engine.ini"
));

/// Adds [kDeveloperLogCategories] to [Core.Log] when [enabled], otherwise
/// removes them again (and the section, if nothing else is left in it).
/// Every other line of the file is kept.
Future<void> syncDeveloperLogConfig(bool enabled, {File? file}) async {
  final target = file ?? developerLogConfigFile;
  final exists = await target.exists();
  if(!exists && !enabled) {
    return;
  }

  final original = exists ? await target.readAsString() : "";
  final updated = updateDeveloperLogConfig(original, enabled);
  if(updated == original) {
    return;
  }

  await target.parent.create(recursive: true);
  await target.writeAsString(updated, flush: true);
  log("[PROTON] ${enabled ? "Enabled" : "Disabled"} developer log categories in ${target.path}");
}

String updateDeveloperLogConfig(String content, bool enabled) {
  final newline = content.contains("\r\n") ? "\r\n" : "\n";
  final lines = content.isEmpty ? <String>[] : content.split(RegExp(r'\r?\n'));
  if(lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }

  final ours = kDeveloperLogCategories.keys.map((key) => key.toLowerCase()).toSet();
  bool isOurs(String line) {
    final separator = line.indexOf("=");
    return separator != -1 && ours.contains(line.substring(0, separator).trim().toLowerCase());
  }

  final result = <String>[];
  var index = 0;
  var found = false;
  while(index < lines.length) {
    final line = lines[index];
    if(line.trim().toLowerCase() != _kSection.toLowerCase()) {
      result.add(line);
      index++;
      continue;
    }

    var end = index + 1;
    while(end < lines.length && !lines[end].trim().startsWith("[")) {
      end++;
    }

    final kept = lines.sublist(index + 1, end).where((entry) => !isOurs(entry)).toList();
    while(kept.isNotEmpty && kept.last.trim().isEmpty) {
      kept.removeLast();
    }

    if(enabled && !found) {
      result.add(line);
      result.addAll(kept);
      result.addAll(kDeveloperLogCategories.entries.map((entry) => "${entry.key}=${entry.value}"));
      if(end < lines.length) {
        result.add("");
      }
    }else if(kept.any((entry) => entry.trim().isNotEmpty)) {
      result.add(line);
      result.addAll(kept);
      if(end < lines.length) {
        result.add("");
      }
    }

    found = true;
    index = end;
  }

  if(enabled && !found) {
    if(result.isNotEmpty && result.last.trim().isNotEmpty) {
      result.add("");
    }
    result.add(_kSection);
    result.addAll(kDeveloperLogCategories.entries.map((entry) => "${entry.key}=${entry.value}"));
  }

  while(result.isNotEmpty && result.last.trim().isEmpty) {
    result.removeLast();
  }

  return result.isEmpty ? "" : result.join(newline) + newline;
}
