// lib/core/analytics/arin_analytics.dart
// Tek elden olay raporlama (Firebase Analytics). Hiçbir kişisel içerik
// (ayet metni, zikir içeriği, kullanıcı mesajı vb.) yollanmaz — yalnızca
// "bu ekran açıldı", "bu aksiyon yapıldı" gibi sayısal/kategorik olaylar.
//
// KVKK / GDPR NOTU:
//  - E-posta, isim, konum koordinatı burada LOGLANMAZ.
//  - `setUserId` çağrılmaz (Firebase UID bile yok); UX metriği yeterli.
//  - `setAnalyticsCollectionEnabled` Firebase'in default'u; ileride ayarlar
//    ekranından opt-out toggle'ı eklenirse buradan kapatılır.

import 'dart:collection';

import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/foundation.dart';

import '../firebase/firebase_bootstrap.dart';

/// Merkezi analytics yardımcısı. Flutter → Firebase arası tek yol.
///
/// Kullanım:
///   ArinAnalytics.logScreen('zikir_matik');
///   ArinAnalytics.log('zikir_complete', {'target': 33});
abstract final class ArinAnalytics {
  static FirebaseAnalytics? _instance;
  static FirebaseAnalyticsObserver? _observer;

  /// Firebase init edildikten sonra [enable] ile ayakta tutulur. [enable]
  /// çağrılmadan gelen [log] olayları [_pending] kuyruğunda bekler — Firebase
  /// yokken çağrı hatası vermez.
  static bool _enabled = false;

  static bool get isEnabled => _enabled;

  /// Ölçüm açılmadan (kurulum adımları, üyelik kapısının ilk anları) yazılan
  /// olaylar. [enable] tamamlanınca sırayla gönderilir. Yalnızca bellektedir.
  static final Queue<(String, Map<String, Object>?)> _pending = Queue();
  static const int _maxPending = 60;

  static Future<void> Function(String name, Map<String, Object>? params)?
      _debugSink;

  /// Router observer (go_router'a geçilecek). Firebase hazır değilse null
  /// döner → app.dart içinde [observer] null ise observer listesine eklenmez.
  static FirebaseAnalyticsObserver? get observer => _observer;

  static FirebaseAnalyticsObserver? observerIfAvailable() {
    if (!isFirebaseReady) return null;
    try {
      final analytics = _instance ??= FirebaseAnalytics.instance;
      return _observer ??= FirebaseAnalyticsObserver(analytics: analytics);
    } catch (e) {
      debugPrint('══ ARIN ══ Analytics observer unavailable: $e');
      return null;
    }
  }

  /// [bootstrapFirebase] başarıyla tamamlandıktan sonra çağrılır.
  static Future<void> enable() async {
    if (!isFirebaseReady) {
      debugPrint('══ ARIN ══ Analytics: Firebase hazır değil, skip.');
      return;
    }
    try {
      _instance ??= FirebaseAnalytics.instance;
      // Native config ilk açılış performansı için collection'ı kapalı
      // başlatıyor. Dart wrapper'ı etkinleştirmek tek başına yeterli değildir;
      // first_open/session ve özel event'lerin gönderilebilmesi için native
      // Firebase Analytics collection da açıkça açılmalıdır.
      await _instance!.setAnalyticsCollectionEnabled(true);
      _observer ??= FirebaseAnalyticsObserver(analytics: _instance!);
      _enabled = true;
      debugPrint('══ ARIN ══ Analytics: enabled.');
      await _flushPending();
    } catch (e) {
      debugPrint('══ ARIN ══ Analytics init failed (sessiz): $e');
    }
  }

  /// Kullanıcı çıkış yapınca / hesabını silince çağrılır — user-scoped
  /// analytics varsa temizler. Şu an setUserId kullanmıyoruz ama ileride
  /// eklersek buradan temizlenmeli.
  static Future<void> resetUser() async {
    if (!_enabled) return;
    try {
      await _instance?.setUserId(id: null);
    } catch (_) {}
  }

  /// Ekran açılışı — go_router observer da otomatik yazıyor, ama ek manuel
  /// logger (örn: sekme geçişleri) için kullanılabilir.
  static Future<void> logScreen(
    String name, {
    Map<String, Object>? params,
  }) async {
    if (!_enabled) return;
    try {
      await _instance?.logScreenView(screenName: name, parameters: params);
    } catch (_) {}
  }

  /// Özel aksiyon olayları.
  ///
  /// Firebase olay adı kuralları: harf/rakam/alt çizgi, max 40 karakter.
  /// Parametre değerleri: String veya num (List/Map yollamıyoruz — filtre
  /// ihtiyacı olmadıkça basit tutuyoruz).
  static Future<void> log(String name, [Map<String, Object>? params]) async {
    if (!_enabled) {
      if (_pending.length >= _maxPending) _pending.removeFirst();
      _pending.add((name, params));
      return;
    }
    await _send(name, params);
  }

  static Future<void> _flushPending() async {
    while (_pending.isNotEmpty) {
      final (name, params) = _pending.removeFirst();
      await _send(name, params);
    }
  }

  static Future<void> _send(String name, Map<String, Object>? params) async {
    try {
      final sink = _debugSink;
      if (sink != null) return await sink(name, params);
      await _instance?.logEvent(name: name, parameters: params);
    } catch (_) {}
  }

  /// Testlerde Firebase olmadan [enable] davranışını taklit eder.
  @visibleForTesting
  static Future<void> debugEnableWith(
    Future<void> Function(String name, Map<String, Object>? params) sink,
  ) async {
    _debugSink = sink;
    _enabled = true;
    await _flushPending();
  }

  @visibleForTesting
  static void debugReset() {
    _debugSink = null;
    _enabled = false;
    _pending.clear();
  }

  // ── Kısa yollar (typo'suz) ────────────────────────────────────────────
  // Bu ekrana bakınca hangi olayların loglandığı hemen görülür; yeni olay
  // eklenince buraya bir satır ekleyip sonra çağırmak tavsiye edilir.

  /// Zikir turu tamamlandı (33/99/vb.).
  static Future<void> zikirComplete(int target) =>
      log('zikir_complete', {'target': target});

  /// Arınma programı başlatıldı. [subtype] = sigara, alkol, vs.
  static Future<void> arinmaStart(String subtype) =>
      log('arinma_start', {'subtype': subtype});

  /// Arınma sayacı sıfırlandı.
  static Future<void> arinmaReset(String subtype) =>
      log('arinma_reset', {'subtype': subtype});

  /// Arınma dönüm noktası (7g / 30g / 90g / 365g).
  static Future<void> arinmaMilestone(int days) =>
      log('arinma_milestone', {'days': days});

  /// İyileştirici frekans oynatımı başladı.
  static Future<void> frekansPlay(String toneId) =>
      log('frekans_play', {'tone_id': toneId});

  static Future<void> frekansPause() => log('frekans_pause');

  /// Keşfet'te söz kaydedildi (bookmark).
  static Future<void> kesfetSave() => log('kesfet_save');

  /// Keşfet'te kart beğenildi.
  static Future<void> kesfetLike() => log('kesfet_like');

  /// Keşfet arka plan müziği açıldı/kapandı.
  static Future<void> kesfetBgmToggle(bool enabled) =>
      log('kesfet_bgm_toggle', {'enabled': enabled ? 1 : 0});

  /// Pusula kalibrasyonu (cihazı 8 çizildi).
  static Future<void> pusulaCalibrate() => log('pusula_calibrate');

  /// Namaz vakti tikleme (kılındı işaretlendi).
  static Future<void> namazTick(String prayerKey) =>
      log('namaz_tick', {'prayer': prayerKey});

  /// Nefes egzersizi başladı.
  static Future<void> nefesStart(String mode) =>
      log('nefes_start', {'mode': mode});

  /// Google / Apple ile giriş başarılı.
  static Future<void> loginSuccess(String provider) =>
      log('login_success', {'provider': provider});

  /// Kullanıcı hesabını sildi.
  static Future<void> accountDelete() => log('account_delete');

  /// Hilal Düellosu lobisi açıldı.
  static Future<void> hilalDuelLobbyOpen() => log('hilal_duel_lobby_open');

  /// Hilal Düellosu maçı başladı.
  static Future<void> hilalDuelMatchStart() => log('hilal_duel_match_start');

  /// Hilal Düellosu maçı bitti (cevap içeriği yok).
  static Future<void> hilalDuelMatchComplete({required int correct}) =>
      log('hilal_duel_match_complete', {'correct': correct});

  /// Hilal Düellosu can ödülü (SSV sonrası).
  static Future<void> hilalDuelRewardHeart() => log('hilal_duel_reward_heart');

  /// Hilal Düellosu çift hilal ödülü (SSV sonrası).
  static Future<void> hilalDuelRewardDouble() =>
      log('hilal_duel_reward_double');
}
