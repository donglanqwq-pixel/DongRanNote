import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/text_fonts.dart';

/// Shared shape for rectangular application surfaces and actions. Functional
/// circles (colour wheels, brush previews and icon controls) are not changed.
const noteCornerRadius = 8.0;
const noteSurfaceShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(noteCornerRadius)),
);

/// UI colours only. Imported page images/PDFs and existing ink are not recoloured.
const defaultThemeSeed = Color(0xff59545e);

class NoteAccentTheme extends ThemeExtension<NoteAccentTheme> {
  const NoteAccentTheme({this.accent});

  final Color? accent;

  @override
  NoteAccentTheme copyWith({Color? accent}) =>
      NoteAccentTheme(accent: accent ?? this.accent);

  @override
  NoteAccentTheme lerp(ThemeExtension<NoteAccentTheme>? other, double t) =>
      other is NoteAccentTheme
      ? NoteAccentTheme(accent: Color.lerp(accent, other.accent, t))
      : this;
}

bool isForbiddenThemeGreen(Color color) {
  final hsl = HSLColor.fromColor(color);
  return hsl.saturation >= 0.10 && hsl.hue >= 65 && hsl.hue <= 180;
}

/// Defensively load preferences/backups; never let an invalid or green seed leak
/// into the UI. The preference is a six-digit RGB string or opaque ARGB integer.
Color parseThemeSeed(Object? input) {
  Color? color;
  if (input is int && input >= 0 && input <= 0xffffffff) {
    color = Color(input | 0xff000000);
  } else if (input is String && RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(input)) {
    color = Color(
      int.parse(input.replaceFirst('#', ''), radix: 16) | 0xff000000,
    );
  }
  return color == null || isForbiddenThemeGreen(color)
      ? defaultThemeSeed
      : color;
}

Color _tone(Color seed, double lightness, {double saturationScale = 1}) {
  final hsl = HSLColor.fromColor(seed);
  final saturation = hsl.saturation < 0.14
      ? 0.0
      : (hsl.saturation * saturationScale).clamp(0.0, 0.65).toDouble();
  return HSLColor.fromAHSL(1, hsl.hue, saturation, lightness).toColor();
}

Color _contrast(Color background) => background.computeLuminance() > 0.179
    ? const Color(0xff000000)
    : const Color(0xffffffff);

Color noteSurfaceColor(Brightness brightness) => brightness == Brightness.dark
    ? const Color(0xff17181c)
    : const Color(0xfffbfaf6);

// A transparent AppBar has no useful luminance of its own. Set only the
// status bar; navigation bar contrast stays under Android's control.
SystemUiOverlayStyle? _statusBarStyle(Brightness background) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: background == Brightness.dark
        ? Brightness.light
        : Brightness.dark,
  );
}

Widget noteStatusBar(Brightness background, Widget child) {
  final style = _statusBarStyle(background);
  return style == null
      ? child
      : AnnotatedRegion<SystemUiOverlayStyle>(value: style, child: child);
}

ThemeData buildNoteTheme(Brightness brightness, {Object? seed}) {
  final selected = parseThemeSeed(seed);
  final dark = brightness == Brightness.dark;
  final primary = _tone(selected, dark ? 0.78 : 0.35);
  final secondary = _tone(selected, dark ? 0.72 : 0.40, saturationScale: 0.45);
  final container = _tone(selected, dark ? 0.25 : 0.91, saturationScale: 0.32);
  final secondaryContainer = _tone(
    selected,
    dark ? 0.22 : 0.93,
    saturationScale: 0.18,
  );
  final surface = noteSurfaceColor(brightness);
  final text = dark ? const Color(0xffe8e8ec) : const Color(0xff2a2b31);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: selected,
        brightness: brightness,
      ).copyWith(
        primary: primary,
        onPrimary: _contrast(primary),
        primaryContainer: container,
        onPrimaryContainer: _contrast(container),
        primaryFixed: _tone(selected, 0.90),
        primaryFixedDim: _tone(selected, 0.80),
        onPrimaryFixed: const Color(0xff19181b),
        onPrimaryFixedVariant: const Color(0xff343136),
        secondary: secondary,
        onSecondary: _contrast(secondary),
        secondaryContainer: secondaryContainer,
        onSecondaryContainer: _contrast(secondaryContainer),
        secondaryFixed: _tone(selected, 0.90, saturationScale: 0.45),
        secondaryFixedDim: _tone(selected, 0.80, saturationScale: 0.45),
        onSecondaryFixed: const Color(0xff19181b),
        onSecondaryFixedVariant: const Color(0xff343136),
        tertiary: secondary,
        onTertiary: _contrast(secondary),
        tertiaryContainer: secondaryContainer,
        onTertiaryContainer: _contrast(secondaryContainer),
        tertiaryFixed: _tone(selected, 0.90, saturationScale: 0.45),
        tertiaryFixedDim: _tone(selected, 0.80, saturationScale: 0.45),
        onTertiaryFixed: const Color(0xff19181b),
        onTertiaryFixedVariant: const Color(0xff343136),
        surface: surface,
        onSurface: text,
        onSurfaceVariant: dark
            ? const Color(0xffc7c3ca)
            : const Color(0xff5b5660),
        surfaceDim: dark ? const Color(0xff141316) : const Color(0xffdedbd6),
        surfaceBright: dark ? const Color(0xff3c393f) : const Color(0xfffffdfa),
        surfaceContainerLowest: dark ? const Color(0xff111013) : Colors.white,
        surfaceContainerLow: dark
            ? const Color(0xff201e23)
            : const Color(0xfff2efeb),
        surfaceContainer: dark
            ? const Color(0xff252329)
            : const Color(0xffeeebe7),
        surfaceContainerHigh: dark
            ? const Color(0xff2e2b32)
            : const Color(0xffe8e4e0),
        surfaceContainerHighest: dark
            ? const Color(0xff39353d)
            : const Color(0xffe2dedb),
        surfaceTint: primary,
        outline: dark ? const Color(0xff96909c) : const Color(0xff77717c),
        outlineVariant: dark
            ? const Color(0xff49454e)
            : const Color(0xffd0cad3),
        inverseSurface: dark
            ? const Color(0xffece9ee)
            : const Color(0xff302d34),
        onInverseSurface: dark
            ? const Color(0xff302d34)
            : const Color(0xffece9ee),
        inversePrimary: _tone(selected, dark ? 0.35 : 0.78),
      );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: noteFontFamily('sans-serif'),
    colorScheme: scheme,
    extensions: [
      NoteAccentTheme(
        accent: HSLColor.fromColor(selected).saturation >= 0.14
            ? primary
            : null,
      ),
    ],
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (_) => const Icon(LucideIcons.arrowLeft),
      closeButtonIconBuilder: (_) => const Icon(LucideIcons.x),
      drawerButtonIconBuilder: (_) => const Icon(LucideIcons.menu),
      endDrawerButtonIconBuilder: (_) => const Icon(LucideIcons.menu),
    ),
    scaffoldBackgroundColor: surface,
    appBarTheme: AppBarTheme(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      systemOverlayStyle: _statusBarStyle(brightness),
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: noteSurfaceShape,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return scheme.onSurface.withValues(alpha: .38);
        }
        return states.contains(WidgetState.selected)
            ? scheme.onPrimary
            : scheme.onSurface.withValues(alpha: .72);
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return states.contains(WidgetState.disabled)
              ? scheme.primary.withValues(alpha: .4)
              : scheme.primary;
        }
        return scheme.onSurface.withValues(alpha: .14);
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Colors.transparent
            : scheme.onSurface.withValues(alpha: .18),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: .55),
      thickness: 0.75,
      space: 16,
    ),
    // Shape-only overrides preserve Material's accessible tap targets,
    // padding, disabled states and focus/hover feedback.
    filledButtonTheme: const FilledButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(noteSurfaceShape)),
    ),
    elevatedButtonTheme: const ElevatedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(noteSurfaceShape)),
    ),
    outlinedButtonTheme: const OutlinedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(noteSurfaceShape)),
    ),
    textButtonTheme: const TextButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(noteSurfaceShape)),
    ),
    dialogTheme: const DialogThemeData(shape: noteSurfaceShape),
    bottomSheetTheme: const BottomSheetThemeData(shape: noteSurfaceShape),
    popupMenuTheme: const PopupMenuThemeData(shape: noteSurfaceShape),
    menuTheme: const MenuThemeData(
      style: MenuStyle(shape: WidgetStatePropertyAll(noteSurfaceShape)),
    ),
    chipTheme: const ChipThemeData(shape: noteSurfaceShape),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 400),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.fuchsia: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
  );
}
