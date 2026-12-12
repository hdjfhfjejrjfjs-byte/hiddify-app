import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gap/gap.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/notification/in_app_notification_controller.dart';
import 'package:hiddify/core/theme/theme_extensions.dart';
import 'package:hiddify/features/blocklist/data/blocklist_cache_service.dart';
import 'package:hiddify/features/blocklist/model/blocklist_models.dart';
import 'package:hiddify/features/blocklist/notifier/blocklist_notifier.dart';
import 'package:hiddify/features/blocklist/notifier/quick_blocklist_controller.dart';
import 'package:hiddify/features/firewall/data/firewall_preferences.dart';
import 'package:hiddify/features/firewall/notifier/firewall_notifier.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Dedicated Global Blocklist management page.
///
/// Reached from 3 unified entry points:
/// 1. Top of Routing settings (`RoutingOptionsPage`)
/// 2. Firewall settings (`FirewallOptionsPage`, synced IP/CIDR summary card)
/// 3. Live Connections map inspector ("Manage blocklist")
class BlocklistPage extends ConsumerStatefulWidget {
  const BlocklistPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  ConsumerState<BlocklistPage> createState() => _BlocklistPageState();
}

class _BlocklistPageState extends ConsumerState<BlocklistPage> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  BlocklistEntryKind? _kindFilter;
  bool _refreshingStats = false;
  bool _eventsExpanded = false;
  bool _clearingEvents = false;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_refreshStats);
  }

  Future<void> _clearBlockedEvents() async {
    if (_clearingEvents || !mounted) return;
    setState(() => _clearingEvents = true);
    try {
      await ref.read(blocklistNotifierProvider.notifier).clearBlockedEvents();
    } finally {
      if (mounted) {
        setState(() => _clearingEvents = false);
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshStats() async {
    if (_refreshingStats || !mounted) return;
    setState(() => _refreshingStats = true);
    try {
      await ref.read(blocklistNotifierProvider.notifier).refreshLiveStats();
    } finally {
      if (mounted) {
        setState(() => _refreshingStats = false);
      }
    }
  }

  String _issueText(Translations t, BlocklistValidationIssue? issue, String? detail) {
    final text = t.pages.settings.blocklist;
    return switch (issue) {
      BlocklistValidationIssue.fakeIp => text.errFakeIp,
      BlocklistValidationIssue.loopbackOrUnspecified => text.errLoopback,
      BlocklistValidationIssue.protectedProxyServer => text.errProtectedProxy(target: detail ?? ''),
      BlocklistValidationIssue.protectedDnsServer => text.errProtectedDns(target: detail ?? ''),
      BlocklistValidationIssue.invalidFormat || null => text.errInvalid,
    };
  }

  Future<void> _showAddDialog(Translations t) {
    return showDialog<void>(
      context: context,
      builder: (_) => _AddBlocklistEntryDialog(
        t: t,
        issueText: _issueText,
      ),
    );
  }

  Future<void> _showBatchImportDialog(Translations t) async {
    final text = t.pages.settings.blocklist;
    final result = await showDialog<BlocklistBatchImportResult>(
      context: context,
      builder: (_) => _BatchImportBlocklistDialog(t: t),
    );

    if (result != null && mounted) {
      ref.read(inAppNotificationControllerProvider).showInfoToast(
        text.batchImportResult(
          added: result.addedCount,
          dup: result.duplicateCount,
          invalid: result.invalidCount,
          guarded: result.guardrailBlockedCount,
        ),
      );
    }
  }

  Future<void> _exportToClipboard(Translations t) async {
    final text = t.pages.settings.blocklist;
    final state = ref.read(blocklistNotifierProvider);
    final exported = ref.read(blocklistNotifierProvider.notifier).exportBatchText();
    await Clipboard.setData(ClipboardData(text: exported));
    if (!mounted) return;
    ref.read(inAppNotificationControllerProvider).showSuccessToast(
      text.batchExportCopied(count: state.entries.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.settings.blocklist;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    final state = ref.watch(blocklistNotifierProvider);
    final cache = ref.watch(blocklistCacheServiceProvider);
    final fwMode = ref.watch(FirewallPreferences.mode);
    final fwStatus = ref.watch(firewallNotifierProvider);
    final isHostFirewall = fwStatus.isHostFirewallBackend;

    final q = _searchQuery.trim().toLowerCase();
    final filtered = state.entries.where((e) {
      if (_kindFilter != null && e.kind != _kindFilter) return false;
      if (q.isNotEmpty) {
        final hay = '${e.value} ${e.displayValue} ${e.note}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList(growable: false);

    final actions = <Widget>[
      IconButton(
        key: const ValueKey('blocklist_refresh_stats_btn'),
        tooltip: t.pages.home.map.live.refreshNow,
        onPressed: _refreshingStats ? null : _refreshStats,
        icon: _refreshingStats
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.refresh_rounded),
      ),
      PopupMenuButton<String>(
        key: const ValueKey('blocklist_more_menu_btn'),
        icon: const Icon(Icons.more_vert_rounded),
        onSelected: (choice) {
          if (choice == 'import') {
            unawaited(_showBatchImportDialog(t));
          } else if (choice == 'export') {
            unawaited(_exportToClipboard(t));
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'import',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.file_upload_outlined, size: 20),
              title: Text(text.batchImport),
            ),
          ),
          PopupMenuItem(
            value: 'export',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.copy_all_rounded, size: 20),
              title: Text(text.batchExport),
            ),
          ),
        ],
      ),
      const Gap(4),
    ];

    return Scaffold(
      backgroundColor: widget.embedded ? Colors.transparent : null,
      appBar: widget.embedded
          ? null
          : AppBar(
              title: Text(text.title),
              actions: actions,
            ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('blocklist_add_fab'),
        onPressed: () => unawaited(_showAddDialog(t)),
        icon: const Icon(Icons.add_rounded),
        label: Text(t.pages.settings.firewall.addEntry),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: CustomScrollView(
            key: const ValueKey('blocklist_scroll_view'),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.embedded) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            text.title,
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        ...actions,
                      ],
                    ),
                    const Gap(6),
                  ],
                  // Summary + Rejection Mode Card
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color.alphaBlend(
                        semantic.danger.withValues(alpha: 0.06),
                        scheme.surfaceContainer,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.gpp_bad_rounded, color: semantic.danger, size: 22),
                              const Gap(10),
                              Expanded(
                                child: Text(
                                  text.summaryBadge(
                                    enabled: state.enabledCount,
                                    total: state.entries.length,
                                  ),
                                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              if (state.totalHits > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: semantic.danger.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    text.totalHits(hits: state.totalHits),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: semantic.danger,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const Gap(4),
                          Text(
                            text.subtitle,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          if (isHostFirewall && state.enabledIpCidrs.isNotEmpty) ...[
                            const Gap(6),
                            Row(
                              children: [
                                Icon(
                                  fwMode.isEnabled ? Icons.verified_user_rounded : Icons.shield_outlined,
                                  size: 14,
                                  color: fwMode.isEnabled ? semantic.success : scheme.onSurfaceVariant,
                                ),
                                const Gap(6),
                                Expanded(
                                  child: Text(
                                    text.firewallSyncHint(count: state.enabledIpCidrs.length),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: fwMode.isEnabled ? semantic.success : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                          const Gap(8),
                          Row(
                            children: [
                              Icon(Icons.memory_rounded, size: 15, color: scheme.primary),
                              const Gap(6),
                              Expanded(
                                child: Text(
                                  state.isRefreshingCache
                                      ? text.refreshingCache
                                      : text.cacheSummary(
                                          domains: cache.cachedDomainCount,
                                          asns: cache.cachedAsnCount,
                                          exempt: state.exemptIps.length,
                                        ),
                                  style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                              ),
                              TextButton.icon(
                                key: const ValueKey('blocklist_refresh_cache_btn'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                ),
                                onPressed: state.isRefreshingCache
                                    ? null
                                    : () => unawaited(
                                          ref
                                              .read(blocklistNotifierProvider.notifier)
                                              .refreshCachesInBackground(force: true),
                                        ),
                                icon: state.isRefreshingCache
                                    ? const SizedBox(
                                        width: 13,
                                        height: 13,
                                        child: CircularProgressIndicator(strokeWidth: 1.8),
                                      )
                                    : const Icon(Icons.sync_rounded, size: 15),
                                label: Text(text.refreshCache),
                              ),
                            ],
                          ),
                          const Gap(12),
                          Text(
                            text.rejectModeTitle,
                            style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const Gap(6),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<BlocklistRejectMode>(
                              key: const ValueKey('blocklist_reject_mode_segmented'),
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(
                                  value: BlocklistRejectMode.defaultReject,
                                  icon: const Icon(Icons.bolt_rounded, size: 16),
                                  label: Text(text.rejectModeFast, overflow: TextOverflow.ellipsis),
                                ),
                                ButtonSegment(
                                  value: BlocklistRejectMode.drop,
                                  icon: const Icon(Icons.visibility_off_rounded, size: 16),
                                  label: Text(text.rejectModeDrop, overflow: TextOverflow.ellipsis),
                                ),
                              ],
                              selected: {state.rejectMode},
                              onSelectionChanged: (sel) {
                                if (sel.isNotEmpty) {
                                  unawaited(
                                    ref.read(blocklistNotifierProvider.notifier).setRejectMode(sel.first),
                                  );
                                }
                              },
                            ),
                          ),
                          const Gap(6),
                          Text(
                            state.rejectMode == BlocklistRejectMode.drop
                                ? text.rejectModeDropHint
                                : text.rejectModeFastHint,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ),

                  const Gap(12),

                  if (state.recentBlockedEvents.isNotEmpty || state.blockedEventsTotal > 0) ...[
                    _RecentBlockedEventsCard(
                      events: state.recentBlockedEvents,
                      totalCount: state.blockedEventsTotal > 0
                          ? state.blockedEventsTotal
                          : state.recentBlockedEvents.length,
                      expanded: _eventsExpanded,
                      clearing: _clearingEvents,
                      onToggleExpanded: () => setState(() => _eventsExpanded = !_eventsExpanded),
                      onClear: _clearBlockedEvents,
                    ),
                    const Gap(12),
                  ],

                  // Search bar
                  TextField(
                    key: const ValueKey('blocklist_search_field'),
                    controller: _searchController,
                    onChanged: (val) => setState(() => _searchQuery = val),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                      hintText: text.searchHint,
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),

                  const Gap(10),

                  // Type filter chips
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _FilterChip(
                          label: '${text.filterAll} (${state.entries.length})',
                          selected: _kindFilter == null,
                          onTap: () => setState(() => _kindFilter = null),
                        ),
                        const Gap(6),
                        _FilterChip(
                          label: text.filterIp,
                          selected: _kindFilter == BlocklistEntryKind.ip,
                          onTap: () => setState(() => _kindFilter = BlocklistEntryKind.ip),
                        ),
                        const Gap(6),
                        _FilterChip(
                          label: text.filterCidr,
                          selected: _kindFilter == BlocklistEntryKind.cidr,
                          onTap: () => setState(() => _kindFilter = BlocklistEntryKind.cidr),
                        ),
                        const Gap(6),
                        _FilterChip(
                          label: text.filterDomain,
                          selected: _kindFilter == BlocklistEntryKind.domain,
                          onTap: () => setState(() => _kindFilter = BlocklistEntryKind.domain),
                        ),
                        const Gap(6),
                        _FilterChip(
                          label: text.filterSuffix,
                          selected: _kindFilter == BlocklistEntryKind.domainSuffix,
                          onTap: () => setState(() => _kindFilter = BlocklistEntryKind.domainSuffix),
                        ),
                        const Gap(6),
                        _FilterChip(
                          label: text.filterOrg,
                          selected: _kindFilter == BlocklistEntryKind.org,
                          onTap: () => setState(() => _kindFilter = BlocklistEntryKind.org),
                        ),
                        const Gap(6),
                        _FilterChip(
                          label: text.filterAsn,
                          selected: _kindFilter == BlocklistEntryKind.asn,
                          onTap: () => setState(() => _kindFilter = BlocklistEntryKind.asn),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          if (filtered.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.shield_outlined, size: 48, color: scheme.onSurfaceVariant.withValues(alpha: 0.45)),
                      const Gap(12),
                      Text(
                        text.emptyTitle,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const Gap(6),
                      Text(
                        text.emptySubtitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
              sliver: SliverList.separated(
                itemCount: filtered.length,
                separatorBuilder: (_, _) => const Gap(6),
                itemBuilder: (context, index) {
                  final entry = filtered[index];
                  return _BlocklistEntryTile(
                    key: ValueKey('blocklist_entry_${entry.id}'),
                    entry: entry,
                    onToggle: (val) => unawaited(
                      ref.read(blocklistNotifierProvider.notifier).toggleEntry(entry.id, val),
                    ),
                    onDelete: () => unawaited(
                      ref.read(blocklistNotifierProvider.notifier).removeEntry(entry.id),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _BlocklistEntryTile extends ConsumerWidget {
  const _BlocklistEntryTile({
    super.key,
    required this.entry,
    required this.onToggle,
    required this.onDelete,
  });

  final BlocklistEntry entry;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.settings.blocklist;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);

    final (kindLabel, kindColor) = switch (entry.kind) {
      BlocklistEntryKind.ip => (text.filterIp, semantic.danger),
      BlocklistEntryKind.cidr => (text.filterCidr, semantic.warning),
      BlocklistEntryKind.domain => (text.filterDomain, semantic.info),
      BlocklistEntryKind.domainSuffix => (text.filterSuffix, scheme.primary),
      BlocklistEntryKind.asn => (text.filterAsn, semantic.warning),
      BlocklistEntryKind.org => (text.filterOrg, scheme.tertiary),
    };

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: entry.enabled
              ? scheme.outlineVariant.withValues(alpha: 0.55)
              : scheme.outlineVariant.withValues(alpha: 0.25),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Builder(
          builder: (context) {
            final isCompact = MediaQuery.sizeOf(context).width < 460;
            final badge = Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
              decoration: BoxDecoration(
                color: kindColor.withValues(alpha: entry.enabled ? 0.14 : 0.06),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                kindLabel,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: entry.enabled ? kindColor : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            );
            final hasMeta =
                entry.note.isNotEmpty ||
                entry.hits > 0 ||
                entry.lastHitMs > 0 ||
                entry.cachedPrefixes.isNotEmpty;

            return Row(
              children: [
                if (!isCompact) ...[
                  badge,
                  const Gap(10),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.displayValue,
                        textDirection: TextDirection.ltr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                          color: entry.enabled ? scheme.onSurface : scheme.onSurfaceVariant,
                          decoration: entry.enabled ? null : TextDecoration.lineThrough,
                        ),
                      ),
                      if (isCompact || hasMeta) ...[
                        const Gap(3),
                        Wrap(
                          spacing: 8,
                          runSpacing: 3,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (isCompact) badge,
                            if (entry.cachedPrefixes.isNotEmpty)
                              Text(
                                text.cachedPrefixesBadge(count: entry.cachedPrefixes.length),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            if (entry.hits > 0)
                              Text(
                                text.hitsCount(hits: entry.hits),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: semantic.danger,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            if (entry.lastHitMs > 0)
                              Text(
                                _formatBlocklistTimestamp(entry.lastHitMs),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            if (entry.note.isNotEmpty)
                              Text(
                                entry.note,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const Gap(4),
                Switch.adaptive(
                  value: entry.enabled,
                  onChanged: onToggle,
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  tooltip: MaterialLocalizations.of(context).deleteButtonTooltip,
                  icon: Icon(Icons.delete_outline_rounded, size: 20, color: scheme.onSurfaceVariant),
                  onPressed: onDelete,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _AddBlocklistEntryDialog extends ConsumerStatefulWidget {
  const _AddBlocklistEntryDialog({
    required this.t,
    required this.issueText,
  });

  final Translations t;
  final String Function(Translations, BlocklistValidationIssue?, String?) issueText;

  @override
  ConsumerState<_AddBlocklistEntryDialog> createState() => _AddBlocklistEntryDialogState();
}

class _AddBlocklistEntryDialogState extends ConsumerState<_AddBlocklistEntryDialog> {
  final TextEditingController _valueCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();
  BlocklistEntryKind? _forcedKind;
  String? _errorMsg;
  bool _submitting = false;

  @override
  void dispose() {
    _valueCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.t.pages.settings.blocklist;
    return AlertDialog(
      key: const ValueKey('blocklist_add_dialog'),
      title: Text(text.addTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('blocklist_add_input'),
                controller: _valueCtrl,
                autofocus: true,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  hintText: text.addHint,
                  errorText: _errorMsg,
                  errorMaxLines: 3,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_errorMsg != null) setState(() => _errorMsg = null);
                },
              ),
              const Gap(10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: Text(text.kindAuto),
                    selected: _forcedKind == null,
                    onSelected: (_) => setState(() => _forcedKind = null),
                  ),
                  ChoiceChip(
                    label: Text(text.filterIp),
                    selected: _forcedKind == BlocklistEntryKind.ip,
                    onSelected: (_) => setState(() => _forcedKind = BlocklistEntryKind.ip),
                  ),
                  ChoiceChip(
                    label: Text(text.filterCidr),
                    selected: _forcedKind == BlocklistEntryKind.cidr,
                    onSelected: (_) => setState(() => _forcedKind = BlocklistEntryKind.cidr),
                  ),
                  ChoiceChip(
                    label: Text(text.filterDomain),
                    selected: _forcedKind == BlocklistEntryKind.domain,
                    onSelected: (_) => setState(() => _forcedKind = BlocklistEntryKind.domain),
                  ),
                  ChoiceChip(
                    label: Text(text.filterSuffix),
                    selected: _forcedKind == BlocklistEntryKind.domainSuffix,
                    onSelected: (_) => setState(() => _forcedKind = BlocklistEntryKind.domainSuffix),
                  ),
                  ChoiceChip(
                    label: Text(text.filterOrg),
                    selected: _forcedKind == BlocklistEntryKind.org,
                    onSelected: (_) => setState(() => _forcedKind = BlocklistEntryKind.org),
                  ),
                  ChoiceChip(
                    label: Text(text.filterAsn),
                    selected: _forcedKind == BlocklistEntryKind.asn,
                    onSelected: (_) => setState(() => _forcedKind = BlocklistEntryKind.asn),
                  ),
                ],
              ),
              const Gap(10),
              TextField(
                key: const ValueKey('blocklist_add_note'),
                controller: _noteCtrl,
                decoration: InputDecoration(
                  hintText: text.noteHint,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: Text(widget.t.common.cancel),
        ),
        FilledButton(
          key: const ValueKey('blocklist_add_submit_btn'),
          onPressed: _submitting
              ? null
              : () async {
                  setState(() {
                    _submitting = true;
                    _errorMsg = null;
                  });
                  final res = await ref.read(blocklistNotifierProvider.notifier).addEntry(
                        rawInput: _valueCtrl.text,
                        forcedKind: _forcedKind,
                        note: _noteCtrl.text,
                      );
                  if (!context.mounted) return;
                  if (res.added) {
                    if (res.exemptedProtectedTargets.isNotEmpty) {
                      ref.read(inAppNotificationControllerProvider).showInfoToast(
                        text.exemptNotice(targets: res.exemptedProtectedTargets.join(', ')),
                      );
                    }
                    Navigator.of(context).pop();
                  } else if (res.alreadyExists) {
                    setState(() {
                      _submitting = false;
                      _errorMsg = text.alreadyExists;
                    });
                  } else {
                    setState(() {
                      _submitting = false;
                      _errorMsg = widget.issueText(widget.t, res.issue, res.conflictDetail);
                    });
                  }
                },
          child: Text(widget.t.pages.settings.firewall.addEntry),
        ),
      ],
    );
  }
}

class _BatchImportBlocklistDialog extends ConsumerStatefulWidget {
  const _BatchImportBlocklistDialog({required this.t});

  final Translations t;

  @override
  ConsumerState<_BatchImportBlocklistDialog> createState() => _BatchImportBlocklistDialogState();
}

class _BatchImportBlocklistDialogState extends ConsumerState<_BatchImportBlocklistDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.t.pages.settings.blocklist;
    return AlertDialog(
      key: const ValueKey('blocklist_batch_import_dialog'),
      title: Text(text.batchImportTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: TextField(
          key: const ValueKey('blocklist_batch_import_input'),
          controller: _ctrl,
          maxLines: 8,
          minLines: 5,
          textDirection: TextDirection.ltr,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
          decoration: InputDecoration(
            hintText: text.batchImportHint,
            border: const OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(widget.t.common.cancel),
        ),
        FilledButton(
          key: const ValueKey('blocklist_batch_import_submit_btn'),
          onPressed: _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  final res = await ref.read(blocklistNotifierProvider.notifier).importBatchText(_ctrl.text);
                  if (!context.mounted) return;
                  Navigator.of(context).pop(res);
                },
          child: Text(text.batchImport),
        ),
      ],
    );
  }
}

String _formatBlocklistTimestamp(int epochMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
}

class _RecentBlockedEventsCard extends ConsumerWidget {
  const _RecentBlockedEventsCard({
    required this.events,
    required this.totalCount,
    required this.expanded,
    required this.clearing,
    required this.onToggleExpanded,
    required this.onClear,
  });

  final List<BlockedEventRecord> events;
  final int totalCount;
  final bool expanded;
  final bool clearing;
  final VoidCallback onToggleExpanded;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(translationsProvider).requireValue;
    final text = t.pages.settings.blocklist;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semantic = AppSemanticColors.of(context);
    final blocklistState = ref.watch(quickBlockedIpsProvider);
    final previewEvents = events.take(15).toList(growable: false);

    String kindShortLabel(BlocklistEntryKind kind) => switch (kind) {
          BlocklistEntryKind.ip => text.filterIp,
          BlocklistEntryKind.cidr => text.filterCidr,
          BlocklistEntryKind.domain => text.filterDomain,
          BlocklistEntryKind.domainSuffix => text.filterSuffix,
          BlocklistEntryKind.org => text.filterOrg,
          BlocklistEntryKind.asn => text.filterAsn,
        };

    Future<void> unblockFromEvent(List<ActiveBlockMatch> matches) async {
      if (matches.isEmpty) return;
      final controller = ref.read(quickIpBlocklistControllerProvider);
      final removed = await controller.unblockAllMatches(matches);
      if (removed <= 0 || !context.mounted) return;
      final first = matches.first;
      final label = '${kindShortLabel(first.kind)}: ${first.displayTarget}';
      ref.read(inAppNotificationControllerProvider).showInfoToast(
        text.unblockedEntryToast(target: label),
        action: (
          label: t.pages.home.map.live.blockIpUndo,
          onPressed: () {
            final notifier = ref.read(blocklistNotifierProvider.notifier);
            for (final m in matches) {
              unawaited(
                notifier.addEntry(
                  rawInput: m.value,
                  forcedKind: m.kind,
                  note: m.note,
                ),
              );
            }
          },
        ),
      );
    }

    return DecoratedBox(
      key: const ValueKey('blocklist_recent_events_card'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('blocklist_recent_events_toggle'),
            borderRadius: BorderRadius.circular(14),
            onTap: events.isEmpty ? null : onToggleExpanded,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.history_rounded, size: 18, color: semantic.danger),
                  const Gap(8),
                  Expanded(
                    child: Text(
                      text.recentBlocked(count: totalCount),
                      style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('blocklist_clear_events_btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: clearing ? null : onClear,
                    icon: clearing
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.delete_sweep_rounded, size: 16),
                    label: Text(t.common.clear),
                  ),
                  if (events.isNotEmpty)
                    Icon(
                      expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
          if (expanded && previewEvents.isNotEmpty) ...[
            Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final ev in previewEvents)
                    Builder(
                      builder: (context) {
                        final evMatches = blocklistState.resolveMatches(
                          destinationIp: ev.destinationIp,
                          host: ev.target,
                          rawRulePayload: ev.rulePayload,
                        );
                        final primaryMatch = evMatches.isNotEmpty ? evMatches.first : null;
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (ev.timestampMs > 0) ...[
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    _formatBlocklistTimestamp(ev.timestampMs),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      fontFamily: 'monospace',
                                      color: scheme.onSurfaceVariant,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                ),
                                const Gap(8),
                              ],
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      ev.destinationPort.isNotEmpty ? '${ev.target}:${ev.destinationPort}' : ev.target,
                                      textDirection: TextDirection.ltr,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        fontFamily: 'monospace',
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (primaryMatch != null || ev.processName.isNotEmpty) ...[
                                      const Gap(2),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        children: [
                                          if (primaryMatch != null)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: semantic.danger.withValues(alpha: 0.12),
                                                borderRadius: BorderRadius.circular(5),
                                              ),
                                              child: Text(
                                                '${kindShortLabel(primaryMatch.kind)} · ${primaryMatch.displayTarget}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.labelSmall?.copyWith(
                                                  color: semantic.danger,
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          if (ev.processName.isNotEmpty)
                                            Text(
                                              ev.processName,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (evMatches.isNotEmpty) ...[
                                const Gap(6),
                                TextButton(
                                  key: ValueKey('recent_blocked_unblock_${ev.id}'),
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    foregroundColor: semantic.success,
                                  ),
                                  onPressed: () => unawaited(unblockFromEvent(evMatches)),
                                  child: Text(
                                    text.unblockAction,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: semantic.success,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
