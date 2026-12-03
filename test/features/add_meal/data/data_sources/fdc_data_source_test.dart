import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opennutritracker/core/utils/fdc_api_key_storage.dart';
import 'package:opennutritracker/features/add_meal/data/data_sources/fdc_data_source.dart';
import 'package:opennutritracker/features/add_meal/data/data_sources/off_data_source.dart';
import 'package:opennutritracker/features/add_meal/data/data_sources/sp_food_data_source.dart';
import 'package:opennutritracker/features/add_meal/data/dto/fdc/fdc_api_food.dart';
import 'package:opennutritracker/features/add_meal/data/dto/sp/sp_food_dto.dart';
import 'package:opennutritracker/features/add_meal/data/repository/products_repository.dart';
import 'package:opennutritracker/features/add_meal/domain/entity/meal_entity.dart';

const _testKey = 'test-key-not-real';

Map<String, dynamic> _foundationChicken() => {
  'fdcId': 2646170,
  'description': 'Chicken, breast, boneless, skinless, raw',
  'dataType': 'Foundation',
  'foodNutrients': [
    {'nutrientId': 1003, 'value': 22.5, 'unitName': 'G'},
    {'nutrientId': 1004, 'value': 1.93, 'unitName': 'G'},
    {'nutrientId': 1005, 'value': 0.0, 'unitName': 'G'},
    {'nutrientId': 2047, 'value': 112, 'unitName': 'KCAL'},
    {'nutrientId': 1093, 'value': 45, 'unitName': 'MG'},
  ],
  'foodMeasures': [
    {'disseminationText': 'Quantity not specified', 'gramWeight': 100},
    {'disseminationText': '1 breast', 'gramWeight': 174},
  ],
};

Map<String, dynamic> _brandedYogurt() => {
  'fdcId': 1999,
  'description': 'GREEK YOGURT, PLAIN',
  'dataType': 'Branded',
  'brandOwner': 'Big Dairy Co.',
  'brandName': 'CHOBANI',
  'servingSize': 170,
  'servingSizeUnit': 'GRM',
  'householdServingFullText': '1 container',
  'foodNutrients': [
    {'nutrientId': 1003, 'value': 10.0},
    {'nutrientId': 1004, 'value': 0.0},
    {'nutrientId': 1005, 'value': 3.5},
    {'nutrientId': 1008, 'value': 59},
  ],
};

String _body(List<Map<String, dynamic>> foods) =>
    jsonEncode({'totalHits': foods.length, 'foods': foods});

FdcDataSource _dataSource(
  Future<http.Response> Function(http.Request) handler,
) => FdcDataSource(
  clientFactory: () => MockClient(handler),
  userAgent: () async => 'ont-test',
);

class _FakeKeyStorage extends FdcApiKeyStorage {
  final String? key;
  _FakeKeyStorage(this.key);

  @override
  Future<String?> read() async => key;
}

class _UnusedSp extends SpFoodDataSource {
  bool called = false;

  @override
  Future<List<SpFoodDTO>> fetchSearchWordResults(
    String searchString, {
    bool forResolution = false,
  }) async {
    called = true;
    return const [];
  }
}

void main() {
  group('FdcDataSource', () {
    test(
      'posts the query as JSON with the key in a header, not the URL',
      () async {
        late http.Request sent;
        final source = _dataSource((request) async {
          sent = request;
          return http.Response(_body([_foundationChicken()]), 200);
        });

        final foods = await source.search(
          'chicken breast',
          apiKey: _testKey,
          dataTypes: const ['Foundation', 'Branded'],
        );

        expect(sent.method, 'POST');
        expect(
          sent.url.toString(),
          'https://api.nal.usda.gov/fdc/v1/foods/search',
        );
        expect(sent.url.query, isEmpty);
        expect(sent.headers['X-Api-Key'], _testKey);
        expect(sent.headers['User-Agent'], 'ont-test');
        final body = jsonDecode(sent.body) as Map<String, dynamic>;
        expect(body['query'], 'chicken breast');
        expect(body['dataType'], ['Foundation', 'Branded']);
        expect(body['pageSize'], FdcDataSource.pageSize);
        expect(foods.single.fdcId, 2646170);
      },
    );

    test('makes no request when every data type is switched off', () async {
      var calls = 0;
      final source = _dataSource((_) async {
        calls++;
        return http.Response(_body(const []), 200);
      });

      final foods = await source.search(
        'apple',
        apiKey: _testKey,
        dataTypes: const [],
      );

      expect(foods, isEmpty);
      expect(calls, 0);
    });

    test('a rejected key surfaces as FdcApiException.isKeyRejected', () async {
      final source = _dataSource(
        (_) async => http.Response('{"error":"bad"}', 403),
      );

      await expectLater(
        source.search('apple', apiKey: _testKey, dataTypes: const ['Branded']),
        throwsA(
          isA<FdcApiException>().having(
            (e) => e.isKeyRejected,
            'rejected',
            isTrue,
          ),
        ),
      );
    });

    test('the hourly limit is an error but not a rejected key', () async {
      final source = _dataSource((_) async => http.Response('', 429));

      await expectLater(
        source.search('apple', apiKey: _testKey, dataTypes: const ['Branded']),
        throwsA(
          isA<FdcApiException>().having(
            (e) => e.isKeyRejected,
            'rejected',
            isFalse,
          ),
        ),
      );
    });
  });

  group('FdcApiFood.toMealEntity', () {
    test('a Foundation food uses Atwater kcal and its first real measure', () {
      final meal = FdcApiFood.fromJson(_foundationChicken())!.toMealEntity();

      expect(meal.code, '2646170');
      expect(meal.source, MealSourceEntity.fdc);
      expect(meal.backendSource, 'fdc_foundation');
      expect(meal.nutriments.energyKcal100, 112);
      expect(meal.nutriments.proteins100, 22.5);
      expect(meal.nutriments.sodium100, 45);
      expect(meal.servingUnit, 'g');
      expect(meal.servingQuantity, 174);
      expect(meal.servingSize, '1 breast (174 g)');
      expect(meal.portions.map((p) => p.label), ['1 breast']);
      expect(meal.url, contains('2646170'));
    });

    test('a Branded food uses its label serving and brand name', () {
      final meal = FdcApiFood.fromJson(_brandedYogurt())!.toMealEntity();

      expect(meal.backendSource, 'fdc_branded');
      expect(meal.brands, 'CHOBANI');
      expect(meal.nutriments.energyKcal100, 59);
      expect(meal.servingQuantity, 170);
      expect(meal.servingUnit, 'g');
      expect(meal.servingSize, '1 container (170 g)');
    });

    test('a record without an id or a name is skipped', () {
      expect(FdcApiFood.fromJson({'description': 'x'}), isNull);
      expect(FdcApiFood.fromJson({'fdcId': 1, 'description': ' '}), isNull);
    });
  });

  group('ProductsRepository with a stored FDC key', () {
    test(
      'searches USDA directly: reference foods first, then branded',
      () async {
        final bodies = <Map<String, dynamic>>[];
        final sp = _UnusedSp();
        final repository = ProductsRepository(
          OFFDataSource(),
          sp,
          fdcDataSource: _dataSource((request) async {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            bodies.add(body);
            final branded = (body['dataType'] as List).contains('Branded');
            return http.Response(
              _body([branded ? _brandedYogurt() : _foundationChicken()]),
              200,
            );
          }),
          fdcApiKeyStorage: _FakeKeyStorage(_testKey),
        );

        final meals = await repository.getSupabaseFoodsByString('chicken');

        expect(sp.called, isFalse);
        expect(
          bodies.map((b) => b['dataType']),
          unorderedEquals([
            ['Foundation', 'SR Legacy', 'Survey (FNDDS)'],
            ['Branded'],
          ]),
        );
        expect(meals.map((m) => m.code), ['2646170', '1999']);
      },
    );

    test('a FDC type switched off in Settings is not searched', () async {
      final bodies = <Map<String, dynamic>>[];
      final repository = ProductsRepository(
        OFFDataSource(),
        _UnusedSp(),
        fdcDataSource: _dataSource((request) async {
          bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(_body([_foundationChicken()]), 200);
        }),
        fdcApiKeyStorage: _FakeKeyStorage(_testKey),
        foodSourceToggles: () async => {
          'fdc_branded': false,
          'fdc_survey': false,
        },
      );

      final meals = await repository.getSupabaseFoodsByString('chicken');

      expect(bodies.single['dataType'], ['Foundation', 'SR Legacy']);
      expect(meals.map((m) => m.code), ['2646170']);
    });

    test('without a key the Supabase backend is used as before', () async {
      final sp = _UnusedSp();
      var fdcCalls = 0;
      final repository = ProductsRepository(
        OFFDataSource(),
        sp,
        fdcDataSource: _dataSource((_) async {
          fdcCalls++;
          return http.Response(_body(const []), 200);
        }),
        fdcApiKeyStorage: _FakeKeyStorage(null),
      );

      await repository.getSupabaseFoodsByString('chicken');

      expect(sp.called, isTrue);
      expect(fdcCalls, 0);
    });
  });
}
