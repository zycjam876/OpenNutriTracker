import 'dart:async';

import 'package:logging/logging.dart';
import 'package:opennutritracker/core/data/data_source/health/health_connect_nutrition_writer.dart';
import 'package:opennutritracker/core/data/data_source/intake_data_source.dart';
import 'package:opennutritracker/core/data/repository/config_repository.dart';
import 'package:opennutritracker/core/domain/entity/intake_entity.dart';
import 'package:opennutritracker/core/utils/health_nutrition_mapper.dart';

/// What the diary tells the health sync when entries change.
///
/// [IntakeRepository] calls this after every write so the diary and Health
/// Connect stay in step without each screen knowing about the sync.
abstract class IntakeChangeListener {
  void onIntakesWritten(List<IntakeEntity> intakes);

  void onIntakeDeleted(String intakeId);
}

/// Food-log fork: mirrors the active profile's diary into Health Connect.
///
/// * One nutrition record per diary entry, named with the food and amount
///   ([HealthNutritionMapper]).
/// * Keyed by the entry id, so writing an entry twice replaces it — imports,
///   edits and the "send past days" backfill never duplicate.
/// * Changes are batched for a moment before they go out, so importing a
///   whole day's log is one Health Connect call rather than dozens.
/// * Off until the user enables it for the profile, and silent on failure:
///   a Health Connect hiccup must never stop a food from being logged. The
///   backfill picks up anything that was missed.
class SyncNutritionToHealthUsecase implements IntakeChangeListener {
  static final _log = Logger('SyncNutritionToHealthUsecase');

  final HealthConnectNutritionWriter _writer;
  final ConfigRepository _configRepository;
  final IntakeDataSource _intakeDataSource;
  final Duration _batchDelay;
  final DateTime Function() _now;

  final Map<String, IntakeEntity> _pendingUpserts = {};
  final Set<String> _pendingDeletes = {};
  Timer? _flushTimer;
  Future<void>? _inFlight;

  SyncNutritionToHealthUsecase(
    this._writer,
    this._configRepository,
    this._intakeDataSource, {
    Duration batchDelay = const Duration(seconds: 2),
    DateTime Function()? now,
  }) : _batchDelay = batchDelay,
       _now = now ?? DateTime.now;

  bool get isSupported => _writer.isSupported;

  Future<bool> isEnabled() async =>
      (await _configRepository.getConfig()).healthNutritionWriteEnabled;

  Future<bool> hasWritePermission() async {
    try {
      return await _writer.hasWritePermission();
    } catch (e, st) {
      _log.warning('Could not check nutrition write permission', e, st);
      return false;
    }
  }

  @override
  void onIntakesWritten(List<IntakeEntity> intakes) {
    if (!_writer.isSupported || intakes.isEmpty) return;
    for (final intake in intakes) {
      _pendingDeletes.remove(intake.id);
      _pendingUpserts[intake.id] = intake;
    }
    _scheduleFlush();
  }

  @override
  void onIntakeDeleted(String intakeId) {
    if (!_writer.isSupported) return;
    _pendingUpserts.remove(intakeId);
    _pendingDeletes.add(intakeId);
    _scheduleFlush();
  }

  void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(_batchDelay, () => unawaited(flush()));
  }

  /// Sends whatever is queued now. Safe to call at any time.
  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    // One flush at a time, so two batches can't race each other's versions.
    while (_inFlight != null) {
      await _inFlight;
    }
    if (_pendingUpserts.isEmpty && _pendingDeletes.isEmpty) return;
    final upserts = _pendingUpserts.values.toList();
    final deletes = _pendingDeletes.toList();
    _pendingUpserts.clear();
    _pendingDeletes.clear();
    final run = _send(upserts, deletes);
    _inFlight = run;
    try {
      await run;
    } finally {
      _inFlight = null;
    }
  }

  Future<void> _send(List<IntakeEntity> upserts, List<String> deletes) async {
    try {
      if (!await isEnabled()) return;
      if (!await _writer.hasWritePermission()) {
        _log.info('Nutrition write permission not granted; skipping sync');
        return;
      }
      if (deletes.isNotEmpty) {
        await _writer.delete(
          deletes.map(HealthNutritionMapper.clientRecordIdFor).toList(),
        );
      }
      if (upserts.isNotEmpty) {
        await _writer.upsert(_records(upserts));
      }
    } catch (e, st) {
      _log.warning('Writing the diary to Health Connect failed', e, st);
    }
  }

  /// Writes every diary entry dated [from] (inclusive) to [to] (exclusive)
  /// to Health Connect, replacing what this app wrote for them before.
  /// Returns how many records were written. Throws on failure, because the
  /// user is waiting on the answer.
  Future<int> syncRange({required DateTime from, required DateTime to}) async {
    final intakes = (await _intakeDataSource.getAllIntakes())
        .map(IntakeEntity.fromIntakeDBO)
        .where((i) => !i.dateTime.isBefore(from) && i.dateTime.isBefore(to))
        .toList();
    if (intakes.isEmpty) return 0;
    return await _writer.upsert(_records(intakes));
  }

  List<Map<String, Object?>> _records(List<IntakeEntity> intakes) {
    final version = _now().millisecondsSinceEpoch;
    return [
      for (final intake in intakes)
        HealthNutritionMapper.toRecord(intake, version: version),
    ];
  }
}
