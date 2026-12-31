// Contextual help bubble overlay and info/help icon buttons for hive elements.
// Provides a tap-anywhere-to-dismiss thought-bubble dialog along with reusable
// buttons for general tips, box identification metadata, and beekeeping protocol alerts.

import 'package:flutter/material.dart';

import '../hive_model.dart';

/// Displays a universal thought-bubble contextual help overlay.
/// Tapping anywhere (on the backdrop, outside the card, or on the bubble itself)
/// immediately dismisses the dialog.
Future<void> showHelpBubble(
  BuildContext context, {
  required String message,
  String? title,
  IconData? icon,
  Color accentColor = Colors.amberAccent,
}) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Bezárás',
    barrierColor: Colors.black.withAlpha(140), // Subtle backdrop dimming to focus the bubble
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, anim1, anim2) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Tapping anywhere on the screen immediately dismisses the help overlay.
        onTap: () => Navigator.of(ctx).pop(),
        child: Material(
          color: Colors.transparent,
          child: Center(
            child: GestureDetector(
              // Tapping directly on the bubble card also dismisses it.
              onTap: () => Navigator.of(ctx).pop(),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
                constraints: const BoxConstraints(maxWidth: 390),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Main thought-bubble card.
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A), // Deep slate-blue card background
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: accentColor.withAlpha(220),
                          width: 2.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: accentColor.withAlpha(90),
                            blurRadius: 22,
                            spreadRadius: 3,
                          ),
                          const BoxShadow(
                            color: Colors.black87,
                            blurRadius: 18,
                            offset: Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Header: thought-bubble badge + title + close icon.
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: accentColor.withAlpha(35),
                                  shape: BoxShape.circle,
                                ),
                                child: Text(
                                  '💭',
                                  style: const TextStyle(fontSize: 22),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  title ?? 'Méhész Súgó',
                                  style: TextStyle(
                                    color: accentColor,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.close_rounded,
                                color: Colors.white.withAlpha(150),
                                size: 20,
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),

                          // Help / explanation body text.
                          Text(
                            message,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              height: 1.48,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 16),

                          // Footer hint showing the dialog can be dismissed with any tap.
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Icon(
                                Icons.touch_app_outlined,
                                size: 14,
                                color: Colors.white.withAlpha(140),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Érints bárhová a bezáráshoz',
                                style: TextStyle(
                                  color: Colors.white.withAlpha(140),
                                  fontSize: 11,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    // Thought-bubble tail: three descending circular puffs.
                    Align(
                      alignment: const Alignment(-0.65, 0.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const SizedBox(height: 5),
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: accentColor.withAlpha(200),
                                width: 1.8,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: accentColor.withAlpha(60),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: accentColor.withAlpha(170),
                                width: 1.5,
                              ),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: accentColor.withAlpha(140),
                                width: 1.2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (ctx, anim1, anim2, child) {
      final curved = CurvedAnimation(parent: anim1, curve: Curves.easeOutBack);
      return ScaleTransition(
        scale: Tween<double>(begin: 0.75, end: 1.0).animate(curved),
        child: FadeTransition(
          opacity: anim1,
          child: child,
        ),
      );
    },
  );
}

/// Reusable circular icon button that opens [showHelpBubble] when tapped.
/// Can be embedded in cards, list tiles, or section headers.
class HelpBubbleButton extends StatelessWidget {
  /// Body text shown inside the thought-bubble dialog.
  final String message;

  /// Optional dialog title (defaults to 'Méhész Súgó').
  final String? title;

  /// Accent color for the button border/icon and the resulting help bubble.
  final Color? iconColor;

  /// Icon displayed inside the circular button.
  final IconData icon;

  /// Icon size in logical pixels.
  final double size;

  /// Inner padding around the icon.
  final EdgeInsetsGeometry padding;

  const HelpBubbleButton({
    super.key,
    required this.message,
    this.title,
    this.iconColor,
    this.icon = Icons.help_outline_rounded,
    this.size = 18.0,
    this.padding = const EdgeInsets.all(6.0),
  });

  @override
  Widget build(BuildContext context) {
    final effectiveColor = iconColor ?? Colors.amberAccent;

    return Semantics(
      label: 'Súgó buborék megnyitása',
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => showHelpBubble(
            context,
            message: message,
            title: title,
            accentColor: effectiveColor,
          ),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: effectiveColor.withAlpha(22),
              border: Border.all(
                color: effectiveColor.withAlpha(130),
                width: 1.2,
              ),
            ),
            child: Icon(
              icon,
              color: effectiveColor,
              size: size,
            ),
          ),
        ),
      ),
    );
  }
}

/// Info icon button displaying identification details for a [BoxElement]
/// (name, normalized box size, height equivalent, QR code, NFC code, and database ID).
class BoxInfoButton extends StatelessWidget {
  /// The hive tower element whose metadata should be displayed.
  final BoxElement box;

  /// Icon size in logical pixels.
  final double size;

  /// Inner padding around the icon.
  final EdgeInsetsGeometry padding;

  const BoxInfoButton({
    super.key,
    required this.box,
    this.size = 16.0,
    this.padding = const EdgeInsets.all(5.0),
  });

  @override
  Widget build(BuildContext context) {
    // Format NFC pairing, database ID, and normalized hive standard size for display.
    final nfc = (box.secondaryCode != null && box.secondaryCode!.trim().isNotEmpty)
        ? box.secondaryCode!
        : 'Nincs párosítva';
    final db = box.dbId != null ? '#${box.dbId}' : 'Helyi azonosító';
    final String rawSize = box.size.trim().toLowerCase();
    final String sizeStr = switch (rawSize) {
      'fel_dadant' || 'half_dadant' || 'dadant_fel' || '1/2_dadant' =>
        '1/2 Dadant',
      'dadant' => 'Dadant',
      'hunor' => 'Hunor',
      'nb' || 'nagy_boconadi' => 'NB (Nagy Boconádi)',
      'nb_fel' || 'half_nb' || 'fel_nb' => '1/2 NB',
      'langstroth' || 'lang' => 'Langstroth',
      'lang_shal' || 'half_lang' => '1/2 Langstroth',
      'bottom' => 'Aljdeszka',
      '' => 'Standard',
      _ => box.size.trim().replaceAll('_', ' '),
    };
    final double eq = box.fullBoxEquivalent;
    final String eqLine = eq > 0.0
        ? '\n⚖️ Magassági egyenérték: ${eq == 0.5 ? "0.5 (1/2 fiók)" : "1.0 (teljes fiók)"}'
        : '';

    final infoText =
        '🏷️ Megnevezés: ${box.name}\n'
        '📏 Fiókméret: $sizeStr$eqLine\n'
        '📱 QR azonosító: ${box.code}\n'
        '📡 NFC kód: $nfc\n'
        '🗄️ Adatbázis azonosító: $db';

    return HelpBubbleButton(
      icon: Icons.info_outline_rounded,
      iconColor: Colors.lightBlueAccent,
      title: '${box.name} – Azonosító adatok',
      message: infoText,
      size: size,
      padding: padding,
    );
  }
}

/// Contextual protocol-help button (`?`) shown only for hive components that
/// carry non-trivial, time-critical beekeeping rules (e.g., 3-day varroa tray
/// inspection, daily pollen trap emptying, next-morning bee escape removal, or
/// propolis grid placement).
class BoxHelpButton extends StatelessWidget {
  /// The hive tower element to evaluate for protocol guidance.
  final BoxElement box;

  /// Icon size in logical pixels.
  final double size;

  /// Inner padding around the icon.
  final EdgeInsetsGeometry padding;

  const BoxHelpButton({
    super.key,
    required this.box,
    this.size = 16.0,
    this.padding = const EdgeInsets.all(5.0),
  });

  /// Returns protocol help text if [box] has special beekeeping handling rules,
  /// or `null` when no special warning is needed.
  static String? helpTextFor(BoxElement box) {
    final t = box.type.toLowerCase();
    final n = box.name.toLowerCase();

    if (t == 'bottom' || t == '15' || n.contains('alj')) {
      return 'Betolt atkavizsgáló tálcánál 3 naponta ellenőrizni kell a természetes atkahullást és tisztítani a tálcát! Kihúzva biztosítja az alsó szellőzést.';
    }
    if (t == 'pollen_trap' ||
        t == '11' ||
        n.contains('pollen') ||
        n.contains('virágpor') ||
        n.contains('viragpor')) {
      return 'Bekapcsolt pollengyűjtő tálcáját naponta üríteni kell a virágpor penészedésének elkerülésére! Gyenge családnál vagy főhordásban ne hagyd tartósan bekapcsolva.';
    }
    if (t == 'escapement' ||
        t == '13' ||
        n.contains('szöktet') ||
        n.contains('szoktet')) {
      return 'A méhszöktető másnap reggelre (napkelte + 1 óra) szökteti le a méheket a felette lévő fiókokból – ekkor vedd le a méhtelenített fiókokat!';
    }
    if (isPropolisGridBox(box)) {
      return 'A propoliszhálót a felső keretek tetejére helyezzük (méztér és szirupetetés nélkül, hogy a méhek ne keverjenek bele viaszt). Beépítés után fagyasztva könnyen lepattintható róla a tiszta propolisz.';
    }
    return null;
  }

  /// Convenience predicate indicating whether [box] has an associated help tip.
  static bool hasHelp(BoxElement box) => helpTextFor(box) != null;

  @override
  Widget build(BuildContext context) {
    final msg = helpTextFor(box);
    // Render nothing when this element does not require special protocol instructions.
    if (msg == null) {
      return const SizedBox.shrink();
    }
    return HelpBubbleButton(
      icon: Icons.help_outline_rounded,
      iconColor: Colors.amberAccent,
      title: '${box.name} – Fontos tudnivaló',
      message: msg,
      size: size,
      padding: padding,
    );
  }
}
