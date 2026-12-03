import 'package:flutter/material.dart';
import 'package:opennutritracker/core/domain/entity/config_entity.dart';
import 'package:opennutritracker/core/domain/usecase/add_config_usecase.dart';
import 'package:opennutritracker/core/domain/usecase/get_config_usecase.dart';
import 'package:opennutritracker/core/utils/fdc_api_key_storage.dart';
import 'package:opennutritracker/core/utils/locator.dart';
import 'package:opennutritracker/features/add_meal/data/data_sources/fdc_data_source.dart';
import 'package:opennutritracker/features/add_meal/data/dto/fdc/fdc_const.dart';
import 'package:opennutritracker/core/utils/off_const.dart';
import 'package:opennutritracker/features/add_meal/data/dto/sp/sp_const.dart';
import 'package:opennutritracker/generated/l10n.dart';
import 'package:opennutritracker/core/utils/safe_url_launcher.dart';
import 'package:url_launcher/url_launcher.dart';

/// Settings → Food databases: lets the user pick which food databases the
/// search screens draw from. State is persisted on
/// [ConfigEntity.foodSourceToggles]; a source not present in the map
/// defaults to enabled, so users who never visit this screen search every
/// database. Open Food Facts powers the product and barcode search and is
/// shown as a fixed, always-on entry.
class FoodSourcesScreen extends StatefulWidget {
  const FoodSourcesScreen({super.key});

  @override
  State<FoodSourcesScreen> createState() => _FoodSourcesScreenState();
}

class _FoodSourcesScreenState extends State<FoodSourcesScreen> {
  Map<String, bool> _toggles = <String, bool>{};
  bool _loading = true;
  bool _hasFdcKey = false;

  @override
  void initState() {
    super.initState();
    _loadToggles();
  }

  Future<void> _loadToggles() async {
    final config = await locator<GetConfigUsecase>().getConfig();
    final hasFdcKey = await locator<FdcApiKeyStorage>().hasKey();
    if (!mounted) return;
    setState(() {
      _toggles = Map<String, bool>.from(config.foodSourceToggles);
      _hasFdcKey = hasFdcKey;
      _loading = false;
    });
  }

  /// Asks for the user's FoodData Central key, checks it with one small
  /// search, and stores it on the device. A key USDA rejects is not kept.
  Future<void> _editFdcKey() async {
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(s.foodSourcesFdcKeyLabel),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s.foodSourcesFdcKeyDialogText),
            const SizedBox(height: 12),
            Semantics(
              identifier: 'food-sources-fdc-key-input',
              child: TextField(
                controller: controller,
                autofocus: true,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(hintText: s.foodSourcesFdcKeyHint),
              ),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Semantics(
                identifier: 'food-sources-fdc-key-get',
                child: TextButton(
                  onPressed: () => _openSourceInfo(FDCConst.fdcApiKeySignupUrl),
                  child: Text(s.foodSourcesFdcKeyGetKeyLabel),
                ),
              ),
            ),
          ],
        ),
        actions: [
          if (_hasFdcKey)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(''),
              child: Text(s.foodSourcesFdcKeyRemoveLabel),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(s.dialogCancelLabel),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(s.buttonSaveLabel),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null) return;

    final storage = locator<FdcApiKeyStorage>();
    if (result.isEmpty) {
      await storage.clear();
      if (!mounted) return;
      setState(() => _hasFdcKey = false);
      messenger.showSnackBar(
        SnackBar(content: Text(s.foodSourcesFdcKeyRemoved)),
      );
      return;
    }

    String message;
    try {
      await locator<FdcDataSource>().search(
        'apple',
        apiKey: result,
        dataTypes: const ['Foundation'],
      );
      await storage.write(result);
      message = s.foodSourcesFdcKeySaved;
    } on FdcApiException catch (error) {
      if (error.isKeyRejected) {
        messenger.showSnackBar(
          SnackBar(content: Text(s.foodSourcesFdcKeyRejected)),
        );
        return;
      }
      await storage.write(result);
      message = s.foodSourcesFdcKeySavedUnchecked;
    } catch (_) {
      await storage.write(result);
      message = s.foodSourcesFdcKeySavedUnchecked;
    }
    if (!mounted) return;
    setState(() => _hasFdcKey = true);
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggle(String sourceCode, bool enabled) async {
    setState(() => _toggles[sourceCode] = enabled);
    await locator<AddConfigUsecase>().setConfigFoodSourceToggles(_toggles);
  }

  /// Opens the database's public website in the in-app browser (Custom
  /// Tabs / SFSafariViewController) so the user stays inside the app.
  Future<void> _openSourceInfo(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    final errorText = S.of(context).errorOpeningBrowser;
    if (await tryLaunchExternalUrl(url, mode: LaunchMode.inAppBrowserView)) {
      return;
    }
    messenger.showSnackBar(SnackBar(content: Text(errorText)));
  }

  Widget _infoButton(String url) => IconButton(
        icon: const Icon(Icons.info_outline_rounded),
        onPressed: () => _openSourceInfo(url),
      );

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(s.settingsFoodSourcesLabel)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16.0, vertical: 8.0),
                  child: Text(
                    s.foodSourcesHelpText,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                SwitchListTile(
                  secondary: _infoButton(OFFConst.offWebsiteUrl),
                  title: const Text(OFFConst.offSourceName),
                  subtitle: Text(s.foodSourcesAlwaysEnabledLabel),
                  value: true,
                  onChanged: null,
                ),
                Semantics(
                  identifier: 'food-sources-fdc-key',
                  child: ListTile(
                    leading: const Icon(Icons.key_outlined),
                    title: Text(s.foodSourcesFdcKeyLabel),
                    subtitle: Text(
                      _hasFdcKey
                          ? s.foodSourcesFdcKeySetLabel
                          : s.foodSourcesFdcKeyNotSetLabel,
                    ),
                    onTap: _editFdcKey,
                  ),
                ),
                for (final sourceCode in SPConst.settingsSelectableFoodSources)
                  SwitchListTile(
                    secondary: _infoButton(
                      SPConst.foodSourceWebsites[sourceCode]!,
                    ),
                    title: Text(
                      SPConst.foodSourceDisplayNames[sourceCode] ?? sourceCode,
                    ),
                    value: _toggles[sourceCode] ?? true,
                    onChanged: (value) => _toggle(sourceCode, value),
                  ),
              ],
            ),
    );
  }
}
