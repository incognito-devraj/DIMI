import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

import '../data/database.dart';
import '../theme/app_theme.dart';

class PlannerShareEvent {
  const PlannerShareEvent({
    required this.title,
    required this.category,
    required this.completed,
    required this.date,
    required this.originalTime,
    required this.updatedTime,
  });

  factory PlannerShareEvent.fromTask(Task task, Reminder? reminder) {
    DateTime? original;
    final parts = task.dueTime?.split(':');
    if (parts != null && parts.length == 2) {
      final hour = int.tryParse(parts[0]);
      final minute = int.tryParse(parts[1]);
      if (hour != null &&
          minute != null &&
          hour >= 0 &&
          hour < 24 &&
          minute >= 0 &&
          minute < 60) {
        original = DateTime(
          task.dueDate.year,
          task.dueDate.month,
          task.dueDate.day,
          hour,
          minute,
        );
      }
    }
    final current = reminder?.dueAt;
    final changed =
        current != null &&
        original != null &&
        (current.year != original.year ||
            current.month != original.month ||
            current.day != original.day ||
            current.hour != original.hour ||
            current.minute != original.minute);
    return PlannerShareEvent(
      title: task.title,
      category: task.category,
      completed: task.isCompleted,
      date: task.dueDate,
      originalTime: original,
      updatedTime: changed ? current : null,
    );
  }

  final String title;
  final String category;
  final bool completed;
  final DateTime date;
  final DateTime? originalTime;
  final DateTime? updatedTime;

  DateTime? get displayTime => updatedTime ?? originalTime;

  String get textTime {
    final current = displayTime;
    if (current == null) return 'Time not set';
    final formatted = DateFormat('h:mm a').format(current);
    final original = originalTime;
    if (updatedTime == null || original == null) return formatted;
    return '$formatted (originally ${DateFormat('h:mm a').format(original)})';
  }
}

/// Formats local Planner data and opens Android's native share sheet.
/// No network calls or database mutations are performed here.
abstract final class PlannerShareService {
  static const _channel = MethodChannel('com.dimi.dimi_app/planner_share');
  static Future<ui.Image>? _logoImage;
  static Future<ui.Image>? _homeHeroImage;

  static String buildText({
    required String dateLabel,
    required List<PlannerShareEvent> events,
    String profileName = 'My',
  }) {
    final completed = events.where((event) => event.completed).length;
    final buffer = StringBuffer()
      ..writeln('*${_shareName(profileName)}\'s DIMI - $dateLabel*')
      ..writeln('${events.length} events · $completed completed')
      ..writeln();
    for (final event in events) {
      final time = event.displayTime == null
          ? 'Time not set'
          : DateFormat('h:mm a').format(event.displayTime!);
      final title = event.title.replaceAll(RegExp(r'\s+'), ' ').trim();
      // Native text shares stay plain text; single tildes render as strike
      // through in common messaging apps without adding status glyphs.
      final displayedTitle = event.completed ? '~$title~' : title;
      buffer.writeln('$time - $displayedTitle');
    }
    buffer.write('\n---');
    return buffer.toString();
  }

  static Future<void> shareText({
    required String dateLabel,
    required List<PlannerShareEvent> events,
    String profileName = 'My',
  }) => _channel.invokeMethod<void>('shareText', {
    'subject': 'Planner · $dateLabel',
    'text': buildText(
      dateLabel: dateLabel,
      events: events,
      profileName: profileName,
    ),
  });

  static String _shareName(String name) {
    final normalized = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty || normalized == 'DIMI user') return 'My';
    return normalized;
  }

  static Future<void> shareImage({
    required String dateLabel,
    required List<PlannerShareEvent> events,
    String profileName = 'DIMI user',
    String? profileImagePath,
  }) async {
    final png = await renderImage(
      dateLabel: dateLabel,
      events: events,
      profileName: profileName,
      profileImagePath: profileImagePath,
    );
    final directory = await getTemporaryDirectory();
    final shareDirectory = Directory('${directory.path}/planner_share');
    await shareDirectory.create(recursive: true);
    // A unique URI prevents receiving apps from showing a previously cached
    // Planner poster when the user shares an updated image again.
    final file = File(
      '${shareDirectory.path}/planner_${DateTime.now().microsecondsSinceEpoch}.png',
    );
    await file.writeAsBytes(png, flush: true);
    await _channel.invokeMethod<void>('shareImage', {
      'path': file.path,
      'subject': 'Planner · $dateLabel',
    });
  }

  static Future<Uint8List> renderImage({
    required String dateLabel,
    required List<PlannerShareEvent> events,
    String profileName = 'DIMI user',
    String? profileImagePath,
  }) async {
    final logo = await (_logoImage ??= _decodeAssetImage(
      'assets/logos/dimi_splash_logo.png',
      targetWidth: 160,
    ));
    final homeHero = await (_homeHeroImage ??= _decodeAssetImage(
      'assets/Greeting/GreetingsBG.png',
      targetWidth: 1440,
    ));
    final avatar = await _decodeProfileImage(profileImagePath);
    const width = 360.0;
    const horizontal = 16.0;
    const gap = 10.0;
    const cardWidth = width - horizontal * 2;
    const contentXOffset = 110.0;
    const textWidth = cardWidth - contentXOffset - 44.0;
    final completedCount = events.where((event) => event.completed).length;
    final normalizedName =
        profileName.trim().isEmpty || profileName == 'DIMI user'
        ? 'My'
        : profileName.trim();
    const headerLeft = horizontal;
    const logoTop = 12.0;
    const logoSize = 42.0;
    const identityTop = 64.0;
    const avatarSize = 24.0;
    const summaryTop = 118.0;
    const summaryHeight = 38.0;
    const cardsTop = summaryTop + summaryHeight + 12;
    const summaryLeftWidth = 146.0;
    final datePainter = TextPainter(
      text: TextSpan(
        text: dateLabel,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: Color(0xFF482512),
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: ui.TextDirection.ltr,
    )..layout(maxWidth: summaryLeftWidth - 24);
    final summary = TextPainter(
      text: TextSpan(
        text:
            '${events.length} event${events.length == 1 ? '' : 's'} · $completedCount completed',
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: Color(0xFF482512),
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: ui.TextDirection.ltr,
    )..layout(maxWidth: cardWidth - summaryLeftWidth - 20);
    final namePainter = TextPainter(
      text: TextSpan(
        text: normalizedName,
        style: const TextStyle(
          fontSize: 10,
          height: 1.12,
          fontWeight: FontWeight.w700,
          color: Color(0xFF21150F),
        ),
      ),
      maxLines: 2,
      ellipsis: '…',
      textDirection: ui.TextDirection.ltr,
    )..layout(maxWidth: width - horizontal * 2 - avatarSize - 24);
    final titlePainters = events
        .map(
          (event) => _textPainter(
            event.title,
            fontSize: 14,
            color: AppColors.textPrimary,
            weight: FontWeight.w600,
            maxWidth: textWidth,
          ),
        )
        .toList();
    final rowHeights = titlePainters
        .map(
          (painter) =>
              (painter.height + 26).clamp(48.0, double.infinity).toDouble(),
        )
        .toList();
    final rowsHeight =
        rowHeights.fold<double>(0, (sum, row) => sum + row) +
        (events.isEmpty ? 0 : (events.length - 1) * gap);
    final footerTop = cardsTop + rowsHeight + 12;
    final height = footerTop + 24;
    final recorder = ui.PictureRecorder();
    // Keep recorder coordinates and raster dimensions at the same 2x scale;
    // the old 3x canvas captured into a 2x image and cropped the right/bottom.
    final canvas = Canvas(recorder)..scale(2);
    final bounds = Rect.fromLTWH(0, 0, width, height);
    canvas.drawRect(bounds, Paint()..color = const Color(0xFFFFF5E8));
    final scenicHeight = cardsTop;
    final scenicRect = Rect.fromLTWH(0, 0, width, scenicHeight);
    canvas.drawImageRect(
      homeHero,
      _coverSourceRect(homeHero, scenicRect, alignmentX: 0.1),
      scenicRect,
      Paint()..filterQuality = FilterQuality.high,
    );
    canvas.drawRect(scenicRect, Paint()..color = const Color(0x10FFF4E8));
    canvas.drawRect(
      Rect.fromLTWH(0, scenicHeight - 108, width, 108),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00FFF5E8), Color(0xFFFFF5E8)],
        ).createShader(Rect.fromLTWH(0, scenicHeight - 108, width, 108)),
    );

    final logoRect = Rect.fromLTWH(
      headerLeft,
      logoTop,
      logoSize,
      logoSize * logo.height / logo.width,
    );
    canvas.drawImageRect(
      logo,
      Rect.fromLTWH(0, 0, logo.width.toDouble(), logo.height.toDouble()),
      logoRect,
      Paint()..filterQuality = FilterQuality.high,
    );
    final identityWidth = avatarSize + 12 + namePainter.width;
    final identityLeft = (width - identityWidth) / 2;
    final avatarCenter = Offset(
      identityLeft + avatarSize / 2,
      identityTop + avatarSize / 2,
    );
    canvas.drawCircle(
      avatarCenter,
      avatarSize / 2 + 2,
      Paint()..color = Colors.white,
    );
    final avatarRect = Rect.fromCircle(
      center: avatarCenter,
      radius: avatarSize / 2,
    );
    if (avatar != null) {
      canvas.save();
      canvas.clipPath(Path()..addOval(avatarRect));
      canvas.drawImageRect(
        avatar,
        _coverSourceRect(avatar, avatarRect),
        avatarRect,
        Paint()..filterQuality = FilterQuality.high,
      );
      canvas.restore();
    } else {
      canvas.drawCircle(
        avatarCenter,
        avatarSize / 2,
        Paint()..color = AppColors.accent,
      );
      final initial = _textPainter(
        normalizedName.isEmpty ? 'D' : normalizedName[0].toUpperCase(),
        fontSize: 24,
        color: Colors.white,
        weight: FontWeight.w700,
        maxWidth: avatarSize,
      )..layout(maxWidth: avatarSize);
      initial.paint(
        canvas,
        Offset(
          avatarCenter.dx - initial.width / 2,
          avatarCenter.dy - initial.height / 2,
        ),
      );
    }
    namePainter.paint(
      canvas,
      Offset(
        identityLeft + avatarSize + 12,
        identityTop + (avatarSize - namePainter.height) / 2,
      ),
    );
    final summaryRect = Rect.fromLTWH(
      horizontal,
      summaryTop,
      cardWidth,
      summaryHeight,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(summaryRect, const Radius.circular(20)),
      Paint()..color = const Color(0xDDFEF5E9),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(summaryRect, const Radius.circular(20)),
      Paint()
        ..color = const Color(0xA8FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final summaryDividerX = summaryRect.left + summaryLeftWidth;
    canvas.drawLine(
      Offset(summaryDividerX, summaryTop + 10),
      Offset(summaryDividerX, summaryTop + summaryHeight - 10),
      Paint()
        ..color = const Color(0x557A5A43)
        ..strokeWidth = 1,
    );
    datePainter.paint(
      canvas,
      Offset(
        summaryRect.left + 12,
        summaryTop + (summaryHeight - datePainter.height) / 2,
      ),
    );
    summary.paint(
      canvas,
      Offset(
        summaryDividerX + 10,
        summaryTop + (summaryHeight - summary.height) / 2,
      ),
    );
    var y = cardsTop;
    for (var index = 0; index < events.length; index++) {
      final event = events[index];
      final rowHeight = rowHeights[index];
      final rect = Rect.fromLTWH(horizontal, y, cardWidth, rowHeight);
      final cardPath = Path()
        ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(24)));
      canvas.drawShadow(cardPath, const Color(0x33000000), 4, true);
      canvas.drawPath(cardPath, Paint()..color = const Color(0xE6FFFDFC));
      canvas.drawPath(
        cardPath,
        Paint()
          ..color = const Color(0xBFFFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      // Reference ordering: time, orange marker, title, completion status.
      const categoryColor = Color(0xFFF5A623);
      final dividerX = horizontal + 91;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(dividerX, y + 12, 4, rowHeight - 24),
          const Radius.circular(4),
        ),
        Paint()..color = categoryColor,
      );
      final time = event.displayTime;
      final timeX = horizontal + 13;
      if (time != null) {
        _drawTime(
          canvas,
          time,
          Offset(timeX, y + (rowHeight - 21) / 2),
          fontSize: 12,
          periodSize: 9,
          color: AppColors.textPrimary,
          maxWidth: 78,
        );
      } else {
        _drawText(
          canvas,
          '—',
          Offset(timeX, y + (rowHeight - 18) / 2),
          fontSize: 15,
          weight: FontWeight.w700,
          color: AppColors.textSecondary,
        );
      }
      final titlePainter = titlePainters[index]..layout(maxWidth: textWidth);
      final contentX = horizontal + contentXOffset;
      final contentY = y + (rowHeight - titlePainter.height) / 2;
      titlePainter.paint(canvas, Offset(contentX, contentY));
      final checkCenter = Offset(
        horizontal + cardWidth - 24,
        y + rowHeight / 2,
      );
      canvas.drawCircle(
        checkCenter,
        12,
        Paint()
          ..color = event.completed ? AppColors.accent : Colors.transparent,
      );
      canvas.drawCircle(
        checkCenter,
        12,
        Paint()
          ..color = event.completed ? AppColors.accent : AppColors.divider
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      if (event.completed) {
        final check = Path()
          ..moveTo(checkCenter.dx - 5, checkCenter.dy)
          ..lineTo(checkCenter.dx - 1, checkCenter.dy + 4)
          ..lineTo(checkCenter.dx + 6, checkCenter.dy - 4);
        canvas.drawPath(
          check,
          Paint()
            ..color = AppColors.surface
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
      y += rowHeight + gap;
    }
    final footerText = _textPainter(
      'Plan · Track · Grow',
      fontSize: 13,
      color: const Color(0xFF482512),
      weight: FontWeight.w400,
      maxWidth: width - 40,
    )..layout(maxWidth: width - 40);
    footerText.paint(canvas, Offset((width - footerText.width) / 2, footerTop));
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      (width * 2).ceil(),
      (height * 2).ceil(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    avatar?.dispose();
    if (data == null) throw StateError('Could not create Planner image.');
    return data.buffer.asUint8List();
  }

  static Future<ui.Image> _decodeAssetImage(
    String asset, {
    required int targetWidth,
  }) async {
    final data = await rootBundle.load(asset);
    final codec = await ui.instantiateImageCodec(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      targetWidth: targetWidth,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  static void _drawText(
    Canvas canvas,
    String text,
    Offset offset, {
    required double fontSize,
    required FontWeight weight,
    required Color color,
    double maxWidth = 300,
  }) {
    final painter = _textPainter(
      text,
      fontSize: fontSize,
      color: color,
      weight: weight,
      maxWidth: maxWidth,
    )..layout(maxWidth: maxWidth);
    painter.paint(canvas, offset);
  }

  static Future<ui.Image?> _decodeProfileImage(String? path) async {
    if (path == null || path.trim().isEmpty) return null;
    try {
      final normalizedPath = path.trim();
      final Uint8List bytes;
      if (normalizedPath.startsWith('https://')) {
        final data = await NetworkAssetBundle(Uri.parse(normalizedPath))
            .load(normalizedPath)
            .timeout(const Duration(seconds: 3));
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } else {
        final file = File(normalizedPath);
        if (!await file.exists()) return null;
        bytes = await file.readAsBytes();
      }
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 256);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (_) {
      return null;
    }
  }

  static Rect _coverSourceRect(
    ui.Image image,
    Rect destination, {
    double alignmentX = 0.5,
  }) {
    final sourceAspect = image.width / image.height;
    final destinationAspect = destination.width / destination.height;
    if (sourceAspect > destinationAspect) {
      final cropWidth = image.height * destinationAspect;
      return Rect.fromLTWH(
        (image.width - cropWidth) * alignmentX,
        0,
        cropWidth,
        image.height.toDouble(),
      );
    }
    final cropHeight = image.width / destinationAspect;
    return Rect.fromLTWH(
      0,
      (image.height - cropHeight) / 2,
      image.width.toDouble(),
      cropHeight,
    );
  }

  static void _drawTime(
    Canvas canvas,
    DateTime time,
    Offset offset, {
    required double fontSize,
    required double periodSize,
    required Color color,
    required double maxWidth,
    bool strikeThrough = false,
  }) {
    final main = _textPainter(
      DateFormat('h:mm').format(time),
      fontSize: fontSize,
      color: color,
      weight: strikeThrough ? FontWeight.w400 : FontWeight.w700,
      maxWidth: maxWidth,
    )..layout(maxWidth: maxWidth);
    final period = _textPainter(
      DateFormat('a').format(time),
      fontSize: periodSize,
      color: color,
      weight: FontWeight.w600,
      maxWidth: maxWidth - main.width - 2,
    )..layout(maxWidth: maxWidth - main.width - 2);
    main.paint(canvas, offset);
    period.paint(
      canvas,
      Offset(
        offset.dx + main.width + 2,
        offset.dy + main.height - period.height,
      ),
    );
    if (strikeThrough) {
      canvas.drawLine(
        Offset(offset.dx, offset.dy + main.height / 2),
        Offset(
          offset.dx + main.width + period.width + 2,
          offset.dy + main.height / 2,
        ),
        Paint()
          ..color = color
          ..strokeWidth = 1,
      );
    }
  }

  static TextPainter _textPainter(
    String text, {
    required double fontSize,
    required Color color,
    required FontWeight weight,
    required double maxWidth,
  }) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(fontSize: fontSize, fontWeight: weight, color: color),
    ),
    textDirection: ui.TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
}
