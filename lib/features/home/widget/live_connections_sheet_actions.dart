part of 'live_connections_sheet.dart';

extension _LiveConnectionsSheetBlockActions on _LiveConnectionsSheetState {
  void _copyTarget(LiveConnectionEntry conn, Translations t) {
    final text = conn.displayTarget;
    if (text.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: text)).catchError((_) {}));
    _copyResetTimer?.cancel();
    _rebuildSheetState(() {
      _copiedConnId = conn.id;
      _showBanner(t.pages.home.map.live.copied);
    });
    _copyResetTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && _copiedConnId == conn.id) {
        _rebuildSheetState(() => _copiedConnId = null);
      }
    });
  }

  Future<void> _closeConnection(String connId, Translations t) async {
    if (_closingIds.contains(connId)) return;
    _rebuildSheetState(() {
      _closingIds.add(connId);
      _clearBanner();
    });
    try {
      final ok = await ref.read(liveConnectionsNotifierProvider.notifier).closeConnection(connId);
      if (!mounted) return;
      if (ok) {
        if (_expandedConnId == connId) {
          _rebuildSheetState(() => _expandedConnId = null);
        }
      } else {
        _rebuildSheetState(() {
          _showBanner(t.pages.home.map.live.closeFailed, isError: true);
        });
      }
    } finally {
      if (mounted) {
        _rebuildSheetState(() => _closingIds.remove(connId));
      }
    }
  }

  void _clearBanner() {
    _bannerAutoDismissTimer?.cancel();
    _bannerAutoDismissTimer = null;
    _bannerMessage = null;
    _bannerIsError = false;
    _bannerUndoCidr = null;
    _bannerUndoSubnet = null;
    _bannerUndoDomain = null;
    _bannerUndoSuffix = null;
    _bannerUndoCompany = null;
    _bannerRestoreMatches = null;
    _bannerShowManageRule = false;
  }

  void _showBanner(
    String message, {
    bool isError = false,
    String? undoCidr,
    String? undoSubnet,
    String? undoDomain,
    String? undoSuffix,
    ({String asn, String org})? undoCompany,
    List<ActiveBlockMatch>? restoreMatches,
    bool showManageRule = false,
  }) {
    _bannerAutoDismissTimer?.cancel();
    _bannerAutoDismissTimer = null;
    _bannerMessage = message;
    _bannerIsError = isError;
    _bannerUndoCidr = undoCidr;
    _bannerUndoSubnet = undoSubnet;
    _bannerUndoDomain = undoDomain;
    _bannerUndoSuffix = undoSuffix;
    _bannerUndoCompany = undoCompany;
    _bannerRestoreMatches = restoreMatches;
    _bannerShowManageRule = showManageRule;
    if (!isError) {
      _bannerAutoDismissTimer = Timer(const Duration(milliseconds: 4500), () {
        if (mounted) {
          _rebuildSheetState(_clearBanner);
        }
      });
    }
  }

  void _openRoutingRulesSettings() {
    final router = GoRouter.maybeOf(context);
    Navigator.of(context).pop();
    if (router == null) return;
    unawaited(router.pushNamed('blocklist'));
  }

  Future<void> _blockConnectionIp(LiveConnectionEntry conn, Translations t) async {
    if (_blockingIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      _blockingIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockIp(
            conn.destinationIp,
            isFake: conn.isFakeIp,
            dnsMode: conn.dnsMode,
          );
      if (!mounted) return;
      if (!result.isSuccess || result.cidr == null) {
        _rebuildSheetState(() {
          _showBanner(
            result.status == QuickBlockIpStatus.fakeIp
                ? liveStrings.blockIpFakeHint
                : result.status == QuickBlockIpStatus.protectedServer
                    ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? conn.destinationIp)
                    : liveStrings.blockIpFailed,
            isError: true,
          );
        });
        return;
      }

      final cidr = result.cidr!;
      final isHistoricalBlocked = conn.id.startsWith('blk-');
      final activeConnections = ref.read(liveConnectionsNotifierProvider).connections;
      final idsToClose = <String>{if (!isHistoricalBlocked) conn.id};
      for (final item in activeConnections) {
        if (item.id == conn.id || item.id.startsWith('blk-')) continue;
        final itemCheck = validateBlockableIp(
          item.destinationIp,
          isFake: item.isFakeIp,
          dnsMode: item.dnsMode,
        );
        if (itemCheck.cidr == cidr) {
          idsToClose.add(item.id);
        }
      }
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      if (idsToClose.isNotEmpty) {
        await Future.wait(
          idsToClose.map((id) => liveNotifier.closeConnection(id).catchError((_) => false)),
        );
      }
      if (!mounted) return;
      _rebuildSheetState(() {
        if (_expandedConnId == conn.id) {
          _expandedConnId = null;
        }
        _showBanner(
          liveStrings.blockIpAdded(ip: cidr),
          undoCidr: result.status == QuickBlockIpStatus.blocked ? cidr : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() => _blockingIds.remove(conn.id));
      }
    }
  }

  Future<void> _blockConnectionSubnet(LiveConnectionEntry conn, String subnetCidr, Translations t) async {
    if (_blockingIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      _blockingIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockCidr(subnetCidr);
      if (!mounted) return;
      if (!result.isSuccess || result.cidr == null) {
        _rebuildSheetState(() {
          _showBanner(
            result.status == QuickBlockIpStatus.protectedServer
                ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? subnetCidr)
                : liveStrings.blockIpFailed,
            isError: true,
          );
        });
        return;
      }
      final cidr = result.cidr!;
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      await liveNotifier.refreshNow(queueIfInFlight: true);
      if (!mounted) return;
      _rebuildSheetState(() {
        if (_expandedConnId == conn.id) _expandedConnId = null;
        _showBanner(
          liveStrings.blockIpAdded(ip: cidr),
          undoSubnet: result.status == QuickBlockIpStatus.blocked ? cidr : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) _rebuildSheetState(() => _blockingIds.remove(conn.id));
    }
  }

  Future<void> _unblockSubnet(String subnetCidr, {required Translations t}) async {
    if (_bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() => _bannerUndoBusy = true);
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockCidr(subnetCidr);
      if (!mounted) return;
      _rebuildSheetState(() {
        _showBanner(
          result.isSuccess
              ? liveStrings.blockIpRemoved(ip: result.cidr ?? subnetCidr)
              : liveStrings.blockIpFailed,
          isError: !result.isSuccess,
          showManageRule: result.isSuccess,
        );
      });
    } finally {
      if (mounted) _rebuildSheetState(() => _bannerUndoBusy = false);
    }
  }

  Future<void> _blockConnectionRootSuffix(LiveConnectionEntry conn, String rootDomain, Translations t) async {
    if (_blockingDomainIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      _blockingDomainIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockDomainSuffix(rootDomain);
      if (!mounted) return;
      if (!result.isSuccess || result.domain == null) {
        _rebuildSheetState(() {
          _showBanner(
            result.status == QuickBlockDomainStatus.protectedServer
                ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? rootDomain)
                : liveStrings.blockDomainFailed,
            isError: true,
          );
        });
        return;
      }
      final suffix = result.domain!;
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      await liveNotifier.refreshNow(queueIfInFlight: true);
      if (!mounted) return;
      _rebuildSheetState(() {
        if (_expandedConnId == conn.id) _expandedConnId = null;
        _showBanner(
          liveStrings.blockDomainAdded(domain: '*.$suffix'),
          undoSuffix: result.status == QuickBlockDomainStatus.blocked ? suffix : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) _rebuildSheetState(() => _blockingDomainIds.remove(conn.id));
    }
  }

  Future<void> _unblockSuffix(String suffix, {required Translations t}) async {
    if (_bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() => _bannerUndoBusy = true);
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockDomainSuffix(suffix);
      if (!mounted) return;
      _rebuildSheetState(() {
        _showBanner(
          result.isSuccess
              ? liveStrings.blockDomainRemoved(domain: '*.${result.domain ?? suffix}')
              : liveStrings.blockDomainFailed,
          isError: !result.isSuccess,
          showManageRule: result.isSuccess,
        );
      });
    } finally {
      if (mounted) _rebuildSheetState(() => _bannerUndoBusy = false);
    }
  }

  Future<void> _unblockIp(String rawIp, {String? connId, required Translations t}) async {
    if (connId != null && _blockingIds.contains(connId)) return;
    if (connId == null && _bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      if (connId != null) {
        _blockingIds.add(connId);
      } else {
        _bannerUndoBusy = true;
      }
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockIp(rawIp);
      if (!mounted) return;
      if (!result.isSuccess) {
        _rebuildSheetState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      _rebuildSheetState(() {
        _showBanner(
          liveStrings.blockIpRemoved(ip: result.cidr ?? rawIp),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() {
          if (connId != null) {
            _blockingIds.remove(connId);
          } else {
            _bannerUndoBusy = false;
          }
        });
      }
    }
  }

  Future<void> _blockConnectionDomain(LiveConnectionEntry conn, Translations t) async {
    if (_blockingDomainIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      _blockingDomainIds.add(conn.id);
      _clearBanner();
    });
    final targetHost = conn.host.isNotEmpty ? conn.host : conn.cachedDomain;
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockDomain(targetHost);
      if (!mounted) return;
      if (!result.isSuccess || result.domain == null) {
        _rebuildSheetState(() {
          _showBanner(
            result.status == QuickBlockDomainStatus.protectedServer
                ? liveStrings.blockProtectedHint(target: result.conflictDetail ?? targetHost)
                : liveStrings.blockDomainFailed,
            isError: true,
          );
        });
        return;
      }

      final domain = result.domain!;
      final isHistoricalBlocked = conn.id.startsWith('blk-');
      final activeConnections = ref.read(liveConnectionsNotifierProvider).connections;
      final idsToClose = <String>{if (!isHistoricalBlocked) conn.id};
      for (final item in activeConnections) {
        if (item.id == conn.id || item.id.startsWith('blk-')) continue;
        if (normalizeDomainEntry(item.host) == domain) {
          idsToClose.add(item.id);
        }
      }
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      if (idsToClose.isNotEmpty) {
        await Future.wait(
          idsToClose.map((id) => liveNotifier.closeConnection(id).catchError((_) => false)),
        );
      }
      if (!mounted) return;
      _rebuildSheetState(() {
        if (_expandedConnId == conn.id) {
          _expandedConnId = null;
        }
        _showBanner(
          liveStrings.blockDomainAdded(domain: domain),
          undoDomain: result.status == QuickBlockDomainStatus.blocked ? domain : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() => _blockingDomainIds.remove(conn.id));
      }
    }
  }

  Future<void> _unblockDomain(String rawDomain, {String? connId, required Translations t}) async {
    if (connId != null && _blockingDomainIds.contains(connId)) return;
    if (connId == null && _bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      if (connId != null) {
        _blockingDomainIds.add(connId);
      } else {
        _bannerUndoBusy = true;
      }
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockDomain(rawDomain);
      if (!mounted) return;
      if (!result.isSuccess) {
        _rebuildSheetState(() {
          _showBanner(liveStrings.blockDomainFailed, isError: true);
        });
        return;
      }
      _rebuildSheetState(() {
        _showBanner(
          liveStrings.blockDomainRemoved(domain: result.domain ?? rawDomain),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() {
          if (connId != null) {
            _blockingDomainIds.remove(connId);
          } else {
            _bannerUndoBusy = false;
          }
        });
      }
    }
  }

  Future<void> _blockConnectionCompany(LiveConnectionEntry conn, Translations t) async {
    if (_blockingCompanyIds.contains(conn.id)) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      _blockingCompanyIds.add(conn.id);
      _clearBanner();
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).blockCompany(
            asn: conn.asn,
            org: conn.org,
            sampleIp: conn.destinationIp,
          );
      if (!mounted) return;
      if (!result.isSuccess) {
        _rebuildSheetState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }

      final companyDisplay = conn.companyLabel.isNotEmpty ? conn.companyLabel : (result.label ?? '');
      final isHistoricalBlocked = conn.id.startsWith('blk-');
      final activeConnections = ref.read(liveConnectionsNotifierProvider).connections;
      final blockState = ref.read(quickBlockedIpsProvider);
      final idsToClose = <String>{
        if (!isHistoricalBlocked && !blockState.exemptIps.contains(conn.destinationIp)) conn.id,
      };
      for (final item in activeConnections) {
        if (item.id == conn.id || item.id.startsWith('blk-')) continue;
        if (blockState.exemptIps.contains(item.destinationIp)) continue;
        if (blockState.isCompanyBlocked(asn: item.asn, org: item.org) ||
            blockState.isIpCovered(item.destinationIp)) {
          idsToClose.add(item.id);
        }
      }
      final liveNotifier = ref.read(liveConnectionsNotifierProvider.notifier);
      if (idsToClose.isNotEmpty) {
        await Future.wait(
          idsToClose.map((id) => liveNotifier.closeConnection(id).catchError((_) => false)),
        );
      }
      if (!mounted) return;
      _rebuildSheetState(() {
        if (_expandedConnId == conn.id) {
          _expandedConnId = null;
        }
        final msg = result.exemptedTargets.isNotEmpty
            ? liveStrings.blockCompanyAddedWithExempt(
                company: companyDisplay,
                exempt: result.exemptedTargets.join(', '),
              )
            : liveStrings.blockCompanyAdded(company: companyDisplay);
        _showBanner(
          msg,
          undoCompany: result.status == QuickBlockCompanyStatus.blocked
              ? (asn: conn.asn, org: conn.org)
              : null,
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() => _blockingCompanyIds.remove(conn.id));
      }
    }
  }

  Future<void> _unblockCompany({
    required String asn,
    required String org,
    String sampleIp = '',
    String? connId,
    required Translations t,
  }) async {
    if (connId != null && _blockingCompanyIds.contains(connId)) return;
    if (connId == null && _bannerUndoBusy) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      if (connId != null) {
        _blockingCompanyIds.add(connId);
      } else {
        _bannerUndoBusy = true;
      }
    });
    try {
      final result = await ref.read(quickIpBlocklistControllerProvider).unblockCompany(
            asn: asn,
            org: org,
            sampleIp: sampleIp,
          );
      if (!mounted) return;
      if (!result.isSuccess) {
        _rebuildSheetState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      _rebuildSheetState(() {
        _showBanner(
          liveStrings.blockCompanyRemoved(company: result.label ?? (org.isNotEmpty ? org : asn)),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() {
          if (connId != null) {
            _blockingCompanyIds.remove(connId);
          } else {
            _bannerUndoBusy = false;
          }
        });
      }
    }
  }

  Set<String> _busySetForKind(BlocklistEntryKind kind) => switch (kind) {
        BlocklistEntryKind.ip || BlocklistEntryKind.cidr => _blockingIds,
        BlocklistEntryKind.domain || BlocklistEntryKind.domainSuffix => _blockingDomainIds,
        BlocklistEntryKind.org || BlocklistEntryKind.asn => _blockingCompanyIds,
      };

  String _unblockedBannerTextForMatch(ActiveBlockMatch match, Translations t) {
    final liveStrings = t.pages.home.map.live;
    return switch (match.kind) {
      BlocklistEntryKind.ip || BlocklistEntryKind.cidr => liveStrings.blockIpRemoved(ip: match.value),
      BlocklistEntryKind.domain ||
      BlocklistEntryKind.domainSuffix =>
        liveStrings.blockDomainRemoved(domain: match.displayTarget),
      BlocklistEntryKind.org ||
      BlocklistEntryKind.asn =>
        liveStrings.blockCompanyRemoved(company: match.displayTarget),
    };
  }

  String _failedBannerTextForKind(BlocklistEntryKind kind, Translations t) {
    final liveStrings = t.pages.home.map.live;
    return kind.isDomainLike ? liveStrings.blockDomainFailed : liveStrings.blockIpFailed;
  }

  /// Unblocks a single [ActiveBlockMatch] according to its exact blocking method (`IP`, `CIDR subnet`,
  /// `Domain`, `Root domain suffix`, `Company`, or `ASN`) and offers 1-tap Undo in the feedback banner.
  Future<void> _unblockActiveMatch(
    ActiveBlockMatch match, {
    required String connId,
    required Translations t,
  }) async {
    final busySet = _busySetForKind(match.kind);
    if (busySet.contains(connId)) return;
    _rebuildSheetState(() {
      busySet.add(connId);
      _clearBanner();
    });
    try {
      final controller = ref.read(quickIpBlocklistControllerProvider);
      final ok = await controller.unblockMatch(match);
      if (!mounted) return;
      if (!ok) {
        _rebuildSheetState(() {
          _showBanner(_failedBannerTextForKind(match.kind, t), isError: true);
        });
        return;
      }
      _rebuildSheetState(() {
        _showBanner(
          _unblockedBannerTextForMatch(match, t),
          restoreMatches: [match],
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() => busySet.remove(connId));
      }
    }
  }

  /// Unblocks all active Global Blocklist rules currently matching [connId] in one tap.
  Future<void> _unblockAllActiveMatches(
    List<ActiveBlockMatch> matches, {
    required String connId,
    required Translations t,
  }) async {
    if (matches.isEmpty || _unblockingAllIds.contains(connId)) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() {
      _unblockingAllIds.add(connId);
      _clearBanner();
    });
    try {
      final removed = await ref.read(quickIpBlocklistControllerProvider).unblockAllMatches(matches);
      if (!mounted) return;
      if (removed <= 0) {
        _rebuildSheetState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      _rebuildSheetState(() {
        _showBanner(
          removed == 1
              ? _unblockedBannerTextForMatch(matches.first, t)
              : liveStrings.unblockAllRemoved(count: removed),
          restoreMatches: List.unmodifiable(matches),
          showManageRule: true,
        );
      });
    } finally {
      if (mounted) {
        _rebuildSheetState(() => _unblockingAllIds.remove(connId));
      }
    }
  }

  /// Restores rules that were just unblocked when the user taps Undo in the action banner.
  Future<void> _restoreUnblockedMatches(List<ActiveBlockMatch> matches, {required Translations t}) async {
    if (_bannerUndoBusy || matches.isEmpty) return;
    final liveStrings = t.pages.home.map.live;
    _rebuildSheetState(() => _bannerUndoBusy = true);
    try {
      final controller = ref.read(quickIpBlocklistControllerProvider);
      var restored = 0;
      for (final m in matches) {
        final ok = switch (m.kind) {
          BlocklistEntryKind.ip => (await controller.blockIp(m.displayTarget)).isSuccess,
          BlocklistEntryKind.cidr => (await controller.blockCidr(m.value)).isSuccess,
          BlocklistEntryKind.domain => (await controller.blockDomain(m.value)).isSuccess,
          BlocklistEntryKind.domainSuffix => (await controller.blockDomainSuffix(m.value)).isSuccess,
          BlocklistEntryKind.org => (await controller.blockCompany(org: m.value, asn: m.note)).isSuccess,
          BlocklistEntryKind.asn => (await controller.blockCompany(asn: m.value)).isSuccess,
        };
        if (ok) restored++;
      }
      if (!mounted) return;
      if (restored <= 0) {
        _rebuildSheetState(() {
          _showBanner(liveStrings.blockIpFailed, isError: true);
        });
        return;
      }
      final first = matches.first;
      final restoredMsg = switch (first.kind) {
        BlocklistEntryKind.ip || BlocklistEntryKind.cidr => liveStrings.blockIpAdded(ip: first.value),
        BlocklistEntryKind.domain ||
        BlocklistEntryKind.domainSuffix =>
          liveStrings.blockDomainAdded(domain: first.displayTarget),
        BlocklistEntryKind.org ||
        BlocklistEntryKind.asn =>
          liveStrings.blockCompanyAdded(company: first.displayTarget),
      };
      _rebuildSheetState(() {
        _showBanner(restoredMsg, showManageRule: true);
      });
    } finally {
      if (mounted) _rebuildSheetState(() => _bannerUndoBusy = false);
    }
  }

}
