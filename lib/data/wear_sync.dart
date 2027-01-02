import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../domain/block.dart';
import '../domain/paused.dart';
import '../domain/plan.dart';
import '../domain/plan_day.dart';
import '../domain/recent_blocks.dart';
import '../domain/unsorted.dart';
import '../domain/wear_protocol.dart';
import 'database.dart' show Activity, PlanLine;
import 'manual_sync.dart';
import 'newest_blocks.dart';
import 'paused_blocks.dart';
import 'phone_plan.dart';
import 'planned_days.dart';
import 'providers.dart';
import 'repositories.dart';
import 'sync_service.dart';
import 'sync_store.dart';
import 'tracker_controller.dart';
import 'wear_bridge.dart';
import 'wear_outbox.dart';

const _uuid = Uuid();

/// Keeps the watch and the phone in step over the Wear Data Layer.
///
/// Both halves live here rather than in two classes, because the protocol only
/// makes sense read as a pair:
///
///   watch → phone   `snapshot_request`  "tell me the bookmarks"
///   phone → watch   `bookmarks`          the set + what is tracking now
///   watch → phone   `switch`             "start this, as of then"
///
/// The phone owns the database. The watch keeps a cached copy of the bookmarked
/// activities so it can draw tiles and act with the phone asleep, and every tap
/// it makes is written locally *and* relayed under the same change id — so the
/// two databases converge on one row rather than two boundaries.
class WearSyncService {
  WearSyncService({
    required WearBridge bridge,
    required ActivityRepository activities,
    required ChangeRepository changes,
    required PlanRepository plan,
    required SyncStore syncStore,
    required WearOutboxStore outbox,
    required bool isWatch,
    Future<void> Function()? onSyncRequested,
  }) : _bridge = bridge,
       _onSyncRequested = onSyncRequested,
       _activities = activities,
       _changes = changes,
       _syncStore = syncStore,
       _outbox = outbox,
       _isWatch = isWatch,
       _plan = plan,
       _plannedDays = PlannedDays(activities, changes, plan),
       _phonePlan = PhonePlan(syncStore, activities, changes);

  final WearBridge _bridge;
  final ActivityRepository _activities;
  final ChangeRepository _changes;
  final PlanRepository _plan;

  /// The plan on the phone, and what the phone sent of it on the watch.
  final PlannedDays _plannedDays;
  final PhonePlan _phonePlan;

  /// Built from the same repositories rather than passed in: assign and
  /// retime are edits of an existing boundary, exactly what TrackerController
  /// exists to make safely, and there is no reason for this class to
  /// reimplement the clamping it already does for moveBoundary.
  late final _controller = TrackerController(
    _activities,
    _changes,
    plan: _isWatch ? _phonePlan : _plannedDays,
  );

  /// Read on the phone, written on the watch — the relay is how the watch gets
  /// an account at all.
  final SyncStore _syncStore;

  /// Where an undelivered relay waits for the peer to come back.
  final WearOutboxStore _outbox;

  /// Run a sync on this device's behalf. Injected rather than built here: the
  /// round trip belongs to [SyncService], which this class has no business
  /// knowing about — it moves messages between two devices, not to a server.
  /// Null on a build with no backend, where the request cannot be honoured.
  final Future<void> Function()? _onSyncRequested;

  final bool _isWatch;

  /// One drain at a time. Reachability can flip twice in a second at the edge
  /// of range, and two drains would read the same entry and send it twice.
  bool _draining = false;

  final _subscriptions = <StreamSubscription<Object?>>[];

  /// The last snapshot the phone *delivered*, so an unchanged catalogue does not
  /// re-send on every stream tick. Null again after a failed send, so the next
  /// change retries rather than assuming the peer is up to date.
  String? _lastSentSnapshot;

  /// Watch side: set once a snapshot has arrived, which stops the retry loop.
  bool _gotSnapshot = false;
  Timer? _snapshotRetry;

  Future<void> start() async {
    _subscriptions.add(_bridge.messages.listen(_onMessage));
    _subscriptions.add(_bridge.reachability.listen(_onReachability));

    // Anything the listener service parked while no engine was running.
    await _bridge.drainPending();

    // And anything *this* device failed to send before it was last killed. Not
    // gated on the form factor: only the watch relays today, but the outbox
    // belongs to whichever side could not deliver, and a phone with an empty one
    // pays a single query for the symmetry.
    await _drainOutbox();

    if (_isWatch) {
      _beginRequestingSnapshot();
      _subscriptions.addAll(_cacheOwnCatalogue());
    } else {
      _subscriptions.addAll(_watchCatalogue());
    }
  }

  /// Send what was parked while the peer was away, oldest first.
  ///
  /// Stops at the first failure rather than working through the rest: they all
  /// go to the same peer, so one undelivered message means the next will be too,
  /// and stopping keeps the backlog in the order it was made.
  Future<void> _drainOutbox() async {
    if (_draining) return;
    _draining = true;
    try {
      for (final entry in await _outbox.pending()) {
        final message = WearOutboxStore.decode(entry);
        // Unreadable, so it will not become readable. Drop it rather than
        // blocking everything behind it forever.
        if (message == null) {
          await _outbox.remove(entry.id);
          continue;
        }
        if (!await _bridge.send(message)) return;
        await _outbox.remove(entry.id);
      }
    } finally {
      _draining = false;
    }
  }

  /// Relay [message], parking it if the peer is not there.
  ///
  /// The one place the watch's three requests go out, so the answer `send`
  /// already returns cannot be dropped on the floor at one call site and
  /// honoured at another.
  Future<void> _relay(WearMessage message) async {
    if (await _bridge.send(message)) return;
    await _outbox.add(message);
  }

  /// Watch side: ask for a snapshot until one arrives.
  ///
  /// A single request at startup is not enough. Capability discovery may not
  /// have finished when the app opens, so the request goes to nobody; and if the
  /// phone app is not running it cannot answer at all — its listener service
  /// deliberately drops snapshot requests rather than replaying stale ones. So
  /// the watch keeps asking, with a widening gap, until a snapshot lands.
  ///
  /// Stopping on *delivery* was the bug that made this feature look broken on
  /// real devices. `send` reporting true only means the peer device took the
  /// message — which succeeds even with the phone app closed, because Android
  /// wakes the listener service to receive it, and that service then drops it.
  /// The watch asked once into a void, believed it had asked successfully, and
  /// never asked again; meanwhile Samsung freezes the phone app every couple of
  /// minutes, so the window where it can answer is narrow and easily missed.
  ///
  /// Delivery is not an answer. Only [_gotSnapshot] stops this.
  void _beginRequestingSnapshot() {
    _snapshotRetry?.cancel();
    var attempt = 0;

    Future<void> ask() async {
      if (_gotSnapshot) return;
      // The request carries what this device already knows about the account, so
      // the phone can answer with a credential only when it holds something
      // newer. That is what makes the token travel once rather than routinely.
      await _bridge.send(SnapshotRequest(credentialVersion: await _syncStore.credentialVersion()));
      if (_gotSnapshot) return;
      attempt++;
      // 2s, 4s, 8s … capped at 32. Cheap enough to leave running indefinitely:
      // a watch with nobody to talk to wakes twice a minute, not continuously —
      // which was already the accepted cost when the peer was unreachable, and
      // is the same cost when it is merely asleep.
      final seconds = (1 << attempt.clamp(1, 5)).clamp(2, 32);
      _snapshotRetry = Timer(Duration(seconds: seconds), ask);
    }

    unawaited(ask());
  }

  /// Phone side: re-send whenever the bookmarked set *or what is tracking*
  /// changes. Driven off the same tables the UI watches, so there is no separate
  /// notion of "dirty".
  ///
  /// Both streams are needed. A switch does happen to touch the activity stream
  /// (it bumps recency), but relying on that would make the watch's view of
  /// "what is running" depend on a side effect of the autocomplete.
  List<StreamSubscription<Object?>> _watchCatalogue() {
    return [
      _activities.watchActivities().listen((_) => _pushSnapshot()),
      _changes.changeWrites().listen((_) => _pushSnapshot()),
      _plan.planWrites().listen((_) => _pushSnapshot()),
      // Joining an account, and leaving one, are both things the watch has to
      // hear about — and neither touches the catalogue, so neither would reach
      // it on the streams above. Pushed unprompted so a watch that *is* present
      // hears immediately rather than waiting until it next asks.
      _syncStore.watchToken().listen((token) async {
        await _pushCredential(token, await _syncStore.credentialVersion());
      }),
    ];
  }

  /// Watch side: caches its own state on the same triggers [_watchCatalogue]
  /// pushes on, but writes rather than sends — the watch has nobody to push a
  /// snapshot *to*. This is what lets a widget or a watch-face complication
  /// read something true without a running Flutter engine, the same trick the
  /// phone uses to answer the watch's own `snapshot_request` while dead.
  List<StreamSubscription<Object?>> _cacheOwnCatalogue() {
    return [
      _activities.watchActivities().listen((_) => _cacheSnapshot()),
      _changes.changeWrites().listen((_) => _cacheSnapshot()),
    ];
  }

  Future<void> _cacheSnapshot() async {
    final snapshot = await _buildSnapshot();
    await _bridge.cacheCurrent(snapshot.toPayload());
  }

  /// Watch → phone: "you have something I do not".
  ///
  /// Re-uses the snapshot request, which already carries this device's
  /// credential version, rather than adding a message that would say the same
  /// thing. The phone answers with the credential because its version is newer,
  /// and re-sends the snapshot, which is cheap and idempotent.
  ///
  /// Sent once per snapshot that advertises something newer. If it fails to
  /// deliver, the next snapshot advertises the same gap and prompts it again —
  /// so the retry is driven by traffic that already exists rather than a timer,
  /// and a device with nothing to fetch never sends anything at all.
  ///
  /// The cooldown stops that becoming a ping-pong. The request makes the phone
  /// re-send its snapshot, and if the credential half is lost while the snapshot
  /// half arrives, the answer would prompt the very question it answers — as
  /// fast as the two devices can talk. Bounded here, so a persistent failure
  /// costs one exchange a minute rather than a spin.
  static const _credentialCooldown = Duration(minutes: 1);
  DateTime? _askedForCredentialAt;

  Future<void> _requestCredential() async {
    final now = DateTime.now();
    final last = _askedForCredentialAt;
    if (last != null && now.difference(last) < _credentialCooldown) return;
    _askedForCredentialAt = now;

    await _bridge.send(SnapshotRequest(credentialVersion: await _syncStore.credentialVersion()));
  }

  /// Phone → watch, when the account changes and when a watch asks for
  /// something newer than it has.
  ///
  /// Deliberately *not* attached to every snapshot. Snapshots go out on every
  /// catalogue change and every switch, so riding along would put a bearer token
  /// on the wire dozens of times a day to deliver a value that needs to arrive
  /// once. The version is what makes asking sufficient.
  Future<void> _pushCredential(String? token, int version) async {
    if (_isWatch) return;
    await _bridge.send(SyncCredential(token: token, version: version));
  }

  void _onReachability(WearReachability state) {
    if (state != WearReachability.reachable) return;
    // The backlog first, and on both sides for the same reason it drains on
    // start: it is older than anything the snapshot below will say, so sending
    // it first means the snapshot already accounts for it.
    unawaited(_drainOutbox());
    // Reconnected. The watch asks again from scratch; the phone volunteers one,
    // since the watch may have been away while bookmarks changed.
    if (_isWatch) {
      _gotSnapshot = false;
      _beginRequestingSnapshot();
    } else {
      _lastSentSnapshot = null; // force a send even if nothing changed meanwhile
      _pushSnapshot();
      // Reconnected: the watch may have been away while the account changed, and
      // it will ask anyway — but volunteering saves a round trip.
      unawaited(() async {
        await _pushCredential(await _syncStore.token(), await _syncStore.credentialVersion());
      }());
    }
  }

  Future<void> _onMessage(WearMessage message) async {
    switch (message) {
      case SnapshotRequest(:final credentialVersion):
        if (_isWatch) return;
        await _pushSnapshot(force: true);
        // Answered only when this device holds something the asker does not.
        //
        // The watch asks on start and on every reconnect, so this is the moment
        // a revocation reaches one that was away when it happened — and equally
        // the moment a watch that is already current is told nothing, which is
        // why the token is not on the wire during ordinary use.
        final mine = await _syncStore.credentialVersion();
        if (mine > credentialVersion) {
          await _pushCredential(await _syncStore.token(), mine);
        }

      case SyncNowRequest():
        // Watch → phone only. The watch asking is the whole point; a phone
        // asking the watch would hand the round trip to the device least likely
        // to have a route out.
        if (_isWatch) return;
        await _onSyncRequested?.call();

      case SyncCredential(:final token, :final version):
        // Phone → watch only. A watch cannot hand the phone an account, and
        // honouring it in that direction would let a lost watch dictate which
        // server the phone talks to.
        if (!_isWatch) return;
        // Newest wins. The listener parks messages while the app is down and
        // drains them on next start, so a stale grant really can arrive after a
        // fresh revocation — without this it would quietly re-grant it.
        if (version <= await _syncStore.credentialVersion()) return;
        await _syncStore.adoptCredential(token, version);

      case BookmarkSnapshot(
        :final activities,
        :final current,
        :final past,
        :final acceptsMerge,
        :final acceptsPause,
        :final paused,
        :final next,
        :final credentialVersion,
      ):
        if (!_isWatch) return;
        _gotSnapshot = true;
        _snapshotRetry?.cancel();
        // The phone has an account this device has not heard about, so ask for
        // it — once, on evidence, rather than polling on the chance.
        //
        // Waiting for a snapshot and waiting for a credential are separate
        // conditions, and conflating them is what stranded a watch that took a
        // snapshot while the credential push was failing: it had what it was
        // waiting for and went quiet still holding no account.
        if (credentialVersion > await _syncStore.credentialVersion()) {
          await _requestCredential();
        }
        await _activities.applyBookmarkSnapshot(activities);
        await _syncStore.setPeerAcceptsMerge(acceptsMerge);
        await _syncStore.setPeerAcceptsPause(acceptsPause);
        await _keepPhonePlan(next ?? const []);
        // Same change ids and instants as the phone's, so these reproduce its
        // boundaries rather than inventing second ones, and the watch reads its
        // recent list and the block to merge into from its own timeline.
        await _adoptPausedBlocks(paused ?? const []);
        for (final block in past) {
          final unpaused = await _saysNoLongerPaused(message, block.changeId, block.version);
          await _adoptPastBlock(block, paused: unpaused ? false : null);
        }
        var agreesOnCurrent = true;
        if (current != null) {
          // Not applyRelayedSwitch: that skips a change it already has, which is
          // right for a one-off event but wrong for a snapshot. The same block
          // legitimately comes back re-pointed once the phone names it, and
          // skipping it leaves the watch stuck on "unnamed".
          agreesOnCurrent = await _adoptPeerBlock(
            changeId: current.changeId,
            activities: [current.activity],
            startedAt: current.startedAt,
            version: current.version,
            comment: current.comment,
            plan: current.namesPlan ? PeerPlan(current.plannedEnd) : null,
            planLineId: current.planLineId,
            paused: await _saysNoLongerPaused(message, current.changeId, current.version)
                ? false
                : null,
          );
        }
        await _dropBoundariesThePhoneMerged(past, current);
        await _dropPausesThePhoneLacks(message);
        await _syncStore.leavePlansToOthers({
          for (final id in message.changeIds)
            if (agreesOnCurrent || id != current?.changeId) id,
        });

      case SwitchRequest(:final activityId, :final at):
        // Applied on whichever side receives it. In practice that is the phone,
        // but the same handler on the watch makes a future phone → watch relay
        // work without new code.
        if (activityId == kUnsortedActivityId) await _activities.ensureUnsorted();
        if (await _applySwitch(message)) {
          await _activities.touchUsed(activityId, at, push: !_isWatch);
          // The peer's view of "what is tracking" just changed.
          if (!_isWatch) await _pushSnapshot(force: true);
        }

      case MergeRequest(:final changeSyncId, :final version):
        await _changes.applyRelayedDelete(changeSyncId: changeSyncId, version: version);
        // Pushed whether or not it was adopted, as for AssignRequest below: a
        // refusal is when the watch most needs this device's answer.
        if (!_isWatch) await _pushSnapshot(force: true);

      case AssignRequest(:final changeSyncId, :final activityId, :final version, :final planLineId):
        // Adopted by version rather than re-applied as a local edit. See
        // ChangeRepository.applyRelayedRetime for why that distinction is the
        // whole safety argument for replaying a correction at all.
        await _changes.applyRelayedAssign(
          changeSyncId: changeSyncId,
          activityId: activityId,
          version: version,
          takes: planLineId == null ? null : await _openingFrom(planLineId, changeSyncId),
        );
        // Pushed even when the correction was refused: a refusal means this
        // device holds the newer answer, which is exactly when the peer most
        // needs to hear it. On acceptance it is the mirror of SwitchRequest —
        // how the sender learns its correction was taken.
        if (!_isWatch) await _pushSnapshot(force: true);

      case RetimeRequest(:final changeSyncId, :final at, :final version):
        await _changes.applyRelayedRetime(changeSyncId: changeSyncId, at: at, version: version);
        // Same reasoning as above, and the mechanism that settles a
        // disagreement: CurrentBlock carries startedAt, and applyPeerBlock
        // re-points and retimes the same change id, so a refused correction
        // comes back to the sender as this device's answer.
        if (!_isWatch) await _pushSnapshot(force: true);
    }
  }

  /// What the block [changeSyncId] takes from the line a peer named it with.
  Future<BlockOpening?> _openingFrom(String planLineId, String changeSyncId) async {
    final block = await _changes.changeById(changeSyncId);
    if (block == null) return null;
    final line = await _plannedDays.lineById(planLineId);
    if (line != null) return BlockOpening.joining(block, line);
    return BlockOpening(
      comment: block.comment,
      plannedEnd: block.plannedEnd,
      planLineId: planLineId,
    );
  }

  /// Watch side: the activities of [lines] may not be bookmarked, so each gets a
  /// row of its own before a block can be started from its line.
  Future<void> _keepPhonePlan(List<WearPlanLine> lines) async {
    for (final line in lines) {
      await _activities.ensurePeerActivity(line.activity);
    }
    await _syncStore.setPeerPlan(lines);
  }

  /// Built by both sides from the same two repositories, so the cache one
  /// writes and the snapshot the other sends are always the same shape.
  Future<BookmarkSnapshot> _buildSnapshot() async {
    final all = await _activities.loadActivities();
    final bookmarked = [
      for (final a in all)
        if (a.bookmarked && a.deletedAt == null) _wearActivity(a),
    ];

    final change = await _changes.currentChange();
    CurrentBlock? current;
    if (change != null) {
      final ids = await _changes.activityIdsForChange(change.syncId);
      // A multi-activity block is the retrospective "forgot to switch" case,
      // which the watch has no way to show — send nothing rather than picking
      // one arbitrarily.
      if (ids.length == 1) {
        final tracked = all.where((a) => a.syncId == ids.first).firstOrNull;
        if (tracked != null) {
          current = CurrentBlock(
            changeId: change.syncId,
            startedAt: change.changedAt,
            version: change.version,
            activity: _wearActivity(tracked),
            comment: change.comment,
            plannedEnd: change.plannedEnd,
            planLineId: change.planLineId,
          );
        }
      }
    }

    final waiting = await _waitingBlocks(all);
    final paused = _withinLimits(waiting);
    final next = _isWatch ? null : await _plannedLines(all);

    return BookmarkSnapshot(
      activities: bookmarked,
      current: current,
      past: await _pastBlocks(
        all,
        budget: _pastBudget - _encodedSize(paused) - _encodedSize(next ?? const []),
      ),
      acceptsMerge: true,
      acceptsPause: true,
      paused: paused,
      pausedComplete: paused.length == waiting.length,
      next: next,
      // The number only. It is what lets the watch fetch a credential when there
      // is one to fetch, and stay silent when there is not.
      credentialVersion: await _syncStore.credentialVersion(),
    );
  }

  static const _plannedLimitPerDay = 10;

  /// What waits today and tomorrow, so the watch has a Next in the morning
  /// before the phone app opens, cut at a quarter of [_pastBudget].
  Future<List<WearPlanLine>> _plannedLines(List<Activity> all) async {
    final now = DateTime.now();
    final byId = {for (final a in all) a.syncId: a};
    final today = planDayOf(now);
    final lines = <WearPlanLine>[];
    for (final day in [today, planDayAfter(today)]) {
      final planned = await _plannedDays.load(day, now);
      for (final line in _firstAndFixed(planned.waiting)) {
        final activity = byId[line.activityId];
        if (activity == null) continue;
        lines.add(
          WearPlanLine(
            id: line.syncId,
            day: line.day,
            activity: _wearActivity(activity),
            note: line.note,
            minutes: line.minutes,
            startsAt: line.startsAt,
            routineLabel: routineStepText(line, planned.lines),
          ),
        );
      }
    }
    while (lines.isNotEmpty && _encodedSize(lines) > _pastBudget ~/ 4) {
      lines.removeLast();
    }
    return lines;
  }

  /// As many of [waiting] as are sent for one day, in their order. Those with a
  /// fixed time come before the rest: each is Next once its time has come.
  Iterable<PlanLine> _firstAndFixed(List<PlanLine> waiting) {
    final sent = [
      ...waiting.where((line) => line.startsAt != null),
      ...waiting.where((line) => line.startsAt == null),
    ].take(_plannedLimitPerDay).toSet();
    return waiting.where(sent.contains);
  }

  static const _pausedLimit = 20;

  Future<List<WearPausedBlock>> _waitingBlocks(List<Activity> all) async => [
    for (final (:paused, :closedBy) in await loadPausedPairs(_changes, all))
      WearPausedBlock(
        block: _pastBlock(paused),
        closedBy: _pastBlock(closedBy),
        plannedEnd: paused.change.plannedEnd,
        planLineId: paused.change.planLineId,
      ),
  ];

  /// The newest of [waiting] that fit, leaving at least half of [_pastBudget]
  /// to the past blocks.
  List<WearPausedBlock> _withinLimits(List<WearPausedBlock> waiting) {
    final kept = waiting.take(_pausedLimit).toList();
    while (kept.isNotEmpty && _encodedSize(kept) > _pastBudget ~/ 2) {
      kept.removeLast();
    }
    return kept;
  }

  /// What the past blocks, the paused ones and the plan may take of a snapshot,
  /// well under the Data Layer's message limit, so long notes cannot stop the snapshot from going out.
  static const _pastBudget = 64 * 1024;

  /// The finished blocks from the previous one back to the oldest the recent
  /// list names, every block in between included, so the ends the watch derives
  /// are the ones this device has.
  Future<List<PastBlock>> _pastBlocks(List<Activity> all, {required int budget}) async {
    final blocks = await loadNewestBlocks(_changes, all);
    if (blocks.length < 2) return const [];

    final oldestListed = recentBlocks(blocks).where((b) => !b.isOpen).lastOrNull;
    final reach = oldestListed == null ? 1 : blocks.indexOf(oldestListed);
    final past = [for (final block in blocks.sublist(1, reach + 1)) _pastBlock(block)];
    while (past.length > 1 && _encodedSize(past) > budget) {
      past.removeLast();
    }
    return past;
  }

  PastBlock _pastBlock(Block block) => PastBlock(
    changeId: block.change.syncId,
    startedAt: block.start,
    version: block.change.version,
    activities: [for (final a in block.activities) _wearActivity(a)],
    comment: block.comment,
  );

  int _encodedSize(List<Object> blocks) =>
      utf8.encode(jsonEncode(blocks, toEncodable: _payloadOf)).length;

  static Object? _payloadOf(Object? block) => switch (block) {
    PastBlock() => block.toPayload(),
    WearPausedBlock() => block.toPayload(),
    WearPlanLine() => block.toPayload(),
    _ => throw UnsupportedError('$block has no payload'),
  };

  WearActivity _wearActivity(Activity a) =>
      WearActivity(syncId: a.syncId, name: a.name, color: a.color);

  /// Watch side: a block from the phone's snapshot, written under the phone's
  /// change id. Its activities may not be bookmarked, so each gets a row of its
  /// own before the block can reference it.
  ///
  /// Returns false when this watch holds a newer version of it.
  Future<bool> _adoptPeerBlock({
    required String changeId,
    required List<WearActivity> activities,
    required DateTime startedAt,
    required int? version,
    required String? comment,
    PeerPlan? plan,
    bool? paused,
    String? planLineId,
  }) async {
    for (final activity in activities) {
      await _activities.ensurePeerActivity(activity);
    }
    return _changes.applyPeerBlock(
      changeSyncId: changeId,
      activityIds: [for (final a in activities) a.syncId],
      at: startedAt,
      version: version,
      comment: comment,
      plan: plan,
      paused: paused,
      planLineId: planLineId,
    );
  }

  Future<bool> _adoptPastBlock(
    PastBlock block, {
    PeerPlan? plan,
    bool? paused,
    String? planLineId,
  }) => _adoptPeerBlock(
    changeId: block.changeId,
    activities: block.activities,
    startedAt: block.startedAt,
    version: block.version,
    comment: block.comment,
    plan: plan,
    paused: paused,
    planLineId: planLineId,
  );

  /// Watch side: each paused block with the one that closed it. A boundary this
  /// watch has between the two would end the block early and count minutes it
  /// does not have, so what the phone merged away there goes.
  Future<void> _adoptPausedBlocks(List<WearPausedBlock> waiting) async {
    final parked = await _parkedChangeIds();
    for (final WearPausedBlock(:block, :closedBy, :plannedEnd, :planLineId) in waiting) {
      final adopted = await _adoptPastBlock(
        block,
        plan: PeerPlan(plannedEnd),
        paused: true,
        planLineId: planLineId,
      );
      final closed = await _adoptPastBlock(closedBy);
      if (!adopted || !closed) continue;
      await _changes.dropChangesThePeerLacks(
        from: block.startedAt,
        to: closedBy.startedAt,
        keep: {...parked, block.changeId, closedBy.changeId},
      );
    }
  }

  /// Watch side: the phone's version of [changeId] is newer than this watch's
  /// and does not wait. Written together with that version, or a sync could
  /// offer the server this watch's old mark under it.
  Future<bool> _saysNoLongerPaused(BookmarkSnapshot snapshot, String changeId, int? version) async {
    final mine = await _changes.changeById(changeId);
    return mine?.paused == true &&
        version != null &&
        version > mine!.version &&
        snapshot.listsPausesBackTo(mine.changedAt);
  }

  /// Watch side: take the mark off what the phone no longer lists. Only a
  /// snapshot that knows the running block can say so: any other was built
  /// before this watch's last tap, which may be the pause itself.
  Future<void> _dropPausesThePhoneLacks(BookmarkSnapshot snapshot) async {
    final listed = snapshot.paused;
    if (listed == null) return;
    final running = await _changes.currentChange();
    if (running == null || !snapshot.changeIds.contains(running.syncId)) return;

    final waiting = {for (final p in listed) p.block.changeId};
    await _changes.dropPausesThePeerLacks([
      for (final marked in await _changes.loadPausedBlocks())
        if (!waiting.contains(marked.change.syncId) &&
            snapshot.listsPausesBackTo(marked.change.changedAt))
          marked.change.syncId,
    ]);
  }

  /// Watch side: the snapshot carries every boundary between its oldest past
  /// block and its current one, so a boundary in that span it lacks was merged
  /// away on the phone. The exception is a boundary of this watch's own whose
  /// relay is still parked in the outbox.
  Future<void> _dropBoundariesThePhoneMerged(List<PastBlock> past, CurrentBlock? current) async {
    if (past.isEmpty) return;
    await _changes.dropChangesThePeerLacks(
      from: past.last.startedAt,
      to: current?.startedAt ?? past.first.startedAt,
      keep: {
        ...await _parkedChangeIds(),
        for (final block in past) block.changeId,
        if (current != null) current.changeId,
      },
    );
  }

  Future<Set<String>> _parkedChangeIds() async => {
    for (final entry in await _outbox.pending())
      if (WearOutboxStore.decode(entry)
          case SwitchRequest(:final changeSyncId) ||
              AssignRequest(:final changeSyncId) ||
              RetimeRequest(:final changeSyncId))
        changeSyncId,
  };

  /// Phone → watch. [force] skips the unchanged-since-last-send check.
  Future<void> _pushSnapshot({bool force = false}) async {
    if (_isWatch) return;

    final snapshot = await _buildSnapshot();

    // Cached on every build, delivered or not: this is what lets the phone's
    // WearListenerService answer a `snapshot_request` while the app is dead,
    // and a send that fails to reach anyone still leaves the best available
    // answer on disk for next time. Separate from _lastSentSnapshot below,
    // which is about when to re-send, not about what belongs in the cache.
    await _bridge.cacheCurrent(snapshot.toPayload());

    final fingerprint = snapshot.toPayload().toString();
    if (!force && fingerprint == _lastSentSnapshot) return;

    // Recorded only on delivery. Marking it sent regardless is what made a
    // rename vanish: the push went out while nothing was reachable, the phone
    // considered that state delivered, and no later change re-sent it.
    final delivered = await _bridge.send(snapshot);
    _lastSentSnapshot = delivered ? fingerprint : null;
  }

  /// Watch side: start tracking *something*, without deciding what.
  ///
  /// The catch-all has to exist locally before the boundary can point at it —
  /// the phone only sends *bookmarked* activities, and this one is not a
  /// bookmark. Its id is fixed, so the row the watch creates and the row the
  /// phone creates are the same row once they meet.
  Future<void> startUnsorted() async {
    await _activities.ensureUnsorted();
    await requestSwitch(kUnsortedActivityId);
  }

  /// Watch side: start tracking [activityId].
  ///
  /// Written locally first so the tile reacts immediately even with the phone
  /// out of range, then relayed under the id just minted. If the relay fails,
  /// the local row still carries that id, so a later sync reconciles rather
  /// than duplicating.
  ///
  /// Picking what the plan has next starts that line.
  Future<void> requestSwitch(String activityId, {DateTime? at, String? comment}) async {
    final startsAt = at ?? DateTime.now();
    final next = await _phonePlan.nextLineAt(startsAt);
    await _startTracking(
      activityId,
      at: startsAt,
      comment: comment,
      line: next?.activityId == activityId ? next : null,
    );
  }

  /// Watch side: finish what runs and track the waiting line [lineId], with its
  /// note and its minutes as a plan. With [pauses] what runs waits instead.
  /// Does nothing for a line that has been started already.
  Future<void> requestStartLine(String lineId, {required bool pauses}) async {
    final line = await _phonePlan.waitingLine(lineId);
    if (line == null) return;
    await _startTracking(line.activityId, at: DateTime.now(), line: line, pauses: pauses);
  }

  Future<void> _startTracking(
    String activityId, {
    required DateTime at,
    String? comment,
    PlanLine? line,
    bool pauses = false,
  }) async {
    final opening = line == null ? null : BlockOpening.ofLine(line, at: at);
    final alarm = await _alarmAt(opening?.plannedEnd, [
      for (final a in await _activities.loadActivities())
        if (a.syncId == activityId) a,
    ], lineId: line?.syncId);
    await _switchAndRelay(
      SwitchRequest(
        changeSyncId: _uuid.v4(),
        activityId: activityId,
        at: at,
        comment: opening?.comment ?? comment,
        pauses: pauses,
        plannedEnd: opening?.plannedEnd,
        planLineId: opening?.planLineId,
        alarmTitle: alarm?.title,
        alarmBody: alarm?.body,
      ),
    );
  }

  /// What the phone says at [plannedEnd] of a block of [activities] that was
  /// started from [lineId].
  Future<({String title, String body})?> _alarmAt(
    DateTime? plannedEnd,
    List<Activity> activities, {
    required String? lineId,
  }) async {
    if (plannedEnd == null) return null;
    final next = await _phonePlan.nextAfter(lineId, at: plannedEnd);
    return (
      title: planAlertTitle(activities),
      body: planAlertBody(
        plannedEnd,
        next: next == null ? null : nextForAlert(next.activity.name, next.minutes),
      ),
    );
  }

  Future<void> _switchAndRelay(SwitchRequest request) async {
    // Before the row it is about: a sync could otherwise push the block between
    // the two writes, saying nothing of its plan.
    if (request.plannedEnd != null) await _syncStore.namePlanOf(request.changeSyncId);
    await _applySwitch(request);
    // Recorded, not pushed. What the watch knows of this activity came over the
    // relay, which carries name and colour and no more — so the row it holds is
    // a partial view, and offering it to the server would state the missing
    // fields (the parent link, above all) as this device's own fact.
    await _activities.touchUsed(request.activityId, request.at, push: !_isWatch);

    await _relay(request);
  }

  Future<bool> _applySwitch(SwitchRequest request) => _changes.applyRelayedSwitch(
    changeSyncId: request.changeSyncId,
    activityId: request.activityId,
    at: request.at,
    comment: request.comment,
    pauses: request.pauses,
    resumes: request.resumes,
    plannedEnd: request.plannedEnd,
    planLineId: request.planLineId,
  );

  /// Watch side: leave the running block waiting and start an unnamed one, now.
  Future<void> requestInterrupt() async {
    await _activities.ensureUnsorted();
    await _switchAndRelay(
      SwitchRequest(
        changeSyncId: _uuid.v4(),
        activityId: kUnsortedActivityId,
        at: DateTime.now(),
        pauses: true,
      ),
    );
  }

  /// Watch side: bring [paused] back with its note and the minutes it had left.
  /// Does nothing for a block that has been brought back already.
  Future<void> requestBringBack(Block paused) async {
    final stored = await _changes.changeById(paused.change.syncId);
    if (stored?.paused != true) return;
    final now = DateTime.now();
    final plannedEnd = plannedEndIfBroughtBackAt(now, paused);
    final lineId = stored!.planLineId;
    final alarm = await _alarmAt(plannedEnd, paused.activities, lineId: lineId);
    await _switchAndRelay(
      SwitchRequest(
        changeSyncId: _uuid.v4(),
        activityId: paused.activities.single.syncId,
        at: now,
        comment: paused.comment,
        resumes: paused.change.syncId,
        plannedEnd: plannedEnd,
        planLineId: lineId,
        alarmTitle: alarm?.title,
        alarmBody: alarm?.body,
      ),
    );
  }

  /// Watch side: go back to [block], opening a new block from now with its
  /// activity and its note, or the note of the plan's line when that is next. History is left alone, as the phone's resume does.
  Future<void> requestResume(Block block) =>
      requestSwitch(block.activities.single.syncId, comment: block.comment);

  /// Watch side: merge the running block into the one before it, by deleting
  /// the boundary [changeSyncId] that opened it.
  ///
  /// Written locally first, then relayed with the version the delete landed at,
  /// so the phone adopts it the way it adopts a retime.
  Future<void> requestMerge(String changeSyncId) async {
    await _controller.mergeIntoPrevious(changeSyncId);
    final landed = await _changes.changeById(changeSyncId);
    if (landed == null || landed.deletedAt == null) return;
    await _relay(MergeRequest(changeSyncId: changeSyncId, version: landed.version));
  }

  /// Watch side: ask the phone to sync, for a watch with no route to the server.
  ///
  /// The fallback, not the path. The watch pushes to the backend itself when it
  /// can — see [SyncCredential] for why it holds a token at all — and only ends
  /// up here when that failed for want of a network rather than for want of an
  /// account.
  Future<void> requestSyncNow() => _relay(const SyncNowRequest());

  /// Watch side: re-point the running block at [activityId] without opening a
  /// new boundary — answering an unnamed block, or correcting a mis-pointed one.
  ///
  /// Written locally first, same write-then-relay shape as [requestSwitch].
  Future<void> requestAssign({required String changeSyncId, required String activityId}) async {
    final before = await _changes.changeById(changeSyncId);
    final taken = await _controller.takenWithName(changeSyncId, activityId);
    if (taken?.plannedEnd != null && before?.plannedEnd == null) {
      await _syncStore.namePlanOf(changeSyncId);
    }
    await _controller.assignBlock(changeSyncId, activityId);
    final landed = await _changes.changeById(changeSyncId);
    if (landed == null) return;
    final lineId = await _lineNamed(activityId, lineId: landed.planLineId);
    final alarm = lineId == null
        ? null
        : await _alarmAt(landed.plannedEnd, [
            for (final a in await _activities.loadActivities())
              if (a.syncId == activityId) a,
          ], lineId: lineId);
    await _relay(
      AssignRequest(
        changeSyncId: changeSyncId,
        activityId: activityId,
        version: landed.version,
        planLineId: lineId,
        alarm: alarm == null
            ? null
            : AssignAlarm(
                startedAt: landed.changedAt,
                plannedEnd: landed.plannedEnd!,
                title: alarm.title,
                body: alarm.body,
              ),
      ),
    );
  }

  Future<String?> _lineNamed(String activityId, {required String? lineId}) async {
    final line = lineId == null ? null : await _phonePlan.lineById(lineId);
    return line?.activityId == activityId ? lineId : null;
  }

  /// Watch side: correct when the running block started.
  ///
  /// [at] is only ever a request *here*. `moveBoundary` clamps it against this
  /// device's neighbours, and what goes on the wire is where it actually landed,
  /// not what was asked for — the receiver adopts that value rather than
  /// re-deriving one, so sending the raw request would mean the two devices
  /// clamped against different neighbours and disagreed about the answer.
  Future<void> requestRetime({required String changeSyncId, required DateTime at}) async {
    await _controller.moveBoundary(changeSyncId, at);
    final landed = await _changes.changeById(changeSyncId);
    if (landed == null) return;
    await _relay(
      RetimeRequest(changeSyncId: changeSyncId, at: landed.changedAt, version: landed.version),
    );
  }

  /// Move the boundary by [by], reading where it currently is rather than being
  /// told — the shape a nudge button wants.
  ///
  /// The caller cannot do this arithmetic itself. Whatever start it is holding
  /// came from a frame, and a run of quick taps all read the same one, compute
  /// the same instant and land as a single minute. Reading here means each call
  /// sees what the one before it committed, including any clamping, so the taps
  /// add up. Callers still have to run these one at a time — two overlapping
  /// reads are the same bug a frame away.
  ///
  /// What goes on the wire is still the absolute instant [requestRetime] sends,
  /// not [by]: a delta replayed from the queue would move the boundary twice.
  Future<void> requestNudge({required String changeSyncId, required Duration by}) async {
    for (final change in await _changes.loadChanges()) {
      if (change.syncId != changeSyncId) continue;
      await requestRetime(changeSyncId: changeSyncId, at: change.changedAt.add(by));
      return;
    }
  }

  void dispose() {
    _snapshotRetry?.cancel();
    _snapshotRetry = null;
    for (final s in _subscriptions) {
      s.cancel();
    }
    _subscriptions.clear();
  }
}

final wearSyncProvider = Provider<WearSyncService>((ref) {
  final service = WearSyncService(
    bridge: ref.watch(wearBridgeProvider),
    activities: ref.watch(activityRepositoryProvider),
    changes: ref.watch(changeRepositoryProvider),
    plan: ref.watch(planRepositoryProvider),
    syncStore: ref.watch(syncStoreProvider),
    outbox: ref.watch(wearOutboxProvider),
    isWatch: ref.watch(isWatchProvider),
    // Read when the request arrives, not now: the sync service does not exist
    // until a token has landed, and the phone is running long before that.
    onSyncRequested: () => ref.read(manualSyncProvider.notifier).run(),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Whether this build is running on a Wear OS device. Overridden in `main()`
/// after platform detection; defaults to false so tests take the phone branch.
final isWatchProvider = Provider<bool>((ref) => false);

/// Watch side: the menu offers MERGE INTO only while this holds.
final peerAcceptsMergeProvider = StreamProvider.autoDispose<bool>((ref) {
  return ref.watch(syncStoreProvider).watchPeerAcceptsMerge();
});

/// Watch side: INTERRUPTED and BACK TO are offered only while this holds.
final peerAcceptsPauseProvider = StreamProvider.autoDispose<bool>((ref) {
  return ref.watch(syncStoreProvider).watchPeerAcceptsPause();
});

/// Watch side: the lines of the phone's plan that still wait, today's and
/// tomorrow's.
final phonePlanWaitingProvider = StreamProvider.autoDispose<List<WearPlanLine>>((ref) async* {
  final changes = ref.watch(changeRepositoryProvider);
  final plan = PhonePlan(
    ref.watch(syncStoreProvider),
    ref.watch(activityRepositoryProvider),
    changes,
  );
  await ref.watch(_phonePlanSentProvider.future);
  yield* reloadedOnWrites(changes, plan.waiting);
});

final _phonePlanSentProvider = StreamProvider.autoDispose<List<WearPlanLine>>((ref) {
  return ref.watch(syncStoreProvider).watchPeerPlan();
});

/// Live reachability of the peer, for the watch's connection dot.
final wearReachabilityProvider = StreamProvider<WearReachability>((ref) {
  return ref.watch(wearBridgeProvider).reachability;
});
