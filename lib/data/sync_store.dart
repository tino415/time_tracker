import 'dart:convert';

import 'package:drift/drift.dart';

import '../domain/sync_protocol.dart';
import '../domain/wear_protocol.dart';
import 'database.dart';
import 'plan_records.dart';

/// Database access for the sync engine: what still needs pushing, how to adopt
/// what came back, and where the cursor is.
///
/// Separate from the feature repositories on purpose. Those model what the app
/// *does*; this models what the wire needs, and it is the only place allowed to
/// write a row without bumping its version — adopting a remote row must not
/// look like a local edit, or two devices would ratchet each other's versions
/// upward forever.
class SyncStore {
  SyncStore(this._db, {this.pushesPlans = true});
  final AppDatabase _db;

  /// False on the watch. The relay gives it the phone's version of a block
  /// without the block's plan, so what it holds there may be out of date. The
  /// exception is a block it planned itself, see [namePlanOf].
  final bool pushesPlans;

  static const _cursorKey = 'cursor';
  static const _backendKey = 'backend';
  static const _tokenKey = 'token';
  static const _tokenVersionKey = 'token_version';
  static const _peerAcceptsMergeKey = 'peer_accepts_merge';
  static const _peerAcceptsPauseKey = 'peer_accepts_pause';
  static const _peerPlanKey = 'peer_plan';
  static const _plansOnlyHereKey = 'plans_only_here';
  static const _serverLacksPlansKey = 'server_lacks_plans';

  /// The sync token, or null when this device has not joined an account.
  ///
  /// Stored rather than compiled in: a token baked into a web build is served to
  /// anyone who loads the page, and it has to differ per account anyway.
  Future<String?> token() async {
    final row = await (_db.select(
      _db.syncMeta,
    )..where((t) => t.key.equals(_tokenKey))).getSingleOrNull();
    final value = row?.value ?? '';
    return value.isEmpty ? null : value;
  }

  /// The same value, as a stream.
  ///
  /// The token can now arrive from somewhere other than this device's own UI —
  /// the phone hands it to the watch over the Wear relay — so whether sync is
  /// configured has to be something the app *observes* rather than reads once at
  /// startup. Without this the watch would store a token and go on believing it
  /// had none until the next launch.
  /// Deliberately *not* distinct: the token lives in syncMeta, so this re-emits
  /// the unchanged value whenever the table is written — a cursor write, or a
  /// re-grant of the same token that bumps only its version. The Wear relay
  /// needs those event-shaped emissions (a version bump with an unchanged token
  /// is exactly what re-pairs a watch), while [syncTokenProvider] needs values
  /// and dedupes on its side — deduping here would starve the relay.
  Stream<String?> watchToken() {
    return (_db.select(
      _db.syncMeta,
    )..where((t) => t.key.equals(_tokenKey))).watchSingleOrNull().map((row) {
      final value = row?.value ?? '';
      return value.isEmpty ? null : value;
    });
  }

  /// How many times this account has been granted or revoked, anywhere.
  ///
  /// The credential is the one thing that cannot travel through the sync server,
  /// because it is what grants access to it — so it moves over the Wear relay
  /// instead, and needs its own ordering rule there. A version gives it the same
  /// one the rest of the data model uses: newest wins.
  ///
  /// It never reaches the server. [SyncRequest] carries a cursor, activities,
  /// changes and records and has no field for anything else, so `sync_meta` is structurally
  /// local — the isolation is by construction rather than by a rule someone has
  /// to remember, which is why the token has always lived here too.
  ///
  /// 0 means "never set", which is what a device that has never heard of an
  /// account reports.
  Future<int> credentialVersion() async {
    final row = await (_db.select(
      _db.syncMeta,
    )..where((t) => t.key.equals(_tokenVersionKey))).getSingleOrNull();
    return int.tryParse(row?.value ?? '') ?? 0;
  }

  /// Take a peer's credential at *its* version, without inventing a new one.
  ///
  /// The counterpart to [grantCredential], and the same split as `_applyPeer`
  /// against `_bump` in the repositories: adopting somebody else's state is not
  /// an edit, so it must not look newer than what it came from.
  Future<void> adoptCredential(String? token, int version) => _writeCredential(token, version);

  /// Set the credential *here*, stamping it a version nothing has used yet.
  ///
  /// Revoking is a grant of null rather than an absence — a revocation has to
  /// travel and win like any other change, and something that is merely missing
  /// cannot do either.
  Future<int> grantCredential(String? token) async {
    final next = await credentialVersion() + 1;
    await _writeCredential(token, next);
    return next;
  }

  Future<void> _writeCredential(String? token, int version) async {
    await _db.transaction(() async {
      if (token == null || token.isEmpty) {
        await (_db.delete(_db.syncMeta)..where((t) => t.key.equals(_tokenKey))).go();
      } else {
        await _db
            .into(_db.syncMeta)
            .insertOnConflictUpdate(SyncMetaCompanion.insert(key: _tokenKey, value: token));
      }
      await _db
          .into(_db.syncMeta)
          .insertOnConflictUpdate(
            SyncMetaCompanion.insert(key: _tokenVersionKey, value: '$version'),
          );
    });
  }

  /// Re-point this device at [backend], clearing sync state if it changed.
  ///
  /// A cursor is a position in *one server's* sequence and `dirty` records what
  /// *that* server has accepted; neither means anything against a different
  /// backend. Carrying them over is silently destructive — the client asks for
  /// rows after a sequence number the new server has never issued, and considers
  /// its own rows already delivered, so it pushes nothing and pulls nothing and
  /// reports a perfectly healthy "0 up, 0 down".
  ///
  /// Returns whether a reset happened.
  Future<bool> adoptBackend(String backend) async {
    final row = await (_db.select(
      _db.syncMeta,
    )..where((t) => t.key.equals(_backendKey))).getSingleOrNull();
    if (row?.value == backend) return false;

    await _db.transaction(() async {
      // Everything must be offered to the new server, including rows the old one
      // had. Marking them dirty is safe even when the new server already has
      // them: the push is version-checked, and an identical version is accepted
      // rather than duplicated.
      await _db.update(_db.activities).write(const ActivitiesCompanion(dirty: Value(true)));
      await _db
          .update(_db.activityChanges)
          .write(const ActivityChangesCompanion(dirty: Value(true)));
      await _db.update(_db.planLines).write(const PlanLinesCompanion(dirty: Value(true)));
      await _db.update(_db.routines).write(const RoutinesCompanion(dirty: Value(true)));
      await (_db.delete(_db.syncMeta)..where((t) => t.key.equals(_cursorKey))).go();
      await _db
          .into(_db.syncMeta)
          .insertOnConflictUpdate(SyncMetaCompanion.insert(key: _backendKey, value: backend));
    });
    return true;
  }

  /// Watch side: whether the phone's last snapshot said it adopts a merge.
  Stream<bool> watchPeerAcceptsMerge() => _watchFlag(_peerAcceptsMergeKey);

  Future<void> setPeerAcceptsMerge(bool accepts) => _setFlag(_peerAcceptsMergeKey, accepts);

  /// Watch side: whether the phone's last snapshot said it knows a pause.
  Stream<bool> watchPeerAcceptsPause() => _watchFlag(_peerAcceptsPauseKey);

  Future<void> setPeerAcceptsPause(bool accepts) => _setFlag(_peerAcceptsPauseKey, accepts);

  Stream<bool> _watchFlag(String key) {
    return (_db.select(_db.syncMeta)..where((t) => t.key.equals(key)))
        .watchSingleOrNull()
        .map((row) => row?.value == 'true')
        .distinct();
  }

  Future<void> _setFlag(String key, bool value) async {
    await _db
        .into(_db.syncMeta)
        .insertOnConflictUpdate(SyncMetaCompanion.insert(key: key, value: '$value'));
  }

  /// Watch side: what waited of the phone's plan in its last snapshot.
  Future<List<WearPlanLine>> peerPlan() async => _peerPlanIn(await _peerPlanRow.getSingleOrNull());

  Stream<List<WearPlanLine>> watchPeerPlan() => _peerPlanRow
      .watchSingleOrNull()
      .distinct((before, now) => before?.value == now?.value)
      .map(_peerPlanIn);

  Future<void> setPeerPlan(List<WearPlanLine> lines) async {
    await _db
        .into(_db.syncMeta)
        .insertOnConflictUpdate(
          SyncMetaCompanion.insert(
            key: _peerPlanKey,
            value: jsonEncode([for (final line in lines) line.toPayload()]),
          ),
        );
  }

  SimpleSelectStatement<$SyncMetaTable, SyncMetaData> get _peerPlanRow =>
      _db.select(_db.syncMeta)..where((t) => t.key.equals(_peerPlanKey));

  List<WearPlanLine> _peerPlanIn(SyncMetaData? row) => [
    if (row != null)
      for (final line in jsonDecode(row.value) as List) ?WearPlanLine.fromPayload(line),
  ];

  /// Push the plan of [changeId] even where [pushesPlans] is false: this device
  /// made it and nobody else has it yet.
  Future<void> namePlanOf(String changeId) =>
      _db.transaction(() async => _writePlansOnlyHere({...await _plansOnlyHere(), changeId}));

  /// The server or the peer has [changeIds] now, plan included.
  Future<void> leavePlansToOthers(Iterable<String> changeIds) => _db.transaction(() async {
    final here = await _plansOnlyHere();
    final left = here.difference(changeIds.toSet());
    if (left.length < here.length) await _writePlansOnlyHere(left);
  });

  Future<Set<String>> _plansOnlyHere() async {
    final row = await (_db.select(
      _db.syncMeta,
    )..where((t) => t.key.equals(_plansOnlyHereKey))).getSingleOrNull();
    return row == null ? {} : {...(jsonDecode(row.value) as List).cast<String>()};
  }

  Future<void> _writePlansOnlyHere(Set<String> changeIds) async {
    await _db
        .into(_db.syncMeta)
        .insertOnConflictUpdate(
          SyncMetaCompanion.insert(key: _plansOnlyHereKey, value: jsonEncode([...changeIds])),
        );
  }

  Future<String?> cursor() async {
    final row = await (_db.select(
      _db.syncMeta,
    )..where((t) => t.key.equals(_cursorKey))).getSingleOrNull();
    return row?.value;
  }

  Future<void> setCursor(String cursor) async {
    await _db
        .into(_db.syncMeta)
        .insertOnConflictUpdate(SyncMetaCompanion.insert(key: _cursorKey, value: cursor));
  }

  /// The server answered without records: it keeps neither the lines nor which
  /// line a block was started from, and its cursor passes by both.
  Future<void> rememberServerLacksPlans() async {
    if (await _serverLacksPlans()) return;
    await _db
        .into(_db.syncMeta)
        .insertOnConflictUpdate(SyncMetaCompanion.insert(key: _serverLacksPlansKey, value: '1'));
  }

  /// The server answered with records. When it had none before, the next sync
  /// sends the blocks started from a line again and reads from the start.
  /// Returns whether that is so.
  Future<bool> startOverIfServerLackedPlans() => _db.transaction(() async {
    if (!await _serverLacksPlans()) return false;
    await (_db.update(_db.activityChanges)..where((t) => t.planLineId.isNotNull())).write(
      const ActivityChangesCompanion(dirty: Value(true)),
    );
    await (_db.delete(
      _db.syncMeta,
    )..where((t) => t.key.isIn([_serverLacksPlansKey, _cursorKey]))).go();
    return true;
  });

  Future<bool> _serverLacksPlans() async =>
      await (_db.select(
        _db.syncMeta,
      )..where((t) => t.key.equals(_serverLacksPlansKey))).getSingleOrNull() !=
      null;

  /// Local rows the server has not accepted yet.
  Future<List<ActivityDto>> pendingActivities() async {
    final rows = await (_db.select(_db.activities)..where((t) => t.dirty.equals(true))).get();
    return [for (final r in rows) _toActivityDto(r)];
  }

  Future<List<ChangeDto>> pendingChanges() async {
    final rows = await (_db.select(_db.activityChanges)..where((t) => t.dirty.equals(true))).get();
    final plansOnlyHere = await _plansOnlyHere();
    return [
      for (final r in rows)
        ChangeDto(
          syncId: r.syncId,
          changedAt: r.changedAt,
          comment: r.comment,
          plannedEnd: r.plannedEnd,
          namesPlan: pushesPlans || plansOnlyHere.contains(r.syncId),
          paused: r.paused,
          planLineId: r.planLineId,
          version: r.version,
          deletedAt: r.deletedAt,
          activityIds: await _activityIdsFor(r.syncId),
        ),
    ];
  }

  /// Null on the watch, which has the plan from the phone and not from the server.
  Future<List<RecordDto>?> pendingRecords() async {
    if (!pushesPlans) return null;
    final lines = await (_db.select(_db.planLines)..where((t) => t.dirty.equals(true))).get();
    final routines = await (_db.select(_db.routines)..where((t) => t.dirty.equals(true))).get();
    return [...lines.map(recordOfLine), ...routines.map(recordOfRoutine)];
  }

  /// Clear the dirty flag for rows the server accepted — but only if the row has
  /// not been edited again since it was read. Comparing the version we pushed
  /// against the row now is what makes a sync concurrent with a local edit safe:
  /// without it, an edit made mid-flight would be marked clean and never pushed.
  Future<void> markSynced({
    required Map<String, int> activityVersions,
    required Map<String, int> changeVersions,
    Map<String, int> recordVersions = const {},
  }) async {
    await _db.transaction(() async {
      for (final entry in activityVersions.entries) {
        await (_db.update(_db.activities)
              ..where((t) => t.syncId.equals(entry.key) & t.version.equals(entry.value)))
            .write(const ActivitiesCompanion(dirty: Value(false)));
      }
      final unchangedSincePushed = <String>{};
      for (final entry in changeVersions.entries) {
        final cleaned =
            await (_db.update(_db.activityChanges)
                  ..where((t) => t.syncId.equals(entry.key) & t.version.equals(entry.value)))
                .write(const ActivityChangesCompanion(dirty: Value(false)));
        if (cleaned > 0) unchangedSincePushed.add(entry.key);
      }
      for (final entry in recordVersions.entries) {
        await (_db.update(_db.planLines)
              ..where((t) => t.syncId.equals(entry.key) & t.version.equals(entry.value)))
            .write(const PlanLinesCompanion(dirty: Value(false)));
        await (_db.update(_db.routines)
              ..where((t) => t.syncId.equals(entry.key) & t.version.equals(entry.value)))
            .write(const RoutinesCompanion(dirty: Value(false)));
      }
      await leavePlansToOthers(unchangedSincePushed);
    });
  }

  /// Adopt a page of remote activities as one unit. Returns the ones taken.
  ///
  /// One transaction, with foreign keys deferred to the commit, because the
  /// server's order cannot satisfy them row by row. `seq` is assigned on write,
  /// so editing a *parent* after its child gives the parent the higher seq and
  /// the child arrives first — and a child inserted before its parent exists is
  /// a foreign key violation. That threw out of the apply loop before the cursor
  /// moved, so every later sync replayed the same page, hit the same row and
  /// failed the same way: a device stuck on one seq forever, still pushing its
  /// own rows and never receiving any. Deferring the check to the commit makes
  /// the *page* the unit of consistency, which is what it always was.
  ///
  /// A parent split across a page boundary would still fail — the whole batch
  /// rolls back rather than committing something inconsistent. That needs the
  /// server to page on a parents-first order, and has not happened here: a page
  /// is [MAX_PAGE] rows.
  Future<Set<String>> applyRemoteActivities(Iterable<ActivityDto> dtos) async {
    return _db.transaction(() async {
      await _db.customStatement('PRAGMA defer_foreign_keys = ON');
      final applied = <String>{};
      for (final dto in dtos) {
        if (await applyRemoteActivity(dto)) applied.add(dto.syncId);
      }
      return applied;
    });
  }

  /// Adopt a remote activity if it wins under [decideIncoming]. Returns whether
  /// it was taken.
  ///
  /// Prefer [applyRemoteActivities] for anything the server sent: applied alone,
  /// this enforces foreign keys immediately and so depends on delivery order.
  Future<bool> applyRemoteActivity(ActivityDto dto) async {
    return _db.transaction(() async {
      final local = await (_db.select(
        _db.activities,
      )..where((t) => t.syncId.equals(dto.syncId))).getSingleOrNull();

      if (local != null) {
        final decision = decideIncoming(
          localVersion: local.version,
          remoteVersion: dto.version,
          localDirty: local.dirty,
        );
        if (decision == SyncDecision.keep) return false;
      }

      // Written verbatim, version included, and *not* dirty: this is the
      // server's row, not an edit of ours.
      await _db
          .into(_db.activities)
          .insertOnConflictUpdate(
            ActivitiesCompanion.insert(
              syncId: dto.syncId,
              name: dto.name,
              color: dto.color,
              parentId: Value(dto.parentId),
              bookmarked: Value(dto.bookmarked),
              lastUsedAt: Value(dto.lastUsedAt),
              externalId: Value(dto.externalId),
              aliases: Value(dto.aliases),
              version: Value(dto.version),
              deletedAt: Value(dto.deletedAt),
              dirty: const Value(false),
            ),
          );
      return true;
    });
  }

  Future<bool> applyRemoteChange(ChangeDto dto) async {
    return _db.transaction(() async {
      final local = await (_db.select(
        _db.activityChanges,
      )..where((t) => t.syncId.equals(dto.syncId))).getSingleOrNull();

      if (local != null) {
        final decision = decideIncoming(
          localVersion: local.version,
          remoteVersion: dto.version,
          localDirty: local.dirty,
        );
        if (decision == SyncDecision.keep) return false;
      }

      await _db
          .into(_db.activityChanges)
          .insertOnConflictUpdate(
            ActivityChangesCompanion.insert(
              syncId: dto.syncId,
              changedAt: dto.changedAt,
              comment: Value(dto.comment),
              plannedEnd: dto.namesPlan ? Value(dto.plannedEnd) : const Value.absent(),
              paused: dto.paused == null ? const Value.absent() : Value(dto.paused),
              planLineId: Value.absentIfNull(dto.planLineId),
              version: Value(dto.version),
              deletedAt: Value(dto.deletedAt),
              dirty: const Value(false),
            ),
          );

      // The set travels with its change, so it is replaced wholesale — a
      // diff would leave a stale membership if a tag was removed remotely.
      // Links naming an activity this device has never seen are skipped rather
      // than failing the whole change: the activity may arrive in a later page,
      // and the next sync will fill it in.
      await (_db.delete(
        _db.activityChangeActivities,
      )..where((t) => t.activityChangeId.equals(dto.syncId))).go();
      for (final activityId in dto.activityIds) {
        final exists = await (_db.select(
          _db.activities,
        )..where((t) => t.syncId.equals(activityId))).getSingleOrNull();
        if (exists == null) continue;
        await _db
            .into(_db.activityChangeActivities)
            .insert(
              ActivityChangeActivitiesCompanion.insert(
                activityChangeId: dto.syncId,
                activityId: activityId,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
      return true;
    });
  }

  /// Adopt a remote line or routine if it wins under [decideIncoming]. Returns
  /// whether it was taken. A kind this app does not know is passed by.
  Future<bool> applyRemoteRecord(RecordDto dto) => _db.transaction(
    () => switch (dto.kind) {
      lineRecordKind => _applyLine(dto, lineFromRecord(dto)),
      routineRecordKind => _applyRoutine(dto, routineFromRecord(dto)),
      _ => Future.value(false),
    },
  );

  Future<bool> _applyLine(RecordDto dto, PlanLinesCompanion? incoming) async {
    if (incoming == null) return false;
    final local = await (_db.select(
      _db.planLines,
    )..where((t) => t.syncId.equals(dto.syncId))).getSingleOrNull();
    if (local != null && _keepsLocal(local.version, local.dirty, dto)) return false;
    await _db.into(_db.planLines).insertOnConflictUpdate(incoming);
    return true;
  }

  Future<bool> _applyRoutine(RecordDto dto, RoutinesCompanion? incoming) async {
    if (incoming == null) return false;
    final local = await (_db.select(
      _db.routines,
    )..where((t) => t.syncId.equals(dto.syncId))).getSingleOrNull();
    if (local != null && _keepsLocal(local.version, local.dirty, dto)) return false;
    await _db.into(_db.routines).insertOnConflictUpdate(incoming);
    return true;
  }

  bool _keepsLocal(int localVersion, bool localDirty, RecordDto dto) =>
      decideIncoming(
        localVersion: localVersion,
        remoteVersion: dto.version,
        localDirty: localDirty,
      ) ==
      SyncDecision.keep;

  Future<List<String>> _activityIdsFor(String changeId) async {
    final rows = await (_db.select(
      _db.activityChangeActivities,
    )..where((t) => t.activityChangeId.equals(changeId))).get();
    return [for (final r in rows) r.activityId];
  }

  ActivityDto _toActivityDto(Activity r) => ActivityDto(
    syncId: r.syncId,
    parentId: r.parentId,
    name: r.name,
    color: r.color,
    bookmarked: r.bookmarked,
    lastUsedAt: r.lastUsedAt,
    externalId: r.externalId,
    aliases: r.aliases,
    version: r.version,
    deletedAt: r.deletedAt,
  );
}
