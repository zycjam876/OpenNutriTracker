import 'dart:convert';

/// Food-log fork: reads a workout log file (docs/food-log-import.md,
/// "Workouts") into plain workouts, and splits a fitness tracker's
/// measured energy across a workout's exercises.
///
/// Parsing is pure: nothing here touches storage. Turning the result into
/// diary activities, and finding the tracker sessions to match, is
/// `ImportWorkoutsJsonUsecase`'s job.
class JsonWorkoutImporter {
  /// Every activity written by this import carries an external id with
  /// this prefix. It marks the row as imported from a file (so the Health
  /// Connect workout import never mistakes it for a tracker session) and
  /// is the re-import dedupe key.
  static const externalIdPrefix = 'ont-import:';

  /// Stored in the activity's description so a later tracker session can
  /// tell which rows may be re-estimated:
  /// * [estimatedMarker]: energy from the MET formula, no tracker data yet.
  /// * [givenMarker]: energy written in the file. Never changed.
  /// * [trackerMarker]: a share of a tracker session's measured energy.
  static const estimatedMarker = 'ont-import:estimated';
  static const givenMarker = 'ont-import:given';
  static const trackerMarker = 'ont-import:tracker';

  /// MET used when an exercise names no activity type, code or MET. Roughly
  /// a moderate gym effort (the compendium's general resistance training
  /// sits at 3.5, circuit training near 4.3).
  static const defaultMet = 4.0;

  /// Clock time a workout without its own `time` starts at, when no
  /// tracker session that day says otherwise.
  static const defaultStart = (h: 12, m: 0);

  static WorkoutImportResult parse(String content, {DateTime? now}) {
    final today = now ?? DateTime.now();
    final errors = <String>[];
    final Object? decoded;
    try {
      decoded = jsonDecode(content);
    } on FormatException catch (e) {
      return WorkoutImportResult(const [], ['Not valid JSON: ${e.message}']);
    }

    final List<Object?> rawWorkouts;
    if (decoded is Map && decoded['workouts'] is List) {
      rawWorkouts = decoded['workouts'] as List;
    } else if (decoded is List) {
      rawWorkouts = decoded;
    } else if (decoded is Map && decoded['exercises'] is List) {
      rawWorkouts = [decoded];
    } else {
      return WorkoutImportResult(const [], [
        'Expected {"workouts": [...]} with a list of workouts',
      ]);
    }

    final workouts = <ImportedWorkout>[];
    final seenIds = <String, int>{};
    for (var w = 0; w < rawWorkouts.length; w++) {
      final raw = rawWorkouts[w];
      final label = 'Workout ${w + 1}';
      if (raw is! Map) {
        errors.add('$label: not an object');
        continue;
      }
      final date = _parseDate(raw['date'], today);
      if (date == null) {
        errors.add('$label: date must be YYYY-MM-DD');
        continue;
      }
      final time = raw['time'];
      ({int h, int m})? start;
      if (time != null) {
        start = _parseTime(time);
        if (start == null) {
          errors.add('$label: time must be HH:MM (24-hour)');
          continue;
        }
      }
      final rawExercises = raw['exercises'];
      if (rawExercises is! List || rawExercises.isEmpty) {
        errors.add('$label: needs a non-empty "exercises" list');
        continue;
      }
      final exercises = <ImportedExercise>[];
      var bad = false;
      for (var e = 0; e < rawExercises.length; e++) {
        final parsed = _parseExercise(
          rawExercises[e],
          '$label, exercise ${e + 1}',
        );
        if (parsed.error != null) {
          errors.add(parsed.error!);
          bad = true;
          break;
        }
        exercises.add(parsed.exercise!);
      }
      if (bad) continue;

      final title = _string(raw['name']);
      final baseId =
          _string(raw['id']) ??
          'fp-${_fingerprint([_isoDate(date), if (start != null) '${start.h}:${start.m}', title ?? '', for (final x in exercises) '${x.name}|${x.minutes}'])}';
      final repeat = seenIds.update(baseId, (n) => n + 1, ifAbsent: () => 0);
      workouts.add(
        ImportedWorkout(
          id: repeat == 0 ? baseId : '$baseId-$repeat',
          name: title,
          date: date,
          start: start == null
              ? null
              : DateTime(date.year, date.month, date.day, start.h, start.m),
          matchTracker: raw['matchTracker'] is bool
              ? raw['matchTracker'] as bool
              : true,
          exercises: exercises,
        ),
      );
    }
    return WorkoutImportResult(workouts, errors);
  }

  static ({ImportedExercise? exercise, String? error}) _parseExercise(
    Object? raw,
    String label,
  ) {
    if (raw is! Map) return (exercise: null, error: '$label: not an object');
    final name = _string(raw['name']);
    if (name == null) return (exercise: null, error: '$label: needs a name');
    final minutes = _number(raw['minutes']);
    if (minutes == null || minutes <= 0) {
      return (exercise: null, error: '$label: minutes must be above 0');
    }
    final kcal = _number(raw['kcal']);
    if (kcal != null && kcal < 0) {
      return (exercise: null, error: '$label: kcal cannot be negative');
    }
    final met = _number(raw['met']);
    if (met != null && met <= 0) {
      return (exercise: null, error: '$label: met must be above 0');
    }
    return (
      exercise: ImportedExercise(
        name: name,
        details: _string(raw['details']),
        minutes: minutes.toDouble(),
        kcal: kcal?.toDouble(),
        met: met?.toDouble(),
        activityType: _string(raw['activity'])?.toUpperCase(),
        code: _string(raw['code']),
      ),
      error: null,
    );
  }

  /// Splits [trackerKcal] across the exercises that have no energy of
  /// their own, weighted by MET × minutes, after taking out what the file
  /// already gives. Exercises with their own `kcal` keep it. Returns one
  /// figure per exercise, in order.
  ///
  /// When the given figures already exceed the tracker's, the rest get 0:
  /// the file is the user's word and wins over the device.
  static List<double> splitTrackerEnergy({
    required List<double?> givenKcal,
    required List<double> weights,
    required double trackerKcal,
  }) {
    assert(givenKcal.length == weights.length);
    final given = givenKcal.fold<double>(0, (sum, k) => sum + (k ?? 0));
    final remaining = (trackerKcal - given).clamp(0, double.infinity);
    var openWeight = 0.0;
    var openCount = 0;
    for (var i = 0; i < givenKcal.length; i++) {
      if (givenKcal[i] == null) {
        openWeight += weights[i];
        openCount++;
      }
    }
    return [
      for (var i = 0; i < givenKcal.length; i++)
        givenKcal[i] ??
            (openWeight > 0
                ? remaining * weights[i] / openWeight
                : remaining / openCount),
    ];
  }

  /// Start of each exercise when they run back to back from [start], in
  /// the order listed.
  static List<DateTime> exerciseStarts(
    DateTime start,
    List<ImportedExercise> exercises,
  ) {
    var at = start;
    return [
      for (final e in exercises)
        (() {
          final s = at;
          at = at.add(Duration(seconds: (e.minutes * 60).round()));
          return s;
        })(),
    ];
  }

  /// "Goblet squat (3×10 @ 35 lb)", or just the name.
  static String displayName(ImportedExercise e) =>
      e.details == null ? e.name : '${e.name} (${e.details})';

  static DateTime? _parseDate(Object? value, DateTime today) {
    if (value == null) return DateTime(today.year, today.month, today.day);
    if (value is! String) return null;
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    final y = int.parse(match[1]!);
    final m = int.parse(match[2]!);
    final d = int.parse(match[3]!);
    final date = DateTime(y, m, d);
    if (date.month != m || date.day != d) return null;
    return date;
  }

  static ({int h, int m})? _parseTime(Object? value) {
    if (value is! String) return null;
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
    if (match == null) return null;
    final h = int.parse(match[1]!);
    final m = int.parse(match[2]!);
    if (h > 23 || m > 59) return null;
    return (h: h, m: m);
  }

  static String? _string(Object? value) {
    if (value == null) return null;
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  static num? _number(Object? value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value.trim());
    return null;
  }

  static String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// FNV-1a, 64-bit, as hex. Stable across runs and platforms, which is all
  /// a re-import key needs.
  static String _fingerprint(List<String> parts) {
    var hash = BigInt.parse('cbf29ce484222325', radix: 16);
    final prime = BigInt.parse('100000001b3', radix: 16);
    final mask = (BigInt.one << 64) - BigInt.one;
    for (final byte in utf8.encode(parts.join('\u001f'))) {
      hash = ((hash ^ BigInt.from(byte)) * prime) & mask;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }
}

class WorkoutImportResult {
  final List<ImportedWorkout> workouts;
  final List<String> errors;

  const WorkoutImportResult(this.workouts, this.errors);
}

class ImportedWorkout {
  /// The file's own id for the workout, or a fingerprint of it.
  final String id;
  final String? name;

  /// The day, at midnight.
  final DateTime date;

  /// When the first exercise began, if the file says.
  final DateTime? start;

  /// Whether to combine the workout with tracker sessions it overlaps.
  final bool matchTracker;
  final List<ImportedExercise> exercises;

  const ImportedWorkout({
    required this.id,
    required this.name,
    required this.date,
    required this.start,
    required this.matchTracker,
    required this.exercises,
  });

  double get totalMinutes => exercises.fold(0, (sum, e) => sum + e.minutes);

  String externalIdFor(int index) =>
      '${JsonWorkoutImporter.externalIdPrefix}$id#$index';
}

class ImportedExercise {
  final String name;
  final String? details;
  final double minutes;
  final double? kcal;
  final double? met;

  /// Health Connect exercise type name, e.g. `WALKING_TREADMILL`.
  final String? activityType;

  /// 2024 Compendium code, e.g. `17160`.
  final String? code;

  const ImportedExercise({
    required this.name,
    required this.details,
    required this.minutes,
    required this.kcal,
    required this.met,
    required this.activityType,
    required this.code,
  });
}
