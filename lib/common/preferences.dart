import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/boot_record.dart';
import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/future.dart';
import 'package:fl_clash/common/print.dart';
import 'package:fl_clash/common/string.dart';
import 'package:fl_clash/common/system_dns.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Preferences {
  static Preferences? _instance;
  var _store = ResolveOnce(_open);

  Future<bool> get isInit async => await _store.value != null;

  Preferences._internal();

  static Future<SharedPreferences?> _open() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  Future<void> rebind() async {
    _store = ResolveOnce(_open);
    await _store.value;
  }

  factory Preferences() {
    _instance ??= Preferences._internal();
    return _instance!;
  }

  Future<int> getVersion() async {
    final preferences = await _store.value;
    return preferences?.getInt('version') ?? 0;
  }

  Future<void> setVersion(int version) async {
    final preferences = await _store.value;
    await preferences?.setInt('version', version);
  }

  Future<int> getUpgradeVersion() async {
    final preferences = await _store.value;
    return preferences?.getInt('upgradeVersion') ?? 0;
  }

  Future<void> setUpgradeVersion(int version) async {
    final preferences = await _store.value;
    await preferences?.setInt('upgradeVersion', version);
  }

  /// Keeps the `setupParams` an older app saved: until the Core has saved an
  /// apply of its own, an Android start without Flutter runs those.
  Future<void> saveShareState(SharedState shareState) async {
    final preferences = await _store.value;
    if (preferences == null) return;
    final state = shareState.toJson();
    try {
      if (json.decode(preferences.getString(sharedStateKey) ?? '{}') case {
        'setupParams': final Object params,
      }) {
        state['setupParams'] = params;
      }
    } on FormatException catch (e) {
      commonPrint.log(
        'shared state: invalid JSON: $e',
        logLevel: LogLevel.warning,
      );
    }
    await preferences.setString(sharedStateKey, json.encode(state));
  }

  /// Stored apart from the config, so a backup never carries it and a
  /// restored install makes its own.
  Future<String> getHostCredential() async {
    final preferences = await _store.value;
    final stored = preferences?.getString(hostCredentialKey);
    if (stored != null && stored.isNotEmpty) {
      return stored;
    }
    final created = '${generateRandomSecret(16)}:${generateRandomSecret(32)}';
    await preferences?.setString(hostCredentialKey, created);
    return created;
  }

  Future<Map<String, Object?>?> getConfigMap() async {
    try {
      final preferences = await _store.value;
      final configString = preferences?.getString(configKey);
      if (configString == null) return null;
      final Map<String, Object?>? configMap = json.decode(configString);
      return configMap;
    } catch (e) {
      commonPrint.log(
        'getConfigMap error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<Map<String, Object?>?> getClashConfigMap() async {
    try {
      final preferences = await _store.value;
      final clashConfigString = preferences?.getString(clashConfigKey);
      if (clashConfigString == null) return null;
      return json.decode(clashConfigString);
    } catch (e) {
      commonPrint.log(
        'getClashConfigMap error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> clearClashConfig() async {
    try {
      final preferences = await _store.value;
      await preferences?.remove(clashConfigKey);
      return;
    } catch (e) {
      commonPrint.log(
        'clearClashConfig error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return;
    }
  }

  Future<bool> saveConfig(Config config) async {
    final preferences = await _store.value;
    return preferences?.setString(configKey, json.encode(config)) ?? false;
  }

  Future<SystemDnsRecord?> getSystemDnsRecord() async {
    try {
      final sharedPreferencesIns = await _store.value;
      final raw = sharedPreferencesIns?.getString(systemDnsRecordKey);
      if (raw == null) {
        return null;
      }
      return SystemDnsRecord.fromJson(json.decode(raw));
    } catch (e) {
      commonPrint.log(
        'getSystemDnsRecord error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> clearSystemDnsRecord() async {
    final sharedPreferencesIns = await _store.value;
    await sharedPreferencesIns?.remove(systemDnsRecordKey);
  }

  Future<BootRecord?> getBootRecord() async {
    try {
      final sharedPreferencesIns = await _store.value;
      final raw = sharedPreferencesIns?.getString(bootRecordKey);
      if (raw == null) {
        return null;
      }
      return BootRecord.fromJson(json.decode(raw));
    } catch (e) {
      commonPrint.log(
        'getBootRecord error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> saveBootRecord(BootRecord record) async {
    final sharedPreferencesIns = await _store.value;
    await sharedPreferencesIns?.setString(bootRecordKey, json.encode(record));
  }

  /// Delay results kept per profile, so they survive a restart and a profile
  /// switch until the next test replaces them.
  Future<DelayMap> getDelayMap(int? profileId) async {
    if (profileId == null) {
      return {};
    }
    final sharedPreferencesIns = await _store.value;
    final stored = _decodeDelayMaps(
      sharedPreferencesIns?.getString(delayMapKey),
    );
    return stored['$profileId'] ?? {};
  }

  Future<void> saveDelayMap(int profileId, DelayMap delayMap) async {
    try {
      final sharedPreferencesIns = await _store.value;
      if (sharedPreferencesIns == null) return;
      final stored = _decodeDelayMaps(
        sharedPreferencesIns.getString(delayMapKey),
      );
      if (delayMap.isEmpty) {
        stored.remove('$profileId');
      } else {
        stored['$profileId'] = delayMap;
      }
      await sharedPreferencesIns.setString(delayMapKey, json.encode(stored));
    } catch (e) {
      commonPrint.log(
        'saveDelayMap error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
    }
  }

  Map<String, DelayMap> _decodeDelayMaps(String? raw) {
    if (raw == null) {
      return {};
    }
    try {
      final decoded = json.decode(raw);
      if (decoded is! Map) {
        return {};
      }
      final result = <String, DelayMap>{};
      for (final profile in decoded.entries) {
        if (profile.value is! Map) continue;
        final delayMap = <String, Map<String, int?>>{};
        for (final url in (profile.value as Map).entries) {
          if (url.value is! Map) continue;
          final delays = <String, int?>{};
          for (final delay in (url.value as Map).entries) {
            final value = delay.value;
            if (value == null || value is num) {
              delays['${delay.key}'] = (value as num?)?.toInt();
            }
          }
          delayMap['${url.key}'] = delays;
        }
        result['${profile.key}'] = delayMap;
      }
      return result;
    } catch (e) {
      commonPrint.log(
        'delay map: invalid JSON: $e',
        logLevel: LogLevel.warning,
      );
      return {};
    }
  }

  Future<void> clearPreferences() async {
    final sharedPreferencesIns = await _store.value;
    await sharedPreferencesIns?.clear();
  }
}

final preferences = Preferences();
