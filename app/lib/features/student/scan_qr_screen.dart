import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../auth/auth_provider.dart';
import 'student_checkin_provider.dart';
import 'student_checkin_repository.dart';

class ScanQrScreen extends ConsumerStatefulWidget {
  const ScanQrScreen({super.key});

  @override
  ConsumerState<ScanQrScreen> createState() => _ScanQrScreenState();
}

class _ScanQrScreenState extends ConsumerState<ScanQrScreen> {
  late final MobileScannerController _controller;
  bool _isProcessing = false;
  CheckInResult? _result;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      formats: const [BarcodeFormat.qrCode],
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_isProcessing || _result != null) return;
    final rawValue = capture.barcodes.firstOrNull?.rawValue;
    if (rawValue == null || rawValue.isEmpty) return;

    final user = ref.read(currentUserProfileProvider).value;
    if (user == null) return;

    setState(() => _isProcessing = true);
    await _controller.stop();

    final outcome =
    await ref.read(studentCheckInRepositoryProvider).submitQrCheckIn(
      rawQrValue: rawValue,
      studentUid: user.uid,
      studentGroupId: user.groupId,
    );

    if (!mounted) return;
    setState(() {
      _isProcessing = false;
      _result = outcome;
    });
  }

  Future<void> _scanAgain() async {
    setState(() {
      _result = null;
      _isProcessing = false;
    });
    await _controller.start();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan Attendance QR'),
        actions: [
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _controller,
            builder: (context, state, _) {
              final available = state.torchState != TorchState.unavailable;
              final isOn = state.torchState == TorchState.on;
              return IconButton(
                tooltip: 'Toggle flash',
                onPressed: available ? _controller.toggleTorch : null,
                icon: Icon(isOn ? Icons.flash_on : Icons.flash_off),
              );
            },
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
          ),
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _controller,
            builder: (context, state, _) {
              if (state.error != null) {
                return Container(
                  color: colorScheme.surface,
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.videocam_off_outlined,
                          size: 48,
                          color: colorScheme.error,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Camera access is required to scan the attendance QR code.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(160, 48),
                          ),
                          onPressed: Geolocator.openAppSettings,
                          child: const Text('Open App Settings'),
                        ),
                      ],
                    ),
                  ),
                );
              }
              return const SizedBox.shrink();
            },
          ),
          if (_result == null && !_isProcessing) ...[
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 240,
                  height: 240,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: colorScheme.primary,
                      width: 3,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: 36,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Point your camera at the teacher\'s QR code',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
          if (_isProcessing)
            Container(
              color: Colors.black.withValues(alpha: 0.65),
              child: const Center(
                child: Card(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 16),
                        Text('Verifying QR & classroom location...'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_result != null)
            Positioned.fill(
              child: Container(
                color: Colors.black.withValues(alpha: 0.6),
                alignment: Alignment.bottomCenter,
                child: SafeArea(
                  child: _ResultSheet(
                    result: _result!,
                    onScanAgain: _scanAgain,
                    onDone: () => context.pop(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ResultSheet extends StatelessWidget {
  final CheckInResult result;
  final VoidCallback onScanAgain;
  final VoidCallback onDone;

  const _ResultSheet({
    required this.result,
    required this.onScanAgain,
    required this.onDone,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final accentColor =
    result.accepted ? colorScheme.primary : colorScheme.error;
    final containerColor = result.accepted
        ? colorScheme.primaryContainer
        : colorScheme.errorContainer;
    final onContainerColor = result.accepted
        ? colorScheme.onPrimaryContainer
        : colorScheme.onErrorContainer;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: CircleAvatar(
                radius: 30,
                backgroundColor: containerColor,
                foregroundColor: onContainerColor,
                child: Icon(
                  result.accepted ? Icons.check_circle : Icons.error_outline,
                  size: 34,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              result.title,
              textAlign: TextAlign.center,
              style: textTheme.titleLarge?.copyWith(
                color: accentColor,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (result.sessionDetails != null) ...[
              const SizedBox(height: 6),
              Text(
                result.sessionDetails!,
                textAlign: TextAlign.center,
                style: textTheme.titleSmall,
              ),
            ],
            const SizedBox(height: 8),
            Text(
              result.message,
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (result.needsLocationSettings) ...[
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: Geolocator.openLocationSettings,
                icon: const Icon(Icons.settings),
                label: const Text('Open Location Settings'),
              ),
            ],
            if (result.needsAppSettings) ...[
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: Geolocator.openAppSettings,
                icon: const Icon(Icons.settings),
                label: const Text('Open App Settings'),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                if (!result.accepted) ...[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: onScanAgain,
                      child: const Text('Scan Again'),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: FilledButton(
                    onPressed: onDone,
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}