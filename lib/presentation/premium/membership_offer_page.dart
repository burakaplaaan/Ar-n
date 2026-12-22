import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/analytics/arin_analytics.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_text_styles.dart';
import '../../core/constants/revenuecat_ids.dart';
import '../../core/firebase/firebase_bootstrap.dart';
import '../../data/models/purchase_result.dart' show PurchaseOutcomeX;
import '../../data/models/store_price_info.dart';
import '../../data/services/membership_offer_service.dart';
import '../../data/services/purchase_service.dart';
import '../../l10n/app_localizations.dart';
import '../shared/widgets/arin_top_toast.dart';
import 'membership_gate_page.dart';

/// 15 dakikalık tek seferlik aylık teklif. Satın alınırsa `true` ile kapanır.
class MembershipOfferPage extends ConsumerStatefulWidget {
  const MembershipOfferPage({
    required this.endsAt,
    required this.name,
    super.key,
  });

  final DateTime endsAt;
  final String name;

  @override
  ConsumerState<MembershipOfferPage> createState() =>
      _MembershipOfferPageState();
}

class _MembershipOfferPageState extends ConsumerState<MembershipOfferPage> {
  StorePriceInfo? _offer;
  StorePriceInfo? _regular;
  Timer? _ticker;
  Duration _left = Duration.zero;
  bool _busy = false;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _left = _remaining();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    unawaited(ArinAnalytics.log('membership_offer_view'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadPrices());
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Duration _remaining() {
    final left = widget.endsAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  void _tick() {
    if (!mounted) return;
    final left = _remaining();
    setState(() => _left = left);
    if (left == Duration.zero && !_busy) unawaited(_expire());
  }

  Future<void> _expire() async {
    if (_closing) return;
    _closing = true;
    _ticker?.cancel();
    unawaited(OfferLiveActivity.end());
    if (!mounted) return;
    showArinTopToast(context, AppLocalizations.of(context)!.membershipOfferExpired);
    Navigator.of(context).pop(false);
  }

  Future<void> _loadPrices() async {
    final service = ref.read(purchaseServiceProvider);
    final prices = await service.fetchStorePrices([
      RevenueCatIds.monthlyOfferProductId,
      RevenueCatIds.monthlyProductId,
    ]);
    if (!mounted) return;
    final offer = prices[RevenueCatIds.monthlyOfferProductId] ??
        StorePriceInfo.maybeCatalogFallback(
          RevenueCatIds.monthlyOfferProductId,
        );
    var regular = prices[RevenueCatIds.monthlyProductId];
    // İki fiyat farklı para biriminde olamaz; biri mağazadan, diğeri
    // katalogdan gelirse üstü çizili tutar ve yüzde anlamsız çıkar.
    if (regular?.currencyCode != offer?.currencyCode) {
      regular =
          StorePriceInfo.maybeCatalogFallback(RevenueCatIds.monthlyProductId);
    }
    if (regular?.currencyCode != offer?.currencyCode) regular = null;
    setState(() {
      _offer = offer;
      _regular = regular;
    });
  }

  Future<void> _purchase() async {
    if (_busy || _closing) return;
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
            RevenueCatIds.monthlyOfferProductId,
            l10n: l10n,
          );
      if (!mounted) return;
      if (result.isSuccess) {
        _closing = true;
        _ticker?.cancel();
        unawaited(ArinAnalytics.log('membership_offer_purchase'));
        unawaited(OfferLiveActivity.end());
        Navigator.of(context).pop(true);
        return;
      }
      if (!result.isCancelled) {
        final msg = result.userMessage;
        if (msg != null) showArinTopToast(context, msg);
      }
    } catch (_) {
      if (!mounted) return;
      showArinTopToast(context, l10n.premiumProductNotReadyError);
    } finally {
      if (mounted) setState(() => _busy = false);
      if (mounted && _remaining() == Duration.zero) unawaited(_expire());
    }
  }

  Future<void> _openUrl(String rawUrl) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      final ok = await launchUrl(
        Uri.parse(rawUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) showArinTopToast(context, l10n.premiumLinkOpenFailed);
    } catch (_) {
      if (!mounted) return;
      showArinTopToast(context, l10n.premiumLinkOpenFailed);
    }
  }

  static String _clock(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final offer = _offer;
    final regular = _regular;
    final percent = offer != null && regular != null
        ? MembershipOffer.discountPercent(
            regular: regular.price,
            offer: offer.price,
          )
        : 30;
    final offerPrice = offer?.priceString ?? '—';
    final perDayLine =
        offer == null ? null : MembershipGatePage.perDayLine(l10n, offer);
    final personal = widget.name.isEmpty
        ? l10n.membershipOfferPersonalPlain
        : l10n.membershipOfferPersonal(widget.name);

    return Scaffold(
      backgroundColor: const Color(0xFF07110C),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.7),
            radius: 1.2,
            colors: [Color(0xFF1F5A47), Color(0xFF07110C)],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsets.only(right: 6, top: 2),
                  child: IconButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.of(context).pop(false),
                    icon: Icon(
                      Icons.close_rounded,
                      color: Colors.white.withValues(alpha: 0.75),
                    ),
                    tooltip:
                        MaterialLocalizations.of(context).closeButtonTooltip,
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  children: [
                    Text(
                      l10n.membershipOfferEyebrow,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Georgia',
                        fontSize: 28,
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppColors.ornamentGold,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.ornamentGold
                                  .withValues(alpha: 0.4),
                              blurRadius: 20,
                            ),
                          ],
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 10,
                          ),
                          child: Text(
                            l10n.membershipOfferDiscount(percent),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (regular != null)
                      Text.rich(
                        TextSpan(
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.55),
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                          children: [
                            TextSpan(text: '${l10n.membershipOfferInstead} '),
                            TextSpan(
                              text: regular.priceString,
                              style: TextStyle(
                                decoration: TextDecoration.lineThrough,
                                decorationColor:
                                    Colors.white.withValues(alpha: 0.55),
                              ),
                            ),
                            TextSpan(text: l10n.membershipPerMonthSuffix),
                          ],
                        ),
                        textAlign: TextAlign.center,
                      ),
                    const SizedBox(height: 4),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: offerPrice,
                            style: const TextStyle(
                              fontSize: 46,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -1,
                            ),
                          ),
                          TextSpan(
                            text: l10n.membershipPerMonthSuffix,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: Colors.white.withValues(alpha: 0.7),
                            ),
                          ),
                        ],
                      ),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      personal,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodyMedium.copyWith(
                        color: AppColors.emeraldFaint,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 22),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                        child: Column(
                          children: [
                            for (final text in [
                              l10n.membershipOfferFeatureAll,
                              l10n.membershipOfferFeatureDaily,
                              l10n.membershipOfferFeatureAi,
                            ])
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.check_circle_rounded,
                                      color: AppColors.emeraldLight,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        text,
                                        style:
                                            AppTextStyles.bodyMedium.copyWith(
                                          color: Colors.white
                                              .withValues(alpha: 0.9),
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      l10n.membershipOfferRenewal(offerPrice),
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodyMedium.copyWith(
                        color: Colors.white.withValues(alpha: 0.5),
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 6, 22, 4),
                child: SizedBox(
                  width: double.infinity,
                  height: 56,
                  child: FilledButton(
                    onPressed: _busy || offer == null
                        ? null
                        : () => unawaited(_purchase()),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.emeraldLight,
                      disabledBackgroundColor:
                          AppColors.emeraldLight.withValues(alpha: 0.45),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.4,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            l10n.membershipOfferCta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                  ),
                ),
              ),
              if (perDayLine != null)
                Text(
                  perDayLine,
                  style: AppTextStyles.labelMedium.copyWith(
                    color: Colors.white.withValues(alpha: 0.62),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              const SizedBox(height: 10),
              _CountdownPill(
                label: l10n.membershipOfferEndsIn,
                clock: _clock(_left),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _SmallLink(
                    label: l10n.membershipGateTerms,
                    onTap: () => unawaited(
                      _openUrl(MembershipGatePage.termsOfUseUrl),
                    ),
                  ),
                  Text(
                    '·',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.35),
                    ),
                  ),
                  _SmallLink(
                    label: l10n.membershipGatePrivacy,
                    onTap: () => unawaited(
                      _openUrl(MembershipGatePage.privacyPolicyUrl),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }
}

class _CountdownPill extends StatelessWidget {
  const _CountdownPill({required this.label, required this.clock});

  final String label;
  final String clock;

  static const _red = Color(0xFFE5484D);

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _red.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: _red.withValues(alpha: 0.85), width: 1.4),
        boxShadow: [
          BoxShadow(
            color: _red.withValues(alpha: 0.28),
            blurRadius: 18,
            spreadRadius: 1,
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.timer_rounded, size: 20, color: _red),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                color: Color(0xFFFFB4B6),
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              clock,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w900,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SmallLink extends StatelessWidget {
  const _SmallLink({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white.withValues(alpha: 0.5),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        label,
        style: AppTextStyles.labelMedium.copyWith(
          color: Colors.white.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}
