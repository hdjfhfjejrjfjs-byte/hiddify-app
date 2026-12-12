part of 'live_connections_sheet.dart';

extension _LiveConnectionsSheetLists on _LiveConnectionsSheetState {
  Widget _buildHubsList(
    BuildContext context,
    List<LiveDestinationHub> hubs,
    Translations t,
    AppSemanticColors semantic,
    String Function(String cc, String city) placeNameFor,
  ) {
    final liveStrings = t.pages.home.map.live;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (hubs.isEmpty) {
      return _EmptyLiveState(
        title: liveStrings.emptyTitle,
        subtitle: liveStrings.emptySubtitle,
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      itemCount: hubs.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 56),
      itemBuilder: (context, index) {
        final hub = hubs[index];
        final routeColor = switch (hub.routeKind) {
          LiveRouteKind.proxy => semantic.success,
          LiveRouteKind.direct => semantic.info,
          LiveRouteKind.block => semantic.danger,
        };
        final routeLabel = switch (hub.routeKind) {
          LiveRouteKind.proxy => liveStrings.routeProxy,
          LiveRouteKind.direct => liveStrings.routeDirect,
          LiveRouteKind.block => liveStrings.routeBlock,
        };
        final place = placeNameFor(hub.countryCode, hub.city);
        final details = <String>[
          liveStrings.connectionCount(n: hub.connectionCount),
          if (hub.topApps.isNotEmpty) hub.topApps.first,
          if (hub.topHosts.isNotEmpty) hub.topHosts.take(2).join(', '),
        ].join(' · ');

        return ListTile(
          dense: true,
          leading: hub.countryCode.length == 2
              ? IPCountryFlag(countryCode: hub.countryCode, size: 24)
              : Icon(Icons.public_rounded, color: routeColor, size: 22),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  place,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const Gap(6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: routeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  routeLabel,
                  style: theme.textTheme.labelSmall?.copyWith(color: routeColor, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          subtitle: Text(
            details,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '↓ ${hub.downloadBps.speed()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: semantic.success,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                '↑ ${hub.uploadBps.speed()}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: semantic.info,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          onTap: () {
            if (hub.hasWorldPos && widget.onFocusHub != null) {
              Navigator.of(context).pop();
              widget.onFocusHub!(hub);
            } else {
              _rebuildSheetState(() {
                _destinationCountryFilter = hub.countryCode;
                _destinationCityFilter = hub.city;
                _destinationLabelFilter = place;
                _showConnectionsTab = true;
              });
            }
          },
        );
      },
    );
  }

  Widget _buildConnectionsList(
    BuildContext context,
    List<LiveConnectionEntry> connections,
    Translations t,
    AppSemanticColors semantic,
    String Function(String cc, String city) placeNameFor,
  ) {
    final liveStrings = t.pages.home.map.live;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (connections.isEmpty) {
      return _EmptyLiveState(
        title: liveStrings.emptyTitle,
        subtitle: liveStrings.emptySubtitle,
      );
    }

    final now = DateTime.now().toUtc();
    final blocklistState = ref.watch(quickBlockedIpsProvider);

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      itemCount: connections.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 16),
      itemBuilder: (context, index) {
        final conn = connections[index];
        final isExpanded = _expandedConnId == conn.id;
        final isCopied = _copiedConnId == conn.id;
        final isClosing = _closingIds.contains(conn.id);
        final isBlocking = _blockingIds.contains(conn.id);
        final isBlockingDomain = _blockingDomainIds.contains(conn.id);
        final isBlockingCompany = _blockingCompanyIds.contains(conn.id);
        final isUnblockingAll = _unblockingAllIds.contains(conn.id);
        final ipCheck = validateBlockableIp(
          conn.destinationIp,
          isFake: conn.isFakeIp,
          dnsMode: conn.dnsMode,
        );
        final blockCidr = ipCheck.cidr;
        final subnetCidr = blockCidr != null ? toSubnetCidr(conn.destinationIp) : null;
        final effectiveHost = conn.host.isNotEmpty ? conn.host : conn.cachedDomain;
        final blockDomain = validateBlockableDomain(effectiveHost).domain;
        final rootSuffix = blockDomain != null ? extractRegistrableDomain(blockDomain) : null;
        final hasCompany = conn.org.isNotEmpty || conn.asn.isNotEmpty;

        // Resolve ALL active Global Blocklist rules currently matching this connection by exact method.
        final activeMatches = blocklistState.resolveMatches(
          destinationIp: conn.destinationIp,
          host: effectiveHost,
          asn: conn.asn,
          org: conn.org,
          rule: conn.rule,
        );
        ActiveBlockMatch? firstMatchOf(BlocklistEntryKind kind) {
          for (final m in activeMatches) {
            if (m.kind == kind) return m;
          }
          return null;
        }

        final matchedIp = firstMatchOf(BlocklistEntryKind.ip);
        final matchedSubnet = firstMatchOf(BlocklistEntryKind.cidr);
        final matchedDomain = firstMatchOf(BlocklistEntryKind.domain);
        final matchedSuffix = firstMatchOf(BlocklistEntryKind.domainSuffix);
        final matchedOrg = firstMatchOf(BlocklistEntryKind.org);
        final matchedAsn = firstMatchOf(BlocklistEntryKind.asn);
        final matchedCompanyOrAsn = matchedOrg ?? matchedAsn;
        final matchedDomainOrSuffix = matchedDomain ?? matchedSuffix;
        final matchedIpOrSubnet = matchedIp ?? matchedSubnet;

        final isBlockedByOther =
            blockCidr != null && matchedIpOrSubnet == null && blocklistState.isBlockedByOtherRule(blockCidr);
        final isDomainBlockedByOther =
            blockDomain != null && matchedDomainOrSuffix == null && blocklistState.isDomainBlockedByOtherRule(blockDomain);
        final isAnyBlocked = activeMatches.isNotEmpty || isBlockedByOther || isDomainBlockedByOther;
        final ActiveBlockMatch? primaryMatch = matchedDomainOrSuffix ?? matchedIpOrSubnet ?? matchedCompanyOrAsn;
        final String primarySlot;
        if (primaryMatch != null) {
          if (identical(primaryMatch, matchedDomainOrSuffix)) {
            primarySlot = 'domain';
          } else if (identical(primaryMatch, matchedIpOrSubnet)) {
            primarySlot = 'ip';
          } else {
            primarySlot = 'company';
          }
        } else if (blockDomain != null) {
          primarySlot = 'domain';
        } else if (blockCidr != null || ipCheck.rejection == QuickBlockIpStatus.fakeIp) {
          primarySlot = 'ip';
        } else if (hasCompany) {
          primarySlot = 'company';
        } else {
          primarySlot = 'none';
        }
        final blockedMethodBadge = activeMatches.isNotEmpty
            ? switch (activeMatches.first.kind) {
                BlocklistEntryKind.ip => liveStrings.blockedByIpBadge,
                BlocklistEntryKind.cidr => liveStrings.blockedBySubnetBadge(cidr: activeMatches.first.value),
                BlocklistEntryKind.domain => liveStrings.blockedByDomainBadge,
                BlocklistEntryKind.domainSuffix => liveStrings.blockedBySuffixBadge(
                    domain: activeMatches.first.displayTarget,
                  ),
                BlocklistEntryKind.org => liveStrings.blockedByCompanyBadge(company: activeMatches.first.value),
                BlocklistEntryKind.asn => liveStrings.blockedByAsnBadge(asn: activeMatches.first.value),
              }
            : (isBlockedByOther || isDomainBlockedByOther ? liveStrings.ipBlockedBadge : null);
        final isHistoricalBlocked = conn.id.startsWith('blk-');
        final routeColor = switch (conn.routeKind) {
          LiveRouteKind.proxy => semantic.success,
          LiveRouteKind.direct => semantic.info,
          LiveRouteKind.block => semantic.danger,
        };
        final chainStr = conn.cleanChains.isNotEmpty
            ? conn.cleanChains.reversed.join(' → ')
            : conn.outboundTag;
        final processLabel = conn.processLabel;

        final geoPlace = (conn.countryCode.isNotEmpty || conn.city.isNotEmpty)
            ? placeNameFor(conn.countryCode, conn.city)
            : '';
        final targetMetaParts = <String>[
          if (conn.destinationEndpoint.isNotEmpty && conn.destinationEndpoint != conn.displayTarget)
            conn.destinationEndpoint,
          if (geoPlace.isNotEmpty) geoPlace,
          if (conn.companyLabel.isNotEmpty) conn.companyLabel,
        ];
        final sourceParts = <String>[
          if (conn.inboundType.isNotEmpty) conn.inboundType,
          if (conn.sourceEndpoint.isNotEmpty) conn.sourceEndpoint,
        ];

        return Column(
          key: ValueKey('live_conn_row_${conn.id}'),
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              dense: true,
              onTap: () => _rebuildSheetState(() {
                _expandedConnId = isExpanded ? null : conn.id;
              }),
              title: Row(
                children: [
                  if (conn.countryCode.length == 2) ...[
                    IPCountryFlag(countryCode: conn.countryCode),
                    const Gap(6),
                  ],
                  Expanded(
                    child: Text(
                      conn.displayTarget,
                      textDirection: TextDirection.ltr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (conn.network.isNotEmpty) ...[
                    const Gap(6),
                    Text(
                      conn.network.toUpperCase(),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Row(
                children: [
                  Expanded(
                    child: Text(
                      [
                        if (processLabel.isNotEmpty) processLabel,
                        if (chainStr.isNotEmpty) chainStr,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: routeColor.withValues(alpha: 0.9)),
                    ),
                  ),
                  if (conn.rule.isNotEmpty) ...[
                    const Gap(6),
                    Flexible(
                      flex: 0,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 112),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            conn.rule,
                            textDirection: TextDirection.ltr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '↓ ${conn.downloadBps > 0 ? conn.downloadBps.speed() : conn.downloadBytes.size()}',
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: semantic.success,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        '↑ ${conn.uploadBps > 0 ? conn.uploadBps.speed() : conn.uploadBytes.size()}',
                        textDirection: TextDirection.ltr,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: semantic.info,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const Gap(4),
                  AnimatedRotation(
                    turns: isExpanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),

            // Inline high-signal detail card (persists cleanly across periodic snapshot refreshes)
            if (isExpanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  key: ValueKey('live_conn_detail_${conn.id}'),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. Destination IP:Port + Geo/ASN + FakeIP / Method-specific Blocked badge
                      if (targetMetaParts.isNotEmpty || conn.isFakeIp || isAnyBlocked)
                        _DetailRow(
                          label: liveStrings.destination,
                          value: targetMetaParts.isNotEmpty
                              ? targetMetaParts.join(' · ')
                              : conn.destinationEndpoint,
                          ltrValue: true,
                          badge: conn.isFakeIp ? liveStrings.fakeIp : blockedMethodBadge,
                          badgeColor: conn.isFakeIp ? semantic.warning : semantic.danger,
                        ),

                      // 2. Process / PID / Path (omitted cleanly when unavailable on core/iOS)
                      if (processLabel.isNotEmpty || conn.processPath.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.process,
                          value: processLabel.isNotEmpty ? processLabel : conn.processPath,
                          secondaryValue: (conn.processPath.isNotEmpty && conn.processPath != processLabel)
                              ? conn.processPath
                              : null,
                          ltrValue: true,
                        ),

                      // 3. Inbound & Source IP:Port
                      if (sourceParts.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.source,
                          value: sourceParts.join(' · '),
                          ltrValue: true,
                        ),

                      // 4. Matched Rule & Full Outbound Chain
                      if (conn.rule.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.rule,
                          value: conn.rule,
                          ltrValue: true,
                        ),
                      if (chainStr.isNotEmpty)
                        _DetailRow(
                          label: liveStrings.chain,
                          value: chainStr,
                          valueColor: routeColor,
                        ),

                      // 5. Duration & Cumulative Traffic
                      _DetailRow(
                        label: liveStrings.duration,
                        value: formatConnectionDuration(conn.startedAt, now: now),
                        ltrValue: true,
                        tabular: true,
                      ),
                      _DetailRow(
                        label: liveStrings.traffic,
                        value: '↑ ${conn.uploadBytes.size()}  ·  ↓ ${conn.downloadBytes.size()}',
                        ltrValue: true,
                        tabular: true,
                      ),

                      const Gap(8),

                      // 6. Compact inline actions: Primary Block/Unblock + More ▾ + Close connection
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            if (primarySlot == 'domain')
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_block_domain_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: matchedDomainOrSuffix != null
                                      ? semantic.success
                                      : (isDomainBlockedByOther ? scheme.onSurfaceVariant : semantic.danger),
                                  side: BorderSide(
                                    color: (matchedDomainOrSuffix != null
                                            ? semantic.success
                                            : (isDomainBlockedByOther ? scheme.outlineVariant : semantic.danger))
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                onPressed: (isBlockingDomain || isDomainBlockedByOther)
                                    ? null
                                    : () => unawaited(
                                          matchedDomainOrSuffix != null
                                              ? _unblockActiveMatch(matchedDomainOrSuffix, connId: conn.id, t: t)
                                              : _blockConnectionDomain(conn, t),
                                        ),
                                icon: isBlockingDomain
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: matchedDomainOrSuffix != null ? semantic.success : semantic.danger,
                                        ),
                                      )
                                    : Icon(
                                        matchedDomainOrSuffix != null
                                            ? Icons.remove_circle_outline_rounded
                                            : Icons.language_rounded,
                                        size: 15,
                                      ),
                                label: Text(
                                  matchedDomain != null
                                      ? (blockDomain != null
                                          ? liveStrings.unblockDomain
                                          : liveStrings.unblockDomainTarget(domain: matchedDomain.value))
                                      : matchedSuffix != null
                                          ? liveStrings.unblockRootSuffix(domain: matchedSuffix.displayTarget)
                                          : (isDomainBlockedByOther
                                              ? liveStrings.domainBlockedBadge
                                              : liveStrings.blockDomain),
                                ),
                              )
                            else if (primarySlot == 'ip' && (blockCidr != null || matchedIpOrSubnet != null))
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_block_ip_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: matchedIpOrSubnet != null
                                      ? semantic.success
                                      : (isBlockedByOther ? scheme.onSurfaceVariant : semantic.danger),
                                  side: BorderSide(
                                    color: (matchedIpOrSubnet != null
                                            ? semantic.success
                                            : (isBlockedByOther ? scheme.outlineVariant : semantic.danger))
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                onPressed: (isBlocking || isBlockedByOther)
                                    ? null
                                    : () => unawaited(
                                          matchedIpOrSubnet != null
                                              ? _unblockActiveMatch(matchedIpOrSubnet, connId: conn.id, t: t)
                                              : _blockConnectionIp(conn, t),
                                        ),
                                icon: isBlocking
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: matchedIpOrSubnet != null ? semantic.success : semantic.danger,
                                        ),
                                      )
                                    : Icon(
                                        matchedIpOrSubnet != null
                                            ? Icons.remove_circle_outline_rounded
                                            : Icons.block_rounded,
                                        size: 15,
                                      ),
                                label: Text(
                                  matchedIp != null
                                      ? liveStrings.unblockIp
                                      : matchedSubnet != null
                                          ? liveStrings.unblockSubnet(cidr: matchedSubnet.value)
                                          : (isBlockedByOther ? liveStrings.ipBlockedBadge : liveStrings.blockIp),
                                ),
                              )
                            else if (primarySlot == 'ip' && ipCheck.rejection == QuickBlockIpStatus.fakeIp)
                              Tooltip(
                                message: liveStrings.blockIpFakeHint,
                                child: OutlinedButton.icon(
                                  key: ValueKey('live_conn_block_ip_${conn.id}'),
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  ),
                                  onPressed: null,
                                  icon: const Icon(Icons.block_rounded, size: 15),
                                  label: Text(liveStrings.blockIp),
                                ),
                              )
                            else if (primarySlot == 'company')
                              OutlinedButton.icon(
                                key: ValueKey('live_conn_block_company_${conn.id}'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  foregroundColor: matchedCompanyOrAsn != null ? semantic.success : semantic.warning,
                                  side: BorderSide(
                                    color: (matchedCompanyOrAsn != null ? semantic.success : semantic.warning)
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                onPressed: isBlockingCompany
                                    ? null
                                    : () => unawaited(
                                          matchedCompanyOrAsn != null
                                              ? _unblockActiveMatch(matchedCompanyOrAsn, connId: conn.id, t: t)
                                              : _blockConnectionCompany(conn, t),
                                        ),
                                icon: isBlockingCompany
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: matchedCompanyOrAsn != null ? semantic.success : semantic.warning,
                                        ),
                                      )
                                    : Icon(
                                        matchedCompanyOrAsn != null
                                            ? Icons.remove_circle_outline_rounded
                                            : Icons.apartment_rounded,
                                        size: 15,
                                      ),
                                label: Text(
                                  matchedOrg != null
                                      ? (hasCompany
                                          ? liveStrings.unblockCompany
                                          : liveStrings.unblockCompanyMenu(company: matchedOrg.value))
                                      : matchedAsn != null
                                          ? liveStrings.unblockAsn(asn: matchedAsn.value)
                                          : liveStrings.blockCompany,
                                ),
                              ),
                            PopupMenuButton<String>(
                              key: ValueKey('live_conn_block_more_${conn.id}'),
                              tooltip: liveStrings.blockMoreMenu,
                              onSelected: (choice) {
                                if (choice == 'copy') {
                                  _copyTarget(conn, t);
                                } else if (choice == 'unblock_all' && activeMatches.length >= 2) {
                                  unawaited(_unblockAllActiveMatches(activeMatches, connId: conn.id, t: t));
                                } else if (choice == 'unblock_domain' && matchedDomain != null) {
                                  unawaited(_unblockActiveMatch(matchedDomain, connId: conn.id, t: t));
                                } else if (choice == 'block_domain' && blockDomain != null) {
                                  unawaited(_blockConnectionDomain(conn, t));
                                } else if (choice == 'unblock_suffix' && matchedSuffix != null) {
                                  unawaited(_unblockActiveMatch(matchedSuffix, connId: conn.id, t: t));
                                } else if (choice == 'suffix' && rootSuffix != null) {
                                  unawaited(_blockConnectionRootSuffix(conn, rootSuffix, t));
                                } else if (choice == 'unblock_ip' && matchedIp != null) {
                                  unawaited(_unblockActiveMatch(matchedIp, connId: conn.id, t: t));
                                } else if (choice == 'block_ip' && blockCidr != null) {
                                  unawaited(_blockConnectionIp(conn, t));
                                } else if (choice == 'unblock_subnet' && matchedSubnet != null) {
                                  unawaited(_unblockActiveMatch(matchedSubnet, connId: conn.id, t: t));
                                } else if (choice == 'subnet' && subnetCidr != null) {
                                  unawaited(_blockConnectionSubnet(conn, subnetCidr, t));
                                } else if (choice == 'unblock_company' && matchedCompanyOrAsn != null) {
                                  unawaited(_unblockActiveMatch(matchedCompanyOrAsn, connId: conn.id, t: t));
                                } else if (choice == 'company' && hasCompany) {
                                  unawaited(_blockConnectionCompany(conn, t));
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  key: ValueKey('live_conn_copy_${conn.id}'),
                                  value: 'copy',
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isCopied ? Icons.check_rounded : Icons.copy_rounded,
                                        size: 16,
                                        color: isCopied ? semantic.success : scheme.onSurfaceVariant,
                                      ),
                                      const Gap(8),
                                      Text(isCopied ? liveStrings.copied : liveStrings.copy),
                                    ],
                                  ),
                                ),
                                if (activeMatches.length >= 2)
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_unblock_all_${conn.id}'),
                                    value: 'unblock_all',
                                    enabled: !isUnblockingAll,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.done_all_rounded, size: 16, color: semantic.success),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.unblockAllMatched(count: activeMatches.length),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (primarySlot != 'domain' && matchedDomain != null)
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_block_domain_${conn.id}'),
                                    value: 'unblock_domain',
                                    enabled: !isBlockingDomain,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            blockDomain != null
                                                ? liveStrings.unblockDomain
                                                : liveStrings.unblockDomainTarget(domain: matchedDomain.value),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else if (primarySlot != 'domain' && matchedSuffix == null && blockDomain != null)
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_block_domain_${conn.id}'),
                                    value: 'block_domain',
                                    enabled: !isBlockingDomain && !isDomainBlockedByOther,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.language_rounded,
                                          size: 16,
                                          color: isDomainBlockedByOther ? scheme.onSurfaceVariant : semantic.danger,
                                        ),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            isDomainBlockedByOther
                                                ? liveStrings.domainBlockedBadge
                                                : liveStrings.blockDomain,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (matchedSuffix != null && !identical(primaryMatch, matchedSuffix))
                                  PopupMenuItem(
                                    value: 'unblock_suffix',
                                    enabled: !isBlockingDomain,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.unblockRootSuffix(domain: matchedSuffix.displayTarget),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else if (matchedSuffix == null && rootSuffix != null)
                                  PopupMenuItem(
                                    value: 'suffix',
                                    enabled: !isBlockingDomain,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.public_off_rounded, size: 16, color: semantic.danger),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.blockRootSuffix(domain: rootSuffix),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (primarySlot != 'ip' && matchedIp != null)
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_block_ip_${conn.id}'),
                                    value: 'unblock_ip',
                                    enabled: !isBlocking,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.unblockIp,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else if (primarySlot != 'ip' && matchedSubnet == null && blockCidr != null)
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_block_ip_${conn.id}'),
                                    value: 'block_ip',
                                    enabled: !isBlocking && !isBlockedByOther,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.block_rounded,
                                          size: 16,
                                          color: isBlockedByOther ? scheme.onSurfaceVariant : semantic.danger,
                                        ),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            isBlockedByOther ? liveStrings.ipBlockedBadge : liveStrings.blockIp,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (matchedSubnet != null && !identical(primaryMatch, matchedSubnet))
                                  PopupMenuItem(
                                    value: 'unblock_subnet',
                                    enabled: !isBlocking,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.unblockSubnet(cidr: matchedSubnet.value),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else if (matchedSubnet == null && subnetCidr != null)
                                  PopupMenuItem(
                                    value: 'subnet',
                                    enabled: !isBlocking,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.hub_outlined, size: 16, color: semantic.warning),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.blockSubnet(cidr: subnetCidr),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (matchedCompanyOrAsn != null && !identical(primaryMatch, matchedCompanyOrAsn))
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_block_company_${conn.id}'),
                                    value: 'unblock_company',
                                    enabled: !isBlockingCompany,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.remove_circle_outline_rounded, size: 16, color: semantic.success),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            matchedOrg != null
                                                ? liveStrings.unblockCompanyMenu(company: matchedOrg.value)
                                                : liveStrings.unblockAsn(asn: matchedAsn!.value),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else if (matchedCompanyOrAsn == null && primarySlot != 'company' && hasCompany)
                                  PopupMenuItem(
                                    key: ValueKey('live_conn_block_company_${conn.id}'),
                                    value: 'company',
                                    enabled: !isBlockingCompany,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.apartment_rounded, size: 16, color: semantic.warning),
                                        const Gap(8),
                                        Flexible(
                                          child: Text(
                                            liveStrings.blockCompanyMenu(company: conn.companyLabel),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      liveStrings.blockMoreMenu,
                                      style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurface),
                                    ),
                                    const Gap(2),
                                    Icon(Icons.arrow_drop_down_rounded, size: 16, color: scheme.onSurfaceVariant),
                                  ],
                                ),
                              ),
                            ),
                            if (!isHistoricalBlocked)
                              FilledButton.tonalIcon(
                                key: ValueKey('live_conn_close_${conn.id}'),
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  backgroundColor: semantic.danger.withValues(alpha: 0.14),
                                  foregroundColor: semantic.danger,
                                ),
                                onPressed: isClosing ? null : () => unawaited(_closeConnection(conn.id, t)),
                                icon: isClosing
                                    ? SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 1.8,
                                          color: semantic.danger,
                                        ),
                                      )
                                    : const Icon(Icons.close_rounded, size: 15),
                                label: Text(liveStrings.closeConnection),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Formats elapsed connection duration compactly (`12s`, `04:32`, `1h 12m`), clamping negatives to `0s`.
String formatConnectionDuration(DateTime startedAt, {DateTime? now}) {
  final current = (now ?? DateTime.now()).toUtc();
  final diff = current.difference(startedAt.toUtc());
  final totalSec = diff.isNegative ? 0 : diff.inSeconds;
  if (totalSec < 60) return '${totalSec}s';
  final hours = totalSec ~/ 3600;
  final mins = (totalSec % 3600) ~/ 60;
  final secs = totalSec % 60;
  if (hours > 0) {
    return '${hours}h ${mins}m';
  }
  final mm = mins.toString().padLeft(2, '0');
  final ss = secs.toString().padLeft(2, '0');
  return '$mm:$ss';
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.secondaryValue,
    this.ltrValue = false,
    this.tabular = false,
    this.valueColor,
    this.badge,
    this.badgeColor,
  });

  final String label;
  final String value;
  final String? secondaryValue;
  final bool ltrValue;
  final bool tabular;
  final Color? valueColor;
  final String? badge;
  final Color? badgeColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      color: valueColor ?? scheme.onSurface,
      fontWeight: FontWeight.w500,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          const Gap(8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      value,
                      textDirection: ltrValue ? TextDirection.ltr : null,
                      softWrap: true,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: valueStyle,
                    ),
                    if (badge != null && badge!.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: (badgeColor ?? scheme.primary).withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          badge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: badgeColor ?? scheme.primary,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                          ),
                        ),
                      ),
                  ],
                ),
                if (secondaryValue != null && secondaryValue!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      secondaryValue!,
                      textDirection: TextDirection.ltr,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _EmptyLiveState extends StatelessWidget {
  const _EmptyLiveState({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hub_outlined, size: 36, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
            const Gap(10),
            Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const Gap(4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
