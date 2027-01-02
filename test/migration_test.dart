// Schema migrations, exercised by building an old database by hand and letting
// drift upgrade it. Cheap to write and the only thing that catches a migration
// that works on a fresh install but not on a real device's existing data.
//
//   v1 -> v2  activity_changes.changed_at moved from unix seconds to epoch
//             millis, so boundaries inside the same second stay ordered.
//   v2 -> v3  sync bookkeeping: a `dirty` flag on both syncable tables and the
//             sync_meta table holding the server cursor.
//   v3 -> v4  the wear_outbox table, holding relay messages the peer was not
//             there to receive.
//   v4 -> v5  activities.aliases, the extra words an activity is searched by.
//   v5 -> v6  activity_changes.planned_end, when a block should be done.
//   v6 -> v7  activity_changes.paused, whether a block waits to be brought back.
//   v7 -> v8  the plan: plan_lines, routines and activity_changes.plan_line_id.

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:time_tracker/data/database.dart';
import 'package:time_tracker/domain/routine_step.dart';

/// The v1 shape of the schema. Later migrations run over *all* of it, so it has
/// to be complete — a partial fixture would pass a migration that fails on a
/// real device.
const _v1Schema = '''
  CREATE TABLE activities (
    sync_id TEXT NOT NULL,
    parent_id TEXT NULL REFERENCES activities (sync_id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    color TEXT NOT NULL,
    bookmarked INTEGER NOT NULL DEFAULT 0,
    last_used_at INTEGER NULL,
    external_id TEXT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted_at INTEGER NULL,
    PRIMARY KEY (sync_id)
  );
  CREATE TABLE activity_changes (
    sync_id TEXT NOT NULL,
    changed_at INTEGER NOT NULL,
    comment TEXT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted_at INTEGER NULL,
    PRIMARY KEY (sync_id)
  );
  CREATE TABLE activity_change_activities (
    activity_change_id TEXT NOT NULL REFERENCES activity_changes (sync_id) ON DELETE CASCADE,
    activity_id TEXT NOT NULL REFERENCES activities (sync_id) ON DELETE CASCADE,
    PRIMARY KEY (activity_change_id, activity_id)
  );
''';

/// Writes a v1 database with one activity and one change, and returns the file.
File _writeV1(Directory dir, DateTime at) {
  final file = File('${dir.path}/db.sqlite');
  final v1 = sqlite3.open(file.path);
  v1.execute(_v1Schema);
  v1.execute('INSERT INTO activities (sync_id, name, color) VALUES (?, ?, ?)', [
    'a1',
    'Deep work',
    '#4F8FEE',
  ]);
  v1.execute(
    'INSERT INTO activity_changes (sync_id, changed_at) VALUES (?, ?)',
    ['c1', at.millisecondsSinceEpoch ~/ 1000], // v1 stored seconds
  );
  v1.execute('INSERT INTO activity_change_activities VALUES (?, ?)', ['c1', 'a1']);
  v1.execute('PRAGMA user_version = 1');
  v1.close();
  return file;
}

/// Lets drift bring [file] up to date, then takes away what v8 added.
Future<void> _upgradeToV7(File file) async {
  final latest = AppDatabase.forTesting(NativeDatabase(file));
  await latest.select(latest.activityChanges).get();
  await latest.close();

  _alter(file, 'DROP TABLE plan_lines', toVersion: 7);
  _alter(file, 'DROP TABLE routines', toVersion: 7);
  _alter(file, 'ALTER TABLE activity_changes DROP COLUMN plan_line_id', toVersion: 7);
}

Future<void> _upgradeToV6(File file) async {
  await _upgradeToV7(file);
  _alter(file, 'ALTER TABLE activity_changes DROP COLUMN paused', toVersion: 6);
}

Future<void> _upgradeToV5(File file) async {
  await _upgradeToV6(file);
  _alter(file, 'ALTER TABLE activity_changes DROP COLUMN planned_end', toVersion: 5);
}

void _alter(File file, String statement, {required int toVersion}) {
  final raw = sqlite3.open(file.path);
  raw.execute(statement);
  raw.execute('PRAGMA user_version = $toVersion');
  raw.close();
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('time_tracker_migration');
  });

  tearDown(() => dir.delete(recursive: true));

  test('v1 -> v3 rescales changed_at from seconds to milliseconds', () async {
    final at = DateTime(2026, 1, 5, 9, 30); // whole second, so the rescale is exact
    final db = AppDatabase.forTesting(NativeDatabase(_writeV1(dir, at)));
    addTearDown(db.close);

    final rows = await db.select(db.activityChanges).get();
    expect(rows.single.changedAt, at);
  });

  test('v1 -> v3 adds sync bookkeeping, with existing rows pending', () async {
    final db = AppDatabase.forTesting(NativeDatabase(_writeV1(dir, DateTime(2026, 1, 5, 9))));
    addTearDown(db.close);

    // Everything that predates the sync feature has never reached a server, so
    // it has to start dirty or it would never be pushed.
    expect((await db.select(db.activities).getSingle()).dirty, isTrue);
    expect((await db.select(db.activityChanges).getSingle()).dirty, isTrue);

    // The cursor table exists and is empty — a first sync pulls everything.
    expect(await db.select(db.syncMeta).get(), isEmpty);
  });

  test('the upgrade preserves the data it migrates', () async {
    final db = AppDatabase.forTesting(NativeDatabase(_writeV1(dir, DateTime(2026, 1, 5, 9))));
    addTearDown(db.close);

    final activity = await db.select(db.activities).getSingle();
    expect(activity.name, 'Deep work');
    expect(activity.color, '#4F8FEE');
    expect(activity.version, 1);

    // The join survives too — a migration that dropped it would silently empty
    // every block on the timeline.
    final links = await db.select(db.activityChangeActivities).get();
    expect(links.single.activityChangeId, 'c1');
    expect(links.single.activityId, 'a1');
  });

  test('v3 -> v4 adds the relay outbox, empty', () async {
    // Purely additive, and nothing to backfill: an empty outbox is the same as
    // not having one. Anything the watch failed to relay before this upgrade
    // was dropped at the time and cannot be recovered from an older database.
    final db = AppDatabase.forTesting(NativeDatabase(_writeV1(dir, DateTime(2026, 1, 5, 9))));
    addTearDown(db.close);

    expect(await db.select(db.wearOutbox).get(), isEmpty);

    // Usable, not merely present — an autoincrement primary key that did not
    // survive the migration would only show up on the first parked message.
    await db.into(db.wearOutbox).insert(WearOutboxCompanion.insert(type: 'switch', payload: '{}'));
    expect((await db.select(db.wearOutbox).getSingle()).id, isPositive);
  });

  test('v4 -> v5 gives existing activities no aliases', () async {
    final db = AppDatabase.forTesting(NativeDatabase(_writeV1(dir, DateTime(2026, 1, 5, 9))));
    addTearDown(db.close);

    expect((await db.select(db.activities).getSingle()).aliases, isEmpty);
  });

  test('v5 -> v6 gives existing blocks no plan, and room for one', () async {
    final at = DateTime(2026, 1, 5, 9);
    final file = _writeV1(dir, at);
    await _upgradeToV5(file);

    final db = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(db.close);

    final block = await db.select(db.activityChanges).getSingle();
    expect(block.changedAt, at);
    expect(block.plannedEnd, isNull);

    final plannedEnd = DateTime(2026, 1, 5, 9, 25);
    await db
        .update(db.activityChanges)
        .write(ActivityChangesCompanion(plannedEnd: Value(plannedEnd)));
    expect((await db.select(db.activityChanges).getSingle()).plannedEnd, plannedEnd);
  });

  test('v6 -> v7 adds the paused mark and reads everything from the server again', () async {
    final file = _writeV1(dir, DateTime(2026, 1, 5, 9));
    await _upgradeToV6(file);
    final v6 = sqlite3.open(file.path);
    v6.execute("INSERT INTO sync_meta (key, value) VALUES ('cursor', '42'), ('token', 'secret')");
    v6.close();

    final db = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(db.close);

    expect((await db.select(db.activityChanges).getSingle()).paused, isNull);
    final meta = await db.select(db.syncMeta).get();
    expect({for (final row in meta) row.key: row.value}, {'token': 'secret'});

    await db.update(db.activityChanges).write(const ActivityChangesCompanion(paused: Value(true)));
    expect((await db.select(db.activityChanges).getSingle()).paused, isTrue);
  });

  test('v7 -> v8 makes room for a plan and reads everything from the server again', () async {
    final file = _writeV1(dir, DateTime(2026, 1, 5, 9));
    await _upgradeToV7(file);
    final v7 = sqlite3.open(file.path);
    v7.execute("INSERT INTO sync_meta (key, value) VALUES ('cursor', '42'), ('token', 'secret')");
    v7.close();

    final db = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(db.close);

    expect((await db.select(db.activityChanges).getSingle()).planLineId, isNull);
    expect(await db.select(db.planLines).get(), isEmpty);
    expect(await db.select(db.routines).get(), isEmpty);
    final meta = await db.select(db.syncMeta).get();
    expect({for (final row in meta) row.key: row.value}, {'token': 'secret'});

    const steps = [RoutineStep(activityId: 'a1', minutes: 20, startsAt: 480)];
    await db
        .into(db.routines)
        .insert(RoutinesCompanion.insert(syncId: 'r1', name: 'Morning', steps: steps));
    expect((await db.select(db.routines).getSingle()).steps, steps);
  });
}
