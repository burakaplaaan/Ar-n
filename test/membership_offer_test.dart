import 'package:arin/core/constants/premium_catalog.dart';
import 'package:arin/core/constants/revenuecat_ids.dart';
import 'package:arin/data/services/membership_offer_service.dart';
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

  test('indirim yüzdesi 249,99 → 174,99 için %30', () {
    expect(
      MembershipOffer.discountPercent(
        regular: PremiumCatalog.yearlyTry,
        offer: PremiumCatalog.yearlyOfferTry,
      ),
      30,
    );
    expect(MembershipOffer.discountPercent(regular: 100, offer: 120), 0);
  });

  test('teklif ürünü satılabilir, yıllık sayılır ve Android base planı var', () {
    const id = RevenueCatIds.yearlyOfferProductId;
    expect(RevenueCatIds.canPurchaseInApp(id), true);
    expect(RevenueCatIds.allYearlyProductIds.contains(id), true);
    expect(PremiumCatalog.tryPriceFor(id), 174.99);
    expect(
      PremiumCatalog.storeQueryIds(id, android: true),
      [id, '$id:p1y'],
    );
  });
}
