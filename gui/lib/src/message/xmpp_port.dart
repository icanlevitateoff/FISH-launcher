import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:get/get.dart';
import 'package:reboot_common/common.dart';
import 'package:reboot_launcher/src/controller/linux_controller.dart';
import 'package:reboot_launcher/src/messenger/dialog.dart';
import 'package:reboot_launcher/src/messenger/info_bar.dart';
import 'package:reboot_launcher/src/util/translations.dart';

const int _kSuggestedXmppPort = 8080;

/// Linux only: makes sure the embedded backend can open its XMPP and
/// matchmaker port, asking the user to allow it or to pick another one.
Future<void> prepareLinuxXmppPort() async {
  final linux = Get.find<LinuxController>();
  if(!await canListenOnXmppPort(linux.xmppPortNumber)) {
    await _askXmppPort(linux);
  }

  final port = linux.xmppPortNumber;
  // FishMP's LawinServer reads the port from its config and serves it to the game itself
  await _step("write the XMPP port to the backend config", () => setConfigXmppPort(matchmakerConfigFile, port));
  // Older LawinServer builds (nexe) hardcode it: patch their embedded sources
  if(await isLegacyLawinserver(backendStartExecutable)) {
    await _step("set the XMPP port", () => setEmbeddedXmppPort(backendStartExecutable, port));
    await _step("fix the session buildUniqueId", () => fixEmbeddedSessionBuildId(backendStartExecutable));
    await _step("fix the session beacon port", () async => fixEmbeddedBeaconPort(backendStartExecutable, await readConfigGameServerPort(matchmakerConfigFile)));
    await _step("set the XMPP port in DefaultEngine.ini", () => setCloudStorageXmppPort(File(path.join(backendDirectory.path, "CloudStorage", "DefaultEngine.ini")), port));
  }
}

Future<void> _step(String name, Future<void> Function() action) async {
  try {
    await action();
  }catch(error) {
    log("[BACKEND] Cannot $name: $error");
  }
}

Future<void> _askXmppPort(LinuxController linux) async {
  final port = linux.xmppPortNumber;
  log("[BACKEND] Port $port is reserved for root");
  final newPort = TextEditingController(text: _kSuggestedXmppPort.toString());
  final choice = await showRebootDialog<Object>(
      builder: (context) => FormDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(translations.xmppPortReserved(port.toString())),
              const SizedBox(height: 16.0),
              InfoLabel(
                  label: translations.xmppPortNewPort,
                  child: TextFormBox(
                    controller: newPort,
                    autovalidateMode: AutovalidateMode.always,
                    validator: (text) {
                      final value = int.tryParse(text?.trim() ?? "");
                      return value == null || value < 1024 || value > 65535 ? translations.xmppPortInvalid : null;
                    },
                  )
              )
            ],
          ),
          buttons: [
            DialogButton(
                text: translations.xmppPortSkip,
                type: ButtonType.secondary
            ),
            for(final service in availableMatchmakerPortServices)
              DialogButton(
                  text: service == MatchmakerPortService.systemd ? translations.xmppPortSysctlService : translations.xmppPortOpenrcService,
                  type: ButtonType.secondary,
                  onTap: () => Navigator.of(context).pop(service)
              ),
            DialogButton(
                text: translations.xmppPortChange,
                type: ButtonType.primary,
                onTap: () => Navigator.of(context).pop(int.parse(newPort.text.trim()))
            )
          ]
      )
  );
  newPort.dispose();

  switch(choice) {
    case MatchmakerPortService service:
      try {
        await installUnprivilegedPortService(service, port);
        showRebootInfoBar(translations.xmppPortServiceCreated(port.toString()), severity: InfoBarSeverity.success);
      }catch(error) {
        log("[BACKEND] Cannot create the port service: $error");
        showRebootInfoBar(translations.xmppPortServiceError(error.toString()), severity: InfoBarSeverity.error, duration: infoBarLongDuration);
      }
    case int value:
      linux.xmppPort.text = value.toString();
      showRebootInfoBar(translations.xmppPortChanged(value.toString()), severity: InfoBarSeverity.success);
  }
}
