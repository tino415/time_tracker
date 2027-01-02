import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/block.dart';
import '../domain/calendar.dart';
import '../domain/paused.dart';
import 'database.dart';
import 'planned_days.dart';
import 'providers.dart';
import 'repositories.dart';

/// What a switch actually did, so the screen can offer to take it back.
///
/// Only [switchTo] reports this. The block is written either way — an undo is
/// an offer, not a confirmation prompt, so nothing waits on the user.
class SwitchOutcome {
  const SwitchOutcome({required this.changeId, required this.splitSameActivity});

  /// The boundary that was opened.
  final String changeId;

  /// The new block tracks exactly what the previous one did, so this switch
  /// split a block rather than changing what is being tracked. Deliberate when
  /// the second stretch needs its own note, a fumble when it does not — and only
  /// the person who tapped can tell which, which is why it is offered rather
  /// than judged.
  final bool splitSameActivity;
}

/// The actions the screens invoke: the ones that span both repositories (a
/// "switch" also bumps the target activity's recency for the autocomplete), and
/// the timeline edits that need a boundary's neighbours before they are safe to
/// write. Screens call this instead of wiring the repositories together
/// themselves.
class TrackerController {
  TrackerController(this._activities, this._changes, {NextLineSource? plan}) : _plan = plan;

  final ActivityRepository _activities;
  final ChangeRepository _changes;

  /// Null where nothing is planned, so no switch takes a line with it.
  final NextLineSource? _plan;

  /// Ids whose return is being written, so a second tap on the same row does not
  /// open a second block before the first has landed.
  final _bringingBack = <String>{};

  /// Lines whose block is being written, for the same reason.
  final _startingLines = <String>{};

  static const _doubleTapWindow = Duration(seconds: 1);
  DateTime? _lastInterrupt;
  DateTime? _lastLineStart;

  /// The normal live action: open a new block tracking [activityId] and mark it
  /// as just-used (recency drives the paste/search autocomplete).
  ///
  /// Picking whatever is *already* running opens a new boundary too, splitting
  /// the block in two. This used to be a no-op, on the reasoning that the two
  /// halves would be indistinguishable — but a comment lives on the change, one
  /// per block, so they are distinguished by the thing every block already has.
  /// Splitting is how a different note gets attached to the second stretch of
  /// the same work, which is a common thing to want rather than an edge case.
  ///
  /// The risk that guard covered was the accidental double-tap. That is handled
  /// by making the split visible instead of by guessing intent: the returned
  /// [SwitchOutcome] says when a same-activity split happened, and the caller
  /// offers to undo it. A time threshold was rejected — it guesses, and puts
  /// wall-clock timing into a test.
  ///
  /// Picking what the plan has next starts that line.
  Future<SwitchOutcome> switchTo(String activityId, {DateTime? at}) async {
    // Read before the write, and only for the label: an explicit [at] is a
    // deliberate boundary (a split, a retime), never a fumbled tap.
    final splitSameActivity = at == null && await _isTrackingExactly(activityId);
    final now = at ?? DateTime.now();
    final next = at == null ? await _nextLineOf(activityId, now) : null;
    final change = await _changes.switchTo(
      activityId,
      at: now,
      opensWith: next == null ? null : BlockOpening.ofLine(next, at: now),
    );
    await _activities.touchUsed(activityId, now);
    return SwitchOutcome(changeId: change.syncId, splitSameActivity: splitSameActivity);
  }

  Future<PlanLine?> _nextLineOf(String activityId, DateTime now) async {
    final next = await _plan?.nextLineAt(now);
    return next?.activityId == activityId ? next : null;
  }

  /// Finish what runs and track [line], with its note and its minutes as a plan.
  Future<void> startLine(PlanLine line) => _openBlockFor(line, pauses: false);

  /// [startLine], leaving what runs waiting under Paused.
  Future<void> swapWithLine(PlanLine line) => _openBlockFor(line, pauses: true);

  Future<void> _openBlockFor(PlanLine line, {required bool pauses}) async {
    final tappedAt = clock.now();
    if (_isDoubleTap(tappedAt, after: _lastLineStart)) return;
    _lastLineStart = tappedAt;
    if (!_startingLines.add(line.syncId)) return;
    try {
      if (await _isTrackingLine(line)) return;
      final now = DateTime.now();
      await _changes.switchTo(
        line.activityId,
        at: now,
        pauses: pauses,
        opensWith: BlockOpening.ofLine(line, at: now),
      );
      await _activities.touchUsed(line.activityId, now);
    } finally {
      _startingLines.remove(line.syncId);
    }
  }

  /// False for a block of [line] that was renamed to another activity since.
  Future<bool> _isTrackingLine(PlanLine line) async {
    final current = await _changes.currentChange();
    if (current?.planLineId != line.syncId) return false;
    return (await _changes.activityIdsForChange(current!.syncId)).contains(line.activityId);
  }

  /// Let the running block be one of the lines just [added], when that is next
  /// and what the block tracks.
  Future<void> takeNextForRunningBlock({required Set<String> added}) async {
    final next = await _plan?.nextLineAt(DateTime.now());
    final current = await _changes.currentChange();
    if (next == null || !added.contains(next.syncId)) return;
    if (current == null) return;
    final ids = await _changes.activityIdsForChange(current.syncId);
    if (ids.length != 1) return;
    final taken = await _takenWithName(current.syncId, ids.single);
    if (taken != null) await _changes.setOpening(current.syncId, taken);
  }

  /// What the block takes on when it is named [activityId]: the next line, when
  /// that is the running block and the next line's activity. The note and the
  /// plan it has stay, and a line it was started from stays too while the name
  /// is that line's.
  Future<BlockOpening?> _takenWithName(String changeId, String activityId) async {
    final current = await _changes.currentChange();
    if (current == null || current.syncId != changeId) return null;
    final ownLineId = current.planLineId;
    final ownLine = ownLineId == null ? null : await _plan?.lineById(ownLineId);
    if (ownLine?.activityId == activityId) return null;
    final next = await _nextLineOf(activityId, DateTime.now());
    if (next == null) return null;

    final offered = BlockOpening.ofLine(next, at: current.changedAt);
    final hasNote = current.comment?.isNotEmpty ?? false;
    return BlockOpening(
      comment: hasNote ? current.comment : offered.comment,
      plannedEnd: current.plannedEnd ?? offered.plannedEnd,
      planLineId: next.syncId,
    );
  }

  /// True when the open block tracks exactly [activityId] and nothing else.
  ///
  /// A block tracking two activities is a different case: picking one of them
  /// narrows the set back down, which is a real change and never a fumble.
  Future<bool> _isTrackingExactly(String activityId) async {
    final current = await _changes.currentChange();
    if (current == null) return false;
    final ids = await _changes.activityIdsForChange(current.syncId);
    return ids.length == 1 && ids.first == activityId;
  }

  /// Start tracking *something*, right now, without deciding what.
  ///
  /// The whole point is that this costs one tap and no typing: the boundary
  /// opens at the moment of the tap against the catch-all activity, and the
  /// block is answered later with [assignBlock]. Deciding first would charge the
  /// deciding to whatever you were doing before.
  ///
  /// Always opens a boundary, even when an unnamed block is already running:
  /// two consecutive unnamed blocks are two different things to be named later,
  /// and collapsing them merges unrelated work with no way to separate it
  /// afterwards. That is the common case when only the watch is to hand.
  ///
  /// This was once the exception to [switchTo]'s no-op guard. The guard is gone
  /// and the argument generalised, so the two now follow one rule — but no undo
  /// is offered here, unlike [switchTo]. There, a same-activity split is
  /// ambiguous; here it is the whole point, and a prompt would nag the one flow
  /// whose entire value is costing a single tap and no reading.
  Future<void> startUnsorted({DateTime? at}) async {
    final unsorted = await _activities.ensureUnsorted();
    final now = at ?? DateTime.now();
    await _changes.switchTo(unsorted.syncId, at: now);
    await _activities.touchUsed(unsorted.syncId, now);
  }

  /// Leave the running block waiting and start an unnamed one, now. A double tap
  /// counts once: the second would leave the unnamed block waiting too.
  Future<void> interrupt() async {
    final tappedAt = clock.now();
    if (_isDoubleTap(tappedAt, after: _lastInterrupt)) return;
    _lastInterrupt = tappedAt;
    final unsorted = await _activities.ensureUnsorted();
    final now = DateTime.now();
    await _changes.switchTo(unsorted.syncId, at: now, pauses: true);
    await _activities.touchUsed(unsorted.syncId, now);
  }

  bool _isDoubleTap(DateTime tappedAt, {required DateTime? after}) =>
      after != null && tappedAt.difference(after).abs() < _doubleTapWindow;

  /// Start tracking what [paused] tracked, with its note and the minutes it had
  /// left. Does nothing for a block that has been brought back already.
  Future<void> bringBack(Block paused) async {
    final id = paused.change.syncId;
    if (!_bringingBack.add(id)) return;
    try {
      final stored = await _changes.changeById(id);
      if (stored?.paused != true) return;
      _lastInterrupt = null;
      final now = DateTime.now();
      await _startSetOf(
        paused,
        at: now,
        bringsBack: BroughtBack(
          changeId: id,
          comment: paused.comment,
          plannedEnd: plannedEndIfBroughtBackAt(now, paused),
          planLineId: stored!.planLineId,
        ),
      );
    } finally {
      _bringingBack.remove(id);
    }
  }

  /// Take a block off the paused list without starting it.
  Future<void> dropPaused(String changeId) => _changes.setPaused(changeId, false);

  /// Start tracking what [block] tracked, as of now. A paused block comes back
  /// instead, see [bringBack].
  ///
  /// Deliberately *not* an edit of [block]: every other gesture on a timeline row
  /// changes the row under the finger, and this one leaves history alone and
  /// writes at the present instead. Resuming yesterday's work must not silently
  /// extend yesterday.
  ///
  /// A multi-activity block resumes its whole set rather than asking which one.
  /// The set is what the block *was* — a "forgot to switch" pair is one thing
  /// that happened, not two — and asking would put a question in front of the
  /// common case to serve the rare one. Untangling it afterwards is the untag
  /// action, which already exists.
  ///
  /// No special case for "already running": that opens a new block, exactly as
  /// re-picking on Now does, because a second block is how a different note gets
  /// attached to the same work.
  Future<void> resumeBlock(Block block) async {
    if (isPaused(block)) return bringBack(block);
    final now = DateTime.now();
    final next = block.activities.length == 1
        ? await _nextLineOf(block.activities.single.syncId, now)
        : null;
    await _startSetOf(
      block,
      at: now,
      opensWith: next == null ? null : BlockOpening.ofLine(next, at: now),
    );
  }

  Future<void> _startSetOf(
    Block block, {
    required DateTime at,
    BlockOpening? opensWith,
    BroughtBack? bringsBack,
  }) async {
    final ids = [for (final a in block.activities) a.syncId];
    if (ids.isEmpty) return;

    // The first activity opens the boundary; the rest join it. There is no
    // "switch to a set" primitive, and inventing one here would duplicate what
    // tagging already does.
    final change = await _changes.switchTo(
      ids.first,
      at: at,
      opensWith: opensWith,
      bringsBack: bringsBack,
    );
    for (final id in ids.skip(1)) {
      await _changes.addActivityToChange(change.syncId, id);
    }
    for (final id in ids) {
      await _activities.touchUsed(id, at);
    }
  }

  /// Take [activityId] off [block], whatever else is on it.
  ///
  /// Removing the *last* activity does not fail and is not refused: the block
  /// becomes an unnamed one. That is what the catch-all is for — a block whose
  /// activity is not decided — so "a block always tracks something" still holds,
  /// because Unnamed is something.
  ///
  /// The alternative was a disabled remove on the last row, which would have
  /// made the user carry a rule the data model can express itself. Saying "this
  /// was not that activity" is a complete thought; being told you may not say it
  /// until you have decided what it *was* is not.
  Future<void> untagActivity(Block block, String activityId) async {
    final ids = [for (final a in block.activities) a.syncId];
    if (!ids.contains(activityId)) return;

    if (ids.length > 1) {
      await _changes.removeActivityFromChange(block.change.syncId, activityId);
      return;
    }

    // The catch-all has to exist before the block can point at it, exactly as
    // when the watch starts an unnamed block.
    final unsorted = await _activities.ensureUnsorted();
    await _changes.setChangeActivity(block.change.syncId, unsorted.syncId);
  }

  /// Swap one activity on [block] for another, leaving the rest of the set.
  Future<void> retagActivity(Block block, String from, String to) async {
    final becomesOne = block.activities.length == 1;
    await _changes.replaceActivityInChange(
      block.change.syncId,
      from,
      to,
      takes: becomesOne ? await _takenWithName(block.change.syncId, to) : null,
    );
    await _activities.touchUsed(to, DateTime.now());
  }

  /// Re-point a block at [activityId], keeping its start and replacing whatever
  /// set it had. This answers an unnamed block, and is also how a named one is
  /// corrected ("that hour was Email, not Deep work").
  ///
  /// Not a switch — no new boundary — so the elapsed time, including the seconds
  /// spent choosing, belongs to the activity finally picked.
  Future<void> assignBlock(String changeId, String activityId) async {
    await _changes.setChangeActivity(
      changeId,
      activityId,
      takes: await _takenWithName(changeId, activityId),
    );
    await _activities.touchUsed(activityId, DateTime.now());
  }

  /// Plan the block to run until [until], or drop its plan when null.
  Future<void> planBlockUntil(String changeId, DateTime? until) =>
      _changes.setPlannedEnd(changeId, until);

  /// Create a work task (a leaf under [parentId]) from a pasted "CU-1234 Title",
  /// inheriting the parent's colour unless [color] is given, then switch to it.
  /// Returns the new activity.
  Future<Activity> createAndSwitch({
    required String name,
    required String color,
    String? parentId,
    String? externalId,
    bool bookmarked = false,
  }) async {
    final activity = await _activities.createActivity(
      name: name,
      color: color,
      parentId: parentId,
      externalId: externalId,
      bookmarked: bookmarked,
    );
    await switchTo(activity.syncId);
    return activity;
  }

  // ---- calendar edits ------------------------------------------------------

  /// Move an existing boundary — the calendar's drag-to-resize. One boundary is
  /// shared by two blocks, so this retimes the end of the earlier block and the
  /// start of the later one in a single write.
  ///
  /// [to] is clamped to stay strictly between the neighbouring boundaries (and
  /// out of the future), so a drag can never reorder the timeline. If the
  /// neighbours leave no legal room, or the boundary would not actually move,
  /// this is a no-op.
  Future<void> moveBoundary(
    String changeId,
    DateTime to, {
    DateTime? now,
    Duration minBlock = const Duration(minutes: 1),
  }) async {
    final ascending = (await _changes.loadChanges()).reversed.toList();
    final i = ascending.indexWhere((c) => c.syncId == changeId);
    if (i < 0) return;

    final target = clampBoundary(
      desired: to,
      previous: i > 0 ? ascending[i - 1].changedAt : null,
      next: i + 1 < ascending.length ? ascending[i + 1].changedAt : null,
      notAfter: now ?? DateTime.now(),
      minBlock: minBlock,
    );
    if (target == null || target == ascending[i].changedAt) return;

    await _changes.setChangedAt(changeId, target);
  }

  /// Split [block] at [at], tracking [activityId] from that instant on. A split
  /// *is* a switch with an explicit timestamp — the new boundary is the split —
  /// so this also bumps recency like any other switch.
  ///
  /// Refuses a point that would leave a half shorter than [minBlock] (including
  /// a block too short to split at all), so the split always yields two real
  /// blocks.
  ///
  /// The running block keeps its plan line and its planned end in the second half
  /// while that tracks the line's activity; anything else is a start of its own.
  Future<void> splitBlock({
    required Block block,
    required DateTime at,
    required String activityId,
    DateTime? now,
    Duration minBlock = const Duration(minutes: 1),
  }) async {
    final end = block.end ?? (now ?? DateTime.now());
    final lower = block.start.add(minBlock);
    final upper = end.subtract(minBlock);
    if (upper.isBefore(lower)) return;
    if (at.isBefore(lower) || at.isAfter(upper)) return;

    await _changes.switchTo(
      activityId,
      at: at,
      opensWith: block.isOpen ? await _openingOfSecondHalf(block, activityId, at) : null,
    );
    await _activities.touchUsed(activityId, at);
  }

  Future<BlockOpening?> _openingOfSecondHalf(Block block, String activityId, DateTime at) async {
    final lineId = block.change.planLineId;
    final line = lineId == null ? null : await _plan?.lineById(lineId);
    if (line?.activityId == activityId) {
      return BlockOpening(plannedEnd: block.change.plannedEnd, planLineId: lineId);
    }
    final next = await _nextLineOf(activityId, DateTime.now());
    return next == null ? null : BlockOpening.ofLine(next, at: at);
  }

  /// Merge a block into the one before it by deleting the boundary that opens
  /// it. The earliest block has no boundary before it — nothing to delete, and
  /// removing it would silently drop the start of recorded history — so that is
  /// a no-op.
  Future<void> mergeIntoPrevious(String changeId) async {
    final ascending = (await _changes.loadChanges()).reversed.toList();
    if (ascending.isEmpty || ascending.first.syncId == changeId) return;
    if (!ascending.any((c) => c.syncId == changeId)) return;
    await _changes.deleteChange(changeId);
  }
}

final trackerControllerProvider = Provider<TrackerController>((ref) {
  return TrackerController(
    ref.watch(activityRepositoryProvider),
    ref.watch(changeRepositoryProvider),
    plan: ref.watch(nextLineSourceProvider),
  );
});
