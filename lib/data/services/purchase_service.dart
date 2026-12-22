// lib/data/services/purchase_service.dart
//
// RevenueCat üzerinden abonelik yönetimi.
// Tüm platform farkları bu katmanda gizlenir; UI sadece bu servisi çağırır.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

import '../../core/analytics/meta_app_events.dart';
import '../../core/constants/premium_catalog.dart';
import '../../core/constants/revenuecat_ids.dart';
import '../../core/errors/user_facing_error.dart';
import '../../l10n/app_localizations.dart';
import '../models/premium_entitlement.dart';
import '../models/purchase_result.dart';
import '../models/store_price_info.dart';

// ─── Provider ────────────────────────────────────────────────────────────────

final purchaseServiceProvider = Provider<PurchaseService>(
  (_) => PurchaseService(),
);

// ─── Service ─────────────────────────────────────────────────────────────────

class PurchaseService {
  // ── Init ──────────────────────────────────────────────────────────────────

  /// Purchases.configure() tamamlandığında true olur.
  /// Uygulama açılışında deferred startup'ta async olarak başlatıldığı için
  /// getLocalPremiumEntitlement() bu flag'i kontrol ederek RC hazır olana kadar bekler.
  static bool _isConfigured = false;
  static Future<void>? _configureFuture;

  /// Global callback for customer info updates (e.g. to invalidate provider)
  static void Function()? onCustomerInfoUpdated;

  /// Ana app bootstrap sırasında bir kez çağrılır.
  /// Firebase Auth ile oturum açık olan kullanıcı ID'si verilirse
  /// RevenueCat o ID ile ilişkilendirir (webhook'ta Firestore'a yazılır).
  static Future<void> initialize({String? firebaseUid}) async {
    if (!_isSupportedPlatform) return;
    if (_isConfigured) {
      if (firebaseUid != null && firebaseUid.isNotEmpty) {
        await _safeCall(() => Purchases.logIn(firebaseUid));
      }
      return;
    }
    if (_configureFuture != null) {
      try {
        await _configureFuture;
      } catch (e) {
        debugPrint('[PurchaseService] initialize wait error: $e');
      }
      if (firebaseUid != null && firebaseUid.isNotEmpty && _isConfigured) {
        await _safeCall(() => Purchases.logIn(firebaseUid));
      }
      return;
    }

    _configureFuture = () async {
      final apiKey = Platform.isAndroid
          ? RevenueCatIds.androidApiKey
          : RevenueCatIds.iosApiKey;

      await Purchases.setLogLevel(
        kReleaseMode ? LogLevel.error : LogLevel.debug,
      );

      final config = PurchasesConfiguration(apiKey);
      await Purchases.configure(config);
      Purchases.addCustomerInfoUpdateListener((_) {
        // App lifecycle boyunca (arka planda / anlık push ile) gelen abonelik değişikliklerini
        // dinleyip Premium state'i tazele.
        onCustomerInfoUpdated?.call();
      });
      _isConfigured = true;
    }();
    try {
      await _configureFuture;
    } catch (e) {
      _isConfigured = false;
      debugPrint('[PurchaseService] initialize error: $e');
    } finally {
      _configureFuture = null;
    }

    if (firebaseUid != null && firebaseUid.isNotEmpty && _isConfigured) {
      await _safeCall(() => Purchases.logIn(firebaseUid));
    }
  }

  // ── Offerings ─────────────────────────────────────────────────────────────

  /// RevenueCat'in aktif teklifini çeker.
  /// Dönen liste: [aylık Package, yıllık Package] (boş gelebilir).
  Future<List<Package>> fetchPackages() async {
    if (!_isSupportedPlatform) return [];
    try {
      final offerings = await Purchases.getOfferings();
      final current = offerings.current;
      if (current == null) return [];
      return current.availablePackages;
    } catch (e) {
      debugPrint('[PurchaseService] fetchPackages error: $e');
      return [];
    }
  }

  /// Verilen abonelik ürün ID'leri için mağazadan gerçek fiyat stringlerini çeker.
  /// Sadece Android'de anlamlıdır; RC hazır değilse max 2 sn bekler.
  /// Dönen map: { productId: priceString }. Bulunamayan ID'ler map'te yer almaz.
  Future<Map<String, String>> fetchProductPriceStrings(
    List<String> productIds,
    {ProductCategory productCategory = ProductCategory.subscription}
  ) async {
    if (!_isSupportedPlatform) return {};
    final ready = await _waitUntilConfigured();
    if (!ready) return {};
    try {
      final products = await Purchases.getProducts(
        productIds,
        productCategory: productCategory,
      );
      return {for (final p in products) p.identifier: p.priceString};
    } catch (e) {
      debugPrint('[PurchaseService] fetchProductPriceStrings error: $e');
      return {};
    }
  }

  Future<Map<String, StorePriceInfo>> fetchStorePrices(
    List<String> productIds, {
    ProductCategory productCategory = ProductCategory.subscription,
  }) async {
    if (!_isSupportedPlatform) return {};
    final ready = await _waitUntilConfigured();
    if (!ready) return {};
    try {
      final wanted = productIds
          .map(_baseProductId)
          .where((id) => id.isNotEmpty)
          .toSet();
      final asked = <String>{
        for (final id in wanted)
          ...PremiumCatalog.storeQueryIds(id, android: Platform.isAndroid),
      };
      final byBase = <String, StoreProduct>{};

      void ingest(Iterable<StoreProduct> products) {
        for (final product in products) {
          final base = _baseProductId(product.identifier);
          if (wanted.contains(base)) {
            byBase[base] = product;
          }
        }
      }

      // Android'de billing client ısınması için birkaç deneme.
      final attempts = Platform.isAndroid ? 3 : 1;
      for (var attempt = 0; attempt < attempts; attempt++) {
        try {
          ingest(
            await Purchases.getProducts(
              asked.toList(),
              productCategory: productCategory,
            ),
          );
        } catch (e) {
          debugPrint(
            '[PurchaseService] fetchStorePrices getProducts '
            'attempt ${attempt + 1} error: $e',
          );
        }
        if (byBase.length >= wanted.length) break;
        if (attempt < attempts - 1) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }

      if (byBase.length < wanted.length) {
        ingest(await _productsFromOfferings(wanted));
      }

      debugPrint(
        '[PurchaseService] fetchStorePrices($productCategory) '
        'asked=${asked.join(',')} got=${byBase.keys.join(',')}',
      );
      final trialDays = productCategory == ProductCategory.subscription
          ? await _eligibleFreeTrialDays(byBase)
          : const <String, int>{};
      return {
        for (final entry in byBase.entries)
          entry.key: StorePriceInfo(
            productId: entry.key,
            priceString: entry.value.priceString,
            price: entry.value.price,
            currencyCode: entry.value.currencyCode,
            freeTrialDays: trialDays[entry.key],
          ),
      };
    } catch (e) {
      debugPrint('[PurchaseService] fetchStorePrices error: $e');
      return {};
    }
  }

  Future<Map<String, StorePriceInfo>> fetchLifetimeStorePrices() {
    return fetchStorePrices(
      [RevenueCatIds.lifetimeProductId],
      productCategory: ProductCategory.nonSubscription,
    );
  }

  /// Ömür boyu Premium: tek seferlik (non-subscription) ürün.
  Future<PurchaseOutcome> purchaseLifetime({AppLocalizations? l10n}) {
    return purchaseSupportProduct(RevenueCatIds.lifetimeProductId, l10n: l10n);
  }

  // ── Purchase ──────────────────────────────────────────────────────────────

  /// Verilen productId için abonelik satın alma başlatır.
  /// Kullanıcı iptal ederse [PurchaseOutcome.cancelled] döner.
  Future<PurchaseOutcome> purchase(String productId, {AppLocalizations? l10n}) async {
    if (RevenueCatIds.isLegacyProductId(productId) ||
        !RevenueCatIds.canPurchaseInApp(productId)) {
      return PurchaseOutcome.error(
        l10n?.purchaseErrorLegacyPlan ??
            'Bu plan yeni satışa kapalı. Mevcut aboneler eski fiyatından devam eder.',
      );
    }
    if (!_isSupportedPlatform) {
      return PurchaseOutcome.error(l10n?.purchaseErrorNotSupported ?? 'Bu platformda satın alma desteklenmiyor.');
    }
    final ready = await _waitUntilConfigured();
    if (!ready) {
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    }

    // Offerings yerine doğrudan getProducts kullanılıyor.
    // Android'de ürün:basePlan (örn. arin_premium_yearly:p1y) de denenir.
    // Billing client bağlantısı için 3 deneme × 2 sn retry.
    final queryIds = PremiumCatalog.storeQueryIds(
      productId,
      android: Platform.isAndroid,
    );
    StoreProduct? product;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final products = await Purchases.getProducts(queryIds);
        debugPrint(
          '[PurchaseService] purchase getProducts($queryIds) attempt ${attempt + 1} → ${products.length} ürün',
        );
        product = _matchStoreProduct(products, productId);
        if (product != null) break;
      } catch (e) {
        debugPrint(
          '[PurchaseService] purchase getProducts($productId) attempt ${attempt + 1} error: $e',
        );
      }
      if (attempt < 2) await Future<void>.delayed(const Duration(seconds: 2));
    }
    product ??= _matchStoreProduct(
      await _productsFromOfferings({_baseProductId(productId)}),
      productId,
    );

    if (product == null) {
      return PurchaseOutcome.error(l10n?.purchaseErrorNotFound ?? 'Ürün bulunamadı. İnternet bağlantınızı kontrol edin.');
    }

    try {
      final result = await Purchases.purchase(
        PurchaseParams.storeProduct(
          product,
          productChangeInfo: await _playProductChange(productId),
        ),
      );
      var active = _hasPremium(result.customerInfo);
      if (!active) {
        // Entitlement webhook/edge cache gecikebilir. Hemen "başarısız" demek
        // yanlış, ama aktiflik doğrulanmadan "başarılı" demek de yanıltıcı.
        for (var attempt = 0; attempt < 3 && !active; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 2));
          final refreshed = await Purchases.getCustomerInfo();
          active = _hasPremium(refreshed);
        }
      }
      if (!active) {
        // Ödeme alındıktan sonra entitlement geç düşebilir (webhook/cache gecikmesi).
        // UI tarafı premiumConfirmed kontrolü yaptığı için başarı döndürüp akışı
        // "beklemede" mesajıyla yönetmek, yanlış hata/tekrar ödeme riskini azaltır.
        debugPrint(
          '[PurchaseService] purchase completed but entitlement not active yet; returning success.',
        );
      }
      _logMetaSubscription(product, result.customerInfo);
      return const PurchaseOutcome.success();
    } on PlatformException catch (e) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      if (code == PurchasesErrorCode.purchaseCancelledError) {
        return const PurchaseOutcome.cancelled();
      }
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    } catch (e) {
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    }
  }

  /// Play'de aylıktan yıllığa geçiş: yeni ücret hemen alınır, eski abonelik
  /// biter ve kalan günler yeni döneme eklenir. iOS bunu abonelik grubuyla
  /// kendisi yapar.
  Future<StoreProductChangeInfo?> _playProductChange(String productId) async {
    if (!Platform.isAndroid) return null;
    try {
      final info = await Purchases.getCustomerInfo();
      final active = info.entitlements.active[RevenueCatIds.premiumEntitlement];
      if (active == null || active.store != Store.playStore) return null;
      final old = RevenueCatIds.subscriptionToReplace(
        activeProductId: active.productIdentifier,
        newProductId: productId,
      );
      if (old == null) return null;
      return StoreProductChangeInfo(
        old,
        replacementMode: StoreReplacementMode.chargeFullPrice,
      );
    } catch (e) {
      debugPrint('[PurchaseService] product change lookup failed: $e');
      return null;
    }
  }

  // ── Support / Tip Purchase ────────────────────────────────────────────────

  /// Tek seferlik destek ürünü satın alır (Non-Consumable).
  /// Abonelikten farklı olarak doğrudan [productId] ile product fetch eder.
  Future<PurchaseOutcome> purchaseSupportProduct(String productId, {AppLocalizations? l10n}) async {
    if (RevenueCatIds.isLegacyProductId(productId) ||
        !RevenueCatIds.canPurchaseInApp(productId)) {
      return PurchaseOutcome.error(
        l10n?.purchaseErrorLegacyPlan ??
            'Bu plan yeni satışa kapalı. Mevcut aboneler eski fiyatından devam eder.',
      );
    }
    if (!_isSupportedPlatform) {
      return PurchaseOutcome.error(l10n?.purchaseErrorNotSupported ?? 'Bu platformda satın alma desteklenmiyor.');
    }
    final ready = await _waitUntilConfigured();
    if (!ready) {
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    }
    try {
      // Billing client bağlantısı configure'dan hemen sonra hazır olmayabilir.
      // 3 deneme, aralarında 2'şer saniye bekleme.
      // INAPP (tek seferlik) ürünler için ProductCategory.nonSubscription
      // şart; varsayılan subscription'dır ve INAPP ürünleri görmez.
      List<StoreProduct> products = [];
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          products = await Purchases.getProducts(
            [productId],
            productCategory: ProductCategory.nonSubscription,
          );
          debugPrint(
            '[PurchaseService] getProducts($productId) attempt ${attempt + 1} → ${products.length} ürün',
          );
        } catch (e) {
          debugPrint(
            '[PurchaseService] getProducts($productId) attempt ${attempt + 1} error: $e',
          );
        }
        if (products.isNotEmpty) break;
        if (attempt < 2) await Future<void>.delayed(const Duration(seconds: 2));
      }
      var product = _matchStoreProduct(products, productId);
      product ??= _matchStoreProduct(
        await _productsFromOfferings({_baseProductId(productId)}),
        productId,
      );
      if (product == null) {
        return PurchaseOutcome.error(l10n?.purchaseErrorNotFound ?? userFacingErrorMessage());
      }
      final result = await Purchases.purchase(
        PurchaseParams.storeProduct(product),
      );
      final baseId = _baseProductId(productId);
      var purchased = result.customerInfo.nonSubscriptionTransactions.any(
        (t) => _baseProductId(t.productIdentifier) == baseId,
      );
      if (!purchased) {
        // Non-subscription transaction listesi RC tarafında anlık gecikebilir.
        for (var attempt = 0; attempt < 3 && !purchased; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 2));
          final refreshed = await Purchases.getCustomerInfo();
          purchased = refreshed.nonSubscriptionTransactions.any(
            (t) => _baseProductId(t.productIdentifier) == baseId,
          );
        }
      }
      if (!purchased) {
        debugPrint(
          '[PurchaseService] support purchase verification still pending for $productId; returning success to prevent duplicate charges.',
        );
      }
      _logMetaPurchase(product, result.customerInfo);
      return const PurchaseOutcome.success();
    } on PlatformException catch (e) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      debugPrint('[PurchaseService] PlatformException: ${e.message} | code: ${code.name}');
      if (code == PurchasesErrorCode.purchaseCancelledError) {
        return const PurchaseOutcome.cancelled();
      }
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    } catch (e) {
      debugPrint('[PurchaseService] Unexpected error: $e');
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    }
  }

  // ── Restore ───────────────────────────────────────────────────────────────

  /// Önceki satın alımları geri yükler.
  Future<PurchaseOutcome> restorePurchases({AppLocalizations? l10n}) async {
    if (!_isSupportedPlatform) {
      return PurchaseOutcome.error(l10n?.purchaseErrorNotSupported ?? 'Bu platformda desteklenmiyor.');
    }
    final ready = await _waitUntilConfigured();
    if (!ready) {
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    }
    try {
      final info = await Purchases.restorePurchases();
      return _hasPremium(info)
          ? const PurchaseOutcome.success()
          : const PurchaseOutcome.notFound();
    } on PlatformException catch (e) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      if (code == PurchasesErrorCode.purchaseCancelledError) {
        return const PurchaseOutcome.cancelled();
      }
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    } catch (e) {
      return PurchaseOutcome.error(userFacingErrorMessage(l10n));
    }
  }

  // ── Customer info ─────────────────────────────────────────────────────────

  /// Cihaz üzerindeki anlık premium durumunu döner (Firestore'dan bağımsız).
  Future<bool> isPremiumLocally() async {
    if (!_isSupportedPlatform || !_isConfigured) return false;
    try {
      final info = await Purchases.getCustomerInfo();
      return _hasPremium(info);
    } catch (_) {
      return false;
    }
  }

  /// Cihaz üzerindeki anlık premium durumunu productId ile birlikte döner.
  /// Uygulama yeniden başlatıldığında RC henüz configure edilmemiş olabilir;
  /// bu durumda max 2 sn RC'nin hazır olmasını bekler, sonra Firestore fallback'e düşer.
  Future<PremiumEntitlement?> getLocalPremiumEntitlement({
    String? expectedFirebaseUid,
  }) async {
    if (!_isSupportedPlatform) return null;
    // RC configure edilmeden getCustomerInfo() çağrısı exception fırlatır.
    // App restart'ta deferred startup tamamlanmadan burada olunabilir; 2 sn bekle.
    for (var i = 0; i < 2 && !_isConfigured; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (!_isConfigured) return null;
    try {
      final appUserId = await Purchases.appUserID;
      final info = await Purchases.getCustomerInfo();
      if (expectedFirebaseUid != null && expectedFirebaseUid.isNotEmpty) {
        final rcUserId = appUserId.trim();
        // Anonim RC kullanıcısı veya UID uyuşmazlığı varsa fallback iptal
        if (rcUserId.isEmpty || 
            rcUserId.startsWith('\$RCAnonymousID:') || 
            rcUserId != expectedFirebaseUid) {
          debugPrint(
            '[PurchaseService] local entitlement ignored due to RC identity mismatch. '
            'expected=$expectedFirebaseUid rc=$rcUserId',
          );
          return null;
        }
      }
      final entitlement =
          info.entitlements.active[RevenueCatIds.premiumEntitlement];
      if (entitlement != null && entitlement.isActive) {
        return PremiumEntitlement(
          active: true,
          productId: entitlement.productIdentifier,
          source: 'revenuecat_local',
          expiresAt: entitlement.expirationDate != null
              ? DateTime.tryParse(entitlement.expirationDate!)
              : null,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ── User Identity ─────────────────────────────────────────────────────────

  /// Oturum açıldığında çağrılır; RevenueCat cihaz ID'sini Firebase UID ile eşler.
  static Future<void> loginUser(String firebaseUid) async {
    if (!_isSupportedPlatform) return;
    await initialize();
    if (!_isConfigured) {
      throw StateError('RevenueCat başlatılamadı (login).');
    }
    try {
      await Purchases.logIn(firebaseUid);
    } catch (e) {
      debugPrint('[PurchaseService] loginUser error: $e');
      throw StateError('RevenueCat kullanıcı eşleme hatası.');
    }
  }

  /// Oturum kapandığında çağrılır; RevenueCat anonim ID'ye döner.
  static Future<void> logoutUser() async {
    if (!_isSupportedPlatform) return;
    if (!_isConfigured && _configureFuture == null) {
      await initialize();
    } else if (!_isConfigured && _configureFuture != null) {
      try {
        await _configureFuture;
      } catch (e) {
        debugPrint('[PurchaseService] logout wait error: $e');
      }
    }
    if (!_isConfigured) {
      throw StateError('RevenueCat başlatılamadı (logout).');
    }
    try {
      await Purchases.logOut();
    } catch (e) {
      debugPrint('[PurchaseService] logoutUser error: $e');
      throw StateError('RevenueCat oturumu kapatılamadı.');
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  static bool get _isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static String _baseProductId(String productId) {
    final idx = productId.indexOf(':');
    if (idx <= 0) return productId;
    return productId.substring(0, idx);
  }

  static StoreProduct? _matchStoreProduct(
    Iterable<StoreProduct> products,
    String productId,
  ) {
    final wanted = _baseProductId(productId);
    for (final product in products) {
      if (_baseProductId(product.identifier) == wanted) return product;
    }
    return null;
  }

  static Future<List<StoreProduct>> _productsFromOfferings(
    Set<String> wantedBaseIds,
  ) async {
    if (wantedBaseIds.isEmpty) return const [];
    try {
      final offerings = await Purchases.getOfferings();
      final found = <String, StoreProduct>{};
      for (final offering in offerings.all.values) {
        for (final package in offering.availablePackages) {
          final product = package.storeProduct;
          final base = _baseProductId(product.identifier);
          if (wantedBaseIds.contains(base)) {
            found[base] = product;
          }
        }
      }
      return found.values.toList();
    } catch (e) {
      debugPrint('[PurchaseService] offerings fallback error: $e');
      return const [];
    }
  }

  /// Kullanıcının gerçekten hak kazandığı ücretsiz deneme günlerini döner.
  ///
  /// Android: Play yalnızca kullanıcının uygun olduğu teklifleri döndürür;
  /// satın alma `defaultOption` ile yapıldığı için onun ücretsiz aşaması esas.
  /// iOS: tanıtım teklifi ürüne bağlıdır, uygunluk RevenueCat'e ayrıca sorulur.
  /// Uygunluk doğrulanamazsa deneme gösterilmez (yanlış vaat vermemek için).
  static Future<Map<String, int>> _eligibleFreeTrialDays(
    Map<String, StoreProduct> byBase,
  ) async {
    final candidates = <String, int>{};
    for (final entry in byBase.entries) {
      final days = _storeFreeTrialDays(entry.value);
      if (days != null) candidates[entry.key] = days;
    }
    if (candidates.isEmpty || Platform.isAndroid) return candidates;
    try {
      final ids = [for (final key in candidates.keys) byBase[key]!.identifier];
      final eligibility =
          await Purchases.checkTrialOrIntroductoryPriceEligibility(ids);      candidates.removeWhere((base, _) {
        final status = eligibility[byBase[base]!.identifier]?.status;
        return status != IntroEligibilityStatus.introEligibilityStatusEligible;
      });
      return candidates;
    } catch (e) {
      debugPrint('[PurchaseService] trial eligibility error: $e');
      return const {};
    }
  }

  static int? _storeFreeTrialDays(StoreProduct product) {
    if (Platform.isAndroid) {
      final period = product.defaultOption?.freePhase?.billingPeriod;
      if (period == null) return null;
      return StorePriceInfo.trialPeriodToDays(
        unit: period.unit.name,
        value: period.value,
      );
    }
    final intro = product.introductoryPrice;
    if (intro == null || intro.price > 0) return null;
    return StorePriceInfo.trialPeriodToDays(
      unit: intro.periodUnit.name,
      value: intro.periodNumberOfUnits * (intro.cycles < 1 ? 1 : intro.cycles),
    );
  }

  bool _hasPremium(CustomerInfo info) {
    return info.entitlements.active
        .containsKey(RevenueCatIds.premiumEntitlement);
  }

  static Future<void> _safeCall(Future<dynamic> Function() fn) async {
    try {
      await fn();
    } catch (e) {
      debugPrint('[PurchaseService] _safeCall error: $e');
    }
  }

  Future<bool> _waitUntilConfigured() async {
    if (_isConfigured) return true;
    // Onboarding bitmeden deferred startup RevenueCat'i başlatmaz.
    // Kapı ekranı satın alabilsin diye configure'u burada başlat.
    try {
      await initialize();
    } catch (e) {
      debugPrint('[PurchaseService] configure wait error: $e');
    }
    return _isConfigured;
  }

  void _logMetaSubscription(StoreProduct product, CustomerInfo info) {
    if (!Platform.isAndroid) return;
    final orderId = info.originalAppUserId.isNotEmpty
        ? '${info.originalAppUserId}_${product.identifier}_${DateTime.now().millisecondsSinceEpoch}'
        : '${product.identifier}_${DateTime.now().millisecondsSinceEpoch}';
    final entitlement = info.entitlements.active[RevenueCatIds.premiumEntitlement];
    final startedTrial = entitlement?.periodType == PeriodType.trial ||
        (entitlement == null && _storeFreeTrialDays(product) != null);
    if (startedTrial) {
      // Deneme başlangıcında para alınmaz; Subscribe/Purchase gönderilirse Meta
      // her denemeyi tam fiyatlı satış sayar.
      unawaited(
        MetaAppEvents.logAndroidStartTrial(
          orderId: orderId,
          currency: product.currencyCode,
          predictedValue: product.price,
        ),
      );
      return;
    }
    unawaited(
      MetaAppEvents.logAndroidSubscribe(
        price: product.price,
        currency: product.currencyCode,
        orderId: orderId,
      ),
    );
    unawaited(
      MetaAppEvents.logAndroidPurchase(
        amount: product.price,
        currency: product.currencyCode,
        orderId: orderId,
        productId: product.identifier,
      ),
    );
  }

  void _logMetaPurchase(StoreProduct product, CustomerInfo info) {
    if (!Platform.isAndroid) return;
    final orderId = info.originalAppUserId.isNotEmpty
        ? '${info.originalAppUserId}_${product.identifier}_${DateTime.now().millisecondsSinceEpoch}'
        : '${product.identifier}_${DateTime.now().millisecondsSinceEpoch}';
    unawaited(
      MetaAppEvents.logAndroidPurchase(
        amount: product.price,
        currency: product.currencyCode,
        orderId: orderId,
        productId: product.identifier,
      ),
    );
  }
}
