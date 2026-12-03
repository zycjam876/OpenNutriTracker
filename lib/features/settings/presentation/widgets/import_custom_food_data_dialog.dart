import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:opennutritracker/core/utils/health_nutrition_mapper.dart';
import 'package:opennutritracker/core/utils/locator.dart';
import 'package:opennutritracker/features/diary/presentation/bloc/calendar_day_bloc.dart';
import 'package:opennutritracker/features/diary/presentation/bloc/diary_bloc.dart';
import 'package:opennutritracker/features/home/presentation/bloc/home_bloc.dart';
import 'package:opennutritracker/features/recipes/presentation/bloc/recipes_bloc.dart';
import 'package:opennutritracker/core/utils/json_workout_importer.dart';
import 'package:opennutritracker/features/settings/domain/usecase/import_meals_json_usecase.dart';
import 'package:opennutritracker/features/settings/domain/usecase/import_workouts_json_usecase.dart';
import 'package:opennutritracker/features/settings/presentation/bloc/export_import_bloc.dart';
import 'package:opennutritracker/features/settings/presentation/widgets/export_import_error_text.dart';
import 'package:opennutritracker/generated/l10n.dart';
import 'package:opennutritracker/core/utils/safe_url_launcher.dart';

/// Import flow for user-supplied food data. A SegmentedButton at the top
/// lets the user pick whether they're working with CSV files (meals or
/// recipes, with sample downloads) or pasting a JSON blob (with its own
/// sample). Keeping both formats under one Settings entry — rather than
/// surfacing CSV and JSON as separate top-level rows — keeps the data
/// section of Settings short and gives the two paths room to share the
/// same explanatory copy.
enum _ImportFormat { csv, json }

class ImportCustomFoodDataDialog extends StatefulWidget {
  const ImportCustomFoodDataDialog({super.key});

  @override
  State<ImportCustomFoodDataDialog> createState() =>
      _ImportCustomFoodDataDialogState();
}

class _ImportCustomFoodDataDialogState
    extends State<ImportCustomFoodDataDialog> {
  static const _offAndroidUrl =
      'https://play.google.com/store/apps/details?id=org.openfoodfacts.scanner';
  static const _offIosUrl =
      'https://apps.apple.com/us/app/open-food-facts-product-scan/id588797948';

  final _exportImportBloc = locator<ExportImportBloc>();
  final _homeBloc = locator<HomeBloc>();
  final _diaryBloc = locator<DiaryBloc>();
  final _calendarDayBloc = locator<CalendarDayBloc>();

  _ImportFormat _selectedFormat = _ImportFormat.csv;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        S.of(context).importCustomFoodDataLabel,
        overflow: TextOverflow.ellipsis,
        maxLines: 2,
      ),
      content: Wrap(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                identifier: 'import-format-toggle',
                child: SegmentedButton<_ImportFormat>(
                  segments: const [
                    ButtonSegment(value: _ImportFormat.csv, label: Text('CSV')),
                    ButtonSegment(
                      value: _ImportFormat.json,
                      label: Text('JSON'),
                    ),
                  ],
                  selected: {_selectedFormat},
                  onSelectionChanged: (next) {
                    setState(() {
                      _selectedFormat = next.first;
                    });
                    // Reset bloc chrome so a CSV success message doesn't
                    // linger when the user flips to JSON, and vice versa.
                    _exportImportBloc.add(ResetExportImportStateEvent());
                  },
                ),
              ),
              const SizedBox(height: 16),
              BlocBuilder<ExportImportBloc, ExportImportState>(
                bloc: _exportImportBloc,
                builder: (context, state) {
                  if (state is ExportImportInitial) {
                    return Text(
                      S.of(context).importCustomFoodDataDescription,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 15,
                    );
                  } else if (state is ExportImportLoadingState) {
                    return const LinearProgressIndicator();
                  } else if (state is ExportImportSuccess) {
                    return Row(
                      children: [
                        Icon(
                          Icons.check_circle,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(S.of(context).exportImportSuccessLabel),
                        ),
                      ],
                    );
                  } else if (state is ExportImportError) {
                    return Row(
                      children: [
                        Icon(
                          Icons.error,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            exportImportErrorText(S.of(context), state.reason),
                          ),
                        ),
                      ],
                    );
                  } else if (state is CsvImportResultState) {
                    refreshScreens();
                    return _buildCsvResult(context, state);
                  } else if (state is RecipeCsvImportResultState) {
                    refreshScreens();
                    locator<RecipesBloc>().add(const LoadRecipesEvent());
                    final summary = state.skipped == 0
                        ? S.of(context).csvImportSuccessLabel(state.imported)
                        : S
                              .of(context)
                              .csvImportPartialLabel(
                                state.imported,
                                state.skipped,
                              );
                    return Row(
                      children: [
                        Icon(
                          Icons.check_circle,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(summary)),
                      ],
                    );
                  } else if (state is CsvImportErrorState) {
                    return _errorRow(
                      context,
                      S.of(context).csvImportErrorLabel,
                    );
                  } else if (state is JsonImportResultState) {
                    refreshScreens();
                    final summary = state.errorMessages.isEmpty
                        ? S.of(context).csvImportSuccessLabel(state.imported)
                        : S
                              .of(context)
                              .csvImportPartialLabel(
                                state.imported,
                                state.errorMessages.length,
                              );
                    return _successColumnWithErrors(
                      context,
                      summary,
                      state.errorMessages,
                    );
                  } else if (state is JsonImportPreviewState) {
                    return _buildJsonPreview(context, state.preview);
                  } else if (state is WorkoutImportPreviewState) {
                    return _buildWorkoutPreview(context, state.preview);
                  } else if (state is WorkoutImportResultState) {
                    refreshScreens();
                    final summary = state.errorMessages.isEmpty
                        ? S.of(context).csvImportSuccessLabel(state.imported)
                        : S
                              .of(context)
                              .csvImportPartialLabel(
                                state.imported,
                                state.errorMessages.length,
                              );
                    return _successColumnWithErrors(
                      context,
                      summary,
                      state.errorMessages,
                    );
                  } else if (state is JsonImportErrorState) {
                    return _errorColumnWithMessages(
                      context,
                      state.errorMessages,
                    );
                  } else if (state is RecipeJsonImportResultState) {
                    refreshScreens();
                    locator<RecipesBloc>().add(const LoadRecipesEvent());
                    final summary = state.skipped == 0
                        ? S.of(context).csvImportSuccessLabel(state.imported)
                        : S
                              .of(context)
                              .csvImportPartialLabel(
                                state.imported,
                                state.skipped,
                              );
                    return _successColumnWithErrors(
                      context,
                      summary,
                      state.errorMessages,
                    );
                  } else if (state is RecipeJsonImportErrorState) {
                    return _errorColumnWithMessages(
                      context,
                      state.errorMessages,
                    );
                  }
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        ],
      ),
      actions: _selectedFormat == _ImportFormat.csv
          ? _buildCsvActions(context)
          : _buildJsonActions(context),
    );
  }

  List<Widget> _buildCsvActions(BuildContext context) {
    return <Widget>[
      TextButton(
        onPressed: () => _exportImportBloc.add(DownloadSampleCsvEvent()),
        child: Text(S.of(context).downloadSampleCsvAction),
      ),
      TextButton(
        onPressed: () => _exportImportBloc.add(ImportMealsCsvEvent()),
        child: Text(S.of(context).importMealsCsvAction),
      ),
      TextButton(
        onPressed: () => _exportImportBloc.add(DownloadSampleRecipesCsvEvent()),
        child: Text(S.of(context).downloadSampleRecipesCsvAction),
      ),
      TextButton(
        onPressed: () => _exportImportBloc.add(ImportRecipesCsvEvent()),
        child: Text(S.of(context).importRecipesCsvAction),
      ),
    ];
  }

  List<Widget> _buildJsonActions(BuildContext context) {
    return <Widget>[
      TextButton(
        onPressed: () => _exportImportBloc.add(DownloadSampleJsonEvent()),
        child: Text(S.of(context).downloadSampleJsonAction),
      ),
      TextButton(
        onPressed: () => _exportImportBloc.add(ImportMealsJsonEvent()),
        child: Text(S.of(context).importMealsJsonAction),
      ),
      Semantics(
        identifier: 'import-workouts-json',
        child: TextButton(
          onPressed: () => _exportImportBloc.add(ImportWorkoutsJsonEvent()),
          child: Text(S.of(context).importWorkoutsJsonAction),
        ),
      ),
      TextButton(
        onPressed: () =>
            _exportImportBloc.add(DownloadSampleRecipesJsonEvent()),
        child: Text(S.of(context).downloadSampleRecipesJsonAction),
      ),
      TextButton(
        onPressed: () => _exportImportBloc.add(ImportRecipesJsonEvent()),
        child: Text(S.of(context).importRecipesJsonAction),
      ),
    ];
  }

  Widget _buildCsvResult(BuildContext context, CsvImportResultState state) {
    final summary = state.skipped == 0
        ? S.of(context).csvImportSuccessLabel(state.imported)
        : S.of(context).csvImportPartialLabel(state.imported, state.skipped);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.check_circle,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(summary)),
          ],
        ),
        if (state.anyHadBarcode) ...[
          const SizedBox(height: 12),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: S.of(context).csvImportContributeOffPrefix,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const TextSpan(text: ' '),
                TextSpan(
                  text: S.of(context).csvImportContributeOffAndroidLink,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    decoration: TextDecoration.underline,
                  ),
                  recognizer: TapGestureRecognizer()
                    ..onTap = () => tryLaunchExternalUrl(_offAndroidUrl),
                ),
                const TextSpan(text: ' / '),
                TextSpan(
                  text: S.of(context).csvImportContributeOffIosLink,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    decoration: TextDecoration.underline,
                  ),
                  recognizer: TapGestureRecognizer()
                    ..onTap = () => tryLaunchExternalUrl(_offIosUrl),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _errorRow(BuildContext context, String message) {
    return Row(
      children: [
        Icon(Icons.error, color: Theme.of(context).colorScheme.error),
        const SizedBox(width: 8),
        Expanded(child: Text(message)),
      ],
    );
  }

  /// Result-with-errors layout used by JSON imports. The top row is the
  /// success summary (X imported), and beneath it any per-entry parse
  /// errors are listed so the user can see exactly which inputs were
  /// rejected. [errors] may be empty, in which case only the summary
  /// row renders.
  Widget _successColumnWithErrors(
    BuildContext context,
    String summary,
    List<String> errors,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.check_circle,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(summary)),
          ],
        ),
        if (errors.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final err in errors)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                err,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ],
    );
  }

  /// All entries failed — show the parse errors as a list rather than a
  /// single message, so the user can fix each one without guessing which
  /// row in the JSON tripped the importer.
  Widget _errorColumnWithMessages(BuildContext context, List<String> errors) {
    if (errors.isEmpty) {
      return _errorRow(context, S.of(context).csvImportErrorLabel);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final err in errors)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 18,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    err,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// Food-log fork: the parsed entries, one line each, with Import and
  /// Cancel. Nothing is written until the user presses Import.
  Widget _buildJsonPreview(BuildContext context, JsonImportPreview preview) {
    final s = S.of(context);
    final textTheme = Theme.of(context).textTheme;
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final dateFormat = DateFormat.MMMd(localeTag);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(s.importMealsJsonPreviewLabel(preview.intakes.length)),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final intake in preview.intakes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        HealthNutritionMapper.recordName(intake),
                        style: textTheme.bodyMedium,
                      ),
                      Text(
                        '${dateFormat.format(intake.dateTime)} · '
                        '${intake.type.name} · '
                        '${intake.totalKcal.round()} ${s.kcalLabel} · '
                        'P ${intake.totalProteinsGram.toStringAsFixed(1)} '
                        'C ${intake.totalCarbsGram.toStringAsFixed(1)} '
                        'F ${intake.totalFatsGram.toStringAsFixed(1)}',
                        style: textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        for (final message in preview.messages)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              message,
              style: textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Semantics(
              identifier: 'import-json-preview-cancel',
              child: TextButton(
                onPressed: () =>
                    _exportImportBloc.add(ResetExportImportStateEvent()),
                child: Text(s.dialogCancelLabel),
              ),
            ),
            Semantics(
              identifier: 'import-json-preview-confirm',
              child: FilledButton(
                onPressed: () =>
                    _exportImportBloc.add(ConfirmImportMealsJsonEvent(preview)),
                child: Text(s.importAction),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Food-log fork: the exercises a workout file would write, in order,
  /// with their time, minutes, calories and where the calories came from.
  Widget _buildWorkoutPreview(
    BuildContext context,
    WorkoutImportPreview preview,
  ) {
    final s = S.of(context);
    final textTheme = Theme.of(context).textTheme;
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final dateFormat = DateFormat.MMMd(localeTag).add_Hm();
    String source(WorkoutImportEntry e) => switch (e.energySource) {
      JsonWorkoutImporter.trackerMarker => s.importWorkoutsEnergyTracker,
      JsonWorkoutImporter.givenMarker => s.importWorkoutsEnergyGiven,
      _ => s.importWorkoutsEnergyEstimated,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(s.importWorkoutsJsonPreviewLabel(preview.entries.length)),
        if (preview.replacedTrackerSessions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              s.importWorkoutsReplacesTrackerLabel(
                preview.replacedTrackerSessions.length,
              ),
              style: textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final entry in preview.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.activity.physicalActivityEntity.specificActivity,
                        style: textTheme.bodyMedium,
                      ),
                      Text(
                        '${dateFormat.format(entry.activity.date)} · '
                        '${entry.activity.duration.round()} min · '
                        '${entry.activity.burnedKcal.round()} ${s.kcalLabel} '
                        '(${source(entry)})',
                        style: textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        for (final message in preview.messages)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              message,
              style: textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Semantics(
              identifier: 'import-workouts-preview-cancel',
              child: TextButton(
                onPressed: () =>
                    _exportImportBloc.add(ResetExportImportStateEvent()),
                child: Text(s.dialogCancelLabel),
              ),
            ),
            Semantics(
              identifier: 'import-workouts-preview-confirm',
              child: FilledButton(
                onPressed: () => _exportImportBloc.add(
                  ConfirmImportWorkoutsJsonEvent(preview),
                ),
                child: Text(s.importAction),
              ),
            ),
          ],
        ),
      ],
    );
  }

  void refreshScreens() {
    _homeBloc.add(const LoadItemsEvent());
    _diaryBloc.add(const LoadDiaryYearEvent());
    _calendarDayBloc.add(RefreshCalendarDayEvent());
  }
}
