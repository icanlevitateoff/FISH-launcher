import 'dart:io';

import 'package:reboot_common/src/util/logger.dart';

/// Kills every process (except the launcher itself) that owns a TCP listener
/// or a UDP socket bound to [port], by matching socket inodes from /proc/net
/// against /proc/<pid>/fd. Works for Wine processes too, since Wine sockets
/// are host sockets.
bool killLinuxProcessByPort(int port) {
  final inodes = <String>{};
  for (final table in const ["tcp", "tcp6", "udp", "udp6"]) {
    final file = File("/proc/net/$table");
    List<String> lines;
    try {
      lines = file.readAsLinesSync();
    } catch (_) {
      continue;
    }

    final tcp = table.startsWith("tcp");
    for (final line in lines.skip(1)) {
      final columns = line.trim().split(RegExp(r"\s+"));
      if (columns.length < 10) {
        continue;
      }

      final localAddress = columns[1];
      final separator = localAddress.lastIndexOf(":");
      if (separator == -1) {
        continue;
      }

      final localPort = int.tryParse(localAddress.substring(separator + 1), radix: 16);
      if (localPort != port) {
        continue;
      }

      // 0A = TCP_LISTEN
      if (tcp && columns[3] != "0A") {
        continue;
      }

      final inode = columns[9];
      if (inode != "0") {
        inodes.add(inode);
      }
    }
  }

  if (inodes.isEmpty) {
    return false;
  }

  final targets = inodes.map((inode) => "socket:[$inode]").toSet();
  var killed = false;
  Iterable<FileSystemEntity> processes;
  try {
    processes = Directory("/proc").listSync(followLinks: false);
  } catch (_) {
    return false;
  }

  for (final entry in processes) {
    final pid = int.tryParse(entry.uri.pathSegments.where((segment) => segment.isNotEmpty).last);
    if (pid == null || pid == _selfPid) {
      continue;
    }

    try {
      for (final fd in Directory("${entry.path}/fd").listSync(followLinks: false)) {
        String target;
        try {
          target = Link(fd.path).targetSync();
        } catch (_) {
          continue;
        }

        if (targets.contains(target)) {
          log("[PROCESS] Killing pid $pid, which owns port $port");
          killed = Process.killPid(pid, ProcessSignal.sigkill) || killed;
          break;
        }
      }
    } catch (_) {
      // Not our process, or it exited in the meantime
    }
  }

  return killed;
}

final int _selfPid = pid;

/// Kills every process left over in the launcher's Proton prefix
/// ([prefixPath], matched through WINEPREFIX in /proc/<pid>/environ), such as
/// FortniteLauncher, EAC or a wineserver from an earlier session. While any of
/// them lives, a new umu-run joins their old Steam Linux Runtime container, and
/// after a system upgrade that container can point at deleted libraries (for
/// example libvulkan.so.1), which makes every game crash during D3D12 startup.
/// Returns how many processes were killed.
int killStaleProtonPrefixProcesses(String prefixPath) {
  final marker = "WINEPREFIX=${prefixPath.endsWith("/") ? prefixPath.substring(0, prefixPath.length - 1) : prefixPath}";
  Iterable<FileSystemEntity> processes;
  try {
    processes = Directory("/proc").listSync(followLinks: false);
  } catch (_) {
    return 0;
  }

  var killed = 0;
  for (final entry in processes) {
    final pid = int.tryParse(entry.uri.pathSegments.where((segment) => segment.isNotEmpty).last);
    if (pid == null || pid == _selfPid) {
      continue;
    }

    List<int> environ;
    try {
      environ = File("${entry.path}/environ").readAsBytesSync();
    } catch (_) {
      continue; // Not our process, or it exited in the meantime
    }

    final variables = String.fromCharCodes(environ).split("\u0000");
    if (!variables.any((variable) => variable == marker || variable == "$marker/")) {
      continue;
    }

    String name;
    try {
      name = File("${entry.path}/comm").readAsStringSync().trim();
    } catch (_) {
      name = "?";
    }

    log("[PROTON] Killing leftover process $pid ($name) from an earlier Proton session");
    if (Process.killPid(pid, ProcessSignal.sigkill)) {
      killed++;
    }
  }

  return killed;
}
