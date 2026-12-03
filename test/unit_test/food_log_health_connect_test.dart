// Food-log fork: the file import → diary → Health Connect path.
import 'package:flutter_test/flutter_test.dart';
import 'package:opennutritracker/core/data/data_source/config_data_source.dart';
import 'package:opennutritracker/core/data/data_source/health/health_connect_nutrition_writer.dart';
import 'package:opennutritracker/core/data/data_source/intake_data_source.dart';
import 'package:opennutritracker/core/data/dbo/app_theme_dbo.dart';
import 'package:opennutritracker/core/data/dbo/config_dbo.dart';
import 'package:opennutritracker/core/data/dbo/intake_dbo.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/domain/entity/config_entity.dart';
import 'package:opennutritracker/core/domain/entity/intake_entity.dart';
import 'package:opennutritracker/core/domain/entity/intake_type_entity.dart';
import 'package:opennutritracker/core/domain/usecase/sync_nutrition_to_health_usecase.dart';
import 'package:opennutritracker/core/utils/health_nutrition_mapper.dart';
import 'package:opennutritracker/core/utils/json_meal_importer.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_nutriments_entity.dart';

import '../helpers/fake_hive_db_provider.dart';

final _now = DateTime(2026, 12, 3, 9);

const _dayJson = '''
{
  "meals": [
    {
      "date": "2026-12-02",
      "mealType": "lunch",
      "time": "12:30",
      "items": [
        {"name": "Chicken breast, grilled", "amount": 150, "unit": "g",
         "kcal": 248, "protein": 46.5, "carbs": 0, "fat": 5.4,
         "sodium_mg": 111, "cholesterol_mg": 128, "niacin_mg": 20.6},
        {"name": "Brown rice, cooked", "amount": 1, "unit": "cup",
         "kcal": 218, "protein": 4.5, "carbs": 45.8, "fat": 1.6,
         "nutrients": {"fiber": 3.5, "magnesium_mg": 86}}
      ]
    },
    {
      "date": "2026-12-02",
      "mealType": "breakfast",
      "items": [
        {"id": "oats-1", "name": "Rolled oats", "brand": "Quaker",
         "amount": 40, "kcal": 150, "protein": 5, "carbs": 27, "fat": 3}
      ]
    }
  ]
}
''';

IntakeEntity _intake({
  String id = 'abc',
  String unit = 'g',
  double amount = 150,
  IntakeTypeEntity type = IntakeTypeEntity.dinner,
  DateTime? dateTime,
  String name = 'Salmon',
  String? brands,
  String? mealUnit = 'g',
}) => IntakeEntity(
  id: id,
  unit: unit,
  amount: amount,
  type: type,
  dateTime: dateTime ?? DateTime(2026, 12, 2),
  meal: MealEntity(
    code: null,
    name: name,
    brands: brands,
    url: null,
    mealQuantity: null,
    mealUnit: mealUnit,
    servingQuantity: null,
    servingUnit: null,
    servingSize: null,
    nutriments: const MealNutrimentsEntity(
      energyKcal100: 200,
      carbohydrates100: 0,
      fat100: 12,
      proteins100: 22,
      sugars100: null,
      saturatedFat100: 2.5,
      fiber100: null,
      sodium100: 60,
      vitaminD100: 11,
    ),
    source: MealSourceEntity.custom,
  ),
);

class _FakeWriter extends HealthConnectNutritionWriter {
  _FakeWriter() : super(supported: true);

  bool permission = true;
  final upserts = <List<Map<String, Object?>>>[];
  final deletes = <List<String>>[];

  @override
  Future<bool> hasWritePermission() async => permission;

  @override
  Future<int> upsert(List<Map<String, Object?>> records) async {
    upserts.add(records);
    return records.length;
  }

  @override
  Future<void> delete(List<String> clientRecordIds) async {
    deletes.add(clientRecordIds);
  }
}

class _FakeConfigRepository extends ConfigRepository {
  bool enabled;

  _FakeConfigRepository(this.enabled)
    : super(ConfigDataSource(FakeHiveDBProvider()));

  @override
  Future<ConfigEntity> getConfig() async => ConfigEntity.fromConfigDBO(
    ConfigDBO(
      false,
      false,
      false,
      AppThemeDBO.system,
      healthNutritionWriteEnabled: enabled,
    ),
  );
}

class _FakeIntakeDataSource extends IntakeDataSource {
  final List<IntakeDBO> intakes;

  _FakeIntakeDataSource(this.intakes) : super(FakeHiveDBProvider());

  @override
  Future<List<IntakeDBO>> getAllIntakes() async => intakes;
}

void main() {
  group('JsonMealImporter food-log format', () {
    final result = JsonMealImporter.parse(_dayJson, now: _now);

    test('meal groups flatten into items that inherit date, time, meal', () {
      expect(result.errors, isEmpty);
      expect(result.intakes, hasLength(3));
      final chicken = result.intakes[0];
      expect(chicken.type, IntakeTypeEntity.lunch);
      expect(chicken.dateTime, DateTime(2026, 12, 2, 12, 30));
      final oats = result.intakes[2];
      expect(oats.type, IntakeTypeEntity.breakfast);
      expect(oats.dateTime, DateTime(2026, 12, 2));
      expect(oats.meal.brands, 'Quaker');
    });

    test('micronutrient totals survive the per-100 round trip', () {
      final chicken = result.intakes[0];
      final n = chicken.meal.nutriments;
      expect(n.sodium100! * 150 / 100, closeTo(111, 1e-9));
      expect(n.cholesterol100! * 150 / 100, closeTo(128, 1e-9));
      final rice = result.intakes[1];
      expect(rice.meal.nutriments.fiber100! * 1 / 100, closeTo(3.5, 1e-9));
      expect(rice.meal.nutriments.magnesium100! * 1 / 100, closeTo(86, 1e-9));
    });

    test('ids are deterministic, so a re-import lands on the same ids', () {
      final again = JsonMealImporter.parse(_dayJson, now: _now);
      expect(again.intakes.map((i) => i.id), result.intakes.map((i) => i.id));
      expect(result.intakes[2].id, 'import-id:oats-1');
      expect(
        result.intakes.every(
          (i) => i.id.startsWith(JsonMealImporter.importIdPrefix),
        ),
        isTrue,
      );
    });

    test('two identical entries still log twice', () {
      const twice = '''[
        {"name": "Egg", "kcal": 70, "protein": 6, "carbs": 0, "fat": 5,
         "date": "2026-12-02", "mealType": "breakfast", "amount": 50},
        {"name": "Egg", "kcal": 70, "protein": 6, "carbs": 0, "fat": 5,
         "date": "2026-12-02", "mealType": "breakfast", "amount": 50}
      ]''';
      final parsed = JsonMealImporter.parse(twice, now: _now);
      expect(parsed.intakes, hasLength(2));
      expect(parsed.intakes[0].id, isNot(parsed.intakes[1].id));
    });

    test('a bad time is reported, not guessed', () {
      final parsed = JsonMealImporter.parse(
        '{"name":"A","kcal":1,"protein":0,"carbs":0,"fat":0,"time":"noon"}',
        now: _now,
      );
      expect(parsed.intakes, isEmpty);
      expect(parsed.errors.single, contains('time'));
    });

    test('the original flat format still works', () {
      final parsed = JsonMealImporter.parse(
        JsonMealImporter.sampleJson(),
        now: _now,
      );
      expect(parsed.errors, isEmpty);
      expect(parsed.intakes, hasLength(3));
    });
  });

  group('HealthNutritionMapper', () {
    test('names the food with its amount, never just the meal', () {
      expect(HealthNutritionMapper.recordName(_intake()), 'Salmon (150 g)');
      expect(
        HealthNutritionMapper.recordName(_intake(brands: 'Wild Planet')),
        'Salmon · Wild Planet (150 g)',
      );
      // App-logged servings are stored in grams.
      expect(
        HealthNutritionMapper.recordName(_intake(unit: 'serving#0')),
        'Salmon (150 g)',
      );
      // Imported units are kept.
      expect(
        HealthNutritionMapper.recordName(_intake(unit: 'cup', amount: 1)),
        'Salmon (1 cup)',
      );
    });

    test('carries totals for the logged amount, in Health Connect units', () {
      final r = HealthNutritionMapper.toRecord(_intake(), version: 7);
      expect(r['clientRecordId'], 'ont-intake-abc');
      expect(r['version'], 7);
      expect(r['mealType'], 'dinner');
      expect(r['energyKcal'], 300);
      expect(r['proteinG'], 33);
      expect(r['fatG'], 18);
      expect(r['carbsG'], 0);
      expect(r['saturatedFatG'], 3.75);
      expect(r['sodiumMg'], 90);
      expect(r['vitaminDUg'], 16.5);
      expect(r.containsKey('fiberG'), isFalse);
    });

    test('untimed entries get the usual time for their meal', () {
      final dinner = HealthNutritionMapper.startTimeFor(_intake());
      expect(dinner, DateTime(2026, 12, 2, 18, 30));
      final timed = HealthNutritionMapper.startTimeFor(
        _intake(dateTime: DateTime(2026, 12, 2, 19, 5)),
      );
      expect(timed, DateTime(2026, 12, 2, 19, 5));
    });
  });

  group('SyncNutritionToHealthUsecase', () {
    late _FakeWriter writer;
    late _FakeConfigRepository config;
    late SyncNutritionToHealthUsecase sut;

    setUp(() {
      writer = _FakeWriter();
      config = _FakeConfigRepository(true);
      sut = SyncNutritionToHealthUsecase(
        writer,
        config,
        _FakeIntakeDataSource([
          IntakeDBO.fromIntakeEntity(_intake(id: 'in')),
          IntakeDBO.fromIntakeEntity(
            _intake(id: 'old', dateTime: DateTime(2026, 10, 1)),
          ),
        ]),
        batchDelay: const Duration(days: 1),
        now: () => _now,
      );
    });

    test('batches writes and deletes into one call each', () async {
      sut.onIntakesWritten([_intake(id: 'a')]);
      sut.onIntakesWritten([_intake(id: 'b'), _intake(id: 'a')]);
      sut.onIntakeDeleted('c');
      await sut.flush();
      expect(writer.upserts, hasLength(1));
      expect(
        writer.upserts.single.map((r) => r['clientRecordId']),
        unorderedEquals(['ont-intake-a', 'ont-intake-b']),
      );
      expect(writer.deletes.single, ['ont-intake-c']);
    });

    test('a delete after a write cancels the write', () async {
      sut.onIntakesWritten([_intake(id: 'a')]);
      sut.onIntakeDeleted('a');
      await sut.flush();
      expect(writer.upserts, isEmpty);
      expect(writer.deletes.single, ['ont-intake-a']);
    });

    test('does nothing while switched off or without permission', () async {
      config.enabled = false;
      sut.onIntakesWritten([_intake(id: 'a')]);
      await sut.flush();
      config.enabled = true;
      writer.permission = false;
      sut.onIntakesWritten([_intake(id: 'b')]);
      await sut.flush();
      expect(writer.upserts, isEmpty);
    });

    test('backfill sends only entries in the range', () async {
      final count = await sut.syncRange(
        from: DateTime(2026, 11, 3),
        to: DateTime(2026, 12, 4),
      );
      expect(count, 1);
      expect(writer.upserts.single.single['clientRecordId'], 'ont-intake-in');
    });
  });
}
