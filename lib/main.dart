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
const vizLabels = {
  'lava': 'Лава',
  'wave': 'Волна',
  'bars': 'Спектр',
  'dots': 'Точки',
};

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

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with SingleTickerProviderStateMixin {
  final player = AudioPlayer();
  late final anim = AnimationController(vsync: this, duration: const Duration(seconds: 4));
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

  String serverUrl = 'http://192.168.1.145:8000';
  String viz = 'lava';

  String currentMood = '';
  List<String> playQueue = [];
  int playIndex = 0;
  bool waveActive = false;
  bool shuffle = false, repeat = false;
  ConcatenatingAudioSource? queue;

  String query = '';
  String net = '';
  List<OnlineTrack> found = [];

  int tab = 0;
  bool busy = false, searched = false, ready = false;
  int seq = 0;
  Timer? debounce, sleep;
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
    anim.dispose();
    player.dispose();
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
    serverUrl = s['serverUrl'] ?? 'http://192.168.1.145:8000';
    viz = s['viz'] ?? 'lava';
    taste = {};
    if (s['taste'] is Map) {
      (s['taste'] as Map).forEach((k, v) {
        taste['$k'] = int.tryParse('$v') ?? 1;
      });
    }
    edits = {};
    if (s['edits'] is Map) {
      (s['edits'] as Map).forEach((k, v) {
        if (v is Map) {
          edits['$k'] = {for (final e in v.entries) '${e.key}': '${e.value}'};
        }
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
    subs.add(player.currentIndexStream.listen((i) {
      if (i != null && i >= 0 && i < playQueue.length) {
        playIndex = i;
        _saveRecent(playQueue[i]);
        if (mounted) setState(() {});
      }
    }));
    subs.add(player.processingStateStream.listen((st) {
      if (st == ProcessingState.completed) {
        if (repeat) {
          player.seek(Duration.zero, index: playIndex);
          player.play();
        } else if (playIndex + 1 >= playQueue.length && waveActive) {
          addMoreWave();
        }
      }
    }));
  }

  void save() {
    final data = jsonEncode({
      'hidden': hidden.toList(),
      'likes': likes.toList(),
      'recent': recent,
      'mood': mood,
      'currentMood': currentMood,
      'taste': taste,
      'serverUrl': serverUrl,
      'viz': viz,
      'edits': edits,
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
      songs = paths
        ..sort((a, b) => titleOf(a).toLowerCase().compareTo(titleOf(b).toLowerCase()));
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
          if (mounted) {
            setState(() => artCache[p] = FileImage(File('$p.jpg')));
          }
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
    if (m != null && m.title.trim().isNotEmpty && !_uuidRe.hasMatch(m.title.trim())) {
      return m.title.trim();
    }
    final n = nameOf(p);
    if (_uuidRe.hasMatch(n)) return 'Без названия';
    return n.contains(' - ') ? n.split(' - ').last : n;
  }

  String _fileArtist(String p) {
    final m = metas[p];
    if (m != null && m.artist.trim().isNotEmpty) return m.artist.trim();
    final n = nameOf(p);
    if (n.contains(' - ') && !_uuidRe.hasMatch(n.split(' - ').first)) {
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

  String? coverUrlOf(String id) {
    if (isOnline(id)) return onlineCache[id.substring(3)]?.cover;
    return null;
  }

  File _customCoverFile(String id) => File('${dir.path}/cover_${_safe(id)}.jpg');

  ImageProvider? artOf(String id) {
    final custom = _customCoverFile(id);
    if (custom.existsSync()) return FileImage(custom);
    if (isOnline(id)) {
      final u = coverUrlOf(id);
      return u == null || u.isEmpty ? null : NetworkImage(u);
    }
    final side = File('$id.jpg');
    if (side.existsSync()) return FileImage(side);
    return artCache[id];
  }

  Widget cover(String id, double size) {
    final art = artOf(id);
    final hue = (titleOf(id).hashCode % 360).toDouble();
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
      final res = await req.close();
      if (res.statusCode != 200) throw Exception('http ${res.statusCode}');
      final body = await res.transform(utf8.decoder).join();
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
      final res = await req.close();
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

  Future<List<OnlineTrack>> searchServer(String query, {int limit = 20}) async {
    final out = <OnlineTrack>[];
    try {
      final j = await _httpJson(
          '$serverUrl/search?q=${Uri.encodeQueryComponent(query)}&limit=$limit');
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
    } catch (e) {
      say('Сервер недоступен: $e');
    }
    return out;
  }

  Future<AudioSource> sourceFor(String id) async {
    if (isOnline(id)) {
      final t = onlineCache[id.substring(3)];
      if (t == null) throw Exception('нет данных');
      return AudioSource.uri(
        Uri.parse('$serverUrl/audio?id=${t.id}'),
        headers: const {'User-Agent': 'Mozilla/5.0'},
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

  Future<void> setQueueAndPlay(List<String> ids, int startIndex) async {
    if (ids.isEmpty) return;
    playQueue = ids;
    playIndex = startIndex.clamp(0, ids.length - 1);
    final children = <AudioSource>[];
    for (final id in ids) {
      try {
        children.add(await sourceFor(id));
      } catch (_) {}
    }
    if (children.isEmpty) return say('Не удалось открыть треки');
    queue = ConcatenatingAudioSource(children: children, useLazyPreparation: true);
    await player.setAudioSource(queue!, initialIndex: playIndex);
    player.play();
    _saveRecent(ids[playIndex]);
    if (mounted) setState(() {});
  }

  Future<void> playList(List<String> ids, int index) async {
    waveActive = false;
    await setQueueAndPlay(ids, index);
  }

  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= playQueue.length) return;
    playIndex = index;
    try {
      await player.seek(Duration.zero, index: index);
      if (!player.playing) player.play();
    } catch (_) {
      await playList(playQueue, index);
    }
    if (mounted) setState(() {});
  }

  void _saveRecent(String id) {
    setState(() => recent = [id, ...recent.where((e) => e != id)].take(30).toList());
    save();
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
        setQueueAndPlay(playQueue, 0);
      }
    });
  }

  void toggleRepeat() => setState(() => repeat = !repeat);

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

  void setViz(String v) {
    setState(() => viz = v);
    save();
  }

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
      final queries = moodQueries[currentMood] ?? ['top hits', 'popular music'];
      for (final q in queries.take(2)) {
        onlinePool.addAll(await searchServer(q, limit: 10));
      }

      final tags = moodTags[currentMood];
      final filteredOnline = onlinePool.where((t) {
        final id = onlineId(t.id);
        if (hidden.contains(id)) return false;
        if (tasteWeight(t.artist) <= 0) return false;
        if (tags != null) {
          final text = '${t.title} ${t.artist}'.toLowerCase();
          if (!tags.any(text.contains)) return false;
        }
        return true;
      }).toList();

      final ids = <String>[
        ...localPool.take(8),
        ...filteredOnline.map((t) => onlineId(t.id)),
      ];
      final uniq = <String>[];
      for (final x in ids) {
        if (!uniq.contains(x)) uniq.add(x);
      }
      if (uniq.isEmpty) return say('Ничего не нашли для настроения');
      await setQueueAndPlay(uniq, 0);
    } catch (e) {
      say('Волна: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> addMoreWave() async {
    if (!waveActive) return;
    try {
      final queries = moodQueries[currentMood] ?? ['top hits', 'popular music'];
      final q = queries[Random().nextInt(queries.length)];
      final more = await searchServer(q, limit: 8);
      final ids = more.map((t) => onlineId(t.id)).where((id) => !playQueue.contains(id)).toList();
      if (ids.isEmpty) return;
      playQueue.addAll(ids.take(5));
      for (final id in ids.take(5)) {
        try {
          await queue?.add(await sourceFor(id));
        } catch (_) {}
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> startRelatedWave(String id) async {
    waveActive = true;
    setState(() => busy = true);
    try {
      final artist = artistOf(id);
      final title = titleOf(id);
      final pool = <OnlineTrack>[];
      pool.addAll(await searchServer('$artist similar songs', limit: 10));
      pool.addAll(await searchServer('$title $artist', limit: 8));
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
      await setQueueAndPlay(uniq, 0);
    } catch (e) {
      say('Вкус по треку: $e');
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
    final vid = id.substring(3);
    final t = onlineCache[vid];
    if (t == null) return say('Нет данных о треке');
    say('Скачивание...');
    try {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      final req = await c.getUrl(Uri.parse('$serverUrl/audio?id=$vid'));
      final res = await req.close();
      if (res.statusCode != 200) throw Exception('http ${res.statusCode}');
      final safe = '${t.artist} - ${t.title} [${t.id}]'.replaceAll(RegExp(r'[/\\:*?"<>|]'), ' ');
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
      say('Скачать: $e');
    }
  }

  void togglePlay() {
    if (player.playing) {
      player.pause();
    } else {
      if (player.processingState == ProcessingState.idle || playQueue.isEmpty) {
        startWave();
      } else {
        player.play();
      }
    }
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
      playList([id], 0);
    } else {
      final insertAt = playIndex + 1;
      playQueue.insert(insertAt, id);
      sourceFor(id).then((src) => queue?.insert(insertAt, src)).catchError((_) {});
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
    searchOnline();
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
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerPage(this)));
  }

  void openTrackSheet(String id) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TrackSheet(this, id),
    );
  }

  void openEditor(String id) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: pill,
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
        IconButton(
            icon: Line('heart', fill: likes.contains(id)), onPressed: () => toggleLike(id)),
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
      builder: (_, s) => IconButton(
          iconSize: 36,
          onPressed: togglePlay,
          icon: Morph(player.playing, Colors.white)));

  Widget nowCard() {
    final item = player.sequenceState?.currentSource?.tag;
    if (item is! MediaItem) return const SizedBox.shrink();
    return Container(
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(26)),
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
              ])),
          const SizedBox(height: 8),
          VizBar(player: player, anim: anim, type: viz, height: 72),
          const SizedBox(height: 4),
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
        ]));
  }

  Future<void> searchOnline() async {
    final q = net.trim();
    if (q.isEmpty) return;
    final my = ++seq;
    setState(() => busy = true);
    try {
      final list = await searchServer(q, limit: 25);
      if (my != seq || !mounted) return;
      found = list;
    } catch (e) {
      if (my == seq && mounted) say('Поиск: $e');
    }
    if (mounted && my == seq) {
      setState(() {
        busy = false;
        searched = true;
      });
    }
  }

  Widget settingsSection() => Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Визуализация', style: TextStyle(color: soft, fontSize: 15)),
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
              onSelected: (_) => setViz(e.key),
            ),
        ]),
        const SizedBox(height: 6),
        Text(
            viz == 'lava'
                ? 'Жидкость поднимается по мере проигрывания, пузыри переливаются.'
                : viz == 'wave'
                    ? 'Классическая бегущая волна.'
                    : viz == 'bars'
                        ? 'Столбики-спектр.'
                        : 'Сетка точек, заполняется по прогрессу.',
            style: const TextStyle(color: soft, fontSize: 12)),
        const SizedBox(height: 24),
        const Text('Сервер', style: TextStyle(color: soft, fontSize: 15)),
        const SizedBox(height: 8),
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
            if (!n.startsWith('http://') && !n.startsWith('https://')) n = 'http://$n';
            while (n.endsWith('/')) {
              n = n.substring(0, n.length - 1);
            }
            setState(() => serverUrl = n);
            save();
            say('Сохранено: $n');
          },
        ),
        const SizedBox(height: 4),
        const Text('Нажми Enter, чтобы сохранить. ПК и телефон должны быть в одной Wi-Fi.',
            style: TextStyle(color: soft, fontSize: 12)),
      ]));

  List<Widget> get page {
    if (tab == 0) {
      return [
        Align(
            alignment: Alignment.centerLeft,
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: CustomPaint(size: const Size(34, 34), painter: Logo()))),
        SizedBox(
            height: 150,
            child: AnimatedBuilder(
                animation: anim,
                builder: (_, __) =>
                    CustomPaint(painter: Dots(player.playing ? anim.value : 0)))),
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
        if (busy) const LinearProgressIndicator(),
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
            debounce = Timer(const Duration(milliseconds: 500), () => searchOnline());
          }
        }, (_) => searchOnline()),
        if (busy) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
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
    final artists = tasteArtists();
    return [
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(children: [
            GestureDetector(
                onTap: () => setState(() => tab = 0),
                child: Container(
                    width: 44,
                    height: 44,
                    decoration: const BoxDecoration(color: pill, shape: BoxShape.circle),
                    child: const Icon(Icons.chevron_left_rounded))),
            const SizedBox(width: 12),
            Expanded(
                child: Container(
                    height: 48,
                    decoration:
                        BoxDecoration(color: pill, borderRadius: BorderRadius.circular(24)),
                    alignment: Alignment.center,
                    child: const Text('Вкус',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)))),
          ])),
      if (artists.isEmpty)
        const Padding(
            padding: EdgeInsets.all(24),
            child: Center(
                child: Text('Слушайте треки, чтобы Volna изучила ваш вкус',
                    textAlign: TextAlign.center, style: TextStyle(color: soft)))),
      if (artists.isNotEmpty)
        Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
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
      if (artists.isNotEmpty)
        const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text('Оттенки вкуса', style: TextStyle(color: soft, fontSize: 15))),
      for (final e in artists) _tasteShade(e.key, e.value),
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
      settingsSection(),
    ];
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
                  decoration:
                      BoxDecoration(color: pill, borderRadius: BorderRadius.circular(18)),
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

  @override
  Widget build(BuildContext context) {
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
                    child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration:
                            BoxDecoration(color: pill, borderRadius: BorderRadius.circular(32)),
                        child: ListTile(
                            leading: cover(item.id, 44),
                            title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(item.artist ?? '',
                                maxLines: 1, style: const TextStyle(color: soft)),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(
                                  onPressed: () => addNext(item.id),
                                  icon: const Icon(Icons.add_rounded)),
                              playButton(),
                            ]),
                            onTap: openPlayer)),
                  ),
                Container(
                    decoration:
                        BoxDecoration(color: card, borderRadius: BorderRadius.circular(30)),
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

/* ================== РЕДАКТОР ТРЕКА ================== */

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
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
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
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextButton(
                  onPressed: () {
                    final f = home._customCoverFile(widget.id);
                    if (f.existsSync()) f.deleteSync();
                    if (mounted) setState(() {});
                    home.say('Обложка сброшена');
                  },
                  child: const Text('Сбросить обложку', style: TextStyle(color: soft)),
                ),
              ),
            ]),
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

/* ================== ПОЛНЫЙ ПЛЕЕР ================== */

class PlayerPage extends StatefulWidget {
  final _HomeState home;
  const PlayerPage(this.home, {super.key});
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  final subs = <StreamSubscription>[];
  final _drag = ValueNotifier<double>(0.0);

  @override
  void initState() {
    super.initState();
    final p = widget.home.player;
    for (final s in [p.playingStream, p.sequenceStateStream, p.positionStream, p.durationStream]) {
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
    _drag.dispose();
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

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(fit: StackFit.expand, children: [
        RepaintBoundary(
          child: art != null
              ? ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 38, sigmaY: 38),
                  child: Transform.scale(
                      scale: 1.35,
                      child: Image(
                          image: art,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => Container(
                              color: Color.lerp(Colors.black,
                                  HSLColor.fromAHSL(1, hue, .5, .3).toColor(), .6)))),
                )
              : DecoratedBox(
                  decoration: BoxDecoration(
                      gradient: RadialGradient(
                          center: Alignment.topCenter,
                          radius: 1.2,
                          colors: [
                        HSLColor.fromAHSL(1, hue, .5, .35).toColor(),
                        Colors.black
                      ]))),
        ),
        DecoratedBox(
            decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
              Colors.black.withValues(alpha: .35),
              Colors.black.withValues(alpha: .7),
              Colors.black,
            ]))),
        ValueListenableBuilder<double>(
          valueListenable: _drag,
          builder: (_, dy, child) => Transform.translate(
            offset: Offset(0, dy),
            child: child,
          ),
          child: SafeArea(
              child: Column(children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragUpdate: (d) {
                if (d.delta.dy > 0 || _drag.value > 0) {
                  _drag.value = (_drag.value + d.delta.dy).clamp(0.0, 400.0);
                }
              },
              onVerticalDragEnd: (d) {
                if (_drag.value > 120 || (d.primaryVelocity ?? 0) > 500) {
                  Navigator.pop(context);
                } else {
                  _drag.value = 0.0;
                }
              },
              onVerticalDragCancel: () => _drag.value = 0.0,
              child: Column(children: [
                Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Row(children: [
                      _circle(Icons.keyboard_arrow_down_rounded, () => Navigator.pop(context)),
                      const Spacer(),
                      Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                              color: Colors.black38, borderRadius: BorderRadius.circular(20)),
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
                        child: ClipRRect(
                            borderRadius: BorderRadius.circular(26),
                            child: art != null
                                ? Image(
                                    image: art,
                                    fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                    errorBuilder: (_, __, ___) => home.cover(id, 300))
                                : home.cover(id, MediaQuery.sizeOf(context).width - 52)))),
              ]),
            ),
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
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: VizBar(player: p, anim: home.anim, type: home.viz, height: 76),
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
                          decoration: BoxDecoration(
                              color: pill, borderRadius: BorderRadius.circular(18)),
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
                  GestureDetector(
                      onTap: home.togglePlay,
                      child: SizedBox(
                          width: 54,
                          height: 54,
                          child: Center(child: Morph(p.playing, Colors.white, size: 38)))),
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
                            icon: const Icon(Icons.add_rounded),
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
                            onPressed: () => home.say('Тексты скоро')),
                        IconButton(
                            icon: const Icon(Icons.tune_rounded), onPressed: home.sleepMenu),
                      ])),
                ])),
            const SizedBox(height: 12),
          ])),
        ),
      ]),
    );
  }
}

/* ================== КАРТОЧКА ТРЕКА ================== */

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
    final h = MediaQuery.sizeOf(context).height * .88;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: Container(
        height: h,
        color: Colors.black,
        child: ListView(children: [
          SizedBox(
            height: 320,
            child: Stack(fit: StackFit.expand, children: [
              art != null ? Image(image: art, fit: BoxFit.cover) : home.cover(id, 320),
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
                              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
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
                            child: const Icon(Icons.queue_music_rounded, color: Colors.black))),
                  ])),
            ]),
          ),
          const SizedBox(height: 12),
          Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              height: 54,
              decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(27)),
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                IconButton(
                    icon: Line('heart', fill: home.likes.contains(id)),
                    onPressed: () {
                      home.toggleLike(id);
                      setState(() {});
                    }),
                IconButton(
                    icon: const Icon(Icons.add_rounded),
                    onPressed: () {
                      home.addNext(id);
                      setState(() {});
                    }),
                IconButton(
                    icon: const Icon(Icons.ios_share_rounded),
                    onPressed: () {
                      Clipboard.setData(
                          ClipboardData(text: '${home.titleOf(id)} — ${home.artistOf(id)}'));
                      home.say('Скопировано');
                    }),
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
              leading: const Icon(Icons.download_rounded),
              title: const Text('Скачать'),
              onTap: () {
                Navigator.pop(context);
                home.downloadTrack(id);
              }),
          ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Копировать'),
              onTap: () {
                Clipboard.setData(
                    ClipboardData(text: '${home.titleOf(id)} — ${home.artistOf(id)}'));
                Navigator.pop(context);
                home.say('Скопировано');
              }),
          const SizedBox(height: 24),
        ]),
      ),
    );
  }
}

/* ================== ВИЗУАЛИЗАТОР ПРОГРЕССА ================== */

class VizBar extends StatefulWidget {
  const VizBar({
    super.key,
    required this.player,
    required this.anim,
    required this.type,
    this.height = 64,
  });
  final AudioPlayer player;
  final Animation<double> anim;
  final String type;
  final double height;

  @override
  State<VizBar> createState() => _VizBarState();
}

class _VizBarState extends State<VizBar> {
  double? drag;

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
          return LayoutBuilder(builder: (context, box) {
            void seek(double dx) {
              if (total == 0) return;
              final v = (dx / box.maxWidth).clamp(0.0, 1.0);
              player.seek(Duration(milliseconds: (v * total).round()));
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => seek(d.localPosition.dx),
              onHorizontalDragStart: (d) {
                setState(() =>
                    drag = (d.localPosition.dx / box.maxWidth).clamp(0.0, 1.0));
              },
              onHorizontalDragUpdate: (d) {
                setState(() =>
                    drag = (d.localPosition.dx / box.maxWidth).clamp(0.0, 1.0));
              },
              onHorizontalDragEnd: (d) {
                final v = drag ?? at;
                seek(v * box.maxWidth);
                setState(() => drag = null);
              },
              onHorizontalDragCancel: () => setState(() => drag = null),
              child: AnimatedBuilder(
                animation: widget.anim,
                builder: (_, __) => CustomPaint(
                  size: Size(box.maxWidth, widget.height),
                  painter: VizPainter(
                    at: at,
                    phase: player.playing ? widget.anim.value * 2 * pi : null,
                    type: widget.type,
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

class VizPainter extends CustomPainter {
  VizPainter({
    required this.at,
    required this.phase,
    required this.type,
  });
  final double at;
  final double? phase;
  final String type;

  @override
  void paint(Canvas c, Size s) {
    switch (type) {
      case 'wave':
        _wave(c, s);
        break;
      case 'bars':
        _bars(c, s);
        break;
      case 'dots':
        _dots(c, s);
        break;
      case 'lava':
      default:
        _lava(c, s);
        break;
    }
  }

  void _lava(Canvas c, Size s) {
    const step = 6.0;
    final t = phase ?? 0;
    final playing = phase != null;
    final aspect = s.width / s.height;

    final blobs = <_Blob>[
      _Blob(0.20, 0.30, 0.24, 1.0, 0.0),
      _Blob(0.55, 0.55, 0.30, 1.3, 1.2),
      _Blob(0.80, 0.25, 0.20, 0.9, 2.4),
      _Blob(0.35, 0.80, 0.22, 1.1, 3.6),
      _Blob(0.70, 0.75, 0.26, 1.0, 4.8),
    ];

    for (double y = step / 2; y < s.height; y += step) {
      for (double x = step / 2; x < s.width; x += step) {
        final u = x / s.width;
        final v = y / s.height;

        double field = 0;
        for (final b in blobs) {
          final bx = b.cx + (playing ? sin(t * b.speed + b.phase) * 0.14 : 0);
          final by = b.cy + (playing ? cos(t * b.speed * 0.7 + b.phase) * 0.12 : 0);
          final dx = (u - bx) * aspect;
          final dy = v - by;
          final d2 = dx * dx + dy * dy + 0.008;
          field += (b.r * b.r) / d2;
        }

        // Прогресс — уровень жидкости снизу вверх
        final level = 1.0 - at;
        // Добавляем шум от метаболлов на границе
        final wobble = playing ? sin(u * 12 + t * 2) * 0.06 : 0;
        final filled = v >= (level + wobble);

        double alpha;
        double radius;
        if (filled) {
          // Яркая жидкость
          final inner = min(field, 3.0);
          alpha = (0.55 + inner * 0.14).clamp(0.0, 1.0);
          radius = 1.3 + min(inner * 0.55, 1.9);
        } else {
          // Пузырьки / пары над жидкостью
          final inner = min(field, 3.0);
          alpha = (inner * 0.09).clamp(0.0, 0.30);
          radius = 0.7 + min(inner * 0.35, 1.1);
        }
        if (alpha < 0.04) continue;
        c.drawCircle(Offset(x, y), radius, Paint()..color = Colors.white.withValues(alpha: alpha));
      }
    }
  }

  void _wave(Canvas c, Size s) {
    final mid = s.height / 2;
    final x = s.width * at;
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
      path.lineTo(v, mid + (p == null ? 0 : 6 * fade * sin((v - p * 6) / 5)));
    }
    path.lineTo(x, mid);
    c.drawPath(path, line);
    c.drawLine(Offset(x, mid - 10), Offset(x, mid + 10), line);
    if (x + 8 < s.width) c.drawLine(Offset(x + 8, mid), Offset(s.width, mid), rest);
  }

  void _bars(Canvas c, Size s) {
    const count = 42;
    final t = phase ?? 0;
    final playing = phase != null;
    final barW = s.width / count;
    for (var i = 0; i < count; i++) {
      final u = i / (count - 1);
      double h;
      if (playing) {
        h = 0.3 +
            sin(t * 3 + i * 0.4) * 0.25 +
            sin(t * 5 + i * 0.9) * 0.2 +
            sin(t * 2 + i * 0.15) * 0.15;
      } else {
        h = 0.25;
      }
      h = h.clamp(0.08, 1.0);
      final barH = s.height * h;
      final filled = u <= at;
      final paint = Paint()
        ..color = Colors.white.withValues(alpha: filled ? 0.95 : 0.25);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          i * barW + barW * 0.22,
          s.height - barH,
          barW * 0.56,
          barH,
        ),
        const Radius.circular(2),
      );
      c.drawRRect(rect, paint);
    }
  }

  void _dots(Canvas c, Size s) {
    const step = 8.0;
    for (double y = step / 2; y < s.height; y += step) {
      for (double x = step / 2; x < s.width; x += step) {
        final u = x / s.width;
        final v = y / s.height;
        final filled = v >= (1.0 - at);
        final alpha = filled ? 0.9 : 0.18;
        final r = filled ? 2.2 : 1.2;
        c.drawCircle(Offset(x, y), r, Paint()..color = Colors.white.withValues(alpha: alpha));
      }
    }
  }

  @override
  bool shouldRepaint(covariant VizPainter old) =>
      old.at != at || old.phase != phase || old.type != type;
}

class _Blob {
  final double cx, cy, r, speed, phase;
  _Blob(this.cx, this.cy, this.r, this.speed, this.phase);
}

/* ================== PAINTERS / WIDGETS ================== */

class Dots extends CustomPainter {
  Dots(this.t);
  final double t;
  @override
  void paint(Canvas c, Size s) {
    for (var y = 8.0; y < s.height; y += 8) {
      for (var x = 8.0; x < s.width; x += 8) {
        final dx = (x - s.width / 2) / (s.width * .44),
            dy = (y - s.height / 2) / (s.height * .45);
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
  bool shouldRepaint(Dots old) => old.t != t;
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

class Logo extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & s, const Radius.circular(9)),
        Paint()..color = Colors.white);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (final y in [11.0, 17.0, 23.0]) {
      c.drawPath(
          Path()
            ..moveTo(7, y)
            ..quadraticBezierTo(12, y - 4, 17, y)
            ..quadraticBezierTo(22, y + 4, 27, y),
          p);
    }
  }

  @override
  bool shouldRepaint(Logo old) => false;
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
