import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as path;
import 'package:reboot_common/src/linux/linux_os.dart';
import 'package:reboot_common/src/util/logger.dart';
import 'package:reboot_common/src/util/os.dart';
import 'package:synchronized/synchronized.dart';

/// Value of PROTONPATH that makes umu download and use the latest GE-Proton
const String kDefaultProtonPath = "GE-Proton";
const String kDefaultUmuRun = "umu-run";
const String kDefaultUmuGameId = "umu-default";
const String kBrokerExecutable = "reboot-broker.exe";

/// WINEDEBUG channels used in developer mode: DLL loads, exceptions, process
/// creation and every error message, without the noisy fixme channel
const String kDeveloperWineDebug = "+loaddll,+seh,+process,err+all,fixme-all";

/// How Windows executables are run on Linux.
///
/// Every Windows process goes through umu-launcher, which runs GE-Proton inside
/// the Steam Linux Runtime (sniper) container, the same way Steam does.
class ProtonSettings {
  ProtonSettings._();

  /// The umu-run executable (name on PATH or absolute path)
  static String umuRun = kDefaultUmuRun;

  /// PROTONPATH: "GE-Proton" (latest, downloaded by umu) or the path of a GE-Proton build
  static String protonPath = kDefaultProtonPath;

  /// WINEPREFIX; empty means <data dir>/prefix
  static String prefixPath = "";

  /// GAMEID passed to umu (used for protonfixes lookups)
  static String gameId = kDefaultUmuGameId;

  /// Verbose logging for umu, Proton, Wine, the broker and the launcher
  static bool developerMode = false;

  /// Extra environment variables for the Proton container (e.g. DXVK_HUD=1)
  static Map<String, String> extraEnvironment = {};

  static Directory get prefixDirectory => Directory(prefixPath.trim().isNotEmpty
      ? prefixPath.trim()
      : path.join(linuxDataDirectory.path, "prefix"));

  static Directory get logsDirectory => Directory(path.join(linuxDataDirectory.path, "logs"));

  /// Parses "KEY=VALUE KEY2=VALUE2" (whitespace separated)
  static Map<String, String> parseEnvironment(String text) {
    final result = <String, String>{};
    for (final entry in text.split(RegExp(r"\s+"))) {
      final separator = entry.indexOf("=");
      if (separator <= 0) {
        continue;
      }

      result[entry.substring(0, separator)] = entry.substring(separator + 1);
    }
    return result;
  }
}

class ProtonException implements Exception {
  final String message;

  const ProtonException(this.message);

  @override
  String toString() => message;
}

/// Converts a Linux path to the path Wine sees through the Z: drive
String toWindowsPath(String linuxPath) => "Z:${path.absolute(linuxPath).replaceAll("/", "\\")}";

/// Builds a Windows command line, quoting like the MSVC runtime expects
String buildWindowsCommandLine(String executable, List<String> args) =>
    [executable, ...args].map(_quoteWindowsArgument).join(" ");

final RegExp _unrealQuotedArgument = RegExp(r'^-[^\s"=]+="[^"]*"$');

String _quoteWindowsArgument(String argument) {
  if (argument.isNotEmpty && !argument.contains(RegExp(r'[\s"]'))) {
    return argument;
  }

  // Unreal reads -Key="a b" from the raw command line and needs the quotes
  // right after the "=", so keep an already quoted value as it is (MSVC sees
  // the same single argument)
  if (_unrealQuotedArgument.hasMatch(argument)) {
    return argument;
  }

  final buffer = StringBuffer('"');
  var backslashes = 0;
  for (final rune in argument.runes) {
    final char = String.fromCharCode(rune);
    if (char == "\\") {
      backslashes++;
      continue;
    }

    if (char == '"') {
      buffer.write("\\" * (backslashes * 2 + 1));
      buffer.write('"');
    } else {
      buffer.write("\\" * backslashes);
      buffer.write(char);
    }
    backslashes = 0;
  }
  buffer.write("\\" * (backslashes * 2));
  buffer.write('"');
  return buffer.toString();
}

String _escapeField(String value) => value
    .replaceAll("\\", "\\\\")
    .replaceAll("\t", "\\t")
    .replaceAll("\n", "\\n")
    .replaceAll("\r", "");

String _unescapeField(String value) {
  if (!value.contains("\\")) {
    return value;
  }

  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final char = value[i];
    if (char == "\\" && i + 1 < value.length) {
      final next = value[++i];
      buffer.write(next == "t" ? "\t" : next == "n" ? "\n" : next);
    } else {
      buffer.write(char);
    }
  }
  return buffer.toString();
}

/// The single reboot-broker.exe that runs inside the Proton prefix.
///
/// The launcher talks to it over a loopback TCP socket: it starts processes,
/// relays their output, injects DLLs and suspends, resumes or kills processes.
/// Since every Windows process is a child of the broker, they all share one
/// container and one wineserver.
class ProtonBroker {
  static final ProtonBroker instance = ProtonBroker._();

  ProtonBroker._();

  final Lock _startLock = Lock();
  final Map<String, ProtonProcess> _processes = {};
  final Map<String, Completer<List<String>>> _pending = {};
  final Set<String> _mounts = {};
  Process? _umu;
  ServerSocket? _server;
  Socket? _socket;
  bool _connected = false;
  String? _startedWith;

  String _settingsFingerprint() => [
    ProtonSettings.umuRun,
    ProtonSettings.protonPath,
    ProtonSettings.prefixPath,
    ProtonSettings.gameId,
    ProtonSettings.developerMode,
    ProtonSettings.extraEnvironment
  ].join("|");

  bool get running => _connected;

  /// The bundled broker; REBOOT_BROKER overrides it (useful when developing the broker)
  File get brokerExecutable => File(Platform.environment["REBOOT_BROKER"] ?? path.join(assetsDirectory.path, "build", kBrokerExecutable));

  /// Starts the broker if needed. [mounts] are host directories the Windows
  /// processes need: the Steam Linux Runtime only exposes $HOME and a few
  /// other paths by default, so anything else is passed to pressure-vessel.
  Future<void> ensureStarted({Iterable<String> mounts = const []}) => _startLock.synchronized(() async {
    final missingMounts = mounts
        .map((mount) => path.normalize(path.absolute(mount)))
        .where((mount) => !_isMounted(mount))
        .toSet();
    if (_connected && _processes.isEmpty && _startedWith != _settingsFingerprint()) {
      log("[PROTON] Proton settings changed: restarting the idle broker");
      await _stop();
    }

    if (_connected) {
      if (missingMounts.isEmpty) {
        return;
      }

      if (_processes.isNotEmpty) {
        log("[PROTON] Cannot expose $missingMounts to the running container: ${_processes.length} process(es) still running. Restart them if they can't see their files.");
        return;
      }

      log("[PROTON] Restarting the broker to expose $missingMounts");
      await _stop();
    }

    _mounts.addAll(missingMounts);
    await _start();
  });

  bool _isMounted(String directory) {
    final home = Platform.environment["HOME"];
    if (home != null && path.isWithin(home, directory)) {
      return true;
    }

    return _mounts.any((mount) => mount == directory || path.isWithin(mount, directory));
  }

  Future<String> _resolveUmuRun() async {
    final configured = ProtonSettings.umuRun.trim().isEmpty ? kDefaultUmuRun : ProtonSettings.umuRun.trim();
    if (configured.contains("/")) {
      if (await File(configured).exists()) {
        return configured;
      }

      throw ProtonException("umu-run was not found at $configured. Install umu-launcher (sudo pacman -S umu-launcher) or fix the path in Settings > Linux.");
    }

    final result = await Process.run("which", [configured]);
    if (result.exitCode == 0) {
      return (result.stdout as String).trim();
    }

    throw ProtonException("$configured is not installed. Install umu-launcher (sudo pacman -S umu-launcher), which runs GE-Proton in the Steam Linux Runtime.");
  }

  Future<void> _start() async {
    _startedWith = _settingsFingerprint();
    final umuRun = await _resolveUmuRun();
    final broker = brokerExecutable;
    if (!await broker.exists()) {
      throw ProtonException("Missing ${broker.path}: the launcher was built without the Proton broker.");
    }

    final prefix = ProtonSettings.prefixDirectory;
    await prefix.parent.create(recursive: true);
    // Nothing of ours runs in the prefix while the broker is down: anything
    // there is left over and would make umu reuse its stale container
    final stale = killStaleProtonPrefixProcesses(path.normalize(path.absolute(prefix.path)));
    if (stale > 0) {
      log("[PROTON] Killed $stale leftover process(es) so the broker gets a fresh container");
      await Future.delayed(const Duration(seconds: 1));
    }
    final logs = ProtonSettings.logsDirectory;
    await logs.create(recursive: true);

    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    final random = Random.secure();
    final token = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, "0")).join();
    final developer = ProtonSettings.developerMode;
    final mounts = {..._mounts, linuxDataDirectory.path};
    final environment = <String, String>{
      "WINEPREFIX": prefix.path,
      "GAMEID": ProtonSettings.gameId.trim().isEmpty ? kDefaultUmuGameId : ProtonSettings.gameId.trim(),
      "PROTONPATH": ProtonSettings.protonPath.trim().isEmpty ? kDefaultProtonPath : ProtonSettings.protonPath.trim(),
      "STORE": "none",
      "PROTON_VERB": "waitforexitandrun",
      "PRESSURE_VESSEL_FILESYSTEMS_RW": mounts.join(":"),
      if (developer) ...{
        "UMU_LOG": "debug",
        "PROTON_LOG": "1",
        "PROTON_LOG_DIR": logs.path,
        "WINEDEBUG": kDeveloperWineDebug,
        "DXVK_LOG_LEVEL": "info",
        "VKD3D_DEBUG": "warn",
        "PRESSURE_VESSEL_VERBOSE": "1",
      } else ...{
        "WINEDEBUG": "-all",
        "DXVK_LOG_LEVEL": "none",
      },
      ...ProtonSettings.extraEnvironment,
    };
    final args = [
      broker.path,
      "-p", server.port.toString(),
      "-t", token,
      if (developer) "-v"
    ];
    log("[PROTON] Starting broker: $umuRun ${args.join(" ")}");
    log("[PROTON] Environment: $environment");
    log("[PROTON] The first start can take several minutes: umu downloads the Steam Linux Runtime and GE-Proton, then Proton creates the prefix");

    final connection = Completer<Socket>();
    late final StreamSubscription<Socket> serverSubscription;
    serverSubscription = server.listen((socket) {
      if (connection.isCompleted) {
        socket.destroy();
        return;
      }
      connection.complete(socket);
    });

    final umu = await Process.start(umuRun, args, environment: environment);
    _umu = umu;
    umu.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) => log("[PROTON] $line"));
    umu.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) => log("[PROTON] $line"));
    unawaited(umu.exitCode.then((code) {
      log("[PROTON] umu-run exited with code $code");
      if (!connection.isCompleted) {
        connection.completeError(ProtonException("umu-run exited with code $code before the broker connected. Check the launcher log${developer ? "" : " (enable Developer mode for more details)"}."));
      }
      if (identical(_umu, umu)) {
        _onDisconnected("umu-run exited with code $code");
      }
    }));

    final Socket socket;
    try {
      socket = await connection.future.timeout(const Duration(minutes: 30));
    } on TimeoutException {
      umu.kill(ProcessSignal.sigkill);
      throw const ProtonException("Timed out waiting for the Proton broker to start");
    } finally {
      await serverSubscription.cancel();
      await server.close();
      _server = null;
    }

    socket.setOption(SocketOption.tcpNoDelay, true);
    _socket = socket;
    final hello = Completer<void>();
    socket.cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final fields = line.split("\t").map(_unescapeField).toList();
          if (!hello.isCompleted) {
            if (fields.length >= 2 && fields[0] == "hello" && fields[1] == token) {
              log("[PROTON] Broker connected (protocol ${fields.length > 2 ? fields[2] : "?"})");
              hello.complete();
            } else {
              hello.completeError(const ProtonException("Unexpected client on the broker socket"));
              socket.destroy();
            }
            return;
          }
          _onEvent(fields);
        }, onDone: () {
          if (identical(_socket, socket)) {
            _onDisconnected("broker socket closed");
          }
        }, onError: (error) => log("[PROTON] Broker socket error: $error"));
    await hello.future.timeout(const Duration(seconds: 30));
    _connected = true;
  }

  void _onEvent(List<String> fields) {
    if (fields.isEmpty) {
      return;
    }

    final type = fields[0];
    final id = fields.length > 1 ? fields[1] : "";
    switch (type) {
      case "out":
      case "err":
        _processes[id]?._onLine(fields.length > 2 ? fields[2] : "", type == "err");
        break;
      case "exit":
        final process = _processes.remove(id);
        process?._onExit(int.tryParse(fields.length > 2 ? fields[2] : "") ?? -1);
        _complete(id, fields);
        break;
      case "log":
        log("[BROKER] $id");
        break;
      case "pong":
        break;
      case "ok":
        if (id == "setenv") {
          return;
        }
        _complete(id, fields);
        break;
      case "started":
      case "injected":
      case "error":
        if (type == "error" && !_pending.containsKey(id)) {
          log("[BROKER] Error for '$id': ${fields.skip(2).join(" ")}");
        }
        _complete(id, fields);
        break;
      default:
        log("[BROKER] Unknown event: $fields");
    }
  }

  void _complete(String id, List<String> fields) {
    final completer = _pending.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(fields);
    }
  }

  void _onDisconnected(String reason) {
    if (!_connected && _processes.isEmpty && _pending.isEmpty) {
      return;
    }

    log("[PROTON] Broker disconnected: $reason");
    _connected = false;
    _socket = null;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.complete(["error", "", "Proton broker stopped: $reason"]);
      }
    }
    _pending.clear();
    for (final process in _processes.values.toList()) {
      process._onExit(-1);
    }
    _processes.clear();
  }

  void _send(List<String> fields) {
    final socket = _socket;
    if (socket == null || !_connected) {
      throw const ProtonException("The Proton broker is not running");
    }

    socket.write("${fields.map(_escapeField).join("\t")}\n");
  }

  Future<List<String>> _request(String id, List<String> command, {Duration timeout = const Duration(minutes: 2)}) {
    final completer = Completer<List<String>>();
    _pending[id] = completer;
    _send(command);
    return completer.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      return ["error", id, "timed out waiting for the broker"];
    });
  }

  Future<void> _stop() async {
    final socket = _socket;
    if (socket != null) {
      try {
        socket.write("quit\n");
        await socket.flush();
      } catch (_) {
        // Already closed
      }
      socket.destroy();
    }
    _onDisconnected("stopped by the launcher");
    final umu = _umu;
    _umu = null;
    if (umu != null) {
      await umu.exitCode.timeout(const Duration(seconds: 10), onTimeout: () {
        umu.kill(ProcessSignal.sigkill);
        return -1;
      });
    }
    await _server?.close();
    _server = null;
  }

  /// Kills every Windows process and stops the container
  Future<void> shutdown() => _startLock.synchronized(_stop);

  /// Stops the broker if no Windows process is running, so that the next
  /// start picks up changed [ProtonSettings]
  Future<void> restartIfIdle() => _startLock.synchronized(() async {
    if (_connected && _processes.isEmpty) {
      await _stop();
    }
  });
}

/// A Windows process running inside Proton, owned by [ProtonBroker].
///
/// [pid] is a launcher-side handle (above the Linux pid range), not a real pid:
/// use [killProcessById], [suspend], [resume] and [injectDll], which know about it.
class ProtonProcess implements Process {
  static int _nextPid = 1 << 30;
  static final Map<int, ProtonProcess> _byPid = {};

  static ProtonProcess? byPid(int pid) => _byPid[pid];

  final String id;
  @override
  final int pid;
  int? windowsPid;
  final StreamController<List<int>> _stdout = StreamController();
  final StreamController<List<int>> _stderr = StreamController();
  late final Stream<List<int>> _stdoutBroadcast = _stdout.stream.asBroadcastStream();
  late final Stream<List<int>> _stderrBroadcast = _stderr.stream.asBroadcastStream();
  final Completer<int> _exitCode = Completer();
  final Lock _lock = Lock();

  ProtonProcess._(this.id, this.pid);

  static Future<ProtonProcess> start({
    required File executable,
    required List<String> args,
    required String? workingDirectory,
    required String name,
    Map<String, String>? environment,
    bool suspended = false,
  }) async {
    final broker = ProtonBroker.instance;
    await broker.ensureStarted(mounts: [executable.parent.path, if (workingDirectory != null) workingDirectory]);
    final pid = _nextPid++;
    final id = "${name.replaceAll(RegExp(r"[^A-Za-z0-9._-]"), "_")}-$pid";
    final process = ProtonProcess._(id, pid);
    _byPid[pid] = process;
    broker._processes[id] = process;
    environment?.forEach((key, value) => broker._send(["setenv", key, value]));
    final windowsExecutable = toWindowsPath(executable.path);
    final commandLine = buildWindowsCommandLine(windowsExecutable, args);
    log("[PROTON] Launching $id: $commandLine");
    final response = await broker._request(id, [
      "launch",
      id,
      suspended ? "s" : "",
      windowsExecutable,
      workingDirectory == null ? "" : toWindowsPath(workingDirectory),
      commandLine
    ]);
    if (response[0] != "started") {
      broker._processes.remove(id);
      _byPid.remove(pid);
      throw ProcessException(executable.path, args, "Proton: ${response.skip(2).join(" ")}");
    }

    process.windowsPid = int.tryParse(response[2]);
    log("[PROTON] Started $id (Windows pid ${process.windowsPid})");
    return process;
  }

  Future<void> inject(File dll) => _lock.synchronized(() async {
    final broker = ProtonBroker.instance;
    await broker.ensureStarted(mounts: [dll.parent.path]);
    final response = await broker._request(id, ["inject", id, toWindowsPath(dll.path)], timeout: const Duration(seconds: 30));
    if (response[0] != "injected") {
      throw "Cannot inject ${path.basename(dll.path)}: ${response.skip(2).join(" ")}";
    }
    log("[PROTON] Injected ${dll.path} into $id (module ${response.length > 2 ? response[2] : "?"})");
  });

  Future<bool> _simple(String verb) => _lock.synchronized(() async {
    if (_exitCode.isCompleted) {
      return false;
    }

    try {
      final response = await ProtonBroker.instance._request(id, [verb, id], timeout: const Duration(seconds: 10));
      if (response[0] == "ok" || response[0] == "exit") {
        return true;
      }

      log("[PROTON] $verb failed for $id: ${response.skip(2).join(" ")}");
      return false;
    } catch (error) {
      log("[PROTON] $verb failed for $id: $error");
      return false;
    }
  });

  Future<bool> suspend() => _simple("suspend");

  Future<bool> resume() => _simple("resume");

  void _onLine(String line, bool error) => (error ? _stderr : _stdout).add(utf8.encode(line));

  void _onExit(int code) {
    _byPid.remove(pid);
    if (!_exitCode.isCompleted) {
      _exitCode.complete(code);
    }
    _stdout.close();
    _stderr.close();
  }

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exitCode.isCompleted) {
      return false;
    }

    log("[PROTON] Killing $id");
    unawaited(_simple("kill"));
    return true;
  }

  @override
  IOSink get stdin => IOSink(_NullConsumer());

  @override
  Stream<List<int>> get stdout => _stdoutBroadcast;

  @override
  Stream<List<int>> get stderr => _stderrBroadcast;

  @override
  String toString() => "ProtonProcess($id, windowsPid: $windowsPid)";
}

class _NullConsumer implements StreamConsumer<List<int>> {
  @override
  Future addStream(Stream<List<int>> stream) => stream.drain();

  @override
  Future close() async {}
}
