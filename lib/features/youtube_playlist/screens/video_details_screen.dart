import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../../data/daos/youtube_playlist_dao.dart';
import '../../../providers/database_provider.dart';
import '../../../theme/app_theme.dart';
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
  late ScrollController _queueScrollController;
  late int _index;
  late VideoWatchIntervals _intervals;
  Timer? _loadTimeout;
  Timer? _videoRevealTimer;
  DateTime _lastPersistedAt = DateTime.fromMillisecondsSinceEpoch(0);
  double? _lastPlayerTime;
  double _position = 0;
  double _playerDuration = 0;
  double _playbackRate = 1;
  List<double> _availablePlaybackRates = const [1];
  bool _isPlaying = false;
  bool _controllerReady = false;
  bool _playerReady = false;
  bool _videoRevealed = false;
  bool _isFullscreen = false;
  bool _manualCompleted = false;
  final Map<String, bool> _completionOverrides = {};
  String? _failure;
  int? _youtubeError;

  YouTubeVideo get _currentVideo =>
      widget.queue?.videos[_index] ?? widget.video;

  List<YouTubeVideo> get _queue => widget.queue?.videos ?? [widget.video];

  bool get _hasNext => _index + 1 < _queue.length;
  int get _knownDuration => _playerDuration.round().clamp(0, 86400) > 0
      ? _playerDuration.round()
      : _currentVideo.durationSeconds;
  int get _watchedSeconds => _intervals.roundedWatchedSeconds;
  bool get _canAutoComplete =>
      _knownDuration > 0 && _watchedSeconds >= (_knownDuration * 0.9).ceil();

  double _estimatedQueueRowHeight(YouTubeVideo video) {
    final lines = (video.title.length / 27).ceil().clamp(1, 2).toInt();
    final titleHeight =
        lines * 21 + (video.isCompleted && video.watchedAt != null ? 18 : 0);
    return (17 + (titleHeight > 54 ? titleHeight : 54)).toDouble();
  }

  double _queueOffsetBefore(int itemIndex) => _queue
      .take(itemIndex.clamp(0, _queue.length))
      .fold<double>(
        0,
        (offset, video) => offset + _estimatedQueueRowHeight(video),
      );

  void _scrollQueueToNextVideo() {
    if (!_queueScrollController.hasClients) return;
    final offset = _queueOffsetBefore(_index + 1)
        .clamp(0.0, _queueScrollController.position.maxScrollExtent);
    unawaited(
      _queueScrollController.animateTo(
        offset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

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
    _queueScrollController = ScrollController(
      initialScrollOffset: _queueOffsetBefore(_index + 1),
    );
    _manualCompleted = _currentVideo.isCompleted;
    _intervals = VideoWatchIntervals.fromJson(
      _currentVideo.watchedIntervalsJson,
    );
    _position = _currentVideo.lastPositionSeconds.toDouble();
    _createPlayer();
  }

  @override
  void dispose() {
    _queueScrollController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _loadTimeout?.cancel();
    _videoRevealTimer?.cancel();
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
    _videoRevealTimer?.cancel();
    _videoRevealed = false;
    _loadTimeout = Timer(const Duration(seconds: 22), () {
      if (!mounted || _playerReady || _failure != null) return;
      setState(() {
        _failure = 'The YouTube player could not be loaded. Check your connection and try again.';
      });
    });
    _playerReady = false;
    _controllerReady = false;
    _failure = null;
    _youtubeError = null;
    _lastPlayerTime = null;
    _isPlaying = false;

    final controller = WebViewController();
    if (controller.platform is AndroidWebViewController) {
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }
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
    playerVars:{autoplay:1,controls:1,disablekb:0,fs:1,playsinline:1,rel:0,iv_load_policy:3,cc_load_policy:0,enablejsapi:1,origin:'https://com.dimi.dimi_app',widget_referrer:'$_youtubeAppReferrer'},
    events:{onReady:function(){ if($start>0) player.seekTo($start,true); emit('ready'); reportRates(); setInterval(tick,1000); player.playVideo(); },
      onStateChange:function(e){ emit('state',{state:e.data}); reportRates(); },
      onError:function(e){ emit('error',{code:e.data}); },
      onAutoplayBlocked:function(){ emit('autoplayBlocked'); }}
  });
}
function tick(){ if(!player || !player.getCurrentTime) return; try { emit('time',{state:player.getPlayerState(),time:player.getCurrentTime(),duration:player.getDuration()||0,rate:player.getPlaybackRate()}); } catch (_) {} }
function reportRates(){ if(player) emit('rates',{rates:player.getAvailablePlaybackRates()||[1]}); }
function seekTo(seconds,resume){ if(!player) return; player.seekTo(Math.max(0,Math.min(player.getDuration()||86400,seconds)),true); if(resume) player.playVideo(); }
function seekBy(delta){ if(player) player.seekTo(Math.max(0,Math.min(player.getDuration()||86400,player.getCurrentTime()+delta)),true); }
function setRate(value){ if(player) player.setPlaybackRate(value); }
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
            _failure = null;
          });
          break;
        case 'state':
          final state = (decoded['state'] as num?)?.toInt();
          if (state == 1) {
            _isPlaying = true;
            _videoRevealTimer?.cancel();
            _videoRevealTimer = Timer(const Duration(milliseconds: 180), () {
              if (mounted) setState(() => _videoRevealed = true);
            });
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
          final rate = (decoded['rate'] as num?)?.toDouble();
          if (rate != null && rate.isFinite) _playbackRate = rate;
          if (_canAutoComplete && !_manualCompleted) {
            unawaited(_saveProgress());
          }
          if (DateTime.now().difference(_lastPersistedAt).inSeconds >= 8) {
            unawaited(_saveProgress());
          }
          setState(() {});
          break;
        case 'rates':
          final rates = decoded['rates'];
          if (rates is List) {
            final parsed = rates
                .whereType<num>()
                .map((rate) => rate.toDouble())
                .where((rate) => rate.isFinite && rate > 0)
                .toList();
            if (parsed.isNotEmpty) {
              setState(() => _availablePlaybackRates = parsed);
            }
          }
          break;
        case 'autoplayBlocked':
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Tap Play to continue this video.')),
            );
          }
          break;
        case 'error':
          final code = (decoded['code'] as num?)?.toInt();
          setState(() {
            _youtubeError = code;
            _playerReady = false;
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
        setState(() {
          _manualCompleted = true;
          _completionOverrides[video.videoId] = true;
        });
      }
    } catch (_) {
      // Keep in-memory progress alive; the next checkpoint or route exit retries.
    }
  }

  Future<void> _toggleQueueCompletion(YouTubeVideo video) async {
    final id = video.localId;
    if (id == null) return;
    final current = _completionOverrides[video.videoId] ?? video.isCompleted;
    final desired = !current;
    final confirmed = await showYoutubePlaylistConfirmationSheet(
      context,
      title: desired ? 'Mark as watched?' : 'Mark as unwatched?',
      message: desired
          ? 'Mark "${video.title}" as watched?'
          : 'Mark "${video.title}" as unwatched?',
      confirmLabel: desired ? 'Mark as watched' : 'Mark as unwatched',
      destructive: !desired,
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _completionOverrides[video.videoId] = desired;
      if (video.videoId == _currentVideo.videoId) {
        _manualCompleted = desired;
      }
    });
    await _playlistDao.setCompleted(id, desired);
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
      _manualCompleted = _completionOverrides[next.videoId] ?? next.isCompleted;
      _lastPlayerTime = null;
      _isPlaying = false;
      _failure = null;
      _youtubeError = null;
      _videoRevealed = false;
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollQueueToNextVideo(),
    );
    if (!_playerReady) {
      await _createPlayer();
      return;
    }
    final safeId = jsonEncode(next.videoId);
    final seconds = next.lastPositionSeconds.clamp(0, next.durationSeconds);
    final function = autoplay ? 'loadVideo' : 'cueVideo';
    await _webViewController.runJavaScript('$function($safeId,$seconds);');
    if (autoplay) {
      await _webViewController.runJavaScript('setPlaying(true);');
    }
  }

  Future<void> _seekRelative(int seconds) async {
    if (_playerReady) {
      await _webViewController.runJavaScript('seekBy($seconds);');
    }
  }

  Future<void> _setPlaybackRate(double rate) async {
    if (!_playerReady) return;
    await _webViewController.runJavaScript('setRate($rate);');
    if (mounted) setState(() => _playbackRate = rate);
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
    if (mounted) setState(() => _isFullscreen = true);
    await Future.wait([
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    ]);
  }

  Future<void> _leaveFullscreen() async {
    if (!_isFullscreen) return;
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (mounted) setState(() => _isFullscreen = false);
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
          child: LayoutBuilder(
            builder: (context, c) {
              final compact = _isFullscreen;
              final controls = compact ? 0.0 : (_failure == null ? 68.0 : 96.0);
              final titleHeight = compact ? 0.0 : 64.0;
              final vh = compact ? c.maxHeight : (c.maxWidth - 16) * 9 / 16;
              final side = compact ? 0.0 : 8.0;
              final playerTop = compact ? 0.0 : titleHeight;
              final headerEnd = compact
                  ? c.maxHeight
                  : titleHeight + vh + controls;
              return Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: headerEnd,
                    child: ColoredBox(
                      color: compact ? Colors.black : AppColors.background,
                    ),
                  ),
                  Positioned.fill(
                    top: compact ? 0 : headerEnd,
                    child: Offstage(
                      offstage: compact,
                      child: _buildScrollableContent(context, 8),
                    ),
                  ),
                  if (!compact)
                    Positioned(
                      top: 4,
                      left: 24,
                      right: 24,
                      height: titleHeight - 8,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text.rich(
                          TextSpan(
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                            children: [
                              TextSpan(
                                text: '${_currentVideo.position + 1}. ',
                                style: const TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              TextSpan(text: _currentVideo.title),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  Positioned(
                    top: playerTop,
                    left: side,
                    right: side,
                    bottom: compact ? 0 : null,
                    height: compact ? null : vh,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(compact ? 0 : 12),
                      child: Hero(
                        tag: 'youtube-video-${_currentVideo.videoId}',
                        flightShuttleBuilder:
                            (
                              flightContext,
                              animation,
                              flightDirection,
                              fromHeroContext,
                              toHeroContext,
                            ) => const ClipRRect(
                              borderRadius: BorderRadius.all(
                                Radius.circular(12),
                              ),
                              child: ColoredBox(color: Colors.black),
                            ),
                        child: _buildPlayerSurface(context),
                      ),
                    ),
                  ),
                  if (!compact)
                    Positioned(
                      top: playerTop + vh,
                      left: side,
                      right: side,
                      height: controls,
                      child: _buildPlaybackControls(context),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildScrollableContent(BuildContext context, double top) {
    if (_queue.length <= 1) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.fromLTRB(16, top, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Playlist Queue',
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.builder(
              controller: _queueScrollController,
              padding: const EdgeInsets.only(bottom: 20),
              itemCount: _queue.length,
              itemBuilder: (context, index) => _queueTile(context, index),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayerSurface(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_controllerReady)
          WebViewWidget(controller: _webViewController)
        else
          const ColoredBox(color: Colors.black),
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _videoRevealed ? 0 : 1,
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
            child: ColoredBox(
              color: const Color(0xFF101010),
              child: Center(
                child: _failure == null
                    ? const SizedBox.square(
                        dimension: 34,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: AppColors.accent,
                        ),
                      )
                    : const Icon(
                        Icons.ondemand_video_rounded,
                        color: Colors.white54,
                        size: 42,
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPlaybackControls(BuildContext context) {
    final restricted =
        _youtubeError == 101 || _youtubeError == 150 || _youtubeError == 152;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
      child: Column(
        children: [
          if (_failure != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _failure!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: AppColors.danger),
                  ),
                ),
                TextButton(
                  onPressed: restricted ? _watchOnYouTube : _retry,
                  child: Text(restricted ? 'Watch on YouTube' : 'Retry'),
                ),
              ],
            ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(30),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                child: Container(
                  height: 62,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: AppColors.surface.withAlpha(238),
                    borderRadius: BorderRadius.circular(30),
                    border: Border.all(
                      color: Colors.white.withAlpha(220),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.textPrimary.withAlpha(16),
                        blurRadius: 22,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _speedButton(context),
                      _controlButton(
                        tooltip: 'Back 5 seconds',
                        onPressed: _playerReady
                            ? () => _seekRelative(-5)
                            : null,
                        icon: Icons.replay_5_rounded,
                      ),
                      _controlButton(
                        tooltip: _isPlaying ? 'Pause' : 'Play',
                        onPressed: _playerReady ? _togglePlayback : null,
                        icon: _isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        prominent: true,
                      ),
                      _controlButton(
                        tooltip: 'Forward 5 seconds',
                        onPressed: _playerReady ? () => _seekRelative(5) : null,
                        icon: Icons.forward_5_rounded,
                      ),
                      _controlButton(
                        tooltip: 'Fullscreen',
                        onPressed: _toggleFullscreen,
                        icon: Icons.fullscreen_rounded,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _speedButton(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'Playback speed',
    onSelected: (value) {
      final rate = double.tryParse(value);
      if (rate != null) _setPlaybackRate(rate);
    },
    itemBuilder: (context) => [
      const PopupMenuItem<String>(
        enabled: false,
        child: Text('Playback speed'),
      ),
      for (final rate in _availablePlaybackRates.where(
        (rate) => rate >= 0.25 && rate <= 2,
      ))
        PopupMenuItem<String>(value: '$rate', child: Text('${rate}x')),
    ],
    child: Container(
      width: 46,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Text(
        '${_playbackRate}x',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
    ),
  );

  Widget _controlButton({
    required String tooltip,
    required VoidCallback? onPressed,
    required IconData icon,
    bool prominent = false,
  }) => IconButton(
    constraints: BoxConstraints.tightFor(
      width: prominent ? 48 : 34,
      height: prominent ? 48 : 36,
    ),
    padding: EdgeInsets.zero,
    visualDensity: VisualDensity.compact,
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon, size: prominent ? 32 : 21),
    style: prominent
        ? IconButton.styleFrom(
            backgroundColor: AppColors.accent,
            foregroundColor: AppColors.textPrimary,
          )
        : null,
  );

  Widget _queueTile(BuildContext context, int index) {
    final video = _queue[index];
    return YouTubePlaylistVideoRow(
      video: video,
      effectiveCompleted:
          _completionOverrides[video.videoId] ?? video.isCompleted,
      selected: index == _index,
      showDivider: index < _queue.length - 1,
      heroEnabled: false,
      onToggle: () => _toggleQueueCompletion(video),
      onOpen: () => _selectVideo(index, autoplay: true),
    );
  }
}
