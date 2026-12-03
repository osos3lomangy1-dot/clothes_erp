import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'e2e_adversarial_qa_test.dart' as adversarial_qa;
import 'e2e_app_smoke_test.dart' as smoke;
import 'e2e_comprehensive_features_test.dart' as comprehensive;
import 'e2e_core_business_journeys_test.dart' as journeys;
import 'e2e_scroll_and_stability_test.dart' as scroll_stability;
import 'e2e_ui_flow_test.dart' as ui_flows;
import 'e2e_ui_journeys_test.dart' as ui_journeys;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('Smoke', smoke.main);
  group('Adversarial QA Chaos', adversarial_qa.main);
  group('Comprehensive Features & Isolation', comprehensive.main);
  group('Core Business Journeys', journeys.main);
  group('Interactive UI Flows', ui_flows.main);
  group('UI Journeys', ui_journeys.main);
  group('Scroll & Stability', scroll_stability.main);
}

