part of 'export_import_bloc.dart';

abstract class ExportImportEvent extends Equatable {
  const ExportImportEvent();
}

class ExportDataEvent extends ExportImportEvent {
  /// Which format the user picked from the export dialog's segmented
  /// control. Defaults to JSON because that's the canonical backup-and-
  /// restore format the app re-imports from.
  final ExportFormat format;

  const ExportDataEvent({this.format = ExportFormat.json});

  @override
  List<Object?> get props => [format];
}

class ImportDataEvent extends ExportImportEvent {
  /// Which format the user picked from the export/import dialog's
  /// segmented control. Determines whether the import reads a JSON zip
  /// (canonical round-trip) or a CSV zip (one-way restore that does not
  /// include recipes — see [ExportDataUsecase] for the asymmetry).
  final ExportFormat format;

  const ImportDataEvent({this.format = ExportFormat.json});

  @override
  List<Object?> get props => [format];
}

/// User picked a CSV file to import as custom meals.
class ImportMealsCsvEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// User picked a CSV file to import as recipes.
class ImportRecipesCsvEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// User asked for a custom-meal CSV template to fill in.
class DownloadSampleCsvEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// User asked for a recipe CSV template to fill in.
class DownloadSampleRecipesCsvEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// User asked for a custom-meals JSON template to fill in.
class DownloadSampleJsonEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// User asked for a recipe JSON template to fill in.
class DownloadSampleRecipesJsonEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// User picked a JSON file to import as custom meals (#181).
class ImportMealsJsonEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// Food-log fork: the user confirmed the entries shown in the preview.
class ConfirmImportMealsJsonEvent extends ExportImportEvent {
  final JsonImportPreview preview;

  const ConfirmImportMealsJsonEvent(this.preview);

  @override
  List<Object?> get props => [preview];
}

/// User picked a JSON file to import as recipes.
class ImportRecipesJsonEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// Reset the bloc state — used when the Import dialog flips between CSV
/// and JSON segments so stale success/error chrome doesn't bleed across.
class ResetExportImportStateEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// Food-log fork: pick a workout log file and show what it would write.
class ImportWorkoutsJsonEvent extends ExportImportEvent {
  @override
  List<Object?> get props => [];
}

/// Food-log fork: the user confirmed a workout preview.
class ConfirmImportWorkoutsJsonEvent extends ExportImportEvent {
  final WorkoutImportPreview preview;

  const ConfirmImportWorkoutsJsonEvent(this.preview);

  @override
  List<Object?> get props => [preview];
}
