/// The editor for a named Place: its name, its point, its area and its hours
/// (issue #55, issue #1074).
///
/// The area is how far from the point the user still counts as being there.
/// A new Place takes 150 m, and the user may set it from 50 m to 2 km.
///
/// The hours are optional: the Place takes them from one of the user's named
/// time windows, or carries hours of its own. Either way they are read on the
/// Place's own clock, which the user names in the Time zone row.
/// A Place that already exists also carries the "Tell me when I arrive"
/// switch (issue #1092). It is the one thing in Jeeves that may ask the phone
/// for the location beyond the screen it is on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/place_dao.dart' show NamedPlaceWithUse;
import '../database/gtd_database.dart';
import '../models/place_area.dart';
import '../models/time_window_hours.dart';
import '../providers/app_settings_provider.dart';
import '../providers/arrival_notification_settings.dart';
import '../providers/arrival_permission_flow.dart';
import '../providers/auth_provider.dart';
import '../providers/database_provider.dart';
import '../providers/location_permission_flow.dart';
import '../providers/location_source_provider.dart';
import '../providers/phone_time_zone_provider.dart';
import '../providers/time_window_provider.dart';
import '../services/location_source.dart';
import 'place_area_slider.dart';
import 'place_point_input.dart';
import 'time_window_editor_sheet.dart';
import 'time_zone_picker_sheet.dart';

/// What the delete confirmation says about what loses the Place.
///
/// An Action carries a Place, and so does a Habit: the delete clears both, so
/// the confirmation names both counts. A Place nothing uses says so.
String placeDeleteConsequence({
  required int actionCount,
  required int habitCount,
}) {
  if (actionCount == 0 && habitCount == 0) {
    return 'No Action or Habit uses it.';
  }
  final parts = <String>[
    if (actionCount > 0)
      '$actionCount ${actionCount == 1 ? 'Action' : 'Actions'}',
    if (habitCount > 0) '$habitCount ${habitCount == 1 ? 'Habit' : 'Habits'}',
  ];
  return '${parts.join(' and ')} will lose it.';
}

/// The value the time window dropdown carries for "make a new window".
///
/// A window id is a UUID, so this never names a real window.
const String _newWindowValue = '__new_window__';

/// Where a Place's hours come from.
enum _PlaceHoursChoice {
  /// The Place has no hours.
  none,

  /// The Place takes the hours of a named time window.
  timeWindow,

  /// The Place carries hours of its own.
  own,
}

/// A named Place the editor saved: its id and the name it was saved under.
typedef SavedPlace = ({String id, String name});

/// Opens the editor for a named Place and answers the Place when it is saved.
///
/// [place] is null for a new Place. The sheet is dismissed without an answer
/// when the user backs out of it.
Future<SavedPlace?> showPlaceEditorSheet(
  BuildContext context, {
  NamedPlaceWithUse? place,
}) {
  return showModalBottomSheet<SavedPlace>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    builder: (_) => PlaceEditorSheet(place: place),
  );
}

/// The editor sheet for a named Place.
class PlaceEditorSheet extends ConsumerStatefulWidget {
  const PlaceEditorSheet({super.key, this.place});

  /// The Place being edited, or null for a new one.
  final NamedPlaceWithUse? place;

  @override
  ConsumerState<PlaceEditorSheet> createState() => _PlaceEditorSheetState();
}

class _PlaceEditorSheetState extends ConsumerState<PlaceEditorSheet>
    with WidgetsBindingObserver {
  late final TextEditingController _name =
      TextEditingController(text: widget.place?.name ?? '');

  GeoPoint? _point;
  /// The radius the Place has, in metres.
  ///
  /// Kept exactly as it is stored: a radius that came from another device is
  /// not rewritten to the step the slider happens to sit at unless the user
  /// moves the slider.
  late int _radiusMeters = widget.place?.area.radiusMeters ??
      PlaceArea.defaultRadiusMeters;
  bool _saving = false;

  /// Whether a delete is already counting, asking or writing.
  ///
  /// The Habit count is read before the confirmation opens, so a second press
  /// can arrive while that read is in flight. Only one delete may run.
  bool _deleting = false;

  /// Where the Place's hours come from.
  _PlaceHoursChoice _hoursChoice = _PlaceHoursChoice.none;

  /// The window the Place takes its hours from, when it takes them from one.
  String? _timeWindowId;

  /// The hours the Place carries of its own.
  TimeWindowHours? _ownHours;

  /// The IANA name of the zone the Place's hours are read on.
  ///
  /// Null means the phone's own zone, until the user names another one.
  String? _timeZone;

  /// Whether the user changed the hours or the zone.
  ///
  /// Only then does Save write the hours: a Place whose hours nobody touched
  /// keeps the ones it has, and no op says otherwise.
  bool _hoursTouched = false;
  /// What the OS says about the location, as of the last reading.
  ///
  /// The switch shows on only when the OS says "always", so the reading is
  /// taken afresh each time the sheet opens: the user may have changed the
  /// phone's settings while Jeeves was closed.
  LocationPermission? _permission;

  /// Whether the user has asked for the arrival switch and the phone did not
  /// give it. The line that says how to allow it is shown then.
  bool _arrivalAskDidNotTake = false;

  /// Whether the phone refused to keep the record of the switched-on Places.
  ///
  /// The line that says so is shown while it is true.
  bool _arrivalWriteFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final place = widget.place;
    if (place != null) {
      _point = (
        latitudeDegrees: place.area.latitudeDegrees,
        longitudeDegrees: place.area.longitudeDegrees,
      );
      final hours = place.hours;
      _timeWindowId = hours.timeWindowId;
      _ownHours = TimeWindowHours.tryParse(hours.ownHoursText);
      _timeZone = hours.timeZone;
      if (hours.timeWindowId != null) {
        _hoursChoice = _PlaceHoursChoice.timeWindow;
      } else if (_ownHours != null) {
        _hoursChoice = _PlaceHoursChoice.own;
      }
    }
    _readPermission();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _name.dispose();
    super.dispose();
  }

  /// Whether Save is on. [windows] is the list of named windows once it has
  /// loaded, null before.
  bool _canSaveWith(List<TimeWindow>? windows) =>
      _name.text.trim().isNotEmpty &&
      _point != null &&
      !_saving &&
      // A window choice needs a window that still exists: one deleted while
      // this editor is open is no answer, whatever id it left behind.
      !(_hoursChoice == _PlaceHoursChoice.timeWindow &&
          (_timeWindowId == null ||
              (windows != null &&
                  !windows.any((window) => window.id == _timeWindowId))));

  /// The zone the Place's hours are read on: the one the user named, or the
  /// phone's own zone until they name another one.
  ///
  /// The phone's zone is read where it is watched — in the build — and read
  /// again when the Place is saved.
  String? _effectiveZone(String? phoneZone) =>
      _hoursChoice == _PlaceHoursChoice.none
          ? null
          : (_timeZone ?? phoneZone);

  /// Takes the Place's hours from [choice].
  void _chooseHours(_PlaceHoursChoice choice) {
    if (choice == _PlaceHoursChoice.own) {
      // "Own hours" is taken only once the hours editor answers: cancelling
      // it keeps what the Place had, so Save never writes a Place with no
      // hours source by accident. Choosing it again edits the hours.
      _openOwnHours();
      return;
    }
    if (choice == _hoursChoice) return;
    setState(() {
      _hoursChoice = choice;
      _hoursTouched = true;
      if (choice == _PlaceHoursChoice.none) {
        _timeWindowId = null;
      }
      _ownHours = null;
    });
  }

  /// Opens the hours editor and keeps the hours it answers.
  Future<void> _openOwnHours() async {
    final hours = await showTimeWindowHoursSheet(context, initial: _ownHours);
    if (hours == null || !mounted) return;
    setState(() {
      _ownHours = hours;
      _timeWindowId = null;
      _hoursChoice = _PlaceHoursChoice.own;
      _hoursTouched = true;
    });
  }

  /// Opens the time window editor and keeps the window it answers.
  Future<void> _makeTimeWindow() async {
    final id = await showTimeWindowEditorSheet(context);
    if (id == null || !mounted) return;
    setState(() {
      _timeWindowId = id;
      _hoursChoice = _PlaceHoursChoice.timeWindow;
      _hoursTouched = true;
    });
  }

  /// Opens the time zone picker and keeps the zone it answers.
  Future<void> _pickTimeZone(String? phoneZone) async {
    final chosen = await showTimeZonePickerSheet(
      context,
      current: _effectiveZone(phoneZone),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _timeZone = chosen;
      _hoursTouched = true;
    });
  }

  /// Whether the arrival switch is on this Place.
  ///
  /// On means both things agree: the user asked for it, and the phone allows
  /// the location at all times. A phone that has taken the permission away
  /// leaves the switch off.
  bool get _arrivalOn {
    final place = widget.place;
    if (place == null) return false;
    if (!_arrivalPlaceIds.contains(place.id)) return false;
    return _permission?.isAlwaysAndPrecise ?? false;
  }

  /// Whether the arrival switch belongs on this Place at all.
  ///
  /// Only a Place that already exists carries it: a new Place is saved
  /// first. And only where the phone has a permission to ask for.
  bool get _canOfferArrival {
    if (widget.place == null) return false;
    return ref.watch(locationSourceProvider).supportsPermissionPrompt;
  }

  /// The ids of the Places whose arrival switch is on, on this device.
  Set<String> get _arrivalPlaceIds =>
      ref.watch(arrivalPlaceIdsProvider).asData?.value ?? const <String>{};

  /// Whether the line that says how to allow the location is shown.
  ///
  /// It is shown when the switch is off and the phone has not allowed the
  /// location: either the user asked and the phone said no, or the phone has
  /// taken the permission away since.
  bool get _showArrivalHint {
    if (!_canOfferArrival || _arrivalOn) return false;
    final place = widget.place!;
    if (_arrivalPlaceIds.contains(place.id)) return true;
    return _arrivalAskDidNotTake;
  }

  /// The line that says how to allow the location, and the phone's own words
  /// in the middle of it.
  ///
  /// Two things can be missing, and the phone's settings say both: the
  /// background permission, and the precise location an arrival needs. A
  /// phone that allows "all the time" but only to the approximate location
  /// is told to choose the precise location — not to allow a permission it
  /// already has.
  ({String lead, String bold, String tail}) get _arrivalHint =>
      _permission == LocationPermission.alwaysApproximate
          ? (
              lead: 'To hear from me on arrival, choose the ',
              bold: 'precise location',
              tail: ' for Jeeves in the phone\'s settings.',
            )
          : (
              lead: 'To hear from me on arrival, allow location ',
              bold: 'All the time',
              tail: ' for Jeeves in the phone\'s settings.',
            );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The user may have allowed the location in the phone's settings and come
    // back: the switch must read it again.
    if (state == AppLifecycleState.resumed) _readPermission();
  }

  /// Reads what the OS says about the location, afresh.
  Future<void> _readPermission() async {
    // The editor may be closed while the OS is asked; reading the provider
    // then would be reading a widget that is gone.
    if (!mounted) return;
    final source = ref.read(locationSourceProvider);
    final permission = await source.permission();
    if (!mounted) return;
    setState(() => _permission = permission);
    // The Places list reads the same answer through a cached provider.
    ref.invalidate(locationPermissionProvider);
  }

  /// The user moved the arrival switch.
  Future<void> _onArrivalChanged(bool on) async {
    final place = widget.place;
    if (place == null) return;
    if (!on) {
      // The user turned it off: the Place stays, the switch goes.
      final kept = await _writeArrivalRecord(
        () => ref.read(arrivalPlaceIdsProvider.notifier).turnOff(place.id),
      );
      if (!mounted) return;
      if (kept) setState(() => _arrivalAskDidNotTake = false);
      return;
    }
    // The user turned it on: the phone is asked, behind the explanation.
    await _turnArrivalOn(place.id);
    // The editor may have closed while the phone was answering.
    if (!mounted) return;
    await _readPermission();
  }

  /// Asks the phone for the location and turns the switch on.
  ///
  /// A phone that refuses leaves the switch off, and the line that says how
  /// to allow the location. A phone that allows the location but will not
  /// keep the record leaves the switch off too, and the line that says the
  /// change did not take.
  Future<void> _turnArrivalOn(String placeId) async {
    bool turnedOn;
    try {
      turnedOn = await turnOnArrivalNotification(context, ref, placeId);
    } on ArrivalPreferenceWriteFailed {
      if (!mounted) return;
      setState(() {
        _arrivalWriteFailed = true;
        _arrivalAskDidNotTake = false;
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _arrivalWriteFailed = false;
      _arrivalAskDidNotTake = !turnedOn;
    });
  }

  /// Writes the record of the switched-on Places, and says so when the phone
  /// refuses it.
  ///
  /// A phone that would not keep the record must not show the switch as if
  /// it had: the record is put back, and the line says the change did not
  /// take.
  Future<bool> _writeArrivalRecord(Future<void> Function() write) async {
    try {
      await write();
      if (!mounted) return true;
      setState(() => _arrivalWriteFailed = false);
      return true;
    } on ArrivalPreferenceWriteFailed {
      if (!mounted) return false;
      setState(() => _arrivalWriteFailed = true);
      return false;
    }
  }

  /// Opens the app's own settings page, where the phone allows the location
  /// at all times.
  Future<void> _openAppSettings() async {
    await ref.read(appSettingsOpenerProvider).openSettings();
  }

  Future<void> _save() async {
    // Save and Delete each answer the editor. While one owns that answer the
    // other must not write or put a route above the editor for it to pop.
    if (_saving || _deleting) return;
    final point = _point;
    // The name this save writes, and answers with. Read before the first
    // await: a name typed while the write is in flight must not change what
    // was saved, nor what the caller is told was saved.
    final name = _name.text.trim();
    if (point == null || name.isEmpty) return;
    setState(() => _saving = true);
    try {
      // Read before the first await: this widget does not survive the write.
      final source = ref.read(locationSourceProvider);
      final db = ref.read(databaseProvider);
      final userId = ref.read(currentUserIdProvider);
      final place = widget.place;
      // The hours this save writes, read before the first await too: the sheet
      // may be dismissed while the Place is written, and the hours still land.
      final hoursTouched = _hoursTouched;
      final hoursChoice = _hoursChoice;
      final timeWindowId = _timeWindowId;
      final ownHours = _ownHours;
      final chosenZone = _timeZone;
      final phoneZoneFuture = hoursTouched &&
              hoursChoice != _PlaceHoursChoice.none &&
              chosenZone == null
          ? ref.read(phoneTimeZoneNameProvider.future)
          : null;
      // A window that went missing since Save was enabled is refused before
      // anything is written: a new Place must not be created and then lose the
      // hours the user chose, and the editor stays open for another choice.
      if (hoursTouched &&
          hoursChoice == _PlaceHoursChoice.timeWindow &&
          timeWindowId != null) {
        final windowStillThere = await db.timeWindowDao.timeWindowExists(
          timeWindowId,
        );
        if (!windowStillThere) {
          if (mounted) {
            setState(() => _timeWindowId = null);
          }
          return;
        }
      }
      String? placeId;
      var saved = false;
      if (place == null) {
        placeId = await db.placeDao.createNamedPlace(
          name: name,
          latitudeDegrees: point.latitudeDegrees,
          longitudeDegrees: point.longitudeDegrees,
          radiusMeters: _radiusMeters,
          userId: userId,
        );
        saved = placeId != null;
      } else {
        placeId = place.id;
        saved = await db.placeDao.updateNamedPlace(
          placeId: place.id,
          name: name,
          latitudeDegrees: point.latitudeDegrees,
          longitudeDegrees: point.longitudeDegrees,
          radiusMeters: _radiusMeters,
        );
      }
      if (placeId == null) return;
      // The hours travel in one write: the window, the hours of the Place's
      // own and the zone they are read on. A Place whose hours nobody touched
      // is not written at all. The write finishes whether or not the sheet is
      // still open.
      if (hoursTouched) {
        String? zone = chosenZone;
        if (hoursChoice == _PlaceHoursChoice.none) {
          zone = null;
        } else if (zone == null && phoneZoneFuture != null) {
          // A phone whose zone cannot be read keeps the phone's clock (null).
          try {
            zone = await phoneZoneFuture;
          } catch (_) {
            zone = null;
          }
        }
        await db.placeDao.setPlaceHours(
          placeId: placeId,
          timeWindowId:
              hoursChoice == _PlaceHoursChoice.timeWindow ? timeWindowId : null,
          hours: hoursChoice == _PlaceHoursChoice.own ? ownHours : null,
          timeZone: zone,
        );
      }
      if (!mounted) return;
      // The first saved Place is the first time Jeeves may ask for the
      // location while using — the only time outside "Use where I am"; the
      // arrival switch asks for "all the time" instead. The ask happens before
      // the sheet closes, so its own dialog has a live context. A Place that
      // was not written is no Place saved, so it asks nothing.
      if (saved) {
        await askForLocationAfterFirstSave(context, source);
      }
      if (!mounted) return;
      Navigator.pop(context, (id: placeId, name: name));
    } finally {
      // A failed or refused write must not leave Save owning the editor:
      // Delete and a later Save have to work while the sheet stays open.
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final place = widget.place;
    if (place == null || _saving || _deleting) return;
    _deleting = true;
    try {
      // Read before the first await: the sheet may be dismissed while the
      // count is in flight, and the database must outlive it.
      final db = ref.read(databaseProvider);
      final habitCount = await db.placeDao.countHabitsUsingPlace(place.id);
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final consequence = placeDeleteConsequence(
            actionCount: place.useCount,
            habitCount: habitCount,
          );
          return AlertDialog(
            title: Text('Delete ${place.name}?'),
            content: Text('$consequence This cannot be undone.'),
            actions: [
              TextButton(
                key: const Key('place_editor_delete_cancel'),
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Keep'),
              ),
              FilledButton(
                key: const Key('place_editor_delete_confirm'),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Delete'),
              ),
            ],
          );
        },
      );
      if (confirmed != true || !mounted) return;
      // Read before the first await: the sheet may be dismissed while the
      // delete is in flight, and the notifier must outlive it.
      final arrivalIds = ref.read(arrivalPlaceIdsProvider.notifier);
      await db.placeDao.deletePlace(place.id);
      // The Place is gone: its id must not come back with the next write. A
      // phone that would not keep the record is said in the log; the editor
      // closes all the same, because the Place it edits is gone.
      try {
        await arrivalIds.forget(place.id);
      } on ArrivalPreferenceWriteFailed catch (error) {
        debugPrint('The arrival record still names the deleted Place: $error');
      }
      if (!mounted) return;
      // A deleted Place is not a saved Place: the editor answers nothing.
      Navigator.pop(context);
    } finally {
      _deleting = false;
    }
  }

  /// The dropdown of the user's named time windows.
  Widget _windowPicker(List<TimeWindow> windows) {
    // A window that is not in the list — deleted on another device — is not
    // chosen: the dropdown shows its hint rather than a value it does not
    // have.
    final chosen = windows.any((window) => window.id == _timeWindowId)
        ? _timeWindowId
        : null;
    return DropdownButton<String>(
      key: const Key('place_hours_window_picker'),
      isExpanded: true,
      value: chosen,
      hint: const Text('Choose a window'),
      items: [
        for (final window in windows)
          DropdownMenuItem(value: window.id, child: Text(window.name)),
        const DropdownMenuItem(
          value: _newWindowValue,
          child: Text('New window…'),
        ),
      ],
      onChanged: (value) {
        if (value == null) return;
        if (value == _newWindowValue) {
          _makeTimeWindow();
          return;
        }
        setState(() {
          _timeWindowId = value;
          _hoursTouched = true;
        });
      },
    );
  }

  /// The row that names the zone the Place's hours are read on.
  Widget _timeZoneRow(String? phoneZone) {
    final zone = _effectiveZone(phoneZone);
    return InkWell(
      key: const Key('place_hours_zone_row'),
      onTap: () => _pickTimeZone(phoneZone),
      child: Row(
        children: [
          const Text('Time zone', style: TextStyle(color: Color(0xFF374151))),
          Expanded(
            child: Text(
              zone ?? 'Phone\'s clock',
              key: const Key('place_hours_zone_value'),
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
            ),
          ),
          const Icon(Icons.chevron_right, size: 18, color: Color(0xFF9CA3AF)),
        ],
      ),
    );
  }

  /// The Hours section: where the Place's hours come from, and the clock
  /// they are read on.
  Widget _hoursSection(List<TimeWindow> windows, String? phoneZone) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Hours',
          style: TextStyle(
            fontWeight: FontWeight.w500,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            ChoiceChip(
              key: const Key('place_hours_choice_none'),
              label: const Text('No hours'),
              selected: _hoursChoice == _PlaceHoursChoice.none,
              onSelected: (_) => _chooseHours(_PlaceHoursChoice.none),
            ),
            ChoiceChip(
              key: const Key('place_hours_choice_window'),
              label: const Text('Time window'),
              selected: _hoursChoice == _PlaceHoursChoice.timeWindow,
              onSelected: (_) => _chooseHours(_PlaceHoursChoice.timeWindow),
            ),
            ChoiceChip(
              key: const Key('place_hours_choice_own'),
              label: const Text('Own hours'),
              selected: _hoursChoice == _PlaceHoursChoice.own,
              onSelected: (_) => _chooseHours(_PlaceHoursChoice.own),
            ),
          ],
        ),
        if (_hoursChoice == _PlaceHoursChoice.timeWindow) ...[
          const SizedBox(height: 12),
          _windowPicker(windows),
        ],
        if (_hoursChoice == _PlaceHoursChoice.own) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  _ownHours?.describe() ?? 'No hours set',
                  key: const Key('place_hours_own_label'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF9CA3AF),
                  ),
                ),
              ),
              TextButton(
                key: const Key('place_hours_own_button'),
                onPressed: _openOwnHours,
                child: Text(_ownHours == null ? 'Set hours' : 'Change hours'),
              ),
            ],
          ),
        ],
        if (_hoursChoice != _PlaceHoursChoice.none) ...[
          const SizedBox(height: 12),
          _timeZoneRow(phoneZone),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.place == null;
    final loadedWindows = ref.watch(timeWindowsProvider).value;
    final windows = loadedWindows ?? const <TimeWindow>[];
    final phoneZone = ref.watch(phoneTimeZoneNameProvider).value;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          left: 24,
          right: 24,
          top: 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isNew ? 'New place' : 'Place',
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('place_editor_name'),
                controller: _name,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Name',
                  hintText: 'Home',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              PlacePointInput(
                key: const Key('place_editor_point'),
                initialPoint: _point,
                onChanged: (point) => setState(() => _point = point),
              ),
              if (_point == null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Set a point to save this place.',
                    key: const Key('place_editor_no_point'),
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFF6B7280)),
                  ),
                ),
              const SizedBox(height: 16),
              PlaceAreaSlider(
                radiusMeters: _radiusMeters,
                onChanged: (meters) =>
                    setState(() => _radiusMeters = meters),
              ),
              const SizedBox(height: 16),
              _hoursSection(windows, phoneZone),
              const SizedBox(height: 8),
              if (_canOfferArrival) ...[
                SwitchListTile(
                  key: const Key('place_arrival_switch'),
                  value: _arrivalOn,
                  onChanged: _onArrivalChanged,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Tell me when I arrive'),
                ),
                if (_arrivalWriteFailed) ...[
                  const SizedBox(height: 8),
                  Text(
                    'The phone would not keep this, sir. Try again.',
                    key: const Key('place_arrival_write_failed'),
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFF6B7280)),
                  ),
                ],
                if (_showArrivalHint) ...[
                  const SizedBox(height: 8),
                  Text.rich(
                    TextSpan(
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF6B7280),
                      ),
                      children: [
                        TextSpan(text: _arrivalHint.lead),
                        TextSpan(
                          text: _arrivalHint.bold,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        TextSpan(text: _arrivalHint.tail),
                      ],
                    ),
                    key: const Key('place_arrival_settings_line'),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('place_arrival_open_settings'),
                      onPressed: _openAppSettings,
                      child: const Text('Open settings'),
                    ),
                  ),
                ],
              ],
              Row(
                // The Delete button gives up its room before the Save does:
                // on a narrow phone its label shortens rather than the row
                // overflowing.
                mainAxisAlignment:
                    isNew ? MainAxisAlignment.end : MainAxisAlignment.spaceBetween,
                children: [
                  if (!isNew)
                    Flexible(
                      child: TextButton(
                        key: const Key('place_editor_delete'),
                        onPressed: _delete,
                        child: const Text(
                          'Delete place',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  FilledButton(
                    key: const Key('place_editor_save'),
                    onPressed: _canSaveWith(loadedWindows) ? _save : null,
                    child: const Text('Save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
