import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../config/app_config.dart';

// ─── Result types ─────────────────────────────────────────────────────────────

sealed class UpdateResult {}

class UpdateResultUpToDate extends UpdateResult {
  UpdateResultUpToDate({required this.currentVersion});
  final String currentVersion;
}

class UpdateResultAvailable extends UpdateResult {
  UpdateResultAvailable({
    required this.currentVersion,
    required this.latestVersion,
    required this.releaseNotes,
    required this.apkAssetUrl,
  });

  final String currentVersion;
  final String latestVersion;
  final String releaseNotes;
  final String? apkAssetUrl; // null if no APK asset found in the release
}

class UpdateResultError extends UpdateResult {
  UpdateResultError({required this.message});
  final String message;
}

// ─── GitHub release model ─────────────────────────────────────────────────────

class GitHubRelease {
  GitHubRelease({
    required this.version,
    required this.releaseNotes,
    required this.apkAssetUrl,
  });

  final String version; // tagName without leading 'v'
  final String releaseNotes;
  final String? apkAssetUrl;

  factory GitHubRelease.fromJson(Map<String, dynamic> json) {
    final rawTag = (json['tag_name'] as String? ?? '').trim();
    final version = rawTag.startsWith('v') ? rawTag.substring(1) : rawTag;
    final releaseNotes = (json['body'] as String? ?? '').trim();

    // Only offer the APK download link when the expected release asset exists.
    String? apkAssetUrl;
    final assets = json['assets'];
    if (assets is List) {
      for (final raw in assets) {
        if (raw is! Map<String, dynamic>) continue;
        final name = (raw['name'] as String? ?? '');
        if (name == AppConfig.apkAssetName) {
          apkAssetUrl = raw['browser_download_url'] as String?;
          break;
        }
      }
    }

    return GitHubRelease(
      version: version,
      releaseNotes: releaseNotes,
      apkAssetUrl: apkAssetUrl,
    );
  }
}

// ─── Semver comparison ────────────────────────────────────────────────────────

/// A SemVer 2.0.0 value used for release comparison.
class SemanticVersion implements Comparable<SemanticVersion> {
  SemanticVersion._(this.core, this.prerelease);

  final List<int> core;
  final List<String> prerelease;

  static SemanticVersion? tryParse(String raw) {
    final value = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final match = RegExp(
      r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
      r'(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?'
      r'(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$',
    ).firstMatch(value);
    if (match == null) return null;

    final prereleaseValue = match.group(4);
    return SemanticVersion._([
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    ], prereleaseValue == null ? const [] : prereleaseValue.split('.'));
  }

  @override
  int compareTo(SemanticVersion other) {
    for (var i = 0; i < core.length; i++) {
      final result = core[i].compareTo(other.core[i]);
      if (result != 0) return result;
    }
    if (prerelease.isEmpty && other.prerelease.isNotEmpty) return 1;
    if (prerelease.isNotEmpty && other.prerelease.isEmpty) return -1;
    for (var i = 0; i < prerelease.length && i < other.prerelease.length; i++) {
      final left = prerelease[i];
      final right = other.prerelease[i];
      final leftNumber = int.tryParse(left);
      final rightNumber = int.tryParse(right);
      if (leftNumber != null && rightNumber != null) {
        final result = leftNumber.compareTo(rightNumber);
        if (result != 0) return result;
      } else if (leftNumber != null) {
        return -1;
      } else if (rightNumber != null) {
        return 1;
      } else {
        final result = left.compareTo(right);
        if (result != 0) return result;
      }
    }
    return prerelease.length.compareTo(other.prerelease.length);
  }
}

// ─── UpdateService ────────────────────────────────────────────────────────────

class UpdateService {
  UpdateService._();

  static final UpdateService instance = UpdateService._();

  Future<File> downloadApk(
    String url, {
    required void Function(double progress) onProgress,
  }) async {
    final client = http.Client();
    final directory = await getTemporaryDirectory();
    final updateDirectory = Directory('${directory.path}/updates');
    await updateDirectory.create(recursive: true);
    final destination = File(
      '${updateDirectory.path}/${AppConfig.apkAssetName}',
    );
    final partial = File('${destination.path}.part');

    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers['Accept'] = 'application/octet-stream';
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Download failed (HTTP ${response.statusCode}).');
      }

      final total = response.contentLength ?? 0;
      var received = 0;
      final sink = partial.openWrite();
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress(received / total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (received < 4)
        throw const FormatException('Downloaded APK is incomplete.');
      final header = await partial.open().then((file) async {
        try {
          return await file.read(4);
        } finally {
          await file.close();
        }
      });
      if (header[0] != 0x50 || header[1] != 0x4b) {
        throw const FormatException(
          'The release did not return a valid APK file.',
        );
      }
      if (await destination.exists()) await destination.delete();
      await partial.rename(destination.path);
      onProgress(1);
      return destination;
    } catch (_) {
      if (await partial.exists()) await partial.delete();
      rethrow;
    } finally {
      client.close();
    }
  }

  // ── Check for updates ─────────────────────────────────────────────────────

  Future<UpdateResult> checkForUpdates() async {
    // 1. Read installed version.
    PackageInfo info;
    try {
      info = await PackageInfo.fromPlatform();
    } catch (_) {
      return UpdateResultError(
        message: 'Could not read the installed app version.',
      );
    }
    final localVersion = info.version;

    // 2. Fetch latest GitHub release.
    http.Response response;
    try {
      response = await http
          .get(
            Uri.parse(AppConfig.githubReleasesApiUrl),
            headers: {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 10));
    } on SocketException {
      return UpdateResultError(
        message: 'Could not connect to GitHub. Check your internet connection.',
      );
    } on TimeoutException {
      return UpdateResultError(message: 'Request timed out. Please try again.');
    } catch (_) {
      return UpdateResultError(
        message: 'Could not reach GitHub. Check your internet connection.',
      );
    }

    // 3. Handle error status codes.
    if (response.statusCode == 403 || response.statusCode == 429) {
      return UpdateResultError(
        message: 'GitHub rate limit reached. Please try again later.',
      );
    }
    if (response.statusCode == 404) {
      return UpdateResultError(
        message: 'No releases published yet. Check back soon!',
      );
    }
    if (response.statusCode != 200) {
      return UpdateResultError(
        message:
            'Unexpected server response (HTTP ${response.statusCode}). Try again.',
      );
    }

    // 4. Parse JSON.
    Map<String, dynamic> json;
    try {
      json = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      return UpdateResultError(
        message: 'Could not parse the release data. Try again.',
      );
    }

    // 5. Build model.
    final release = GitHubRelease.fromJson(json);
    if (release.version.isEmpty) {
      return UpdateResultError(message: 'Release information is incomplete.');
    }

    final localSemVer = SemanticVersion.tryParse(localVersion);
    final latestSemVer = SemanticVersion.tryParse(release.version);
    if (localSemVer == null || latestSemVer == null) {
      return UpdateResultError(
        message: 'The installed or released version is invalid.',
      );
    }

    // 6. Compare versions.
    if (latestSemVer.compareTo(localSemVer) > 0) {
      return UpdateResultAvailable(
        currentVersion: localVersion,
        latestVersion: release.version,
        releaseNotes: release.releaseNotes.isEmpty
            ? 'No release notes provided.'
            : release.releaseNotes,
        apkAssetUrl: release.apkAssetUrl,
      );
    }
    return UpdateResultUpToDate(currentVersion: localVersion);
  }
}
