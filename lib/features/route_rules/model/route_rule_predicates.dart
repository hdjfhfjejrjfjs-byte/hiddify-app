import 'package:hiddify/hiddifycore/generated/v2/config/route_rule.pb.dart';

/// Stable name for legacy quick IP blocking routing rules migrated into the Global Blocklist.
const String kQuickIpBlocklistRuleName = 'IP Blocklist';

/// Stable name for legacy quick domain-blocking routing rules migrated into the Global Blocklist.
const String kQuickDomainBlocklistRuleName = 'Domain Blocklist';

/// Returns `true` when [rule] mixes IP conditions and domain conditions in the same rule,
/// which sing-box evaluates as logical AND and skips DNS blocking for.
bool ruleMixesIpAndDomainConditions(Rule rule) {
  final hasIp = rule.ipCidrs.isNotEmpty || rule.sourceIpCidrs.isNotEmpty;
  final hasDomain = rule.domains.isNotEmpty ||
      rule.domainSuffixes.isNotEmpty ||
      rule.domainKeywords.isNotEmpty ||
      rule.domainRegexes.isNotEmpty;
  return hasIp && hasDomain;
}
