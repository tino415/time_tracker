import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/plan_alert_service.dart';
import '../../data/plan_book.dart';
import '../../data/providers.dart';
import '../../domain/plan_day.dart';
import '../../format.dart';
import '../now_page.dart';
import 'neo.dart';
import 'plan_actions.dart';
import 'plan_line_sheet.dart';
import 'routine_chips.dart';

/// Next on the Now screen: the card, and the way to the rest of the plan.
class NextSection extends ConsumerWidget {
  const NextSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(planBookProvider);
    if (book == null) return const SizedBox.shrink();
    return SecondTicker(
      period: const Duration(minutes: 1),
      builder: (context, now) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NeoSectionHeader('Next'),
          const SizedBox(height: 12),
          NextCard(
            book: book,
            day: book.todayAt(now),
            footer: _Footer(book: book, now: now),
          ),
          const SizedBox(height: 22),
        ],
      ),
    );
  }
}

/// What comes next today, with the two ways to start it.
class NextCard extends ConsumerWidget {
  const NextCard({super.key, required this.book, required this.day, this.handle, this.footer});

  final PlanBook book;
  final PlannedDay day;

  /// What the card is moved by in the list of the plan. Elsewhere it offers to
  /// drop the line instead.
  final Widget? handle;
  final Widget? footer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watched before it is needed, so the answer is known by the tap that starts.
    ref.watch(planAlertAccessProvider);
    final next = day.next;
    return Container(
      key: const ValueKey('next-card'),
      decoration: neo(context).card(shadowOffset: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (next == null) _nothing(context, ref) else ..._line(context, ref, next),
          ?footer,
        ],
      ),
    );
  }

  Widget _nothing(BuildContext context, WidgetRef ref) {
    final left = book.leftAt(day.now);
    final routines = footer == null || day.lines.isNotEmpty
        ? const <Widget>[]
        : routineChips(ref, toToday: true);
    return Padding(
      padding: const EdgeInsets.all(11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            day.lines.isEmpty ? 'Nothing planned today' : 'Nothing left today',
            style: mono(context, size: 15, weight: FontWeight.w800),
          ),
          if (left != null && footer != null)
            Text(leftText(left, day.now), style: mono(context, size: 12, weight: FontWeight.w700)),
          if (routines.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 9, runSpacing: 9, children: routines),
            const SizedBox(height: 3),
          ],
        ],
      ),
    );
  }

  List<Widget> _line(BuildContext context, WidgetRef ref, PlanLine line) {
    final activity = book.activityOf(line);
    final isRunning = ref.watch(currentBlockProvider)?.activities.isNotEmpty ?? false;
    final detail = nextLineText(line, now: day.now, routineStep: routineStepText(line, day.lines));
    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: NeoTapArea(
              onTap: () => showPlanLineSheet(context, ref, line),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(11, 11, 4, 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: NeoSwatch(parseHexColor(activity.color), size: 16),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            activity.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: mono(context, size: 17, weight: FontWeight.w800, height: 1.2),
                          ),
                          if (detail.isNotEmpty) _small(context, detail),
                          if (line.note != null) _small(context, '✎ ${line.note}'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          handle ??
              IconButton(
                tooltip: 'Not today',
                onPressed: () => dropPlanLines(context, ref, [line]),
                icon: Text('✕', style: mono(context, size: 15, weight: FontWeight.w800)),
              ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(11, 0, 14, 14),
        child: Row(
          children: [
            if (isRunning) ...[
              Expanded(
                child: NeoButton(
                  label: '⇅ swap',
                  shadowOffset: 3,
                  onTap: () => swapWithPlanLine(ref, line),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: NeoButton(
                label: '▶ start',
                primary: true,
                shadowOffset: 3,
                onTap: () => startPlanLine(ref, line),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _small(BuildContext context, String text) =>
      Text(text, style: mono(context, size: 12, weight: FontWeight.w700));
}

String leftText(LeftLines left, DateTime now) =>
    '${left.lines.length} left from '
    '${formatDayName(dateOfPlanDay(left.day), dateOfPlanDay(planDayOf(now)))}';

class _Footer extends ConsumerWidget {
  const _Footer({required this.book, required this.now});

  final PlanBook book;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = book.todayAt(now);
    final after = day.afterNext;
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: neo(context).line, width: 2)),
      ),
      child: NeoTapArea(
        onTap: () => ref.read(nowPageProvider.notifier).state = NowPage.plan,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (after != null) _small(context, _thenText(after)),
                    if (day.next != null) _small(context, shortDaySummaryText(day)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  'PLAN ›',
                  style: mono(context, size: 12, weight: FontWeight.w800, spacing: .6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _thenText(PlanLine line) {
    final fixed = fixedTimeOf(line);
    final name = book.activityOf(line).name;
    return fixed == null ? 'then $name' : 'then $name ${formatTimeOfDay(fixed)}';
  }

  Widget _small(BuildContext context, String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: mono(context, size: 12, weight: FontWeight.w700),
  );
}
