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
import 'routine_chips.dart';

const _gutter = EdgeInsets.symmetric(horizontal: 16);

/// The plan of today or tomorrow with the field that adds to it, as a page of
/// its own or as the column beside the running block.
class PlanPane extends ConsumerWidget {
  const PlanPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(planBookProvider);
    if (book == null) return const SizedBox.shrink();
    return AboveAddBar(
      bar: PlanAddBar(
        onAdd: (step) =>
            ref.read(planControllerProvider).addLine(shownPlanDay(ref, DateTime.now()), step),
        chips: routineChips(ref),
      ),
      child: _PlanList(book: book),
    );
  }
}

class _PlanList extends ConsumerStatefulWidget {
  const _PlanList({required this.book});

  final PlanBook book;

  @override
  ConsumerState<_PlanList> createState() => _PlanListState();
}

class _PlanListState extends ConsumerState<_PlanList> {
  var _showsDone = false;

  final _unfoldedRuns = <String>{};

  /// The order a line was just dropped in, shown until the write comes back.
  List<List<PlanLine>>? _movedOrder;

  PlanBook get _book => widget.book;

  @override
  void didUpdateWidget(_PlanList old) {
    super.didUpdateWidget(old);
    if (old.book != widget.book) _movedOrder = null;
  }

  void _move(PlannedDay day, List<List<PlanLine>> groups, int from, int to) {
    if (to == from || to == from + 1) return;
    final moved = groups[from];
    final before = to < groups.length ? groups[to] : null;
    setState(() {
      _movedOrder = [
        for (final group in groups) ...[if (group == before) moved, if (group != moved) group],
        if (before == null) moved,
      ];
    });
    final others = day.waiting.where((line) => !moved.contains(line));
    ref
        .read(planControllerProvider)
        .reorder(moved, before: to == 0 ? others.firstOrNull : before?.first);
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
        final groups =
            _movedOrder ??
            [
              if (next != null) [next],
              ...foldRoutineRuns(day.waiting.where((line) => line != next)),
            ];
        return CustomScrollView(
          key: const PageStorageKey('plan-list'),
          slivers: [
            SliverPadding(
              padding: _gutter + const EdgeInsets.only(top: 12),
              sliver: SliverList.list(
                children: [
                  _DaySwitch(showsTomorrow: showsTomorrow),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: _summary(context, day, showsTomorrow: showsTomorrow)),
                      NeoLink('ROUTINES ›', onTap: () => showRoutines(ref)),
                    ],
                  ),
                  if (!showsTomorrow) ..._whatRanAndRuns(day),
                ],
              ),
            ),
            SliverPadding(
              padding: _gutter,
              sliver: SliverReorderableList(
                itemCount: groups.length,
                onReorder: (from, to) => _move(day, groups, from, to),
                proxyDecorator: (child, _, _) =>
                    Material(type: MaterialType.transparency, child: child),
                itemBuilder: (context, index) {
                  final group = groups[index];
                  return KeyedSubtree(
                    key: ValueKey('plan-${group.first.syncId}'),
                    child: group.first == next
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 13, right: 6),
                            child: NextCard(
                              book: _book,
                              day: day,
                              handle: _MoveHandle(index: index, name: _nameOf(group.first)),
                            ),
                          )
                        : _waitingGroup(group, day, index, showsTomorrow: showsTomorrow),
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

  Widget _waitingGroup(
    List<PlanLine> group,
    PlannedDay day,
    int index, {
    required bool showsTomorrow,
  }) {
    final times = showsTomorrow ? const <String, LineTime>{} : day.times.byLine;
    final time = times[group.first.syncId];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (time != null) _GapText(time),
        if (group.length == 1)
          _waitingRow(
            group.single,
            time,
            handle: _MoveHandle(index: index, name: _nameOf(group.single)),
          )
        else ...[
          _foldedRow(group, time, index),
          if (_unfoldedRuns.contains(group.first.routineRun))
            Padding(
              padding: const EdgeInsets.only(left: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final line in group) _waitingRow(line, times[line.syncId]),
                  _runActions(
                    _waitingOfRun(day, group.first.routineRun),
                    showsTomorrow: showsTomorrow,
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _waitingRow(PlanLine line, LineTime? time, {Widget? handle}) {
    final fixed = fixedTimeOf(line);
    return PlanLineBox(
      time: _startText(line, time),
      color: _colorOf(line),
      title: _nameOf(line),
      detail: _details([if (fixed != null) 'fixed ${formatTimeOfDay(fixed)}', _noteText(line)]),
      trailing: _minutesText(line),
      onTap: () => showPlanLineSheet(context, ref, line),
      control: handle,
    );
  }

  Widget _foldedRow(List<PlanLine> run, LineTime? time, int index) {
    final id = run.first.routineRun!;
    final name = run.first.routineName ?? 'Routine';
    final isUnfolded = _unfoldedRuns.contains(id);
    return PlanLineBox(
      time: _startText(run.first, time),
      color: neo(context).line,
      title: '${isUnfolded ? '▾' : '▸'} $name',
      detail: '${run.length} steps · ${run.map(_nameOf).join(', ')}',
      trailing: minutesText(totalMinutesOf(run.map((line) => line.minutes))),
      onTap: () => setState(() => isUnfolded ? _unfoldedRuns.remove(id) : _unfoldedRuns.add(id)),
      control: _MoveHandle(index: index, name: name),
    );
  }

  /// The step that is Next too, which the card shows and not the fold.
  List<PlanLine> _waitingOfRun(PlannedDay day, String? run) => [
    for (final line in day.waiting)
      if (line.routineRun == run) line,
  ];

  Widget _runActions(List<PlanLine> run, {required bool showsTomorrow}) {
    final today = planDayOf(DateTime.now());
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        NeoLink('DROP ALL', onTap: () => dropPlanLines(context, ref, run)),
        NeoLink(
          showsTomorrow ? 'ALL TO TODAY' : 'ALL TO TOMORROW',
          onTap: () => ref
              .read(planControllerProvider)
              .moveToDay(run, showsTomorrow ? today : planDayAfter(today)),
        ),
      ],
    );
  }

  String _startText(PlanLine line, LineTime? time) {
    final startsAt = time?.start ?? fixedTimeOf(line);
    return startsAt == null ? '–' : formatTimeOfDay(startsAt);
  }

  Color _colorOf(PlanLine line) => parseHexColor(_book.activityOf(line).color);
}

String? _noteText(PlanLine line) => line.note == null ? null : '✎ ${line.note}';

String _minutesText(PlanLine line) => minutesText(line.minutes ?? 0);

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
          PlanGreenButton(
            label: 'BRING',
            onTap: () => ref.read(planControllerProvider).bring([line]),
          ),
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
    child: PlanGreenButton(
      label: 'BACK',
      onTap: () => ref.read(trackerControllerProvider).bringBack(paused),
    ),
  );
}

class _GapText extends StatelessWidget {
  const _GapText(this.time);

  final LineTime time;

  @override
  Widget build(BuildContext context) {
    final text = gapText(time);
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 9, top: 2, bottom: 8),
      child: Text(
        text,
        style: mono(
          context,
          size: 11,
          weight: FontWeight.w700,
          color: time.isLate ? neo(context).ink : neo(context).muted,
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
