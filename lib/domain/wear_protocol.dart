/// The messages the watch and the phone exchange over the Wear Data Layer.
///
/// Kept pure — no channels, no database — so the wire format can be tested on
/// its own. Every message travels as the same envelope the Kotlin bridge
/// builds, `{"type": ..., "payload": {...}}`, which is why each type here
/// carries its own [type] tag and a `toPayload` / `fromPayload` pair.
///
/// Design note: the watch is *not* a second source of truth. It holds a cached
/// snapshot of the bookmarked activities so it can render and act while the
/// phone is asleep, and every tap it makes is relayed as a [SwitchRequest] the
/// phone applies to the real database. The request carries the change's syncId
/// and its timestamp, so a relay that arrives twice — or late — lands as the
/// same row rather than a duplicate boundary.
library;

/// One bookmarked activity, as much of it as the watch needs to draw a tile.
class WearActivity {
  const WearActivity({required this.syncId, required this.name, required this.color});

  final String syncId;
  final String name;

  /// Stored `#RRGGBB`, same as the phone's catalogue.
  final String color;

  Map<String, Object?> toPayload() => {'syncId': syncId, 'name': name, 'color': color};

  static WearActivity? fromPayload(Object? raw) {
    if (raw is! Map) return null;
    final syncId = raw['syncId'];
    final name = raw['name'];
    final color = raw['color'];
    if (syncId is! String || name is! String || color is! String) return null;
    if (syncId.isEmpty) return null;
    return WearActivity(syncId: syncId, name: name, color: color);
  }

  @override
  bool operator ==(Object other) =>
      other is WearActivity && other.syncId == syncId && other.name == name && other.color == color;

  @override
  int get hashCode => Object.hash(syncId, name, color);
}

/// A line of the phone's plan that still waits, with its whole activity, which
/// may not be a bookmark.
class WearPlanLine {
  const WearPlanLine({
    required this.id,
    required this.day,
    required this.activity,
    this.note,
    this.minutes,
    this.startsAt,
    this.routineLabel,
  });

  final String id;

  /// `YYYY-MM-DD`, as the phone stores it.
  final String day;
  final WearActivity activity;
  final String? note;
  final int? minutes;

  /// Minute of the day.
  final int? startsAt;

  /// `Morning · 2 of 3`, which takes the steps already done to count.
  final String? routineLabel;

  Map<String, Object?> toPayload() => {
    'id': id,
    'day': day,
    'activity': activity.toPayload(),
    'note': note,
    'minutes': minutes,
    'startsAt': startsAt,
    'routineLabel': routineLabel,
  };

  static WearPlanLine? fromPayload(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final day = raw['day'];
    final activity = WearActivity.fromPayload(raw['activity']);
    final note = raw['note'];
    final minutes = raw['minutes'];
    final startsAt = raw['startsAt'];
    final routineLabel = raw['routineLabel'];
    if (id is! String || id.isEmpty || activity == null) return null;
    if (day is! String || DateTime.tryParse(day) == null) return null;
    return WearPlanLine(
      id: id,
      day: day,
      activity: activity,
      note: note is String ? note : null,
      minutes: minutes is int ? minutes : null,
      startsAt: startsAt is int ? startsAt : null,
      routineLabel: routineLabel is String ? routineLabel : null,
    );
  }
}

sealed class WearMessage {
  const WearMessage();

  String get type;
  Map<String, Object?> toPayload();

  /// Decode an envelope. Returns null for anything unrecognised or malformed —
  /// a peer running an older build must not be able to crash this one.
  static WearMessage? decode(Object? type, Object? payload) {
    if (type is! String) return null;
    final map = payload is Map ? payload : const {};
    return switch (type) {
      BookmarkSnapshot.kind => BookmarkSnapshot.fromPayload(map),
      SwitchRequest.kind => SwitchRequest.fromPayload(map),
      AssignRequest.kind => AssignRequest.fromPayload(map),
      RetimeRequest.kind => RetimeRequest.fromPayload(map),
      MergeRequest.kind => MergeRequest.fromPayload(map),
      SnapshotRequest.kind => SnapshotRequest.fromPayload(map),
      SyncNowRequest.kind => SyncNowRequest.fromPayload(map),
      SyncCredential.kind => SyncCredential.fromPayload(map),
      _ => null,
    };
  }
}

/// Phone → watch: the sync account's token, or null to revoke it.
///
/// The watch cannot realistically be given this any other way — it is 32
/// generated characters on a 227px screen with no camera — so it inherits the
/// phone's. That is what lets the watch reach the server on its own instead of
/// parking every switch in the relay queue until the phone app is next opened.
///
/// The token is the entire security boundary, so two things matter. It travels
/// only over the Wear Data Layer, the same paired, encrypted channel already
/// carrying the catalogue — nothing new is exposed. And null is a real value,
/// not an absence: leaving the account on the phone sends a null so the watch
/// stops being a device holding a working credential for an account you think
/// you have disconnected.
class SyncCredential extends WearMessage {
  const SyncCredential({required this.token, required this.version});

  static const kind = 'sync_credential';

  final String? token;

  /// How many times the account has been granted or revoked. Newest wins, the
  /// same rule the rest of the data model uses.
  ///
  /// Not decoration: the listener service parks messages while the app is down
  /// and drains them on next start, so a stale grant really can arrive after a
  /// fresh revocation. Without a version that would silently re-grant a token
  /// you had taken away.
  final int version;

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {'token': token, 'version': version};

  static SyncCredential fromPayload(Map<Object?, Object?> payload) {
    final token = payload['token'];
    final version = payload['version'];
    // Anything that is not a usable token revokes. A malformed message must not
    // leave a stale credential in place — failing safe here means failing shut.
    //
    // A missing version reads as 0, which loses to everything: a peer too old to
    // send one cannot overwrite a credential this device already has.
    return SyncCredential(
      token: token is String && token.isNotEmpty ? token : null,
      version: version is int ? version : 0,
    );
  }
}

/// What the phone is tracking right now, in enough detail for the watch to
/// reproduce the block locally.
///
/// The activity travels whole rather than as an id: the phone may be tracking
/// something that is *not* bookmarked, so the watch would otherwise have no row
/// to point its block at. [changeId] and [startedAt] are the phone's own, so the
/// watch writes the same boundary rather than a second one — and can run a live
/// elapsed clock instead of guessing when it started.
class CurrentBlock {
  const CurrentBlock({
    required this.changeId,
    required this.startedAt,
    required this.activity,
    this.version,
    this.comment,
    this.plannedEnd,
    this.namesPlan = true,
    this.planLineId,
  });

  final String changeId;
  final DateTime startedAt;
  final WearActivity activity;
  final String? comment;
  final DateTime? plannedEnd;

  /// False from a sender too old to say, whose block may well have a plan.
  final bool namesPlan;

  /// The line of the plan this block was started from.
  final String? planLineId;

  /// The sender's version of this change row, so the receiver's copy lands on
  /// the sender's counter instead of the column default. Two devices can only
  /// compare versions if they started from the same one.
  ///
  /// Optional, unlike the version on [AssignRequest] and [RetimeRequest]:
  /// refusing a snapshot from a peer too old to send it would leave the watch
  /// with nothing to draw, where refusing one correction loses only that
  /// correction.
  final int? version;

  Map<String, Object?> toPayload() => {
    'changeId': changeId,
    'startedAt': startedAt.millisecondsSinceEpoch,
    'activity': activity.toPayload(),
    'version': version,
    'comment': comment,
    if (namesPlan) 'plannedEnd': plannedEnd?.millisecondsSinceEpoch,
    if (planLineId != null) 'planLineId': planLineId,
  };

  static CurrentBlock? fromPayload(Object? raw) {
    if (raw is! Map) return null;
    final changeId = raw['changeId'];
    final startedAt = raw['startedAt'];
    final version = raw['version'];
    final comment = raw['comment'];
    final activity = WearActivity.fromPayload(raw['activity']);
    if (changeId is! String || changeId.isEmpty) return null;
    if (startedAt is! int || activity == null) return null;
    return CurrentBlock(
      changeId: changeId,
      startedAt: DateTime.fromMillisecondsSinceEpoch(startedAt),
      activity: activity,
      version: version is int ? version : null,
      comment: comment is String ? comment : null,
      plannedEnd: _instant(raw['plannedEnd']),
      namesPlan: raw.containsKey('plannedEnd'),
      planLineId: _idIn(raw['planLineId']),
    );
  }
}

/// A finished block, sent so the watch can offer to go back to it and to merge
/// the running block into it.
///
/// It carries a set rather than one activity: the block just before the running
/// one can be anything, and merging into it needs it on the watch whatever it
/// tracked.
class PastBlock {
  const PastBlock({
    required this.changeId,
    required this.startedAt,
    required this.activities,
    this.version,
    this.comment,
  });

  final String changeId;
  final DateTime startedAt;
  final List<WearActivity> activities;
  final int? version;
  final String? comment;

  Map<String, Object?> toPayload() => {
    'changeId': changeId,
    'startedAt': startedAt.millisecondsSinceEpoch,
    'activities': [for (final a in activities) a.toPayload()],
    'version': version,
    'comment': comment,
  };

  static PastBlock? fromPayload(Object? raw) {
    if (raw is! Map) return null;
    final changeId = raw['changeId'];
    final startedAt = raw['startedAt'];
    final activities = raw['activities'];
    final version = raw['version'];
    final comment = raw['comment'];
    if (changeId is! String || changeId.isEmpty) return null;
    if (startedAt is! int || activities is! List) return null;
    return PastBlock(
      changeId: changeId,
      startedAt: DateTime.fromMillisecondsSinceEpoch(startedAt),
      activities: [for (final a in activities) ?WearActivity.fromPayload(a)],
      version: version is int ? version : null,
      comment: comment is String ? comment : null,
    );
  }
}

/// A block that waits to be brought back, with its plan and the block that
/// closed it: the end is what the minutes left are counted from, and the watch
/// derives it from the next boundary like every other end.
class WearPausedBlock {
  const WearPausedBlock({
    required this.block,
    required this.closedBy,
    this.plannedEnd,
    this.planLineId,
  });

  final PastBlock block;
  final PastBlock closedBy;
  final DateTime? plannedEnd;
  final String? planLineId;

  Map<String, Object?> toPayload() => {
    'block': block.toPayload(),
    'closedBy': closedBy.toPayload(),
    'plannedEnd': plannedEnd?.millisecondsSinceEpoch,
    if (planLineId != null) 'planLineId': planLineId,
  };

  static WearPausedBlock? fromPayload(Object? raw) {
    if (raw is! Map) return null;
    final block = PastBlock.fromPayload(raw['block']);
    final closedBy = PastBlock.fromPayload(raw['closedBy']);
    if (block == null || closedBy == null) return null;
    return WearPausedBlock(
      block: block,
      closedBy: closedBy,
      plannedEnd: _instant(raw['plannedEnd']),
      planLineId: _idIn(raw['planLineId']),
    );
  }
}

String? _idIn(Object? raw) => raw is String && raw.isNotEmpty ? raw : null;

DateTime? _instant(Object? raw) => raw is int ? DateTime.fromMillisecondsSinceEpoch(raw) : null;

/// Phone → watch: the whole bookmarked set, plus what is tracking right now.
///
/// A full snapshot rather than a diff: the set is small, and it means a watch
/// that missed messages while off the wrist recovers completely from the next
/// one instead of accumulating drift.
class BookmarkSnapshot extends WearMessage {
  const BookmarkSnapshot({
    required this.activities,
    this.current,
    this.past = const [],
    this.acceptsMerge = false,
    this.acceptsPause = false,
    this.paused,
    this.pausedComplete = true,
    this.next,
    this.credentialVersion = 0,
  });

  static const kind = 'bookmarks';

  final List<WearActivity> activities;

  /// The open block, or null when the phone tracks nothing — or tracks a
  /// multi-activity ("forgot to switch") block, which the watch cannot show.
  final CurrentBlock? current;

  /// The finished blocks before [current], newest first and without gaps, so
  /// the ends the watch derives from them are the phone's.
  final List<PastBlock> past;

  /// Whether the sender adopts a [MergeRequest].
  final bool acceptsMerge;

  /// Whether the sender knows [SwitchRequest.pauses] and [SwitchRequest.resumes].
  final bool acceptsPause;

  /// The blocks that wait, newest first, or null from a sender that does not
  /// know them, which is not the same as nothing waiting.
  final List<WearPausedBlock>? paused;

  /// False when [paused] was cut, so a block older than its last entry may wait
  /// without being in it.
  final bool pausedComplete;

  /// What waits of the plan of today and tomorrow, in its order, or null from a
  /// sender that has no plan, which is not the same as an empty one.
  final List<WearPlanLine>? next;

  /// How many times the sender's account has been granted or revoked — the
  /// number only, never the token.
  ///
  /// This is how the watch learns there is a credential to fetch without ever
  /// guessing. Polling for one is not an option: sync is opt-in, so most watches
  /// have nothing coming, and a device asking every half minute forever on the
  /// chance that it might is a battery cost for nothing. Advertised here instead,
  /// on a message the phone already sends whenever the catalogue changes or the
  /// peer reconnects, so it costs no extra traffic at all.
  ///
  /// When both sides sit at 0 — no account anywhere — nothing is ever asked and
  /// nothing is ever sent. That is the common case, and it is silent.
  ///
  /// The number is not a secret. It says how often the account changed and
  /// nothing else: no token, and no hint of one.
  final int credentialVersion;

  /// Whether a block that started at [startedAt] and is not in [paused] is
  /// known not to wait.
  bool listsPausesBackTo(DateTime startedAt) {
    final listed = paused;
    if (listed == null) return false;
    if (pausedComplete) return true;
    return listed.isNotEmpty && startedAt.isAfter(listed.last.block.startedAt);
  }

  /// Every block the sender names here, wherever in the snapshot it stands.
  Set<String> get changeIds => {
    ?current?.changeId,
    for (final block in past) block.changeId,
    for (final waiting in paused ?? const <WearPausedBlock>[]) ...[
      waiting.block.changeId,
      waiting.closedBy.changeId,
    ],
  };

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {
    'activities': [for (final a in activities) a.toPayload()],
    'current': current?.toPayload(),
    'past': [for (final b in past) b.toPayload()],
    'acceptsMerge': acceptsMerge,
    'acceptsPause': acceptsPause,
    if (paused case final paused?) 'paused': [for (final p in paused) p.toPayload()],
    'pausedComplete': pausedComplete,
    if (next case final next?) 'next': [for (final line in next) line.toPayload()],
    'credentialVersion': credentialVersion,
  };

  static BookmarkSnapshot fromPayload(Map<Object?, Object?> payload) {
    final raw = payload['activities'];
    final list = raw is List ? raw : const [];
    final rawPast = payload['past'];
    final pastList = rawPast is List ? rawPast : const [];
    final rawPaused = payload['paused'];
    final paused = rawPaused is List
        ? [for (final entry in rawPaused) ?WearPausedBlock.fromPayload(entry)]
        : null;
    final rawNext = payload['next'];
    final version = payload['credentialVersion'];
    return BookmarkSnapshot(
      // Unparseable entries are skipped rather than failing the whole snapshot:
      // a peer on a newer build may send fields this one does not know.
      activities: [for (final entry in list) ?WearActivity.fromPayload(entry)],
      current: CurrentBlock.fromPayload(payload['current']),
      past: [for (final entry in pastList) ?PastBlock.fromPayload(entry)],
      acceptsMerge: payload['acceptsMerge'] == true,
      acceptsPause: payload['acceptsPause'] == true,
      paused: paused,
      pausedComplete:
          payload['pausedComplete'] != false &&
          (rawPaused is! List || paused!.length == rawPaused.length),
      next: rawNext is List
          ? [for (final entry in rawNext) ?WearPlanLine.fromPayload(entry)]
          : null,
      // A peer too old to advertise one reads as 0, which is never newer than
      // anything — so an older phone simply never prompts a fetch, rather than
      // prompting one that cannot be answered.
      credentialVersion: version is int ? version : 0,
    );
  }
}

/// Watch → phone: "start tracking this, as of then", with the note the new
/// block opens with when it goes back to an earlier one.
///
/// [changeSyncId] is minted on the watch so the relay is idempotent: the phone
/// upserts that id, so a message delivered twice — or replayed from the
/// listener service's queue after the app restarts — cannot open two boundaries.
class SwitchRequest extends WearMessage {
  const SwitchRequest({
    required this.changeSyncId,
    required this.activityId,
    required this.at,
    this.comment,
    this.pauses = false,
    this.resumes,
    this.plannedEnd,
    this.planLineId,
    this.alarmTitle,
    this.alarmBody,
  });

  static const kind = 'switch';

  final String changeSyncId;
  final String activityId;
  final DateTime at;
  final String? comment;

  /// Whether the block this boundary closes waits from now on. Which block that
  /// is, the phone finds itself: it may be one the watch does not show.
  final bool pauses;

  /// The paused block this one brings back.
  final String? resumes;
  final DateTime? plannedEnd;

  /// The line of the plan this block is started from.
  final String? planLineId;

  /// What the phone's alarm says at [plannedEnd]. The native side arms it while
  /// the app is closed, with no database to read the name from.
  final String? alarmTitle;
  final String? alarmBody;

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {
    'changeSyncId': changeSyncId,
    'activityId': activityId,
    // Epoch millis, matching how the boundary is stored.
    'at': at.millisecondsSinceEpoch,
    'comment': comment,
    'pauses': pauses,
    'resumes': resumes,
    'plannedEnd': plannedEnd?.millisecondsSinceEpoch,
    if (planLineId != null) 'planLineId': planLineId,
    'alarmTitle': alarmTitle,
    'alarmBody': alarmBody,
  };

  static SwitchRequest? fromPayload(Map<Object?, Object?> payload) {
    final changeSyncId = payload['changeSyncId'];
    final activityId = payload['activityId'];
    final at = payload['at'];
    final comment = payload['comment'];
    final alarmTitle = payload['alarmTitle'];
    final alarmBody = payload['alarmBody'];
    if (changeSyncId is! String || changeSyncId.isEmpty) return null;
    if (activityId is! String || activityId.isEmpty) return null;
    if (at is! int) return null;
    return SwitchRequest(
      changeSyncId: changeSyncId,
      activityId: activityId,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      comment: comment is String ? comment : null,
      pauses: payload['pauses'] == true,
      resumes: _idIn(payload['resumes']),
      plannedEnd: _instant(payload['plannedEnd']),
      planLineId: _idIn(payload['planLineId']),
      alarmTitle: alarmTitle is String ? alarmTitle : null,
      alarmBody: alarmBody is String ? alarmBody : null,
    );
  }
}

/// Watch → phone: "I merged the block that [changeSyncId] opens into the one
/// before it, and my row for that boundary is now at [version]".
///
/// A merge deletes the boundary, so this is adopted by version the way
/// [RetimeRequest] is, and refused when the receiver holds a newer edit.
class MergeRequest extends WearMessage {
  const MergeRequest({required this.changeSyncId, required this.version});

  static const kind = 'merge';

  final String changeSyncId;

  /// The sender's row version *after* it deleted the boundary.
  final int version;

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {'changeSyncId': changeSyncId, 'version': version};

  static MergeRequest? fromPayload(Map<Object?, Object?> payload) {
    final changeSyncId = payload['changeSyncId'];
    final version = payload['version'];
    if (changeSyncId is! String || changeSyncId.isEmpty) return null;
    if (version is! int) return null;
    return MergeRequest(changeSyncId: changeSyncId, version: version);
  }
}

/// Watch → phone: "the block I'm already running is actually [activityId], and
/// my row for it is now at [version]".
///
/// [changeSyncId] names the boundary already open, not a new one. A statement
/// rather than an instruction, which is what makes it safe to replay: see
/// [RetimeRequest] for why the version is on the wire.
class AssignRequest extends WearMessage {
  const AssignRequest({
    required this.changeSyncId,
    required this.activityId,
    required this.version,
    this.planLineId,
    this.alarm,
  });

  static const kind = 'assign';

  final String changeSyncId;
  final String activityId;

  /// The sender's row version *after* it made this edit. See [RetimeRequest].
  final int version;

  /// The line of the plan the block took on with its name.
  final String? planLineId;

  final AssignAlarm? alarm;

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {
    'changeSyncId': changeSyncId,
    'activityId': activityId,
    'version': version,
    if (planLineId != null) 'planLineId': planLineId,
    ...?alarm?.toPayload(),
  };

  static AssignRequest? fromPayload(Map<Object?, Object?> payload) {
    final changeSyncId = payload['changeSyncId'];
    final activityId = payload['activityId'];
    final version = payload['version'];
    if (changeSyncId is! String || changeSyncId.isEmpty) return null;
    if (activityId is! String || activityId.isEmpty) return null;
    if (version is! int) return null;
    return AssignRequest(
      changeSyncId: changeSyncId,
      activityId: activityId,
      version: version,
      planLineId: _idIn(payload['planLineId']),
      alarm: AssignAlarm.fromPayload(payload),
    );
  }
}

/// The planned end a block took on with its name, and what the phone's alarm says
/// then. The native side reads it under the keys of a [SwitchRequest].
class AssignAlarm {
  const AssignAlarm({
    required this.startedAt,
    required this.plannedEnd,
    required this.title,
    required this.body,
  });

  final DateTime startedAt;
  final DateTime plannedEnd;
  final String title;
  final String body;

  Map<String, Object?> toPayload() => {
    'at': startedAt.millisecondsSinceEpoch,
    'plannedEnd': plannedEnd.millisecondsSinceEpoch,
    'alarmTitle': title,
    'alarmBody': body,
  };

  static AssignAlarm? fromPayload(Map<Object?, Object?> payload) {
    final startedAt = _instant(payload['at']);
    final plannedEnd = _instant(payload['plannedEnd']);
    final title = payload['alarmTitle'];
    final body = payload['alarmBody'];
    if (startedAt == null || plannedEnd == null) return null;
    if (title is! String || body is! String) return null;
    return AssignAlarm(startedAt: startedAt, plannedEnd: plannedEnd, title: title, body: body);
  }
}

/// Watch → phone: "the block I'm already running started at [at], and my row
/// for it is now at [version]".
///
/// Read it as a statement of the sender's answer, not a request to compute one.
/// [at] is what the sender actually landed on after its own clamping, so the
/// receiver adopts it the way it adopts a row pulled from the sync server —
/// version compared, value taken as-is, no re-clamping and no version bump.
///
/// That is the whole reason [version] is here. Applying a correction as a
/// *local edit* bumps the row past whatever it was, so a stale one replayed
/// from the outbox after a disconnect would outrank a newer edit made on the
/// receiving side and win everywhere. Carrying the version makes the relay obey
/// the same rule as the sync leg: strictly newer is adopted, a tie against
/// unpushed local work is refused, and a duplicate delivery is a no-op.
///
/// A payload without a version is rejected rather than guessed at — an older
/// peer's correction is ignored, which is the protocol's existing stance on
/// anything it cannot read.
class RetimeRequest extends WearMessage {
  const RetimeRequest({required this.changeSyncId, required this.at, required this.version});

  static const kind = 'retime';

  final String changeSyncId;
  final DateTime at;

  /// The sender's row version *after* it made this edit.
  final int version;

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {
    'changeSyncId': changeSyncId,
    // Epoch millis, matching how the boundary is stored.
    'at': at.millisecondsSinceEpoch,
    'version': version,
  };

  static RetimeRequest? fromPayload(Map<Object?, Object?> payload) {
    final changeSyncId = payload['changeSyncId'];
    final at = payload['at'];
    final version = payload['version'];
    if (changeSyncId is! String || changeSyncId.isEmpty) return null;
    if (at is! int) return null;
    if (version is! int) return null;
    return RetimeRequest(
      changeSyncId: changeSyncId,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      version: version,
    );
  }
}

/// Watch → phone: "send me a snapshot". Issued on watch start and whenever the
/// phone becomes reachable again, so the watch never shows a stale set for
/// longer than it has to.
///
/// It carries [credentialVersion] too, which is what keeps the account in step
/// without ever putting the token on the wire needlessly. The phone answers with
/// a [SyncCredential] only when it holds something newer, so a watch that is
/// current is told nothing — and a watch that missed a revocation while off the
/// wrist is told about it the moment it asks.
class SnapshotRequest extends WearMessage {
  const SnapshotRequest({this.credentialVersion = 0});

  static const kind = 'snapshot_request';

  /// The credential version this device already has. 0 means none.
  final int credentialVersion;

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => {'credentialVersion': credentialVersion};

  static SnapshotRequest fromPayload(Map<Object?, Object?> payload) {
    final version = payload['credentialVersion'];
    // A peer too old to send one reads as 0, so it is offered the credential —
    // which is the old behaviour, and the safe direction to be wrong in.
    return SnapshotRequest(credentialVersion: version is int ? version : 0);
  }
}

/// Watch → phone: "sync for me, I could not reach the server myself".
///
/// Not the watch's first choice. It holds the account token precisely so it can
/// talk to the backend directly, and does — this is what is left when it has no
/// route out: a Bluetooth-only watch off the wrist's wifi, where the phone is
/// the only device on a network.
///
/// Carries nothing. What to sync is never in question, only when — and the
/// phone syncs its whole database anyway, which after the relay is the watch's
/// too. Delivery is the outbox's problem, so a request made out of range waits
/// rather than being lost; arriving late costs nothing, because asking twice to
/// sync is asking once.
class SyncNowRequest extends WearMessage {
  const SyncNowRequest();

  static const kind = 'sync_now';

  @override
  String get type => kind;

  @override
  Map<String, Object?> toPayload() => const {};

  static SyncNowRequest fromPayload(Map<Object?, Object?> payload) => const SyncNowRequest();
}

/// How the peer device can be reached, as reported by the capability client.
enum WearReachability {
  /// No paired device advertising the capability at all.
  notPaired,

  /// Paired, but out of range / asleep — a send will fail.
  pairedButNotReachable,

  reachable;

  static WearReachability parse(Object? raw) => switch (raw) {
    'reachable' => WearReachability.reachable,
    'pairedButNotReachable' => WearReachability.pairedButNotReachable,
    _ => WearReachability.notPaired,
  };
}
