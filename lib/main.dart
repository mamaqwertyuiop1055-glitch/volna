import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

const exts = ['mp3', 'm4a', 'aac', 'wav', 'flac'];
const card = Color(0xFF141414), pill = Color(0xFF1C1C1E), soft = Color(0xFF8E8E93);

const moodQueries = {
  'sad': ['sad songs', 'depression playlist', 'грустные песни', 'melancholy'],
  'happy': ['happy songs', 'upbeat pop', 'весёлые песни', 'dance hits'],
  'night': ['night chill', 'late night lofi', 'тихие песни для ночи'],
  'aggressive': ['phonk', 'hard rock', 'metal', 'агрессивные песни'],
  'calm': ['calm piano', 'relaxing music', 'спокойная музыка'],
};
const moodLabels = {
  '': 'Всё',
  'sad': 'Грустные',
  'happy': 'Весёлые',
  'night': 'Ночь',
  'aggressive': 'Агрессивные',
  'calm': 'Спокойные',
};
const moodTags = {
  'sad': ['sad', 'depress', 'melanchol', 'груст', 'депресс', 'печаль', 'тоска'],
  'happy': ['happy', 'upbeat', 'dance', 'pop', 'весел', 'радост', 'танц'],
  'night': ['night', 'chill', 'lofi', 'ambient', 'ночь', 'тих', 'спокой'],
  'aggressive': ['phonk', 'rock', 'metal', 'hard', 'агресс'],
  'calm': ['calm', 'piano', 'relax', 'спокой', 'медитац'],
};
const vizLabels = {'lava': 'Лава', 'wave': 'Волна', 'bars': 'Спектр', 'dots': 'Точки'};
const sourceLabels = {'direct': 'Прямой YouTube', 'server': 'Через ПК', 'local': 'Локально'};

Future<void> main() async {
  await JustAudioBackground.init(
      androidNotificationChannelId: 'volna.audio',
      androidNotificationChannelName: 'Волна');
  runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorScheme: const ColorScheme.dark(
              primary: Colors.white, onPrimary: Colors.black, surface: Colors.black),
          scaffoldBackgroundColor: Colors.black,
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent),
      home: const Home()));
}

String norm(String t) => t.toLowerCase().replaceAll('ё', 'е').trim();
String greeting() {
  final h = DateTime.now().hour;
  return h < 6 ? 'Доброй ночи' : h < 12 ? 'Доброе утро' : h < 18 ? 'Добрый день' : 'Добрый вечер';
}
String nameOf(String p) => p.split('/').last.replaceFirst(RegExp(r'\.[^.]+$'), '');
String fmtTime(int sec) => '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';
final _uuidRe = RegExp(r'^[0-9a-fA-F_\-]{12,}$');
final _ytIdRe = RegExp(r'^[a-zA-Z0-9_-]{11}$');
String _safe(String id) => id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');

bool _looksUuid(String s) {
  final t = s.trim();
  if (t.isEmpty) return false;
  if (_uuidRe.hasMatch(t)) return true;
  final cleaned = t.replaceAll(RegExp(r'[\s\-_.]'), '');
  return cleaned.length >= 16 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(cleaned);
}

class TrackMeta {
  final String title, artist, album;
  final int duration;
  final Uint8List? art;
  const TrackMeta(this.title, this.artist, this.album, this.duration, this.art);
}

String _decodeText(List<int> b) {
  if (b.isEmpty) return '';
  final enc = b[0];
  final bytes = b.sublist(1);
  String s;
  if (enc == 0) {
    s = latin1.decode(bytes, allowInvalid: true);
  } else if (enc == 1 || enc == 2) {
    var big = enc == 2;
    var start = 0;
    if (enc == 1 && bytes.length >= 2) {
      if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
        big = true;
        start = 2;
      } else if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
        big = false;
        start = 2;
      }
    }
    final units = <int>[];
    for (var i = start; i + 1 < bytes.length; i += 2) {
      units.add(big ? (bytes[i] << 8 | bytes[i + 1]) : (bytes[i + 1] << 8 | bytes[i]));
    }
    s = String.fromCharCodes(units);
  } else {
    s = utf8.decode(bytes, allowMalformed: true);
  }
  final z = s.indexOf('\u0000');
  if (z >= 0) s = s.substring(0, z);
  return s.trim();
}

TrackMeta? readMeta(File f) {
  RandomAccessFile? r;
  try {
    r = f.openSync();
    final h = r.readSync(10);
    if (h.length < 10 || String.fromCharCodes(h.take(3)) != 'ID3' || h[3] < 3) return null;
    int num(List<int> b, int bits) => b.fold(0, (a, x) => (a << bits) | x);
    final len = num(h.sublist(6), 7);
    if (len <= 0 || len > 12 * 1024 * 1024) return null;
    final d = r.readSync(len);
    String title = '', artist = '', album = '';
    var durSec = 0;
    Uint8List? art;
    var i = 0;
    while (i + 10 < d.length && d[i] != 0) {
      final frameId = String.fromCharCodes(d.sublist(i, i + 4));
      final size = num(d.sublist(i + 4, i + 8), h[3] == 4 ? 7 : 8);
      if (size <= 0 || i + 10 + size > d.length) break;
      final data = d.sublist(i + 10, i + 10 + size);
      if (frameId == 'TIT2') title = _decodeText(data);
      if (frameId == 'TPE1') artist = _decodeText(data);
      if (frameId == 'TALB') album = _decodeText(data);
      if (frameId == 'TLEN') {
        final v = int.tryParse(_decodeText(data)) ?? 0;
        if (v > 0) durSec = v ~/ 1000;
      }
      if (frameId == 'APIC') {
        for (var j = 0; j < data.length - 4; j++) {
          final jpg = data[j] == 0xFF && data[j + 1] == 0xD8 && data[j + 2] == 0xFF;
          final png = data[j] == 0x89 && data[j + 1] == 0x50 && data[j + 2] == 0x4E;
          if (jpg || png) {
            art = Uint8List.fromList(data.sublist(j));
            break;
          }
        }
      }
      i += 10 + size;
    }
    return TrackMeta(title, artist, album, durSec, art);
  } catch (_) {
    return null;
  } finally {
    r?.closeSync();
  }
}

Future<Map<String, TrackMeta>> readMetas(List<String> list) =>
    Isolate.run(() {
      final out = <String, TrackMeta>{};
      for (final p in list) {
        final m = readMeta(File(p));
        if (m != null) out[p] = m;
      }
      return out;
    });

class OnlineTrack {
  final String id, title, artist, cover;
  final int durationSec;
  const OnlineTrack(this.id, this.title, this.artist, this.cover, this.durationSec);
  Map<String, dynamic> toJson() =>
      {'id': id, 'title': title, 'artist': artist, 'cover': cover, 'd': durationSec};
  factory OnlineTrack.fromJson(Map m) => OnlineTrack(
        '${m['id']}',
        '${m['title']}',
        '${m['artist']}',
        '${m['cover'] ?? ''}',
        m['d'] as int? ?? 0,
      );
}

class LyricLine {
  final Duration time;
  final String text;
  const LyricLine(this.time, this.text);
}

class LyricsService {
  static Future<List<LyricLine>> fetch(
      {required String title, required String artist, Duration? duration}) async {
    if (title.trim().isEmpty || title == 'Без названия') return [];
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      dynamic best;
      for (final path in [
        '/api/search?track_name=${Uri.encodeQueryComponent(title)}&artist_name=${Uri.encodeQueryComponent(artist)}',
        '/api/search?q=${Uri.encodeQueryComponent('$artist $title')}',
        '/api/search?q=${Uri.encodeQueryComponent(title)}',
      ]) {
        try {
          final req = await c.getUrl(Uri.parse('https://lrclib.net$path'));
          req.headers.set('User-Agent', 'Volna/1.0');
          final res = await req.close().timeout(const Duration(seconds: 12));
          if (res.statusCode != 200) continue;
          final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 12));
          final list = jsonDecode(body);
          if (list is! List || list.isEmpty) continue;
          for (final it in list) {
            if (it is! Map) continue;
            final synced = '${it['syncedLyrics'] ?? ''}'.trim();
            if (synced.isEmpty) continue;
            final d = (it['duration'] as num?)?.toInt() ?? 0;
            if (duration != null && duration.inSeconds > 0 && (d - duration.inSeconds).abs() <= 3) {
              best = it;
              break;
            }
            best ??= it;
          }
          if (best != null) break;
        } catch (_) {}
      }
      if (best == null) return [];
      final synced = '${best['syncedLyrics'] ?? ''}'.trim();
      if (synced.isNotEmpty) return _parseLrc(synced);
      final plain = '${best['plainLyrics'] ?? ''}'.trim();
      if (plain.isNotEmpty) {
        return plain
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .map((t) => LyricLine(Duration.zero, t.trim()))
            .toList();
      }
      return [];
    } catch (_) {
      return [];
    } finally {
      c.close();
    }
  }

  static List<LyricLine> _parseLrc(String lrc) {
    final re = RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\](.*)');
    final lines = <LyricLine>[];
    for (final raw in lrc.split('\n')) {
      final m = re.firstMatch(raw);
      if (m == null) continue;
      final min = int.tryParse(m.group(1)!) ?? 0;
      final sec = double.tryParse(m.group(2)!) ?? 0;
      final text = (m.group(3) ?? '').trim();
      if (text.isEmpty) continue;
      lines.add(LyricLine(Duration(milliseconds: (min * 60000 + sec * 1000).round()), text));
    }
    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }
}

class ShimmerText extends StatefulWidget {
  final String text;
  final TextStyle style;
  const ShimmerText(this.text, this.style, {super.key});
  @override
  State<ShimmerText> createState() => _ShimmerTextState();
}

class _ShimmerTextState extends State<ShimmerText> with SingleTickerProviderStateMixin {
  late final AnimationController c =
      AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: c,
        builder: (_, __) => ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: const [Color(0xFFFFFFFF), Color(0xFF8A8A8A), Color(0xFFFFFFFF)],
            stops: [
              (c.value - .25).clamp(0.0, 1.0),
              c.value.clamp(0.0, 1.0),
              (c.value + .25).clamp(0.0, 1.0),
            ],
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
          ).createShader(bounds),
          child: Text(widget.text, style: widget.style),
        ),
      );
}

class LyricsView extends StatefulWidget {
  final List<LyricLine> lines;
  final Duration position;
  final bool hasSync;
  const LyricsView(
      {super.key, required this.lines, required this.position, required this.hasSync});
  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  int _lastIndex = -1;

  int get _current {
    if (!widget.hasSync) return -1;
    var idx = 0;
    for (var i = 0; i < widget.lines.length; i++) {
      if (widget.lines[i].time <= widget.position) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  @override
  void didUpdateWidget(covariant LyricsView old) {
    super.didUpdateWidget(old);
    if (!widget.hasSync) return;
    final cur = _current;
    if (cur != _lastIndex) {
      _lastIndex = cur;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scroll.hasClients) return;
        final target = (cur * 68.0 - 120).clamp(0.0, _scroll.position.maxScrollExtent);
        _scroll.animateTo(target,
            duration: const Duration(milliseconds: 420), curve: Curves.easeOutCubic);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.lines.isEmpty) {
      return const Center(
          child: Text('Текст не найден', style: TextStyle(color: soft, fontSize: 16)));
    }
    if (!widget.hasSync) {
      return ListView(
        controller: _scroll,
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
        children: [
          for (final l in widget.lines)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(l.text,
                    style: const TextStyle(fontSize: 20, height: 1.35, color: Colors.white70))),
        ],
      );
    }
    final cur = _current;
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 80),
      itemCount: widget.lines.length,
      itemBuilder: (_, i) {
        final l = widget.lines[i];
        final isCur = i == cur;
        final isPast = i < cur;
        final baseStyle = TextStyle(
          fontSize: isCur ? 24 : 20,
          height: 1.35,
          fontWeight: isCur ? FontWeight.w800 : FontWeight.w500,
          color: isCur ? Colors.white : (isPast ? Colors.white38 : Colors.white60),
        );
        return Padding(
          padding: EdgeInsets.symmetric(vertical: isCur ? 14 : 10),
          child: isCur
              ? ShimmerText(l.text, baseStyle)
              : AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 250),
                  style: baseStyle,
                  child: Text(l.text),
                ),
        );
      },
    );
  }
}

class LavaDots extends CustomPainter {
  LavaDots({required this.t, this.playing = false});
  final double t;
  final bool playing;

  static const _blobs = [
    _MetaBlob(0.42, 0.48, 0.27, 0.18, 0.12, 1, 0.0),
    _MetaBlob(0.58, 0.52, 0.28, 0.20, 0.15, -1, 1.3),
    _MetaBlob(0.34, 0.56, 0.22, 0.14, 0.16, 2, 2.1),
    _MetaBlob(0.66, 0.44, 0.22, 0.16, 0.14, -2, 3.4),
    _MetaBlob(0.50, 0.50, 0.24, 0.12, 0.18, 1, 4.7),
  ];

  @override
  void paint(Canvas c, Size s) {
    const step = 8.0;
    final aspect = s.width / s.height;
    for (double y = step / 2; y < s.height; y += step) {
      for (double x = step / 2; x < s.width; x += step) {
        final u = x / s.width, v = y / s.height;
        double field = 0;
        for (final b in _blobs) {
          final bx = b.cx + sin(t * b.freq + b.phase) * b.ax;
          final by = b.cy + cos(t * b.freq * 0.85 + b.phase) * b.ay;
          final dx = (u - bx) * aspect, dy = v - by;
          field += (b.r * b.r) / (dx * dx + dy * dy + 0.006);
        }
        if (field < 0.58) continue;
        final k = ((field - 0.58) / 1.4).clamp(0.0, 1.0);
        final r = (playing ? 0.9 : 0.7) + k * (playing ? 2.5 : 2.1);
        final alpha = (0.18 + k * 0.82).clamp(0.0, 1.0);
        c.drawCircle(Offset(x, y), r, Paint()..color = Colors.white.withValues(alpha: alpha));
      }
    }
  }

  @override
  bool shouldRepaint(covariant LavaDots old) => old.t != t || old.playing != playing;
}

class _MetaBlob {
  final double cx, cy, r, ax, ay, freq, phase;
  const _MetaBlob(this.cx, this.cy, this.r, this.ax, this.ay, this.freq, this.phase);
}

class WaveDots extends CustomPainter {
  WaveDots(this.t, {this.playing = false});
  final double t;
  final bool playing;
  @override
  void paint(Canvas c, Size s) {
    for (var y = 8.0; y < s.height; y += 8) {
      for (var x = 8.0; x < s.width; x += 8) {
        final dx = (x - s.width / 2) / (s.width * .44);
        final dy = (y - s.height / 2) / (s.height * .45);
        final wave = sin(x * .035 + t * 2 * pi) * sin(y * .045 - t * 2 * pi);
        final f = 1 - sqrt(dx * dx + dy * dy) + wave * .2;
        if (f > .06) {
          c.drawCircle(Offset(x, y), 1 + f * 2.6,
              Paint()..color = Colors.white.withValues(alpha: (.2 + f * .8).clamp(0, 1)));
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant WaveDots old) => old.t != t || old.playing != playing;
}

class BarsViz extends CustomPainter {
  BarsViz(this.t, {this.playing = false});
  final double t;
  final bool playing;
  @override
  void paint(Canvas c, Size s) {
    const count = 42;
    final barW = s.width / count;
    for (var i = 0; i < count; i++) {
      double h;
      if (playing) {
        h = 0.3 + sin(t * 3 + i * 0.4) * 0.25 + sin(t * 5 + i * 0.9) * 0.2 + sin(t * 2 + i * 0.15) * 0.15;
      } else {
        h = 0.25;
      }
      h = h.clamp(0.08, 1.0);
      final barH = s.height * h;
      c.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(i * barW + barW * 0.22, s.height - barH, barW * 0.56, barH),
              const Radius.circular(2)),
          Paint()..color = Colors.white.withValues(alpha: 0.85));
    }
  }

  @override
  bool shouldRepaint(covariant BarsViz old) => old.t != t || old.playing != playing;
}

class PointsViz extends CustomPainter {
  PointsViz(this.t, {this.playing = false});
  final double t;
  final bool playing;
  @override
  void paint(Canvas c, Size s) {
    const step = 8.0;
    for (double y = step / 2; y < s.height; y += step) {
      for (double x = step / 2; x < s.width; x += step) {
        final f = 0.5 + 0.5 * sin(x * 0.03 + y * 0.02 + t * 2);
        final r = 0.8 + f * 2.0;
        final alpha = 0.15 + f * 0.7;
        c.drawCircle(Offset(x, y), r, Paint()..color = Colors.white.withValues(alpha: alpha));
      }
    }
  }

  @override
  bool shouldRepaint(covariant PointsViz old) => old.t != t || old.playing != playing;
}

CustomPainter vizPainter(String type, double t, bool playing) {
  switch (type) {
    case 'wave':
      return WaveDots(t, playing: playing);
    case 'bars':
      return BarsViz(t, playing: playing);
    case 'dots':
      return PointsViz(t, playing: playing);
    case 'lava':
    default:
      return LavaDots(t: t, playing: playing);
  }
}

class Wavy extends CustomPainter {
  Wavy(this.at, this.phase);
  final double at;
  final double? phase;
  @override
  void paint(Canvas c, Size s) {
    final mid = s.height / 2, x = s.width * at;
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4;
    final rest = Paint()
      ..color = const Color(0xFF3A3A3C)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 4;
    final path = Path()..moveTo(0, mid);
    for (var v = 0.0; v < x; v += 1.5) {
      final p = phase;
      final fade = min((x - v) / 12, (v + 6) / 12).clamp(0.0, 1.0);
      path.lineTo(v, mid + (p == null ? 0 : 6 * fade * sin((v - p) / 5)));
    }
    path.lineTo(x, mid);
    c.drawPath(path, line);
    c.drawLine(Offset(x, mid - 10), Offset(x, mid + 10), line);
    if (x + 8 < s.width) c.drawLine(Offset(x + 8, mid), Offset(s.width, mid), rest);
  }

  @override
  bool shouldRepaint(Wavy old) => true;
}

class PlayerBackdrop extends StatelessWidget {
  const PlayerBackdrop(
      {super.key, required this.art, required this.hue, this.viz = 'lava', this.t = 0});
  final ImageProvider? art;
  final double hue;
  final String viz;
  final double t;

  @override
  Widget build(BuildContext context) {
    final accent = HSLColor.fromAHSL(1, hue, .55, .45).toColor();
    return Stack(fit: StackFit.expand, children: [
      if (art != null)
        RepaintBoundary(
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 42, sigmaY: 42),
            child: Transform.scale(
              scale: 1.35,
              child: Image(
                  image: art!,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => Container(color: Colors.black)),
            ),
          ),
        )
      else
        DecoratedBox(
            decoration: BoxDecoration(
                gradient: RadialGradient(
                    center: Alignment.topCenter, radius: 1.2, colors: [accent, Colors.black]))),
      DecoratedBox(
          decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
            accent.withValues(alpha: .18),
            Colors.black.withValues(alpha: .55),
            Colors.black
          ],
                  stops: const [0.0, 0.55, 1.0]))),
      Opacity(
          opacity: art == null ? 0.35 : 0.15,
          child: CustomPaint(painter: vizPainter(viz, t, true))),
    ]);
  }
}

class AnimatedMissingCover extends StatefulWidget {
  const AnimatedMissingCover({super.key, required this.size, required this.hue});
  final double size;
  final double hue;
  @override
  State<AnimatedMissingCover> createState() => _AnimatedMissingCoverState();
}

class _AnimatedMissingCoverState extends State<AnimatedMissingCover>
    with SingleTickerProviderStateMixin {
  late final AnimationController c =
      AnimationController(vsync: this, duration: const Duration(seconds: 6))..repeat();
  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hue = widget.hue;
    return Container(
      width: widget.size,
      height: widget.size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.size * .2),
          gradient: RadialGradient(colors: [
            HSLColor.fromAHSL(1, hue, .6, .5).toColor(),
            pill,
          ])),
      child: AnimatedBuilder(
        animation: c,
        builder: (_, __) => CustomPaint(
          painter: WaveDots(c.value * 2 * pi, playing: true),
        ),
      ),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with TickerProviderStateMixin {
  final player = AudioPlayer();
  final yt = YoutubeExplode();
  late final anim = AnimationController(vsync: this, duration: const Duration(seconds: 4));
  late final lavaAnim =
      AnimationController(vsync: this, duration: const Duration(seconds: 12))..repeat();
  late Directory dir;

  List<String> songs = [];
  Map<String, TrackMeta> metas = {};
  Map<String, OnlineTrack> onlineCache = {};
  List<String> recent = [];
  Set<String> likes = {};
  Set<String> hidden = {};
  Map<String, String> mood = {};
  Map<String, int> taste = {};
  Map<String, Map<String, String>> edits = {};

  String source = 'direct';
  String serverUrl = 'http://192.168.1.145:8000';
  String viz = 'lava';
  bool warningsHidden = false;
  String nick = '';
  bool onboarded = false;

  int listenSeconds = 0;
  int firstRunMs = 0;
  final Set<String> nightTracks = {};

  String currentMood = '';
  List<String> playQueue = [];
  int playIndex = 0;
  bool waveActive = false;
  bool shuffle = false, repeat = false;
  bool _resolving = false;
  String? _resolvingId;
  int _playFailures = 0;

  String query = '';
  String net = '';
  List<OnlineTrack> found = [];

  int tab = 0;
  bool busy = false, searched = false, ready = false;
  int seq = 0;
  Timer? debounce, sleep, listenTimer;
  Future<void> saving = Future.value();
  final subs = <StreamSubscription>[];
  final artCache = <String, ImageProvider?>{};

  File get state => File('${dir.path}/state.json');
  File get cacheFile => File('${dir.path}/online_cache.json');

  @override
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    debounce?.cancel();
    sleep?.cancel();
    listenTimer?.cancel();
    anim.dispose();
    lavaAnim.dispose();
    player.dispose();
    yt.close();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    dir = await getApplicationDocumentsDirectory();
    Map s = {};
    try {
      s = jsonDecode(await state.readAsString());
    } catch (_) {}
    hidden = Set<String>.from(s['hidden'] ?? []);
    likes = Set<String>.from(s['likes'] ?? []);
    recent = List<String>.from(s['recent'] ?? []);
    mood = Map<String, String>.from(s['mood'] ?? {});
    currentMood = s['currentMood'] ?? '';
    source = s['source'] ?? 'direct';
    serverUrl = s['serverUrl'] ?? 'http://192.168.1.145:8000';
    viz = s['viz'] ?? 'lava';
    warningsHidden = s['warningsHidden'] ?? false;
    nick = s['nick'] ?? '';
    onboarded = s['onboarded'] ?? false;
    listenSeconds = s['listenSeconds'] ?? 0;
    firstRunMs = s['firstRun'] ?? DateTime.now().millisecondsSinceEpoch;
    taste = {};
    if (s['taste'] is Map) {
      (s['taste'] as Map).forEach((k, v) => taste['$k'] = int.tryParse('$v') ?? 1);
    }
    edits = {};
    if (s['edits'] is Map) {
      (s['edits'] as Map).forEach((k, v) {
        if (v is Map) edits['$k'] = {for (final e in v.entries) '${e.key}': '${e.value}'};
      });
    }
    try {
      final yc = jsonDecode(await cacheFile.readAsString()) as Map;
      onlineCache = {for (final e in yc.entries) e.key: OnlineTrack.fromJson(e.value)};
    } catch (_) {}

    onlineCache.removeWhere((k, _) => !_ytIdRe.hasMatch(k));
    bool validId(String id) {
      if (!id.startsWith('on:')) return true;
      return _ytIdRe.hasMatch(id.substring(3));
    }
    recent = recent.where(validId).toList();
    likes = likes.where(validId).toSet();
    hidden = hidden.where(validId).toSet();

    await scan();
    if (mounted) setState(() => ready = true);

    subs.add(player.playingStream.listen((on) {
      on ? anim.repeat() : anim.stop();
      if (mounted) setState(() {});
    }));
    subs.add(player.processingStateStream.listen((st) {
      if (st == ProcessingState.completed) {
        if (repeat) {
          player.seek(Duration.zero);
          player.play();
        } else if (playIndex + 1 < playQueue.length) {
          jumpTo(playIndex + 1);
        } else if (waveActive) {
          addMoreWave();
        }
      }
      if (mounted) setState(() {});
    }));
    subs.add(player.playbackEventStream.listen(
      (_) {},
      onError: (Object e, StackTrace st) {
        if (mounted) say('Ошибка плеера');
      },
    ));
    listenTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (player.playing) {
        listenSeconds += 30;
        save();
      }
    });
  }

  void save() {
    final data = jsonEncode({
      'hidden': hidden.toList(),
      'likes': likes.toList(),
      'recent': recent,
      'mood': mood,
      'currentMood': currentMood,
      'source': source,
      'serverUrl': serverUrl,
      'viz': viz,
      'warningsHidden': warningsHidden,
      'nick': nick,
      'onboarded': onboarded,
      'taste': taste,
      'edits': edits,
      'listenSeconds': listenSeconds,
      'firstRun': firstRunMs,
    });
    saving = saving.then((_) => state.writeAsString(data)).then((_) {}).catchError((_) {});
    final yc = jsonEncode({for (final e in onlineCache.entries) e.key: e.value.toJson()});
    cacheFile.writeAsString(yc).catchError((_) => 0);
  }

  Future<void> scan() async {
    final all = await dir.list(recursive: true).toList();
    final paths = all
        .whereType<File>()
        .map((f) => f.path)
        .where((p) => exts.contains(p.split('.').last.toLowerCase()))
        .toList();
    final data = await readMetas(paths);
    if (!mounted) return;
    setState(() {
      metas = data;
      artCache.clear();
      songs = paths..sort((a, b) => titleOf(a).toLowerCase().compareTo(titleOf(b).toLowerCase()));
      for (final e in data.entries) {
        final art = e.value.art;
        if (art != null && !File('${e.key}.jpg').existsSync()) artCache[e.key] = MemoryImage(art);
      }
    });
    enrichLocalCovers();
  }

  Future<void> enrichLocalCovers() async {
    for (final p in songs) {
      if (File('$p.jpg').existsSync()) continue;
      final title = titleOf(p);
      final artist = artistOf(p);
      if (title == 'Без названия' || title == 'Трек') continue;
      try {
        final cover = await fetchCoverBytes('$artist $title');
        if (cover != null && cover.isNotEmpty) {
          await File('$p.jpg').writeAsBytes(cover);
          if (mounted) setState(() => artCache[p] = FileImage(File('$p.jpg')));
        }
      } catch (_) {}
    }
  }

  void say(String t) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(t), duration: const Duration(seconds: 3)));
    }
  }

  String onlineId(String raw) => 'on:$raw';
  bool isOnline(String id) => id.startsWith('on:');

  String _fileTitle(String p) {
    final m = metas[p];
    if (m != null && m.title.trim().isNotEmpty && !_looksUuid(m.title)) {
      return m.title.trim();
    }
    final n = nameOf(p);
    if (_looksUuid(n)) return 'Без названия';
    return n.contains(' - ') ? n.split(' - ').last : n;
  }

  String _fileArtist(String p) {
    final m = metas[p];
    if (m != null && m.artist.trim().isNotEmpty && !_looksUuid(m.artist)) return m.artist.trim();
    final n = nameOf(p);
    if (n.contains(' - ') && !_looksUuid(n.split(' - ').first)) {
      return n.split(' - ').first;
    }
    return 'Волна';
  }

  String titleOf(String id) {
    final e = edits[id];
    if (e != null && (e['title'] ?? '').isNotEmpty) return e['title']!;
    if (isOnline(id)) return onlineCache[id.substring(3)]?.title ?? 'Трек';
    return _fileTitle(id);
  }

  String artistOf(String id) {
    final e = edits[id];
    if (e != null && (e['artist'] ?? '').isNotEmpty) return e['artist']!;
    if (isOnline(id)) return onlineCache[id.substring(3)]?.artist ?? 'Артист';
    return _fileArtist(id);
  }

  String moodOf(String id) {
    final e = edits[id];
    if (e != null && (e['mood'] ?? '').isNotEmpty) return e['mood']!;
    if (!isOnline(id)) return mood[id] ?? '';
    return '';
  }

  int durationOf(String id) {
    if (isOnline(id)) return onlineCache[id.substring(3)]?.durationSec ?? 0;
    return metas[id]?.duration ?? 0;
  }

  File _customCoverFile(String id) => File('${dir.path}/cover_${_safe(id)}.jpg');

  ImageProvider? artOf(String id) {
    final custom = _customCoverFile(id);
    if (custom.existsSync()) return FileImage(custom);
    if (isOnline(id)) {
      final u = onlineCache[id.substring(3)]?.cover;
      return u == null || u.isEmpty ? null : NetworkImage(u);
    }
    final side = File('$id.jpg');
    if (side.existsSync()) return FileImage(side);
    return artCache[id];
  }

  Widget cover(String id, double size) {
    final art = artOf(id);
    final hue = (titleOf(id).hashCode % 360).toDouble();
    if (art == null && size >= 80) {
      return AnimatedMissingCover(size: size, hue: hue);
    }
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * .2),
          gradient: RadialGradient(colors: [HSLColor.fromAHSL(1, hue, .6, .55).toColor(), pill])),
      child: art == null
          ? Icon(Icons.music_note_rounded, size: size * .4)
          : Image(
              image: art,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Icon(Icons.music_note_rounded, size: size * .4)),
    );
  }

  Future<dynamic> _httpJson(String url) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'Mozilla/5.0');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw Exception('http ${res.statusCode}');
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
      return jsonDecode(body);
    } finally {
      c.close();
    }
  }

  Future<Uint8List?> _httpBytes(String url) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'Mozilla/5.0');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      return Uint8List.fromList(bytes);
    } catch (_) {
      return null;
    } finally {
      c.close();
    }
  }

  Future<Uint8List?> fetchCoverBytes(String q) async {
    try {
      final j = await _httpJson('https://api.deezer.com/search?q=${Uri.encodeQueryComponent(q)}&limit=1');
      final data = j['data'] as List?;
      if (data != null && data.isNotEmpty) {
        final cover = data.first['album']?['cover_big'] as String?;
        if (cover != null && cover.isNotEmpty) return await _httpBytes(cover);
      }
    } catch (_) {}
    return null;
  }

  Future<List<OnlineTrack>> searchDirect(String query, {int limit = 20}) async {
    final out = <OnlineTrack>[];
    try {
      final results = await yt.search.search(query).timeout(const Duration(seconds: 20));
      for (final v in results) {
        final dur = v.duration;
        if (dur == null || dur.inSeconds < 20 || dur.inSeconds > 1200) continue;
        final id = v.id.value;
        if (!_ytIdRe.hasMatch(id)) continue;
        final t = OnlineTrack(
          id,
          v.title,
          v.author,
          '${v.thumbnails.highResUrl}',
          dur.inSeconds,
        );
        out.add(t);
        onlineCache[id] = t;
        if (out.length >= limit) break;
      }
    } catch (_) {}
    return out;
  }

  Future<List<OnlineTrack>> searchServerQ(String query, {int limit = 20}) async {
    final out = <OnlineTrack>[];
    try {
      final j = await _httpJson('$serverUrl/search?q=${Uri.encodeQueryComponent(query)}&limit=$limit');
      final items = (j['items'] as List?) ?? [];
      for (final it in items) {
        if (it is! Map) continue;
        final vid = '${it['id'] ?? ''}'.trim();
        if (!_ytIdRe.hasMatch(vid)) continue;
        final dur = int.tryParse('${it['duration'] ?? 0}') ?? 0;
        if (dur > 0 && (dur < 20 || dur > 1200)) continue;
        final t = OnlineTrack(
          vid,
          '${it['title'] ?? ''}',
          '${it['artist'] ?? 'YouTube'}',
          '${it['thumb'] ?? 'https://i.ytimg.com/vi/$vid/hqdefault.jpg'}',
          dur,
        );
        out.add(t);
        onlineCache[vid] = t;
      }
    } catch (_) {}
    return out;
  }

  Future<List<OnlineTrack>> searchOnline(String query, {int limit = 20}) async {
    if (source == 'local') return [];
    if (source == 'server') return searchServerQ(query, limit: limit);
    final direct = await searchDirect(query, limit: limit);
    if (direct.isNotEmpty) return direct;
    return searchServerQ(query, limit: limit);
  }

  Future<Uri> directAudioUrl(String videoId) async {
    final manifest =
        await yt.videos.streamsClient.getManifest(VideoId(videoId)).timeout(const Duration(seconds: 25));
    final mp4 = manifest.audioOnly.where((a) => a.container == StreamContainer.mp4).toList();
    final pool = mp4.isNotEmpty ? mp4 : manifest.audioOnly.toList();
    if (pool.isEmpty) throw Exception('Нет аудио-потока');
    pool.sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
    final dynamic raw = pool.first.url;
    if (raw == null) throw Exception('Пустая ссылка');
    return raw as Uri;
  }

  Future<AudioSource> sourceFor(String id) async {
    if (isOnline(id)) {
      final t = onlineCache[id.substring(3)];
      if (t == null) throw Exception('нет данных');
      Uri? uri;
      if (source == 'server') {
        uri = Uri.parse('$serverUrl/audio?id=${t.id}');
      } else {
        try {
          uri = await directAudioUrl(t.id);
        } catch (_) {
          uri = Uri.parse('$serverUrl/audio?id=${t.id}');
        }
      }
      if (uri == null) throw Exception('нет ссылки');
      return AudioSource.uri(
        uri,
        headers: const {'User-Agent': 'Mozilla/5.0', 'Accept': 'audio/*'},
        tag: MediaItem(
          id: id,
          title: titleOf(id),
          artist: artistOf(id),
          artUri: t.cover.isEmpty ? null : Uri.tryParse(t.cover),
          duration: Duration(seconds: t.durationSec),
        ),
      );
    }
    final d = durationOf(id);
    return AudioSource.uri(
      Uri.file(id),
      tag: MediaItem(
        id: id,
        title: titleOf(id),
        artist: artistOf(id),
        duration: d > 0 ? Duration(seconds: d) : null,
        artUri: File('$id.jpg').existsSync() ? Uri.file('$id.jpg') : null,
      ),
    );
  }

  Future<void> playList(List<String> ids, int index) async {
    waveActive = false;
    playQueue = List<String>.from(ids);
    playIndex = index.clamp(0, ids.length - 1);
    await _playCurrent();
  }

  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= playQueue.length) return;
    playIndex = index;
    await _playCurrent();
  }

  Future<void> _playCurrent() async {
    if (playQueue.isEmpty) return;
    final id = playQueue[playIndex];
    setState(() {
      _resolving = true;
      _resolvingId = id;
    });
    try {
      final src = await sourceFor(id);
      await player.setAudioSource(src);
      player.play();
      _playFailures = 0;
      _saveRecent(id);
    } catch (e) {
      _playFailures++;
      if (_playFailures <= 2) say('Не удалось открыть трек');
      if (playIndex + 1 < playQueue.length) {
        playIndex++;
        await _playCurrent();
      }
    } finally {
      if (mounted) {
        setState(() {
          _resolving = false;
          _resolvingId = null;
        });
      }
    }
  }

  void _saveRecent(String id) {
    setState(() => recent = [id, ...recent.where((e) => e != id)].take(30).toList());
    if (DateTime.now().hour < 6) nightTracks.add(id);
    save();
  }

  void togglePlay() {
    if (player.playing) {
      player.pause();
    } else if (player.processingState == ProcessingState.idle ||
        player.sequenceState?.currentSource == null) {
      if (playQueue.isNotEmpty) {
        _playCurrent();
      } else {
        startWave();
      }
    } else {
      player.play();
    }
  }

  void toggleShuffle() {
    setState(() {
      shuffle = !shuffle;
      if (shuffle && playQueue.length > 1) {
        final cur = playIndex < playQueue.length ? playQueue[playIndex] : null;
        final rest = [...playQueue]..remove(cur);
        rest.shuffle();
        playQueue = [if (cur != null) cur, ...rest];
        playIndex = 0;
      }
    });
  }

  void toggleRepeat() => setState(() => repeat = !repeat);

  String _detectMood(String text) {
    final low = text.toLowerCase();
    for (final e in moodTags.entries) {
      if (e.value.any(low.contains)) return e.key;
    }
    return '';
  }

  Future<void> startWave() async {
    waveActive = true;
    setState(() => busy = true);
    try {
      final localPool = songs.where((p) {
        if (hidden.contains(p)) return false;
        if (tasteWeight(artistOf(p)) <= 0) return false;
        if (currentMood.isEmpty) return true;
        if (moodOf(p) == currentMood) return true;
        return _detectMood('${titleOf(p)} ${artistOf(p)}') == currentMood;
      }).toList()
        ..sort((a, b) => tasteWeight(artistOf(b)).compareTo(tasteWeight(artistOf(a))));

      final onlinePool = <OnlineTrack>[];
      if (source != 'local') {
        final queries = moodQueries[currentMood] ?? ['top hits', 'popular music'];
        for (final q in queries.take(2)) {
          onlinePool.addAll(await searchOnline(q, limit: 10));
        }
      }

      final tags = moodTags[currentMood];
      var filteredOnline = onlinePool.where((t) {
        final id = onlineId(t.id);
        if (hidden.contains(id)) return false;
        if (tasteWeight(t.artist) <= 0) return false;
        if (tags != null) {
          final text = '${t.title} ${t.artist}'.toLowerCase();
          if (!tags.any(text.contains)) return false;
        }
        return true;
      }).toList();
      if (filteredOnline.isEmpty && onlinePool.isNotEmpty) {
        filteredOnline = onlinePool
            .where((t) => !hidden.contains(onlineId(t.id)) && tasteWeight(t.artist) > 0)
            .toList();
      }

      final ids = <String>[
        ...localPool.take(8),
        ...filteredOnline.map((t) => onlineId(t.id)),
      ];
      final uniq = <String>[];
      for (final x in ids) {
        if (!uniq.contains(x)) uniq.add(x);
      }
      if (uniq.isEmpty) {
        say('Не удалось загрузить треки. Проверьте интернет или сервер');
        return;
      }
      playQueue = uniq;
      playIndex = 0;
      await _playCurrent();
    } catch (e) {
      say('Не удалось собрать волну');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> addMoreWave() async {
    if (!waveActive || source == 'local') return;
    try {
      final queries = moodQueries[currentMood] ?? ['top hits', 'popular music'];
      final q = queries[Random().nextInt(queries.length)];
      final more = await searchOnline(q, limit: 8);
      final ids = more.map((t) => onlineId(t.id)).where((id) => !playQueue.contains(id)).toList();
      if (ids.isEmpty) return;
      playQueue.addAll(ids.take(5));
    } catch (_) {}
  }

  Future<void> startRelatedWave(String id) async {
    waveActive = true;
    setState(() => busy = true);
    try {
      final artist = artistOf(id);
      final title = titleOf(id);
      final pool = <OnlineTrack>[];
      if (source != 'local') {
        pool.addAll(await searchOnline('$artist similar songs', limit: 10));
        pool.addAll(await searchOnline('$title $artist', limit: 8));
      }
      final local = songs
          .where((p) =>
              !hidden.contains(p) &&
              artistOf(p).toLowerCase() == artist.toLowerCase() &&
              p != id)
          .toList();
      final ids = <String>[
        ...local.take(5),
        ...pool
            .where((t) => onlineId(t.id) != id && tasteWeight(t.artist) > 0)
            .map((t) => onlineId(t.id)),
      ];
      final uniq = <String>[];
      for (final x in ids) {
        if (!uniq.contains(x)) uniq.add(x);
      }
      if (uniq.isEmpty) return say('Ничего не нашли');
      playQueue = uniq;
      playIndex = 0;
      await _playCurrent();
    } catch (e) {
      say('Не удалось собрать подборку');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void setMood(String m) {
    setState(() => currentMood = m);
    save();
    startWave();
  }

  void refreshWave() {
    if (playQueue.isNotEmpty && playIndex < playQueue.length) {
      recent.insert(0, playQueue[playIndex]);
      recent = recent.take(30).toList();
      save();
    }
    startWave();
  }

  Future<void> add() async {
    final res = await FilePicker.platform.pickFiles(
        allowMultiple: true, type: FileType.custom, allowedExtensions: exts);
    for (final p in res?.paths.whereType<String>() ?? <String>[]) {
      final to = File('${dir.path}/${p.split('/').last}');
      if (!await to.exists()) await File(p).copy(to.path);
    }
    await scan();
  }

  Future<void> downloadTrack(String id) async {
    if (!isOnline(id)) return say('Уже сохранён офлайн');
    final t = onlineCache[id.substring(3)];
    if (t == null) return say('Нет данных о треке');
    say('Скачивание...');
    try {
      Uri? uri;
      if (source == 'server') {
        uri = Uri.parse('$serverUrl/audio?id=${t.id}');
      } else {
        try {
          uri = await directAudioUrl(t.id);
        } catch (_) {
          uri = Uri.parse('$serverUrl/audio?id=${t.id}');
        }
      }
      if (uri == null) throw Exception('нет ссылки');
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      final req = await c.getUrl(uri);
      req.headers.set('User-Agent', 'Mozilla/5.0');
      req.headers.set('Accept', 'audio/*');
      final res = await req.close();
      if (res.statusCode != 200) throw Exception('http ${res.statusCode}');
      final safe = '${t.artist} - ${t.title}'.replaceAll(RegExp(r'[/\\:*?"<>|]'), ' ');
      final path = '${dir.path}/$safe.m4a';
      final sink = File(path).openWrite();
      await res.pipe(sink);
      c.close();
      if (t.cover.isNotEmpty) {
        final img = await _httpBytes(t.cover);
        if (img != null) await File('$path.jpg').writeAsBytes(img);
      }
      await scan();
      say('Скачано офлайн');
    } catch (e) {
      say('Не удалось скачать');
    }
  }

  void shareTrack(String id) {
    String text;
    if (isOnline(id)) {
      text = 'https://youtu.be/${id.substring(3)}';
    } else {
      text = '${titleOf(id)} — ${artistOf(id)}';
    }
    Clipboard.setData(ClipboardData(text: text));
    say(isOnline(id) ? 'Ссылка скопирована' : 'Скопировано');
  }

  void toggleLike(String id) {
    setState(() => likes.contains(id) ? likes.remove(id) : likes.add(id));
    save();
  }

  void react(bool like, String id) {
    setState(() {
      like ? likes.add(id) : likes.remove(id);
      like ? hidden.remove(id) : hidden.add(id);
    });
    save();
    say(like ? 'Добавлено в любимые' : 'Убрано из потока');
  }

  void addNext(String id) {
    if (playQueue.isEmpty) {
      playQueue = [id];
      setState(() {});
      say('Добавлено в очередь');
    } else {
      playQueue.insert(playIndex + 1, id);
      setState(() {});
      say('Добавлено в очередь');
    }
  }

  void goToArtist(String artist) {
    setState(() {
      tab = 2;
      net = artist;
      found = [];
      searched = false;
      busy = false;
    });
    searchOnlineNow();
  }

  Future<void> searchOnlineNow() async {
    final q = net.trim();
    if (q.isEmpty) return;
    final my = ++seq;
    setState(() => busy = true);
    try {
      final list = await searchOnline(q, limit: 25);
      if (my != seq || !mounted) return;
      found = list;
    } catch (e) {
      if (my == seq && mounted) found = [];
    }
    if (mounted && my == seq) {
      setState(() {
        busy = false;
        searched = true;
      });
    }
  }

  int tasteLevel(String artist) => taste[artist] ?? 1;

  double tasteWeight(String artist) {
    switch (tasteLevel(artist)) {
      case 0:
        return 1.6;
      case 2:
        return 0.5;
      case 3:
        return 0.0;
      default:
        return 1.0;
    }
  }

  void setTaste(String artist, int level) {
    setState(() => taste[artist] = level);
    save();
  }

  List<MapEntry<String, double>> tasteArtists() {
    final counts = <String, double>{};
    void addId(String id, double w) {
      final a = artistOf(id).trim();
      if (a.isEmpty || a == 'Волна' || a == 'Артист') return;
      counts[a] = (counts[a] ?? 0) + w;
    }

    for (final id in recent) {
      addId(id, 2);
    }
    for (final id in likes) {
      addId(id, 3);
    }
    for (final id in songs) {
      addId(id, 1);
    }
    if (counts.isEmpty) return [];
    final total = counts.values.fold<double>(0, (a, b) => a + b);
    final list = counts.entries.map((e) => MapEntry(e.key, e.value / total)).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(6).toList();
  }

  String? coverIdForArtist(String artist) {
    for (final id in [...recent, ...likes, ...songs]) {
      if (artistOf(id).toLowerCase() == artist.toLowerCase()) return id;
    }
    for (final t in onlineCache.values) {
      if (t.artist.toLowerCase() == artist.toLowerCase() && t.cover.isNotEmpty) {
        return onlineId(t.id);
      }
    }
    return null;
  }

  void openQueue() => showModalBottomSheet(
      context: context,
      backgroundColor: pill,
      showDragHandle: true,
      builder: (c) => ListView(children: [
            Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Очередь',
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800))),
            for (var i = 0; i < playQueue.length; i++)
              ListTile(
                leading: cover(playQueue[i], 44),
                title: Text(titleOf(playQueue[i]), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(artistOf(playQueue[i]),
                    style: const TextStyle(color: soft, fontSize: 13)),
                selected: i == playIndex,
                onTap: () {
                  jumpTo(i);
                  Navigator.pop(c);
                },
              ),
          ]));

  void sleepMenu() => showModalBottomSheet(
      context: context,
      backgroundColor: pill,
      showDragHandle: true,
      builder: (c) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final m in [15, 30, 60, 0])
              ListTile(
                  title: Text(m == 0 ? 'Выключить таймер' : 'Остановить через $m мин'),
                  onTap: () {
                    sleep?.cancel();
                    if (m > 0) sleep = Timer(Duration(minutes: m), player.pause);
                    Navigator.pop(c);
                  }),
          ])));

  void openPlayer() {
    final h = MediaQuery.sizeOf(context).height;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      backgroundColor: Colors.black,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      clipBehavior: Clip.antiAlias,
      builder: (_) => SizedBox(height: h * 0.96, child: PlayerPage(this)),
    );
  }

  void openTrackSheet(String id) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.black,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      clipBehavior: Clip.antiAlias,
      builder: (_) => TrackSheet(this, id),
    );
  }

  void openLyrics(String id) {
    final h = MediaQuery.sizeOf(context).height;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.black,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      clipBehavior: Clip.antiAlias,
      builder: (_) => SizedBox(height: h * 0.9, child: LyricsSheet(home: this, id: id)),
    );
  }

  void openEditor(String id) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: pill,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      clipBehavior: Clip.antiAlias,
      builder: (_) => TrackEditor(this, id),
    );
  }

  Future<void> pickCover(String id) async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image);
    if (res?.paths.first == null) return;
    final src = File(res!.paths.first!);
    final dst = _customCoverFile(id);
    try {
      await src.copy(dst.path);
      if (mounted) setState(() {});
      say('Обложка обновлена');
    } catch (e) {
      say('Не удалось: $e');
    }
  }

  Widget row(List<String> list, int i) {
    final id = list[i];
    return ListTile(
      leading: cover(id, 50),
      title: Text(titleOf(id), maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(artistOf(id),
          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: soft)),
      onTap: () => playList(list, i),
      onLongPress: () => openTrackSheet(id),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (durationOf(id) > 0) ...[
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(10)),
              child: Text(fmtTime(durationOf(id)),
                  style: const TextStyle(fontSize: 12, color: Color(0xFFD0D0D2)))),
          const SizedBox(width: 4),
        ],
        IconButton(icon: Line('heart', fill: likes.contains(id)), onPressed: () => toggleLike(id)),
        IconButton(
            icon: const Icon(Icons.more_vert_rounded, color: soft),
            onPressed: () => openTrackSheet(id)),
      ]),
    );
  }

  Widget chips() => Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        for (final m in moodLabels.entries)
          ChoiceChip(
              label: Text(m.value),
              selected: currentMood == m.key,
              showCheckmark: false,
              selectedColor: Colors.white,
              labelStyle:
                  TextStyle(color: currentMood == m.key ? Colors.black : Colors.white),
              backgroundColor: pill,
              shape: const StadiumBorder(),
              onSelected: (_) => setMood(m.key)),
      ]);

  Widget title(String t) => Padding(
      padding: const EdgeInsets.all(16),
      child: Text(t, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)));

  Widget field(String hint, ValueChanged<String> change, [ValueChanged<String>? done]) =>
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: TextField(
              onChanged: change,
              onSubmitted: done,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                  hintText: hint,
                  filled: true,
                  fillColor: pill,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(30), borderSide: BorderSide.none))));

  Widget playButton() => StreamBuilder<bool>(
      stream: player.playingStream,
      initialData: player.playing,
      builder: (_, s) => StreamBuilder<ProcessingState>(
          stream: player.processingStateStream,
          initialData: player.processingState,
          builder: (_, ps) {
            final loading = _resolving ||
                ps.data == ProcessingState.loading ||
                ps.data == ProcessingState.buffering;
            if (loading) {
              return const SizedBox(
                  width: 48,
                  height: 48,
                  child: Padding(
                      padding: EdgeInsets.all(12),
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)));
            }
            return IconButton(
                iconSize: 36,
                onPressed: togglePlay,
                icon: Morph(player.playing, Colors.white));
          }));

  Widget seekBar() => SeekBar(player);

  Widget nowCard() {
    final item = player.sequenceState?.currentSource?.tag;
    if (item is! MediaItem) return const SizedBox.shrink();
    final id = item.id;
    final art = artOf(id);
    final hue = (titleOf(id).hashCode % 360).toDouble();
    return ClipRRect(
      borderRadius: BorderRadius.circular(26),
      child: Stack(children: [
        Positioned.fill(
            child: AnimatedBuilder(
                animation: lavaAnim,
                builder: (_, __) => PlayerBackdrop(
                    art: art, hue: hue, viz: viz, t: lavaAnim.value * 2 * pi))),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: openPlayer,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  Text(item.artist ?? '', maxLines: 1, style: const TextStyle(color: soft)),
                  if (_resolving)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text('Загрузка...', style: TextStyle(color: soft, fontSize: 12)),
                    ),
                ])),
            seekBar(),
            Wrap(alignment: WrapAlignment.center, children: [
              IconButton(
                  onPressed: () {
                    if (playIndex > 0) jumpTo(playIndex - 1);
                  },
                  icon: const Icon(Icons.skip_previous_rounded)),
              playButton(),
              IconButton(
                  onPressed: () {
                    if (playIndex + 1 < playQueue.length) jumpTo(playIndex + 1);
                  },
                  icon: const Icon(Icons.skip_next_rounded)),
              IconButton(onPressed: openQueue, icon: const Icon(Icons.queue_music_rounded)),
              IconButton(onPressed: sleepMenu, icon: const Icon(Icons.bedtime_outlined)),
            ]),
          ]),
        ),
      ]),
    );
  }

  Widget _tasteShade(String artist, double share) {
    final pct = (share * 100).round();
    final cid = coverIdForArtist(artist);
    const labels = ['Чаще', 'Средне', 'Реже', 'Нет'];
    final level = tasteLevel(artist);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          cid != null
              ? cover(cid, 88)
              : Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(18)),
                  child: const Icon(Icons.music_note_rounded, color: soft)),
          const SizedBox(width: 14),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CustomPaint(size: const Size(150, 44), painter: DotPercent('$pct%')),
            const SizedBox(height: 4),
            Text(artist, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            Text('в оттенке $pct %', style: const TextStyle(color: soft, fontSize: 13)),
          ])),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 8, children: [
          for (var i = 0; i < labels.length; i++)
            ChoiceChip(
              label: Text(labels[i]),
              selected: level == i,
              showCheckmark: false,
              selectedColor: Colors.white,
              backgroundColor: pill,
              labelStyle: TextStyle(color: level == i ? Colors.black : Colors.white),
              shape: const StadiumBorder(),
              onSelected: (_) => setTaste(artist, i),
            ),
        ]),
      ]),
    );
  }

  List<String> get achievements {
    final list = <String>[];
    final count = songs.length + likes.length + recent.length;
    if (count >= 10) list.add('10 треков');
    if (count >= 100) list.add('100 треков');
    if (count >= 500) list.add('500 треков');
    if (count >= 1000) list.add('1000 треков');
    if (nightTracks.length >= 10) list.add('Ночной слушатель');
    if (likes.length >= 20) list.add('20 любимых');
    if (listenSeconds >= 3600) list.add('Час в Volna');
    if (listenSeconds >= 36000) list.add('10 часов в Volna');
    return list;
  }

  List<Widget> profilePage() {
    final artists = tasteArtists();
    final tracksCount = songs.length + recent.length + likes.length;
    final hours = (listenSeconds / 3600).toStringAsFixed(1);
    final firstRun = DateTime.fromMillisecondsSinceEpoch(firstRunMs);
    final days = DateTime.now().difference(firstRun).inDays + 1;

    return [
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(children: [
            const SizedBox(width: 56),
            Expanded(
                child: Container(
                    height: 48,
                    decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(24)),
                    alignment: Alignment.center,
                    child: const Text('Профиль',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)))),
            const SizedBox(width: 56),
          ])),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(24)),
            child: CustomPaint(painter: CatLogo()),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              GestureDetector(
                onTap: () async {
                  final c = TextEditingController(text: nick);
                  final res = await showDialog<String>(
                    context: context,
                    builder: (_) => AlertDialog(
                      backgroundColor: pill,
                      title: const Text('Ник'),
                      content: TextField(
                        controller: c,
                        decoration: const InputDecoration(hintText: 'Как тебя звать'),
                      ),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
                        TextButton(
                            onPressed: () => Navigator.pop(context, c.text.trim()),
                            child: const Text('Сохранить')),
                      ],
                    ),
                  );
                  if (res != null) {
                    setState(() => nick = res);
                    save();
                  }
                },
                child: Text(nick.isEmpty ? 'Без имени' : nick,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(height: 4),
              Text('С нами $days дн.', style: const TextStyle(color: soft, fontSize: 13)),
            ]),
          ),
        ]),
      ),
      Container(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(20)),
          child: Column(children: [
            _stat('Треков', '$tracksCount'),
            _stat('Часов', hours),
            _stat('Артистов', '${artists.length}'),
            _stat('Лайков', '${likes.length}'),
            _stat('Настроение', currentMood.isEmpty ? '—' : moodLabels[currentMood]!),
          ])),
      if (achievements.isNotEmpty) ...[
        const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text('Достижения', style: TextStyle(color: soft, fontSize: 15))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final a in achievements)
              Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(16)),
                  child: Text(a, style: const TextStyle(fontSize: 13))),
          ]),
        ),
      ],
      if (artists.isNotEmpty) ...[
        const Padding(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Text('Вкус', style: TextStyle(color: soft, fontSize: 15))),
        Container(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(24)),
            child: Column(children: [
              for (final e in artists)
                ListTile(
                  dense: true,
                  leading: CustomPaint(size: const Size(24, 24), painter: HalftoneDot()),
                  title:
                      Text(e.key, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  trailing: Text('${(e.value * 100).round()}%',
                      style: const TextStyle(color: Colors.white70, fontSize: 17)),
                ),
            ])),
        const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text('Оттенки вкуса', style: TextStyle(color: soft, fontSize: 15))),
        for (final e in artists) _tasteShade(e.key, e.value),
      ],
      const Padding(
          padding: EdgeInsets.fromLTRB(16, 20, 16, 8),
          child: Text('Не нравится', style: TextStyle(color: soft, fontSize: 15))),
      if (hidden.isEmpty)
        const Padding(
            padding: EdgeInsets.all(16), child: Text('Пусто', style: TextStyle(color: soft))),
      for (final id in hidden.toList())
        ListTile(
          leading: cover(id, 48),
          title: Text(titleOf(id), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(artistOf(id), style: const TextStyle(color: soft)),
          trailing: IconButton(
              icon: const Icon(Icons.heart_broken_rounded),
              onPressed: () {
                setState(() => hidden.remove(id));
                save();
              }),
        ),
      const Padding(
          padding: EdgeInsets.fromLTRB(16, 20, 16, 8),
          child: Text('Настройки', style: TextStyle(color: soft, fontSize: 15))),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Источник музыки', style: TextStyle(fontSize: 13, color: soft)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in sourceLabels.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: source == e.key,
                showCheckmark: false,
                selectedColor: Colors.white,
                backgroundColor: pill,
                labelStyle: TextStyle(color: source == e.key ? Colors.black : Colors.white),
                shape: const StadiumBorder(),
                onSelected: (_) {
                  setState(() => source = e.key);
                  save();
                },
              ),
          ]),
          if (source == 'server') ...[
            const SizedBox(height: 10),
            TextField(
              controller: TextEditingController(text: serverUrl),
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                  hintText: 'http://192.168.1.145:8000',
                  filled: true,
                  fillColor: pill,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none)),
              onSubmitted: (v) {
                var n = v.trim();
                if (n.isEmpty) return;
                if (!n.startsWith('http')) n = 'http://$n';
                while (n.endsWith('/')) n = n.substring(0, n.length - 1);
                setState(() => serverUrl = n);
                save();
                say('Сохранено');
              },
            ),
          ],
          const SizedBox(height: 16),
          const Text('Визуализация', style: TextStyle(fontSize: 13, color: soft)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in vizLabels.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: viz == e.key,
                showCheckmark: false,
                selectedColor: Colors.white,
                backgroundColor: pill,
                labelStyle: TextStyle(color: viz == e.key ? Colors.black : Colors.white),
                shape: const StadiumBorder(),
                onSelected: (_) {
                  setState(() => viz = e.key);
                  save();
                },
              ),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            const Expanded(
                child: Text('Предупреждения показывать', style: TextStyle(fontSize: 14))),
            Switch(
              value: !warningsHidden,
              onChanged: (v) {
                setState(() => warningsHidden = !v);
                save();
              },
            ),
          ]),
          const SizedBox(height: 8),
          const Text('Volna · версия 1.0.0', style: TextStyle(color: soft, fontSize: 12)),
          const SizedBox(height: 24),
        ]),
      ),
    ];
  }

  Widget _stat(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Text(label, style: const TextStyle(color: soft, fontSize: 14)),
          const Spacer(),
          Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        ]),
      );

  Widget _skeletonRow() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(12))),
          const SizedBox(width: 12),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(height: 12, width: 180, color: pill),
            const SizedBox(height: 8),
            Container(height: 10, width: 110, color: pill),
          ])),
        ]),
      );

  List<Widget> get page {
    if (tab == 0) {
      return [
        Align(
            alignment: Alignment.centerLeft,
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: CustomPaint(size: const Size(34, 34), painter: CatLogo()))),
        SizedBox(
          height: 170,
          child: AnimatedBuilder(
            animation: lavaAnim,
            builder: (_, __) => CustomPaint(
              painter: vizPainter(viz, lavaAnim.value * 2 * pi, player.playing),
            ),
          ),
        ),
        Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(
                  child: Text(
                      '${greeting()},\n${currentMood.isEmpty ? 'звуки для вас' : moodLabels[currentMood]!.toLowerCase()}',
                      style: const TextStyle(
                          fontSize: 28, height: 1, fontWeight: FontWeight.w800))),
              IconButton.filled(
                  padding: const EdgeInsets.all(18),
                  onPressed: togglePlay,
                  icon: Morph(player.playing, Colors.black)),
            ])),
        const Center(child: Text('Моя волна', style: TextStyle(color: soft, fontSize: 17))),
        const SizedBox(height: 8),
        chips(),
        const SizedBox(height: 8),
        Center(
            child: TextButton.icon(
                onPressed: busy ? null : refreshWave,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Пересобрать волну'))),
        if (busy) ...[
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text('Ищем треки...', style: TextStyle(color: soft, fontSize: 12))),
          const LinearProgressIndicator(),
        ],
        if (player.sequenceState?.currentSource != null) nowCard(),
        if (recent.isNotEmpty) title('Недавнее'),
        for (var i = 0; i < min(recent.length, 10); i++) row(recent, i),
      ];
    }
    if (tab == 1) {
      final list = songs
          .where((p) =>
              norm(titleOf(p)).contains(norm(query)) || norm(artistOf(p)).contains(norm(query)))
          .toList();
      return [
        title('Мои песни'),
        field('Найти у себя', (v) => setState(() => query = v)),
        Center(
            child: TextButton.icon(
                onPressed: ready ? add : null,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Добавить файлы'))),
        for (var i = 0; i < list.length; i++) row(list, i),
      ];
    }
    if (tab == 2) {
      final ids = found.map((t) => onlineId(t.id)).toList();
      return [
        title('Поиск'),
        field('Артист или название', (v) {
          net = v;
          debounce?.cancel();
          if (v.trim().length <= 1) {
            seq++;
            setState(() {
              found = [];
              searched = false;
              busy = false;
            });
          } else {
            debounce = Timer(const Duration(milliseconds: 450), searchOnlineNow);
          }
        }, (_) => searchOnlineNow()),
        if (busy) ...[
          const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Поиск...', style: TextStyle(color: soft, fontSize: 12))),
          const LinearProgressIndicator(),
          for (var i = 0; i < 4; i++) _skeletonRow(),
        ],
        if (searched && !busy && found.isEmpty)
          const Center(
              child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Ничего не нашли', style: TextStyle(color: soft)))),
        for (final t in found)
          ListTile(
              leading: cover(onlineId(t.id), 50),
              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${t.artist} · ${fmtTime(t.durationSec)}',
                  style: const TextStyle(color: soft)),
              onTap: () {
                final id = onlineId(t.id);
                playList(ids, ids.indexOf(id));
              },
              onLongPress: () => openTrackSheet(onlineId(t.id)),
              trailing: IconButton(
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: () {
                    final id = onlineId(t.id);
                    playList(ids, ids.indexOf(id));
                  })),
      ];
    }
    return profilePage();
  }

  @override
  Widget build(BuildContext context) {
    if (!onboarded) {
      return Onboarding(
        onDone: (mode) {
          setState(() {
            source = mode;
            onboarded = true;
          });
          save();
        },
      );
    }
    final item = player.sequenceState?.currentSource?.tag as MediaItem?;
    return Scaffold(
      body: SafeArea(child: ListView(physics: const BouncingScrollPhysics(), children: page)),
      bottomNavigationBar: SafeArea(
          child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (item != null)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragEnd: (d) {
                      final v = d.primaryVelocity ?? 0;
                      if (v < -200) {
                        if (playIndex + 1 < playQueue.length) jumpTo(playIndex + 1);
                      } else if (v > 200) {
                        if (playIndex > 0) jumpTo(playIndex - 1);
                      }
                    },
                    onVerticalDragEnd: (d) {
                      final v = d.primaryVelocity ?? 0;
                      if (v < -250) openPlayer();
                    },
                    child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration:
                            BoxDecoration(color: pill, borderRadius: BorderRadius.circular(32)),
                        child: ListTile(
                            leading: Stack(alignment: Alignment.center, children: [
                              cover(item.id, 44),
                              if (_resolving)
                                const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white)),
                            ]),
                            title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: StreamBuilder<ProcessingState>(
                              stream: player.processingStateStream,
                              initialData: player.processingState,
                              builder: (_, ps) {
                                final loading = _resolving ||
                                    ps.data == ProcessingState.loading ||
                                    ps.data == ProcessingState.buffering;
                                return Text(loading ? 'Загрузка...' : (item.artist ?? ''),
                                    maxLines: 1, style: const TextStyle(color: soft));
                              },
                            ),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(
                                  tooltip: 'В очередь',
                                  onPressed: () => addNext(item.id),
                                  icon: const Icon(Icons.playlist_add_rounded)),
                              playButton(),
                            ]),
                            onTap: openPlayer)),
                  ),
                Container(
                    decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(30)),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                      for (final (i, icon) in ['home', 'bag', 'search', 'radar'].indexed)
                        IconButton(
                            onPressed: () {
                              query = '';
                              debounce?.cancel();
                              setState(() {
                                tab = i;
                                found = [];
                                searched = false;
                                busy = false;
                              });
                            },
                            icon: Line(icon, color: tab == i ? Colors.white : soft))
                    ])),
              ]))),
    );
  }
}

class Onboarding extends StatefulWidget {
  final ValueChanged<String> onDone;
  const Onboarding({super.key, required this.onDone});
  @override
  State<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends State<Onboarding> {
  bool details = false;
  String selected = 'direct';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 40),
            Center(
              child: Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(28)),
                child: CustomPaint(painter: CatLogo()),
              ),
            ),
            const SizedBox(height: 20),
            const Center(
              child: Text('Volna', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
            ),
            const Center(
              child: Text('Музыка без подписок', style: TextStyle(color: soft, fontSize: 15)),
            ),
            const SizedBox(height: 30),
            const Text('Откуда брать музыку', style: TextStyle(fontSize: 15, color: soft)),
            const SizedBox(height: 10),
            _option('direct', 'Прямой YouTube', 'Ничего вводить не надо'),
            _option('server', 'Через свой ПК', 'Если YouTube блокирует — свой прокси'),
            _option('local', 'Только локально', 'Файлы + Audius, без интернета'),
            const Spacer(),
            GestureDetector(
              onTap: () => setState(() => details = !details),
              child: Row(children: [
                Icon(details ? Icons.expand_less : Icons.expand_more, color: soft),
                const SizedBox(width: 6),
                const Text('Подробнее', style: TextStyle(color: soft)),
              ]),
            ),
            if (details)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Volna не хранит и не раздаёт музыку. Он ищет треки на YouTube через открытый инструмент и играет их лично вам. '
                  'Используйте только для личного прослушивания. Не выкладывайте сервер в открытый доступ.',
                  style: TextStyle(color: soft, fontSize: 12, height: 1.4),
                ),
              ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
                ),
                onPressed: () => widget.onDone(selected),
                child: const Text('Начать',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _option(String value, String title, String sub) {
    final on = selected == value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () => setState(() => selected = value),
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: on ? Colors.white : pill, borderRadius: BorderRadius.circular(20)),
          child: Row(children: [
            Icon(on ? Icons.radio_button_checked : Icons.radio_button_off,
                color: on ? Colors.black : Colors.white),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: on ? Colors.black : Colors.white)),
                Text(sub, style: TextStyle(fontSize: 12, color: on ? Colors.black54 : soft)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class PlayerPage extends StatefulWidget {
  final _HomeState home;
  const PlayerPage(this.home, {super.key});
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  final subs = <StreamSubscription>[];

  @override
  void initState() {
    super.initState();
    final p = widget.home.player;
    for (final s in [
      p.playingStream,
      p.sequenceStateStream,
      p.positionStream,
      p.durationStream,
      p.processingStateStream
    ]) {
      subs.add(s.listen((_) {
        if (mounted) setState(() {});
      }));
    }
  }

  @override
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    super.dispose();
  }

  Widget _circle(IconData icon, VoidCallback onTap) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white)),
      );

  @override
  Widget build(BuildContext context) {
    final home = widget.home;
    final p = home.player;
    final item = p.sequenceState?.currentSource?.tag is MediaItem
        ? p.sequenceState!.currentSource!.tag as MediaItem
        : null;
    final id = item?.id ?? (home.playQueue.isNotEmpty ? home.playQueue[home.playIndex] : '');
    final art = home.artOf(id);
    final hue = (home.titleOf(id).hashCode % 360).toDouble();
    final total = p.duration?.inMilliseconds ?? 0;
    final pos = p.position.inMilliseconds;
    final nextId =
        home.playIndex + 1 < home.playQueue.length ? home.playQueue[home.playIndex + 1] : null;

    return Material(
      color: Colors.black,
      child: Stack(fit: StackFit.expand, children: [
        Positioned.fill(
          child: AnimatedBuilder(
            animation: home.lavaAnim,
            builder: (_, __) => PlayerBackdrop(
                art: art, hue: hue, viz: home.viz, t: home.lavaAnim.value * 2 * pi),
          ),
        ),
        SafeArea(
            child: Column(children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(children: [
                _circle(Icons.keyboard_arrow_down_rounded, () => Navigator.pop(context)),
                const Spacer(),
                Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration:
                        BoxDecoration(color: Colors.black38, borderRadius: BorderRadius.circular(20)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.music_note_rounded, size: 16, color: soft),
                      const SizedBox(width: 6),
                      Text('Плейлист ${home.playQueue.length}',
                          style: const TextStyle(color: soft, fontSize: 14)),
                    ])),
                const Spacer(),
                _circle(Icons.more_vert_rounded, () => home.openTrackSheet(id)),
              ])),
          const SizedBox(height: 16),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 26),
              child: AspectRatio(
                  aspectRatio: 1,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragEnd: (d) {
                      final v = d.primaryVelocity ?? 0;
                      if (v < -200) {
                        if (home.playIndex + 1 < home.playQueue.length) {
                          home.jumpTo(home.playIndex + 1);
                        }
                      } else if (v > 200) {
                        if (home.playIndex > 0) home.jumpTo(home.playIndex - 1);
                      }
                    },
                    child: ClipRRect(
                        borderRadius: BorderRadius.circular(26),
                        child: art != null
                            ? Image(
                                image: art,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                errorBuilder: (_, __, ___) => home.cover(id, 300))
                            : home.cover(id, MediaQuery.sizeOf(context).width - 52)),
                  ))),
          const Spacer(),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(home.titleOf(id),
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 27, fontWeight: FontWeight.w800))),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            ClipOval(
                child: SizedBox(
                    width: 24,
                    height: 24,
                    child: art != null
                        ? Image(image: art, fit: BoxFit.cover, gaplessPlayback: true)
                        : Container(color: pill))),
            const SizedBox(width: 8),
            Text(home.artistOf(id), style: const TextStyle(color: soft, fontSize: 15)),
          ]),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SeekBar(p),
          ),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(children: [
                Text(fmtTime(pos ~/ 1000), style: const TextStyle(color: soft, fontSize: 13)),
                const Spacer(),
                if (nextId != null)
                  GestureDetector(
                    onTap: () => home.jumpTo(home.playIndex + 1),
                    child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration:
                            BoxDecoration(color: pill, borderRadius: BorderRadius.circular(18)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          home.cover(nextId, 20),
                          const SizedBox(width: 8),
                          ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Text('Далее: ${home.titleOf(nextId)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13, color: Colors.white70))),
                        ])),
                  ),
                const Spacer(),
                Text(fmtTime(total ~/ 1000), style: const TextStyle(color: soft, fontSize: 13)),
              ])),
          const SizedBox(height: 14),
          Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(36)),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                IconButton(
                    icon: Icon(Icons.shuffle_rounded, color: home.shuffle ? Colors.white : soft),
                    onPressed: () {
                      home.toggleShuffle();
                      setState(() {});
                    }),
                IconButton(
                    iconSize: 32,
                    icon: const Icon(Icons.skip_previous_rounded, color: Colors.white),
                    onPressed: () {
                      if (home.playIndex > 0) home.jumpTo(home.playIndex - 1);
                    }),
                StreamBuilder<ProcessingState>(
                    stream: p.processingStateStream,
                    initialData: p.processingState,
                    builder: (_, ps) {
                      final loading = home._resolving ||
                          ps.data == ProcessingState.loading ||
                          ps.data == ProcessingState.buffering;
                      return GestureDetector(
                          onTap: home.togglePlay,
                          child: SizedBox(
                              width: 54,
                              height: 54,
                              child: Center(
                                  child: loading
                                      ? const CircularProgressIndicator(
                                          color: Colors.white, strokeWidth: 2)
                                      : Morph(p.playing, Colors.white, size: 38))));
                    }),
                IconButton(
                    iconSize: 32,
                    icon: const Icon(Icons.skip_next_rounded, color: Colors.white),
                    onPressed: () {
                      if (home.playIndex + 1 < home.playQueue.length) {
                        home.jumpTo(home.playIndex + 1);
                      }
                    }),
                IconButton(
                    icon: Icon(Icons.repeat_rounded, color: home.repeat ? Colors.white : soft),
                    onPressed: () {
                      home.toggleRepeat();
                      setState(() {});
                    }),
              ])),
          const SizedBox(height: 14),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    height: 46,
                    decoration:
                        BoxDecoration(color: pill, borderRadius: BorderRadius.circular(23)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                          tooltip: 'В очередь',
                          icon: const Icon(Icons.playlist_add_rounded),
                          onPressed: () {
                            home.addNext(id);
                            setState(() {});
                          }),
                      IconButton(
                          icon: Line('broken', fill: home.hidden.contains(id)),
                          onPressed: () {
                            home.react(false, id);
                            Navigator.pop(context);
                            if (home.playIndex + 1 < home.playQueue.length) {
                              home.jumpTo(home.playIndex + 1);
                            }
                          }),
                      IconButton(
                          tooltip: 'Скачать',
                          icon: const Icon(Icons.download_rounded),
                          onPressed: () => home.downloadTrack(id)),
                    ])),
                Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    height: 46,
                    decoration:
                        BoxDecoration(color: pill, borderRadius: BorderRadius.circular(23)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                          icon: const Text('T',
                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                          onPressed: () => home.openLyrics(id)),
                      IconButton(
                          icon: const Icon(Icons.tune_rounded), onPressed: home.sleepMenu),
                    ])),
              ])),
          const SizedBox(height: 12),
        ])),
      ]),
    );
  }
}

class LyricsSheet extends StatefulWidget {
  final _HomeState home;
  final String id;
  const LyricsSheet({super.key, required this.home, required this.id});
  @override
  State<LyricsSheet> createState() => _LyricsSheetState();
}

class _LyricsSheetState extends State<LyricsSheet> {
  List<LyricLine> lines = [];
  bool loading = true;
  StreamSubscription? _posSub;
  Duration pos = Duration.zero;

  @override
  void initState() {
    super.initState();
    _posSub = widget.home.player.positionStream.listen((p) {
      if (mounted) setState(() => pos = p);
    });
    _load();
  }

  Future<void> _load() async {
    final title = widget.home.titleOf(widget.id);
    final artist = widget.home.artistOf(widget.id);
    final lines = await LyricsService.fetch(
        title: title, artist: artist, duration: widget.home.player.duration);
    if (mounted) {
      setState(() {
        this.lines = lines;
        loading = false;
      });
    }
  }

  @override
  void dispose() {
    _posSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasSync = lines.any((l) => l.time > Duration.zero);
    return Material(
      color: Colors.black,
      child: Column(children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Center(child: Text('Текст', style: TextStyle(color: soft))),
        ),
        Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator(color: Colors.white))
              : LyricsView(lines: lines, position: pos, hasSync: hasSync),
        ),
      ]),
    );
  }
}

class TrackSheet extends StatefulWidget {
  final _HomeState home;
  final String id;
  const TrackSheet(this.home, this.id, {super.key});
  @override
  State<TrackSheet> createState() => _TrackSheetState();
}

class _TrackSheetState extends State<TrackSheet> {
  @override
  Widget build(BuildContext context) {
    final home = widget.home;
    final id = widget.id;
    final art = home.artOf(id);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: AspectRatio(
              aspectRatio: 1,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: Stack(fit: StackFit.expand, children: [
                  art != null
                      ? Image(image: art, fit: BoxFit.cover)
                      : home.cover(id, MediaQuery.sizeOf(context).width - 32),
                  DecoratedBox(
                      decoration: BoxDecoration(
                          gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0.45, 1],
                              colors: [Colors.transparent, Colors.black]))),
                  Positioned(
                      left: 16,
                      right: 16,
                      bottom: 14,
                      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(home.titleOf(id),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 28, fontWeight: FontWeight.w800)),
                              const SizedBox(height: 4),
                              Text(home.artistOf(id),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: soft, fontSize: 15)),
                            ])),
                        GestureDetector(
                            onTap: () {
                              Navigator.pop(context);
                              home.openQueue();
                            },
                            child: Container(
                                width: 40,
                                height: 40,
                                decoration: const BoxDecoration(
                                    color: Colors.white, shape: BoxShape.circle),
                                child: const Icon(Icons.queue_music_rounded,
                                    color: Colors.black))),
                      ])),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              height: 54,
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(27)),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                IconButton(
                    tooltip: 'В любимые',
                    icon: Line('heart', fill: home.likes.contains(id)),
                    onPressed: () {
                      home.toggleLike(id);
                      setState(() {});
                    }),
                IconButton(
                    tooltip: 'В очередь',
                    icon: const Icon(Icons.playlist_add_rounded),
                    onPressed: () {
                      home.addNext(id);
                      setState(() {});
                    }),
                IconButton(
                    tooltip: 'Поделиться',
                    icon: const Icon(Icons.share_rounded),
                    onPressed: () => home.shareTrack(id)),
              ])),
          const SizedBox(height: 8),
          ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: const Text('Редактировать'),
              onTap: () {
                Navigator.pop(context);
                home.openEditor(id);
              }),
          ListTile(
              leading: const Icon(Icons.download_rounded),
              title: const Text('Скачать'),
              onTap: () {
                Navigator.pop(context);
                home.downloadTrack(id);
              }),
          ListTile(
              leading: const Icon(Icons.graphic_eq_rounded),
              title: const Text('Вкус по треку'),
              onTap: () {
                Navigator.pop(context);
                home.startRelatedWave(id);
              }),
          ListTile(
              leading: const Icon(Icons.heart_broken_rounded),
              title: const Text('Не интересно'),
              onTap: () {
                Navigator.pop(context);
                home.react(false, id);
                if (home.playIndex + 1 < home.playQueue.length) {
                  home.jumpTo(home.playIndex + 1);
                }
              }),
          ListTile(
              leading: ClipOval(
                  child: SizedBox(
                      width: 32,
                      height: 32,
                      child: art != null
                          ? Image(image: art, fit: BoxFit.cover)
                          : Container(color: pill))),
              title: const Text('Перейти к артисту'),
              trailing:
                  Text(home.artistOf(id), style: const TextStyle(color: soft, fontSize: 14)),
              onTap: () {
                Navigator.pop(context);
                home.goToArtist(home.artistOf(id));
              }),
          ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Копировать'),
              onTap: () {
                home.shareTrack(id);
                Navigator.pop(context);
              }),
          const SizedBox(height: 24),
        ]),
      ),
    );
  }
}

class TrackEditor extends StatefulWidget {
  final _HomeState home;
  final String id;
  const TrackEditor(this.home, this.id, {super.key});
  @override
  State<TrackEditor> createState() => _TrackEditorState();
}

class _TrackEditorState extends State<TrackEditor> {
  late TextEditingController titleCtrl;
  late TextEditingController artistCtrl;
  String mood = '';

  @override
  void initState() {
    super.initState();
    titleCtrl = TextEditingController(text: widget.home.titleOf(widget.id));
    artistCtrl = TextEditingController(text: widget.home.artistOf(widget.id));
    mood = widget.home.moodOf(widget.id);
  }

  @override
  void dispose() {
    titleCtrl.dispose();
    artistCtrl.dispose();
    super.dispose();
  }

  void save() {
    widget.home.edits[widget.id] = {
      'title': titleCtrl.text.trim(),
      'artist': artistCtrl.text.trim(),
      'mood': mood,
    };
    widget.home.save();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final home = widget.home;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Редактировать трек',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            TextField(
              controller: titleCtrl,
              decoration: InputDecoration(
                  hintText: 'Название',
                  filled: true,
                  fillColor: card,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none)),
              onChanged: (_) => save(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: artistCtrl,
              decoration: InputDecoration(
                  hintText: 'Артист',
                  filled: true,
                  fillColor: card,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none)),
              onChanged: (_) => save(),
            ),
            const SizedBox(height: 16),
            const Text('Настроение', style: TextStyle(color: soft, fontSize: 13)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final m in moodLabels.entries)
                ChoiceChip(
                  label: Text(m.value),
                  selected: mood == m.key,
                  showCheckmark: false,
                  selectedColor: Colors.white,
                  backgroundColor: card,
                  labelStyle: TextStyle(color: mood == m.key ? Colors.black : Colors.white),
                  shape: const StadiumBorder(),
                  onSelected: (_) {
                    setState(() => mood = m.key);
                    save();
                  },
                ),
            ]),
            const SizedBox(height: 20),
            const Text('Обложка', style: TextStyle(color: soft, fontSize: 13)),
            const SizedBox(height: 8),
            Row(children: [
              home.cover(widget.id, 72),
              const SizedBox(width: 12),
              Expanded(
                child: TextButton.icon(
                  onPressed: () async {
                    await home.pickCover(widget.id);
                    if (mounted) setState(() {});
                  },
                  icon: const Icon(Icons.image_rounded, size: 18),
                  label: const Text('Выбрать из файлов'),
                ),
              ),
            ]),
            TextButton(
              onPressed: () {
                final f = home._customCoverFile(widget.id);
                if (f.existsSync()) f.deleteSync();
                if (mounted) setState(() {});
                home.say('Обложка сброшена');
              },
              child: const Text('Сбросить обложку', style: TextStyle(color: soft)),
            ),
            const SizedBox(height: 16),
            Center(
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово', style: TextStyle(fontSize: 16)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class CatLogo extends CustomPainter {
  static const _rows = [
    '0000000000000000',
    '0000001100110000',
    '0000011001100000',
    '0000010001000000',
    '0001100000011000',
    '0011111111111100',
    '0011111111111100',
    '0010110011001100',
    '0011111111111100',
    '0001111111111000',
  ];

  @override
  void paint(Canvas c, Size s) {
    final cell = s.width / 16;
    final p = Paint()..color = Colors.white;
    final oy = (s.height - _rows.length * cell) / 2;
    for (var y = 0; y < _rows.length; y++) {
      for (var x = 0; x < _rows[y].length; x++) {
        if (_rows[y][x] == '1') {
          c.drawRect(Rect.fromLTWH(x * cell, oy + y * cell, cell + 0.5, cell + 0.5), p);
        }
      }
    }
  }

  @override
  bool shouldRepaint(CatLogo old) => false;
}

class SeekBar extends StatefulWidget {
  const SeekBar(this.player, {super.key});
  final AudioPlayer player;
  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> with SingleTickerProviderStateMixin {
  late final AnimationController c =
      AnimationController(vsync: this, duration: const Duration(seconds: 2));
  StreamSubscription? _sub;
  double? drag;

  @override
  void initState() {
    super.initState();
    _sub = widget.player.playingStream.listen((on) {
      if (on) {
        if (!c.isAnimating) c.repeat();
      } else {
        c.stop();
      }
    });
    if (widget.player.playing) c.repeat();
  }

  @override
  void dispose() {
    _sub?.cancel();
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    return StreamBuilder<Duration?>(
      stream: player.durationStream,
      builder: (_, ds) => StreamBuilder<Duration>(
        stream: player.positionStream,
        builder: (_, ps) {
          final total = ds.data?.inMilliseconds ?? 0;
          final pos = ps.data?.inMilliseconds ?? 0;
          final at = drag ?? (total == 0 ? 0.0 : (pos / total).clamp(0.0, 1.0));

          return LayoutBuilder(builder: (_, box) {
            void seek(double dx) {
              if (total == 0) return;
              final v = (dx / box.maxWidth).clamp(0.0, 1.0);
              player.seek(Duration(milliseconds: (v * total).round()));
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => seek(d.localPosition.dx),
              onHorizontalDragStart: (d) =>
                  setState(() => drag = (d.localPosition.dx / box.maxWidth).clamp(0.0, 1.0)),
              onHorizontalDragUpdate: (d) =>
                  setState(() => drag = (d.localPosition.dx / box.maxWidth).clamp(0.0, 1.0)),
              onHorizontalDragEnd: (_) {
                if (drag != null && total > 0) {
                  player.seek(Duration(milliseconds: (drag! * total).round()));
                }
                setState(() => drag = null);
              },
              onHorizontalDragCancel: () => setState(() => drag = null),
              child: AnimatedBuilder(
                animation: c,
                builder: (_, __) => CustomPaint(
                  size: Size(box.maxWidth, 44),
                  painter: Wavy(
                    at,
                    player.playing && drag == null ? c.value * 2 * pi * 2 : null,
                  ),
                ),
              ),
            );
          });
        },
      ),
    );
  }
}

class Morph extends StatelessWidget {
  const Morph(this.on, this.color, {super.key, this.size = 28});
  final bool on;
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
      tween: Tween(end: on ? 1 : 0),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      builder: (_, v, __) => AnimatedIcon(
          icon: AnimatedIcons.play_pause,
          progress: AlwaysStoppedAnimation(v),
          color: color,
          size: size));
}

class Line extends StatelessWidget {
  const Line(this.name, {super.key, this.color = Colors.white, this.fill = false});
  final String name;
  final Color color;
  final bool fill;
  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(24, 24), painter: LinePainter(name, color, fill));
}

class LinePainter extends CustomPainter {
  LinePainter(this.name, this.color, this.fill);
  final String name;
  final Color color;
  final bool fill;
  @override
  void paint(Canvas c, Size size) {
    final p = Paint()
      ..color = color
      ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final d = Path();
    if (name == 'heart' || name == 'broken') {
      d
        ..moveTo(12, 21)
        ..cubicTo(5, 14, 2, 12, 2, 8.5)
        ..cubicTo(2, 2.5, 9, 1.5, 12, 6)
        ..cubicTo(15, 1.5, 22, 2.5, 22, 8.5)
        ..cubicTo(22, 12, 19, 14, 12, 21)
        ..close();
      if (name == 'broken') {
        d
          ..moveTo(12, 6)
          ..lineTo(10, 10)
          ..lineTo(14, 13)
          ..lineTo(12, 17);
      }
    } else if (name == 'home') {
      d
        ..addPolygon(
            const [Offset(12, 3), Offset(20, 9), Offset(20, 20), Offset(4, 20), Offset(4, 9)],
            true)
        ..moveTo(9, 16)
        ..lineTo(15, 16);
    } else if (name == 'bag') {
      d
        ..addRRect(RRect.fromLTRBR(5, 9, 19, 20, const Radius.circular(2)))
        ..moveTo(9, 9)
        ..cubicTo(9, 3, 15, 3, 15, 9);
    } else if (name == 'radar') {
      d..addOval(Rect.fromCircle(center: const Offset(12, 12), radius: 9));
    } else {
      d
        ..addOval(Rect.fromCircle(center: const Offset(11, 11), radius: 7))
        ..moveTo(16, 16)
        ..lineTo(21, 21);
    }
    c.drawPath(d, p);
    if (name == 'radar') c.drawCircle(const Offset(12, 12), 3, Paint()..color = color);
  }

  @override
  bool shouldRepaint(LinePainter o) => o.name != name || o.color != color || o.fill != fill;
}

class HalftoneDot extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..color = Colors.white;
    for (var y = 3.0; y < s.height; y += 5) {
      for (var x = 3.0; x < s.width; x += 5) {
        c.drawCircle(Offset(x, y), 1.4, p);
      }
    }
  }

  @override
  bool shouldRepaint(HalftoneDot old) => false;
}

class DotPercent extends CustomPainter {
  DotPercent(this.text);
  final String text;
  static const _glyphs = {
    '0': ['111', '101', '101', '101', '111'],
    '1': ['010', '110', '010', '010', '111'],
    '2': ['111', '001', '111', '100', '111'],
    '3': ['111', '001', '111', '001', '111'],
    '4': ['101', '101', '111', '001', '001'],
    '5': ['111', '100', '111', '001', '111'],
    '6': ['111', '100', '111', '101', '111'],
    '7': ['111', '001', '010', '010', '010'],
    '8': ['111', '101', '111', '101', '111'],
    '9': ['111', '101', '111', '001', '111'],
    '%': ['101', '001', '010', '100', '101'],
  };

  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..color = Colors.white;
    final step = (s.height / 5).clamp(3.0, 6.0);
    var ox = 0.0;
    for (final ch in text.split('')) {
      final g = _glyphs[ch];
      if (g == null) {
        ox += step * 2;
        continue;
      }
      for (var row = 0; row < 5; row++) {
        for (var col = 0; col < 3; col++) {
          if (g[row][col] == '1') {
            c.drawCircle(Offset(ox + col * step, row * step + step / 2), step * .34, p);
          }
        }
      }
      ox += step * 4;
    }
  }

  @override
  bool shouldRepaint(DotPercent old) => old.text != text;
}
