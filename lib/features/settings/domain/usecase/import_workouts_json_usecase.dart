import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_dbo.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/domain/entity/physical_activity_entity.dart';
import 'package:opennutritracker/core/domain/entity/user_activity_entity.dart';
import 'package:opennutritracker/core/domain/usecase/add_tracked_day_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/delete_user_activity_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_physical_activity_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_user_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/import_workouts_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/log_user_activity_usecase.dart';
import 'package:opennutritracker/core/utils/calc/day_boundary_calc.dart';
import 'package:opennutritracker/core/utils/calc/macro_calc.dart';
import 'package:opennutritracker/core/utils/id_generator.dart';
import 'package:opennutritracker/core/utils/json_workout_importer.dart';
import 'package:opennutritracker/core/utils/tracked_day_lock.dart';

/// One exercise the import would write, with where its energy came from.
class WorkoutImportEntry {
  final ImportedWorkout workout;
  final UserActivityEntity activity;

  const WorkoutImportEntry(this.workout, this.activity);

  /// [JsonWorkoutImporter.estimatedMarker], [JsonWorkoutImporter.givenMarker]
  /// or [JsonWorkoutImporter.trackerMarker].
  String get energySource => activity.physicalActivityEntity.description;
}

/// A parsed workout file the user has not confirmed yet.
class WorkoutImportPreview {
  final List<WorkoutImportEntry> entries;

  /// Tracker sessions (imported from Health Connect) that the file's
  /// workouts replace: their energy is split across the exercises.
  final List<UserActivityEntity> replacedTrackerSessions;

  /// Workouts skipped because an earlier import already filed them.
  final int duplicates;
  final List<String> errorMessages;
  final ProfileStamp startedOn;

  const WorkoutImportPreview({
    required this.entries,
    required this.replacedTrackerSessions,
    required this.duplicates,
    required this.errorMessages,
    required this.startedOn,
  });

  List<String> get messages => [
    ...errorMessages,
    if (duplicates > 0)
      '$duplicates ${duplicates == 1 ? 'workout was' : 'workouts were'} '
          'already in your diary and skipped',
  ];
}

class WorkoutImportResultCounts {
  final int imported;
  final int replacedTrackerSessions;
  final List<String> errorMessages;

  const WorkoutImportResultCounts({
    required this.imported,
    required this.replacedTrackerSessions,
    required this.errorMessages,
  });
}

/// Food-log fork: files a workout log (each exercise in order, with sets,
/// weights or distances in its details) as diary activities, combined with
/// what the fitness tracker measured.
///
/// Combining works both ways round:
/// * Tracker session already in the diary (Health Connect workout import)
///   → the import splits that session's energy across the exercises, by
///   MET × minutes, and the session itself is replaced so nothing counts
///   twice.
/// * Tracker session arrives later → [absorbTrackerSession], called by the
///   Health Connect workout import, re-estimates the exercises that had
///   only a MET estimate and files no separate session.
///
/// Exercises are assumed to run back to back in the order listed, from the
/// workout's start time.
class ImportWorkoutsJsonUsecase {
  /// How far outside a workout a tracker session may start or end and
  /// still count as the same workout. Trackers often start auto-detected
  /// sessions late or end them early.
  static const matchTolerance = Duration(minutes: 30);

  final UserActivityRepository _userActivityRepository;
  final ConfigRepository _configRepository;
  final GetPhysicalActivityUsecase _getPhysicalActivityUsecase;
  final GetUserUsecase _getUserUsecase;
  final LogUserActivityUsecase _logUserActivityUsecase;
  final DeleteUserActivityUsecase _deleteUserActivityUsecase;
  final AddTrackedDayUsecase _addTrackedDayUsecase;
  final DateTime Function() _now;

  ImportWorkoutsJsonUsecase(
    this._userActivityRepository,
    this._configRepository,
    this._getPhysicalActivityUsecase,
    this._getUserUsecase,
    this._logUserActivityUsecase,
    this._deleteUserActivityUsecase,
    this._addTrackedDayUsecase, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  Future<WorkoutImportPreview?> previewFromPickedFile() async {
    final startedOn = ProfileStamp.now();
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (picked == null || picked.path == null) return null;
    final content = await File(picked.path!).readAsString(encoding: utf8);
    return preview(content, startedOn: startedOn);
  }

  Future<WorkoutImportPreview> preview(
    String content, {
    ProfileStamp? startedOn,
  }) async {
    final stamp = startedOn ?? ProfileStamp.now();
    final parsed = JsonWorkoutImporter.parse(content, now: _now());
    final config = await _configRepository.getConfig();
    final weightKg = (await _getUserUsecase.getUserData()).weightKG;
    final activityByCode = {
      for (final a
          in await _getPhysicalActivityUsecase.getAllPhysicalActivities())
        a.code: a,
    };
    final onFile = (await _userActivityRepository.getAllUserActivityDBO())
        .map(UserActivityEntity.fromUserActivityDBO)
        .toList();
    final knownIds = <String>{
      for (final a in onFile)
        if (a.externalId != null) a.externalId!,
      ...config.healthDeletedExternalIds,
    };
    final trackers = [
      for (final a in onFile)
        if (_isTrackerSession(a)) a,
    ];
    final claimed = <String>{};

    final entries = <WorkoutImportEntry>[];
    final replaced = <UserActivityEntity>[];
    var duplicates = 0;
    for (final workout in parsed.workouts) {
      final ids = [
        for (var i = 0; i < workout.exercises.length; i++)
          workout.externalIdFor(i),
      ];
      if (ids.any(knownIds.contains)) {
        duplicates++;
        continue;
      }
      final mets = [
        for (final e in workout.exercises) _metFor(e, activityByCode),
      ];
      final dayTrackers = [
        for (final t in trackers)
          if (!claimed.contains(t.id) && _sameDay(t.date, workout.date)) t,
      ]..sort((a, b) => a.date.compareTo(b.date));
      final start =
          workout.start ??
          (workout.matchTracker && dayTrackers.isNotEmpty
              ? dayTrackers.first.date
              : DateTime(
                  workout.date.year,
                  workout.date.month,
                  workout.date.day,
                  JsonWorkoutImporter.defaultStart.h,
                  JsonWorkoutImporter.defaultStart.m,
                ));
      final end = start.add(
        Duration(seconds: (workout.totalMinutes * 60).round()),
      );
      final matched = workout.matchTracker
          ? [
              for (final t in dayTrackers)
                if (_overlaps(t.date, _endOf(t), start, end)) t,
            ]
          : const <UserActivityEntity>[];

      final given = [for (final e in workout.exercises) e.kcal];
      final List<double> kcals;
      final List<String> markers;
      if (matched.isNotEmpty) {
        kcals = JsonWorkoutImporter.splitTrackerEnergy(
          givenKcal: given,
          weights: [
            for (var i = 0; i < mets.length; i++)
              mets[i] * workout.exercises[i].minutes,
          ],
          trackerKcal: matched.fold(0.0, (sum, t) => sum + t.burnedKcal),
        );
        markers = [
          for (final k in given)
            k != null
                ? JsonWorkoutImporter.givenMarker
                : JsonWorkoutImporter.trackerMarker,
        ];
        claimed.addAll(matched.map((t) => t.id));
        replaced.addAll(matched);
      } else {
        kcals = [
          for (var i = 0; i < given.length; i++)
            given[i] ?? mets[i] * weightKg * workout.exercises[i].minutes / 60,
        ];
        markers = [
          for (final k in given)
            k != null
                ? JsonWorkoutImporter.givenMarker
                : JsonWorkoutImporter.estimatedMarker,
        ];
      }

      final starts = JsonWorkoutImporter.exerciseStarts(
        start,
        workout.exercises,
      );
      for (var i = 0; i < workout.exercises.length; i++) {
        final exercise = workout.exercises[i];
        final kcal = _round(kcals[i]);
        entries.add(
          WorkoutImportEntry(
            workout,
            UserActivityEntity(
              IdGenerator.getUniqueID(),
              exercise.minutes,
              kcal,
              starts[i],
              PhysicalActivityEntity(
                PhysicalActivityEntity.customCode,
                JsonWorkoutImporter.displayName(exercise),
                markers[i],
                mets[i],
                const <String>[],
                _typeFor(exercise, activityByCode),
              ),
              userKcal: kcal,
              externalId: ids[i],
            ),
          ),
        );
      }
    }
    return WorkoutImportPreview(
      entries: entries,
      replacedTrackerSessions: replaced,
      duplicates: duplicates,
      errorMessages: parsed.errors,
      startedOn: stamp,
    );
  }

  /// Writes a confirmed [preview]: removes the tracker sessions it
  /// replaces and logs every exercise, each workout as one locked step.
  Future<WorkoutImportResultCounts> commitPreview(
    WorkoutImportPreview preview,
  ) async {
    var imported = 0;
    var replacedCount = 0;
    final byWorkout = <String, List<WorkoutImportEntry>>{};
    for (final entry in preview.entries) {
      byWorkout.putIfAbsent(entry.workout.id, () => []).add(entry);
    }
    final replacedLeft = [...preview.replacedTrackerSessions];
    for (final group in byWorkout.values) {
      final first = group.first.activity.date;
      final last = group.last.activity.date.add(
        Duration(seconds: (group.last.activity.duration * 60).round()),
      );
      final mine = [
        for (final t in replacedLeft)
          if (_overlaps(t.date, _endOf(t), first, last)) t,
      ];
      final written = await withTrackedDayLockOnProfile(() async {
        final offset =
            (await _configRepository.getConfig()).dayStartOffsetTotalMinutes;
        for (final tracker in mine) {
          await _deleteUserActivityUsecase.deleteUserActivity(tracker);
          await _changeDayGoals(
            DayBoundaryCalc.logicalDayOfMinutes(tracker.date, offset),
            -tracker.burnedKcal,
          );
        }
        for (final entry in group) {
          await _logUserActivityUsecase.logActivity(
            entry.activity,
            day: DayBoundaryCalc.logicalDayOfMinutes(
              entry.activity.date,
              offset,
            ),
          );
        }
        return true;
      }, startedOn: preview.startedOn);
      if (written != true) break;
      replacedLeft.removeWhere(mine.contains);
      replacedCount += mine.length;
      imported += group.length;
    }
    return WorkoutImportResultCounts(
      imported: imported,
      replacedTrackerSessions: replacedCount,
      errorMessages: preview.messages,
    );
  }

  /// Called by the Health Connect workout import for each new session
  /// before it is filed. When the session overlaps a workout imported from
  /// a file, its energy goes to that workout's exercises (those without a
  /// figure from the file), and true is returned so the session is not
  /// filed on its own. Must run under the tracked-day lock.
  Future<bool> absorbTrackerSession({
    required String externalId,
    required DateTime start,
    required DateTime end,
    required double creditedKcal,
  }) async {
    final onFile = (await _userActivityRepository.getAllUserActivityDBO())
        .map(UserActivityEntity.fromUserActivityDBO)
        .where(
          (a) =>
              (a.externalId?.startsWith(JsonWorkoutImporter.externalIdPrefix) ??
                  false) &&
              _overlaps(start, end, a.date, _endOf(a)),
        )
        .toList();
    if (onFile.isEmpty) return false;

    // Every exercise of the overlapping workout(s), not only the ones the
    // session's window touches: the session measured the whole visit.
    final workoutIds = {for (final a in onFile) _workoutIdOf(a.externalId!)};
    final all = (await _userActivityRepository.getAllUserActivityDBO())
        .map(UserActivityEntity.fromUserActivityDBO)
        .where(
          (a) =>
              (a.externalId?.startsWith(JsonWorkoutImporter.externalIdPrefix) ??
                  false) &&
              workoutIds.contains(_workoutIdOf(a.externalId!)),
        )
        .toList();

    String marker(UserActivityEntity a) => a.physicalActivityEntity.description;
    var open = [
      for (final a in all)
        if (marker(a) == JsonWorkoutImporter.estimatedMarker) a,
    ];
    if (open.isEmpty) {
      // A second session for a workout already combined with one: its
      // energy adds to the tracker-based shares.
      open = [
        for (final a in all)
          if (marker(a) == JsonWorkoutImporter.trackerMarker) a,
      ];
    }
    final offset =
        (await _configRepository.getConfig()).dayStartOffsetTotalMinutes;
    if (open.isNotEmpty) {
      final shares = JsonWorkoutImporter.splitTrackerEnergy(
        givenKcal: List<double?>.filled(open.length, null),
        weights: [
          for (final a in open) a.physicalActivityEntity.mets * a.duration,
        ],
        trackerKcal: creditedKcal,
      );
      final updated = <UserActivityDBO>[];
      for (var i = 0; i < open.length; i++) {
        final a = open[i];
        final wasTracker = marker(a) == JsonWorkoutImporter.trackerMarker;
        final kcal = _round(wasTracker ? a.burnedKcal + shares[i] : shares[i]);
        final p = a.physicalActivityEntity;
        updated.add(
          UserActivityDBO.fromUserActivityEntity(
            UserActivityEntity(
              a.id,
              a.duration,
              kcal,
              a.date,
              PhysicalActivityEntity(
                p.code,
                p.specificActivity,
                JsonWorkoutImporter.trackerMarker,
                p.mets,
                p.tags,
                p.type,
              ),
              userKcal: kcal,
              externalId: a.externalId,
            ),
          ),
        );
        await _changeDayGoals(
          DayBoundaryCalc.logicalDayOfMinutes(a.date, offset),
          kcal - a.burnedKcal,
        );
      }
      await _userActivityRepository.upsertAllUserActivityDBOs(updated);
    }
    // Remembered as handled, so the overlapping re-read of the next import
    // run does not file the session after all.
    await _configRepository.addConfigHealthDeletedWorkout(externalId, start);
    return true;
  }

  Future<void> _changeDayGoals(DateTime day, double kcal) async {
    if (kcal == 0) return;
    final amount = kcal.abs();
    if (kcal > 0) {
      await _addTrackedDayUsecase.increaseDayCalorieGoal(day, amount);
      await _addTrackedDayUsecase.increaseDayMacroGoals(
        day,
        carbsAmount: MacroCalc.getTotalCarbsGoal(amount),
        fatAmount: MacroCalc.getTotalFatsGoal(amount),
        proteinAmount: MacroCalc.getTotalProteinsGoal(amount),
      );
    } else {
      await _addTrackedDayUsecase.reduceDayCalorieGoal(day, amount);
      await _addTrackedDayUsecase.reduceDayMacroGoals(
        day,
        carbsAmount: MacroCalc.getTotalCarbsGoal(amount),
        fatAmount: MacroCalc.getTotalFatsGoal(amount),
        proteinAmount: MacroCalc.getTotalProteinsGoal(amount),
      );
    }
  }

  static bool _isTrackerSession(UserActivityEntity a) =>
      a.externalId != null &&
      !a.externalId!.startsWith(JsonWorkoutImporter.externalIdPrefix);

  static String _workoutIdOf(String externalId) {
    final body = externalId.substring(
      JsonWorkoutImporter.externalIdPrefix.length,
    );
    final hash = body.lastIndexOf('#');
    return hash < 0 ? body : body.substring(0, hash);
  }

  static DateTime _endOf(UserActivityEntity a) =>
      a.date.add(Duration(seconds: (a.duration * 60).round()));

  static bool _overlaps(
    DateTime aStart,
    DateTime aEnd,
    DateTime bStart,
    DateTime bEnd,
  ) =>
      aStart.isBefore(bEnd.add(matchTolerance)) &&
      bStart.isBefore(aEnd.add(matchTolerance));

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static double _metFor(
    ImportedExercise e,
    Map<String, PhysicalActivityEntity> byCode,
  ) {
    if (e.met != null) return e.met!;
    final code = e.code ?? compendiumCodeByWorkoutType[e.activityType];
    final met = code == null ? null : byCode[code]?.mets;
    return (met != null && met > 0) ? met : JsonWorkoutImporter.defaultMet;
  }

  static PhysicalActivityTypeEntity _typeFor(
    ImportedExercise e,
    Map<String, PhysicalActivityEntity> byCode,
  ) {
    final code = e.code ?? compendiumCodeByWorkoutType[e.activityType];
    return (code == null ? null : byCode[code]?.type) ??
        PhysicalActivityTypeEntity.conditioningExercise;
  }

  static double _round(double v) => (v * 10).roundToDouble() / 10;
}
