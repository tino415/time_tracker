import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../domain/calendar.dart';
import '../domain/sync_protocol.dart';
import '../domain/unsorted.dart';
import '../domain/wear_protocol.dart';
import 'database.dart';
import 'repositories.dart';

const _uuid = Uuid();

class DriftActivityRepository implements ActivityRepository {
  DriftActivityRepository(this._db);
  final AppDatabase _db;

  @override
  Stream<List<Activity>> watchActivities() {
    return (_db.select(_db.activities)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .watch();
  }

  @override
  Future<List<Activity>> loadActivities() {
    return (_db.select(_db.activities)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
  }

  @override
  Future<Activity> createActivity({
    required String name,
    required String color,
    String? parentId,
    bool bookmarked = false,
    String? externalId,
    List<String> aliases = const [],
  }) async {
    final row = ActivitiesCompanion.insert(
      syncId: _uuid.v4(),
      name: name,
      color: color,
      parentId: Value(parentId),
      bookmarked: Value(bookmarked),
      externalId: Value(externalId),
      aliases: Value(aliases),
    );
    return _db.into(_db.activities).insertReturning(row);
  }

  @override
  Future<void> renameActivity(String id, String name) =>
      _bump(id, ActivitiesCompanion(name: Value(name)));

  @override
  Future<void> setColor(String id, String color) =>
      _bump(id, ActivitiesCompanion(color: Value(color)));

  @override
  Future<void> setBookmarked(String id, bool bookmarked) =>
      _bump(id, ActivitiesCompanion(bookmarked: Value(bookmarked)));

  @override
  Future<void> setAliases(String id, List<String> aliases) =>
      _bump(id, ActivitiesCompanion(aliases: Value(aliases)));

  @override
  Future<void> setParent(String id, String? parentId) async {
    if (parentId == id) return;
    // Moving a node into its own subtree would orphan the whole branch from the
    // roots (and loop the ancestor walk) — refuse it.
    if (parentId != null && await _isDescendantOf(parentId, id)) return;
    await _bump(id, ActivitiesCompanion(parentId: Value(parentId)));
  }

  /// Walks [candidateId]'s parent chain looking for [ancestorId]. Guarded against
  /// a pre-existing corrupt cycle by a seen-set.
  Future<bool> _isDescendantOf(String candidateId, String ancestorId) async {
    final seen = <String>{};
    String? cursor = candidateId;
    while (cursor != null && seen.add(cursor)) {
      if (cursor == ancestorId) return true;
      final at = cursor;
      final row = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(at))).getSingleOrNull();
      cursor = row?.parentId;
    }
    return false;
  }

  @override
  Future<void> touchUsed(String id, DateTime at, {bool push = true}) {
    final patch = ActivitiesCompanion(lastUsedAt: Value(at));
    return push ? _bump(id, patch) : _applyPeer(id, patch);
  }

  @override
  Future<void> ensurePeerActivity(WearActivity activity) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(activity.syncId))).getSingleOrNull();

      if (existing == null) {
        await _db
            .into(_db.activities)
            .insert(
              ActivitiesCompanion.insert(
                syncId: activity.syncId,
                name: activity.name,
                color: activity.color,
                // `dirty` defaults to true, which is right for a row this device
                // authored and wrong for one it was told about.
                dirty: const Value(false),
                // Deliberately not a bookmark: being tracked is not the same as
                // being pinned to the watch's switch list.
              ),
            );
        return;
      }

      // Only write on a real difference — see applyBookmarkSnapshot.
      if (existing.name != activity.name || existing.color != activity.color) {
        await _applyPeer(
          activity.syncId,
          ActivitiesCompanion(name: Value(activity.name), color: Value(activity.color)),
        );
      }
    });
  }

  @override
  Future<Activity> ensureUnsorted() async {
    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(kUnsortedActivityId))).getSingleOrNull();

      // Un-tombstone rather than insert: deleting the catch-all and then
      // starting an unnamed block again must not fail on the primary key.
      if (existing != null) {
        // Two corrections, either of which needs the row read back.
        //
        // The name one is a rename that shipped after some devices had already
        // created the row. Only the *exact* superseded default is touched: a
        // name the user chose themselves is theirs, and self-healing over it
        // would silently undo a deliberate edit on every app start.
        final companion = ActivitiesCompanion(
          deletedAt: existing.deletedAt != null ? const Value(null) : const Value.absent(),
          name: existing.name == kUnsortedLegacyName
              ? const Value(kUnsortedName)
              : const Value.absent(),
        );
        if (companion.deletedAt.present || companion.name.present) {
          // Through _bump, so the version moves and the correction reaches the
          // other devices instead of each one waiting to notice for itself.
          await _bump(kUnsortedActivityId, companion);
          return (await (_db.select(
            _db.activities,
          )..where((t) => t.syncId.equals(kUnsortedActivityId))).getSingle());
        }
        return existing;
      }

      return _db
          .into(_db.activities)
          .insertReturning(
            ActivitiesCompanion.insert(
              syncId: kUnsortedActivityId,
              name: kUnsortedName,
              color: kUnsortedColor,
            ),
          );
    });
  }

  @override
  Future<void> deleteActivity(String id) =>
      _bump(id, ActivitiesCompanion(deletedAt: Value(DateTime.now())));

  @override
  Future<void> applyBookmarkSnapshot(List<WearActivity> activities) async {
    await _db.transaction(() async {
      final incoming = {for (final a in activities) a.syncId: a};

      for (final a in activities) {
        final existing = await (_db.select(
          _db.activities,
        )..where((t) => t.syncId.equals(a.syncId))).getSingleOrNull();

        if (existing == null) {
          await _db
              .into(_db.activities)
              .insert(
                ActivitiesCompanion.insert(
                  syncId: a.syncId,
                  name: a.name,
                  color: a.color,
                  bookmarked: const Value(true),
                  // The peer's row, not this device's — see _applyPeer.
                  dirty: const Value(false),
                ),
              );
          continue;
        }

        // Only write when something actually differs: an unchanged snapshot
        // arriving every reconnect must not churn `version` and make every
        // activity look freshly edited to a future sync.
        if (existing.name != a.name ||
            existing.color != a.color ||
            !existing.bookmarked ||
            existing.deletedAt != null) {
          await _applyPeer(
            a.syncId,
            ActivitiesCompanion(
              name: Value(a.name),
              color: Value(a.color),
              bookmarked: const Value(true),
              deletedAt: const Value(null),
            ),
          );
        }
      }

      // Bookmarks the snapshot no longer lists are no longer bookmarks. The
      // rows stay: the peer told us what is bookmarked, not what exists.
      final staleBookmarks = await (_db.select(
        _db.activities,
      )..where((t) => t.bookmarked.equals(true) & t.deletedAt.isNull())).get();
      for (final row in staleBookmarks) {
        if (!incoming.containsKey(row.syncId)) {
          await _applyPeer(row.syncId, const ActivitiesCompanion(bookmarked: Value(false)));
        }
      }
    });
  }

  /// Apply [patch] to one activity, bumping [Activities.version] for LWW sync.
  ///
  /// Also marks the row dirty: this is the single choke point for local edits,
  /// so "needs pushing" is maintained here rather than remembered at each call
  /// site. Remote adoptions bypass it deliberately — see [applyRemoteActivity].
  Future<void> _bump(String id, ActivitiesCompanion patch) async {
    final row = await (_db.select(
      _db.activities,
    )..where((t) => t.syncId.equals(id))).getSingleOrNull();
    if (row == null) return;
    await (_db.update(_db.activities)..where((t) => t.syncId.equals(id))).write(
      patch.copyWith(version: Value(row.version + 1), dirty: const Value(true)),
    );
  }

  /// Apply [patch] as a *peer's* statement rather than this device's edit: no
  /// version bump, and not marked for pushing.
  ///
  /// The counterpart to [_bump], and the rule [applyPeerBlock] already
  /// follows — "adopting a peer's state is not a local edit". It matters more
  /// now that the watch reaches the server itself: without this it would offer
  /// the server rows that are really the phone's facts, arriving over the relay,
  /// on the device least able to spare the traffic.
  ///
  /// Not a correctness fix. Pushes are version-checked and the content comes
  /// from the phone either way, so the worst case was a redundant write, never
  /// divergence.
  Future<void> _applyPeer(String id, ActivitiesCompanion patch) =>
      (_db.update(_db.activities)..where((t) => t.syncId.equals(id))).write(patch);
}

class DriftChangeRepository implements ChangeRepository {
  DriftChangeRepository(this._db);
  final AppDatabase _db;

  @override
  Stream<List<ActivityChange>> watchChanges() {
    return (_db.select(_db.activityChanges)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([
            (t) => OrderingTerm.desc(t.changedAt),
            // Same-instant boundaries are vanishingly rare at millisecond
            // resolution, but a tiebreak keeps the order stable across queries.
            (t) => OrderingTerm.desc(t.syncId),
          ]))
        .watch();
  }

  @override
  Future<List<ActivityChange>> loadChanges({int? limit, DateTime? since}) {
    final query = _db.select(_db.activityChanges)
      ..where((t) => t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.changedAt), (t) => OrderingTerm.desc(t.syncId)]);
    if (since != null) {
      query.where((t) => t.changedAt.isBiggerOrEqualValue(since.millisecondsSinceEpoch));
    }
    if (limit != null) query.limit(limit);
    return query.get();
  }

  @override
  Future<List<ActivityChange>> loadChangesOfLines(Iterable<String> lineIds) => (_db.select(
    _db.activityChanges,
  )..where((t) => t.deletedAt.isNull() & t.planLineId.isIn(lineIds))).get();

  @override
  Stream<void> changeWrites() => _db.tableUpdates(TableUpdateQuery.onTable(_db.activityChanges));

  @override
  Future<ActivityChange?> currentChange() => _currentChangeQuery().getSingleOrNull();

  @override
  Stream<CurrentChange?> watchCurrentChange() {
    final current = Subquery(_currentChangeQuery(), 'current');
    final links = _db.activityChangeActivities;
    final query = _db.select(current).join([
      leftOuterJoin(
        links,
        links.activityChangeId.equalsExp(current.ref(_db.activityChanges.syncId)),
      ),
    ]);
    return query.watch().map((rows) {
      if (rows.isEmpty) return null;
      return (
        change: rows.first.readTable(current),
        activityIds: [for (final row in rows) ?row.readTableOrNull(links)?.activityId],
      );
    });
  }

  SimpleSelectStatement<$ActivityChangesTable, ActivityChange> _currentChangeQuery() {
    return _db.select(_db.activityChanges)
      ..where((t) => t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.changedAt), (t) => OrderingTerm.desc(t.syncId)])
      ..limit(1);
  }

  @override
  Future<ActivityChange?> changeById(String syncId) {
    return (_db.select(
      _db.activityChanges,
    )..where((t) => t.syncId.equals(syncId))).getSingleOrNull();
  }

  @override
  Future<bool> applyRelayedRetime({
    required String changeSyncId,
    required DateTime at,
    required int version,
    DateTime Function()? clock,
  }) {
    return _db.transaction(() async {
      final existing = await changeById(changeSyncId);
      if (existing == null || !_adopts(existing, version)) return false;

      // Still clamped against *this* device's neighbours, even though the value
      // is being adopted rather than computed. Version says whose answer is
      // newer; it says nothing about whether that answer fits here, and the
      // sender may have been working from a stale snapshot that did not know
      // about a boundary already on the record. A relay must not be able to
      // reorder two blocks.
      //
      // The gap that opens when the two devices clamp differently is closed by
      // the phone's next snapshot, which carries its own answer.
      final ascending = (await loadChanges()).reversed.toList();
      final i = ascending.indexWhere((c) => c.syncId == changeSyncId);
      if (i < 0) return false;
      final target = clampBoundary(
        desired: at,
        previous: i > 0 ? ascending[i - 1].changedAt : null,
        next: i + 1 < ascending.length ? ascending[i + 1].changedAt : null,
        notAfter: (clock ?? DateTime.now)(),
      );
      if (target == null) return _keepOwnAnswerOver(version, changeSyncId);

      await (_db.update(_db.activityChanges)..where((t) => t.syncId.equals(changeSyncId))).write(
        ActivityChangesCompanion(
          changedAt: Value(target),
          version: Value(version),
          dirty: _unpushed,
        ),
      );
      return true;
    });
  }

  @override
  Future<bool> applyRelayedAssign({
    required String changeSyncId,
    required String activityId,
    required int version,
    BlockOpening? takes,
  }) {
    return _db.transaction(() async {
      final existing = await changeById(changeSyncId);
      if (existing == null || !_adopts(existing, version)) return false;

      final activity = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(activityId))).getSingleOrNull();
      if (activity == null) return _keepOwnAnswerOver(version, changeSyncId);

      await (_db.update(_db.activityChanges)..where((t) => t.syncId.equals(changeSyncId))).write(
        _patchOf(takes).copyWith(version: Value(version), dirty: _unpushed),
      );
      // Re-pointing replaces the whole set, like assignBlock: a corrected block
      // tracks the one activity named, not that one plus whatever was there.
      await (_db.delete(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeSyncId))).go();
      await _db
          .into(_db.activityChangeActivities)
          .insert(
            ActivityChangeActivitiesCompanion.insert(
              activityChangeId: changeSyncId,
              activityId: activityId,
            ),
          );
      return true;
    });
  }

  /// A correction newer than this device's row that cannot be applied here. The
  /// sender holds it and takes nothing older, so the row as it is here has to
  /// become the newer one for the two to agree again.
  Future<bool> _keepOwnAnswerOver(int refusedVersion, String changeSyncId) async {
    await (_db.update(_db.activityChanges)..where((t) => t.syncId.equals(changeSyncId))).write(
      ActivityChangesCompanion(version: Value(refusedVersion + 1), dirty: _unpushed),
    );
    return false;
  }

  /// The rule `SyncStore` applies to a pulled row, applied to a relayed one.
  bool _adopts(ActivityChange local, int incomingVersion) =>
      decideIncoming(
        localVersion: local.version,
        remoteVersion: incomingVersion,
        localDirty: local.dirty,
      ) ==
      SyncDecision.adopt;

  /// Adopted, but *not* clean — unlike a pulled row, which is on the server by
  /// definition. This value arrived over the relay and may never have been
  /// anywhere else; on a pair with no account the relay is the only route it
  /// has. Leaving it dirty is what gets it pushed if an account appears later.
  static const _unpushed = Value(true);

  @override
  Future<ActivityChange> switchTo(
    String activityId, {
    DateTime? at,
    bool pauses = false,
    BlockOpening? opensWith,
    BroughtBack? bringsBack,
  }) async {
    return _db.transaction(() async {
      final when = at ?? DateTime.now();
      final opening = bringsBack ?? opensWith;
      if (pauses) await _pauseTheBlockClosedAt(when);
      if (bringsBack != null) await _endPause(bringsBack.changeId);
      final change = await _db
          .into(_db.activityChanges)
          .insertReturning(
            ActivityChangesCompanion.insert(
              syncId: _uuid.v4(),
              changedAt: when,
              comment: Value(opening?.comment),
              plannedEnd: Value(opening?.plannedEnd),
              planLineId: Value(opening?.planLineId),
            ),
          );
      await _db
          .into(_db.activityChangeActivities)
          .insert(
            ActivityChangeActivitiesCompanion.insert(
              activityChangeId: change.syncId,
              activityId: activityId,
            ),
          );
      return change;
    });
  }

  Future<void> _pauseTheBlockClosedAt(DateTime at) async {
    final closed =
        await (_db.select(_db.activityChanges)
              ..where(
                (t) =>
                    t.deletedAt.isNull() &
                    t.changedAt.isSmallerOrEqualValue(at.millisecondsSinceEpoch),
              )
              ..orderBy([(t) => OrderingTerm.desc(t.changedAt), (t) => OrderingTerm.desc(t.syncId)])
              ..limit(1))
            .getSingleOrNull();
    if (closed == null || closed.paused == true) return;
    await setPaused(closed.syncId, true);
  }

  Future<void> _endPause(String changeId) async {
    final change = await changeById(changeId);
    if (change?.paused == true) await setPaused(changeId, false);
  }

  /// Runs [delete], then takes the mark off the block that runs again if the
  /// deleted boundary was the one that had closed it.
  Future<void> _deleteBoundary(String changeId, Future<void> Function() delete) async {
    final wasRunning = (await currentChange())?.syncId == changeId;
    await delete();
    if (!wasRunning) return;
    final runsAgain = await currentChange();
    if (runsAgain != null) await _endPause(runsAgain.syncId);
  }

  @override
  Future<void> setPaused(String changeId, bool paused) =>
      _bump(changeId, ActivityChangesCompanion(paused: Value(paused)));

  @override
  Future<void> dropPausesThePeerLacks(Iterable<String> changeIds) async {
    await (_db.update(_db.activityChanges)..where((t) => t.syncId.isIn(changeIds))).write(
      const ActivityChangesCompanion(paused: Value(null)),
    );
  }

  @override
  Future<List<PausedChange>> loadPausedBlocks() async {
    final marked =
        await (_db.select(_db.activityChanges)
              ..where((t) => t.deletedAt.isNull() & t.paused.equals(true))
              ..orderBy([
                (t) => OrderingTerm.desc(t.changedAt),
                (t) => OrderingTerm.desc(t.syncId),
              ]))
            .get();
    return [for (final change in marked) ?await _withTheChangeThatClosed(change)];
  }

  Future<PausedChange?> _withTheChangeThatClosed(ActivityChange change) async {
    final startedAt = change.changedAt.millisecondsSinceEpoch;
    final closedBy =
        await (_db.select(_db.activityChanges)
              ..where(
                (t) =>
                    t.deletedAt.isNull() &
                    (t.changedAt.isBiggerThanValue(startedAt) |
                        (t.changedAt.equals(startedAt) &
                            t.syncId.isBiggerThanValue(change.syncId))),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.changedAt), (t) => OrderingTerm.asc(t.syncId)])
              ..limit(1))
            .getSingleOrNull();
    if (closedBy == null) return null;
    return (
      change: change,
      activityIds: await activityIdsForChange(change.syncId),
      closedBy: closedBy,
      closedByActivityIds: await activityIdsForChange(closedBy.syncId),
    );
  }

  @override
  Future<bool> applyPeerBlock({
    required String changeSyncId,
    required List<String> activityIds,
    required DateTime at,
    required int? version,
    required String? comment,
    PeerPlan? plan,
    bool? paused,
    String? planLineId,
  }) {
    return _db.transaction(() async {
      // Every activity must exist locally or a join row would break its foreign
      // key. The snapshot carries the activities whole, so the caller has
      // already ensured them — this is the guard for a malformed peer.
      final wanted = activityIds.toSet();
      final known = await (_db.select(_db.activities)..where((t) => t.syncId.isIn(wanted))).get();
      if (known.length != wanted.length) return false;

      final existing = await changeById(changeSyncId);
      if (existing != null && version != null && version < existing.version) return false;

      final plannedEnd = plan == null ? const Value<DateTime?>.absent() : Value(plan.end);
      final mark = paused == null ? const Value<bool?>.absent() : Value<bool?>(paused);

      // The sender's number, not a bump, and not dirty: adopting a peer's state
      // is not a local edit, same rule as SyncStore. Taking the number is what
      // makes the two counters comparable at all — a row seeded here at the
      // column default sits below whatever the sender has already reached, and
      // every correction relayed back from this device would then read as stale
      // and be refused for good.
      if (existing == null) {
        await _db
            .into(_db.activityChanges)
            .insert(
              ActivityChangesCompanion.insert(
                syncId: changeSyncId,
                changedAt: at,
                comment: Value(comment),
                plannedEnd: plannedEnd,
                paused: mark,
                planLineId: Value.absentIfNull(planLineId),
                version: version == null ? const Value.absent() : Value(version),
                dirty: const Value(false),
              ),
            );
      } else {
        final ahead = version != null && version > existing.version ? version : null;
        // A deleted boundary the peer still has live at the delete's version or
        // later: it refused the delete, or never had it. A snapshot built before
        // the delete reached the peer is a version behind, and leaves it deleted.
        final revived =
            existing.deletedAt != null && version != null && version >= existing.version;
        if (existing.changedAt != at ||
            existing.comment != comment ||
            (plan != null && existing.plannedEnd != plan.end) ||
            (paused != null && existing.paused != paused) ||
            (planLineId != null && existing.planLineId != planLineId) ||
            ahead != null ||
            revived) {
          await (_db.update(
            _db.activityChanges,
          )..where((t) => t.syncId.equals(changeSyncId))).write(
            ActivityChangesCompanion(
              changedAt: Value(at),
              comment: Value(comment),
              plannedEnd: plannedEnd,
              paused: mark,
              planLineId: Value.absentIfNull(planLineId),
              version: ahead == null ? const Value.absent() : Value(ahead),
              deletedAt: revived ? const Value(null) : const Value.absent(),
            ),
          );
        }
      }

      // A set the peer could not name, its activities deleted there, says
      // nothing about what this device knows the block tracked.
      if (wanted.isEmpty) return true;

      final links = await (_db.select(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeSyncId))).get();
      // Only rewrite when the set actually differs, so re-applying an unchanged
      // snapshot does not churn the join table on every push.
      final linked = {for (final l in links) l.activityId};
      if (linked.length == wanted.length && linked.containsAll(wanted)) return true;

      await (_db.delete(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeSyncId))).go();
      for (final activityId in wanted) {
        await _db
            .into(_db.activityChangeActivities)
            .insert(
              ActivityChangeActivitiesCompanion.insert(
                activityChangeId: changeSyncId,
                activityId: activityId,
              ),
            );
      }
      return true;
    });
  }

  @override
  Future<void> dropChangesThePeerLacks({
    required DateTime from,
    required DateTime to,
    required Set<String> keep,
  }) async {
    await (_db.update(_db.activityChanges)..where(
          (t) =>
              t.deletedAt.isNull() &
              t.changedAt.isBetweenValues(from.millisecondsSinceEpoch, to.millisecondsSinceEpoch) &
              t.syncId.isNotIn(keep),
        ))
        .write(
          ActivityChangesCompanion(deletedAt: Value(DateTime.now()), dirty: const Value(false)),
        );
  }

  @override
  Future<bool> applyRelayedSwitch({
    required String changeSyncId,
    required String activityId,
    required DateTime at,
    String? comment,
    bool pauses = false,
    String? resumes,
    DateTime? plannedEnd,
    String? planLineId,
  }) async {
    return _db.transaction(() async {
      final existing = await (_db.select(
        _db.activityChanges,
      )..where((t) => t.syncId.equals(changeSyncId))).getSingleOrNull();
      // Already applied — a duplicate delivery, or our own relay coming back.
      if (existing != null) return false;

      // The activity must exist locally, or the join row would violate its
      // foreign key. A watch tapping a tile it was told about cannot hit this;
      // a stale relay naming a since-deleted activity can.
      final activity = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(activityId))).getSingleOrNull();
      if (activity == null) return false;

      final resumed = resumes == null ? null : await changeById(resumes);
      if (pauses) await _pauseTheBlockClosedAt(at);
      if (resumes != null) await _endPause(resumes);
      await _db
          .into(_db.activityChanges)
          .insert(
            ActivityChangesCompanion.insert(
              syncId: changeSyncId,
              changedAt: at,
              comment: Value(comment),
              plannedEnd: Value(plannedEnd),
              planLineId: Value(planLineId ?? resumed?.planLineId),
            ),
          );
      await _db
          .into(_db.activityChangeActivities)
          .insert(
            ActivityChangeActivitiesCompanion.insert(
              activityChangeId: changeSyncId,
              activityId: activityId,
            ),
            mode: InsertMode.insertOrIgnore,
          );
      return true;
    });
  }

  @override
  Future<bool> applyRelayedDelete({required String changeSyncId, required int version}) {
    return _db.transaction(() async {
      final existing = await changeById(changeSyncId);
      if (existing == null || existing.deletedAt != null) return false;
      if (!_adopts(existing, version)) return false;

      // The earliest boundary opens recorded history: there is nothing before it
      // to merge into, the same refusal as TrackerController.mergeIntoPrevious.
      final ascending = (await loadChanges()).reversed.toList();
      if (ascending.first.syncId == changeSyncId) return _keepOwnAnswerOver(version, changeSyncId);

      await _deleteBoundary(
        changeSyncId,
        () => (_db.update(_db.activityChanges)..where((t) => t.syncId.equals(changeSyncId))).write(
          ActivityChangesCompanion(
            deletedAt: Value(DateTime.now()),
            version: Value(version),
            dirty: _unpushed,
          ),
        ),
      );
      return true;
    });
  }

  @override
  Stream<List<ActivityChangeActivity>> watchChangeActivityLinks() {
    return _db.select(_db.activityChangeActivities).watch();
  }

  @override
  Future<void> addActivityToChange(String changeId, String activityId) async {
    await _db.transaction(() async {
      final already =
          await (_db.select(_db.activityChangeActivities)..where(
                (t) => t.activityChangeId.equals(changeId) & t.activityId.equals(activityId),
              ))
              .getSingleOrNull();
      // Already tagged: nothing changed, so nothing to push. Bumping anyway
      // would re-send an identical block every time the sheet was opened.
      if (already != null) return;

      await _db
          .into(_db.activityChangeActivities)
          .insert(
            ActivityChangeActivitiesCompanion.insert(
              activityChangeId: changeId,
              activityId: activityId,
            ),
            mode: InsertMode.insertOrIgnore,
          );
      // The set travels inside the change and the join row carries no version of
      // its own, so without this the tag stays on this device — the same reason
      // setChangeActivity bumps, which this had simply not been given.
      await _bump(changeId, const ActivityChangesCompanion());
    });
  }

  @override
  Future<void> removeActivityFromChange(String changeId, String activityId) async {
    await _db.transaction(() async {
      final count = await (_db.select(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeId))).get().then((rows) => rows.length);
      // Never strip a block down to an empty set — something is always tracking.
      if (count <= 1) return;
      final removed = await (_db.delete(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeId) & t.activityId.equals(activityId))).go();
      // Only when something actually went. A refused or no-op untag must not
      // dirty the row, or every sync would re-send an unchanged block.
      if (removed == 0) return;
      await _bump(changeId, const ActivityChangesCompanion());
    });
  }

  @override
  Future<void> replaceActivityInChange(
    String changeId,
    String from,
    String to, {
    BlockOpening? takes,
  }) async {
    await _db.transaction(() async {
      final links = await (_db.select(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeId))).get();
      final ids = links.map((l) => l.activityId).toSet();
      // Nothing to swap, or the destination is already here — either way the set
      // would be unchanged, and an unchanged set must not be marked for pushing.
      if (!ids.contains(from) || ids.contains(to)) return;

      final activity = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(to))).getSingleOrNull();
      if (activity == null) return;

      await (_db.delete(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeId) & t.activityId.equals(from))).go();
      await _db
          .into(_db.activityChangeActivities)
          .insert(
            ActivityChangeActivitiesCompanion.insert(activityChangeId: changeId, activityId: to),
            mode: InsertMode.insertOrIgnore,
          );
      // The set is part of the change for sync — same rule as everywhere else.
      await _bump(changeId, _patchOf(takes));
    });
  }

  @override
  Future<void> setChangeActivity(String changeId, String activityId, {BlockOpening? takes}) async {
    await _db.transaction(() async {
      final change = await (_db.select(
        _db.activityChanges,
      )..where((t) => t.syncId.equals(changeId))).getSingleOrNull();
      if (change == null) return;

      final activity = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(activityId))).getSingleOrNull();
      if (activity == null) return;

      await (_db.delete(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(changeId))).go();
      await _db
          .into(_db.activityChangeActivities)
          .insert(
            ActivityChangeActivitiesCompanion.insert(
              activityChangeId: changeId,
              activityId: activityId,
            ),
          );

      // The set is part of the change for sync purposes, so re-pointing it has
      // to bump the change's version or the edit would never leave the device.
      await _bump(changeId, _patchOf(takes));
    });
  }

  @override
  Future<void> setOpening(String changeId, BlockOpening opening) =>
      _bump(changeId, _patchOf(opening));

  ActivityChangesCompanion _patchOf(BlockOpening? opening) => opening == null
      ? const ActivityChangesCompanion()
      : ActivityChangesCompanion(
          comment: Value(opening.comment),
          plannedEnd: Value(opening.plannedEnd),
          planLineId: Value(opening.planLineId),
        );

  @override
  Future<void> setPlannedEnd(String changeId, DateTime? plannedEnd) =>
      _bump(changeId, ActivityChangesCompanion(plannedEnd: Value(plannedEnd)));

  @override
  Future<void> setComment(String changeId, String? comment) =>
      _bump(changeId, ActivityChangesCompanion(comment: Value(comment)));

  @override
  Future<void> setChangedAt(String changeId, DateTime at) =>
      _bump(changeId, ActivityChangesCompanion(changedAt: Value(at)));

  @override
  Future<void> deleteChange(String id) => _db.transaction(
    () => _deleteBoundary(
      id,
      () => _bump(id, ActivityChangesCompanion(deletedAt: Value(DateTime.now()))),
    ),
  );

  @override
  Future<List<String>> activityIdsForChange(String changeId) async {
    final rows = await (_db.select(
      _db.activityChangeActivities,
    )..where((t) => t.activityChangeId.equals(changeId))).get();
    return rows.map((r) => r.activityId).toList();
  }

  @override
  Future<Map<String, List<String>>> activityIdsForChanges(List<String> changeIds) async {
    final rows = await (_db.select(
      _db.activityChangeActivities,
    )..where((t) => t.activityChangeId.isIn(changeIds))).get();
    final byChange = <String, List<String>>{};
    for (final row in rows) {
      (byChange[row.activityChangeId] ??= []).add(row.activityId);
    }
    return byChange;
  }

  /// See [DriftActivityRepository._bump] — same contract, same reason for
  /// setting `dirty` here rather than at every call site.
  Future<void> _bump(String id, ActivityChangesCompanion patch) async {
    final row = await (_db.select(
      _db.activityChanges,
    )..where((t) => t.syncId.equals(id))).getSingleOrNull();
    if (row == null) return;
    await (_db.update(_db.activityChanges)..where((t) => t.syncId.equals(id))).write(
      patch.copyWith(version: Value(row.version + 1), dirty: const Value(true)),
    );
  }
}
