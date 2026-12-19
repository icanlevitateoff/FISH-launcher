import 'package:reboot_common/common.dart';


class GameInstance {
  final String version;
  final bool host;
  final int gamePid;
  final int? launcherPid;
  final int? eacPid;
  final List<GameDll> injectedDlls;
  final bool headless;
  bool launched;
  bool tokenError;
  bool killed;
  GameInstance? child;

  GameInstance({
    required this.version,
    required this.host,
    required this.gamePid,
    required this.launcherPid,
    required this.eacPid,
    required this.headless,
    required this.child
  }): tokenError = false, killed = false, launched = false, injectedDlls = [];

  void kill() {
    GameInstance? child = this;
    while(child != null) {
      child._kill();
      child = child.child;
    }
  }

  void _kill() {
    if(!killed) {
      log("[${host ? 'HOST' : 'GAME'}] Killing game instance $version (pid $gamePid), caller: ${StackTrace.current}");
      launched = true;
      killed = true;
      killProcessById(gamePid);
      if (launcherPid != null) {
        killProcessById(launcherPid!);
      }
      if (eacPid != null) {
        killProcessById(eacPid!);
      }
    }
  }
}