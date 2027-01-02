import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/sync_protocol.dart';
import 'providers.dart';
import 'sync_account.dart';
import 'sync_store.dart';
import 'sync_transport.dart';
import 'wear_sync.dart' show isWatchProvider;

/// The outcome of one sync, for the UI's status line.
class SyncResult {
  const SyncResult({required this.pushed, required this.pulled, required this.rejected});

  final int pushed;
  final int pulled;

  /// Rows the server refused as stale. Not an error — the newer version came
  /// back in the same response and has already been adopted — but worth
  /// surfacing, because it means an edit made on this device was superseded.
  final int rejected;

  static const none = SyncResult(pushed: 0, pulled: 0, rejected: 0);
}

/// Drives one sync: push what is pending, adopt what comes back, move the
/// cursor.
///
/// Deliberately manual rather than a background loop. This app is offline-first
/// and the local database is authoritative; syncing is how devices *agree*, not
/// how they work, so it runs when asked and its failures are inert.
class SyncService {
  SyncService({required SyncStore store, required SyncTransport transport, required String backend})
    : _store = store,
      _transport = transport,
      _backend = backend;

  final SyncStore _store;
  final SyncTransport _transport;

  /// Identifies which server this device's cursor and dirty flags refer to.
  final String _backend;

  bool _running = false;

  /// Round trips until the server has nothing more to send. Concurrent calls
  /// collapse: a second sync while one is in flight would push the same rows
  /// twice and race on the cursor.
  Future<SyncResult> syncNow() async {
    if (_running) return SyncResult.none;
    _running = true;
    try {
      // Before anything else: if this device last synced somewhere else, its
      // cursor and dirty flags describe that server, not this one.
      await _store.adoptBackend(_backend);

      final records = await _store.pendingRecords();
      var round = await _exchange(
        activities: await _store.pendingActivities(),
        changes: await _store.pendingChanges(),
        records: records,
      );
      final rounds = [round];
      while (round.more) {
        try {
          round = await _exchange(
            activities: const [],
            changes: const [],
            records: records == null ? null : const [],
          );
        } on SyncException {
          // The finished rounds are saved, cursor included, and the next sync
          // resumes from there.
          break;
        }
        rounds.add(round);
      }
      return _summarise(rounds);
    } finally {
      _running = false;
    }
  }

  /// A row sent again because the cursor stopped short of it counts once.
  SyncResult _summarise(List<_Round> rounds) => SyncResult(
    pushed: rounds.fold(0, (sum, r) => sum + r.pushed),
    pulled: {for (final r in rounds) ...r.pulled}.length,
    rejected: rounds.fold(0, (sum, r) => sum + r.rejected),
  );

  Future<_Round> _exchange({
    required List<ActivityDto> activities,
    required List<ChangeDto> changes,
    required List<RecordDto>? records,
  }) async {
    final cursor = await _store.cursor();

    final response = await _transport.exchange(
      SyncRequest(cursor: cursor, activities: activities, changes: changes, records: records),
    );

    final rejected = response.rejected.toSet();
    final sentRecords = response.records == null ? const <RecordDto>[] : records ?? const [];

    // Mark clean only what was not rejected, and only at the version pushed —
    // a row edited while the request was in flight stays dirty and goes next
    // time. Rejected rows stay dirty too, but the authoritative version came
    // back in this same response and is adopted below, which is what stops
    // them being re-pushed forever.
    await _store.markSynced(
      activityVersions: {
        for (final a in activities)
          if (!rejected.contains(a.syncId)) a.syncId: a.version,
      },
      changeVersions: {
        for (final c in changes)
          if (!rejected.contains(c.syncId)) c.syncId: c.version,
      },
      recordVersions: {
        for (final r in sentRecords)
          if (!rejected.contains(r.syncId)) r.syncId: r.version,
      },
    );

    // Activities first: a change's links reference them, and a link naming an
    // unknown activity is skipped rather than applied.
    //
    // As one batch, not row by row: the server orders by `seq`, which puts a
    // reparented child before the parent it points at.
    final pulled = await _store.applyRemoteActivities(response.activities);
    for (final dto in response.changes) {
      if (await _store.applyRemoteChange(dto)) pulled.add(dto.syncId);
    }
    for (final dto in response.records ?? const <RecordDto>[]) {
      if (await _store.applyRemoteRecord(dto)) pulled.add(dto.syncId);
    }

    // Last: an interrupted sync must re-pull rather than skip. Adopting is
    // idempotent, so replaying a page costs nothing; missing one loses data.
    //
    // Unmoved means unwritten — the client twin of the server's zero-seq
    // guard. An idle poll otherwise upserts an identical cursor row, which
    // re-runs every syncMeta watch query just so a distinct() somewhere can
    // discard the result, and hands any future watcher added without one the
    // rebuild loop back.
    final cursorMoved = response.cursor != cursor;
    final startsOver = await _startsOver(asked: records != null, answer: response);
    if (cursorMoved && !startsOver) await _store.setCursor(response.cursor);

    return (
      pushed: activities.length + changes.length + sentRecords.length - rejected.length,
      pulled: pulled,
      rejected: rejected.length,
      // A cursor that did not move would ask for the same page again.
      more: response.hasMore && cursorMoved && !startsOver,
    );
  }

  Future<bool> _startsOver({required bool asked, required SyncResponse answer}) async {
    if (!asked) return false;
    if (answer.records != null) return _store.startOverIfServerLackedPlans();
    await _store.rememberServerLacksPlans();
    return false;
  }
}

typedef _Round = ({int pushed, Set<String> pulled, int rejected, bool more});

/// Where the backend lives. Only the URL is built in — the token is per account
/// and lives in the local database, because a token compiled into a web build is
/// served to everyone who loads the page.
class SyncConfig {
  const SyncConfig({this.baseUrl});

  final String? baseUrl;

  bool get hasServer => (baseUrl ?? '').isNotEmpty;
}

/// Supplied at build time:
///   flutter build web --dart-define=SYNC_URL=https://example.workers.dev/
///
/// Without it the app never offers sync at all.
final syncConfigProvider = Provider<SyncConfig>((ref) {
  return const SyncConfig(baseUrl: String.fromEnvironment('SYNC_URL'));
});

final syncStoreProvider = Provider<SyncStore>((ref) {
  return SyncStore(ref.watch(databaseProvider), pushesPlans: !ref.watch(isWatchProvider));
});

/// Null until this device has both a server and an account — which is the state
/// every new install starts in, and why every caller has to handle it.
final syncServiceProvider = Provider<SyncService?>((ref) {
  final config = ref.watch(syncConfigProvider);
  final token = ref.watch(syncTokenProvider).valueOrNull;
  if (!config.hasServer || token == null) return null;

  final transport = HttpSyncTransport(baseUrl: Uri.parse(config.baseUrl!), token: token);
  ref.onDispose(transport.close);

  return SyncService(
    store: ref.watch(syncStoreProvider),
    transport: transport,
    // Identity includes the token: joining a *different* account is as much a
    // change of backend as pointing at a different server, and carrying a cursor
    // across either is silently destructive.
    backend: '${config.baseUrl}#${token.hashCode}',
  );
});
