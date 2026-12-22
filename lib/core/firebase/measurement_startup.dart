// lib/core/firebase/measurement_startup.dart

import 'dart:async';

import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

import '../analytics/arin_analytics.dart';
import '../debug/arin_error_reporting.dart';
import 'firebase_bootstrap.dart';

/// Üyelik kapısı açılınca ölçümü başlatır.
///
/// Firebase normalde kurulum tamamlanınca açılır. Kapıda ödeme yapmayan
/// kullanıcı kurulumu hiç tamamlamadığı için anket cevabı ve teklif olayları
/// kayboluyordu. Kurulum animasyonları bittikten sonra çağrıldığı için ilk
/// açılış hızını etkilemez.
Future<void> startMembershipGateMeasurement() async {
  await bootstrapFirebase();
  if (!isFirebaseReady) return;
  try {
    await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(
      !kDebugMode,
    );
    enableCrashlyticsIntegration();
  } catch (e) {
    debugPrint('══ ARIN ══ gate Crashlytics init failed (sessiz): $e');
  }
  await ArinAnalytics.enable();
}
