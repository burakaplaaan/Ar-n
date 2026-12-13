import 'dart:async';
import 'dart:io' show Platform;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/analytics/arin_analytics.dart';
import '../../core/firebase/firebase_bootstrap.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_text_styles.dart';
import '../../core/constants/profile_prefs_keys.dart';
import '../../core/constants/revenuecat_ids.dart';
import '../../core/providers/shared_preferences_provider.dart';
import '../../core/router/app_router.dart';
import '../../core/router/app_router_refresh.dart';
import '../../data/models/purchase_result.dart' show PurchaseOutcomeX;
import '../../data/models/store_price_info.dart';
import '../../data/services/fcm_token_service.dart';
import '../../data/services/membership_offer_service.dart';
import '../../data/services/purchase_service.dart';
import '../../data/services/startup_permission_policy.dart';
import '../../l10n/app_localizations.dart';
import '../shared/providers/user_profile_providers.dart';
import '../shared/widgets/arin_top_toast.dart';
import 'membership_offer_page.dart';
import 'membership_offer_survey_sheet.dart';

/// Yeni kurulumun son kapısı. Kapanmaz. Eski kurulumlarda açılmaz.
class MembershipGatePage extends ConsumerStatefulWidget {
  const MembershipGatePage({super.key});

  static const privacyPolicyUrl = 'https://arinapp-7b136.web.app/privacy';
  static const termsOfUseUrl = 'https://arinapp-7b136.web.app/terms.html';

  @override
  ConsumerState<MembershipGatePage> createState() => _MembershipGatePageState();
}

class _MembershipGatePageState extends ConsumerState<MembershipGatePage>
    with WidgetsBindingObserver {
  static const _compareTry = '999,99 ₺';

  StorePriceInfo? _yearly;
  bool _busy = false;
  bool _entering = false;
  bool _offerOpen = false;

  /// Süren teklifin kalan süresi; teklif yoksa ya da bittiyse null.
  Duration? _offerLeft;
  Timer? _offerTicker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadPrice());
      unawaited(_resumeOfferIfActive());
    });
    _refreshOfferLeft();
    _offerTicker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshOfferLeft(),
    );
  }

  @override
  void dispose() {
    _offerTicker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _refreshOfferLeft() {
    if (!mounted) return;
    final end = MembershipOffer.endsAt(ref.read(sharedPreferencesProvider));
    Duration? left;
    if (end != null) {
      final d = end.difference(DateTime.now());
      if (d > Duration.zero) left = d;
    }
    if (left?.inSeconds == _offerLeft?.inSeconds) return;
    setState(() => _offerLeft = left);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Dinamik Ada'ya dokunup dönen kullanıcı teklif ekranına geri gelir.
    if (state == AppLifecycleState.resumed) {
      unawaited(_resumeOfferIfActive());
    }
  }

  String _displayName() {
    final prefs = ref.read(sharedPreferencesProvider);
    return prefs.getString(kOnboardingDisplayNameKey)?.trim() ?? '';
  }

  /// Süresi dolmamış bir teklif varsa (uygulama yeniden açıldı ya da
  /// Dinamik Ada'dan dönüldü) teklif ekranını tekrar gösterir.
  Future<void> _resumeOfferIfActive() async {
    if (!mounted || _busy || _entering || _offerOpen) return;
    final prefs = ref.read(sharedPreferencesProvider);
    if (MembershipOffer.isActive(prefs)) {
      await _openOffer();
    } else if (MembershipOffer.wasStarted(prefs)) {
      unawaited(OfferLiveActivity.end());
    }
  }

  /// Ödeme penceresi kapatıldı: teklif hiç başlamadıysa anket, sürüyorsa
  /// doğrudan teklif. Süresi dolmuş teklif bir daha gösterilmez.
  Future<void> _onPurchaseCancelled() async {
    if (!mounted || _entering || _offerOpen) return;
    final prefs = ref.read(sharedPreferencesProvider);
    if (MembershipOffer.isActive(prefs)) {
      await _openOffer();
      return;
    }
    if (MembershipOffer.wasStarted(prefs)) return;

    final result = await showMembershipSurveySheet(context);
    final answer = result.answer;
    if (answer != null) {
      await prefs.setString(kMembershipOfferSurveyAnswerKey, answer.id);
    }
    unawaited(
      ArinAnalytics.log('membership_offer_survey', {
        'answer': answer?.id ?? 'none',
        'see_offer': result.seeOffer ? 1 : 0,
      }),
    );
    if (!mounted || !result.seeOffer) return;
    await _startOffer();
  }

  Future<void> _startOffer() async {
    final prefs = ref.read(sharedPreferencesProvider);
    final endsAt = await MembershipOffer.start(prefs);
    final startedAt = MembershipOffer.startedAt(prefs) ?? DateTime.now();
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    const fallbackPrice = '174,99 ₺';
    var price = fallbackPrice;
    var percent = 30;
    try {
      final prices = await ref.read(purchaseServiceProvider).fetchStorePrices([
        RevenueCatIds.yearlyOfferProductId,
        RevenueCatIds.yearlyProductId,
      ]);
      final offer = prices[RevenueCatIds.yearlyOfferProductId];
      final regular = prices[RevenueCatIds.yearlyProductId] ?? _yearly;
      if (offer != null) {
        price = offer.priceString;
        if (regular != null) {
          final p = MembershipOffer.discountPercent(
            regular: regular.price,
            offer: offer.price,
          );
          if (p > 0) percent = p;
        }
      }
    } catch (_) {}
    unawaited(
      OfferLiveActivity.start(
        startedAt: startedAt,
        endsAt: endsAt,
        title: l10n.membershipOfferLiveTitle,
        body: l10n.membershipOfferLiveBody(price),
        badge: l10n.membershipOfferLiveBadge(percent),
        remainingLabel: l10n.membershipOfferLiveRemaining,
        expiredLabel: l10n.membershipOfferLiveExpired,
      ),
    );
    if (!mounted) return;
    await _openOffer();
  }

  Future<void> _openOffer() async {
    if (_offerOpen || !mounted) return;
    final prefs = ref.read(sharedPreferencesProvider);
    final endsAt = MembershipOffer.endsAt(prefs);
    if (endsAt == null || !DateTime.now().isBefore(endsAt)) return;
    _offerOpen = true;
    final purchased = await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => MembershipOfferPage(
          endsAt: endsAt,
          name: _displayName(),
        ),
      ),
    );
    _offerOpen = false;
    if (!mounted) return;
    if (purchased == true) await _enterApp();
  }

  Future<void> _loadPrice() async {
    final service = ref.read(purchaseServiceProvider);
    final prices = await service.fetchStorePrices([
      RevenueCatIds.yearlyProductId,
    ]);
    final info = prices[RevenueCatIds.yearlyProductId] ??
        StorePriceInfo.maybeCatalogFallback(RevenueCatIds.yearlyProductId);
    if (!mounted) return;
    setState(() => _yearly = info);
  }

  Future<void> _purchase() async {
    if (_busy || _entering) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    try {
      final user = isFirebaseReady ? FirebaseAuth.instance.currentUser : null;
      if (user != null) {
        try {
          await PurchaseService.loginUser(user.uid);
        } catch (_) {}
      }
      final result = await ref.read(purchaseServiceProvider).purchase(
            RevenueCatIds.yearlyProductId,
            l10n: l10n,
          );
      if (!mounted) return;
      if (result.isSuccess) {
        await _enterApp();
      } else if (result.isCancelled) {
        if (mounted) setState(() => _busy = false);
        await _onPurchaseCancelled();
      } else {
        final msg = result.userMessage;
        if (msg != null) showArinTopToast(context, msg);
      }
    } catch (_) {
      if (!mounted) return;
      showArinTopToast(context, l10n.premiumProductNotReadyError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy || _entering) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    try {
      final user = isFirebaseReady ? FirebaseAuth.instance.currentUser : null;
      if (user != null) {
        try {
          await PurchaseService.loginUser(user.uid);
        } catch (_) {}
      }
      final result = await ref
          .read(purchaseServiceProvider)
          .restorePurchases(l10n: l10n);
      if (!mounted) return;
      if (!result.isSuccess) {
        final msg = result.userMessage;
        if (msg != null && !result.isCancelled) {
          showArinTopToast(context, msg);
        }
        return;
      }
      final local = await ref.read(purchaseServiceProvider).isPremiumLocally();
      if (!mounted) return;
      if (local) {
        await _enterApp();
      } else {
        showArinTopToast(context, l10n.premiumNoActiveSubscription);
      }
    } catch (_) {
      if (!mounted) return;
      showArinTopToast(context, l10n.premiumProductNotReadyError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enterApp() async {
    if (_entering) return;
    _entering = true;
    unawaited(OfferLiveActivity.end());
    final prefs = ref.read(sharedPreferencesProvider);
    final name = prefs.getString(kOnboardingDisplayNameKey)?.trim() ?? '';
    await prefs.setBool(profileNameLockedByUserKey, name.isNotEmpty);
    await prefs.setBool(kAppTourPendingKey, true);
    await prefs.setBool(kAppTourCompletedKey, false);
    await prefs.setBool('onboarding_completed', true);
    await FcmTokenService.markBroadcastPermissionPromptHandled();
    if (!mounted) return;
    try {
      await ref.read(userProfileProvider.notifier).saveProfile(
            name: name.isEmpty ? null : name,
            gender: null,
            moodTags: const [],
            sectorTags: const [],
            needTags: const [],
          );
    } catch (_) {}
    await prefs.setBool(kMembershipGatePendingKey, false);
    unawaited(ArinAnalytics.log('onboarding_complete'));
    ref.read(appRouterRefreshProvider).notifyAuthOrOnboarding();
    if (!mounted) return;
    context.go(AppRoutes.appPrepare);
  }

  Future<void> _openUrl(String rawUrl) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      final ok = await launchUrl(
        Uri.parse(rawUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        showArinTopToast(context, l10n.premiumLinkOpenFailed);
      }
    } catch (_) {
      if (!mounted) return;
      showArinTopToast(context, l10n.premiumLinkOpenFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final prefs = ref.watch(sharedPreferencesProvider);
    final name = prefs.getString(kOnboardingDisplayNameKey)?.trim() ?? '';
    final greeting = name.isEmpty
        ? l10n.membershipGateGreetingPlain
        : l10n.membershipGateGreeting(name);
    final storeLine = !kIsWeb && Platform.isAndroid
        ? l10n.membershipGateGoogle
        : l10n.membershipGateApple;
    final yearly = _yearly;
    final priceLabel = yearly?.priceString ?? '—';
    final showCompare = yearly == null ||
        yearly.currencyCode.toUpperCase() == 'TRY' ||
        yearly.currencyCode.toUpperCase() == 'TL';
    // Deneme yalnızca mağaza kullanıcının uygun olduğunu doğruladıysa gösterilir.
    final trialDays =
        yearly != null && yearly.hasFreeTrial ? yearly.freeTrialDays : null;
    final perDayLine = _perDayLine(l10n, yearly);
    const features = <String Function(AppLocalizations)>[
      _prayer,
      _zikir,
      _ai,
      _growth,
      _ads,
    ];

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFF07110C),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -0.85),
              radius: 1.15,
              colors: [
                Color(0xFF1B4D3E),
                Color(0xFF07110C),
              ],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
            Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(22, 18, 22, 8),
                    children: [
                      const _GateMark(),
                      const SizedBox(height: 16),
                      Text(
                        greeting,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: 'Georgia',
                          fontSize: 32,
                          height: 1.15,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        l10n.membershipGateBody,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodyMedium.copyWith(
                          color: Colors.white.withValues(alpha: 0.72),
                          fontSize: 15,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 18),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                          child: Column(
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  l10n.membershipGateIncludes,
                                  style: AppTextStyles.labelLarge.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              for (final feature in features)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 7),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.check_rounded,
                                        color: AppColors.emeraldLight,
                                        size: 18,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          feature(l10n),
                                          style: AppTextStyles.bodyMedium
                                              .copyWith(
                                            color: Colors.white
                                                .withValues(alpha: 0.9),
                                            fontSize: 14.5,
                                            height: 1.25,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              const SizedBox(height: 10),
                              if (trialDays != null) ...[
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: AppColors.emeraldLight,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 6,
                                    ),
                                    child: Text(
                                      l10n.membershipGateTrialBadge(trialDays),
                                      style: AppTextStyles.labelLarge.copyWith(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                              ],
                              if (showCompare)
                                Text(
                                  _compareTry,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.42),
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    decoration: TextDecoration.lineThrough,
                                    decorationColor:
                                        Colors.white.withValues(alpha: 0.42),
                                  ),
                                ),
                              const SizedBox(height: 4),
                              Text(
                                priceLabel,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 40,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.8,
                                ),
                              ),
                              const SizedBox(height: 8),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: AppColors.emeraldLight
                                      .withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 5,
                                  ),
                                  child: Text(
                                    perDayLine,
                                    style: AppTextStyles.labelMedium.copyWith(
                                      color: AppColors.emeraldLight,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                trialDays != null
                                    ? l10n.membershipGateTrialRenewal(
                                        trialDays,
                                        priceLabel,
                                      )
                                    : l10n.membershipGateRenewal,
                                textAlign: TextAlign.center,
                                style: AppTextStyles.bodyMedium.copyWith(
                                  color: Colors.white.withValues(alpha: 0.55),
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_offerLeft != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 4, 22, 4),
                    child: _OfferReturnButton(
                      title: l10n.membershipGateOfferStill,
                      action: l10n.membershipSurveySeeOffer,
                      clock: _clock(_offerLeft!),
                      onTap: _busy ? null : () => unawaited(_openOffer()),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 8, 22, 4),
                  child: SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: FilledButton(
                      onPressed: _busy ? null : () => unawaited(_purchase()),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.emeraldLight,
                        disabledBackgroundColor:
                            AppColors.emeraldLight.withValues(alpha: 0.45),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              trialDays != null
                                  ? l10n.membershipGateTrialCta(trialDays)
                                  : l10n.membershipGateCta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Icon(Icons.arrow_forward_rounded, size: 20),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  storeLine,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.labelMedium.copyWith(
                    color: Colors.white.withValues(alpha: 0.45),
                  ),
                ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _Link(
                        label: l10n.membershipGateTerms,
                        onTap: () => unawaited(
                          _openUrl(MembershipGatePage.termsOfUseUrl),
                        ),
                      ),
                      _dot(),
                      _Link(
                        label: l10n.membershipGatePrivacy,
                        onTap: () => unawaited(
                          _openUrl(MembershipGatePage.privacyPolicyUrl),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ),
                Positioned(
                  top: 0,
                  right: 8,
                  child: TextButton(
                    onPressed: _busy ? null : () => unawaited(_restore()),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white.withValues(alpha: 0.9),
                      backgroundColor: Colors.white.withValues(alpha: 0.1),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    child: Text(
                      l10n.premiumRestorePurchasesLabel,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// "Günde yalnızca 68 kuruş". TRY dışı para birimlerinde "yılda bir kez".
  static String _perDayLine(AppLocalizations l10n, StorePriceInfo? yearly) {
    if (yearly == null || yearly.price <= 0) return l10n.membershipGatePerYear;
    final code = yearly.currencyCode.toUpperCase();
    if (code != 'TRY' && code != 'TL') return l10n.membershipGatePerYear;
    final perDay = yearly.price / 365;
    if (perDay >= 1) {
      return l10n.membershipGatePerDay(yearly.formatAmount(perDay));
    }
    final kurus = (perDay * 100).floor();
    return l10n.membershipGatePerDay(l10n.membershipGatePerDayKurus(kurus));
  }

  static String _clock(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final sec = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$sec';
  }

  Widget _dot() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        '·',
        style: TextStyle(color: Colors.white.withValues(alpha: 0.35)),
      ),
    );
  }
}

class _GateMark extends StatelessWidget {
  const _GateMark();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.14),
          ),
        ),
        child: const ClipOval(
          child: Image(
            image: AssetImage('assets/branding/app_icon_1024.png'),
            fit: BoxFit.cover,
          ),
        ),
      ),
    );
  }
}

String _prayer(AppLocalizations l10n) => l10n.membershipGateBenefitPrayer;
String _zikir(AppLocalizations l10n) => l10n.membershipGateBenefitZikir;
String _ai(AppLocalizations l10n) => l10n.membershipGateBenefitAi;
String _growth(AppLocalizations l10n) => l10n.membershipGateBenefitGrowth;
String _ads(AppLocalizations l10n) => l10n.membershipGateBenefitAds;

class _Link extends StatelessWidget {
  const _Link({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white.withValues(alpha: 0.55),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        label,
        style: AppTextStyles.labelMedium.copyWith(
          color: Colors.white.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}


/// Teklif ekranı X ile kapatıldıysa, süre bitene kadar ödeme ekranında
/// teklife geri dönme butonu.
class _OfferReturnButton extends StatelessWidget {
  const _OfferReturnButton({
    required this.title,
    required this.action,
    required this.clock,
    required this.onTap,
  });

  final String title;
  final String action;
  final String clock;
  final VoidCallback? onTap;

  static const _red = Color(0xFFE5484D);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _red.withValues(alpha: 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: _red.withValues(alpha: 0.8), width: 1.2),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              const Icon(Icons.card_giftcard_rounded, color: _red, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        const Icon(
                          Icons.timer_rounded,
                          size: 14,
                          color: Color(0xFFFFB4B6),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          clock,
                          style: const TextStyle(
                            color: Color(0xFFFFB4B6),
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: _red,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        action,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.arrow_forward_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
