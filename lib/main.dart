import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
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

Uint8List? id3Art(File f) {
  RandomAccessFile? r;
  try {
    r = f.openSync();
    final h = r.readSync(10);
    if (h.length < 10 || String.fromCharCodes(h.take(3)) != 'ID3' || h[3] < 3) return null;
    int num(List<int> b, int bits) => b.fold(0, (a, x) => (a << bits) | x);
    final len = num(h.sublist(6), 7);
    if (len <= 0 || len > 10 * 1024 * 1024) return null;
    final d = r.readSync(len);
    var i = 0;
    while (i + 10 < d.length && d[i] != 0) {
      final size = num(d.sublist(i + 4, i + 8), h[3] == 4 ? 7 : 8);
      if (size <= 0 || i + 10 + size > d.length) break;
      if (String.fromCharCodes(d.sublist(i, i + 4)) == 'APIC') {
        final b = d.sublist(i + 10, i + 10 + size);
        for (var j = 0; j < b.length - 4; j++) {
          final jpg = b[j] == 0xFF && b[j + 1] == 0xD8 && b[j + 2] == 0xFF;
          final png = b[j] == 0x89 && b[j + 1] == 0x50 && b[j + 2] == 0x4E;
          if (jpg || png) return b.sublist(j);
        }
      }
      i += 10 + size;
    }
  } catch (_) {
  } finally {
    r?.closeSync();
  }
  return null;
}

final artCache = <String, ImageProvider?>{};
Future<Map<String, Uint8List?>> readArts(List<String> list) =>
    Isolate.run(() => {
          for (final p in list)
            if (!File('$p.jpg').existsSync()) p: id3Art(File(p))
        });

class YtTrack {
  final String id, title, artist, thumb;
  final int durationSec;
  const YtTrack(this.id, this.title, this.artist, this.thumb, this.durationSec);
  Map<String, dynamic> toJson() =>
      {'id': id, 'title': title, 'artist': artist, 'thumb': thumb, 'd': durationSec};
  factory YtTrack.fromJson(Map m) => YtTrack(
      '${m['id']}', '${m['title']}', '${m['artist']}', '${m['thumb']}', m['d'] as int? ?? 0);
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with SingleTickerProviderStateMixin {
  final player = AudioPlayer();
  final yt = YoutubeExplode();
  late final anim = AnimationController(vsync: this, duration: const Duration(seconds: 4));
  late Directory dir;

  List<String> songs = [];
  Map<String, YtTrack> ytCache = {};
  List<String> recent = [];
  Set<String> likes = {};
  Set<String> hidden = {};
  Map<String, String> mood = {};

  String currentMood = '';
  List<String> playQueue = [];
  int playIndex = 0;
  bool waveActive = false;

  String query = '';
  String net = '';
  List<YtTrack> found = [];

  int tab = 0;
  bool busy = false, searched = false, ready = false;
  int seq = 0;
  Timer? debounce, sleep;
  Future<void> saving = Future.value();
  final subs = <StreamSubscription>[];

  File get state => File('${dir.path}/state.json');
  File get ytCacheFile => File('${dir.path}/yt_cache.json');

  @override
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    debounce?.cancel();
    sleep?.cancel();
    anim.dispose();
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
    try {
      final yc = jsonDecode(await ytCacheFile.readAsString()) as Map;
      ytCache = {for (final e in yc.entries) e.key: YtTrack.fromJson(e.value)};
    } catch (_) {}
    await scan();
    if (mounted) setState(() => ready = true);

    subs.add(player.playingStream.listen((on) {
      on ? anim.repeat() : anim.stop();
      if (mounted) setState(() {});
    }));
    subs.add(player.processingStateStream.listen((st) {
      if (st == ProcessingState.completed) _onTrackEnd();
    }));
  }

  void save() {
    final data = jsonEncode({
      'hidden': hidden.toList(),
      'likes': likes.toList(),
      'recent': recent,
      'mood': mood,
      'currentMood': currentMood,
    });
    saving = saving.then((_) => state.writeAsString(data)).then((_) {}).catchError((_) {});
    final yc = jsonEncode({for (final e in ytCache.entries) e.key: e.value.toJson()});
    ytCacheFile.writeAsString(yc).catchError((_) => 0);
  }

  Future<void> scan() async {
    final all = await dir.list(recursive: true).toList();
    if (!mounted) return;
    setState(() {
      artCache.clear();
      songs = all
          .whereType<File>()
          .map((f) => f.path)
          .where((p) => exts.contains(p.split('.').last.toLowerCase()))
          .toList()
        ..sort((a, b) => nameOf(a).compareTo(nameOf(b)));
    });
    loadArts();
  }

  Future<void> loadArts() async {
    final arts = await readArts([...songs]);
    if (!mounted) return;
    setState(() {
      for (final e in arts.entries) {
        final b = e.value;
        if (b != null) artCache[e.key] = MemoryImage(b);
      }
    });
  }

  void say(String t) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(t), duration: const Duration(seconds: 2)));
    }
  }

  String ytId(String videoId) => 'yt:$videoId';
  bool isYt(String id) => id.startsWith('yt:');

  String titleOf(String id) {
    if (isYt(id)) return ytCache[id.substring(3)]?.title ?? 'YouTube';
    return nameOf(id).split(' - ').last;
  }

  String artistOf(String id) {
    if (isYt(id)) return ytCache[id.substring(3)]?.artist ?? 'YouTube';
    final n = nameOf(id);
    return n.contains(' - ') ? n.split(' - ').first : 'Волна';
  }

  int durationOf(String id) {
    if (isYt(id)) return ytCache[id.substring(3)]?.durationSec ?? 0;
    return 0;
  }

  String? thumbOf(String id) => isYt(id) ? ytCache[id.substring(3)]?.thumb : null;

  ImageProvider? artOf(String id) {
    if (isYt(id)) {
      final u = thumbOf(id);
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

  Future<List<YtTrack>> ytSearch(String query, {int limit = 15}) async {
    final results = await yt.search.search(query);
    final out = <YtTrack>[];
    for (final v in results) {
      final dur = v.duration;
      if (dur == null || dur.inSeconds < 30 || dur.inSeconds > 900) continue;
      final t = YtTrack(
        v.id.value,
        v.title,
        v.author,
        '${v.thumbnails.highResUrl}',
        dur.inSeconds,
      );
      out.add(t);
      ytCache[v.id.value] = t;
      if (out.length >= limit) break;
    }
    return out;
  }

  Future<Uri> ytAudioUrl(String videoId) async {
    final manifest = await yt.videos.streamsClient.getManifest(VideoId(videoId));
    final mp4 =
        manifest.audioOnly.where((a) => a.container == StreamContainer.mp4).toList();
    final pool = mp4.isNotEmpty ? mp4 : manifest.audioOnly.toList();
    pool.sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
    return pool.first.url;
  }

  Future<AudioSource> sourceFor(String id) async {
    if (isYt(id)) {
      final vid = id.substring(3);
      final t = ytCache[vid];
      if (t == null) throw Exception('no meta');
      final url = await ytAudioUrl(vid);
      return AudioSource.uri(
        url,
        headers: const {'User-Agent': 'Mozilla/5.0'},
        tag: MediaItem(
          id: id,
          title: t.title,
          artist: t.artist,
          artUri: t.thumb.isEmpty ? null : Uri.tryParse(t.thumb),
          duration: Duration(seconds: t.durationSec),
        ),
      );
    }
    return AudioSource.uri(
      Uri.file(id),
      tag: MediaItem(
        id: id,
        title: titleOf(id),
        artist: artistOf(id),
        artUri: File('$id.jpg').existsSync() ? Uri.file('$id.jpg') : null,
      ),
    );
  }

  Future<void> playAt(int i) async {
    if (i < 0 || i >= playQueue.length) return;
    playIndex = i;
    final id = playQueue[i];
    try {
      final src = await sourceFor(id);
      await player.setAudioSource(src);
      player.play();
      _saveRecent(id);
      if (mounted) setState(() {});
    } catch (e) {
      say('Не удалось открыть трек');
      if (i + 1 < playQueue.length) playAt(i + 1);
    }
  }

  Future<void> playList(List<String> ids, int index, {bool start = true}) async {
    playQueue = List<String>.from(ids);
    playIndex = index;
    try {
      final src = await sourceFor(ids[index]);
      await player.setAudioSource(src);
      if (start) player.play();
      _saveRecent(ids[index]);
    } catch (e) {
      say('Не удалось открыть трек');
    }
    if (mounted) setState(() {});
  }

  void _saveRecent(String id) {
    setState(() => recent = [id, ...recent.where((e) => e != id)].take(30).toList());
    save();
  }

  void _onTrackEnd() {
    if (playIndex + 1 < playQueue.length) {
      playAt(playIndex + 1);
    } else if (waveActive) {
      addMoreWave();
    }
  }

  Future<void> startWave() async {
    waveActive = true;
    final queries = moodQueries[currentMood] ?? ['popular music', 'top hits', 'music'];
    final pool = <YtTrack>[];
    setState(() => busy = true);
    try {
      for (final q in queries) {
        final list = await ytSearch(q, limit: 12);
        pool.addAll(list);
      }
      final filtered = _filterByMood(pool);
      if (filtered.isEmpty) {
        say('Ничего не нашли для настроения');
        setState(() => busy = false);
        return;
      }
      playQueue = filtered.map((t) => ytId(t.id)).toList();
      await playAt(0);
    } catch (_) {
      say('Ошибка поиска. Проверьте интернет');
    }
    if (mounted) setState(() => busy = false);
  }

  List<YtTrack> _filterByMood(List<YtTrack> pool) {
    final recentVids = recent.where(isYt).map((e) => e.substring(3)).toSet();
    final hiddenVids = hidden.where(isYt).map((e) => e.substring(3)).toSet();
    final tags = moodTags[currentMood];
    final seen = <String>{};
    final out = <YtTrack>[];
    for (final t in pool) {
      if (hiddenVids.contains(t.id)) continue;
      if (recentVids.contains(t.id)) continue;
      if (!seen.add(t.id)) continue;
      if (tags != null) {
        final text = '${t.title} ${t.artist}'.toLowerCase();
        if (!tags.any(text.contains)) continue;
      }
      out.add(t);
    }
    out.sort((a, b) {
      final la = likes.contains(ytId(a.id)) ? 1 : 0;
      final lb = likes.contains(ytId(b.id)) ? 1 : 0;
      return lb.compareTo(la);
    });
    return out;
  }

  Future<void> addMoreWave() async {
    if (!waveActive) return;
    final queries = moodQueries[currentMood] ?? ['popular music'];
    try {
      final q = queries[Random().nextInt(queries.length)];
      final list = await ytSearch(q, limit: 10);
      final filtered = _filterByMood([...list]);
      final ids = filtered
          .map((t) => ytId(t.id))
          .where((id) => !playQueue.contains(id))
          .toList();
      if (ids.isEmpty) return;
      playQueue.addAll(ids.take(8));
    } catch (_) {}
  }

  void setMood(String m) {
    setState(() => currentMood = m);
    save();
    startWave();
  }

  void refreshWave() {
    if (playQueue.isNotEmpty) {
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

  void react(bool like, String id) {
    setState(() {
      like ? likes.add(id) : likes.remove(id);
      like ? hidden.remove(id) : hidden.add(id);
    });
    save();
    say(like ? 'Добавлено в любимые' : 'Убрано из потока');
  }

  void menu(String id) => showModalBottomSheet(
      context: context,
      backgroundColor: pill,
      builder: (c) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
                leading: const Icon(Icons.queue_music_rounded),
                title: const Text('Играть следующей'),
                onTap: () {
                  Navigator.pop(c);
                  if (playQueue.isEmpty) {
                    playList([id], 0);
                  } else {
                    playQueue.insert(playIndex + 1, id);
                    save();
                    say('Добавлено в очередь');
                  }
                }),
            ListTile(
                leading: const Icon(Icons.heart_broken_rounded),
                title: const Text('Не нравится'),
                onTap: () {
                  Navigator.pop(c);
                  react(false, id);
                  if (playIndex + 1 < playQueue.length) playAt(playIndex + 1);
                }),
            if (!isYt(id))
              for (final m in ['happy', 'sad', 'night', 'calm', 'aggressive'])
                ListTile(
                    leading: const Icon(Icons.tag_rounded),
                    title: Text('Настроение: ${moodLabels[m]}'),
                    onTap: () {
                      Navigator.pop(c);
                      mood[id] = m;
                      save();
                      if (mounted) setState(() {});
                    }),
          ])));

  Widget row(String id, int i) {
    return ListTile(
      leading: cover(id, 50),
      title: Text(titleOf(id), maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(artistOf(id),
          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: soft)),
      onTap: () => playList(
          playQueue.isNotEmpty && playQueue.contains(id) ? playQueue : [id],
          playQueue.contains(id) ? playQueue.indexOf(id) : 0),
      onLongPress: () => menu(id),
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
            icon: Line('heart', fill: likes.contains(id)),
            onPressed: () {
              setState(() => likes.contains(id) ? likes.remove(id) : likes.add(id));
              save();
            }),
        IconButton(
            icon: const Icon(Icons.more_vert_rounded, color: soft),
            onPressed: () => menu(id)),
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
          seekBar(),
          Wrap(alignment: WrapAlignment.center, children: [
            IconButton(
                onPressed: () {
                  if (playIndex > 0) playAt(playIndex - 1);
                },
                icon: const Icon(Icons.skip_previous_rounded)),
            playButton(),
            IconButton(
                onPressed: () {
                  if (playIndex + 1 < playQueue.length) playAt(playIndex + 1);
                },
                icon: const Icon(Icons.skip_next_rounded)),
            IconButton(onPressed: openQueue, icon: const Icon(Icons.queue_music_rounded)),
            IconButton(onPressed: sleepMenu, icon: const Icon(Icons.bedtime_outlined)),
          ]),
        ]));
  }

  void openQueue() => showModalBottomSheet(
      context: context,
      backgroundColor: pill,
      builder: (c) => ListView(children: [
            title('Очередь'),
            for (var i = 0; i < playQueue.length; i++)
              ListTile(
                title: Text(titleOf(playQueue[i]),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(artistOf(playQueue[i]),
                    style: const TextStyle(color: soft, fontSize: 13)),
                selected: i == playIndex,
                onTap: () {
                  playAt(i);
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

  Widget seekBar() => SeekBar(player, anim);

  void openPlayer() => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      enableDrag: false,
      useSafeArea: true,
      backgroundColor: Colors.black,
      builder: (_) => StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, s) {
            final item = player.sequenceState?.currentSource?.tag as MediaItem?;
            if (item == null) return const SizedBox();
            final width = MediaQuery.sizeOf(context).width;
            return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(children: [
                  IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: soft)),
                  const Spacer(),
                  cover(item.id, min(width - 80, 320)),
                  const Spacer(),
                  Text(item.title,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
                  Text(item.artist ?? '', style: const TextStyle(color: soft, fontSize: 15)),
                  const SizedBox(height: 16),
                  seekBar(),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    IconButton(
                        iconSize: 44,
                        onPressed: () {
                          if (playIndex > 0) playAt(playIndex - 1);
                        },
                        icon: const Icon(Icons.skip_previous_rounded)),
                    playButton(),
                    IconButton(
                        iconSize: 44,
                        onPressed: () {
                          if (playIndex + 1 < playQueue.length) playAt(playIndex + 1);
                        },
                        icon: const Icon(Icons.skip_next_rounded)),
                  ]),
                  const Spacer(),
                ]));
          }));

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
        for (var i = 0; i < min(recent.length, 10); i++) row(recent[i], i),
      ];
    }
    if (tab == 1) {
      final list = songs.where((p) => norm(nameOf(p)).contains(norm(query))).toList();
      return [
        title('Мои песни'),
        field('Найти у себя', (v) => setState(() => query = v)),
        Center(
            child: TextButton.icon(
                onPressed: ready ? add : null,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Добавить файлы'))),
        for (var i = 0; i < list.length; i++) row(list[i], i),
      ];
    }
    if (tab == 2) {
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
            debounce = Timer(const Duration(milliseconds: 500), () => searchYt());
          }
        }, (_) => searchYt()),
        if (busy) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
        if (searched && !busy && found.isEmpty)
          const Center(
              child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Ничего не нашли', style: TextStyle(color: soft)))),
        for (final t in found)
          ListTile(
              leading: cover(ytId(t.id), 50),
              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${t.artist} · ${fmtTime(t.durationSec)}',
                  style: const TextStyle(color: soft)),
              onTap: () {
                final id = ytId(t.id);
                final list = found.map((x) => ytId(x.id)).toList();
                playList(list, list.indexOf(id));
              },
              trailing: IconButton(
                  icon: const Icon(Icons.play_arrow_rounded),
                  onPressed: () {
                    final id = ytId(t.id);
                    playList([id], 0);
                  })),
      ];
    }
    final likedList = likes.toList();
    final hiddenList = hidden.toList();
    return [
      title('Вкус'),
      const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text('Любимые', style: TextStyle(color: soft, fontSize: 15))),
      if (likedList.isEmpty)
        const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Пока ничего', style: TextStyle(color: soft))),
      for (var i = 0; i < likedList.length; i++) row(likedList[i], i),
      const Padding(
          padding: EdgeInsets.fromLTRB(16, 24, 16, 0),
          child: Text('Не нравится', style: TextStyle(color: soft, fontSize: 15))),
      if (hiddenList.isEmpty)
        const Padding(
            padding: EdgeInsets.all(16), child: Text('Пусто', style: TextStyle(color: soft))),
      for (final id in hiddenList)
        ListTile(
          leading: cover(id, 50),
          title: Text(titleOf(id), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(artistOf(id), style: const TextStyle(color: soft)),
          trailing: IconButton(
              icon: const Icon(Icons.heart_broken_rounded),
              onPressed: () {
                setState(() => hidden.remove(id));
                save();
              }),
        ),
    ];
  }

  Future<void> searchYt() async {
    final q = net.trim();
    if (q.isEmpty) return;
    final my = ++seq;
    setState(() => busy = true);
    try {
      final list = await ytSearch(q, limit: 25);
      if (my != seq || !mounted) return;
      found = list;
    } catch (_) {
      if (my == seq && mounted) say('Поиск не удался');
    }
    if (mounted && my == seq) {
      setState(() {
        busy = false;
        searched = true;
      });
    }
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
                  Container(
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
                                onPressed: () => react(true, item.id),
                                icon: const Icon(Icons.add_rounded)),
                            playButton(),
                          ]),
                          onTap: openPlayer)),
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

class SeekBar extends StatefulWidget {
  const SeekBar(this.player, this.anim, {super.key});
  final AudioPlayer player;
  final Animation<double> anim;
  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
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
              return AnimatedBuilder(
                  animation: widget.anim,
                  builder: (_, __) => SizedBox(
                      height: 44,
                      child: Stack(fit: StackFit.expand, children: [
                        IgnorePointer(
                            child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: CustomPaint(
                                    painter: Wavy(
                                        at,
                                        player.playing && drag == null
                                            ? widget.anim.value * 60 * pi
                                            : null)))),
                        SliderTheme(
                            data: const SliderThemeData(
                                trackHeight: 44,
                                activeTrackColor: Colors.transparent,
                                inactiveTrackColor: Colors.transparent,
                                thumbColor: Colors.transparent,
                                overlayColor: Colors.transparent,
                                thumbShape: RoundSliderThumbShape(enabledThumbRadius: 0),
                                overlayShape: RoundSliderOverlayShape(overlayRadius: 0)),
                            child: Slider(
                                value: at,
                                onChanged: total == 0 ? null : (v) => setState(() => drag = v),
                                onChangeEnd: (v) async {
                                  await player.seek(Duration(milliseconds: (v * total).round()));
                                  if (mounted) setState(() => drag = null);
                                })),
                      ])));
            }));
  }
}

class Morph extends StatelessWidget {
  const Morph(this.on, this.color, {super.key});
  final bool on;
  final Color color;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
      tween: Tween(end: on ? 1 : 0),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      builder: (_, v, __) => AnimatedIcon(
          icon: AnimatedIcons.play_pause,
          progress: AlwaysStoppedAnimation(v),
          color: color,
          size: 28));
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
