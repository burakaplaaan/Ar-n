import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_text_styles.dart';
import '../../l10n/app_localizations.dart';

/// Anketteki cevaplar. `id` analitik ve kayıt için sabittir.
enum MembershipSurveyAnswer {
  price('price'),
  compare('compare'),
  unsure('unsure'),
  usage('usage'),
  explore('explore'),
  noSubscription('no_subscription');

  const MembershipSurveyAnswer(this.id);
  final String id;

  String label(AppLocalizations l10n) => switch (this) {
        price => l10n.membershipSurveyPrice,
        compare => l10n.membershipSurveyCompare,
        unsure => l10n.membershipSurveyUnsure,
        usage => l10n.membershipSurveyUsage,
        explore => l10n.membershipSurveyExplore,
        noSubscription => l10n.membershipSurveyNoSubscription,
      };
}

class MembershipSurveyResult {
  const MembershipSurveyResult({required this.seeOffer, this.answer});

  final bool seeOffer;
  final MembershipSurveyAnswer? answer;
}

/// Ödeme penceresinden vazgeçince açılan kısa anket.
Future<MembershipSurveyResult> showMembershipSurveySheet(
  BuildContext context,
) async {
  final result = await showModalBottomSheet<MembershipSurveyResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => const _SurveySheet(),
  );
  return result ?? const MembershipSurveyResult(seeOffer: false);
}

class _SurveySheet extends StatefulWidget {
  const _SurveySheet();

  @override
  State<_SurveySheet> createState() => _SurveySheetState();
}

class _SurveySheetState extends State<_SurveySheet> {
  MembershipSurveyAnswer? _selected;

  void _close({required bool seeOffer}) {
    Navigator.of(context).pop(
      MembershipSurveyResult(seeOffer: seeOffer, answer: _selected),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0E1B15),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        10,
        20,
        16 + MediaQuery.of(context).viewPadding.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: IconButton(
              onPressed: () => _close(seeOffer: false),
              icon: Icon(
                Icons.close_rounded,
                color: Colors.white.withValues(alpha: 0.7),
              ),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            ),
          ),
          Text(
            l10n.membershipSurveyTitle,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: 'Georgia',
              fontSize: 24,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.membershipSurveySubtitle,
            textAlign: TextAlign.center,
            style: AppTextStyles.bodyMedium.copyWith(
              color: Colors.white.withValues(alpha: 0.6),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 18),
          for (final answer in MembershipSurveyAnswer.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _AnswerTile(
                label: answer.label(l10n),
                selected: _selected == answer,
                onTap: () => setState(() => _selected = answer),
              ),
            ),
          const SizedBox(height: 10),
          SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: () => _close(seeOffer: true),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.emeraldLight,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Text(
                l10n.membershipSurveySeeOffer,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => _close(seeOffer: false),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white.withValues(alpha: 0.6),
            ),
            child: Text(
              l10n.membershipSurveyNotNow,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnswerTile extends StatelessWidget {
  const _AnswerTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final border = selected
        ? AppColors.emeraldLight
        : Colors.white.withValues(alpha: 0.1);
    return Material(
      color: selected
          ? AppColors.emeraldLight.withValues(alpha: 0.14)
          : Colors.white.withValues(alpha: 0.05),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: border, width: selected ? 1.5 : 1),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: AppTextStyles.bodyMedium.copyWith(
                    color: Colors.white.withValues(alpha: 0.92),
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 20,
                color: selected
                    ? AppColors.emeraldLight
                    : Colors.white.withValues(alpha: 0.35),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
