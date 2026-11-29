import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

import '../constants/app_colors.dart';
import '../services/mobile_wifi_scanner_service.dart';

class MobileWifiScannerDialog extends StatefulWidget {
  final FutureOr<void> Function(String code) onBarcodeScanned;

  const MobileWifiScannerDialog({
    super.key,
    required this.onBarcodeScanned,
  });

  static Future<void> show(
    BuildContext context, {
    required FutureOr<void> Function(String code) onBarcodeScanned,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => MobileWifiScannerDialog(
        onBarcodeScanned: onBarcodeScanned,
      ),
    );
  }

  @override
  State<MobileWifiScannerDialog> createState() =>
      _MobileWifiScannerDialogState();
}

class _MobileWifiScannerDialogState extends State<MobileWifiScannerDialog> {
  final MobileWifiScannerService _service = MobileWifiScannerService();
  StreamSubscription<String>? _sub;
  String? _url;
  String? _error;
  int _scannedCount = 0;
  String? _lastCode;

  @override
  void initState() {
    super.initState();
    _initServer();
  }

  Future<void> _initServer() async {
    try {
      final url = await _service.start();
      _sub = _service.onBarcodeScanned.listen((code) async {
        await widget.onBarcodeScanned(code);
        if (mounted) {
          setState(() {
            _scannedCount++;
            _lastCode = code;
          });
        }
      });
      if (mounted) setState(() => _url = url);
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر تشغيل سيرفر السكانر: $e');
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.qr_code_scanner_rounded, color: AppColors.primary),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'سكانر الموبايل عبر Wi-Fi',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                fontSize: 17,
              ),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'امسح رمز QR بكاميرا الموبايل أو افتح الرابط التالي على نفس شبكة Wi-Fi لإرسال الباركود مباشرة للنظام:',
                style: TextStyle(fontFamily: 'Cairo', fontSize: 12.5),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 14),
              if (_error != null)
                Text(
                  _error!,
                  style: const TextStyle(color: AppColors.error, fontFamily: 'Cairo'),
                )
              else if (_url == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                )
              else ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: CustomPaint(
                    size: const Size(180, 180),
                    painter: _QrCodePainter(_url!),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          _url!,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                        ),
                      ),
                      IconButton(
                        tooltip: 'نسخ الرابط',
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: _url!));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('تم نسخ رابط السكانر')),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.wifi_rounded, size: 16, color: AppColors.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'تأكد أن الموبايل على نفس شبكة الواي فاي، واسمح للبرنامج في جدار حماية ويندوز (Firewall) عند أول تشغيل.',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 11,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _lastCode != null
                      ? 'تم استقبال $_scannedCount باركود (آخر مسح: $_lastCode)'
                      : 'في انتظار مسح الباركود من الموبايل...',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _lastCode != null ? AppColors.success : Colors.grey.shade700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إغلاق وإيقاف السكانر', style: TextStyle(fontFamily: 'Cairo')),
        ),
      ],
    );
  }
}

class _QrCodePainter extends CustomPainter {
  final String data;
  _QrCodePainter(this.data);

  @override
  void paint(Canvas canvas, Size size) {
    final barcode = pw.Barcode.qrCode();
    final elements = barcode.make(data, width: size.width, height: size.height);
    final paint = Paint()..color = Colors.black;
    for (final el in elements) {
      if (el is pw.BarcodeBar && el.black) {
        canvas.drawRect(
          Rect.fromLTWH(el.left, el.top, el.width, el.height),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrCodePainter oldDelegate) =>
      oldDelegate.data != data;
}

