// Header and critical-alert builder part for HiveDetailSheet.
// Renders the hive title, status badge wrap, metadata lines, unified task/status
// summary, collapsible queen and feeder overviews, and quarantine/spanifer banners.

part of 'hive_detail_sheet.dart';

/// Header and alert section builder extension on [_HiveDetailSheetState].
extension _HiveDetailHeaderPart on _HiveDetailSheetState {
  /// Builds the top header, status badges, telemetry/metadata summary, unified
  /// task/status card, queen card, feeder overview, and structural/quarantine alerts.
  List<Widget> _buildHeaderAndAlerts(
    BuildContext context,
    HiveRepository repository,
    BoxElement? bottomBroodBox,
  ) {
    return <Widget>[
    // Top title row with hive name and wrap of compact status badges.
    Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    sanitizeHiveDisplayName(widget.hive.name),
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  // Relapse vs. freshly strengthened colony badges.
                  if (widget.hive.isRelapsedAfterStrengthening)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFDC2626).withAlpha(70),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.amberAccent,
                          width: 1.5,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.priority_high_rounded,
                            size: 14,
                            color: Colors.amberAccent,
                          ),
                          SizedBox(width: 3),
                          Text(
                            'Visszaesett!',
                            style: TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (widget.hive.isFreshlyStrengthened)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.lightGreen.withAlpha(40),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.lightGreenAccent.withAlpha(160),
                          width: 1.1,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.group_add_rounded,
                            size: 12,
                            color: Colors.lightGreenAccent,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Felerősített',
                            style: TextStyle(
                              color: Colors.lightGreenAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Queen-introduction quiet lock badge.
                  if (widget.hive.isLocked)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amber.withAlpha(50),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.amberAccent,
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.lock,
                            size: 12,
                            color: Colors.amberAccent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Zárolva: ${widget.hive.lockedDaysRemaining} nap',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Active queen replacement workflow badge.
                  if (widget.hive.isQueenReplacementActive)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.red.withAlpha(50),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.redAccent,
                          width: 1.2,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.female,
                            size: 14,
                            color: Colors.redAccent,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Anyacsere',
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Active bee-escapement board indicator.
                  if (repository.hasActiveEscapement(widget.hive))
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.red.withAlpha(45),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.redAccent,
                          width: 1.3,
                        ),
                      ),
                      child: const Icon(
                        Icons.filter_alt,
                        size: 15,
                        color: Colors.redAccent,
                      ),
                    ),
                  // Multi-story tower badge (highlights orange when strap/spanifer is required).
                  if (widget.hive.hasExtraBoxes)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: widget.hive.requiresSpanifer
                            ? Colors.orange.withAlpha(45)
                            : Colors.amber.withAlpha(35),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: widget.hive.requiresSpanifer
                              ? Colors.orangeAccent
                              : Colors.amberAccent.withAlpha(180),
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          HiveTowerIcon(
                            size: 13,
                            color: widget.hive.requiresSpanifer
                                ? Colors.orangeAccent
                                : Colors.amberAccent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            widget.hive.fullBoxEquivalentCount > 1.0 + 1e-6
                                ? 'Torony (${widget.hive.formattedBoxEquivalent}/4)'
                                : 'Felépítmény',
                            style: TextStyle(
                              color: widget.hive.requiresSpanifer
                                  ? Colors.orangeAccent
                                  : Colors.amberAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Feeder syrup status mini badge and colony function badge.
                  if (widget.hive.hasFeeder)
                    _buildSyrupStatusBadge(
                      widget.hive.feederStatus,
                      isMini: true,
                    ),
                  _buildFamilyFunctionBadge(widget.hive),
                  // Pastoral migration selection badge ("Vándor").
                  if (widget.hive.isSelectedForMigration)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.lightBlue.withAlpha(42),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: Colors.lightBlueAccent,
                          width: 1.1,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.local_shipping_rounded,
                            size: 13,
                            color: Colors.lightBlueAccent,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Vándor',
                            style: TextStyle(
                              color: Colors.lightBlueAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  // Offline sync queue indicator.
                  if (repository.isHivePendingSync(widget.hive.id))
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.cyan.withAlpha(40),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.cyanAccent,
                          width: 1.2,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sync_rounded,
                            size: 13,
                            color: Colors.cyanAccent,
                          ),
                          SizedBox(width: 4),
                          Text(
                            'Szinkronra vár',
                            style: TextStyle(
                              color: Colors.cyanAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              // Hive ID, entrance compass heading, cumulative syrup, and monitor link.
              const SizedBox(height: 4),
              Text(
                'Család ID: ${widget.hive.id} • 🧭 Kijáró: ${widget.hive.entranceHeadingText}',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Kapott szirup: ${widget.hive.syrupLiters.toStringAsFixed(1)} L',
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 11.5,
                ),
              ),
              if (widget.hive.serverConnection.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  'Kaptármonitor: ${widget.hive.serverConnection}',
                  style: const TextStyle(
                    color: Colors.tealAccent,
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          ),
        ),

      ],
    ),
    const Divider(color: Colors.white24, height: 24),

    // Prominent warning banner if a previously strengthened colony relapsed.
    if (widget.hive.isRelapsedAfterStrengthening) ...[
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFF7F1D1D).withAlpha(150),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: Colors.amberAccent,
            width: 2,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: const Color(0xFFDC2626),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.amberAccent,
                  width: 1.5,
                ),
              ),
              child: const Icon(
                Icons.priority_high_rounded,
                color: Colors.white,
                size: 22,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.hive.strengtheningCount > 1
                        ? '❗ ISMÉTELT LEGYENGÜLÉS (${widget.hive.strengtheningCount}× erősítés után)!'
                        : '❗ FELERŐSÍTÉS UTÁN ISMÉT LEGYENGÜLT!',
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                  // Hive ID, entrance compass heading, cumulative syrup, and monitor link.
              const SizedBox(height: 4),
                  Text(
                    'A család a többihez képest ismét visszaesett'
                    '${widget.hive.relapseReason != null ? " (${widget.hive.relapseReason})" : ""}. '
                    'Nem egyszeri lemaradásról van szó – tartós probléma (pl. hibás/öreg méhanya, rejtett betegség vagy nosema) gyanúja áll fenn!',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ],

    // Unified diagnostic status & next-task card (shown in overview or when focused).
    if (!_hasAnyExpandedSection ||
        _tasksExpanded ||
        _actionsExpanded) ...[
      _buildUnifiedStatusAndTaskCard(
        context,
        widget.hive,
        repository,
      ),
      const SizedBox(height: 12),
    ],

    // Collapsible queen metadata card (vintage color star, origin, and ID).
    if (widget.hive.queen != null &&
        (!_hasAnyExpandedSection || _queenExpanded)) ...[
      InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _toggleSection('queen'),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: Colors.amber.withAlpha(
                _queenExpanded ? 150 : 80,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.star,
                    color: getQueenVintageColor(
                      widget.hive.queen!.vintage,
                    ),
                    size: 20,
                    shadows: const [
                      Shadow(
                        color: Colors.black,
                        blurRadius: 3,
                      ),
                    ],
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Méhanya: ${widget.hive.queen!.vintage}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  Icon(
                    _queenExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: Colors.amberAccent,
                    size: 20,
                  ),
                ],
              ),
              if (_queenExpanded) ...[
                const SizedBox(height: 6),
                const Divider(
                  color: Colors.white12,
                  height: 1,
                ),
                const SizedBox(height: 6),
                Text(
                  'Származás: ${widget.hive.queen!.origin}',
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Azonosító: ${widget.hive.queen!.id}',
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      const SizedBox(height: 10),
    ],

    // Collapsible feeder overview card when a roof feeder is present.
    if (widget.hive.hasFeeder &&
        (!_hasAnyExpandedSection || _feederExpanded)) ...[
      _buildFeederOverviewCard(context, widget.hive),
      const SizedBox(height: 16),
    ],

    // Structural warning if the tower lacks a bottom brood/nest box.
    if (bottomBroodBox == null &&
        (!_hasAnyExpandedSection || _towerExpanded)) ...[
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.amber.withAlpha(25),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: Colors.amberAccent.withAlpha(120),
          ),
        ),
        child: const Row(
          children: [
            Icon(
              Icons.warning_amber,
              color: Colors.amberAccent,
              size: 24,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Hiányos torony: Nincs fészekfiók rögzítve!',
                style: TextStyle(
                  color: Colors.amberAccent,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      ),
    ],

    // Mandatory Hans-protocol quarantine banner (AFB / American foulbrood lock).
    if (widget.hive.isQuarantined) ...[
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFF7F1D1D).withAlpha(160),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: Colors.redAccent,
            width: 2,
          ),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 6,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.local_fire_department,
              color: Colors.redAccent,
              size: 28,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '🔥 HANS-PROTOKOLL AKTÍV – TELJES TORONY ZÁRLAT!',
                    style: TextStyle(
                      color: Colors.redAccent,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Nyúlós költésrothadás miatt a teljes torony (minden fiók, aljdeszka, pollengyűjtő, etető és tető) Hans-protokoll zárlat és megsemmisítés alá áll. '
                    'SZIGORÚAN TILOS bármilyen elemet vagy mézet áthelyezni máshová vagy a feldolgozóba!',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ],

    // Wind-stability warning when tower height exceeds the ratchet-strap threshold.
    if (widget.hive.requiresSpanifer &&
        !widget.hive.isQuarantined &&
        (!_hasAnyExpandedSection || _towerExpanded)) ...[
      Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 9,
        ),
        decoration: BoxDecoration(
          color: Colors.orange.shade900.withAlpha(85),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: Colors.amberAccent,
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.amberAccent,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '⚠️ Magas torony (${widget.hive.formattedBoxEquivalent} / 4 teljes fiók): 1 teljes + 4 db 1/2-Dadant (3 fiók) felett minimum spaniferes rögzítés szükséges!',
                style: const TextStyle(
                  color: Colors.amberAccent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.bold,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ),
    ],
    ];
  }
}
