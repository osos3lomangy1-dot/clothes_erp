import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:clothes_erp/core/services/app_update_service.dart';
import 'package:clothes_erp/core/services/widgets/app_update_dialog.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  group('AppUpdateService - Version Comparison Tests', () {
    test('compareSemanticVersions returns correct order', () {
      expect(AppUpdateService.compareSemanticVersions('1.0.1', '1.0.0'), 1);
      expect(AppUpdateService.compareSemanticVersions('1.0.0', '1.0.1'), -1);
      expect(AppUpdateService.compareSemanticVersions('1.0.0', '1.0.0'), 0);
      expect(AppUpdateService.compareSemanticVersions('1.2.0', '1.1.9'), 1);
      expect(AppUpdateService.compareSemanticVersions('2.0.0', '1.9.9'), 1);
      expect(AppUpdateService.compareSemanticVersions('1.0.0.1', '1.0.0'), 1);
      expect(AppUpdateService.compareSemanticVersions('1.0.0-beta', '1.0.0'), 0);
    });

    test('isUpdateAvailable returns true when remote build is higher', () {
      final available = AppUpdateService.isUpdateAvailable(
        currentVersion: '1.0.0',
        currentBuildNumber: 1,
        remoteVersion: '1.0.0',
        remoteBuildNumber: 2,
      );
      expect(available, isTrue);
    });

    test('isUpdateAvailable returns true when remote version is higher even if build is same', () {
      final available = AppUpdateService.isUpdateAvailable(
        currentVersion: '1.0.0',
        currentBuildNumber: 1,
        remoteVersion: '1.0.1',
        remoteBuildNumber: 1,
      );
      expect(available, isTrue);
    });

    test('isUpdateAvailable returns false when current version is equal or higher', () {
      expect(
        AppUpdateService.isUpdateAvailable(
          currentVersion: '1.0.1',
          currentBuildNumber: 2,
          remoteVersion: '1.0.1',
          remoteBuildNumber: 2,
        ),
        isFalse,
      );

      expect(
        AppUpdateService.isUpdateAvailable(
          currentVersion: '1.1.0',
          currentBuildNumber: 3,
          remoteVersion: '1.0.9',
          remoteBuildNumber: 2,
        ),
        isFalse,
      );
    });

    test('isForceUpdateRequired detects force update triggers', () {
      // 1. Explicit force update flag
      final info1 = AppUpdateInfo(
        latestVersion: '1.1.0',
        latestBuildNumber: 2,
        downloadUrl: 'https://example.com/app.apk',
        isForceUpdate: true,
      );
      expect(
        AppUpdateService.isForceUpdateRequired(
          currentVersion: '1.0.0',
          currentBuildNumber: 1,
          updateInfo: info1,
        ),
        isTrue,
      );

      // 2. Minimum required build number higher than current
      final info2 = AppUpdateInfo(
        latestVersion: '1.1.0',
        latestBuildNumber: 3,
        minRequiredBuildNumber: 2,
        downloadUrl: 'https://example.com/app.apk',
        isForceUpdate: false,
      );
      expect(
        AppUpdateService.isForceUpdateRequired(
          currentVersion: '1.0.0',
          currentBuildNumber: 1,
          updateInfo: info2,
        ),
        isTrue,
      );

      // 3. Minimum required semantic version higher than current
      final info3 = AppUpdateInfo(
        latestVersion: '1.2.0',
        latestBuildNumber: 4,
        minRequiredVersion: '1.1.0',
        downloadUrl: 'https://example.com/app.apk',
        isForceUpdate: false,
      );
      expect(
        AppUpdateService.isForceUpdateRequired(
          currentVersion: '1.0.5',
          currentBuildNumber: 1,
          updateInfo: info3,
        ),
        isTrue,
      );

      // 4. Optional update (not forced)
      final info4 = AppUpdateInfo(
        latestVersion: '1.1.0',
        latestBuildNumber: 2,
        minRequiredVersion: '1.0.0',
        minRequiredBuildNumber: 1,
        downloadUrl: 'https://example.com/app.apk',
        isForceUpdate: false,
      );
      expect(
        AppUpdateService.isForceUpdateRequired(
          currentVersion: '1.0.0',
          currentBuildNumber: 1,
          updateInfo: info4,
        ),
        isFalse,
      );
    });

    test('AppUpdateInfo serialization and parsing', () {
      final map = {
        'latest_version': '2.0.0',
        'latest_build_number': 10,
        'min_required_version': '1.5.0',
        'min_required_build_number': 5,
        'download_url': 'https://firebasestorage.googleapis.com/...',
        'release_notes': '• تحسينات استثنائية\n• دعم التحديث التلقائي',
        'is_force_update': true,
        'enabled': true,
      };

      final info = AppUpdateInfo.fromMap(map);
      expect(info.latestVersion, '2.0.0');
      expect(info.latestBuildNumber, 10);
      expect(info.minRequiredVersion, '1.5.0');
      expect(info.minRequiredBuildNumber, 5);
      expect(info.downloadUrl, 'https://firebasestorage.googleapis.com/...');
      expect(info.releaseNotes, contains('دعم التحديث التلقائي'));
      expect(info.isForceUpdate, isTrue);
      expect(info.enabled, isTrue);

      final serialized = info.toMap();
      expect(serialized['latest_version'], '2.0.0');
      expect(serialized['latest_build_number'], 10);
      expect(serialized['is_force_update'], isTrue);
    });
  });

  group('AppUpdateDialog UI Tests', () {
    testWidgets('renders update dialog with optional update details', (tester) async {
      final info = AppUpdateInfo(
        latestVersion: '1.1.0',
        latestBuildNumber: 2,
        downloadUrl: 'https://example.com/download.apk',
        releaseNotes: 'إصلاح بعض الأخطاء وميزات جديدة',
        isForceUpdate: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppUpdateDialog(
              updateInfo: info,
              currentVersion: '1.0.0',
              isForce: false,
            ),
          ),
        ),
      );

      // Assertions
      expect(find.text('تحديث جديد متوفر!'), findsOneWidget);
      expect(find.text('v1.0.0'), findsOneWidget);
      expect(find.text('v1.1.0'), findsOneWidget);
      expect(find.text('إصلاح بعض الأخطاء وميزات جديدة'), findsOneWidget);
      expect(find.text('حدث الآن'), findsOneWidget);
      expect(find.text('لاحقاً'), findsOneWidget); // optional update shows "لاحقاً"
    });

    testWidgets('renders mandatory update dialog without cancel button and with warning', (tester) async {
      final info = AppUpdateInfo(
        latestVersion: '2.0.0',
        latestBuildNumber: 5,
        downloadUrl: 'https://example.com/download.apk',
        releaseNotes: 'تحديث أمني إجباري',
        isForceUpdate: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppUpdateDialog(
              updateInfo: info,
              currentVersion: '1.0.0',
              isForce: true,
            ),
          ),
        ),
      );

      expect(find.text('تحديث جديد متوفر!'), findsOneWidget);
      expect(find.text('حدث الآن'), findsOneWidget);
      expect(find.text('لاحقاً'), findsNothing); // Force update must NOT allow skipping
      expect(
        find.text('هذا التحديث إجباري لمتابعة استخدام النظام ومزامنة البيانات.'),
        findsOneWidget,
      );
    });
  });

  group('AppUpdateService - GitHub Releases Fetch Tests', () {
    test('parses latest release with .exe installer asset priority', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, '/repos/test-owner/test-repo/releases/latest');
        expect(request.headers['User-Agent'], 'clothes_erp-updater');

        final payload = {
          'tag_name': 'v1.0.2',
          'html_url': 'https://github.com/test-owner/test-repo/releases/tag/v1.0.2',
          'body': '• إصلاحات عامة\n• تحسينات الأداء',
          'assets': [
            {
              'name': 'clothes_erp_v1.0.2.zip',
              'browser_download_url': 'https://github.com/download/app.zip',
            },
            {
              'name': 'clothes_erp_setup_v1.0.2.exe',
              'browser_download_url': 'https://github.com/download/setup.exe',
            },
          ],
        };

        return http.Response(
          jsonEncode(payload),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final info = await AppUpdateService.fetchFromGitHubReleases(
        client: mockClient,
        repo: 'test-owner/test-repo',
      );

      expect(info, isNotNull);
      expect(info!.latestVersion, '1.0.2');
      expect(info.latestBuildNumber, 0);
      // Selected .exe over .zip:
      expect(info.downloadUrl, 'https://github.com/download/setup.exe');
      expect(info.releaseNotes, contains('إصلاحات عامة'));
      expect(info.isForceUpdate, isFalse);
      expect(info.enabled, isTrue);
    });

    test('parses tag with build number (e.g. v1.0.3+5)', () async {
      final mockClient = MockClient((request) async {
        final payload = {
          'tag_name': 'v1.0.3+5',
          'html_url': 'https://github.com/test-owner/test-repo/releases/tag/v1.0.3+5',
          'body': 'تحديث جديد',
          'assets': [],
        };
        return http.Response(
          jsonEncode(payload),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final info = await AppUpdateService.fetchFromGitHubReleases(
        client: mockClient,
        repo: 'test-owner/test-repo',
      );

      expect(info, isNotNull);
      expect(info!.latestVersion, '1.0.3');
      expect(info.latestBuildNumber, 5);
      expect(info.downloadUrl, 'https://github.com/test-owner/test-repo/releases/tag/v1.0.3+5');
    });

    test('sends Authorization header when token is provided', () async {
      String? sentAuth;
      final mockClient = MockClient((request) async {
        sentAuth = request.headers['Authorization'];
        final payload = {
          'tag_name': 'v1.0.4',
          'html_url': 'https://github.com/test-owner/test-repo',
          'body': '',
          'assets': [],
        };
        return http.Response(
          jsonEncode(payload),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      await AppUpdateService.fetchFromGitHubReleases(
        client: mockClient,
        repo: 'test-owner/test-repo',
        token: 'ghp_secret_token_12345',
      );

      expect(sentAuth, 'Bearer ghp_secret_token_12345');
    });

    test('returns null when GitHub API returns 404 or error', () async {
      final mockClient = MockClient((request) async {
        return http.Response('{"message": "Not Found"}', 404);
      });

      final info = await AppUpdateService.fetchFromGitHubReleases(
        client: mockClient,
        repo: 'test-owner/test-repo',
      );

      expect(info, isNull);
    });

    test('detects mandatory update from release notes trigger', () async {
      final mockClient = MockClient((request) async {
        final payload = {
          'tag_name': 'v2.0.0',
          'html_url': 'https://github.com/test-owner/test-repo',
          'body': 'تحديث هام [FORCE_UPDATE] يرجى الترقية فوراً',
          'assets': [],
        };
        return http.Response(
          jsonEncode(payload),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final info = await AppUpdateService.fetchFromGitHubReleases(
        client: mockClient,
        repo: 'test-owner/test-repo',
      );

      expect(info, isNotNull);
      expect(info!.isForceUpdate, isTrue);
    });

    test('retries without Authorization header on 401, 403, and 404', () async {
      for (final statusCode in [401, 403, 404]) {
        int callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          if (callCount == 1) {
            expect(request.headers['Authorization'], 'Bearer bad_token');
            return http.Response('{"message": "error"}', statusCode);
          }
          expect(request.headers.containsKey('Authorization'), isFalse);
          return http.Response(
            jsonEncode({
              'tag_name': 'v1.2.0',
              'html_url': 'https://github.com/test-owner/test-repo',
              'body': 'تحديث',
              'assets': [
                {
                  'name': 'setup.exe',
                  'browser_download_url': 'https://github.com/download/setup.exe',
                }
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final info = await AppUpdateService.fetchFromGitHubReleases(
          client: mockClient,
          repo: 'test-owner/test-repo',
          token: 'bad_token',
        );

        expect(callCount, 2, reason: 'Should retry once on $statusCode');
        expect(info, isNotNull);
        expect(info!.latestVersion, '1.2.0');
      }
    });

    test('falls back to /releases?per_page=5 when /releases/latest returns 404 and picks first non-draft release with valid asset', () async {
      final requestedPaths = <String>[];
      final mockClient = MockClient((request) async {
        requestedPaths.add('${request.url.path}${request.url.hasQuery ? '?${request.url.query}' : ''}');
        if (request.url.path.endsWith('/releases/latest')) {
          return http.Response('{"message": "Not Found"}', 404);
        }
        if (request.url.path.endsWith('/releases') &&
            request.url.queryParameters['per_page'] == '5') {
          final releases = [
            {
              'tag_name': 'v1.4.0-draft',
              'draft': true,
              'prerelease': false,
              'assets': [
                {
                  'name': 'draft.exe',
                  'browser_download_url': 'https://github.com/download/draft.exe',
                }
              ],
            },
            {
              'tag_name': 'v1.3.5',
              'draft': false,
              'prerelease': false,
              'assets': [], // No valid installer asset
            },
            {
              'tag_name': 'v1.3.0-beta+7',
              'draft': false,
              'prerelease': false,
              'body': 'إصدار تجريبي',
              'assets': [
                {
                  'name': 'app.msix',
                  'browser_download_url': 'https://github.com/download/app.msix',
                }
              ],
            },
          ];
          return http.Response(
            jsonEncode(releases),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final info = await AppUpdateService.fetchFromGitHubReleases(
        client: mockClient,
        repo: 'test-owner/test-repo',
      );

      expect(requestedPaths, [
        '/repos/test-owner/test-repo/releases/latest',
        '/repos/test-owner/test-repo/releases?per_page=5',
      ]);
      expect(info, isNotNull);
      expect(info!.latestVersion, '1.3.0-beta');
      expect(info.latestBuildNumber, 7);
      expect(info.downloadUrl, 'https://github.com/download/app.msix');
    });

    test('falls back to version.json when api.github.com is unreachable or rate-limited', () async {
      // Case 1: Rate limit (403)
      final rateLimitClient = MockClient((request) async {
        if (request.url.host == 'api.github.com') {
          return http.Response('{"message": "API rate limit exceeded"}', 403);
        }
        if (request.url.toString() ==
            'https://osos3lomangy1-dot.github.io/version.json') {
          return http.Response(
            jsonEncode({
              'latest_version': '2.1.0',
              'latest_build_number': 21,
              'download_url': 'https://osos3lomangy1-dot.github.io/setup.exe',
              'release_notes': 'تحديث عبر version.json',
              'is_force_update': false,
              'enabled': true,
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final rateLimitInfo = await AppUpdateService.fetchFromGitHubReleases(
        client: rateLimitClient,
      );
      expect(rateLimitInfo, isNotNull);
      expect(rateLimitInfo!.latestVersion, '2.1.0');
      expect(rateLimitInfo.latestBuildNumber, 21);
      expect(
        rateLimitInfo.downloadUrl,
        'https://osos3lomangy1-dot.github.io/setup.exe',
      );

      // Case 2: Network exception on api.github.com
      final unreachableClient = MockClient((request) async {
        if (request.url.host == 'api.github.com') {
          throw Exception('SocketException: Connection timed out');
        }
        if (request.url.toString() ==
            'https://osos3lomangy1-dot.github.io/version.json') {
          return http.Response(
            jsonEncode({
              'version': '2.2.0',
              'build_number': 22,
              'download_url': 'https://osos3lomangy1-dot.github.io/setup_v2.2.0.zip',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('Not Found', 404);
      });

      final unreachableInfo = await AppUpdateService.fetchFromGitHubReleases(
        client: unreachableClient,
      );
      expect(unreachableInfo, isNotNull);
      expect(unreachableInfo!.latestVersion, '2.2.0');
      expect(unreachableInfo.latestBuildNumber, 22);
    });

    test('sets explicit Arabic error messages for HandshakeException, TimeoutException, and SocketException', () async {
      final tlsClient = MockClient((_) async {
        throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
      });
      final resTls = await AppUpdateService.fetchFromGitHubReleases(
        client: tlsClient,
      );
      expect(resTls, isNull);
      expect(
        AppUpdateService.lastCheckErrorMessage,
        'تعذر التحقق من أمان الاتصال؛ يرجى التأكد من ضبط تاريخ وساعة الجهاز أو تحديث شهادات ويندوز.',
      );

      final timeoutClient = MockClient((_) async {
        throw TimeoutException('Request timed out');
      });
      final resTimeout = await AppUpdateService.fetchFromGitHubReleases(
        client: timeoutClient,
      );
      expect(resTimeout, isNull);
      expect(
        AppUpdateService.lastCheckErrorMessage,
        'انتهت مهلة الاتصال بسيرفر التحديثات؛ يرجى المحاولة مرة أخرى.',
      );

      final socketClient = MockClient((_) async {
        throw const SocketException('Failed host lookup');
      });
      final resSocket = await AppUpdateService.fetchFromGitHubReleases(
        client: socketClient,
      );
      expect(resSocket, isNull);
      expect(
        AppUpdateService.lastCheckErrorMessage,
        'تعذر الوصول للإنترنت أو لسيرفر التحديثات، يرجى التأكد من الاتصال.',
      );
    });

    test('uses injectable Windows curl fallback when HandshakeException occurs', () async {
      final tlsFailingClient = MockClient((_) async {
        throw const HandshakeException('unable to get local issuer certificate');
      });

      var curlCalledWith = '';
      final info = await AppUpdateService.fetchFromGitHubReleases(
        client: tlsFailingClient,
        windowsCurlFetcher: (url) async {
          curlCalledWith = url;
          return jsonEncode({
            'latest_version': '2.5.0',
            'latest_build_number': 25,
            'download_url': 'https://osos3lomangy1-dot.github.io/setup_v2.5.0.exe',
            'release_notes': 'تحديث عبر curl fallback',
            'enabled': true,
          });
        },
      );

      expect(curlCalledWith, 'https://osos3lomangy1-dot.github.io/version.json');
      expect(info, isNotNull);
      expect(info!.latestVersion, '2.5.0');
      expect(info.latestBuildNumber, 25);
      expect(AppUpdateService.lastCheckErrorMessage, isNull);
    });

    testWidgets('checkForUpdate manual check shows explicit TLS/clock error message in SnackBar', (tester) async {
      final tlsFailingClient = MockClient((_) async {
        throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () {
                  AppUpdateService.checkForUpdate(
                    ctx,
                    forceCheck: true,
                    showNoUpdateToast: true,
                    mockHttpClient: tlsFailingClient,
                    mockPackageInfo: PackageInfo(
                      appName: 'clothes_erp',
                      packageName: 'com.bay3ah.erp',
                      version: '1.0.0',
                      buildNumber: '1',
                    ),
                  );
                },
                child: const Text('فحص التحديثات'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('فحص التحديثات'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'تعذر التحقق من أمان الاتصال؛ يرجى التأكد من ضبط تاريخ وساعة الجهاز أو تحديث شهادات ويندوز.',
        ),
        findsOneWidget,
      );
    });

    test('isInstallerPackagePath detects Setup/Installer/MSIX packages vs portable exe', () {
      expect(
        AppUpdateService.isInstallerPackagePath(
          r'C:\Users\u\AppData\Roaming\Bay3ahERP_Setup_v1.0.7.exe',
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isInstallerPackagePath(
          '/tmp/update_123_installer.exe',
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isInstallerPackagePath('/tmp/bay3ah.msix'),
        isTrue,
      );
      expect(
        AppUpdateService.isInstallerPackagePath('/tmp/bay3ah.exe'),
        isFalse,
      );
      expect(
        AppUpdateService.isInstallerPackagePath('/tmp/bay3ah.zip'),
        isFalse,
      );
    });

    test('stable channel ignores prereleases while beta channel picks prereleases and version_beta.json', () async {
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url.endsWith('/releases/latest')) {
          return http.Response('{"message":"Not Found"}', 404);
        }
        if (url.contains('/releases?per_page=5')) {
          return http.Response(
            jsonEncode([
              {
                'tag_name': 'v1.0.10',
                'draft': false,
                'prerelease': true,
                'body': 'Beta build',
                'assets': [
                  {
                    'name': 'Bay3ahERP_Setup_v1.0.10.exe',
                    'browser_download_url':
                        'https://example.com/Bay3ahERP_Setup_v1.0.10.exe',
                  },
                ],
              },
            ]),
            200,
          );
        }
        if (url.endsWith('/version.json')) {
          return http.Response(
            jsonEncode({
              'latest_version': '1.0.9',
              'latest_build_number': 10,
              'download_url': 'https://example.com/Bay3ahERP_Setup_v1.0.9.exe',
              'enabled': true,
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final stableInfo = await AppUpdateService.fetchFromGitHubReleases(
        client: client,
        channel: AppUpdateService.channelStable,
      );
      expect(stableInfo, isNotNull);
      expect(stableInfo!.latestVersion, '1.0.9');

      final betaInfo = await AppUpdateService.fetchFromGitHubReleases(
        client: client,
        channel: AppUpdateService.channelBeta,
      );
      expect(betaInfo, isNotNull);
      expect(betaInfo!.latestVersion, '1.0.10');
    });

    test('downloadUpdate falls back to windowsCurlDownloader on TLS HandshakeException and verifies SHA-256', () async {
      final tempDir = await Directory.systemTemp.createTemp('update_curl_dl_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });

      final payloadBytes = utf8.encode('fake-installer-binary-for-curl-test');
      final expectedSha = sha256.convert(payloadBytes).toString().toLowerCase();

      var curlCalled = false;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                error: const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
              ),
            );
          },
        ),
      );

      final path = await AppUpdateService.downloadUpdate(
        'https://example.com/Bay3ahERP_Setup_v1.0.10.exe',
        dio: dio,
        supportDirectory: tempDir,
        expectedSha256: expectedSha,
        targetVersion: '1.0.10',
        windowsCurlDownloader: (url, filePath) async {
          curlCalled = true;
          await File(filePath).writeAsBytes(payloadBytes);
        },
      );

      expect(curlCalled, isTrue);
      expect(File(path).existsSync(), isTrue);
    });
  });
}

