import 'package:arin/core/constants/premium_catalog.dart';
import 'package:arin/core/constants/revenuecat_ids.dart';
import 'package:arin/data/models/store_price_info.dart';
import 'package:arin/data/services/membership_offer_service.dart';
import 'package:arin/l10n/app_localizations.dart';
import 'package:arin/presentation/premium/membership_gate_page.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('teklif başlamadan aktif değil', () async {
    final prefs = await SharedPreferences.getInstance();
    expect(MembershipOffer.wasStarted(prefs), false);
    expect(MembershipOffer.isActive(prefs), false);
    expect(MembershipOffer.endsAt(prefs), isNull);
  });

  test('teklif 15 dakika sürer ve bir kez başlar', () async {
    final prefs = await SharedPreferences.getInstance();
    final t0 = DateTime(2026, 12, 13, 20);
    final end = await MembershipOffer.start(prefs, now: t0);
    expect(end, t0.add(const Duration(minutes: 15)));
    expect(MembershipOffer.isActive(prefs, now: t0.add(const Duration(minutes: 14))), true);
    expect(MembershipOffer.isActive(prefs, now: t0.add(const Duration(minutes: 15))), false);

    // İkinci başlatma süreyi uzatmaz.
    final again = await MembershipOffer.start(
      prefs,
      now: t0.add(const Duration(minutes: 10)),
    );
    expect(again, end);
    expect(MembershipOffer.wasStarted(prefs), true);
  });

  test('indirim yüzdesi 99,99 → 69,99 için %30', () {
    expect(
      MembershipOffer.discountPercent(
        regular: PremiumCatalog.monthlyTry,
        offer: PremiumCatalog.monthlyOfferTry,
      ),
      30,
    );
    expect(MembershipOffer.discountPercent(regular: 100, offer: 120), 0);
  });

  test('aylık teklif satılabilir, aylık sayılır ve Android base planı var', () {
    const id = RevenueCatIds.monthlyOfferProductId;
    expect(RevenueCatIds.canPurchaseInApp(id), true);
    expect(RevenueCatIds.allMonthlyProductIds.contains(id), true);
    expect(PremiumCatalog.tryPriceFor(id), 69.99);
    expect(
      PremiumCatalog.storeQueryIds(id, android: true),
      [id, '$id:p1m'],
    );
  });

  test('eski yıllık teklif artık satılmaz ama alanın üyeliği tanınır', () {
    const id = RevenueCatIds.yearlyOfferProductId;
    expect(RevenueCatIds.canPurchaseInApp(id), false);
    expect(RevenueCatIds.isLegacyProductId(id), false);
    expect(RevenueCatIds.allYearlyProductIds.contains(id), true);
  });

  test('plan değişiminde yerine geçilecek abonelik bulunur', () {
    String? replaced(String? active, String next) =>
        RevenueCatIds.subscriptionToReplace(
          activeProductId: active,
          newProductId: next,
        );
    expect(
      replaced('arin_premium_monthly:p1m', RevenueCatIds.yearlyProductId),
      RevenueCatIds.monthlyProductId,
    );
    expect(
      replaced(RevenueCatIds.monthlyOfferProductId, RevenueCatIds.yearlyProductId),
      RevenueCatIds.monthlyOfferProductId,
    );
    expect(replaced(null, RevenueCatIds.monthlyProductId), isNull);
    expect(
      replaced(RevenueCatIds.monthlyProductId, RevenueCatIds.monthlyProductId),
      isNull,
    );
    expect(
      replaced(RevenueCatIds.lifetimeProductId, RevenueCatIds.yearlyProductId),
      isNull,
    );
    expect(
      replaced(RevenueCatIds.monthlyProductId, RevenueCatIds.lifetimeProductId),
      isNull,
    );
  });

  test('günlük tutar aylık fiyattan hesaplanır', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('tr'));
    String line(String id) => MembershipGatePage.perDayLine(
          l10n,
          StorePriceInfo.catalogFallback(id),
        );
    expect(line(RevenueCatIds.monthlyProductId), 'Günde yalnızca 3,33 ₺');
    expect(line(RevenueCatIds.monthlyOfferProductId), 'Günde yalnızca 2,33 ₺');
    expect(MembershipGatePage.perDayLine(l10n, null), 'ayda bir kez');
  });
}
