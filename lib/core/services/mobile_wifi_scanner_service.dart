import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Lightweight local LAN HTTP server that turns any mobile phone browser
/// on the same Wi-Fi network into an instant wireless barcode scanner.
class MobileWifiScannerService {
  HttpServer? _server;
  String? _sessionToken;
  String? _localIp;
  final _barcodeController = StreamController<String>.broadcast();

  Stream<String> get onBarcodeScanned => _barcodeController.stream;

  bool get isRunning => _server != null;

  String? get scannerUrl {
    if (_server == null || _localIp == null || _sessionToken == null) {
      return null;
    }
    return 'http://$_localIp:${_server!.port}/?token=$_sessionToken';
  }

  Future<String> start() async {
    if (_server != null && scannerUrl != null) {
      return scannerUrl!;
    }

    _sessionToken = _generateToken(10);
    _localIp = await _resolveLanIp();
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(_handleRequest);

    return scannerUrl!;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  void dispose() {
    stop();
    _barcodeController.close();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method == 'GET' && request.uri.path == '/') {
        final token = request.uri.queryParameters['token'] ?? '';
        if (token != _sessionToken) {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..headers.contentType = ContentType.html
            ..write('<html dir="rtl"><body><h3>رمز الجلسة غير صالح</h3></body></html>');
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(_buildScannerHtml(token));
        await request.response.close();
        return;
      }

      if (request.method == 'POST' && request.uri.path == '/scan') {
        final body = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic> ||
            decoded['token'] != _sessionToken) {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'ok': false, 'error': 'invalid_token'}));
          await request.response.close();
          return;
        }
        final code = (decoded['code'] as String? ?? '').trim();
        if (code.isNotEmpty && !_barcodeController.isClosed) {
          _barcodeController.add(code);
        }
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'ok': true, 'code': code}));
        await request.response.close();
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<String> _resolveLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final candidates = <({String name, String address})>[];
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback) {
            candidates.add((name: iface.name, address: addr.address));
          }
        }
      }
      return selectPreferredLanIp(candidates);
    } catch (_) {}
    return '127.0.0.1';
  }

  /// Selects the best real LAN IPv4 address while excluding virtual adapters
  /// (VirtualBox, VMware, Docker, WSL, Hyper-V vEthernet, link-local).
  static String selectPreferredLanIp(
    List<({String name, String address})> candidates,
  ) {
    bool isVirtualName(String name) {
      final lower = name.toLowerCase();
      const virtualTokens = [
        'virtual',
        'vmware',
        'vbox',
        'virtualbox',
        'docker',
        'wsl',
        'vethernet',
        'hyper-v',
        'loopback',
        'hamachi',
        'tailscale',
        'zerotier',
        'tunnel',
      ];
      return virtualTokens.any(lower.contains);
    }

    bool isVirtualSubnet(String ip) {
      if (ip.startsWith('192.168.56.')) return true; // VirtualBox Host-Only
      if (ip.startsWith('169.254.')) return true; // Link-local APIPA
      if (ip.startsWith('172.')) {
        final parts = ip.split('.');
        if (parts.length >= 2) {
          final second = int.tryParse(parts[1]) ?? -1;
          if (second >= 17 && second <= 31) return true; // Docker / WSL / Hyper-V
        }
      }
      return false;
    }

    bool isRealLanName(String name) {
      final lower = name.toLowerCase();
      return lower.contains('wi-fi') ||
          lower.contains('wifi') ||
          lower.contains('wlan') ||
          lower.contains('ethernet') ||
          lower.contains('eth') ||
          lower.contains('en0');
    }

    final nonVirtual = candidates
        .where((c) => !isVirtualName(c.name) && !isVirtualSubnet(c.address))
        .toList();

    // 1. Prefer real Wi-Fi / Ethernet adapter with 192.168.x.x
    for (final c in nonVirtual) {
      if (isRealLanName(c.name) && c.address.startsWith('192.168.')) {
        return c.address;
      }
    }
    // 2. Any non-virtual 192.168.x.x
    for (final c in nonVirtual) {
      if (c.address.startsWith('192.168.')) {
        return c.address;
      }
    }
    // 3. Any non-virtual 10.x.x.x or 172.16.x.x
    for (final c in nonVirtual) {
      if (c.address.startsWith('10.') || c.address.startsWith('172.')) {
        return c.address;
      }
    }
    if (nonVirtual.isNotEmpty) {
      return nonVirtual.first.address;
    }
    if (candidates.isNotEmpty) {
      return candidates.first.address;
    }
    return '127.0.0.1';
  }

  String _generateToken(int length) {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rng = Random.secure();
    return List.generate(length, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  String _buildScannerHtml(String token) {
    return '''
<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>سكانر الموبايل — بيعة ERP</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; background: #0f172a; color: #f8fafc; margin: 0; padding: 16px; }
    .card { max-width: 460px; margin: 0 auto; background: #1e293b; border-radius: 16px; padding: 18px; box-shadow: 0 10px 25px rgba(0,0,0,0.35); }
    h2 { margin: 0 0 6px; font-size: 18px; text-align: center; }
    p.sub { margin: 0 0 14px; font-size: 12px; color: #94a3b8; text-align: center; }
    video { width: 100%; border-radius: 12px; background: #020617; max-height: 240px; object-fit: cover; display: none; margin-bottom: 12px; }
    .row { display: flex; gap: 8px; margin-bottom: 10px; }
    input { flex: 1; padding: 12px; border-radius: 10px; border: 1px solid #334155; background: #0f172a; color: #fff; font-size: 16px; }
    button { padding: 12px 16px; border-radius: 10px; border: none; font-weight: bold; cursor: pointer; font-size: 14px; }
    .btn-primary { background: #2563eb; color: #fff; }
    .btn-cam { width: 100%; background: #0d9488; color: #fff; margin-bottom: 8px; }
    .btn-live { width: 100%; background: #334155; color: #e2e8f0; margin-bottom: 10px; font-size: 13px; }
    .status { text-align: center; font-size: 13px; padding: 8px; border-radius: 8px; background: #0f172a; color: #38bdf8; min-height: 20px; }
  </style>
</head>
<body>
  <div class="card">
    <h2>سكانر الباركود اللاسلكي</h2>
    <p class="sub">متصل بالكمبيوتر عبر شبكة Wi-Fi المحلية</p>
    <video id="video" playsinline autoplay muted></video>
    <input id="photoInput" type="file" accept="image/*" capture="environment" style="display:none" />
    <button class="btn-cam" id="photoBtn" onclick="document.getElementById('photoInput').click()">التقاط صورة للباركود بالكاميرا</button>
    <button class="btn-live" id="camBtn" onclick="toggleCamera()">تشغيل البث المباشر (إن دعمه المتصفح)</button>
    <div class="row">
      <input id="codeInput" type="text" placeholder="أدخل أو امسح الباركود..." autofocus />
      <button class="btn-primary" onclick="sendManual()">إرسال</button>
    </div>
    <div class="status" id="status">جاهز للمسح...</div>
  </div>
  <script>
    const TOKEN = "$token";
    let stream = null;
    let lastSent = "";
    let lastSentAt = 0;

    async function postCode(code) {
      const clean = (code || "").trim();
      if (!clean) return;
      const now = Date.now();
      if (clean === lastSent && now - lastSentAt < 1200) return;
      lastSent = clean;
      lastSentAt = now;
      try {
        const res = await fetch('/scan', {
          method: 'POST',
          headers: {'Content-Type': 'application/json'},
          body: JSON.stringify({token: TOKEN, code: clean})
        });
        if (res.ok) {
          if (navigator.vibrate) navigator.vibrate(70);
          document.getElementById('status').innerText = 'تم الإرسال: ' + clean;
        } else {
          document.getElementById('status').innerText = 'تعذر الإرسال (تحقق من الجلسة)';
        }
      } catch (e) {
        document.getElementById('status').innerText = 'انقطع الاتصال بالكمبيوتر';
      }
    }

    function sendManual() {
      const inp = document.getElementById('codeInput');
      postCode(inp.value);
      inp.value = '';
      inp.focus();
    }

    document.getElementById('codeInput').addEventListener('keydown', function(e) {
      if (e.key === 'Enter') sendManual();
    });

    document.getElementById('photoInput').addEventListener('change', async function(e) {
      const file = e.target.files && e.target.files[0];
      e.target.value = '';
      if (!file) return;
      const statusEl = document.getElementById('status');
      statusEl.innerText = 'جارٍ قراءة الباركود من الصورة...';
      if (!('BarcodeDetector' in window)) {
        statusEl.innerText = 'المتصفح لا يدعم قراءة الباركود من الصور تلقائياً — أدخل الرقم يدوياً أدناه';
        return;
      }
      try {
        const bitmap = await createImageBitmap(file);
        const detector = new BarcodeDetector();
        const barcodes = await detector.detect(bitmap);
        if (bitmap.close) bitmap.close();
        if (barcodes && barcodes.length > 0 && barcodes[0].rawValue) {
          await postCode(barcodes[0].rawValue);
        } else {
          statusEl.innerText = 'لم يتم العثور على باركود واضح في الصورة — جرّب الاقتراب أكثر أو الإدخال اليدوي';
        }
      } catch (_) {
        statusEl.innerText = 'تعذر تحليل الصورة — جرّب الإدخال اليدوي أدناه';
      }
    });

    async function toggleCamera() {
      const video = document.getElementById('video');
      if (stream) {
        stream.getTracks().forEach(t => t.stop());
        stream = null;
        video.style.display = 'none';
        document.getElementById('camBtn').innerText = 'تشغيل البث المباشر (إن دعمه المتصفح)';
        return;
      }
      if (!('BarcodeDetector' in window) || !navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
        document.getElementById('status').innerText = 'البث المباشر غير مدعوم على http:// — استخدم زر التقاط الصورة أو الإدخال اليدوي';
        return;
      }
      try {
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' } });
        video.srcObject = stream;
        video.style.display = 'block';
        document.getElementById('camBtn').innerText = 'إيقاف البث المباشر';
        const detector = new BarcodeDetector();
        const loop = async () => {
          if (!stream) return;
          try {
            const barcodes = await detector.detect(video);
            if (barcodes && barcodes.length > 0) {
              postCode(barcodes[0].rawValue);
            }
          } catch (_) {}
          requestAnimationFrame(loop);
        };
        requestAnimationFrame(loop);
      } catch (e) {
        document.getElementById('status').innerText = 'تعذر تشغيل الكاميرا (قد يتطلب HTTPS أو صلاحية الكاميرا)';
      }
    }
  </script>
</body>
</html>
''';
  }
}

