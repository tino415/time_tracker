import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/plan_book.dart';
import '../../data/plan_controller.dart';
import '../../data/tracker_controller.dart';
import '../../domain/block.dart';
import '../../domain/paused.dart';
import '../../domain/plan_day.dart';
import '../../format.dart';
import '../now_page.dart';
import 'neo.dart';
import 'next_card.dart';
import 'plan_actions.dart';
import 'plan_add_bar.dart';
import 'plan_line_box.dart';
import 'plan_line_sheet.dart';

const _gutter = EdgeInsets.symmetric(horizontal: 16);

/// The plan of today or tomorrow with the field that adds to it, as a page of
/// its own or as the column beside the running block.
class PlanPane extends ConsumerWidget {
  const PlanPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(planBookProvider);
    if (book == null) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, pane) => Column(
        children: [
          Expanded(child: _PlanList(book: book)),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: pane.maxHeight),
            child: SingleChildScrollView(
              reverse: true,
              child: PlanAddBar(
                onAdd: (step) =>
                    ref.read(planControllerProvider).addLine(_shownDay(ref, DateTime.now()), step),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _shownDay(WidgetRef ref, DateTime now) {
  final today = planDayOf(now);
  return ref.read(planShowsTomorrowProvider) ? planDayAfter(today) : today;
}

class _PlanList extends ConsumerStatefulWidget {
  const _PlanList({required this.book});

  final PlanBook book;

  @override
  ConsumerState<_PlanList> createState() => _PlanListState();
}

class _PlanListState extends ConsumerState<_PlanList> {
  var _showsDone = false;

  /// The order a line was just dropped in, shown until the write comes back.
  List<PlanLine>? _movedOrder;

  PlanBook get _book => widget.book;

  @override
  void didUpdateWidget(_PlanList old) {
    super.didUpdateWidget(old);
    if (old.book != widget.book) _movedOrder = null;
  }

  void _move(List<PlanLine> waiting, int from, int to) {
    if (to == from || to == from + 1) return;
    final moved = waiting[from];
    final before = to < waiting.length ? waiting[to] : null;
    setState(() {
      _movedOrder = [
        for (final line in waiting) ...[if (line == before) moved, if (line != moved) line],
        if (before == null) moved,
      ];
    });
    ref.read(planControllerProvider).reorder([moved], before: before);
  }

  @override
  Widget build(BuildContext context) {
    final showsTomorrow = ref.watch(planShowsTomorrowProvider);
    return SecondTicker(
      period: const Duration(minutes: 1),
      builder: (context, now) {
        final today = planDayOf(now);
        final day = _book.dayAt(showsTomorrow ? planDayAfter(today) : today, now);
        final next = showsTomorrow ? null : day.next;
        final waiting = _movedOrder ?? [?next, ...day.waiting.where((line) => line != next)];
        return CustomScrollView(
          key: const PageStorageKey('plan-list'),
          slivers: [
            SliverPadding(
              padding: _gutter + const EdgeInsets.only(top: 12),
              sliver: SliverList.list(
                children: [
                  _DaySwitch(showsTomorrow: showsTomorrow),
                  const SizedBox(height: 12),
                  _summary(context, day, showsTomorrow: showsTomorrow),
                  const SizedBox(height: 8),
                  if (!showsTomorrow) ..._whatRanAndRuns(day),
                ],
              ),
            ),
            SliverPadding(
              padding: _gutter,
              sliver: SliverReorderableList(
                itemCount: waiting.length,
                onReorder: (from, to) => _move(waiting, from, to),
                proxyDecorator: (child, _, _) =>
                    Material(type: MaterialType.transparency, child: child),
                itemBuilder: (context, index) {
                  final line = waiting[index];
                  return KeyedSubtree(
                    key: ValueKey('plan-${line.syncId}'),
                    child: line == next
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 13, right: 6),
                            child: NextCard(
                              book: _book,
                              day: day,
                              handle: _MoveHandle(index: index, name: _nameOf(line)),
                            ),
                          )
                        : _waitingRow(line, day, index, showsTomorrow: showsTomorrow),
                  );
                },
              ),
            ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
          ],
        );
      },
    );
  }

  String _nameOf(PlanLine line) => _book.activityOf(line).name;

  Widget _summary(BuildContext context, PlannedDay day, {required bool showsTomorrow}) {
    final text = switch ((showsTomorrow, day.waiting.isEmpty)) {
      (true, true) => 'Nothing planned for tomorrow yet.',
      (true, false) => '${day.waiting.length} planned · ${formatPlannedSpan(day.times.planned)}',
      (false, true) => 'nothing left',
      (false, false) => daySummaryText(day),
    };
    return Text(
      text,
      style: mono(context, size: 12, weight: FontWeight.w700, color: neo(context).muted),
    );
  }

  List<Widget> _whatRanAndRuns(PlannedDay day) {
    final left = _book.leftAt(day.now);
    final done = day.done;
    return [
      if (left != null) _LeftBox(book: _book, left: left, now: day.now),
      if (done.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: NeoLink(
            '${_showsDone ? '▾' : '▸'} ${done.length} done',
            onTap: () => setState(() => _showsDone = !_showsDone),
          ),
        ),
      if (_showsDone)
        for (final line in done) _doneRow(line),
      for (final line in day.running) _runningRow(line),
      for (final line in day.paused) _pausedRow(line),
      const SizedBox(height: 6),
      const NeoSectionHeader('Next'),
      const SizedBox(height: 10),
      if (day.next == null)
        Padding(
          padding: const EdgeInsets.only(bottom: 13, right: 6),
          child: NextCard(book: _book, day: day),
        ),
    ];
  }

  Widget _doneRow(PlanLine line) => PlanLineBox(
    key: ValueKey('plan-${line.syncId}'),
    time: formatTimeOfDay(_book.blocksOf(line).last.start),
    color: _colorOf(line),
    title: _nameOf(line),
    trailing: 'again',
    look: PlanLineLook.done,
    onTap: () => ref.read(planControllerProvider).addAgain(line),
  );

  Widget _runningRow(PlanLine line) {
    final blocks = _book.blocksOf(line);
    final plannedEnd = blocks.first.change.plannedEnd;
    return PlanLineBox(
      key: ValueKey('plan-${line.syncId}'),
      time: formatTimeOfDay(blocks.last.start),
      color: _colorOf(line),
      title: _nameOf(line),
      detail: _details([
        'now',
        if (plannedEnd != null) 'until ${formatTimeOfDay(plannedEnd)}',
        _noteText(line),
      ]),
      trailing: _minutesText(line),
      look: PlanLineLook.running,
    );
  }

  Widget _pausedRow(PlanLine line) {
    final blocks = _book.blocksOf(line);
    final paused = blocks.firstWhere(isPaused);
    return PlanLineBox(
      key: ValueKey('plan-${line.syncId}'),
      time: formatTimeOfDay(blocks.last.start),
      color: _colorOf(line),
      title: _nameOf(line),
      detail: _details(['paused', timeLeftText(paused), _noteText(line)]),
      look: PlanLineLook.paused,
      control: _BackButton(paused: paused),
    );
  }

  Widget _waitingRow(PlanLine line, PlannedDay day, int index, {required bool showsTomorrow}) {
    final time = showsTomorrow ? null : day.times.byLine[line.syncId];
    final fixed = fixedTimeOf(line);
    final startsAt = time?.start ?? fixed;
    final row = PlanLineBox(
      time: startsAt == null ? '–' : formatTimeOfDay(startsAt),
      color: _colorOf(line),
      title: _nameOf(line),
      detail: _details([if (fixed != null) 'fixed ${formatTimeOfDay(fixed)}', _noteText(line)]),
      trailing: _minutesText(line),
      onTap: () => showPlanLineSheet(context, ref, line),
      control: _MoveHandle(index: index, name: _nameOf(line)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [if (time != null) _GapText(time), row],
    );
  }

  Color _colorOf(PlanLine line) => parseHexColor(_book.activityOf(line).color);
}

String? _noteText(PlanLine line) => line.note == null ? null : '✎ ${line.note}';

String _minutesText(PlanLine line) =>
    line.minutes == null ? '' : formatPlannedSpan(Duration(minutes: line.minutes!));

String _details(List<String?> parts) => parts.nonNulls.join(' · ');

class _DaySwitch extends ConsumerWidget {
  const _DaySwitch({required this.showsTomorrow});

  final bool showsTomorrow;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    children: [
      Expanded(child: _side(context, ref, 'TODAY', tomorrow: false)),
      const SizedBox(width: 8),
      Expanded(child: _side(context, ref, 'TOMORROW', tomorrow: true)),
    ],
  );

  Widget _side(BuildContext context, WidgetRef ref, String label, {required bool tomorrow}) {
    final t = neo(context);
    final isShown = tomorrow == showsTomorrow;
    return NeoPressable(
      onTap: () => ref.read(planShowsTomorrowProvider.notifier).state = tomorrow,
      fill: isShown ? t.line : t.surface,
      shadowOffset: 0,
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Text(
          label,
          style: mono(
            context,
            size: 13,
            weight: FontWeight.w800,
            color: isShown ? t.surface : t.ink,
          ),
        ),
      ),
    );
  }
}

/// What the last planned day left undone, until each line is brought or dropped.
class _LeftBox extends ConsumerWidget {
  const _LeftBox({required this.book, required this.left, required this.now});

  final PlanBook book;
  final LeftLines left;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.read(planControllerProvider);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: NeoDashedBox(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(leftText(left, now), style: mono(context, size: 13, weight: FontWeight.w800)),
            for (final line in left.lines) _row(context, ref, line),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                NeoLink('BRING ALL', onTap: () => plan.bring(left.lines)),
                NeoLink('DROP ALL', onTap: () => dropPlanLines(context, ref, left.lines)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, WidgetRef ref, PlanLine line) {
    final minutes = _minutesText(line);
    final name = book.activityOf(line).name;
    return Padding(
      key: ValueKey('left-${line.syncId}'),
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              minutes.isEmpty ? name : '$name · $minutes',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: mono(context, size: 13, weight: FontWeight.w700),
            ),
          ),
          IconButton(
            tooltip: 'Drop',
            onPressed: () => dropPlanLines(context, ref, [line]),
            icon: Text('✕', style: mono(context, size: 15, weight: FontWeight.w800)),
          ),
          _GreenButton(label: 'BRING', onTap: () => ref.read(planControllerProvider).bring([line])),
        ],
      ),
    );
  }
}

class _BackButton extends ConsumerWidget {
  const _BackButton({required this.paused});

  final Block paused;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.all(5),
    child: _GreenButton(
      label: 'BACK',
      onTap: () => ref.read(trackerControllerProvider).bringBack(paused),
    ),
  );
}

class _GreenButton extends StatelessWidget {
  const _GreenButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = neo(context);
    return NeoPressable(
      onTap: onTap,
      fill: t.brand,
      shadowOffset: 0,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          label,
          style: mono(context, size: 12, weight: FontWeight.w800, color: t.brandInk),
        ),
      ),
    );
  }
}

class _GapText extends StatelessWidget {
  const _GapText(this.time);

  final LineTime time;

  @override
  Widget build(BuildContext context) {
    final isLate = time.late.inMinutes > 0;
    if (!isLate && time.free.inMinutes == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 9, top: 2, bottom: 8),
      child: Text(
        isLate ? '${formatPlannedSpan(time.late)} late' : 'free ${formatPlannedSpan(time.free)}',
        style: mono(
          context,
          size: 11,
          weight: FontWeight.w700,
          color: isLate ? neo(context).ink : neo(context).muted,
        ),
      ),
    );
  }
}

class _MoveHandle extends StatelessWidget {
  const _MoveHandle({required this.index, required this.name});

  final int index;
  final String name;

  @override
  Widget build(BuildContext context) => ReorderableDragStartListener(
    index: index,
    child: Semantics(
      container: true,
      label: 'Move $name',
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: Container(
          width: 40,
          constraints: const BoxConstraints(minHeight: 44),
          color: Colors.transparent,
          alignment: Alignment.center,
          child: ExcludeSemantics(
            child: Text(
              '≡',
              style: mono(context, size: 17, weight: FontWeight.w700, color: neo(context).muted),
            ),
          ),
        ),
      ),
    ),
  );
}
