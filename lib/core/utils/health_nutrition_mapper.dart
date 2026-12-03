import 'package:opennutritracker/core/domain/entity/intake_entity.dart';
import 'package:opennutritracker/core/domain/entity/intake_type_entity.dart';
import 'package:opennutritracker/features/add_meal/util/portion_unit.dart';

/// Turns a diary entry into the map the native Health Connect writer reads
/// (`HealthConnectNutritionWriter.kt`).
///
/// Food-log fork. The point of the mapping is that Google Health (and any
/// other Health Connect reader) shows *what* was eaten, not "Lunch": each
/// record is one food, named with the amount logged, and carries every
/// nutrient the diary knows for it as a total for that amount.
class HealthNutritionMapper {
  /// Prefix for the Health Connect `clientRecordId`. The diary entry id
  /// follows it, so re-writing an entry replaces its record.
  static const clientRecordIdPrefix = 'ont-intake-';

  /// How long each record lasts in Health Connect. Nutrition records need an
  /// interval; a short one keeps meals from overlapping on the timeline.
  static const recordDuration = Duration(minutes: 15);

  /// Clock time used when a diary entry has no time of its own (entries are
  /// usually stored at midnight of their day). Chosen to fall where most
  /// people eat each meal, so Health Connect's timeline reads naturally.
  static const defaultMealTimes = <IntakeTypeEntity, ({int h, int m})>{
    IntakeTypeEntity.breakfast: (h: 8, m: 0),
    IntakeTypeEntity.lunch: (h: 12, m: 30),
    IntakeTypeEntity.dinner: (h: 18, m: 30),
    IntakeTypeEntity.snack: (h: 15, m: 30),
  };

  static String clientRecordIdFor(String intakeId) =>
      '$clientRecordIdPrefix$intakeId';

  /// The record for [intake]. [version] orders writes of the same entry:
  /// Health Connect keeps the one with the highest version.
  static Map<String, Object?> toRecord(
    IntakeEntity intake, {
    required int version,
  }) {
    final start = startTimeFor(intake);
    final end = start.add(recordDuration);
    final n = intake.meal.nutriments;
    double? total(double? per100) =>
        per100 == null ? null : _round(per100 * intake.amount / 100);

    final record = <String, Object?>{
      'clientRecordId': clientRecordIdFor(intake.id),
      'version': version,
      'name': recordName(intake),
      'mealType': intake.type.name,
      'startMillis': start.millisecondsSinceEpoch,
      'endMillis': end.millisecondsSinceEpoch,
      'energyKcal': total(n.energyKcal100),
      'proteinG': total(n.proteins100),
      'carbsG': total(n.carbohydrates100),
      'fatG': total(n.fat100),
      'sugarG': total(n.sugars100),
      'fiberG': total(n.fiber100),
      'saturatedFatG': total(n.saturatedFat100),
      'monounsaturatedFatG': total(n.monounsaturatedFat100),
      'polyunsaturatedFatG': total(n.polyunsaturatedFat100),
      'transFatG': total(n.transFat100),
      'cholesterolMg': total(n.cholesterol100),
      'sodiumMg': total(n.sodium100),
      'potassiumMg': total(n.potassium100),
      'magnesiumMg': total(n.magnesium100),
      'calciumMg': total(n.calcium100),
      'ironMg': total(n.iron100),
      'zincMg': total(n.zinc100),
      'phosphorusMg': total(n.phosphorus100),
      'vitaminAUg': total(n.vitaminA100),
      'vitaminCMg': total(n.vitaminC100),
      'vitaminDUg': total(n.vitaminD100),
      'vitaminB6Mg': total(n.vitaminB6100),
      'vitaminB12Ug': total(n.vitaminB12100),
      'niacinMg': total(n.niacin100),
    };
    record.removeWhere((_, value) => value == null);
    return record;
  }

  /// "Chicken breast (150 g)", or "Greek yogurt · Fage (170 g)" when the food
  /// has a brand. Never a bare meal name.
  static String recordName(IntakeEntity intake) {
    final meal = intake.meal;
    final name = (meal.name?.trim().isNotEmpty ?? false)
        ? meal.name!.trim()
        : 'Food';
    final brand = meal.brands?.trim();
    final label = (brand != null && brand.isNotEmpty && !name.contains(brand))
        ? '$name · $brand'
        : name;
    return '$label (${_formatAmount(intake.amount)} ${displayUnit(intake)})';
  }

  /// The unit [IntakeEntity.amount] is actually counted in.
  ///
  /// Foods logged in the app store their amount in grams or millilitres even
  /// when the user picked ounces or a serving, so those read as the base
  /// unit. Entries imported from a file may use their own unit ("slice",
  /// "cup"); the amount is counted in that unit, so it is shown as given.
  static String displayUnit(IntakeEntity intake) {
    final unit = storedUnit(intake.unit).trim();
    final liquid = intake.meal.isLiquid;
    switch (unit) {
      case 'g' || 'ml':
        return unit;
      case 'oz':
        return 'g';
      case 'fl oz' || 'fl.oz':
        return 'ml';
      case '' || 'serving':
        return liquid ? 'ml' : 'g';
      default:
        return unit;
    }
  }

  /// When the record starts: the entry's own time when it has one, otherwise
  /// the usual time for its meal on that day.
  static DateTime startTimeFor(IntakeEntity intake) {
    final d = intake.dateTime.toLocal();
    final hasTime =
        d.hour != 0 || d.minute != 0 || d.second != 0 || d.millisecond != 0;
    if (hasTime) return d;
    final t = defaultMealTimes[intake.type]!;
    return DateTime(d.year, d.month, d.day, t.h, t.m);
  }

  static String _formatAmount(double amount) {
    final rounded = _round(amount);
    if (rounded == rounded.truncateToDouble()) {
      return rounded.toInt().toString();
    }
    return rounded.toString();
  }

  /// Two decimals: enough for micrograms, and keeps float noise out of
  /// Google Health.
  static double _round(double value) => (value * 100).roundToDouble() / 100;
}
