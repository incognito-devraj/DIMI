import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../routing/app_router.dart';
import '../../../theme/app_theme.dart';
import '../../../services/auth_service.dart';
import '../../../providers/database_provider.dart';
import '../data/youtube_playlist_mapper.dart';
import '../data/youtube_playlist_repository.dart';
import '../models/youtube_playlist.dart';
import '../providers.dart';
import '../widgets/youtube_playlist_widgets.dart';

class AddYouTubePlaylistSheet extends ConsumerStatefulWidget {
  const AddYouTubePlaylistSheet({super.key});
  @override
  ConsumerState<AddYouTubePlaylistSheet> createState() =>
      _AddYouTubePlaylistSheetState();
}

class _AddYouTubePlaylistSheetState
    extends ConsumerState<AddYouTubePlaylistSheet> {
  final _urlController = TextEditingController();
  final _searchController = TextEditingController();
  Timer? _debounce;
  int _searchRevision = 0;
  bool _searching = false;
  bool _loadingUrl = false;
  bool _loadingMore = false;
  bool _pasteMode = false;
  String? _searchError;
  String? _importError;
  String? _nextPageToken;
  String? _addingPlaylistId;
  List<YouTubePlaylistSearchResult> _results = [];
  final Set<String> _importedIds = {};
  String _activeQuery = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _urlController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _searchRevision++;
    setState(() {
      _results = [];
      _nextPageToken = null;
      _searchError = null;
      _searching = false;
      _loadingMore = false;
    });
    if (value.trim().isEmpty) return;
    final query = value.trim();
    _debounce = Timer(
      const Duration(milliseconds: 450),
      () => _search(queryOverride: query),
    );
  }

  Future<void> _search({bool append = false, String? queryOverride}) async {
    final query = append
        ? _activeQuery
        : (queryOverride ?? _searchController.text.trim());
    if (query.isEmpty || (append && (_loadingMore || _nextPageToken == null))) {
      return;
    }
    final revision = ++_searchRevision;
    _activeQuery = query;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _searching = true;
        _searchError = null;
      }
    });
    try {
      final page = await ref
          .read(youtubePlaylistRepositoryProvider)
          .searchPlaylists(query, pageToken: append ? _nextPageToken : null);
      if (!mounted || revision != _searchRevision) return;
      final dao = ref.read(databaseProvider).youtubePlaylistDao;
      final imported = <String>{..._importedIds};
      for (final item in page.items) {
        if (await dao.getByYoutubeId(
              AuthService.instance.currentUser?.id ?? 'local',
              item.playlistId,
            ) !=
            null) {
          imported.add(item.playlistId);
        }
      }
      if (!mounted || revision != _searchRevision) return;
      setState(() {
        _importedIds
          ..clear()
          ..addAll(imported);
        _results = append ? [..._results, ...page.items] : page.items;
        _nextPageToken = page.nextPageToken;
      });
    } on YouTubePlaylistException catch (error) {
      if (mounted && revision == _searchRevision) {
        setState(() => _searchError = _friendlyError(error.message));
      }
    } finally {
      if (mounted && revision == _searchRevision) {
        setState(() {
          _searching = false;
          _loadingMore = false;
        });
      }
    }
  }

  Future<void> _addSearchResult(YouTubePlaylistSearchResult result) async {
    if (_addingPlaylistId != null || _importedIds.contains(result.playlistId)) {
      return;
    }
    setState(() {
      _addingPlaylistId = result.playlistId;
      _importError = null;
    });
    try {
      final playlist = await ref
          .read(youtubePlaylistRepositoryProvider)
          .fetchPlaylist(
            'https://www.youtube.com/playlist?list=${result.playlistId}',
          );
      await _saveAndOpen(playlist);
    } on YouTubePlaylistException catch (error) {
      if (mounted) setState(() => _importError = _friendlyError(error.message));
    } catch (_) {
      if (mounted) setState(() => _importError = _friendlyError('unknown'));
    } finally {
      if (mounted) setState(() => _addingPlaylistId = null);
    }
  }

  Future<void> _addUrl() async {
    if (_loadingUrl) return;
    setState(() {
      _loadingUrl = true;
      _importError = null;
    });
    try {
      final playlist = await ref
          .read(youtubePlaylistRepositoryProvider)
          .fetchPlaylist(_urlController.text);
      await _saveAndOpen(playlist);
    } on YouTubePlaylistException catch (error) {
      if (mounted) setState(() => _importError = _friendlyError(error.message));
    } catch (_) {
      if (mounted) setState(() => _importError = _friendlyError('unknown'));
    } finally {
      if (mounted) setState(() => _loadingUrl = false);
    }
  }

  Future<void> _saveAndOpen(YouTubePlaylist playlist) async {
    if (playlist.videos.isEmpty) {
      throw const YouTubePlaylistException('empty');
    }
    final dao = ref.read(databaseProvider).youtubePlaylistDao;
    final existing = await dao.getByYoutubeId(
      AuthService.instance.currentUser?.id ?? 'local',
      playlist.playlistId,
    );
    if (existing != null) {
      if (mounted) {
        setState(() => _importedIds.add(playlist.playlistId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This playlist is already in DIMI.')),
        );
      }
      return;
    }
    final now = DateTime.now();
    final userId = AuthService.instance.currentUser?.id ?? 'local';
    await dao.savePlaylist(
      playlist: playlistEntry(playlist, userId, now),
      videos: videoEntries(playlist, now),
    );
    if (!mounted) return;
    context.pop();
    context.push(AppRoutes.playlistDetails, extra: playlist);
  }

  String _friendlyError(String code) => switch (code) {
    'invalid' => 'Please enter a valid YouTube playlist link.',
    'unavailable' => "That playlist couldn't be loaded.",
    'empty' => 'That playlist is empty.',
    'timeout' => 'The request took too long. Please try again.',
    'invalid_response' => 'The playlist service returned invalid data.',
    'no_supabase' => 'Playlist search and import require an internet connection and Supabase setup.',
    'network' =>
      "Couldn't connect. Check your internet connection and try again.",
    _ => 'Something went wrong. Please try again.',
  };

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final busy = _loadingUrl || _addingPlaylistId != null;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, 8, 18, bottomInset + 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.divider,
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                onPressed: busy ? null : () => context.pop(),
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.background,
                  foregroundColor: AppColors.textPrimary,
                ),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ),
            Container(
              width: 58,
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0xFFFF0000),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 32,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Add YouTube Playlist',
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 5),
            Text(
              'Find a public playlist or paste its link to track it in DIMI.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: false,
                  label: Text('Search YouTube'),
                  icon: Icon(Icons.search_rounded),
                ),
                ButtonSegment(
                  value: true,
                  label: Text('Paste link'),
                  icon: Icon(Icons.link_rounded),
                ),
              ],
              selected: {_pasteMode},
              onSelectionChanged: busy
                  ? null
                  : (value) => setState(() => _pasteMode = value.first),
            ),
            const SizedBox(height: 14),
            if (_pasteMode) ...[
              TextField(
                controller: _urlController,
                enabled: !busy,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.link_rounded, size: 20),
                  hintText: 'https://www.youtube.com/playlist?list=...',
                  suffixIcon: IconButton(
                    tooltip: 'Paste',
                    onPressed: busy
                        ? null
                        : () async {
                            final data = await Clipboard.getData(
                              Clipboard.kTextPlain,
                            );
                            if (data?.text != null) {
                              _urlController.text = data!.text!;
                            }
                          },
                    icon: const Icon(Icons.content_paste_rounded),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              PlaylistPrimaryButton(
                label: _loadingUrl ? 'Loading playlist...' : 'Add Playlist',
                icon: _loadingUrl
                    ? Icons.hourglass_top_rounded
                    : Icons.add_rounded,
                onPressed: _loadingUrl ? () {} : _addUrl,
              ),
            ] else ...[
              TextField(
                controller: _searchController,
                enabled: !busy,
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
                onSubmitted: (value) {
                  _debounce?.cancel();
                  if (value.trim().isNotEmpty) {
                    _search(queryOverride: value.trim());
                  }
                },
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: 'Search public playlists',
                  suffixIcon: _searchController.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _searchController.clear();
                            _onSearchChanged('');
                          },
                        ),
                ),
              ),
              if (_searching)
                const Padding(
                  padding: EdgeInsets.all(18),
                  child: CircularProgressIndicator(),
                ),
              if (_searchError != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _searchError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.danger),
                  ),
                ),
              if (!_searching &&
                  _searchController.text.trim().isNotEmpty &&
                  _results.isEmpty &&
                  _searchError == null)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No public playlists found.'),
                ),
              for (final result in _results) _buildResult(result),
              if (_nextPageToken != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextButton.icon(
                    onPressed: _loadingMore
                        ? null
                        : () => _search(append: true),
                    icon: _loadingMore
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.expand_more_rounded),
                    label: Text(
                      _loadingMore ? 'Loading...' : 'Load more playlists',
                    ),
                  ),
                ),
            ],
            if (_importError != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _importError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.danger),
                ),
              ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.lock_outline_rounded,
                  size: 15,
                  color: AppColors.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  'Your data is private and stored securely.',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResult(YouTubePlaylistSearchResult result) {
    final isAdded = _importedIds.contains(result.playlistId);
    final isAdding = _addingPlaylistId == result.playlistId;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            SizedBox(
              width: 84,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: PlaylistThumbnail(label: result.thumbnailUrl),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    result.channelTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (result.videoCount != null)
                    Text(
                      '${result.videoCount} videos',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              onPressed: isAdded || _addingPlaylistId != null
                  ? null
                  : () => _addSearchResult(result),
              child: isAdding
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(isAdded ? 'Added' : 'Add'),
            ),
          ],
        ),
      ),
    );
  }
}
