import 'package:fluent_ui/fluent_ui.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:reboot_common/common.dart';
import 'package:reboot_launcher/main.dart';

/// Linux only: how Windows executables are run (umu-launcher + GE-Proton in
/// the Steam Linux Runtime) and the developer mode toggle.
/// Every change is pushed to [ProtonSettings], which the Proton broker reads
/// when it starts.
class LinuxController extends GetxController {
  static const String storageName = "v1_linux_storage";

  late final GetStorage? _storage;
  late final TextEditingController umuRun;
  late final TextEditingController protonPath;
  late final TextEditingController prefixPath;
  late final TextEditingController gameId;
  late final TextEditingController extraEnvironment;
  late final TextEditingController xmppPort;
  late final RxBool developerMode;
  late final RxBool preparing;

  LinuxController() {
    _storage = appWithNoStorage ? null : GetStorage(storageName);
    umuRun = _createText("umu_run", kDefaultUmuRun, (value) => ProtonSettings.umuRun = value);
    protonPath = _createText("proton_path", kDefaultProtonPath, (value) => ProtonSettings.protonPath = value);
    prefixPath = _createText("prefix_path", "", (value) => ProtonSettings.prefixPath = value);
    gameId = _createText("game_id", kDefaultUmuGameId, (value) => ProtonSettings.gameId = value);
    extraEnvironment = _createText("extra_environment", "", (value) => ProtonSettings.extraEnvironment = ProtonSettings.parseEnvironment(value));
    xmppPort = _createText("xmpp_port", kDefaultXmppPort.toString(), (_) {});
    developerMode = RxBool(_storage?.read("developer_mode") ?? false);
    ProtonSettings.developerMode = developerMode.value;
    developerMode.listen((value) {
      _storage?.write("developer_mode", value);
      ProtonSettings.developerMode = value;
      log("[LINUX] Developer mode ${value ? "enabled" : "disabled"}");
    });
    preparing = RxBool(false);
  }

  TextEditingController _createText(String key, String defaultValue, void Function(String) apply) {
    final controller = TextEditingController(text: _storage?.read(key) ?? defaultValue);
    apply(controller.text);
    controller.addListener(() {
      _storage?.write(key, controller.text);
      apply(controller.text);
    });
    return controller;
  }

  void reset() {
    umuRun.text = kDefaultUmuRun;
    protonPath.text = kDefaultProtonPath;
    prefixPath.text = "";
    gameId.text = kDefaultUmuGameId;
    extraEnvironment.text = "";
    xmppPort.text = kDefaultXmppPort.toString();
    developerMode.value = false;
  }

  int get xmppPortNumber {
    final port = int.tryParse(xmppPort.text.trim());
    return port == null || port < 1 || port > 65535 ? kDefaultXmppPort : port;
  }

  /// Starts the broker now, so the runtime/GE-Proton downloads and prefix creation
  /// don't happen on the first game launch. Restarts it if it's idle so new settings apply.
  Future<void> prepare() async {
    preparing.value = true;
    try {
      await ProtonBroker.instance.restartIfIdle();
      await ProtonBroker.instance.ensureStarted();
    } finally {
      preparing.value = false;
    }
  }
}
