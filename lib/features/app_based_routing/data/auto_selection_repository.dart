import 'dart:isolate';

import 'package:hiddify/core/http_client/http_client_provider.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_mode.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

enum AutoSelectionResult { success, failure, notFound }

abstract interface class AutoSelectionRepository {
  Future<(Set<String>?, AutoSelectionResult)> getByAppProxyMode({required AppProxyMode mode, required Region region});
}

class AutoSelectionRepositoryImpl with AppLogger implements AutoSelectionRepository {
  AutoSelectionRepositoryImpl({required Ref ref}) : _ref = ref;
  final Ref _ref;

  static Future<Map<String, dynamic>> _fetchAutoSelectionInIsolate(Map<String, dynamic> request) =>
      Isolate.run(() => hiddifyRust.require(hiddifyRust.fetchAutoSelection(request), 'fetchAutoSelection'));

  @override
  Future<(Set<String>?, AutoSelectionResult)> getByAppProxyMode({
    required AppProxyMode mode,
    required Region region,
  }) async {
    try {
      final http = _ref.read(httpClientProvider);
      final request = <String, dynamic>{
        'mode': mode.name,
        'region': region.name,
        'userAgent': http.userAgent,
        'proxyPort': http.port,
        'proxySecret': http.secret,
        'timeoutMs': 15000,
      };
      final outcome = await _fetchAutoSelectionInIsolate(request);
      switch (outcome['status']) {
        case 'success':
          final pkgs = {for (final p in (outcome['packages'] as List<dynamic>? ?? const [])) p as String};
          if (pkgs.isEmpty) return (null, AutoSelectionResult.notFound);
          return (pkgs, AutoSelectionResult.success);
        case 'not_found':
          return (null, AutoSelectionResult.notFound);
        default:
          loggy.error("Auto selection failed: ${outcome['error']}");
          return (null, AutoSelectionResult.failure);
      }
    } catch (e, st) {
      loggy.error("Failed to fetch auto selection with unexpected error", e, st);
      return (null, AutoSelectionResult.failure);
    }
  }
}
