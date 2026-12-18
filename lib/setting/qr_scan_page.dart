import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../generated/l10n.dart';

class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> with WidgetsBindingObserver {
  final MobileScannerController controller = MobileScannerController(autoStart: false, formats: [BarcodeFormat.qrCode]);

  String? _code;

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    unawaited(controller.start());
    super.initState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(S.current.setScan)),
      body: MobileScanner(
        controller: controller,
        errorBuilder: (context, error) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(S.current.setCameraUnavailable(error.errorCode.name), textAlign: TextAlign.center),
            ),
          );
        },
        onDetect: (result) async {
          if (_code != null && _code!.isNotEmpty) return;
          if (result.barcodes.isEmpty) return;
          _code = result.barcodes.first.displayValue;
          if (_code != null && _code!.isNotEmpty) {
            await controller.stop();
            debugPrint('onCapture::::$_code');
            if (context.mounted) Navigator.pop(context, _code);
          }
        },
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!controller.value.hasCameraPermission) {
      return;
    }
    switch (state) {
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        return;
      case AppLifecycleState.resumed:
        if (!controller.value.isStarting) {
          unawaited(controller.start());
        }
      case AppLifecycleState.inactive:
        unawaited(controller.stop());
    }
  }
}
