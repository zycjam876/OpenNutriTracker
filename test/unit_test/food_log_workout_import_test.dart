// Food-log fork: workout log import, combined with tracker sessions.
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:opennutritracker/core/data/data_source/config_data_source.dart';
import 'package:opennutritracker/core/data/data_source/health/external_workout.dart';
import 'package:opennutritracker/core/data/data_source/health/health_service.dart';
import 'package:opennutritracker/core/data/data_source/physical_activity_data_source.dart';
import 'package:opennutritracker/core/data/data_source/tracked_day_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_data_source.dart';
import 'package:opennutritracker/core/data/data_source/user_activity_dbo.dart';
import 'package:opennutritracker/core/data/data_source/user_data_source.dart';
import 'package:opennutritracker/core/data/dbo/config_dbo.dart';
import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';
import 'package:opennutritracker/core/data/dbo/tracked_day_dbo.dart';
import 'package:opennutritracker/core/data/dbo/user_dbo.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/data/repository/health_import_repository.dart';
import 'package:opennutritracker/core/data/repository/physical_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/tracked_day_repository.dart';
import 'package:opennutritracker/core/data/repository/user_activity_repository.dart';
import 'package:opennutritracker/core/data/repository/user_repository.dart';
import 'package:opennutritracker/core/domain/entity/physical_activity_entity.dart';
import 'package:opennutritracker/core/domain/entity/user_activity_entity.dart';
import 'package:opennutritracker/core/domain/usecase/add_tracked_day_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/add_user_activity_usercase.dart';
import 'package:opennutritracker/core/domain/usecase/delete_user_activity_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_kcal_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_macro_goal_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_physical_activity_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_user_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/import_workouts_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/log_user_activity_usecase.dart';
import 'package:opennutritracker/core/utils/json_workout_importer.dart';
import 'package:opennutritracker/features/settings/domain/usecase/import_workouts_json_usecase.dart';

import '../fixture/user_entity_fixtures.dart';
import '../helpers/fake_hive_db_provider.dart';
import '../helpers/hive_test_setup.dart';

class _FakeHealthService extends Fake implements HealthService {
  List<ExternalWorkout> workouts = const [];

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<List<ExternalWorkout>> readWorkouts({
    required DateTime from,
    required DateTime to,
  }) async => workouts;
}

const _gymDay = '''
{
  "workouts": [
    {
      "id": "2026-05-23-gym",
      "date": "2026-05-23",
      "time": "16:50",
      "exercises": [
        {"name": "Treadmill incline walk", "details": "1 mi, 3.5 mph, 10%",
         "minutes": 20, "activity": "WALKING_TREADMILL"},
        {"name": "Goblet squat", "details": "3x10 @ 35 lb", "minutes": 10,
         "activity": "STRENGTH_TRAINING"},
        {"name": "Peloton core", "minutes": 10, "kcal": 40}
      ]
    }
  ]
}
''';

void main() {
  final now = DateTime(2026, 5, 23, 20);

  group('JsonWorkoutImporter', () {
    test('reads workouts, exercises and their order', () {
      final r = JsonWorkoutImporter.parse(_gymDay, now: now);
      expect(r.errors, isEmpty);
      final w = r.workouts.single;
      expect(w.start, DateTime(2026, 5, 23, 16, 50));
      expect(w.exercises.map((e) => e.name), [
        'Treadmill incline walk',
        'Goblet squat',
        'Peloton core',
      ]);
      expect(w.totalMinutes, 40);
      expect(w.externalIdFor(1), 'ont-import:2026-05-23-gym#1');
      expect(
        JsonWorkoutImporter.displayName(w.exercises[1]),
        'Goblet squat (3x10 @ 35 lb)',
      );
      expect(JsonWorkoutImporter.exerciseStarts(w.start!, w.exercises), [
        DateTime(2026, 5, 23, 16, 50),
        DateTime(2026, 5, 23, 17, 10),
        DateTime(2026, 5, 23, 17, 20),
      ]);
    });

    test('ids without an "id" are stable fingerprints', () {
      const file =
          '{"workouts":[{"date":"2026-05-23","exercises":'
          '[{"name":"Run","minutes":30}]}]}';
      final a = JsonWorkoutImporter.parse(file, now: now).workouts.single;
      final b = JsonWorkoutImporter.parse(file, now: now).workouts.single;
      expect(a.id, b.id);
      expect(a.id, startsWith('fp-'));
      expect(a.start, isNull);
    });

    test('bad entries are reported, not guessed', () {
      final r = JsonWorkoutImporter.parse(
        '{"workouts":[{"date":"2026-5-1","exercises":[]},'
        '{"time":"noon","exercises":[{"name":"A","minutes":1}]},'
        '{"exercises":[{"name":"A","minutes":0}]}]}',
        now: now,
      );
      expect(r.workouts, isEmpty);
      expect(r.errors, hasLength(3));
    });

    test('tracker energy is split by MET x minutes after given figures', () {
      final split = JsonWorkoutImporter.splitTrackerEnergy(
        givenKcal: [null, null, 40],
        weights: [4 * 20, 6 * 10, 1],
        trackerKcal: 320,
      );
      expect(split[2], 40);
      expect(split[0], closeTo(280 * 80 / 140, 1e-9));
      expect(split[1], closeTo(280 * 60 / 140, 1e-9));
      expect(split.reduce((a, b) => a + b), closeTo(320, 1e-9));
    });
  });

  group('ImportWorkoutsJsonUsecase', () {
    late Box<ConfigDBO> configBox;
    late Box<UserActivityDBO> activityBox;
    late Box<TrackedDayDBO> trackedDayBox;
    late Box<UserDBO> userBox;
    late Box<IntakeDBO> intakeBox;
    late ConfigDataSource configDataSource;
    late ConfigRepository configRepository;
    late UserActivityRepository activities;
    late TrackedDayRepository trackedDays;
    late LogUserActivityUsecase logUsecase;
    late ImportWorkoutsJsonUsecase sut;
    late FakeHiveDBProvider provider;
    late double baseGoal;

    setUpAll(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      registerHiveAdaptersOnce();
    });

    setUp(() async {
      Hive.init('.');
      configBox = await Hive.openBox<ConfigDBO>('wi_config');
      activityBox = await Hive.openBox<UserActivityDBO>('wi_activity');
      trackedDayBox = await Hive.openBox<TrackedDayDBO>('wi_tracked');
      userBox = await Hive.openBox<UserDBO>('wi_user');
      intakeBox = await Hive.openBox<IntakeDBO>('wi_intake');
      for (final b in [configBox, activityBox, trackedDayBox, userBox]) {
        await b.clear();
      }
      await intakeBox.clear();
      provider = FakeHiveDBProvider(
        activeProfileId: 'p',
        configBox: configBox,
        userActivityBox: activityBox,
        trackedDayBox: trackedDayBox,
        userBox: userBox,
        intakeBox: intakeBox,
      );
      configDataSource = ConfigDataSource(provider);
      await configDataSource.initializeConfig();
      configRepository = ConfigRepository(configDataSource);
      activities = UserActivityRepository(UserActivityDataSource(provider));
      trackedDays = TrackedDayRepository(TrackedDayDataSource(provider));
      final users = UserRepository(UserDataSource(provider));
      await users.updateUserData(
        UserEntityFixtures.youngSedentaryMaleWantingToMaintainWeight,
      );
      final kcalGoal = GetKcalGoalUsecase(users, configRepository, activities);
      baseGoal = await kcalGoal.getKcalGoal(totalKcalActivitiesParam: 0);
      final addTracked = AddTrackedDayUsecase(trackedDays);
      logUsecase = LogUserActivityUsecase(
        AddUserActivityUsecase(activities),
        addTracked,
        kcalGoal,
        GetMacroGoalUsecase(configRepository),
      );
      sut = ImportWorkoutsJsonUsecase(
        activities,
        configRepository,
        GetPhysicalActivityUsecase(
          PhysicalActivityRepository(PhysicalActivityDataSource()),
        ),
        GetUserUsecase(users),
        logUsecase,
        DeleteUserActivityUsecase(activities, configRepository),
        addTracked,
        now: () => now,
      );
    });

    tearDown(() async {
      ImportWorkoutsUsecase.clock = DateTime.now;
      await Hive.close();
      await Hive.deleteFromDisk();
    });

    Future<double> goalOn23rd() async =>
        (await trackedDays.getTrackedDay(DateTime(2026, 5, 23)))!.calorieGoal;

    test('without tracker data, energy is a MET estimate', () async {
      final preview = await sut.preview(_gymDay);
      expect(preview.entries, hasLength(3));
      expect(preview.replacedTrackerSessions, isEmpty);
      expect(preview.entries.map((e) => e.energySource), [
        JsonWorkoutImporter.estimatedMarker,
        JsonWorkoutImporter.estimatedMarker,
        JsonWorkoutImporter.givenMarker,
      ]);
      expect(preview.entries[2].activity.burnedKcal, 40);
      expect(preview.entries[0].activity.burnedKcal, greaterThan(0));
      expect(
        preview.entries[1].activity.physicalActivityEntity.specificActivity,
        'Goblet squat (3x10 @ 35 lb)',
      );

      final result = await sut.commitPreview(preview);
      expect(result.imported, 3);
      final total = preview.entries.fold<double>(
        0,
        (s, e) => s + e.activity.burnedKcal,
      );
      expect(await goalOn23rd(), closeTo(baseGoal + total, 0.01));

      final again = await sut.preview(_gymDay);
      expect(again.entries, isEmpty);
      expect(again.duplicates, 1);
    });

    test('a tracker session already filed is split and replaced', () async {
      final tracker = UserActivityEntity(
        'hc-activity',
        55,
        320,
        DateTime(2026, 5, 23, 16, 55),
        PhysicalActivityEntity.customNamed('Strength training'),
        userKcal: 320,
        externalId: 'hc-record-1',
        sourceReportedKcal: 320,
      );
      await logUsecase.logActivity(tracker, day: DateTime(2026, 5, 23));
      expect(await goalOn23rd(), closeTo(baseGoal + 320, 0.01));

      final preview = await sut.preview(_gymDay);
      expect(preview.replacedTrackerSessions.single.id, 'hc-activity');
      expect(preview.entries.map((e) => e.energySource), [
        JsonWorkoutImporter.trackerMarker,
        JsonWorkoutImporter.trackerMarker,
        JsonWorkoutImporter.givenMarker,
      ]);
      final total = preview.entries.fold<double>(
        0,
        (s, e) => s + e.activity.burnedKcal,
      );
      expect(total, closeTo(320, 0.2));

      final result = await sut.commitPreview(preview);
      expect(result.replacedTrackerSessions, 1);
      final left = await activities.getAllUserActivityDBO();
      expect(left.map((a) => a.externalId), isNot(contains('hc-record-1')));
      expect(left, hasLength(3));
      expect(await goalOn23rd(), closeTo(baseGoal + total, 0.01));
      final config = await configRepository.getConfig();
      expect(config.healthDeletedExternalIds, contains('hc-record-1'));
    });

    test('matchTracker false leaves the tracker session alone', () async {
      await logUsecase.logActivity(
        UserActivityEntity(
          'hc-activity',
          55,
          320,
          DateTime(2026, 5, 23, 16, 55),
          PhysicalActivityEntity.customNamed('Strength training'),
          userKcal: 320,
          externalId: 'hc-record-1',
        ),
        day: DateTime(2026, 5, 23),
      );
      final preview = await sut.preview(
        _gymDay.replaceFirst(
          '"time": "16:50",',
          '"time": "16:50", '
              '"matchTracker": false,',
        ),
      );
      expect(preview.replacedTrackerSessions, isEmpty);
    });

    test(
      'a tracker session arriving later is folded into the workout',
      () async {
        await sut.commitPreview(await sut.preview(_gymDay));
        final before = await goalOn23rd();
        final health = _FakeHealthService()
          ..workouts = [
            ExternalWorkout(
              id: 'hc-record-2',
              start: DateTime(2026, 5, 23, 16, 52),
              end: DateTime(2026, 5, 23, 17, 35),
              activityTypeName: 'STRENGTH_TRAINING',
              energyBurnedKcal: 300,
            ),
          ];
        ImportWorkoutsUsecase.clock = () => now;
        await configDataSource.setConfigHealthImportEnabled(true);
        final importer = ImportWorkoutsUsecase(
          HealthImportRepository(health),
          configRepository,
          activities,
          GetPhysicalActivityUsecase(
            PhysicalActivityRepository(PhysicalActivityDataSource()),
          ),
          logUsecase,
          provider,
          absorbTrackerSession: (w, kcal) => sut.absorbTrackerSession(
            externalId: w.id,
            start: w.start,
            end: w.end,
            creditedKcal: kcal,
          ),
        );
        await importer.importNow();

        final rows = (await activities.getAllUserActivityDBO())
            .map(UserActivityEntity.fromUserActivityDBO)
            .toList();
        expect(rows, hasLength(3));
        expect(rows.where((r) => r.externalId == 'hc-record-2'), isEmpty);
        final byMarker = {
          for (final r in rows) r.physicalActivityEntity.description: r,
        };
        expect(byMarker.keys, {
          JsonWorkoutImporter.trackerMarker,
          JsonWorkoutImporter.givenMarker,
        });
        final trackerShare = rows
            .where(
              (r) =>
                  r.physicalActivityEntity.description ==
                  JsonWorkoutImporter.trackerMarker,
            )
            .fold<double>(0, (s, r) => s + r.burnedKcal);
        expect(trackerShare, closeTo(300, 0.2));
        final estimatedBefore = before - baseGoal - 40;
        expect(
          await goalOn23rd(),
          closeTo(before - estimatedBefore + trackerShare, 0.01),
        );

        // A second run does not file the session after all.
        await importer.importNow();
        expect(await activities.getAllUserActivityDBO(), hasLength(3));
      },
    );
  });
}
