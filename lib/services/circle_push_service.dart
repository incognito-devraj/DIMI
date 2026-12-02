import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';

@pragma('vm:entry-point')
Future<void> circlePushBackgroundHandler(RemoteMessage message) async {
  // FCM displays notification payloads itself while DIMI is backgrounded.
  // Initialize Firebase for data-only deliveries and keep this entry point
  // safe when the project config has not been added to a local build yet.
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
  } catch (error) {
    debugPrint(
      '[Circle push] background_firebase_initialize failed (${error.runtimeType}).',
    );
  }
}

/// Registers this installation's Firebase Installation ID against the active
/// Supabase user.
/// If Firebase has not been configured for this build, Circle Realtime still
/// works and normal startup continues without a push token.
class CirclePushService {
  CirclePushService._();
  static final CirclePushService instance = CirclePushService._();

  Future<void>? _initialization;
  StreamSubscription<String>? _installationSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  StreamSubscription<RemoteMessage>? _messageSubscription;
  bool _ready = false;
  String? _lastInstallationId;
  static const _installationIdPreference = 'dimi_circle_fcm_installation_id';

  VoidCallback? onNotificationOpened;
  VoidCallback? onMessageReceived;

  Future<void> initialize() {
    final current = _initialization;
    if (current != null) return current;
    final next = _initialize();
    _initialization = next;
    return next;
  }

  Future<void> _initialize() async {
    var stage = 'firebase_initialize';
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      debugPrint('[Circle push] Firebase initialized.');
      FirebaseMessaging.onBackgroundMessage(circlePushBackgroundHandler);
      final messaging = FirebaseMessaging.instance;

      // Android notification permission is already requested by DIMI's local
      // notification service. iOS still needs its native authorization here.
      if (Platform.isIOS) {
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
      }

      _openedSubscription ??= FirebaseMessaging.onMessageOpenedApp.listen((_) {
        onNotificationOpened?.call();
      });
      _messageSubscription ??= FirebaseMessaging.onMessage.listen((_) {
        onMessageReceived?.call();
      });
      final initialMessage = await messaging.getInitialMessage();
      if (initialMessage != null) onNotificationOpened?.call();

      _installationSubscription ??= messaging.onRegistered.listen(
        (id) {
          debugPrint('[Circle push] Firebase device registration received.');
          unawaited(_rememberAndRegister(id));
        },
        onError: (Object error) {
          _logFailure('firebase_registration_event', error);
        },
      );
      _ready = true;
      stage = 'firebase_register';
      await messaging.register();
      debugPrint('[Circle push] Firebase registration requested.');
      stage = 'supabase_registration';
      await syncCurrentUser();
    } catch (error) {
      _ready = false;
      _initialization = null;
      _logFailure(stage, error);
    }
  }

  Future<void> syncCurrentUser() async {
    if (!_ready) {
      await initialize();
      if (!_ready) {
        debugPrint(
          '[Circle push] Registration deferred; Firebase is not ready.',
        );
        return;
      }
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final id =
          _lastInstallationId ?? prefs.getString(_installationIdPreference);
      if (id != null) {
        await _register(id);
      } else {
        debugPrint(
          '[Circle push] No cached registration; requesting Firebase registration.',
        );
        await FirebaseMessaging.instance.register();
      }
    } catch (error) {
      _logFailure('registration_sync', error);
    }
  }

  Future<void> _rememberAndRegister(String installationId) async {
    try {
      _lastInstallationId = installationId;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_installationIdPreference, installationId);
      await _register(installationId);
    } catch (error) {
      _logFailure('save_registration_locally', error);
    }
  }

  Future<void> _register(String installationId) async {
    final client = SupabaseBootstrap.client;
    final userId = client?.auth.currentUser?.id;
    if (client == null) {
      debugPrint(
        '[Circle push] Supabase client unavailable; registration deferred.',
      );
      return;
    }
    if (userId == null) {
      debugPrint(
        '[Circle push] No authenticated Supabase session; registration deferred.',
      );
      return;
    }
    final platform = Platform.isIOS
        ? 'ios'
        : Platform.isAndroid
        ? 'android'
        : null;
    if (platform == null) return;
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        debugPrint(
          '[Circle push] Supabase registration RPC started '
          '($platform, attempt $attempt/3).',
        );
        final response = await client.rpc(
          'circle_register_push_token',
          params: {
            'installation_value': installationId,
            'platform_value': platform,
            'expected_user': userId,
          },
        );
        debugPrint(
          '[Circle push] Supabase registration RPC succeeded '
          '($platform, response ${response == null ? 'empty' : response.runtimeType}).',
        );
        return;
      } catch (error) {
        _logFailure('supabase_rpc_attempt_$attempt', error);
        if (attempt < 3) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
        }
      }
    }
  }

  void _logFailure(String stage, Object error) {
    // Never log the FID, request payload, Supabase session, or exception text.
    final safeCode = switch (error) {
      FirebaseException(:final code) => code,
      PostgrestException(:final code) => code,
      _ => null,
    };
    final codeSuffix = safeCode != null &&
            RegExp(r'^[A-Za-z0-9_-]{1,32}$').hasMatch(safeCode)
        ? ', code=$safeCode'
        : '';
    debugPrint(
      '[Circle push] $stage failed (${error.runtimeType}$codeSuffix).',
    );
  }

  /// Remove the token while its owning Supabase session is still valid.
  Future<void> unregisterCurrentUser() async {
    final client = SupabaseBootstrap.client;
    final userId = client?.auth.currentUser?.id;
    if (client == null || userId == null || !_ready) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final id =
          _lastInstallationId ?? prefs.getString(_installationIdPreference);
      if (id == null) return;
      await client.rpc(
        'circle_unregister_push_token',
        params: {'installation_value': id, 'expected_user': userId},
      );
      _lastInstallationId = null;
      await prefs.remove(_installationIdPreference);
    } catch (error) {
      _logFailure('supabase_unregister', error);
    }
  }
}
