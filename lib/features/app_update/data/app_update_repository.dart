import 'dart:isolate';

import 'package:fpdart/fpdart.dart';
import 'package:hiddify/core/http_client/native_http_client.dart';
import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/core/rust/hiddify_rust.dart';
import 'package:hiddify/core/utils/exception_handler.dart';
import 'package:hiddify/features/app_update/model/app_update_failure.dart';
import 'package:hiddify/features/app_update/model/remote_version_entity.dart';
import 'package:hiddify/utils/utils.dart';

abstract interface class AppUpdateRepository {
  TaskEither<AppUpdateFailure, RemoteVersionEntity> getLatestVersion({
    bool includePreReleases = false,
    Release release = Release.general,
  });
}

class AppUpdateRepositoryImpl with ExceptionHandler, InfraLogger implements AppUpdateRepository {
  AppUpdateRepositoryImpl({required this.httpClient});

  final NativeHttpClient httpClient;

  static Future<Map<String, dynamic>> _fetchLatestReleaseInIsolate(Map<String, dynamic> request) =>
      Isolate.run(() => hiddifyRust.require(hiddifyRust.fetchLatestRelease(request), 'fetchLatestRelease'));

  @override
  TaskEither<AppUpdateFailure, RemoteVersionEntity> getLatestVersion({
    bool includePreReleases = false,
    Release release = Release.general,
  }) {
    return exceptionHandler(() async {
      if (!release.allowCustomUpdateChecker) {
        throw Exception("custom update checkers are not supported");
      }
      final request = <String, dynamic>{
        'url': Constants.githubReleasesApiUrl,
        'includePreReleases': includePreReleases,
        'userAgent': httpClient.userAgent,
        'proxyPort': httpClient.port,
        'proxySecret': httpClient.secret,
        'timeoutMs': 15000,
      };
      final outcome = await _fetchLatestReleaseInIsolate(request);
      if (outcome['ok'] != true || outcome['release'] is! Map<String, dynamic>) {
        loggy.warning("failed to fetch latest version info: ${outcome['error']}");
        return left(const AppUpdateFailure.unexpected());
      }
      return right(_releaseFromRust(outcome['release'] as Map<String, dynamic>));
    }, AppUpdateFailure.unexpected);
  }

  static RemoteVersionEntity _releaseFromRust(Map<String, dynamic> json) {
    final rawAssets = json['assets'] as List<dynamic>? ?? const [];
    final assets = [
      for (final item in rawAssets)
        if (item is Map<String, dynamic>)
          ReleaseAsset(
            name: item['name'] as String,
            url: item['url'] as String,
            size: ((item['size'] ?? 0) as num).toInt(),
            digest: item['digest'] as String?,
          ),
    ];
    final flavorName = json['flavor'] as String? ?? Environment.prod.name;
    return RemoteVersionEntity(
      version: json['version'] as String,
      buildNumber: (json['buildNumber'] as String?) ?? '',
      releaseTag: json['releaseTag'] as String,
      preRelease: (json['preRelease'] as bool?) ?? false,
      url: json['url'] as String,
      publishedAt: DateTime.parse(json['publishedAt'] as String),
      flavor: flavorName == Environment.dev.name ? Environment.dev : Environment.prod,
      assets: assets,
      changelog: json['changelog'] as String?,
    );
  }
}
