import 'dart:io';

import 'package:clothes_erp/core/database/app_database.dart';
import 'package:clothes_erp/core/di/injection.dart';
import 'package:clothes_erp/features/auth/data/datasources/auth_local_data_source.dart';
import 'package:clothes_erp/features/auth/data/models/user_model.dart';
import 'package:clothes_erp/features/auth/presentation/cubits/auth_cubit.dart';
import 'package:clothes_erp/main.dart' show MyApp;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

class _InMemoryAuthLocalDataSource implements AuthLocalDataSource {
  UserModel? _user;
  @override
  Future<void> cacheUser(UserModel user) async => _user = user;
  @override
  Future<UserModel?> getCachedUser() async => _user;
  @override
  Future<void> clearCache() async => _user = null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase testDb;

  setUp(() async {
    await getIt.reset();
    await configureDependencies();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AuthLocalDataSource>(_InMemoryAuthLocalDataSource());
    tempDir = await Directory.systemTemp.createTemp('bay3ah_e2e_');
    final dbFile = File(
      '${tempDir.path}${Platform.pathSeparator}e2e_test.sqlite',
    );
    testDb = AppDatabase(NativeDatabase(dbFile));
    getIt.registerSingleton<AppDatabase>(testDb);
  });

  tearDown(() async {
    await testDb.close();
    await getIt.reset();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('E2E Windows smoke: boots cleanly with isolated SQLite and zero UI overflows', (tester) async {
    final capturedErrors = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      capturedErrors.add(details);
      previousOnError?.call(details);
    };
    addTearDown(() {
      FlutterError.onError = previousOnError;
    });

    final db = getIt<AppDatabase>();
    await db.into(db.appMeta).insertOnConflictUpdate(
          AppMetaCompanion.insert(
            key: 'setup.completed',
            value: '1',
            updatedAt: DateTime.now(),
          ),
        );

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [BlocProvider(create: (_) => getIt<AuthCubit>())],
        child: const MyApp(isSetupCompleted: true),
      ),
    );
    await tester.pumpAndSettle(const Duration(seconds: 2));

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(
      capturedErrors,
      isEmpty,
      reason: 'Expected zero uncaught Flutter/layout errors on startup',
    );
  });
}

