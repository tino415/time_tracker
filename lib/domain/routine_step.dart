/// One step of a saved routine: what a line of the day has, without a day.
class RoutineStep {
  const RoutineStep({required this.activityId, this.note, this.minutes, this.startsAt});

  /// Null for a step this app cannot read, which is then left out of the list.
  static RoutineStep? fromJson(Object? json) {
    if (json is! Map || json['activityId'] is! String) return null;
    return RoutineStep(
      activityId: json['activityId'] as String,
      note: json['note'] is String ? json['note'] as String : null,
      minutes: json['minutes'] is int ? json['minutes'] as int : null,
      startsAt: json['startsAt'] is int ? json['startsAt'] as int : null,
    );
  }

  final String activityId;
  final String? note;
  final int? minutes;
  final int? startsAt;

  RoutineStep get withoutFixedTime =>
      RoutineStep(activityId: activityId, note: note, minutes: minutes);

  Map<String, Object?> toJson() => {
    'activityId': activityId,
    'note': ?note,
    'minutes': ?minutes,
    'startsAt': ?startsAt,
  };

  @override
  bool operator ==(Object other) =>
      other is RoutineStep &&
      other.activityId == activityId &&
      other.note == note &&
      other.minutes == minutes &&
      other.startsAt == startsAt;

  @override
  int get hashCode => Object.hash(activityId, note, minutes, startsAt);
}

List<RoutineStep> routineStepsFromJson(Object? json) => [
  if (json is List)
    for (final step in json) ?RoutineStep.fromJson(step),
];
