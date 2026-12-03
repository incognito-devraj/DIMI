import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/update_service.dart';

/// Shared update availability for Home and Settings. Checking and downloading
/// remain owned by the existing UpdateService and UpdateScreen.
class UpdateAvailabilityController extends ChangeNotifier {
  UpdateAvailabilityController._();

  static final instance = UpdateAvailabilityController._();

  static const _lastCheckKey = 'dimi.update.last_check_at.v1';
  static const _cachedResultKey = 'dimi.update.cached_result.v1';
  static const _successCooldown = Duration(hours: 12);
  static const _errorCooldown = Duration(minutes: 15);

  UpdateResult? _result;
  Future<UpdateResult>? _checkInFlight;
  DateTime? _lastCheckedAt;

  UpdateResult? get result => _result;
  bool get isChecking => _checkInFlight != null;
  bool get hasUpdate =>
      _checkInFlight == null && _result is UpdateResultAvailable;

  /// Automatic Home checks use the persisted per-install cooldown.
  Future<UpdateResult> checkIfNeeded() {
    final activeCheck = _checkInFlight;
    if (activeCheck != null) return activeCheck;
    final lastChecked = _lastCheckedAt;
    final result = _result;
    if (lastChecked != null && result != null && !_cooldownExpired(result)) {
      return Future.value(result);
    }

    final check = _loadCachedResultOrCheck();
    _checkInFlight = check;
    notifyListeners();
    return check;
  }

  /// Called by the existing Settings updater's explicit Check/Check Again
  /// actions, so user-requested checks are never delayed by the cooldown.
  Future<UpdateResult> refresh() {
    final activeCheck = _checkInFlight;
    if (activeCheck != null) return activeCheck;

    final check = _runAndStoreCheck();
    _checkInFlight = check;
    notifyListeners();
    return check;
  }

  bool _cooldownExpired(UpdateResult result) {
    final lastChecked = _lastCheckedAt;
    if (lastChecked == null) return true;
    final cooldown = result is UpdateResultError
        ? _errorCooldown
        : _successCooldown;
    return DateTime.now().difference(lastChecked) >= cooldown;
  }

  Future<UpdateResult> _loadCachedResultOrCheck() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final checkedMillis = prefs.getInt(_lastCheckKey);
      final cachedJson = prefs.getString(_cachedResultKey);
      if (checkedMillis != null && cachedJson != null) {
        final checkedAt = DateTime.fromMillisecondsSinceEpoch(checkedMillis);
        final cachedResult = _decodeResult(cachedJson);
        if (cachedResult != null) {
          _lastCheckedAt = checkedAt;
          if (!_cooldownExpired(cachedResult)) {
            _result = cachedResult;
            _finishCheck();
            return cachedResult;
          }
        }
      }
    } catch (_) {
      // Preference read failures should not prevent checking the release feed.
    }
    return _runAndStoreCheck();
  }

  Future<UpdateResult> _runAndStoreCheck() async {
    UpdateResult result;
    try {
      result = await UpdateService.instance.checkForUpdates();
    } catch (_) {
      result = UpdateResultError(message: 'Could not check for updates.');
    }
    _result = result;
    _lastCheckedAt = DateTime.now();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_lastCheckKey, _lastCheckedAt!.millisecondsSinceEpoch);
      await prefs.setString(_cachedResultKey, _encodeResult(result));
    } catch (_) {
      // The current session still uses the result if local caching is unavailable.
    }
    _finishCheck();
    return result;
  }

  void _finishCheck() {
    _checkInFlight = null;
    notifyListeners();
  }

  String _encodeResult(UpdateResult result) {
    return jsonEncode(switch (result) {
      UpdateResultUpToDate(:final currentVersion) => {
        'type': 'up_to_date',
        'currentVersion': currentVersion,
      },
      UpdateResultAvailable available => {
        'type': 'available',
        'currentVersion': available.currentVersion,
        'latestVersion': available.latestVersion,
        'releaseNotes': available.releaseNotes,
        'apkAssetUrl': available.apkAssetUrl,
      },
      UpdateResultError(:final message) => {
        'type': 'error',
        'message': message,
      },
    });
  }

  UpdateResult? _decodeResult(String value) {
    try {
      final data = jsonDecode(value);
      if (data is! Map<String, dynamic>) return null;
      return switch (data['type']) {
        'up_to_date' => UpdateResultUpToDate(
          currentVersion: data['currentVersion'] as String,
        ),
        'available' => UpdateResultAvailable(
          currentVersion: data['currentVersion'] as String,
          latestVersion: data['latestVersion'] as String,
          releaseNotes: data['releaseNotes'] as String,
          apkAssetUrl: data['apkAssetUrl'] as String?,
        ),
        'error' => UpdateResultError(message: data['message'] as String),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }
}

final updateAvailabilityProvider =
    ChangeNotifierProvider<UpdateAvailabilityController>(
      (ref) => UpdateAvailabilityController.instance,
    );
