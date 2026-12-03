import 'package:opennutritracker/core/utils/web_url.dart';
import 'package:opennutritracker/features/add_meal/data/dto/fdc/fdc_const.dart';
import 'package:opennutritracker/features/add_meal/data/dto/fdc/fdc_food_nutriment_dto.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_nutriments_entity.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_portion_entity.dart';

/// One household measure of an FDC food ("1 cup, chopped" = 160 g).
class FdcApiMeasure {
  final String label;
  final double gramWeight;

  const FdcApiMeasure(this.label, this.gramWeight);
}

/// One food from the FoodData Central `foods/search` endpoint.
///
/// Parsed by hand rather than with the generated [FDCFoodNutrimentDTO]
/// reader because the public API names its fields differently from the
/// Supabase backend: `nutrientId` / `value` here, `nutrient_id` / `amount`
/// there. Nutrient values in `foodNutrients` are per 100 g (or 100 ml) for
/// every data type, Branded included, which is the basis the app stores.
class FdcApiFood {
  final int fdcId;
  final String description;
  final String dataType;
  final String? brandOwner;
  final String? brandName;
  final double? servingSize;
  final String? servingSizeUnit;
  final String? householdServingFullText;
  final List<FDCFoodNutrimentDTO> nutrients;
  final List<FdcApiMeasure> measures;

  const FdcApiFood({
    required this.fdcId,
    required this.description,
    required this.dataType,
    this.brandOwner,
    this.brandName,
    this.servingSize,
    this.servingSizeUnit,
    this.householdServingFullText,
    this.nutrients = const [],
    this.measures = const [],
  });

  /// Null when the record lacks an id or a name, which nothing can show.
  static FdcApiFood? fromJson(Map<String, dynamic> json) {
    final id = (json['fdcId'] as num?)?.toInt();
    final description = (json['description'] as String?)?.trim();
    if (id == null || description == null || description.isEmpty) return null;

    final nutrients = <FDCFoodNutrimentDTO>[];
    for (final raw in (json['foodNutrients'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final nutrientId = (raw['nutrientId'] as num?)?.toInt();
      final value = (raw['value'] as num?)?.toDouble();
      if (nutrientId == null || value == null) continue;
      nutrients.add(FDCFoodNutrimentDTO(nutrientId: nutrientId, amount: value));
    }

    final measures = <FdcApiMeasure>[];
    for (final raw in (json['foodMeasures'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final label = (raw['disseminationText'] as String?)?.trim();
      final grams = (raw['gramWeight'] as num?)?.toDouble();
      if (label == null || label.isEmpty || grams == null || grams <= 0) {
        continue;
      }
      // FDC's placeholder for "no household measure".
      if (label.toLowerCase() == 'quantity not specified') continue;
      measures.add(FdcApiMeasure(label, grams));
    }

    String? text(String key) {
      final value = (json[key] as String?)?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    return FdcApiFood(
      fdcId: id,
      description: description,
      dataType: text('dataType') ?? '',
      brandOwner: text('brandOwner'),
      brandName: text('brandName'),
      servingSize: (json['servingSize'] as num?)?.toDouble(),
      servingSizeUnit: text('servingSizeUnit'),
      householdServingFullText: text('householdServingFullText'),
      nutrients: nutrients,
      measures: measures,
    );
  }

  /// The backend source code this data type corresponds to, so the source
  /// chip, Settings toggles and detail link read the same as for foods that
  /// come through the Supabase backend.
  String? get sourceCode => FDCConst.sourceCodeForDataType(dataType);

  bool get isBranded => sourceCode == 'fdc_branded';

  /// 'ml' for a branded drink labelled per millilitre, 'g' otherwise.
  String get _unit {
    switch (servingSizeUnit?.toLowerCase()) {
      case 'ml':
      case 'mlt':
        return 'ml';
      default:
        return 'g';
    }
  }

  static String _formatAmount(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(1);

  MealEntity toMealEntity() {
    final id = fdcId.toString();
    final unit = _unit;

    double? servingQuantity;
    String? servingLabel;
    if (isBranded && servingSize != null && servingSize! > 0) {
      servingQuantity = servingSize;
      final amount = '${_formatAmount(servingSize!)} $unit';
      servingLabel = householdServingFullText == null
          ? amount
          : '$householdServingFullText ($amount)';
    } else if (measures.isNotEmpty) {
      final first = measures.first;
      servingQuantity = first.gramWeight;
      servingLabel = '${first.label} (${_formatAmount(first.gramWeight)} g)';
    }

    return MealEntity(
      code: id,
      name: description,
      brands: brandName ?? brandOwner,
      url: normalizeWebUrl(FDCConst.getFoodDetailUrlString(id)),
      mealQuantity: null,
      mealUnit: unit,
      servingQuantity: servingQuantity,
      servingUnit: unit,
      servingSize: servingLabel,
      nutriments: MealNutrimentsEntity.fromFDCNutriments(nutrients),
      source: MealSourceEntity.fdc,
      backendSource: sourceCode,
      portions: [
        for (final measure in measures)
          MealPortionEntity(
            label: measure.label,
            gramWeight: measure.gramWeight,
            localized: false,
            englishLabel: measure.label,
          ),
      ],
    );
  }
}
