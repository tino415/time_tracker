import '../domain/routine_step.dart';
import '../domain/wear_protocol.dart';
import 'database.dart';

/// Repository seam over [AppDatabase]. Every client (phone, watch, web) is
/// offline-first on local Drift, so there is a single local implementation
/// ([DriftActivityRepository] / [DriftChangeRepository]); cross-device sync is
/// layered on later as a *transport* over this same local DB, not an alternate
/// remote repository. Keeping the interface now means the phase-1 UI depends on
/// the seam, not on Drift directly.

/// The activity catalogue: the hierarchy, colours, bookmarks, and recency.
abstract class ActivityRepository {
  /// Live non-tombstoned activities, name order.
  Stream<List<Activity>> watchActivities();
  Future<List<Activity>> loadActivities();

  Future<Activity> createActivity({
    required String name,
    required String color,
    String? parentId,
    bool bookmarked = false,
    String? externalId,
    List<String> aliases = const [],
  });

  Future<void> renameActivity(String id, String name);
  Future<void> setColor(String id, String color);
  Future<void> setBookmarked(String id, bool bookmarked);
  Future<void> setAliases(String id, List<String> aliases);

  /// Re-parent an activity ([parentId] null moves it to the top level). A move
  /// that would create a cycle (onto itself or into its own subtree) is refused
  /// — the call is then a no-op.
  Future<void> setParent(String id, String? parentId);

  /// Bump recency (last-used-first autocomplete).
  ///
  /// [push] false records it without offering the row to the server. For the
  /// watch, where a row may have arrived over the Wear relay carrying only the
  /// fields the relay protocol has — pushing one would state the fields it does
  /// *not* have as fact, and version-LWW would let that win.
  Future<void> touchUsed(String id, DateTime at, {bool push = true});

  /// The catch-all activity behind "start now, name it later", created on first
  /// use. Idempotent, and safe to race: the id is fixed, so two devices (or two
  /// taps) converge on one row rather than making a second catch-all.
  Future<Activity> ensureUnsorted();

  /// Soft-delete: sets [Activities.deletedAt] and bumps version.
  Future<void> deleteActivity(String id);

  /// Adopt a peer's bookmarked set (the watch applying a phone snapshot).
  ///
  /// The snapshot is *authoritative for bookmarks*: listed activities are
  /// created or updated and marked bookmarked, and anything locally bookmarked
  /// but absent from it is un-bookmarked. Nothing is deleted — an activity the
  /// snapshot omits may simply not be a bookmark, and the watch has no business
  /// tombstoning the catalogue.
  Future<void> applyBookmarkSnapshot(List<WearActivity> activities);

  /// Make sure a peer's activity exists locally, without claiming it is a
  /// bookmark. Needed because the phone can be tracking something unbookmarked:
  /// the watch still has to have that row to point its copy of the block at.
  Future<void> ensurePeerActivity(WearActivity activity);
}

typedef CurrentChange = ({ActivityChange change, List<String> activityIds});

/// A marked change with the one that closed its block.
typedef PausedChange = ({
  ActivityChange change,
  List<String> activityIds,
  ActivityChange closedBy,
  List<String> closedByActivityIds,
});

/// What a block opens with, beside what it tracks.
class BlockOpening {
  const BlockOpening({this.comment, this.plannedEnd, this.planLineId});

  /// As [line] has it, with its minutes counted from [at].
  BlockOpening.ofLine(PlanLine line, {required DateTime at})
    : comment = line.note,
      plannedEnd = line.minutes == null ? null : at.add(Duration(minutes: line.minutes!)),
      planLineId = line.syncId;

  /// What [block] takes from [line] once it runs already: its own note and plan
  /// stay, and the minutes count from its start.
  factory BlockOpening.joining(ActivityChange block, PlanLine line) {
    final offered = BlockOpening.ofLine(line, at: block.changedAt);
    final hasNote = block.comment?.isNotEmpty ?? false;
    return BlockOpening(
      comment: hasNote ? block.comment : offered.comment,
      plannedEnd: block.plannedEnd ?? offered.plannedEnd,
      planLineId: line.syncId,
    );
  }

  final String? comment;
  final DateTime? plannedEnd;
  final String? planLineId;
}

/// The paused block a new one brings back, and what the new one takes from it.
class BroughtBack extends BlockOpening {
  const BroughtBack({required this.changeId, super.comment, super.plannedEnd, super.planLineId});

  final String changeId;
}

/// What a peer says about a block's plan. A null [end] is a block with no plan,
/// unlike a missing [PeerPlan], which is a peer that did not say.
class PeerPlan {
  const PeerPlan(this.end);

  final DateTime? end;
}

/// The timeline: change events and their activity sets.
abstract class ChangeRepository {
  /// Live non-tombstoned changes, newest first.
  Stream<List<ActivityChange>> watchChanges();

  /// Fires after every write to the changes, without reading them back — for
  /// listeners that only need to know that something changed.
  Stream<void> changeWrites();

  /// One-shot read of the same rows, newest first. Edits that need a boundary's
  /// *neighbours* (moving one, merging into the previous block) read this rather
  /// than racing the stream.
  Future<List<ActivityChange>> loadChanges({int? limit, DateTime? since});

  /// The live changes that carry one of [lineIds].
  Future<List<ActivityChange>> loadChangesOfLines(Iterable<String> lineIds);

  /// The current (latest) change — its set is what's tracking now.
  Future<ActivityChange?> currentChange();

  /// Live [currentChange] with its activity ids, read without the rest of the
  /// timeline.
  Stream<CurrentChange?> watchCurrentChange();

  /// Switch (the normal live action): a new change at [at] (default now)
  /// replacing the whole active set with `{activityId}`.
  ///
  /// [pauses] marks the block this one closes, and [bringsBack] takes the mark
  /// off the block it names. Either is one write with the switch, so a device
  /// that dies in between never keeps half of it. So is what the block
  /// [opensWith].
  Future<ActivityChange> switchTo(
    String activityId, {
    DateTime? at,
    bool pauses = false,
    BlockOpening? opensWith,
    BroughtBack? bringsBack,
  });

  /// The marked blocks that are closed, newest first.
  Future<List<PausedChange>> loadPausedBlocks();

  Future<void> setPaused(String changeId, bool paused);

  /// Take the marks off [changeIds] because the peer no longer has them: no
  /// version bump and nothing to push.
  Future<void> dropPausesThePeerLacks(Iterable<String> changeIds);

  /// Adopt a peer's block as it is now: the open one, or one of the finished
  /// blocks before it.
  ///
  /// Unlike [applyRelayedSwitch] this is not an event and is **not** skipped
  /// when the change already exists — a snapshot is authoritative, and the same
  /// change can legitimately come back re-pointed (an unnamed block that has
  /// since been named), retimed or with another note. Skipping it is how a
  /// watch stays stuck on "unnamed" after the phone names the block.
  ///
  /// Idempotent in the sense that matters: applying the same snapshot twice
  /// writes nothing the second time.
  ///
  /// [version] is the sender's, and seeds this device's copy so the two
  /// counters can be compared afterwards. Null from a peer that does not send
  /// one, which leaves the local version alone. A block older than this device's
  /// own version is refused whole: the peer answered from before that edit.
  ///
  /// A null [plan], [paused] or [planLineId] is a peer that did not say, and
  /// keeps what is stored. Returns false when the block was refused.
  Future<bool> applyPeerBlock({
    required String changeSyncId,
    required List<String> activityIds,
    required DateTime at,
    required int? version,
    required String? comment,
    PeerPlan? plan,
    bool? paused,
    String? planLineId,
  });

  /// Apply a switch relayed from a peer, under an id the peer minted, opening
  /// with [comment] as its note.
  ///
  /// Idempotent by construction: if [changeSyncId] already exists the call does
  /// nothing. That is what makes the Wear relay safe to deliver twice — once
  /// live and once replayed from the listener service's queue after a restart.
  /// Returns true when a boundary was actually opened.
  ///
  /// [pauses] marks whichever block the boundary closes on *this* device, and
  /// [resumes] is the paused block it brings back, whose plan line the new block
  /// takes over when no [planLineId] says otherwise.
  Future<bool> applyRelayedSwitch({
    required String changeSyncId,
    required String activityId,
    required DateTime at,
    String? comment,
    bool pauses = false,
    String? resumes,
    DateTime? plannedEnd,
    String? planLineId,
  });

  /// Adopt a peer's merge: the boundary it deleted, at the version it reached.
  ///
  /// The same rule as [applyRelayedRetime]: refused when this device holds a
  /// newer edit of that boundary, and refused for the earliest boundary, which
  /// has no block before it to merge into. Returns whether it was adopted. Like
  /// [deleteChange], it takes the mark off a block that runs again.
  Future<bool> applyRelayedDelete({required String changeSyncId, required int version});

  /// Soft-delete the live boundaries in [from]..[to] that the peer's snapshot
  /// no longer has, except [keep]. A watch-only adoption: no version bump and
  /// nothing to push back.
  Future<void> dropChangesThePeerLacks({
    required DateTime from,
    required DateTime to,
    required Set<String> keep,
  });

  /// One change by its id, or null. Callers that need a row's *version* — the
  /// relay puts it on the wire — read it here rather than scanning
  /// [loadChanges].
  Future<ActivityChange?> changeById(String syncId);

  /// Adopt a peer's correction to a boundary both devices already have.
  ///
  /// The counterpart to [applyRelayedSwitch] for edits rather than events, and
  /// the reason the two cannot share a path: a switch is idempotent because a
  /// known id is skipped, while "the start is X" is a valid thing to say twice
  /// and about a row that keeps changing. So these compare versions instead,
  /// with exactly the rule `SyncStore` applies to a row pulled from the server:
  /// strictly newer is adopted, an equal version loses to unpushed local work,
  /// and the value is written *at the version it arrived with* rather than
  /// bumped past it.
  ///
  /// That last part is the point. Applying a relayed correction as a local edit
  /// bumps it above whatever the receiver had, so a stale one — replayed from
  /// the outbox after a disconnect — would beat a newer local edit and then
  /// propagate that stale value through the next sync.
  ///
  /// Returns whether the correction was adopted. Both no-op on a change this
  /// device does not have: a correction names a boundary, it cannot open one.
  ///
  /// [at] is still clamped against *this* device's neighbours. Adopting a
  /// version settles whose answer is newer, not whether that answer fits here —
  /// the sender may have been working from a snapshot that predates a boundary
  /// already on the record, and no relay may reorder two blocks.
  Future<bool> applyRelayedRetime({
    required String changeSyncId,
    required DateTime at,
    required int version,
    DateTime Function()? clock,
  });

  /// See [applyRelayedRetime]. No-op too when [activityId] is unknown here,
  /// which would otherwise break the join row's foreign key. What the block
  /// [takes] is written with it.
  Future<bool> applyRelayedAssign({
    required String changeSyncId,
    required String activityId,
    required int version,
    BlockOpening? takes,
  });

  /// Live join rows across all changes (change id -> activity id). Combined with
  /// [watchChanges] and the activity catalogue to derive the timeline reactively.
  Stream<List<ActivityChangeActivity>> watchChangeActivityLinks();

  /// Retrospective "forgot to switch": add an activity to an existing change's
  /// set (no new boundary).
  Future<void> addActivityToChange(String changeId, String activityId);

  /// Undo a tag: remove an activity from a change's set. The last activity
  /// cannot be removed (a block always tracks something) — call is a no-op then.
  ///
  /// Callers wanting "remove whatever this is" for the *last* activity should
  /// use [TrackerController.untagActivity], which re-points the block at the
  /// catch-all instead of refusing.
  Future<void> removeActivityFromChange(String changeId, String activityId);

  /// Swap one member of a change's set, leaving the rest alone.
  ///
  /// Not remove-then-add: on a single-activity block the remove would be refused
  /// by the empty-set guard, so the two steps are not interchangeable with the
  /// one operation. A no-op if [from] is not in the set, or [to] already is.
  Future<void> replaceActivityInChange(
    String changeId,
    String from,
    String to, {
    BlockOpening? takes,
  });

  /// Replace a change's whole activity set with exactly `{activityId}`, leaving
  /// its [ActivityChanges.changedAt] alone.
  ///
  /// This is how an unnamed block is answered later: no new boundary, so the
  /// elapsed time — including the seconds spent deciding — stays with the block
  /// and lands on the activity finally chosen. What the block [takes] on with
  /// its name is the same write.
  Future<void> setChangeActivity(String changeId, String activityId, {BlockOpening? takes});

  Future<void> setOpening(String changeId, BlockOpening opening);

  Future<void> setComment(String changeId, String? comment);

  Future<void> setPlannedEnd(String changeId, DateTime? plannedEnd);

  /// Resize: move a boundary. Because boundaries are shared, this retimes the
  /// end of the previous block and the start of the next at once.
  Future<void> setChangedAt(String changeId, DateTime at);

  /// Soft-delete a change (merges the adjacent blocks). Deleting the running
  /// one lets the block before it run on, so that one is no longer paused.
  Future<void> deleteChange(String id);

  /// The activity ids active from [changeId].
  Future<List<String>> activityIdsForChange(String changeId);

  Future<Map<String, List<String>>> activityIdsForChanges(List<String> changeIds);
}

const maxPlanNoteLength = 200;
const maxRoutineSteps = 40;
const maxRoutineNameLength = 60;

/// The plan: the lines of every day and the saved routines.
abstract class PlanRepository {
  /// Live non-tombstoned lines of every day, in order.
  Stream<List<PlanLine>> watchLines();
  Future<List<PlanLine>> loadLines();
  Future<PlanLine?> lineById(String syncId);

  /// Fires after every write to the lines or the routines.
  Stream<void> planWrites();

  /// Adds [steps] to [day] in front of [before], or at the end when null. With a
  /// [routineName] they are one run of that routine.
  Future<List<PlanLine>> addLines({
    required String day,
    required List<RoutineStep> steps,
    PlanLine? before,
    String? routineName,
  });

  Future<void> setLineMinutes(String id, int? minutes);
  Future<void> setLineFixedTime(String id, int? startsAt);
  Future<void> setLineNote(String id, String? note);

  /// Moves [lines] to [day] in front of [before], or to its end when null,
  /// keeping their order.
  Future<void> moveLines(
    List<PlanLine> lines, {
    required String day,
    PlanLine? before,
    bool dropFixedTime = false,
    bool leaveRoutine = false,
  });

  Future<void> dropLines(Iterable<String> ids);
  Future<void> restoreLines(Iterable<String> ids);

  /// Live non-tombstoned routines, name order.
  Stream<List<Routine>> watchRoutines();
  Future<Routine> createRoutine({required String name, List<RoutineStep> steps = const []});
  Future<void> renameRoutine(String id, String name);
  Future<void> changeRoutineSteps(
    String id,
    List<RoutineStep> Function(List<RoutineStep> steps) change,
  );
  Future<void> dropRoutine(String id);
  Future<void> restoreRoutine(String id);
}
