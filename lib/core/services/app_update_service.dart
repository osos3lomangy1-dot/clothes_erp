import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import '../constants/app_colors.dart';
import '../di/injection.dart';
import '../features/feature_gate.dart';
import 'crash_logger_service.dart';
import 'widgets/app_update_dialog.dart';

class AppUpdateInfo {
  final String latestVersion;
  final int latestBuildNumber;
  final String minRequiredVersion;
  final int minRequiredBuildNumber;
  final String downloadUrl;
  final String releaseNotes;
  final bool isForceUpdate;
  final bool enabled;
  final String? sha256;
  final bool hashFetchFailed;

  const AppUpdateInfo({
    required this.latestVersion,
    required this.latestBuildNumber,
    this.minRequiredVersion = '1.0.0',
    this.minRequiredBuildNumber = 0,
    required this.downloadUrl,
    this.releaseNotes = '',
    this.isForceUpdate = false,
    this.enabled = true,
    this.sha256,
    this.hashFetchFailed = false,
  });

  AppUpdateInfo copyWith({
    String? sha256,
    bool? hashFetchFailed,
  }) {
    return AppUpdateInfo(
      latestVersion: latestVersion,
      latestBuildNumber: latestBuildNumber,
      minRequiredVersion: minRequiredVersion,
      minRequiredBuildNumber: minRequiredBuildNumber,
      downloadUrl: downloadUrl,
      releaseNotes: releaseNotes,
      isForceUpdate: isForceUpdate,
      enabled: enabled,
      sha256: sha256 ?? this.sha256,
      hashFetchFailed: hashFetchFailed ?? this.hashFetchFailed,
    );
  }

  factory AppUpdateInfo.fromMap(Map<String, dynamic> data) {
    final rawSha = (data['sha256'] as String?)?.trim().toLowerCase();
    return AppUpdateInfo(
      latestVersion: data['latest_version'] as String? ?? (data['version'] as String? ?? '1.0.0'),
      latestBuildNumber: (data['latest_build_number'] as num?)?.toInt() ??
          (data['build_number'] as num?)?.toInt() ??
          0,
      minRequiredVersion: data['min_required_version'] as String? ?? '1.0.0',
      minRequiredBuildNumber: (data['min_required_build_number'] as num?)?.toInt() ?? 0,
      downloadUrl: data['download_url'] as String? ?? (data['apk_url'] as String? ?? ''),
      releaseNotes: data['release_notes'] as String? ?? (data['notes'] as String? ?? ''),
      isForceUpdate: data['is_force_update'] as bool? ?? (data['force_update'] as bool? ?? false),
      enabled: data['enabled'] as bool? ?? true,
      sha256: (rawSha != null && rawSha.isNotEmpty) ? rawSha : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'latest_version': latestVersion,
      'latest_build_number': latestBuildNumber,
      'min_required_version': minRequiredVersion,
      'min_required_build_number': minRequiredBuildNumber,
      'download_url': downloadUrl,
      'release_notes': releaseNotes,
      'is_force_update': isForceUpdate,
      'enabled': enabled,
      if (sha256 != null) 'sha256': sha256,
      'updated_at': DateTime.now().toIso8601String(),
    };
  }
}

class AppUpdateService {
  static const String _githubToken = String.fromEnvironment('GITHUB_TOKEN');
  static const String _githubRepo = String.fromEnvironment(
    'GITHUB_REPO',
    defaultValue: 'osos3lomangy1-dot/osos3lomangy1-dot.github.io',
  );

  static const String configCollection = 'app_config';
  static const String updateDoc = 'update_info';
  static const String updateChannelMetaKey = 'updates.channel';
  static const String channelStable = 'stable';
  static const String channelBeta = 'beta';
  static const String _fallbackBetaVersionJsonUrl =
      'https://osos3lomangy1-dot.github.io/version_beta.json';

  static String activeChannel = channelStable;
  static bool get isBetaChannel => activeChannel == channelBeta;

  static Future<String> loadChannelFromStorage() async {
    try {
      if (getIt.isRegistered<FeatureGate>()) {
        final stored = await getIt<FeatureGate>().getMeta(updateChannelMetaKey);
        if (stored == channelBeta || stored == channelStable) {
          activeChannel = stored!;
        }
      }
    } catch (_) {}
    return activeChannel;
  }

  static bool _hasAutoChecked = false;

  static void resetAutoCheckState() {
    _hasAutoChecked = false;
  }

  static int compareSemanticVersions(String v1, String v2) {
    final cleanV1 = v1.split('-').first.trim();
    final cleanV2 = v2.split('-').first.trim();

    final parts1 = cleanV1.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final parts2 = cleanV2.split('.').map((e) => int.tryParse(e) ?? 0).toList();

    final maxLen = parts1.length > parts2.length ? parts1.length : parts2.length;
    for (int i = 0; i < maxLen; i++) {
      final p1 = i < parts1.length ? parts1[i] : 0;
      final p2 = i < parts2.length ? parts2[i] : 0;
      if (p1 > p2) return 1;
      if (p1 < p2) return -1;
    }
    return 0;
  }

  static bool isUpdateAvailable({
    required String currentVersion,
    required int currentBuildNumber,
    required String remoteVersion,
    required int remoteBuildNumber,
  }) {
    if (remoteBuildNumber > currentBuildNumber) {
      return true;
    }
    if (remoteBuildNumber == currentBuildNumber) {
      return compareSemanticVersions(remoteVersion, currentVersion) > 0;
    }
    return compareSemanticVersions(remoteVersion, currentVersion) > 0;
  }

  static bool isForceUpdateRequired({
    required String currentVersion,
    required int currentBuildNumber,
    required AppUpdateInfo updateInfo,
  }) {
    if (updateInfo.isForceUpdate) return true;
    if (updateInfo.minRequiredBuildNumber > currentBuildNumber) return true;
    if (compareSemanticVersions(updateInfo.minRequiredVersion, currentVersion) > 0) return true;
    return false;
  }

  static const String _fallbackVersionJsonUrl =
      'https://osos3lomangy1-dot.github.io/version.json';
  static const Duration _requestTimeout = Duration(seconds: 20);

  /// Last human-readable Arabic error message recorded during update check.
  static String? lastCheckErrorMessage;

  static String classifyNetworkError(Object error) {
    if (error is HandshakeException || error is TlsException) {
      return 'تعذر التحقق من أمان الاتصال؛ يرجى التأكد من ضبط تاريخ وساعة الجهاز أو تحديث شهادات ويندوز.';
    }
    if (error is TimeoutException) {
      return 'انتهت مهلة الاتصال بسيرفر التحديثات؛ يرجى المحاولة مرة أخرى.';
    }
    if (error is SocketException) {
      return 'تعذر الوصول للإنترنت أو لسيرفر التحديثات، يرجى التأكد من الاتصال.';
    }
    final text = error.toString().toLowerCase();
    if (text.contains('handshakeexception') ||
        text.contains('tlsexception') ||
        text.contains('certificate')) {
      return 'تعذر التحقق من أمان الاتصال؛ يرجى التأكد من ضبط تاريخ وساعة الجهاز أو تحديث شهادات ويندوز.';
    }
    if (text.contains('timeoutexception') || text.contains('timed out')) {
      return 'انتهت مهلة الاتصال بسيرفر التحديثات؛ يرجى المحاولة مرة أخرى.';
    }
    if (text.contains('socketexception')) {
      return 'تعذر الوصول للإنترنت أو لسيرفر التحديثات، يرجى التأكد من الاتصال.';
    }
    return 'تعذر التحقق من التحديثات، يرجى التأكد من اتصال الإنترنت';
  }

  static Future<String?> _defaultWindowsCurlFetch(String url) async {
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    try {
      final result = await Process.run(
        'curl.exe',
        [
          '--silent',
          '--show-error',
          '--fail',
          '--location',
          '--max-time',
          '20',
          '--ssl-no-revoke',
          url,
        ],
      );
      if (result.exitCode == 0) {
        final body = result.stdout.toString().trim();
        return body.isEmpty ? null : body;
      }
    } catch (e) {
      debugPrint('AppUpdateService: Windows curl.exe fallback failed: $e');
    }
    return null;
  }

  static Future<http.Response> _getWithAuthRetry(
    http.Client httpClient,
    Uri url,
    Map<String, String> headers,
  ) async {
    var response = await httpClient
        .get(url, headers: headers)
        .timeout(_requestTimeout);

    if (headers.containsKey('Authorization') &&
        (response.statusCode == 401 ||
            response.statusCode == 403 ||
            response.statusCode == 404)) {
      final publicHeaders = Map<String, String>.from(headers)
        ..remove('Authorization');
      response = await httpClient
          .get(url, headers: publicHeaders)
          .timeout(_requestTimeout);
    }
    return response;
  }

  static bool _hasValidInstallerAsset(Map<String, dynamic> data) {
    final assets = (data['assets'] as List?) ?? const [];
    for (final asset in assets) {
      if (asset is Map<String, dynamic>) {
        final name = (asset['name'] as String? ?? '').toLowerCase();
        final browserUrl = asset['browser_download_url'] as String? ?? '';
        if (browserUrl.isNotEmpty &&
            (name.endsWith('.exe') ||
                name.endsWith('.msix') ||
                name.endsWith('.zip'))) {
          return true;
        }
      }
    }
    return false;
  }

  static AppUpdateInfo? _parseGitHubRelease(Map<String, dynamic> data) {
    final tagName = (data['tag_name'] as String? ?? '').trim();
    if (tagName.isEmpty) return null;

    final cleanTag = tagName.startsWith('v') || tagName.startsWith('V')
        ? tagName.substring(1).trim()
        : tagName;

    String versionStr = cleanTag;
    int buildNum = 0;

    if (cleanTag.contains('+')) {
      final parts = cleanTag.split('+');
      versionStr = parts[0].trim();
      buildNum = int.tryParse(parts[1].trim()) ?? 0;
    }

    final assets = (data['assets'] as List?) ?? [];
    String downloadUrl = data['html_url'] as String? ?? '';

    String? exeUrl;
    String? msixUrl;
    String? zipUrl;

    for (final asset in assets) {
      if (asset is Map<String, dynamic>) {
        final name = (asset['name'] as String? ?? '').toLowerCase();
        final browserUrl = asset['browser_download_url'] as String? ?? '';
        if (name.endsWith('.exe')) {
          exeUrl = browserUrl;
        } else if (name.endsWith('.msix')) {
          msixUrl = browserUrl;
        } else if (name.endsWith('.zip')) {
          zipUrl = browserUrl;
        }
      }
    }

    downloadUrl = exeUrl ?? msixUrl ?? zipUrl ?? downloadUrl;
    final releaseNotes = data['body'] as String? ?? '';

    return AppUpdateInfo(
      latestVersion: versionStr,
      latestBuildNumber: buildNum,
      downloadUrl: downloadUrl,
      releaseNotes: releaseNotes,
      isForceUpdate: releaseNotes.contains('[FORCE_UPDATE]') ||
          releaseNotes.contains('إجباري'),
      enabled: true,
    );
  }

  static AppUpdateInfo? _parseVersionJsonBody(String rawBody) {
    final decoded = jsonDecode(rawBody);
    if (decoded is! Map<String, dynamic>) return null;
    final info = AppUpdateInfo.fromMap(decoded);
    if (info.latestVersion.trim().isEmpty) return null;
    return info;
  }

  static Future<AppUpdateInfo?> _fetchFromVersionJson(
    http.Client httpClient, {
    Future<String?> Function(String url)? windowsCurlFetcher,
    Object? previousError,
    bool beta = false,
  }) async {
    final targetUrl =
        beta ? _fallbackBetaVersionJsonUrl : _fallbackVersionJsonUrl;
    Object? latestError = previousError;
    try {
      final response = await httpClient
          .get(
            Uri.parse(targetUrl),
            headers: const {
              'Accept': 'application/json',
              'User-Agent': 'clothes_erp-updater',
            },
          )
          .timeout(_requestTimeout);

      if (response.statusCode != 200) {
        debugPrint(
          'AppUpdateService: ${beta ? 'version_beta.json' : 'version.json'} fallback returned status ${response.statusCode}',
        );
        return null;
      }

      final rawBody = utf8.decode(response.bodyBytes);
      final info = _parseVersionJsonBody(rawBody);
      if (info != null) {
        lastCheckErrorMessage = null;
      }
      return info;
    } catch (e) {
      debugPrint('AppUpdateService: Error fetching ${beta ? 'version_beta.json' : 'version.json'} fallback: $e');
      latestError = e;

      final isRecoverableTlsOrSocket = e is HandshakeException ||
          e is TlsException ||
          e is SocketException;
      if (isRecoverableTlsOrSocket &&
          (windowsCurlFetcher != null ||
              (Platform.isWindows &&
                  !Platform.environment.containsKey('FLUTTER_TEST')))) {
        try {
          final curlBody = await (windowsCurlFetcher != null
              ? windowsCurlFetcher(targetUrl)
              : _defaultWindowsCurlFetch(targetUrl));
          if (curlBody != null && curlBody.trim().isNotEmpty) {
            final info = _parseVersionJsonBody(curlBody);
            if (info != null) {
              lastCheckErrorMessage = null;
              return info;
            }
          }
        } catch (curlErr) {
          debugPrint('AppUpdateService: curl fallback parse error: $curlErr');
        }
      }

      lastCheckErrorMessage = classifyNetworkError(latestError);
      return null;
    }
  }

  static String? _findSha256AssetUrl(Map<String, dynamic> data) {
    final assets = (data['assets'] as List?) ?? const [];
    for (final asset in assets) {
      if (asset is Map<String, dynamic>) {
        final name = (asset['name'] as String? ?? '').toLowerCase();
        final browserUrl = asset['browser_download_url'] as String? ?? '';
        if (browserUrl.isNotEmpty && name.endsWith('.sha256')) {
          return browserUrl;
        }
      }
    }
    return null;
  }

  static Future<AppUpdateInfo> _attachSha256FromRelease(
    http.Client httpClient,
    Map<String, dynamic> releaseData,
    AppUpdateInfo info,
    Map<String, String> headers,
  ) async {
    if (info.sha256 != null && info.sha256!.isNotEmpty) return info;
    final shaUrl = _findSha256AssetUrl(releaseData);
    if (shaUrl == null) return info;
    try {
      final res = await _getWithAuthRetry(
        httpClient,
        Uri.parse(shaUrl),
        headers,
      );
      if (res.statusCode == 200) {
        final match = RegExp(r'\b([a-fA-F0-9]{64})\b')
            .firstMatch(utf8.decode(res.bodyBytes));
        if (match != null) {
          return info.copyWith(sha256: match.group(1)!.toLowerCase());
        }
      }
      return info.copyWith(hashFetchFailed: true);
    } catch (_) {
      return info.copyWith(hashFetchFailed: true);
    }
  }

  static Future<AppUpdateInfo?> fetchFromGitHubReleases({
    http.Client? client,
    String? repo,
    String? token,
    Future<String?> Function(String url)? windowsCurlFetcher,
    String? channel,
  }) async {
    lastCheckErrorMessage = null;
    final effectiveRepo = repo ?? _githubRepo;
    final effectiveToken = token ?? _githubToken;
    final effectiveChannel = channel ?? activeChannel;
    final isBeta = effectiveChannel == channelBeta;

    if (effectiveRepo.isEmpty) return null;

    final latestUrl =
        Uri.parse('https://api.github.com/repos/$effectiveRepo/releases/latest');
    final releasesListUrl =
        Uri.parse('https://api.github.com/repos/$effectiveRepo/releases?per_page=5');
    final headers = <String, String>{
      'Accept': 'application/vnd.github.v3+json',
      'User-Agent': 'clothes_erp-updater',
    };
    if (effectiveToken.isNotEmpty) {
      headers['Authorization'] = 'Bearer $effectiveToken';
    }

    final httpClient = client ?? http.Client();
    try {
      var shouldTryFallbackJson = false;
      Object? githubError;
      try {
        final response = isBeta
            ? await _getWithAuthRetry(httpClient, releasesListUrl, headers)
            : await _getWithAuthRetry(httpClient, latestUrl, headers);

        if (isBeta && response.statusCode == 200) {
          final rawList = utf8.decode(response.bodyBytes);
          final decodedList = jsonDecode(rawList);
          if (decodedList is List) {
            for (final item in decodedList) {
              if (item is Map<String, dynamic>) {
                if (item['draft'] == true) continue;
                if (!_hasValidInstallerAsset(item)) continue;
                final parsed = _parseGitHubRelease(item);
                if (parsed != null) {
                  return await _attachSha256FromRelease(
                    httpClient,
                    item,
                    parsed,
                    headers,
                  );
                }
              }
            }
          }
          shouldTryFallbackJson = true;
        } else if (!isBeta && response.statusCode == 200) {
          final rawBody = utf8.decode(response.bodyBytes);
          final data = jsonDecode(rawBody) as Map<String, dynamic>;
          final parsed = _parseGitHubRelease(data);
          if (parsed != null) {
            return await _attachSha256FromRelease(
              httpClient,
              data,
              parsed,
              headers,
            );
          }
        } else if (!isBeta && response.statusCode == 404) {
          debugPrint(
            'AppUpdateService: /releases/latest returned 404, trying /releases?per_page=5',
          );
          final listResponse =
              await _getWithAuthRetry(httpClient, releasesListUrl, headers);
          if (listResponse.statusCode == 200) {
            final rawList = utf8.decode(listResponse.bodyBytes);
            final decodedList = jsonDecode(rawList);
            if (decodedList is List) {
              for (final item in decodedList) {
                if (item is Map<String, dynamic>) {
                  if (item['draft'] == true) continue;
                  // Stable channel MUST ignore Beta pre-releases!
                  if (item['prerelease'] == true) continue;
                  if (!_hasValidInstallerAsset(item)) continue;
                  final parsed = _parseGitHubRelease(item);
                  if (parsed != null) {
                    return await _attachSha256FromRelease(
                      httpClient,
                      item,
                      parsed,
                      headers,
                    );
                  }
                }
              }
            }
          } else {
            debugPrint(
              'AppUpdateService: GitHub /releases?per_page=5 returned status ${listResponse.statusCode}',
            );
          }
          shouldTryFallbackJson = true;
        } else {
          debugPrint(
            'AppUpdateService: GitHub returned status ${response.statusCode}',
          );
          shouldTryFallbackJson = true;
        }
      } catch (e) {
        debugPrint('AppUpdateService: Error fetching from GitHub Releases: $e');
        githubError = e;
        lastCheckErrorMessage = classifyNetworkError(e);
        shouldTryFallbackJson = true;
      }

      if (shouldTryFallbackJson) {
        if (isBeta) {
          final betaInfo = await _fetchFromVersionJson(
            httpClient,
            windowsCurlFetcher: windowsCurlFetcher,
            previousError: githubError,
            beta: true,
          );
          if (betaInfo != null) return betaInfo;
        }
        return await _fetchFromVersionJson(
          httpClient,
          windowsCurlFetcher: windowsCurlFetcher,
          previousError: githubError,
          beta: false,
        );
      }
      return null;
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }

  static Future<AppUpdateInfo?> fetchFromFirestore({dynamic firestore}) async {
    return null;
  }

  static Future<AppUpdateInfo?> fetchUpdateInfo({
    dynamic firestore,
    http.Client? httpClient,
    Future<String?> Function(String url)? windowsCurlFetcher,
    String? channel,
  }) async {
    final githubInfo = await fetchFromGitHubReleases(
      client: httpClient,
      windowsCurlFetcher: windowsCurlFetcher,
      channel: channel,
    );
    if (githubInfo != null) {
      return githubInfo;
    }
    return await fetchFromFirestore(firestore: firestore);
  }

  static Future<void> publishUpdateInfo(
    AppUpdateInfo info, {
    dynamic firestore,
  }) async {}

  /// Removes old temporary update files (update_*.exe / update_*.zip)
  /// from [directory] (defaults to [getApplicationSupportDirectory]).
  static Future<int> cleanupOldUpdateFiles({
    Directory? directory,
    String? excludePath,
  }) async {
    var deleted = 0;
    try {
      final dir = directory ?? await getApplicationSupportDirectory();
      if (!dir.existsSync()) return 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        if (excludePath != null && entity.path == excludePath) continue;
        final name = entity.uri.pathSegments.isNotEmpty ? entity.uri.pathSegments.last.toLowerCase() : '';
        if (name.startsWith('update_') && (name.endsWith('.exe') || name.endsWith('.zip'))) {
          try { await entity.delete(); deleted++; } catch (_) {}
        }
      }
    } catch (_) {}
    return deleted;
  }

  static const String firstSha256EnforcedVersion = '1.0.7';

  static Future<String> computeFileSha256(File file) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  static Future<void> _defaultWindowsCurlDownload(
    String url,
    String filePath,
  ) async {
    final result = await Process.run(
      'curl.exe',
      [
        '--location',
        '--silent',
        '--show-error',
        '--fail',
        '--ssl-no-revoke',
        '--connect-timeout',
        '25',
        '--output',
        filePath,
        url,
      ],
      runInShell: false,
    );
    if (result.exitCode != 0) {
      throw Exception(
        'فشل تحميل التحديث عبر Windows curl: ${result.stderr}'.trim(),
      );
    }
  }

  static bool _isTlsOrHandshakeFailure(Object error) {
    if (error is HandshakeException || error is TlsException) return true;
    if (error is DioException &&
        (error.error is HandshakeException || error.error is TlsException)) {
      return true;
    }
    final msg = error.toString();
    return msg.contains('HandshakeException') ||
        msg.contains('CERTIFICATE_VERIFY_FAILED') ||
        msg.contains('TlsException');
  }

  static Future<String> downloadUpdate(
    String url, {
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
    Dio? dio,
    String? expectedSha256,
    String? targetVersion,
    bool hashFetchFailed = false,
    int maxRetries = 3,
    Directory? supportDirectory,
    Future<void> Function(String url, String filePath)? fileDownloader,
    Future<void> Function(String url, String filePath)? windowsCurlDownloader,
  }) async {
    if (hashFetchFailed) {
      throw Exception(
        'تعذر جلب بصمة الأمان (SHA-256) بسبب مشكلة مؤقتة في الشبكة؛ يرجى المحاولة لاحقاً.',
      );
    }

    final normalizedExpected = expectedSha256?.trim().toLowerCase();
    final hasExpectedHash =
        normalizedExpected != null && normalizedExpected.isNotEmpty;

    if (!hasExpectedHash &&
        targetVersion != null &&
        compareSemanticVersions(targetVersion, firstSha256EnforcedVersion) >=
            0) {
      throw Exception(
        'ملف التحديث يفتقد توقيع الأمان (SHA-256) المطلوب للإصدار $targetVersion؛ تم رفض التثبيت.',
      );
    }

    final dir = supportDirectory ?? await getApplicationSupportDirectory();
    await cleanupOldUpdateFiles(directory: dir);

    final uri = Uri.parse(url);
    var fileName = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : '';
    fileName = fileName.split('?').first;
    if (fileName.isEmpty) {
      fileName = 'update_${DateTime.now().millisecondsSinceEpoch}.exe';
    }
    final safeName = fileName.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');

    final attempts = hasExpectedHash ? maxRetries : 1;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      final filePath =
          '${dir.path}${Platform.pathSeparator}update_${DateTime.now().millisecondsSinceEpoch}_$safeName';
      final client = dio ?? Dio();
      try {
        if (fileDownloader != null) {
          await fileDownloader(url, filePath);
        } else {
          try {
            await client.download(
              url,
              filePath,
              cancelToken: cancelToken,
              onReceiveProgress: (received, total) {
                if (total > 0) {
                  onProgress?.call((received / total).clamp(0.0, 1.0));
                }
              },
            );
          } catch (dlErr) {
            final canUseCurlFallback = _isTlsOrHandshakeFailure(dlErr) &&
                (windowsCurlDownloader != null ||
                    (Platform.isWindows &&
                        !Platform.environment.containsKey('FLUTTER_TEST')));
            if (!canUseCurlFallback) rethrow;
            onProgress?.call(0.3);
            await (windowsCurlDownloader != null
                ? windowsCurlDownloader(url, filePath)
                : _defaultWindowsCurlDownload(url, filePath));
            onProgress?.call(1.0);
          }
        }

        final downloadedFile = File(filePath);
        if (!hasExpectedHash) {
          CrashLoggerService.logCrash(
            'تحذير: تثبيت تحديث بدون SHA-256 لإصدار قديم (${targetVersion ?? "unknown"})',
            null,
            context: 'AppUpdateService.downloadUpdate',
          );
          return filePath;
        }

        final actualSha = await computeFileSha256(downloadedFile);
        if (actualSha == normalizedExpected) {
          return filePath;
        }

        // Mismatch: delete file and retry up to maxRetries
        if (downloadedFile.existsSync()) {
          try {
            await downloadedFile.delete();
          } catch (_) {}
        }
        if (attempt == attempts) {
          throw Exception(
            'فشل التحقق الأمني من ملف التحديث (SHA-256 غير مطابق بعد $attempts محاولات)؛ تم إلغاء التثبيت.',
          );
        }
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) {
          await cleanupOldUpdateFiles(directory: dir);
          rethrow;
        }
        if (attempt == attempts ||
            e.toString().contains('SHA-256') ||
            e.toString().contains('توقيع الأمان')) {
          await cleanupOldUpdateFiles(directory: dir);
          rethrow;
        }
      } finally {
        if (dio == null) {
          client.close();
        }
      }
    }

    throw Exception('فشل التحقق من ملف التحديث؛ يرجى المحاولة لاحقاً.');
  }
  static bool isInstallerPackagePath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.msix') ||
        (lower.endsWith('.exe') &&
            (lower.contains('setup') || lower.contains('installer')));
  }

  /// Launches a `.bat` file completely silently on Windows via `wscript.exe`
  /// and a self-deleting `.vbs` wrapper so no CMD window ever flashes or freezes.
  static Future<void> launchBatSilently(File batFile) async {
    final vbsPath =
        '${batFile.parent.path}${Platform.pathSeparator}run_${DateTime.now().microsecondsSinceEpoch}.vbs';
    final vbsFile = File(vbsPath);
    final escapedBat = batFile.path.replaceAll('"', '""');
    await vbsFile.writeAsString('''
Set shell = CreateObject("WScript.Shell")
shell.Run """$escapedBat""", 0, False
Set fso = CreateObject("Scripting.FileSystemObject")
On Error Resume Next
fso.DeleteFile WScript.ScriptFullName, True
''');
    await Process.start(
      'wscript.exe',
      ['//B', '//Nologo', vbsFile.path],
      mode: ProcessStartMode.detached,
    );
  }

  /// Builds the silent `.bat` script for launching an installer or package.
  @visibleForTesting
  static String buildInstallerLaunchScript(String targetPath) {
    final isExeInstaller = targetPath.toLowerCase().endsWith('.exe');
    final launchLine = isExeInstaller
        ? 'start "" "$targetPath" /SILENT /CLOSEAPPLICATIONS /RESTARTAPPLICATIONS'
        : 'start "" "$targetPath"';
    return '''
@echo off
ping -n 2 127.0.0.1 >nul
$launchLine
del "%~f0"
''';
  }

  /// Builds the silent `.bat` script for portable `.exe` self-replacement.
  @visibleForTesting
  static String buildPortableUpdateScript(String newExePath, String currentExe) {
    final parentDir = File(newExePath).parent.path;
    return '''
@echo off
setlocal
set /a tries=0
ping -n 3 127.0.0.1 >nul
:retry
move /y "$newExePath" "$currentExe" >nul 2>&1
if errorlevel 1 (
  set /a tries+=1
  if %tries% geq 10 goto fail
  ping -n 2 127.0.0.1 >nul
  goto retry
)
start "" "$currentExe"
del "%~f0"
exit /b 0
:fail
start "" "$parentDir"
del "%~f0"
exit /b 1
''';
  }

  /// Applies a downloaded update:
  /// - If [newExePath] is an installer (`*setup*.exe`, `*installer*.exe`, `.msix`),
  ///   launches it silently via `wscript.exe` with Inno Setup flags and exits so
  ///   Inno Setup/MSIX updates cleanly without overwriting `Program Files` via `move`.
  /// - If [newExePath] is a `.zip`, extracts it and launches any installer inside
  ///   (or opens the extracted folder if portable).
  /// - Otherwise (portable `.exe`), replaces the current executable with a bounded
  ///   retry count (max 10 attempts) so it never hangs in an infinite CMD loop.
  static Future<void> applyUpdateAndRestart(String newExePath) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Self-update restart is only supported on Windows');
    }

    final lower = newExePath.toLowerCase();
    if (isInstallerPackagePath(newExePath)) {
      final dir = await getApplicationSupportDirectory();
      final batFile = File(
        '${dir.path}${Platform.pathSeparator}launch_installer_${DateTime.now().millisecondsSinceEpoch}.bat',
      );
      await batFile.writeAsString(buildInstallerLaunchScript(newExePath));
      await launchBatSilently(batFile);
      exit(0);
    }

    if (lower.endsWith('.zip')) {
      final dir = await getApplicationSupportDirectory();
      final extractDir = Directory(
        '${dir.path}${Platform.pathSeparator}extract_update_${DateTime.now().millisecondsSinceEpoch}',
      );
      await extractDir.create(recursive: true);
      final bytes = await File(newExePath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      String? foundInstaller;
      for (final file in archive) {
        final outPath = '${extractDir.path}${Platform.pathSeparator}${file.name}';
        if (file.isFile) {
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          await outFile.writeAsBytes(file.content as List<int>);
          if (foundInstaller == null && isInstallerPackagePath(outPath)) {
            foundInstaller = outPath;
          }
        } else {
          await Directory(outPath).create(recursive: true);
        }
      }
      final targetToOpen = foundInstaller ?? extractDir.path;
      final batFile = File(
        '${dir.path}${Platform.pathSeparator}launch_zip_update_${DateTime.now().millisecondsSinceEpoch}.bat',
      );
      await batFile.writeAsString(buildInstallerLaunchScript(targetToOpen));
      await launchBatSilently(batFile);
      exit(0);
    }

    final currentExe = Platform.resolvedExecutable;
    final dir = await getApplicationSupportDirectory();
    final scriptPath =
        '${dir.path}${Platform.pathSeparator}apply_update_${DateTime.now().millisecondsSinceEpoch}.bat';
    final batFile = File(scriptPath);
    await batFile.writeAsString(buildPortableUpdateScript(newExePath, currentExe));
    await launchBatSilently(batFile);
    exit(0);
  }

  static Future<void> checkForUpdate(
    BuildContext context, {
    bool forceCheck = false,
    bool showNoUpdateToast = false,
    dynamic firestore,
    PackageInfo? mockPackageInfo,
    http.Client? mockHttpClient,
    Future<String?> Function(String url)? windowsCurlFetcher,
  }) async {
    if (!forceCheck && _hasAutoChecked) {
      return;
    }
    _hasAutoChecked = true;
    lastCheckErrorMessage = null;

    try {
      await loadChannelFromStorage();
      final packageInfo = mockPackageInfo ?? await PackageInfo.fromPlatform();
      final currentVersion = packageInfo.version.trim();
      final currentBuildNumber = int.tryParse(packageInfo.buildNumber.trim()) ?? 0;

      final updateInfo = await fetchUpdateInfo(
        firestore: firestore,
        httpClient: mockHttpClient,
        windowsCurlFetcher: windowsCurlFetcher,
      );

      if (!context.mounted) return;

      if (updateInfo == null) {
        if (showNoUpdateToast) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                lastCheckErrorMessage ??
                    'تعذر التحقق من التحديثات، يرجى التأكد من اتصال الإنترنت',
              ),
              backgroundColor: AppColors.warning,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      if (!updateInfo.enabled) {
        if (showNoUpdateToast) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('أنت تستخدم أحدث إصدار من التطبيق (v$currentVersion)'),
              backgroundColor: AppColors.success,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      final hasUpdate = isUpdateAvailable(
        currentVersion: currentVersion,
        currentBuildNumber: currentBuildNumber,
        remoteVersion: updateInfo.latestVersion,
        remoteBuildNumber: updateInfo.latestBuildNumber,
      );

      if (hasUpdate) {
        final isForce = isForceUpdateRequired(
          currentVersion: currentVersion,
          currentBuildNumber: currentBuildNumber,
          updateInfo: updateInfo,
        );

        await showDialog(
          context: context,
          barrierDismissible: !isForce,
          builder: (dialogCtx) => AppUpdateDialog(
            updateInfo: updateInfo,
            currentVersion: currentVersion,
            isForce: isForce,
          ),
        );
      } else {
        if (showNoUpdateToast) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('أنت تستخدم أحدث إصدار من التطبيق (v$currentVersion)'),
              backgroundColor: AppColors.success,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('AppUpdateService: Error during update check: $e');
      if (showNoUpdateToast && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lastCheckErrorMessage ?? classifyNetworkError(e),
            ),
            backgroundColor: AppColors.warning,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }
}
