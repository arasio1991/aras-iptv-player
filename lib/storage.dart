import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'models.dart';

/// Securely stores Xtream/M3U logins (Android EncryptedSharedPreferences).
/// Nothing is ever hard-coded in the app.
///
/// v1.4: multiple accounts. The list lives under `xt_accounts_v1` as
/// JSON; `xt_active_index` marks the active one. Old single-account
/// keys (xt_server / xt_username / xt_password) are migrated into the
/// list on first read and then deleted.
class CredStorage {
  static const _storage = FlutterSecureStorage();
  static const _kAccounts = 'xt_accounts_v1';
  static const _kActive = 'xt_active_index';

  // Legacy single-account keys (pre-v1.4).
  static const _kServer = 'xt_server';
  static const _kUsername = 'xt_username';
  static const _kPassword = 'xt_password';

  static Future<List<SavedAccount>> loadAll() async {
    final raw = await _storage.read(key: _kAccounts);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final list = decoded
              .whereType<Map>()
              .map((m) => SavedAccount.fromJson(
                  Map<String, dynamic>.from(m)))
              .toList();
          if (list.isNotEmpty) return list;
        }
      } catch (_) {
        // Corrupt list: fall through to legacy migration below.
      }
    }
    // Legacy migration: a single pre-v1.4 account becomes the list.
    final server = await _storage.read(key: _kServer);
    final username = await _storage.read(key: _kUsername);
    final password = await _storage.read(key: _kPassword);
    if (server != null &&
        username != null &&
        password != null &&
        server.isNotEmpty &&
        username.isNotEmpty &&
        password.isNotEmpty) {
      final migrated = [
        SavedAccount(
          kind: 'xtream',
          server: server,
          username: username,
          password: password,
        ),
      ];
      await _persist(migrated, 0);
      await _storage.delete(key: _kServer);
      await _storage.delete(key: _kUsername);
      await _storage.delete(key: _kPassword);
      return migrated;
    }
    return [];
  }

  /// The active account's playlist source, or null when none is saved.
  static Future<PlaylistSource?> loadActive() async {
    final accounts = await loadAll();
    if (accounts.isEmpty) return null;
    final index = await activeIndex();
    final safe = index.clamp(0, accounts.length - 1);
    return accounts[safe].toSource();
  }

  static Future<int> activeIndex() async {
    final raw = await _storage.read(key: _kActive);
    return int.tryParse(raw ?? '') ?? 0;
  }

  /// Adds a new account or updates the matching one (same server +
  /// username, or same M3U url) and makes it the active account.
  static Future<void> saveAccount(SavedAccount account) async {
    final accounts = await loadAll();
    final at = accounts.indexWhere(
      (a) => a.identityKey == account.identityKey,
    );
    if (at >= 0) {
      accounts[at] = account;
      await _persist(accounts, at);
    } else {
      accounts.add(account);
      await _persist(accounts, accounts.length - 1);
    }
  }

  static Future<void> setActive(int index) async {
    final accounts = await loadAll();
    if (accounts.isEmpty) return;
    await _persist(accounts, index.clamp(0, accounts.length - 1));
  }

  /// v3.1.7 — QR TV login: replaces the whole account list at once
  /// (the TV receives every account from the phone) and marks
  /// [activeIndex] active.
  static Future<void> replaceAll(
      List<SavedAccount> accounts, int activeIndex) async {
    if (accounts.isEmpty) return;
    await _persist(accounts, activeIndex.clamp(0, accounts.length - 1));
  }

  /// Removes the account at [index]. Callers must not remove the last
  /// remaining account without adding another first.
  static Future<void> removeAccount(int index) async {
    final accounts = await loadAll();
    if (index < 0 || index >= accounts.length) return;
    accounts.removeAt(index);
    var active = await activeIndex();
    if (active == index) {
      active = 0;
    } else if (active > index) {
      active -= 1;
    }
    if (accounts.isEmpty) {
      await _storage.delete(key: _kAccounts);
      await _storage.delete(key: _kActive);
      return;
    }
    await _persist(accounts, active.clamp(0, accounts.length - 1));
  }

  static Future<void> _persist(List<SavedAccount> accounts, int active) async {
    await _storage.write(
      key: _kAccounts,
      value: jsonEncode(accounts.map((a) => a.toJson()).toList()),
    );
    await _storage.write(key: _kActive, value: active.toString());
  }

  // --- Backwards-compatible single-account helpers ---

  static Future<void> save(XtreamAccount account) async {
    await saveAccount(SavedAccount.xtream(account));
  }

  static Future<XtreamAccount?> load() async {
    final active = await loadActive();
    return active is XtreamAccount ? active : null;
  }

  static Future<void> clear() async {
    await _storage.deleteAll();
  }
}

/// OMDb API key (v3.0): the free key the user signs up for at
/// omdbapi.com/apikey.aspx, typed in Settings. Stored in secure
/// storage like the accounts — never in committed source. This is
/// the RUNTIME key path; the build-time path is the
/// `--dart-define=OMDB_API_KEY=...` define fed in CI from the
/// `OMDB_API_KEY` GitHub Actions secret. The runtime key wins when
/// both are set (see [RatingsService.effectiveKey]).
class OmdbKeyStore {
  static const _storage = FlutterSecureStorage();
  static const _kOmdbKey = 'omdb_api_key';

  static Future<String?> read() => _storage.read(key: _kOmdbKey);

  static Future<void> save(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _kOmdbKey);
    } else {
      await _storage.write(key: _kOmdbKey, value: trimmed);
    }
  }

  static Future<void> clear() => _storage.delete(key: _kOmdbKey);
}

/// App settings (v1.4, auto-refresh toggle removed in v1.6):
/// stream format preference only. Stored as one JSON blob in
/// secure storage.
class SettingsStore {
  static const _storage = FlutterSecureStorage();
  static const _kSettings = 'app_settings_v1';

  static Future<AppSettings> load() async {
    try {
      final raw = await _storage.read(key: _kSettings);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return AppSettings.fromJson(decoded);
        }
        if (decoded is Map) {
          return AppSettings.fromJson(Map<String, dynamic>.from(decoded));
        }
      }
    } catch (_) {
      // Corrupt settings: fall through to defaults.
    }
    return const AppSettings();
  }

  static Future<void> save(AppSettings settings) async {
    await _storage.write(
      key: _kSettings,
      value: jsonEncode(settings.toJson()),
    );
  }
}
