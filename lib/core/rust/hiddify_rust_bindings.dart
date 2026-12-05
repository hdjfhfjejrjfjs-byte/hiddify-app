// ignore_for_file: avoid_private_typedef_functions

part of 'hiddify_rust_ffi.dart';

typedef _AbiVersionNative = ffi.Uint32 Function();
typedef _AbiVersionDart = int Function();

typedef _FreeStringNative = ffi.Void Function(ffi.Pointer<Utf8>);
typedef _FreeStringDart = void Function(ffi.Pointer<Utf8>);

typedef _NoArgStrNative = ffi.Pointer<Utf8> Function();
typedef _NoArgStrDart = ffi.Pointer<Utf8> Function();

typedef _StrToStrNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);
typedef _StrToStrDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>);

typedef _Str2ToStrNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _Str2ToStrDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _StrToBoolNative = ffi.Int32 Function(ffi.Pointer<Utf8>);
typedef _StrToBoolDart = int Function(ffi.Pointer<Utf8>);

typedef _StrToI64Native = ffi.Int64 Function(ffi.Pointer<Utf8>);
typedef _StrToI64Dart = int Function(ffi.Pointer<Utf8>);

typedef _SizeToStrNative = ffi.Pointer<Utf8> Function(ffi.Size);
typedef _SizeToStrDart = ffi.Pointer<Utf8> Function(int);

typedef _VerifyPinnedCertNative =
    ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Size, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _VerifyPinnedCertDart =
    int Function(ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _VerifyFileSha256Native = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Uint64, ffi.Pointer<Utf8>);
typedef _VerifyFileSha256Dart = int Function(ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>);

typedef _SingleProxyConfigNative =
    ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Int64, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _SingleProxyConfigDart =
    ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, int, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _BytesToStrNative = ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _BytesToStrDart = ffi.Pointer<Utf8> Function(ffi.Pointer<ffi.Uint8>, int);

typedef _TelegramPayloadNative =
    ffi.Pointer<Utf8> Function(
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
    );
typedef _TelegramPayloadDart =
    ffi.Pointer<Utf8> Function(
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
    );

typedef _CrashExcerptNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Bool);
typedef _CrashExcerptDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, bool);

typedef _Str2ToBoolNative = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _Str2ToBoolDart = int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _BytesToBoolNative = ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _BytesToBoolDart = int Function(ffi.Pointer<ffi.Uint8>, int);

typedef _FormatRangeNative = ffi.Pointer<Utf8> Function(ffi.Bool, ffi.Int64, ffi.Bool, ffi.Int64);
typedef _FormatRangeDart = ffi.Pointer<Utf8> Function(bool, int, bool, int);

typedef _Str3ToStrNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _Str3ToStrDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _DupRuleNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Int64);
typedef _DupRuleDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, int);

typedef _StrU64ToStrNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Uint64);
typedef _StrU64ToStrDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, int);

typedef _I32ToI32Native = ffi.Int32 Function(ffi.Int32);
typedef _I32ToI32Dart = int Function(int);

typedef _I32PairToI32Native = ffi.Int32 Function(ffi.Int32, ffi.Int32);
typedef _I32PairToI32Dart = int Function(int, int);

typedef _MostTellingNative = ffi.Int32 Function(ffi.Pointer<ffi.Int32>, ffi.Size);
typedef _MostTellingDart = int Function(ffi.Pointer<ffi.Int32>, int);

typedef _I32PairToStrNative = ffi.Pointer<Utf8> Function(ffi.Int32, ffi.Int32);
typedef _I32PairToStrDart = ffi.Pointer<Utf8> Function(int, int);

typedef _NoArgBoolNative = ffi.Int32 Function();
typedef _NoArgBoolDart = int Function();

typedef _NoArgI64Native = ffi.Int64 Function();
typedef _NoArgI64Dart = int Function();

typedef _NoArgVoidNative = ffi.Void Function();
typedef _NoArgVoidDart = void Function();

typedef _Str2VoidNative = ffi.Void Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _Str2VoidDart = void Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _OwnFramesNative =
    ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Size);
typedef _OwnFramesDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, int);

typedef _AssembleDiagNative =
    ffi.Pointer<Utf8> Function(
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
    );
typedef _AssembleDiagDart =
    ffi.Pointer<Utf8> Function(
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
    );

typedef _CrashReasonOfNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Int64);
typedef _CrashReasonOfDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, int);

typedef _CoreGoneNative = ffi.Int32 Function(ffi.Int32, ffi.Pointer<Utf8>);
typedef _CoreGoneDart = int Function(int, ffi.Pointer<Utf8>);

typedef _ResolveNameNative =
    ffi.Pointer<Utf8> Function(
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
    );
typedef _ResolveNameDart =
    ffi.Pointer<Utf8> Function(
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
      ffi.Pointer<Utf8>,
    );

typedef _UpdateIntervalNative = ffi.Int64 Function(ffi.Pointer<Utf8>, ffi.Bool, ffi.Int64, ffi.Bool);
typedef _UpdateIntervalDart = int Function(ffi.Pointer<Utf8>, bool, int, bool);

typedef _NoArgU64Native = ffi.Uint64 Function();
typedef _NoArgU64Dart = int Function();

typedef _U64ToBoolNative = ffi.Int32 Function(ffi.Uint64);
typedef _U64ToBoolDart = int Function(int);

typedef _U64VoidNative = ffi.Void Function(ffi.Uint64);
typedef _U64VoidDart = void Function(int);

typedef _U64ToStrNative = ffi.Pointer<Utf8> Function(ffi.Uint64);
typedef _U64ToStrDart = ffi.Pointer<Utf8> Function(int);

typedef _StrI32ToStrNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, ffi.Int32);
typedef _StrI32ToStrDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>, int);

typedef _IsPortOpenNative = ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Uint16, ffi.Int32);
typedef _IsPortOpenDart = int Function(ffi.Pointer<Utf8>, int, int);

typedef _CoreProcessExitCallbackNative = ffi.Void Function(ffi.Int32);
typedef _CoreProcessOnExitNative =
    ffi.Int32 Function(ffi.Uint64, ffi.Pointer<ffi.NativeFunction<_CoreProcessExitCallbackNative>>);
typedef _CoreProcessOnExitDart =
    int Function(int, ffi.Pointer<ffi.NativeFunction<_CoreProcessExitCallbackNative>>);

class _Bindings {
  _Bindings(ffi.DynamicLibrary lib)
    : abiVersion = lib.lookupFunction<_AbiVersionNative, _AbiVersionDart>('hiddify_rust_abi_version'),
      freeString = lib.lookupFunction<_FreeStringNative, _FreeStringDart>('hiddify_rust_free_string'),
      generateIdentityJson = lib.lookupFunction<_NoArgStrNative, _NoArgStrDart>(
        'hiddify_crypto_generate_identity_json',
      ),
      loadOrCreateIdentityJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_crypto_load_or_create_identity_json',
      ),
      verifyPinnedCert = lib.lookupFunction<_VerifyPinnedCertNative, _VerifyPinnedCertDart>(
        'hiddify_crypto_verify_pinned_cert',
      ),
      generateProxySecret = lib.lookupFunction<_SizeToStrNative, _SizeToStrDart>(
        'hiddify_crypto_generate_proxy_secret',
      ),
      isValidSha256Digest = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>(
        'hiddify_crypto_is_valid_sha256_digest',
      ),
      verifyFileSha256 = lib.lookupFunction<_VerifyFileSha256Native, _VerifyFileSha256Dart>(
        'hiddify_crypto_verify_file_sha256',
      ),
      generateAlphanumericSecret = lib.lookupFunction<_SizeToStrNative, _SizeToStrDart>(
        'hiddify_crypto_generate_alphanumeric_secret',
      ),
      isUrl = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_url'),
      isPort = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_port'),
      isPortOrPortRange = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_port_or_port_range'),
      isProcessName = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_process_name'),
      isProcessPath = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_process_path'),
      isIpCidr = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_ip_cidr'),
      isDomain = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_domain'),
      isDomainSuffix = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_domain_suffix'),
      obscureIp = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_obscure_ip'),
      sanitizeTag = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_sanitize_tag'),
      stripStatusMark = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_strip_status_mark'),
      isInvalidProxyType = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_net_is_invalid_proxy_type'),
      splitScannerEndpointJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_split_scanner_endpoint_json',
      ),
      isLocalNetworkBytes = lib.lookupFunction<_BytesToBoolNative, _BytesToBoolDart>(
        'hiddify_net_is_local_network_bytes',
      ),
      fetchUrlJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_fetch_url_json'),
      isAdmin = lib.lookupFunction<_NoArgBoolNative, _NoArgBoolDart>('hiddify_net_is_admin'),
      needAdminBgServiceJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_need_admin_bg_service_json',
      ),
      ensureAdminBgServiceJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_ensure_admin_bg_service_json',
      ),
      setSystemProxyEnabledJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_set_system_proxy_enabled_json',
      ),
      createTask = lib.lookupFunction<_NoArgU64Native, _NoArgU64Dart>('hiddify_net_create_task'),
      cancelTask = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>('hiddify_net_cancel_task'),
      removeTask = lib.lookupFunction<_U64VoidNative, _U64VoidDart>('hiddify_net_remove_task'),
      taskProgressJson = lib.lookupFunction<_U64ToStrNative, _U64ToStrDart>('hiddify_net_task_progress_json'),
      downloadUpdateVerifiedJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_download_update_verified_json',
      ),
      phoneImportServerStartJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_net_phone_import_server_start_json',
      ),
      phoneImportServerPollJson = lib.lookupFunction<_U64ToStrNative, _U64ToStrDart>(
        'hiddify_net_phone_import_server_poll_json',
      ),
      phoneImportServerIsLocked = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>(
        'hiddify_net_phone_import_server_is_locked',
      ),
      phoneImportServerHandled = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>(
        'hiddify_net_phone_import_server_handled',
      ),
      phoneImportServerClose = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>(
        'hiddify_net_phone_import_server_close',
      ),
      lanFileServerStartJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_net_lan_file_server_start_json',
      ),
      lanFileServerPollJson = lib.lookupFunction<_U64ToStrNative, _U64ToStrDart>(
        'hiddify_net_lan_file_server_poll_json',
      ),
      lanFileServerClose = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>('hiddify_net_lan_file_server_close'),
      parseTvImportCode = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_parse_tv_import_code'),
      sendLinkToTv = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>('hiddify_net_send_link_to_tv'),
      appImageServiceStartJson = lib.lookupFunction<_StrI32ToStrNative, _StrI32ToStrDart>(
        'hiddify_net_appimage_service_start_json',
      ),
      appImageServiceIsRunning = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>(
        'hiddify_net_appimage_service_is_running',
      ),
      appImageServiceStop = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>('hiddify_net_appimage_service_stop'),
      coreProcessExecutablePath = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_core_process_executable_path',
      ),
      coreProcessStartJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_core_process_start_json'),
      coreProcessOnExit = lib.lookupFunction<_CoreProcessOnExitNative, _CoreProcessOnExitDart>(
        'hiddify_net_core_process_on_exit',
      ),
      coreProcessIsStopping = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>(
        'hiddify_net_core_process_is_stopping',
      ),
      coreProcessCrashReason = lib.lookupFunction<_U64ToStrNative, _U64ToStrDart>(
        'hiddify_net_core_process_crash_reason',
      ),
      coreProcessStop = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>('hiddify_net_core_process_stop'),
      coreProcessForget = lib.lookupFunction<_U64ToBoolNative, _U64ToBoolDart>('hiddify_net_core_process_forget'),
      sendSentryEnvelopeJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_send_sentry_envelope_json',
      ),
      parseIpInfoJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>('hiddify_net_parse_ip_info_json'),
      lookupIpInfoJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_lookup_ip_info_json'),
      fetchLatestReleaseJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_fetch_latest_release_json',
      ),
      fetchAutoSelectionJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_fetch_auto_selection_json',
      ),
      processCpuTimeUs = lib.lookupFunction<_NoArgI64Native, _NoArgI64Dart>('hiddify_net_process_cpu_time_us'),
      registerUrlProtocolJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_register_url_protocol_json',
      ),
      unregisterUrlProtocolJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_net_unregister_url_protocol_json',
      ),
      isPortOpen = lib.lookupFunction<_IsPortOpenNative, _IsPortOpenDart>('hiddify_net_is_port_open'),
      httpGetJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_http_get_json'),
      httpDownloadJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_net_http_download_json'),
      getLanIp = lib.lookupFunction<_NoArgStrNative, _NoArgStrDart>('hiddify_net_get_lan_ip'),
      profileProxiesJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_profile_proxies_json'),
      countProxies = lib.lookupFunction<_StrToI64Native, _StrToI64Dart>('hiddify_config_count_proxies'),
      countryOf = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_country_of'),
      flagOf = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_flag_of'),
      protocolName = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_protocol_name'),
      editableConfigJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_editable_config_json'),
      singleProxyConfig = lib.lookupFunction<_SingleProxyConfigNative, _SingleProxyConfigDart>(
        'hiddify_config_single_proxy_config',
      ),
      profileOverride = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>('hiddify_config_profile_override'),
      applyProfileOverride = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_config_apply_profile_override',
      ),
      parseOptionalRangeJson = lib.lookupFunction<_CrashExcerptNative, _CrashExcerptDart>(
        'hiddify_config_parse_optional_range_json',
      ),
      formatOptionalRange = lib.lookupFunction<_FormatRangeNative, _FormatRangeDart>(
        'hiddify_config_format_optional_range',
      ),
      extraSecurityMode = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_extra_security_mode'),
      keepTopHeader = lib.lookupFunction<_StrToI64Native, _StrToI64Dart>('hiddify_config_keep_top_header'),
      fragmentTricksJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_fragment_tricks_json'),
      keepOwnDnsJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>('hiddify_config_keep_own_dns_json'),
      mergeOptionsWithOverrideJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_config_merge_options_with_override_json',
      ),
      builtinRulePbJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>('hiddify_config_builtin_rule_pb_json'),
      builtinOfRuleName = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_builtin_of_rule_name'),
      withBuiltinsPbJson = lib.lookupFunction<_Str3ToStrNative, _Str3ToStrDart>('hiddify_config_with_builtins_pb_json'),
      duplicateRulePbJson = lib.lookupFunction<_DupRuleNative, _DupRuleDart>('hiddify_config_duplicate_rule_pb_json'),
      snapshotVpnJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>('hiddify_config_snapshot_vpn_json'),
      parseConfigOfflineJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_config_parse_offline_json'),
      stableProxyTagsJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_config_stable_proxy_tags_json',
      ),
      safeDecodeBase64 = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_profile_safe_decode_base64'),
      decodeBase64Title = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_profile_decode_base64_title'),
      filenameFromContentDisposition = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_filename_from_content_disposition',
      ),
      populateHeadersJson = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_profile_populate_headers_json',
      ),
      parseSubscriptionInfoJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_parse_subscription_info_json',
      ),
      detectProtocol = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_profile_detect_protocol'),
      parseLinkJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_profile_parse_link_json'),
      parseSimpleLinkJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_parse_simple_link_json',
      ),
      parseDeepLinkJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_profile_parse_deep_link_json'),
      generateSubShareLink = lib.lookupFunction<_Str2ToStrNative, _Str2ToStrDart>(
        'hiddify_profile_generate_sub_share_link',
      ),
      decodeTextBytes = lib.lookupFunction<_BytesToStrNative, _BytesToStrDart>('hiddify_profile_decode_text_bytes'),
      readZipText = lib.lookupFunction<_BytesToStrNative, _BytesToStrDart>('hiddify_profile_read_zip_text'),
      downloadProblemOfStatus = lib.lookupFunction<_I32ToI32Native, _I32ToI32Dart>(
        'hiddify_profile_download_problem_of_status',
      ),
      downloadProblemOfCore = lib.lookupFunction<_I32PairToI32Native, _I32PairToI32Dart>(
        'hiddify_profile_download_problem_of_core',
      ),
      downloadProblemMostTelling = lib.lookupFunction<_MostTellingNative, _MostTellingDart>(
        'hiddify_profile_download_problem_most_telling',
      ),
      downloadProblemMetaJson = lib.lookupFunction<_I32PairToStrNative, _I32PairToStrDart>(
        'hiddify_profile_download_problem_meta_json',
      ),
      resolveProfileName = lib.lookupFunction<_ResolveNameNative, _ResolveNameDart>(
        'hiddify_profile_resolve_profile_name',
      ),
      parseUpdateIntervalHours = lib.lookupFunction<_UpdateIntervalNative, _UpdateIntervalDart>(
        'hiddify_profile_parse_update_interval_hours',
      ),
      fetchAndPrepareRemoteAttemptJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_fetch_and_prepare_remote_attempt_json',
      ),
      finalizeDownloadedRemoteJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_finalize_downloaded_remote_json',
      ),
      prepareLocalProfileJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_prepare_local_json',
      ),
      expandLinksNativeJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_profile_expand_links_native_json',
      ),
      telegramPayload = lib.lookupFunction<_TelegramPayloadNative, _TelegramPayloadDart>(
        'hiddify_diagnostics_telegram_payload',
      ),
      windowsVersion = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_diagnostics_windows_version'),
      linuxDistroJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_diagnostics_linux_distro_json'),
      crashExcerptJson = lib.lookupFunction<_CrashExcerptNative, _CrashExcerptDart>(
        'hiddify_diagnostics_crash_excerpt_json',
      ),
      openLogFile = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>('hiddify_diagnostics_open_log_file'),
      isLogFileOpen = lib.lookupFunction<_NoArgBoolNative, _NoArgBoolDart>('hiddify_diagnostics_is_log_file_open'),
      writeLogLine = lib.lookupFunction<ffi.Void Function(ffi.Pointer<Utf8>), void Function(ffi.Pointer<Utf8>)>(
        'hiddify_diagnostics_write_log_line',
      ),
      closeLogFile = lib.lookupFunction<_NoArgVoidNative, _NoArgVoidDart>('hiddify_diagnostics_close_log_file'),
      writeTextToFile = lib.lookupFunction<_Str2ToBoolNative, _Str2ToBoolDart>(
        'hiddify_diagnostics_write_text_to_file',
      ),
      originOfStack = lib.lookupFunction<_Str3ToStrNative, _Str3ToStrDart>('hiddify_diagnostics_origin_of_stack'),
      ownStackFrames = lib.lookupFunction<_OwnFramesNative, _OwnFramesDart>('hiddify_diagnostics_own_stack_frames'),
      openAppCrashStore = lib.lookupFunction<_StrToBoolNative, _StrToBoolDart>(
        'hiddify_diagnostics_open_app_crash_store',
      ),
      recordAppCrash = lib.lookupFunction<_Str2VoidNative, _Str2VoidDart>('hiddify_diagnostics_record_app_crash'),
      listAppCrashFilesJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_diagnostics_list_app_crash_files_json',
      ),
      listFatalAppCrashReportsJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_diagnostics_list_fatal_app_crash_reports_json',
      ),
      scrubPreferencesJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_diagnostics_scrub_preferences_json',
      ),
      assemblePayloadJson = lib.lookupFunction<_AssembleDiagNative, _AssembleDiagDart>(
        'hiddify_diagnostics_assemble_payload_json',
      ),
      coreCrashHeadline = lib.lookupFunction<_StrToStrNative, _StrToStrDart>('hiddify_diagnostics_core_crash_headline'),
      coreCrashReasonOf = lib.lookupFunction<_CrashReasonOfNative, _CrashReasonOfDart>(
        'hiddify_diagnostics_core_crash_reason_of',
      ),
      isCoreGoneGrpcError = lib.lookupFunction<_CoreGoneNative, _CoreGoneDart>(
        'hiddify_diagnostics_is_core_gone_grpc_error',
      ),
      classifyCoreStartFailure = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_diagnostics_classify_core_start_failure',
      ),
      listCoreCrashReportsJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_diagnostics_list_core_crash_reports_json',
      ),
      exportDiagnosticsReportJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_diagnostics_export_report_json',
      ),
      firewallStatusJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_status_json',
      ),
      firewallApplyPolicyJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_apply_policy_json',
      ),
      firewallDisableJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_disable_json',
      ),
      firewallEmergencyResetJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_emergency_reset_json',
      ),
      firewallReconcileStartupJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_reconcile_startup_json',
      ),
      firewallPreviewRulesJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_preview_rules_json',
      ),
      firewallExtractEndpointsJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_extract_endpoints_json',
      ),
      firewallResolveEndpointsJson = lib.lookupFunction<_StrU64ToStrNative, _StrU64ToStrDart>(
        'hiddify_firewall_resolve_endpoints_json',
      ),
      firewallStopDaemonJson = lib.lookupFunction<_StrToStrNative, _StrToStrDart>(
        'hiddify_firewall_stop_daemon_json',
      );

  final _AbiVersionDart abiVersion;
  final _FreeStringDart freeString;
  final _NoArgStrDart generateIdentityJson;
  final _StrToStrDart loadOrCreateIdentityJson;
  final _VerifyPinnedCertDart verifyPinnedCert;
  final _SizeToStrDart generateProxySecret;
  final _StrToBoolDart isValidSha256Digest;
  final _VerifyFileSha256Dart verifyFileSha256;
  final _SizeToStrDart generateAlphanumericSecret;

  final _StrToBoolDart isUrl;
  final _StrToBoolDart isPort;
  final _StrToBoolDart isPortOrPortRange;
  final _StrToBoolDart isProcessName;
  final _StrToBoolDart isProcessPath;
  final _StrToBoolDart isIpCidr;
  final _StrToBoolDart isDomain;
  final _StrToBoolDart isDomainSuffix;
  final _StrToStrDart obscureIp;
  final _StrToStrDart sanitizeTag;
  final _StrToStrDart stripStatusMark;
  final _StrToBoolDart isInvalidProxyType;
  final _StrToStrDart splitScannerEndpointJson;
  final _BytesToBoolDart isLocalNetworkBytes;
  final _StrToStrDart fetchUrlJson;
  final _NoArgBoolDart isAdmin;
  final _StrToStrDart needAdminBgServiceJson;
  final _StrToStrDart ensureAdminBgServiceJson;
  final _StrToStrDart setSystemProxyEnabledJson;
  final _NoArgU64Dart createTask;
  final _U64ToBoolDart cancelTask;
  final _U64VoidDart removeTask;
  final _U64ToStrDart taskProgressJson;
  final _StrToStrDart downloadUpdateVerifiedJson;
  final _Str2ToStrDart phoneImportServerStartJson;
  final _U64ToStrDart phoneImportServerPollJson;
  final _U64ToBoolDart phoneImportServerIsLocked;
  final _U64ToBoolDart phoneImportServerHandled;
  final _U64ToBoolDart phoneImportServerClose;
  final _Str2ToStrDart lanFileServerStartJson;
  final _U64ToStrDart lanFileServerPollJson;
  final _U64ToBoolDart lanFileServerClose;
  final _StrToStrDart parseTvImportCode;
  final _Str2ToStrDart sendLinkToTv;
  final _StrI32ToStrDart appImageServiceStartJson;
  final _U64ToBoolDart appImageServiceIsRunning;
  final _U64ToBoolDart appImageServiceStop;
  final _StrToStrDart coreProcessExecutablePath;
  final _StrToStrDart coreProcessStartJson;
  final _CoreProcessOnExitDart coreProcessOnExit;
  final _U64ToBoolDart coreProcessIsStopping;
  final _U64ToStrDart coreProcessCrashReason;
  final _U64ToBoolDart coreProcessStop;
  final _U64ToBoolDart coreProcessForget;
  final _StrToStrDart sendSentryEnvelopeJson;
  final _Str2ToStrDart parseIpInfoJson;
  final _StrToStrDart lookupIpInfoJson;
  final _StrToStrDart fetchLatestReleaseJson;
  final _StrToStrDart fetchAutoSelectionJson;
  final _NoArgI64Dart processCpuTimeUs;
  final _StrToStrDart registerUrlProtocolJson;
  final _StrToStrDart unregisterUrlProtocolJson;
  final _IsPortOpenDart isPortOpen;
  final _StrToStrDart httpGetJson;
  final _StrToStrDart httpDownloadJson;
  final _NoArgStrDart getLanIp;

  final _StrToStrDart profileProxiesJson;
  final _StrToI64Dart countProxies;
  final _StrToStrDart countryOf;
  final _StrToStrDart flagOf;
  final _StrToStrDart protocolName;
  final _StrToStrDart editableConfigJson;
  final _SingleProxyConfigDart singleProxyConfig;
  final _Str2ToStrDart profileOverride;
  final _Str2ToStrDart applyProfileOverride;
  final _CrashExcerptDart parseOptionalRangeJson;
  final _FormatRangeDart formatOptionalRange;
  final _StrToStrDart extraSecurityMode;
  final _StrToI64Dart keepTopHeader;
  final _StrToStrDart fragmentTricksJson;
  final _Str2ToStrDart keepOwnDnsJson;
  final _Str2ToStrDart mergeOptionsWithOverrideJson;
  final _Str2ToStrDart builtinRulePbJson;
  final _StrToStrDart builtinOfRuleName;
  final _Str3ToStrDart withBuiltinsPbJson;
  final _DupRuleDart duplicateRulePbJson;
  final _Str2ToStrDart snapshotVpnJson;
  final _StrToStrDart parseConfigOfflineJson;
  final _Str2ToStrDart stableProxyTagsJson;

  final _StrToStrDart safeDecodeBase64;
  final _StrToStrDart decodeBase64Title;
  final _StrToStrDart filenameFromContentDisposition;
  final _Str2ToStrDart populateHeadersJson;
  final _StrToStrDart parseSubscriptionInfoJson;
  final _StrToStrDart detectProtocol;
  final _StrToStrDart parseLinkJson;
  final _StrToStrDart parseSimpleLinkJson;
  final _StrToStrDart parseDeepLinkJson;
  final _Str2ToStrDart generateSubShareLink;
  final _BytesToStrDart decodeTextBytes;
  final _BytesToStrDart readZipText;
  final _I32ToI32Dart downloadProblemOfStatus;
  final _I32PairToI32Dart downloadProblemOfCore;
  final _MostTellingDart downloadProblemMostTelling;
  final _I32PairToStrDart downloadProblemMetaJson;
  final _ResolveNameDart resolveProfileName;
  final _UpdateIntervalDart parseUpdateIntervalHours;
  final _StrToStrDart fetchAndPrepareRemoteAttemptJson;
  final _StrToStrDart finalizeDownloadedRemoteJson;
  final _StrToStrDart prepareLocalProfileJson;
  final _StrToStrDart expandLinksNativeJson;

  final _TelegramPayloadDart telegramPayload;
  final _StrToStrDart windowsVersion;
  final _StrToStrDart linuxDistroJson;
  final _CrashExcerptDart crashExcerptJson;
  final _StrToBoolDart openLogFile;
  final _NoArgBoolDart isLogFileOpen;
  final void Function(ffi.Pointer<Utf8>) writeLogLine;
  final _NoArgVoidDart closeLogFile;
  final _Str2ToBoolDart writeTextToFile;
  final _Str3ToStrDart originOfStack;
  final _OwnFramesDart ownStackFrames;
  final _StrToBoolDart openAppCrashStore;
  final _Str2VoidDart recordAppCrash;
  final _StrToStrDart listAppCrashFilesJson;
  final _StrToStrDart listFatalAppCrashReportsJson;
  final _StrToStrDart scrubPreferencesJson;
  final _AssembleDiagDart assemblePayloadJson;
  final _StrToStrDart coreCrashHeadline;
  final _CrashReasonOfDart coreCrashReasonOf;
  final _CoreGoneDart isCoreGoneGrpcError;
  final _StrToStrDart classifyCoreStartFailure;
  final _StrToStrDart listCoreCrashReportsJson;
  final _StrToStrDart exportDiagnosticsReportJson;

  final _StrToStrDart firewallStatusJson;
  final _StrToStrDart firewallApplyPolicyJson;
  final _StrToStrDart firewallDisableJson;
  final _StrToStrDart firewallEmergencyResetJson;
  final _StrToStrDart firewallReconcileStartupJson;
  final _StrToStrDart firewallPreviewRulesJson;
  final _StrToStrDart firewallExtractEndpointsJson;
  final _StrU64ToStrDart firewallResolveEndpointsJson;
  final _StrToStrDart firewallStopDaemonJson;
}
