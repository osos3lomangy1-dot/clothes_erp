import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'e2e_app_smoke_test.dart' as smoke;
import 'e2e_core_business_journeys_test.dart' as journeys;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('Smoke', smoke.main);
  group('Core Business Journeys', journeys.main);
}
