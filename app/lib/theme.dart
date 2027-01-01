import 'package:flutter/material.dart';

// Material's own corners are far rounder than docs/DESIGN.md § Roundedness
// allows (a full pill on every button, 28px on dialogs and sheets), so each
// component the app uses gets its shape here.
const _buttonShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(2)),
);
const _chipShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(4)),
);
const _surfaceShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(6)),
);

/// The app's theme, shared by the router's app and by the blocking screen the
/// startup gate shows in its place.
final ThemeData jeevesTheme = ThemeData(
  colorSchemeSeed: const Color(0xFF2667B7),
  useMaterial3: true,
  fontFamily: 'Manrope',
  scaffoldBackgroundColor: Colors.white,
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(shape: _buttonShape),
  ),
  elevatedButtonTheme: ElevatedButtonThemeData(
    style: ElevatedButton.styleFrom(shape: _buttonShape),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(shape: _buttonShape),
  ),
  textButtonTheme: TextButtonThemeData(
    style: TextButton.styleFrom(shape: _buttonShape),
  ),
  iconButtonTheme: IconButtonThemeData(
    style: IconButton.styleFrom(shape: _buttonShape),
  ),
  floatingActionButtonTheme: const FloatingActionButtonThemeData(
    shape: _buttonShape,
  ),
  segmentedButtonTheme: SegmentedButtonThemeData(
    style: SegmentedButton.styleFrom(shape: _chipShape),
  ),
  chipTheme: const ChipThemeData(shape: _chipShape),
  cardTheme: const CardThemeData(shape: _surfaceShape),
  dialogTheme: const DialogThemeData(shape: _surfaceShape),
  popupMenuTheme: const PopupMenuThemeData(shape: _surfaceShape),
  bottomSheetTheme: const BottomSheetThemeData(
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(6)),
    ),
  ),
  drawerTheme: const DrawerThemeData(
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadiusDirectional.horizontal(end: Radius.circular(6)),
    ),
    endShape: RoundedRectangleBorder(
      borderRadius:
          BorderRadiusDirectional.horizontal(start: Radius.circular(6)),
    ),
  ),
  datePickerTheme: const DatePickerThemeData(
    shape: _surfaceShape,
    yearShape: WidgetStatePropertyAll<OutlinedBorder>(_chipShape),
  ),
  timePickerTheme: const TimePickerThemeData(
    shape: _surfaceShape,
    hourMinuteShape: _chipShape,
    dayPeriodShape: _chipShape,
  ),
);
