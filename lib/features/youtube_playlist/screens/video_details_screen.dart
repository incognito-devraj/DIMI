import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../data/daos/youtube_playlist_dao.dart';
import '../../../providers/database_provider.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/section_card.dart';
import '../models/video_watch_intervals.dart';
import '../models/youtube_player_queue.dart';
import '../models/youtube_video.dart';
import '../widgets/youtube_playlist_widgets.dart';

class VideoDetailsScreen extends ConsumerStatefulWidget {
  const VideoDetailsScreen({super.key, required this.video, this.queue});

  final YouTubeVideo video;
  final YouTubePlayerQueue? queue;

  @override
  ConsumerState<VideoDetailsScreen> createState() => _VideoDetailsScreenState();
}

class _VideoDetailsScreenState extends ConsumerState<VideoDetailsScreen>
    with WidgetsBindingObserver {
  late WebViewController _webViewController;
  late YoutubePlaylistDao _playlistDao;
  late int _index;
  late VideoWatchIntervals _intervals;
  Timer? _loadTimeout;
  Timer? _feedbackTimer;
  DateTime _lastPersistedAt = DateTime.fromMillisecondsSinceEpoch(0);
  double? _lastPlayerTime;
  double _position = 0;
  double _playerDuration = 0;
  bool _isPlaying = false;
  bool _controllerReady = false;
  bool _playerReady = false;
  bool _loading = true;
  bool _isFullscreen = false;
  bool _manualCompleted = false;
  bool _controlsVisible = false;
  bool _feedbackVisible = true;
  String? _failure;
  int? _youtubeError;
  String? _seekFeedback;
  bool _feedbackOnLeft = false;

  YouTubeVideo get _currentVideo =>
      widget.queue?.videos[_index] ?? widget.video;

  List<YouTubeVideo> get _queue => widget.queue?.videos ?? [widget.video];

  bool get _hasPrevious => _index > 0;
  bool get _hasNext => _index + 1 < _queue.length;
  int get _knownDuration => _playerDuration.round().clamp(0, 86400) > 0
      ? _playerDuration.round()
      : _currentVideo.durationSeconds;
  int get _watchedSeconds => _intervals.roundedWatchedSeconds;
  bool get _isCompleted => _manualCompleted || _currentVideo.isCompleted;
  bool get _canAutoComplete =>
      _knownDuration > 0 && _watchedSeconds >= (_knownDuration * 0.9).ceil();

  // YouTube requires WebView embeds to identify the hosting app.
  static const _youtubeAppReferrer = 'https://com.dimi.dimi_app/';

  @override
  void initState() {
    super.initState();
    _playlistDao = ref.read(databaseProvider).youtubePlaylistDao;
    WidgetsBinding.instance.addObserver(this);
    _index = widget.queue == null
        ? 0
        : widget.queue!.initialIndex
              .clamp(0, widget.queue!.videos.length - 1)
              .toInt();
    _manualCompleted = _currentVideo.isCompleted;
    _intervals = VideoWatchIntervals.fromJson(
      _currentVideo.watchedIntervalsJson,
    );
    _position = _currentVideo.lastPositionSeconds.toDouble();
    _createPlayer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loadTimeout?.cancel();
    _feedbackTimer?.cancel();
    unawaited(_saveProgress());
    unawaited(_restoreSystemUi());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_saveProgress());
    }
  }

  Future<void> _createPlayer() async {
    _loadTimeout?.cancel();
    _loadTimeout = Timer(const Duration(seconds: 22), () {
      if (!mounted || _playerReady || _failure != null) return;
      setState(() {
        _loading = false;
        _failure = 'The YouTube player could not be loaded. Check your connection and try again.';
      });
    });
    _playerReady = false;
    _controllerReady = false;
    _loading = true;
    _failure = null;
    _youtubeError = null;
    _lastPlayerTime = null;
    _isPlaying = false;

    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(Colors.black);
    await controller.addJavaScriptChannel(
      'DIMIPlayer',
      onMessageReceived: (message) => _handlePlayerMessage(message.message),
    );
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onWebResourceError: (error) {
          if (error.isForMainFrame == true && mounted && !_playerReady) {
            setState(() {
              _loading = false;
              _failure = 'The YouTube player could not be reached. Check your connection.';
            });
          }
        },
      ),
    );
    _webViewController = controller;
    _controllerReady = true;
    if (mounted) setState(() {});
    await controller.loadHtmlString(
      _playerHtml(),
      baseUrl: _youtubeAppReferrer,
    );
  }

  String _playerHtml() {
    final id = jsonEncode(_currentVideo.videoId);
    final start = _position.floor().clamp(0, _currentVideo.durationSeconds);
    return '''<!doctype html>
<html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<meta name="referrer" content="strict-origin-when-cross-origin">
<style>html,body,#player{width:100%;height:100%;margin:0;padding:0;background:#000;overflow:hidden}iframe{border:0}</style>
</head><body><div id="player"></div><script>
let player;
function emit(type, extra={}) { try { DIMIPlayer.postMessage(JSON.stringify({type,...extra})); } catch (_) {} }
function onYouTubeIframeAPIReady() {
  player = new YT.Player('player', {
    width:'100%', height:'100%', videoId:$id,
    playerVars:{autoplay:0,controls:1,fs:0,playsinline:1,rel:0,enablejsapi:1,origin:'https://com.dimi.dimi_app',widget_referrer:'$_youtubeAppReferrer'},
    events:{onReady:function(){ if($start>0) player.seekTo($start,true); emit('ready'); setInterval(tick,1000); },
      onStateChange:function(e){ emit('state',{state:e.data}); },
      onError:function(e){ emit('error',{code:e.data}); }}
  });
}
function tick(){ if(!player || !player.getCurrentTime) return; try { emit('time',{state:player.getPlayerState(),time:player.getCurrentTime(),duration:player.getDuration()||0}); } catch (_) {} }
function seekBy(delta){ if(player) player.seekTo(Math.max(0,Math.min(player.getDuration()||86400,player.getCurrentTime()+delta)),true); }
function setPlaying(value){ if(!player) return; value ? player.playVideo() : player.pauseVideo(); }
function cueVideo(id,start){ if(player) player.cueVideoById({videoId:id,startSeconds:start||0}); }
function loadVideo(id,start){ if(player) player.loadVideoById({videoId:id,startSeconds:start||0}); }
</script><script src="https://www.youtube.com/iframe_api"></script></body></html>''';
  }

  void _handlePlayerMessage(String message) {
    if (!mounted) return;
    try {
      final decoded = jsonDecode(message);
      if (decoded is! Map) return;
      final type = decoded['type']?.toString();
      switch (type) {
        case 'ready':
          _loadTimeout?.cancel();
          setState(() {
            _playerReady = true;
            _loading = false;
            _failure = null;
          });
          break;
        case 'state':
          final state = (decoded['state'] as num?)?.toInt();
          if (state == 1) {
            _isPlaying = true;
          } else {
            _isPlaying = false;
            // Do not bridge pause, buffering, or ended gaps when measuring
            // unique watched time.
            _lastPlayerTime = null;
            unawaited(_saveProgress());
          }
          if (state == 0) _playNextAfterEnd();
          break;
        case 'time':
          final state = (decoded['state'] as num?)?.toInt() ?? -1;
          final current = (decoded['time'] as num?)?.toDouble();
          final duration = (decoded['duration'] as num?)?.toDouble() ?? 0;
          if (current == null || !current.isFinite) return;
          if (state == 1 && _isPlaying && _lastPlayerTime != null) {
            final delta = current - _lastPlayerTime!;
            // Only count continuous, forward playback. A seek, buffering jump,
            // pause or backwards replay cannot add watched time.
            if (delta >= 0.15 && delta <= 2.5) {
              _intervals = _intervals.add(
                _lastPlayerTime!,
                current,
                durationSeconds: duration > 0 ? duration.floor() : null,
              );
            }
          }
          _lastPlayerTime = current;
          _position = current;
          if (duration > 0) _playerDuration = duration;
          if (_canAutoComplete && !_manualCompleted) {
            unawaited(_saveProgress());
          }
          if (DateTime.now().difference(_lastPersistedAt).inSeconds >= 8) {
            unawaited(_saveProgress());
          }
          setState(() {});
          break;
        case 'error':
          final code = (decoded['code'] as num?)?.toInt();
          setState(() {
            _youtubeError = code;
            _loading = false;
            _failure = switch (code) {
              101 ||
              150 ||
              152 => 'This video does not allow playback inside other apps.',
              153 => 'YouTube could not verify DIMI as the player host. Please retry or watch on YouTube.',
              100 => 'This video is unavailable or private.',
              2 => 'This video has an invalid YouTube ID.',
              _ => 'YouTube could not play this video. It may be unavailable or restricted.',
            };
          });
          break;
      }
    } on FormatException {
      // Ignore malformed messages from the embedded page.
    }
  }

  Future<void> _saveProgress() async {
    final video = _currentVideo;
    final id = video.localId;
    if (id == null) return;
    final position = _position.isFinite ? _position.round() : 0;
    final intervals = _intervals.toJson();
    final shouldComplete = _canAutoComplete;
    _lastPersistedAt = DateTime.now();
    try {
      await _playlistDao.savePlaybackProgress(
        videoId: id,
        positionSeconds: position,
        durationSeconds: _knownDuration,
        watchedIntervalsJson: intervals,
      );
      if (shouldComplete && mounted && _currentVideo.localId == id) {
        setState(() => _manualCompleted = true);
      }
    } catch (_) {
      // Keep in-memory progress alive; the next checkpoint or route exit retries.
    }
  }

  Future<void> _markDone() async {
    final id = _currentVideo.localId;
    if (id == null || _isCompleted) return;
    await _saveProgress();
    await _playlistDao.setCompleted(id, true);
    if (mounted) setState(() => _manualCompleted = true);
  }

  Future<void> _playNextAfterEnd() async {
    if (!_hasNext) {
      await _saveProgress();
      return;
    }
    await _selectVideo(_index + 1, autoplay: true);
  }

  Future<void> _selectVideo(int index, {bool autoplay = false}) async {
    if (index < 0 || index >= _queue.length || index == _index) return;
    await _saveProgress();
    final next = _queue[index];
    setState(() {
      _index = index;
      _intervals = VideoWatchIntervals.fromJson(next.watchedIntervalsJson);
      _position = next.lastPositionSeconds.toDouble();
      _playerDuration = next.durationSeconds.toDouble();
      _manualCompleted = next.isCompleted;
      _lastPlayerTime = null;
      _isPlaying = false;
      _failure = null;
      _youtubeError = null;
    });
    if (!_playerReady) {
      await _createPlayer();
      return;
    }
    final safeId = jsonEncode(next.videoId);
    final seconds = next.lastPositionSeconds.clamp(0, next.durationSeconds);
    final function = autoplay ? 'loadVideo' : 'cueVideo';
    await _webViewController.runJavaScript('$function($safeId,$seconds);');
  }

  Future<void> _seekBy(int seconds) async {
    if (!_playerReady) return;
    await _webViewController.runJavaScript('seekBy($seconds);');
  }

  void _doubleTapSeek(bool left) {
    final change = left ? -10 : 10;
    unawaited(_seekBy(change));
    setState(() {
      _feedbackOnLeft = left;
      _seekFeedback = left ? '−10s' : '+10s';
      _feedbackVisible = true;
    });
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 650), () {
      if (!mounted) return;
      setState(() => _feedbackVisible = false);
      _feedbackTimer = Timer(const Duration(milliseconds: 220), () {
        if (mounted) setState(() => _seekFeedback = null);
      });
    });
  }

  Future<void> _showQueue() async {
    if (_queue.length < 2) return;
    final selected = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.65,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                'Playlist queue',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < _queue.length; i++)
                _queueTile(sheetContext, i),
            ],
          ),
        ),
      ),
    );
    if (selected != null) await _selectVideo(selected);
  }

  Future<void> _togglePlayback() async {
    if (!_playerReady) return;
    await _webViewController.runJavaScript('setPlaying(${!_isPlaying});');
  }

  Future<void> _toggleFullscreen() async {
    if (_isFullscreen) {
      await _leaveFullscreen();
      return;
    }
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (mounted) setState(() => _isFullscreen = true);
  }

  Future<void> _leaveFullscreen() async {
    if (!_isFullscreen) return;
    if (mounted) setState(() => _isFullscreen = false);
    await _restoreSystemUi();
  }

  Future<void> _restoreSystemUi() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  }

  Future<void> _watchOnYouTube() async {
    final uri = Uri.https('www.youtube.com', '/watch', {
      'v': _currentVideo.videoId,
    });
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _retry() async {
    _position = _currentVideo.lastPositionSeconds.toDouble();
    await _createPlayer();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: !_isFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isFullscreen) unawaited(_leaveFullscreen());
      },
      child: Scaffold(
        backgroundColor: _isFullscreen ? Colors.black : AppColors.background,
        appBar: _isFullscreen
            ? null
            : AppBar(
                leading: BackButton(
                  onPressed: () async {
                    await _saveProgress();
                    if (context.mounted) context.pop();
                  },
                ),
                title: Text(
                  widget.queue?.playlistTitle ?? 'YouTube video',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  IconButton(
                    tooltip: 'Watch on YouTube',
                    onPressed: _watchOnYouTube,
                    icon: const Icon(Icons.open_in_new_rounded),
                  ),
                ],
              ),
        body: SafeArea(
          top: !_isFullscreen,
          bottom: !_isFullscreen,
          child: _isFullscreen
              ? _buildPlayer(context, fullscreen: true)
              : _buildPage(context),
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    final video = _currentVideo;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: _buildPlayer(context),
              ),
              const SizedBox(height: 16),
              Text(
                video.title,
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Video ${video.position}  ·  ${formatDuration(Duration(seconds: _knownDuration))}',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 12),
              _buildProgress(context),
              const SizedBox(height: 12),
              Row(
                children: [
                  IconButton.outlined(
                    tooltip: 'Previous video',
                    onPressed: _hasPrevious
                        ? () => _selectVideo(_index - 1)
                        : null,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  const SizedBox(width: 8),
                  IconButton.outlined(
                    tooltip: 'Play or pause',
                    onPressed: _playerReady ? _togglePlayback : null,
                    icon: Icon(
                      _isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.outlined(
                    tooltip: 'Next video',
                    onPressed: _hasNext
                        ? () => _selectVideo(_index + 1, autoplay: true)
                        : null,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                  const Spacer(),
                  IconButton.outlined(
                    tooltip: 'Fullscreen',
                    onPressed: _toggleFullscreen,
                    icon: const Icon(Icons.fullscreen_rounded),
                  ),
                  const SizedBox(width: 8),
                  if (!_isCompleted)
                    FilledButton.tonalIcon(
                      onPressed: video.localId == null ? null : _markDone,
                      icon: const Icon(Icons.check_rounded, size: 18),
                      label: const Text('Mark done'),
                    )
                  else
                    const Icon(
                      Icons.check_circle_rounded,
                      color: AppColors.accent,
                    ),
                ],
              ),
              if (_queue.length > 1) ...[
                const SizedBox(height: 22),
                Text(
                  'Playlist queue',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < _queue.length; i++) _queueTile(context, i),
              ],
              const SizedBox(height: 18),
              Text('Notes', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              SectionCard(
                color: const Color(0xFFFBFAF7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.notes_rounded,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Write your notes here...\n(Only for you)',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPlayer(BuildContext context, {bool fullscreen = false}) {
    final embeddingRestricted =
        _youtubeError == 101 || _youtubeError == 150 || _youtubeError == 152;
    return AspectRatio(
      aspectRatio: fullscreen ? MediaQuery.sizeOf(context).aspectRatio : 16 / 9,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_controllerReady && _failure == null)
            WebViewWidget(controller: _webViewController)
          else
            Container(color: Colors.black),
          if (_loading)
            const ColoredBox(
              color: Color(0x88000000),
              child: Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            ),
          if (_failure != null)
            Container(
              color: const Color(0xFF111111),
              padding: const EdgeInsets.all(20),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.ondemand_video_rounded,
                      color: Colors.white70,
                      size: 38,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _failure!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: embeddingRestricted
                              ? _watchOnYouTube
                              : _retry,
                          icon: Icon(
                            embeddingRestricted
                                ? Icons.open_in_new_rounded
                                : Icons.refresh_rounded,
                          ),
                          label: Text(
                            embeddingRestricted ? 'Watch on YouTube' : 'Retry',
                          ),
                        ),
                        if (!embeddingRestricted)
                          TextButton(
                            onPressed: _watchOnYouTube,
                            child: const Text('Open YouTube'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          if (_seekFeedback != null)
            Align(
              alignment: _feedbackOnLeft
                  ? Alignment.centerLeft
                  : Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: AnimatedOpacity(
                  opacity: _feedbackVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: AnimatedScale(
                    scale: _feedbackVisible ? 1 : 0.8,
                    duration: const Duration(milliseconds: 180),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(30),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Text(
                          _seekFeedback!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!_loading && _failure == null) ...[
            Positioned(
              left: 0,
              top: 26,
              bottom: 48,
              width: MediaQuery.sizeOf(context).width * 0.22,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () =>
                    setState(() => _controlsVisible = !_controlsVisible),
                onDoubleTap: () => _doubleTapSeek(true),
                child: const SizedBox.expand(),
              ),
            ),
            Positioned(
              right: 0,
              top: 26,
              bottom: 48,
              width: MediaQuery.sizeOf(context).width * 0.22,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () =>
                    setState(() => _controlsVisible = !_controlsVisible),
                onDoubleTap: () => _doubleTapSeek(false),
                child: const SizedBox.expand(),
              ),
            ),
          ],
          if (_controlsVisible && fullscreen)
            Positioned.fill(
              child: IgnorePointer(
                ignoring: false,
                child: Stack(
                  children: [
                    Positioned(
                      top: 8,
                      right: 8,
                      child: IconButton.filledTonal(
                        onPressed: _leaveFullscreen,
                        icon: const Icon(Icons.fullscreen_exit_rounded),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 8,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton.filledTonal(
                            onPressed: _hasPrevious
                                ? () => _selectVideo(_index - 1)
                                : null,
                            icon: const Icon(Icons.skip_previous_rounded),
                          ),
                          const SizedBox(width: 10),
                          IconButton.filledTonal(
                            onPressed: _togglePlayback,
                            icon: Icon(
                              _isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                          ),
                          const SizedBox(width: 10),
                          IconButton.filledTonal(
                            onPressed: _hasNext
                                ? () => _selectVideo(_index + 1, autoplay: true)
                                : null,
                            icon: const Icon(Icons.skip_next_rounded),
                          ),
                          const SizedBox(width: 10),
                          IconButton.filledTonal(
                            onPressed: _showQueue,
                            icon: const Icon(Icons.queue_music_rounded),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_controlsVisible && !fullscreen)
            Positioned(
              top: 6,
              right: 6,
              child: IconButton.filledTonal(
                onPressed: _toggleFullscreen,
                icon: const Icon(Icons.fullscreen_rounded),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildProgress(BuildContext context) {
    final duration = _knownDuration;
    final fraction = duration <= 0
        ? 0.0
        : (_watchedSeconds / duration).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.school_outlined,
              size: 18,
              color: AppColors.textSecondary,
            ),
            const SizedBox(width: 7),
            Text(
              'Unique watched time',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const Spacer(),
            Text(
              '${formatDuration(Duration(seconds: _watchedSeconds))} / ${formatDuration(Duration(seconds: duration))}',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(
            value: fraction,
            minHeight: 7,
            backgroundColor: AppColors.divider,
            valueColor: const AlwaysStoppedAnimation(AppColors.accent),
          ),
        ),
      ],
    );
  }

  Widget _queueTile(BuildContext context, int index) {
    final video = _queue[index];
    final selected = index == _index;
    return Card(
      color: selected ? AppColors.accentSoft : AppColors.surface,
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        leading: SizedBox(
          width: 64,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: PlaylistThumbnail(label: video.thumbnailUrl),
          ),
        ),
        title: Text(video.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          'Video ${video.position} · ${formatDuration(video.duration)}',
        ),
        trailing: video.isCompleted
            ? const Icon(Icons.check_circle_rounded, color: AppColors.accent)
            : selected
            ? const Icon(Icons.equalizer_rounded, color: AppColors.accent)
            : null,
        onTap: () => _selectVideo(index),
      ),
    );
  }
}
