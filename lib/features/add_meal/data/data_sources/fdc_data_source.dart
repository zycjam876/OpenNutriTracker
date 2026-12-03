import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:opennutritracker/core/utils/app_const.dart';
import 'package:opennutritracker/core/utils/ont_http_client.dart';
import 'package:opennutritracker/features/add_meal/data/dto/fdc/fdc_api_food.dart';
import 'package:opennutritracker/features/add_meal/data/dto/fdc/fdc_const.dart';

/// Thrown when FoodData Central answers with something other than results:
/// a rejected key (403), the hourly limit (429) or a server error.
class FdcApiException implements Exception {
  final int statusCode;

  const FdcApiException(this.statusCode);

  bool get isKeyRejected => statusCode == 401 || statusCode == 403;

  @override
  String toString() => 'FdcApiException(HTTP $statusCode)';
}

/// Searches the public USDA FoodData Central API with the user's own key.
///
/// Used only when a key is stored (see `FdcApiKeyStorage`); without one the
/// reference-food search goes to the Supabase backend as before.
class FdcDataSource {
  static const _timeoutDuration = Duration(seconds: 30);
  static const pageSize = 25;

  final _log = Logger('FdcDataSource');
  final http.Client Function() _clientFactory;
  final Future<String> Function() _userAgent;

  FdcDataSource({
    http.Client Function()? clientFactory,
    Future<String> Function()? userAgent,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _userAgent = userAgent ?? AppConst.getUserAgentString;

  /// Up to [pageSize] foods for [query], restricted to [dataTypes] (FDC
  /// `dataType` names). An empty [dataTypes] means every type was switched
  /// off in Settings, and no request is made.
  Future<List<FdcApiFood>> search(
    String query, {
    required String apiKey,
    required List<String> dataTypes,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || dataTypes.isEmpty) return const [];

    final client = ONTHttpClient(await _userAgent(), _clientFactory());
    try {
      final response = await client
          .post(
            Uri.https(FDCConst.fdcApiHost, FDCConst.fdcApiSearchPath),
            headers: {
              FDCConst.fdcApiKeyHeader: apiKey,
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({
              'query': trimmed,
              'dataType': dataTypes,
              'pageSize': pageSize,
            }),
          )
          .timeout(_timeoutDuration);

      if (response.statusCode != 200) {
        // The body can echo the request; log the status only.
        _log.warning('FDC search failed: HTTP ${response.statusCode}');
        throw FdcApiException(response.statusCode);
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final foods = decoded is Map ? decoded['foods'] : null;
      if (foods is! List) return const [];
      return [
        for (final raw in foods)
          if (raw is Map<String, dynamic>) ?FdcApiFood.fromJson(raw),
      ];
    } finally {
      client.close();
    }
  }
}
