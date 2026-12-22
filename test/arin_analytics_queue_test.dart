import 'package:arin/core/analytics/arin_analytics.dart';
import 'package:arin/data/services/membership_offer_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(ArinAnalytics.debugReset);
  tearDown(ArinAnalytics.debugReset);

  test('ölçüm açılmadan yazılan olaylar açılınca sırayla gönderilir', () async {
    final sent = <(String, Map<String, Object>?)>[];
    await ArinAnalytics.log('membership_gate_view');
    await ArinAnalytics.log('membership_offer_survey', {'answer': 'price'});
    expect(sent, isEmpty);

    await ArinAnalytics.debugEnableWith((n, p) async => sent.add((n, p)));
    expect(sent.map((e) => e.$1), [
      'membership_gate_view',
      'membership_offer_survey',
    ]);
    expect(sent.last.$2, {'answer': 'price'});

    await ArinAnalytics.log('membership_offer_view');
    expect(sent.length, 3);
  });

  test('kuyruk sınırlıdır, en eski olay düşer', () async {
    for (var i = 0; i < 70; i++) {
      await ArinAnalytics.log('e$i');
    }
    final sent = <String>[];
    await ArinAnalytics.debugEnableWith((n, _) async => sent.add(n));
    expect(sent.length, 60);
    expect(sent.first, 'e10');
    expect(sent.last, 'e69');
  });

  test('cihazda kalan anket cevabı yalnızca gönderilmediyse döner', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(unsentMembershipSurveyAnswer(prefs), isNull);
    await prefs.setString(kMembershipOfferSurveyAnswerKey, 'price');
    expect(unsentMembershipSurveyAnswer(prefs), 'price');
    await prefs.setBool(kMembershipOfferSurveySentKey, true);
    expect(unsentMembershipSurveyAnswer(prefs), isNull);
  });
}
