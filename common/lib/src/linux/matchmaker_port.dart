import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:reboot_common/common.dart';

const String _kSysctlKey = "net.ipv4.ip_unprivileged_port_start";
const String _kSysctlFile = "/etc/sysctl.d/60-fish-launcher.conf";

enum MatchmakerPortService { systemd, openrc }

/// Ports below net.ipv4.ip_unprivileged_port_start (1024 by default) are
/// reserved for root, so the embedded backend can't open the XMPP and
/// matchmaker port 80 on most distributions.
/// Returns false only when binding is refused: a port held by another
/// process (like a backend that's already running) is not our problem.
Future<bool> canListenOnXmppPort(int port) async {
  try {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await socket.close();
    return true;
  } on SocketException catch(error) {
    final code = error.osError?.errorCode;
    return code != 13 && code != 1; // EACCES, EPERM
  }
}

List<MatchmakerPortService> get availableMatchmakerPortServices {
  final systemd = Directory("/run/systemd/system").existsSync();
  final openrc = Directory("/run/openrc").existsSync();
  if(!systemd && !openrc) {
    return MatchmakerPortService.values;
  }

  return [
    if(systemd) MatchmakerPortService.systemd,
    if(openrc) MatchmakerPortService.openrc
  ];
}

/// Writes a sysctl.d drop-in that lets users bind [port] and above, applied
/// on boot by systemd-sysctl or OpenRC's sysctl service, and applies it now.
/// Runs through pkexec, so the desktop's polkit agent asks for the password.
Future<void> installUnprivilegedPortService(MatchmakerPortService service, int port) async {
  final script = StringBuffer()
    ..write("printf '%s=%s\\n' $_kSysctlKey $port > $_kSysctlFile")
    ..write(" && sysctl -q -w $_kSysctlKey=$port");
  if(service == MatchmakerPortService.openrc) {
    script.write(" && { rc-update show boot | grep -qw sysctl || rc-update add sysctl boot; }");
  }

  log("[LINUX] Installing $_kSysctlFile ($service, port $port)");
  final result = await Process.run("pkexec", ["sh", "-c", script.toString()]);
  if(result.exitCode != 0) {
    throw "pkexec exited with ${result.exitCode}: ${result.stderr}".trim();
  }
}

/// The XMPP and matchmaker port is hardcoded in the sources nexe embedded
/// in lawinserver.exe: rewrites both places in the backend copy, keeping
/// every length so the embedded bundle stays valid.
Future<void> setEmbeddedXmppPort(File executable, int port) async {
  final path = executable.path;
  final changed = await Isolate.run(() => _patchXmppPort(path, port));
  if(changed) {
    log("[BACKEND] Set the XMPP and matchmaker port to $port");
  }
}

/// lawinserver's session response takes buildUniqueId from a cookie set by the
/// ticket request, but newer clients (26.30) don't send cookies, so it answers
/// "0" and the client rejects the session (FindSessionFailure). Rewrites the
/// embedded sources (same lengths) to remember the bucket's net CL instead.
/// Fixed in auth_backend/structure/matchmaking.js too, for rebuilt executables.
Future<void> fixEmbeddedSessionBuildId(File executable) async {
  final path = executable.path;
  final changed = await Isolate.run(() => _patchSessionBuildId(path));
  if(changed) {
    log("[BACKEND] Patched the session buildUniqueId in ${executable.path}");
  }
}

bool _patchSessionBuildId(String path) {
  final file = File(path);
  final bytes = file.readAsBytesSync();
  const patches = {
    'res.cookie("currentbuildUniqueId", req.query.bucketId.split(":")[0]);': 'res.cookie("c",global.B=req.query.bucketId.split(":")[0]);',
    'req.cookies.currentbuildUniqueId || "0"': 'global.B||"0"'
  };
  var changed = false;
  for(final entry in patches.entries) {
    final source = ascii.encode(entry.key);
    final index = _indexOf(bytes, source, 0);
    if(index == -1) {
      continue; // Already patched, or a backend that doesn't need it
    }

    changed |= _write(bytes, index, entry.value.padRight(source.length));
  }
  if(changed) {
    file.writeAsBytesSync(bytes, flush: true);
  }
  return changed;
}

/// lawinserver's session response sends BEACONPORT 15009, where nothing
/// listens: 26.30 clients connect their content and party beacons there before
/// traveling and fail with FailedToConnectToContentBeacon. The game server's
/// beacons share its game port, so point it there (same length, space padded).
/// Fixed in auth_backend and FishMP's LawinServer too, for rebuilt executables.
Future<void> fixEmbeddedBeaconPort(File executable, int gamePort) async {
  final path = executable.path;
  final changed = await Isolate.run(() => _patchBeaconPort(path, gamePort));
  if(changed) {
    log("[BACKEND] Set the session beacon port to $gamePort");
  }
}

bool _patchBeaconPort(String path, int gamePort) {
  if(gamePort < 1 || gamePort > 65535) {
    return false;
  }

  final file = File(path);
  final bytes = file.readAsBytesSync();
  final source = ascii.encode('"BEACONPORT_i": 15009');
  final index = _indexOf(bytes, source, 0);
  if(index == -1) {
    return false; // Already patched, or a backend that doesn't need it
  }

  final changed = _write(bytes, index, '"BEACONPORT_i": $gamePort'.padRight(source.length));
  if(changed) {
    file.writeAsBytesSync(bytes, flush: true);
  }
  return changed;
}

/// The game server port from the backend's Config/config.ini [GameServer] port
Future<int> readConfigGameServerPort(File configFile) async {
  const fallback = 7777;
  if(!await configFile.exists()) {
    return fallback;
  }

  var inSection = false;
  for(final line in await configFile.readAsLines()) {
    final trimmed = line.trim();
    if(trimmed.startsWith("[")) {
      inSection = trimmed == "[GameServer]";
    }else if(inSection && trimmed.startsWith("port=")) {
      return int.tryParse(trimmed.substring(5).trim()) ?? fallback;
    }
  }
  return fallback;
}

/// Whether [executable] is the old nexe-built LawinServer (sources embedded,
/// port hardcoded) rather than FishMP's LawinServer (sources next to it)
Future<bool> isLegacyLawinserver(File executable) async =>
    !await File(path.join(executable.parent.path, "src", "xmpp", "xmpp.js")).exists();

/// FishMP's LawinServer reads the XMPP/matchmaker port from Config/config.ini [XMPP] port
Future<void> setConfigXmppPort(File configFile, int port) async {
  if(!await configFile.exists()) {
    return;
  }

  final lines = (await configFile.readAsString()).split(RegExp(r'\r?\n'));
  final section = lines.indexWhere((line) => line.trim() == "[XMPP]");
  if(section == -1) {
    lines.addAll(["", "[XMPP]", "port=$port"]);
  }else {
    var end = lines.indexWhere((line) => line.trim().startsWith("["), section + 1);
    if(end == -1) {
      end = lines.length;
    }

    final existing = lines.indexWhere((line) => line.trim().startsWith("port="), section + 1);
    if(existing != -1 && existing < end) {
      if(lines[existing].trim() == "port=$port") {
        return;
      }
      lines[existing] = "port=$port";
    }else {
      lines.insert(section + 1, "port=$port");
    }
  }

  await configFile.writeAsString(lines.join("\n"), flush: true);
  log("[BACKEND] Set the XMPP port in ${configFile.path} to $port");
}

/// The cloudstorage DefaultEngine.ini tells the game which port XMPP is on:
/// keep it in sync with the port the backend listens on.
Future<void> setCloudStorageXmppPort(File engineIni, int port) async {
  if(!await engineIni.exists()) {
    return;
  }

  var content = await engineIni.readAsString();
  if(!content.contains("net.AllowEncryption")) {
    // Older copies of the backend miss this: without it, newer clients get kicked in-game
    content += "\n\n[ConsoleVariables]\nnet.AllowEncryption=0\n";
    await engineIni.writeAsString(content, flush: true);
    log("[BACKEND] Added net.AllowEncryption=0 to ${engineIni.path}");
  }
  final updated = content.replaceAllMapped(RegExp(r'^(\s*ServerPort\s*=\s*)\d+', multiLine: true), (match) => "${match[1]}$port");
  if(updated != content) {
    await engineIni.writeAsString(updated, flush: true);
    log("[BACKEND] Set the XMPP port in ${engineIni.path} to $port");
  }
}

bool _patchXmppPort(String path, int port) {
  final file = File(path);
  final bytes = file.readAsBytesSync();

  final wss = _indexOf(bytes, ascii.encode("\r\n\r\nconst wss = new WebSocket({ port: port }"), 0);
  const listenLength = 16; // "const port = 80;"
  if(wss < listenLength || !_startsWith(bytes, wss - listenLength, ascii.encode("const port"))) {
    throw "Cannot find the XMPP port in $path";
  }
  var listen = "const port=$port;";
  if(listen.length > listenLength) {
    listen = listen.substring(0, listen.length - 1); // the newline after it ends the statement
  }

  final serviceUrl = _indexOf(bytes, ascii.encode('"serviceUrl":'), 0);
  final ticketType = serviceUrl == -1 ? -1 : _indexOf(bytes, ascii.encode('"ticketType"'), serviceUrl);
  final url = '"serviceUrl":"ws://127.0.0.1:$port",\r\n';
  if(ticketType == -1 || ticketType - serviceUrl < url.length || ticketType - serviceUrl > 128) {
    throw "Cannot find the matchmaker url in $path";
  }

  final changedListen = _write(bytes, wss - listenLength, listen.padRight(listenLength));
  final changedUrl = _write(bytes, serviceUrl, url.padRight(ticketType - serviceUrl));
  if(!changedListen && !changedUrl) {
    return false;
  }

  file.writeAsBytesSync(bytes, flush: true);
  return true;
}

bool _write(Uint8List bytes, int offset, String value) {
  final encoded = ascii.encode(value);
  if(_startsWith(bytes, offset, encoded)) {
    return false;
  }

  bytes.setRange(offset, offset + encoded.length, encoded);
  return true;
}

bool _startsWith(Uint8List bytes, int offset, List<int> prefix) {
  if(offset < 0 || offset + prefix.length > bytes.length) {
    return false;
  }

  for(var i = 0; i < prefix.length; i++) {
    if(bytes[offset + i] != prefix[i]) {
      return false;
    }
  }
  return true;
}

int _indexOf(Uint8List bytes, List<int> needle, int start) {
  final first = needle[0];
  final last = bytes.length - needle.length;
  for(var i = start; i <= last; i++) {
    if(bytes[i] == first && _startsWith(bytes, i, needle)) {
      return i;
    }
  }
  return -1;
}
