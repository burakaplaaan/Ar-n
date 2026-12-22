import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Teklifin başladığı an (epoch ms). Boşsa teklif hiç gösterilmedi.
const String kMembershipOfferStartedAtKey = 'membership_offer_started_at_ms';

/// Anket cevabı (son seçilen). Analiz için saklanır.
const String kMembershipOfferSurveyAnswerKey = 'membership_offer_survey_answer';

/// Son anket cevabı ölçüme gönderildi mi. 1.1.21'de cevaplar yalnızca cihazda
/// kaldı; bu bayrak onların sonraki sürümde bir kez gönderilmesini sağlar.
const String kMembershipOfferSurveySentKey = 'membership_offer_survey_sent';

/// Cihazda kalmış, henüz gönderilmemiş anket cevabı; yoksa null.
String? unsentMembershipSurveyAnswer(SharedPreferences prefs) {
  if (prefs.getBool(kMembershipOfferSurveySentKey) == true) return null;
  final answer = prefs.getString(kMembershipOfferSurveyAnswerKey)?.trim();
  return (answer == null || answer.isEmpty) ? null : answer;
}

/// Ödeme ekranından vazgeçene bir kez gösterilen indirimli aylık teklif.
///
/// Teklif kullanıcı başına tek seferliktir: başladığı andan itibaren
/// [duration] boyunca geçerlidir, süre bitince bir daha gösterilmez.
abstract final class MembershipOffer {
  static const Duration duration = Duration(minutes: 15);

  static DateTime? startedAt(SharedPreferences prefs) {
    final ms = prefs.getInt(kMembershipOfferStartedAtKey);
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static DateTime? endsAt(SharedPreferences prefs) =>
      startedAt(prefs)?.add(duration);

  static bool wasStarted(SharedPreferences prefs) => startedAt(prefs) != null;

  static bool isActive(SharedPreferences prefs, {DateTime? now}) {
    final end = endsAt(prefs);
    if (end == null) return false;
    return (now ?? DateTime.now()).isBefore(end);
  }

  /// Teklifi başlatır. Daha önce başladıysa mevcut bitiş zamanını döner;
  /// süreyi asla yeniden başlatmaz.
  static Future<DateTime> start(SharedPreferences prefs, {DateTime? now}) async {
    final existing = endsAt(prefs);
    if (existing != null) return existing;
    final start = now ?? DateTime.now();
    await prefs.setInt(
      kMembershipOfferStartedAtKey,
      start.millisecondsSinceEpoch,
    );
    return start.add(duration);
  }

  /// Yüzde indirim: aylık 99,99 → teklif 69,99 için 30.
  static int discountPercent({required double regular, required double offer}) {
    if (regular <= 0 || offer <= 0 || offer >= regular) return 0;
    return ((1 - offer / regular) * 100).round();
  }
}

/// iOS Dinamik Ada / kilit ekranı geri sayımı (ActivityKit Live Activity).
/// Diğer platformlarda hiçbir şey yapmaz; hatalar sessizce yutulur.
abstract final class OfferLiveActivity {
  static const MethodChannel _channel =
      MethodChannel('com.arin.arin/offer_activity');

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static Future<void> start({
    required DateTime startedAt,
    required DateTime endsAt,
    required String title,
    required String body,
    required String badge,
    required String remainingLabel,
    required String expiredLabel,
  }) async {
    if (!_supported) return;
    if (!DateTime.now().isBefore(endsAt)) return;
    try {
      await _channel.invokeMethod<void>('start', {
        'startedAtMs': startedAt.millisecondsSinceEpoch,
        'endsAtMs': endsAt.millisecondsSinceEpoch,
        'title': title,
        'body': body,
        'badge': badge,
        'remainingLabel': remainingLabel,
        'expiredLabel': expiredLabel,
      });
    } catch (e) {
      debugPrint('[OfferLiveActivity] start failed: $e');
    }
  }

  static Future<void> end() async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<void>('end');
    } catch (e) {
      debugPrint('[OfferLiveActivity] end failed: $e');
    }
  }
}
