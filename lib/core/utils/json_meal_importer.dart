import 'dart:convert';

import 'package:opennutritracker/core/domain/entity/intake_entity.dart';
import 'package:opennutritracker/core/domain/entity/intake_type_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_nutriments_entity.dart';

/// Result of parsing a pasted JSON blob. [intakes] holds the entries that
/// will be written; [errors] holds a one-line reason for each entry that
/// could not be parsed. A blob that fails JSON.decode at the top level
/// returns a result with an empty [intakes] list and a single entry in
/// [errors] describing the malformed JSON.
///
/// The JSON shape mirrors the CSV importer — see the doc comment on
/// [JsonMealImporter] for the accepted field set.
class JsonImportResult {
  final List<IntakeEntity> intakes;
  final List<String> errors;

  const JsonImportResult({required this.intakes, required this.errors});

  bool get hasErrors => errors.isNotEmpty;
}

/// Lenient JSON-paste importer for the diary. Accepts either a single
/// object or a JSON array of objects; the shape is:
///
/// ```
/// {
///   "name": "Apple",
///   "kcal": 95,
///   "protein": 0.5,
///   "carbs": 25,
///   "fat": 0.3,
///   "mealType": "snack",   // optional, default "snack"
///   "amount": 100,         // optional, default 100
///   "unit": "g",           // optional, default "g"
///   "date": "2026-05-13",  // optional, default today
///   "serving_size": 100    // optional — when set, the saved custom meal
///                          // defaults to 1 serving on re-log
/// }
/// ```
///
/// `name`, `kcal`, `protein`, `carbs`, and `fat` are required; everything
/// else has a sensible default. `kcal` / `protein` / `carbs` / `fat` are
/// the totals for the logged portion — the importer back-projects them to
/// per-100[g|ml] so the resulting MealEntity is consistent with how the
/// rest of the app stores nutriments. So pasting `{ "amount": 50, "kcal":
/// 100, ... }` records a 50 g entry whose underlying meal is 200 kcal /
/// 100 g, and the diary totals end up correct.
///
/// Food-log fork additions (all optional, see `docs/food-log-import.md`):
///
/// * Meal groups: `{"meals": [{"date", "time", "mealType", "items": [...]}]}`
///   or an array of such groups. Each item inherits the group's date, time
///   and meal type unless it sets its own. `{"entries": [...]}` is accepted
///   as a plain list.
/// * `time` ("12:30") — when the food was eaten. `date` may also carry a
///   time ("2026-12-03T12:30").
/// * `brand`, and `id` — a stable id for the entry. Entries get a
///   deterministic diary id (from `id`, or from date, time, meal, name and
///   amount), so importing the same file twice skips what is already there.
/// * Nutrient totals for the logged amount, flat or under `"nutrients"`:
///   `sugar`, `fiber`, `saturated_fat`, `monounsaturated_fat`,
///   `polyunsaturated_fat`, `trans_fat` (g); `cholesterol_mg`, `sodium_mg`,
///   `potassium_mg`, `magnesium_mg`, `calcium_mg`, `iron_mg`, `zinc_mg`,
///   `phosphorus_mg`, `vitamin_c_mg`, `vitamin_b6_mg`, `niacin_mg` (mg);
///   `vitamin_a_ug`, `vitamin_d_ug`, `vitamin_b12_ug` (µg).
///
/// The importer never silently drops a malformed entry — every failure
/// produces a one-line message in [JsonImportResult.errors] referencing
/// the entry's index so the user can fix and retry.
class JsonMealImporter {
  static const _kName = 'name';
  static const _kKcal = 'kcal';
  static const _kProtein = 'protein';
  static const _kCarbs = 'carbs';
  static const _kFat = 'fat';
  static const _kMealType = 'mealType';
  static const _kAmount = 'amount';
  static const _kUnit = 'unit';
  static const _kDate = 'date';
  static const _kServingSize = 'serving_size';
  static const _kTime = 'time';
  static const _kBrand = 'brand';
  static const _kId = 'id';
  static const _kNutrients = 'nutrients';
  static const _kItems = 'items';

  /// Prefix of every diary id this importer hands out. The rest is the
  /// entry's own id or a fingerprint of it, so a re-import lands on the
  /// same ids and the use case can skip them.
  static const importIdPrefix = 'import-';

  /// Fields a meal group passes down to its items.
  static const _inheritedKeys = <String>[_kDate, _kTime, _kMealType];

  static const _requiredKeys = <String>[
    _kName,
    _kKcal,
    _kProtein,
    _kCarbs,
    _kFat,
  ];

  /// Pretty-printed JSON the "Sample meals (json)" button hands to the user. Three
  /// entries that between them show every supported field, including the
  /// optional ones (mealType, amount, unit, date). The shape mirrors the
  /// CSV sample so a user familiar with one path can read the other.
  static String sampleJson() {
    return '''[
  {
    "name": "Banana",
    "kcal": 89,
    "protein": 1.1,
    "carbs": 22.8,
    "fat": 0.3,
    "mealType": "snack",
    "amount": 100,
    "unit": "g"
  },
  {
    "name": "Porridge with milk",
    "kcal": 145,
    "protein": 6.5,
    "carbs": 17.2,
    "fat": 5.6,
    "mealType": "breakfast",
    "amount": 250,
    "unit": "g",
    "date": "2026-05-13"
  },
  {
    "name": "Greek salad",
    "kcal": 220,
    "protein": 7.0,
    "carbs": 12.0,
    "fat": 16.0,
    "mealType": "lunch",
    "serving_size": 250
  }
]
''';
  }

  /// Parse [jsonContent]. [now] is injectable for tests so we don't have
  /// to freeze time globally; production callers should leave it null and
  /// the importer uses [DateTime.now].
  static JsonImportResult parse(String jsonContent, {DateTime? now}) {
    final today = now ?? DateTime.now();

    final trimmed = jsonContent.trim();
    if (trimmed.isEmpty) {
      return const JsonImportResult(intakes: [], errors: ['JSON is empty']);
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (e) {
      return JsonImportResult(
        intakes: const [],
        errors: ['Could not parse: ${e.message}'],
      );
    }

    final entries = <Map<String, dynamic>>[];
    final topError = _collectEntries(decoded, entries);
    if (topError != null) {
      return JsonImportResult(intakes: const [], errors: [topError]);
    }

    final intakes = <IntakeEntity>[];
    final errors = <String>[];
    final seenIds = <String, int>{};

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final entryNum = i + 1;

      final missing = _requiredKeys.where((k) => entry[k] == null).toList();
      if (missing.isNotEmpty) {
        errors.add(
          'Entry $entryNum: missing required field(s): ${missing.join(', ')}',
        );
        continue;
      }

      final name = entry[_kName]?.toString().trim() ?? '';
      if (name.isEmpty) {
        errors.add('Entry $entryNum: name is empty');
        continue;
      }

      final kcalTotal = _asDouble(entry[_kKcal]);
      final proteinTotal = _asDouble(entry[_kProtein]);
      final carbsTotal = _asDouble(entry[_kCarbs]);
      final fatTotal = _asDouble(entry[_kFat]);
      if (kcalTotal == null ||
          proteinTotal == null ||
          carbsTotal == null ||
          fatTotal == null) {
        errors.add(
          'Entry $entryNum: kcal / protein / carbs / fat must all be numbers',
        );
        continue;
      }

      final mealTypeRaw = (entry[_kMealType]?.toString().trim() ?? '')
          .toLowerCase();
      final IntakeTypeEntity mealType;
      if (mealTypeRaw.isEmpty) {
        mealType = IntakeTypeEntity.snack;
      } else {
        final parsed = _parseMealType(mealTypeRaw);
        if (parsed == null) {
          errors.add(
            'Entry $entryNum: mealType must be one of breakfast, lunch, dinner, snack '
            '(got "$mealTypeRaw")',
          );
          continue;
        }
        mealType = parsed;
      }

      final amount = entry[_kAmount] == null
          ? 100.0
          : _asDouble(entry[_kAmount]);
      if (amount == null || amount <= 0) {
        errors.add('Entry $entryNum: amount must be a positive number');
        continue;
      }

      final unit = (entry[_kUnit]?.toString().trim().isNotEmpty == true)
          ? entry[_kUnit].toString().trim()
          : 'g';

      // Optional serving_size: independent of `amount`. `amount` is what
      // was logged this time; `serving_size` describes what a serving
      // *generally* is, and once the meal is saved as a custom food the
      // meal-detail screen uses it to default re-logged quantities to
      // 1 serving instead of 100 g.
      double? servingQuantity;
      if (entry.containsKey(_kServingSize) && entry[_kServingSize] != null) {
        final parsed = _asDouble(entry[_kServingSize]);
        if (parsed == null || parsed <= 0) {
          errors.add('Entry $entryNum: serving_size must be a positive number');
          continue;
        }
        servingQuantity = parsed;
      }

      DateTime date;
      final dateRaw = entry[_kDate]?.toString().trim();
      if (dateRaw == null || dateRaw.isEmpty) {
        date = DateTime(today.year, today.month, today.day);
      } else {
        final parsedDate = DateTime.tryParse(dateRaw);
        if (parsedDate == null) {
          errors.add(
            'Entry $entryNum: date must be ISO-8601 (for example "2026-05-13"); '
            'got "$dateRaw"',
          );
          continue;
        }
        date = parsedDate;
      }

      final timeRaw = entry[_kTime]?.toString().trim();
      if (timeRaw != null && timeRaw.isNotEmpty) {
        final time = _parseTime(timeRaw);
        if (time == null) {
          errors.add(
            'Entry $entryNum: time must look like "12:30" (24-hour); '
            'got "$timeRaw"',
          );
          continue;
        }
        date = DateTime(date.year, date.month, date.day, time.h, time.m);
      }

      // Back-project the totals to per-100[unit] values so the stored
      // MealEntity is consistent with the rest of the app's nutriments.
      // Both the energyPerUnit / *PerUnit getters and the diary's daily
      // sums multiply per-unit values by the logged amount, so this
      // keeps the displayed kcal/macros faithful to what was pasted.
      final factor = 100.0 / amount;
      final nested = entry[_kNutrients];
      final extra = <String, dynamic>{
        ...entry,
        if (nested is Map) ...Map<String, dynamic>.from(nested),
      };
      double? per100(String key) {
        final total = _asDouble(extra[key]);
        return total == null || total < 0 ? null : total * factor;
      }

      final nutriments = MealNutrimentsEntity(
        energyKcal100: kcalTotal * factor,
        carbohydrates100: carbsTotal * factor,
        fat100: fatTotal * factor,
        proteins100: proteinTotal * factor,
        sugars100: per100('sugar') ?? per100('sugars'),
        saturatedFat100: per100('saturated_fat'),
        fiber100: per100('fiber'),
        monounsaturatedFat100: per100('monounsaturated_fat'),
        polyunsaturatedFat100: per100('polyunsaturated_fat'),
        transFat100: per100('trans_fat'),
        cholesterol100: per100('cholesterol_mg'),
        sodium100: per100('sodium_mg'),
        potassium100: per100('potassium_mg'),
        magnesium100: per100('magnesium_mg'),
        calcium100: per100('calcium_mg'),
        iron100: per100('iron_mg'),
        zinc100: per100('zinc_mg'),
        phosphorus100: per100('phosphorus_mg'),
        vitaminA100: per100('vitamin_a_ug'),
        vitaminC100: per100('vitamin_c_mg'),
        vitaminD100: per100('vitamin_d_ug'),
        vitaminB6100: per100('vitamin_b6_mg'),
        vitaminB12100: per100('vitamin_b12_ug'),
        niacin100: per100('niacin_mg'),
      );
      final brand = entry[_kBrand]?.toString().trim();

      final meal = MealEntity(
        code: null,
        name: name,
        brands: (brand == null || brand.isEmpty) ? null : brand,
        url: null,
        mealQuantity: amount.toString(),
        mealUnit: unit,
        servingQuantity: servingQuantity,
        servingUnit: unit,
        servingSize: servingQuantity != null
            ? '${_formatNumber(servingQuantity)} $unit'
            : '$amount $unit',
        nutriments: nutriments,
        source: MealSourceEntity.custom,
      );

      intakes.add(
        IntakeEntity(
          id: _importId(entry, date, mealType, name, amount, unit, seenIds),
          unit: unit,
          amount: amount,
          type: mealType,
          meal: meal,
          dateTime: date,
        ),
      );
    }

    return JsonImportResult(intakes: intakes, errors: errors);
  }

  /// Flattens the accepted top-level shapes into one list of entries, or
  /// returns the reason the shape is not accepted.
  static String? _collectEntries(
    dynamic decoded,
    List<Map<String, dynamic>> out,
  ) {
    if (decoded is Map) {
      final map = Map<String, dynamic>.from(decoded);
      for (final key in const ['meals', 'entries']) {
        if (map[key] is List) return _collectEntries(map[key], out);
      }
      _addEntryOrGroup(map, out);
      return null;
    }
    if (decoded is List) {
      for (var i = 0; i < decoded.length; i++) {
        final item = decoded[i];
        if (item is! Map) {
          return 'Could not parse: entry #${i + 1} is not an object';
        }
        _addEntryOrGroup(Map<String, dynamic>.from(item), out);
      }
      return null;
    }
    return 'Could not parse: top-level JSON must be an object or an array '
        'of objects';
  }

  /// A meal group (`{"items": [...]}`) becomes its items, each inheriting
  /// the group's date, time and meal type; anything else is one entry.
  static void _addEntryOrGroup(
    Map<String, dynamic> map,
    List<Map<String, dynamic>> out,
  ) {
    final items = map[_kItems];
    if (items is! List) {
      out.add(map);
      return;
    }
    for (final item in items) {
      if (item is! Map) {
        // Kept so the per-entry error names it.
        out.add(<String, dynamic>{});
        continue;
      }
      out.add({
        for (final key in _inheritedKeys)
          if (map[key] != null) key: map[key],
        ...Map<String, dynamic>.from(item),
      });
    }
  }

  static ({int h, int m})? _parseTime(String raw) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?$').firstMatch(raw);
    if (match == null) return null;
    final h = int.parse(match.group(1)!);
    final m = int.parse(match.group(2)!);
    if (h > 23 || m > 59) return null;
    return (h: h, m: m);
  }

  /// The diary id for an imported entry: its own `id` when given, otherwise
  /// a fingerprint of what it is. A second identical entry in the same file
  /// gets a counter, so eating the same thing twice in one meal still logs
  /// twice — and still dedupes on re-import.
  static String _importId(
    Map<String, dynamic> entry,
    DateTime date,
    IntakeTypeEntity mealType,
    String name,
    double amount,
    String unit,
    Map<String, int> seen,
  ) {
    final ownId = entry[_kId]?.toString().trim();
    final base = (ownId != null && ownId.isNotEmpty)
        ? 'id:$ownId'
        : 'fp:${_fnv1a([date.toIso8601String(), mealType.name, name.toLowerCase(), _formatNumber(amount), unit.toLowerCase()].join('|'))}';
    final n = seen.update(base, (v) => v + 1, ifAbsent: () => 1);
    final suffix = n == 1 ? '' : '-$n';
    return '$importIdPrefix$base$suffix';
  }

  /// 64-bit FNV-1a as hex — stable across runs and platforms, unlike
  /// [String.hashCode].
  static String _fnv1a(String input) {
    var hash = BigInt.parse('cbf29ce484222325', radix: 16);
    final prime = BigInt.parse('100000001b3', radix: 16);
    final mask = (BigInt.one << 64) - BigInt.one;
    for (final byte in utf8.encode(input)) {
      hash = ((hash ^ BigInt.from(byte)) * prime) & mask;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

  static double? _asDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      return double.tryParse(trimmed.replaceAll(',', '.'));
    }
    return null;
  }

  static String _formatNumber(double n) {
    if (n == n.truncateToDouble()) return n.toInt().toString();
    return n.toString();
  }

  static IntakeTypeEntity? _parseMealType(String raw) {
    switch (raw) {
      case 'breakfast':
        return IntakeTypeEntity.breakfast;
      case 'lunch':
        return IntakeTypeEntity.lunch;
      case 'dinner':
        return IntakeTypeEntity.dinner;
      case 'snack':
        return IntakeTypeEntity.snack;
      default:
        return null;
    }
  }
}
