import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Dart side of `HealthConnectNutritionWriter.kt` (food-log fork).
///
/// Shares the `com.opennutritracker/health_connect` channel with the workout
/// reader. Records are the maps built by `HealthNutritionMapper`.
class HealthConnectNutritionWriter {
  static const _channel = MethodChannel('com.opennutritracker/health_connect');

  final MethodChannel _methodChannel;
  final bool _supported;

  HealthConnectNutritionWriter({MethodChannel? channel, bool? supported})
    : _methodChannel = channel ?? _channel,
      _supported = supported ?? Platform.isAndroid;

  /// Health Connect is Android only; elsewhere every call is a no-op.
  bool get isSupported => _supported;

  Future<bool> hasWritePermission() async {
    if (!_supported) return false;
    return await _methodChannel.invokeMethod<bool>(
          'hasNutritionWritePermission',
        ) ??
        false;
  }

  /// Inserts or replaces [records]; returns how many were written.
  Future<int> upsert(List<Map<String, Object?>> records) async {
    if (!_supported || records.isEmpty) return 0;
    return await _methodChannel.invokeMethod<int>(
          'upsertNutrition',
          <String, Object?>{'entries': records},
        ) ??
        0;
  }

  Future<void> delete(List<String> clientRecordIds) async {
    if (!_supported || clientRecordIds.isEmpty) return;
    await _methodChannel.invokeMethod<void>(
      'deleteNutrition',
      <String, Object?>{'clientRecordIds': clientRecordIds},
    );
  }
}
