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

const exts = ['mp3', 'm4a', 'aac', 'wav', 'flac'];
const card = Color(0xFF141414), pill = Color(0xFF1C1C1E), soft = Color(0xFF8E8E93);
const moods = {'': 'Всё', 'happy': 'Весёлые', 'sad': 'Грустные'};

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

String keyOf(String p) => p.split('/').last;
String nameOf(String p) => keyOf(p).replaceFirst(RegExp(r'\.[^.]+$'), '');

/// Обложка из тега ID3 внутри MP3.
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
ImageProvider? artOf(String path) => artCache.putIfAbsent(path, () {
      final side = File('$path.jpg');
      if (side.existsSync()) return FileImage(side);
      return null;
    });

Widget cover(String path, double size) {
  final art = artOf(path);
  final hue = (nameOf(path).hashCode % 360).toDouble();
  return Container(
    width: size,
    height: size,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .2),
        gradient: RadialGradient(colors: [
          HSLColor.fromAHSL(1, hue, .6, .55).toColor(),
          pill
        ])),
    child: art == null
        ? Icon(Icons.music_note_rounded, size: size * .4)
        : Image(image: art, fit: BoxFit.cover),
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
  ConcatenatingAudioSource? queue;
  List<String> songs = [], recent = [];
  Set<String> likes = {};
  Map<String, String> mood = {};
  List<Map> found = [];
  String clientId = '', query = '', filter = '', flow = '';
  int tab = 0;
  bool busy = false, loading = false, searched = false, ready = false;
  Timer? debounce, sleep;
  String net = '';
  int seq = 0;
  Set<String> hidden = {};
  Future<void> saving = Future.value();
  final subs = <StreamSubscription>[];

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

  File get state => File('${dir.path}/state.json');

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
    } catch (_) {
      final old = File('${dir.path}/favorites.txt');
      if (await old.exists()) s = {'likes': await old.readAsLines()};
    }
    hidden = Set<String>.from(s['hidden'] ?? []);
    likes = Set<String>.from(s['likes'] ?? []);
    recent = List<String>.from(s['recent'] ?? []);
    mood = Map<String, String>.from(s['mood'] ?? {});
    clientId = s['id'] ?? '';
    await scan();
    if (mounted) setState(() => ready = true);
    // вернуть последнюю песню после перезапуска
    final last = songs.indexWhere((p) => recent.isNotEmpty && keyOf(p) == recent.first);
    if (last >= 0) await play(songs, last, start: false);
    subs.add(player.playingStream.listen((on) {
      on ? anim.repeat() : anim.stop();
      if (mounted) setState(() {});
    }));
    subs.add(player.sequenceStateStream.listen((q) {
      final item = q?.currentSource?.tag as MediaItem?;
      if (item == null || !mounted) return;
      final k = keyOf(item.id);
      if (hidden.contains(k) && player.hasNext) {
        player.seekToNext();
        return;
      }
      setState(() => recent = [k, ...recent.where((e) => e != k)].take(30).toList());
      save();
    }));
  }

  void save() {
    final data = jsonEncode({
        'hidden': hidden.toList(),
        'likes': likes.toList(),
        'recent': recent,
        'mood': mood,
        'id': clientId
    });
    saving = saving.then((_) => state.writeAsString(data)).then((_) {}).catchError((_) {});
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
        if (b != null && !File('${e.key}.jpg').existsSync()) artCache[e.key] = MemoryImage(b);
      }
    });
  }

  void say(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  AudioSource source(String p) =>
      AudioSource.uri(Uri.file(p), tag: MediaItem(
          id: p,
          title: nameOf(p).split(' - ').last,
          artist: nameOf(p).contains(' - ') ? nameOf(p).split(' - ').first : 'Волна',
          artUri: File('$p.jpg').existsSync() ? Uri.file('$p.jpg') : null));

  Future<void> play(List<String> list, int i, {bool start = true}) async {
    queue = ConcatenatingAudioSource(children: list.map(source).toList());
    try {
      await player.setAudioSource(queue!, initialIndex: i);
      if (start) player.play();
    } catch (_) {
      say('Не удалось открыть файл');
    }
  }

  /// Поток: песни нужного настроения, любимые чаще попадают в начало.
  void startFlow() {
    final rnd = Random();
    final list = songs.where((p) => !hidden.contains(keyOf(p)) && (flow.isEmpty || mood[keyOf(p)] == flow)).toList();
    if (list.isEmpty) return say('Отметьте песни: долгое нажатие → настроение');
    final score = {
      for (final p in list)
        p: rnd.nextDouble() + (likes.contains(keyOf(p)) ? .5 : 0) -
            (recent.take(5).contains(keyOf(p)) ? .6 : 0)
    };
    list.sort((a, b) => score[b]!.compareTo(score[a]!));
    play(list, 0);
  }

  Future<void> add() async {
    final res = await FilePicker.platform.pickFiles(
        allowMultiple: true, type: FileType.custom, allowedExtensions: exts);
    for (final p in res?.paths.whereType<String>() ?? <String>[]) {
      final to = File('${dir.path}/${keyOf(p)}');
      if (!await to.exists()) await File(p).copy(to.path);
    }
    scan();
  }

  Future<List<int>> get(Uri u) => fetch(u).timeout(const Duration(seconds: 60));

  Future<List<int>> fetch(Uri u) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final r = await (await c.getUrl(u)).close();
      if (r.statusCode != 200) throw const HttpException('error');
      return await r.fold<List<int>>([], (a, b) => a..addAll(b));
    } finally {
      c.close();
    }
  }

  Future<void> search() async {
    if (clientId.isEmpty) return say('Сначала вставьте Client ID');
    final my = ++seq;
    setState(() => busy = true);
    try {
      final j = jsonDecode(utf8.decode(await get(Uri.https('api.jamendo.com', '/v3.0/tracks/', {
        'client_id': clientId,
        'format': 'json',
        'limit': '40',
        'audiodlformat': 'mp32',
        if (tab == 3) 'order': 'releasedate_desc' else if (net.isNotEmpty) 'search': net,
        if (tab != 3 && filter.isNotEmpty) 'fuzzytags': filter,
      }))));
      if (j['headers']['status'] != 'success') throw const FormatException();
      if (my != seq || !mounted) return;
      found = [
        for (final Map t in j['results'])
          if (t['audiodownload_allowed'] == true) t
      ];
      if (found.isEmpty) say('Ничего не найдено. Попробуйте по-английски');
    } catch (_) {
      if (my == seq && mounted) say('Поиск не удался: проверьте интернет и Client ID');
    }
    if (mounted && my == seq) setState(() { busy = false; searched = true; });
  }

  Future<void> download(Map t) async {
    setState(() => loading = true);
    try {
      final name = '${t['artist_name']} - ${t['name']} ${t['id']}'
          .replaceAll(RegExp(r'[/\\:]'), ' ');
      final path = '${dir.path}/$name.mp3';
      await File(path).writeAsBytes(await get(Uri.parse(t['audiodownload'])));
      try {
        await File('$path.jpg').writeAsBytes(await get(Uri.parse(t['image'])));
      } catch (_) {}
      if (filter.isNotEmpty) mood['$name.mp3'] = filter;
      save();
      scan();
      say('Скачано, играет без интернета');
    } catch (_) {
      say('Не удалось скачать');
    }
    if (mounted) setState(() => loading = false);
  }

  void menu(String p) => showModalBottomSheet(
      context: context,
      backgroundColor: pill,
      builder: (c) {
        Widget item(IconData i, String t, VoidCallback f) => ListTile(
            leading: Icon(i),
            title: Text(t),
            onTap: () {
              Navigator.pop(c);
              f();
              setState(() {});
              save();
            });
        return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          item(Icons.queue_music_rounded, 'Играть следующей', () {
            queue == null
                ? play([p], 0)
                : queue!.insert((player.currentIndex ?? -1) + 1, source(p));
          }),
          item(Icons.wb_sunny_outlined, 'Весёлая', () => mood[keyOf(p)] = 'happy'),
          item(Icons.water_drop_outlined, 'Грустная', () => mood[keyOf(p)] = 'sad'),
          item(Icons.close_rounded, 'Убрать настроение', () => mood.remove(keyOf(p))),
        ]));
      });

  Widget row(List<String> list, int i) {
    final p = list[i], k = keyOf(p);
    return ListTile(
        leading: cover(p, 50),
        title: Text(nameOf(p), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: mood[k] == null
            ? null
            : Text(mood[k] == 'happy' ? 'Весёлая' : 'Грустная',
                style: const TextStyle(color: soft)),
        onTap: () => play(list, i),
        onLongPress: () => menu(p),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
              icon: Line('heart', fill: likes.contains(k)),
              onPressed: () {
                setState(() => likes.contains(k) ? likes.remove(k) : likes.add(k));
                save();
              }),
          IconButton(icon: const Icon(Icons.more_vert_rounded, color: soft), onPressed: () => menu(p)),
        ]));
  }

  Widget chips(String value, ValueChanged<String> set) => Wrap(
      spacing: 8,
      alignment: WrapAlignment.center,
      children: [
        for (final m in moods.entries)
          ChoiceChip(
              label: Text(m.value),
              selected: value == m.key,
              showCheckmark: false,
              selectedColor: Colors.white,
              labelStyle: TextStyle(color: value == m.key ? Colors.black : Colors.white),
              backgroundColor: pill,
              shape: const StadiumBorder(),
              onSelected: (_) {
                set(m.key);
              })
      ]);

  Widget title(String t) => Padding(
      padding: const EdgeInsets.all(16),
      child: Text(t, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800)));

  Widget field(String hint, ValueChanged<String> change, [ValueChanged<String>? done]) => Padding(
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

  void react(bool like) {
    final item = player.sequenceState?.currentSource?.tag as MediaItem?;
    if (item == null) return say('Сначала включите песню');
    final k = keyOf(item.id);
    setState(() {
      like ? likes.add(k) : likes.remove(k);
      like ? hidden.remove(k) : hidden.add(k);
    });
    save();
    say(like ? 'Добавлено в любимые' : 'Убрано из потока');
    if (!like) player.seekToNext();
  }

  String time(dynamic sec) {
    final v = int.tryParse('$sec') ?? 0;
    return '${v ~/ 60}:${(v % 60).toString().padLeft(2, '0')}';
  }

  void radar() {
    if (clientId.isEmpty) return say('Сначала вставьте Client ID в поиске');
    search();
  }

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
                Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                Text(item.artist ?? '', maxLines: 1, style: const TextStyle(color: soft)),
              ])),
          seekBar(),
          Wrap(alignment: WrapAlignment.center, children: [
            IconButton(onPressed: player.seekToPrevious, icon: const Icon(Icons.skip_previous_rounded)),
            playButton(),
            IconButton(onPressed: player.seekToNext, icon: const Icon(Icons.skip_next_rounded)),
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
            for (final (i, a) in (player.sequence ?? []).indexed)
              ListTile(
                  title: Text((a.tag as MediaItem).title),
                  selected: i == player.currentIndex,
                  onTap: () {
                    player.seek(Duration.zero, index: i);
                    Navigator.pop(c);
                  }),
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

  String draftId = '';

  List<Widget> idForm(VoidCallback then) {
    void ok() {
      if (draftId.isEmpty) return say('Вставьте Client ID');
      setState(() => clientId = draftId);
      save();
      then();
    }

    return [
      field('Client ID с devportal.jamendo.com', (v) => draftId = v.trim(), (_) => ok()),
      Center(child: TextButton(onPressed: ok, child: const Text('Сохранить ключ'))),
    ];
  }

  List<Widget> get page {
    if (tab == 0) {
      final byKey = {for (final p in songs) keyOf(p): p};
      final last = recent.map((k) => byKey[k]).whereType<String>().where((p) => !hidden.contains(keyOf(p))).take(10).toList();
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
                builder: (_, __) => CustomPaint(painter: Dots(player.playing ? anim.value : 0)))),
        Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(
                  child: Text('${greeting()},\nзвуки для вас',
                      style: const TextStyle(fontSize: 28, height: 1, fontWeight: FontWeight.w800))),
              IconButton(onPressed: () => react(true), icon: const Line('heart')),
              IconButton.filled(
                  padding: const EdgeInsets.all(18),
                  onPressed: () => player.playing ? player.pause() : startFlow(),
                  icon: Morph(player.playing, Colors.black)),
              IconButton(onPressed: () => react(false), icon: const Line('broken')),
            ])),
        const Center(child: Text('Мой поток', style: TextStyle(color: soft, fontSize: 17))),
        const SizedBox(height: 8),
        chips(flow, (v) => setState(() => flow = v)),
        if (player.sequenceState?.currentSource != null) nowCard(),
        if (last.isNotEmpty) title('Недавнее'),
        for (var i = 0; i < last.length; i++) row(last, i),
      ];
    }
    if (tab == 1) {
      final list = songs.where((p) => norm(nameOf(p)).contains(norm(query))).toList();
      return [
        title('Мои песни'),
        field('Найти у себя', (v) => setState(() => query = v)),
        Center(child: TextButton.icon(onPressed: ready ? add : null, icon: const Icon(Icons.add_rounded), label: const Text('Добавить файлы'))),
        for (var i = 0; i < list.length; i++) row(list, i),
      ];
    }
    if (tab == 3) {
      return [
        title('Радар'),
        if (clientId.isEmpty) ...idForm(radar),
        const Center(child: Text('Новинки Jamendo', style: TextStyle(color: soft))),
        Center(child: TextButton(onPressed: radar, child: const Text('Обновить'))),
        if (busy) const LinearProgressIndicator(),
        for (final t in found)
          ListTile(
              title: Text('${t['name']}', maxLines: 1),
              subtitle: Text('${t['artist_name']} · ${time(t['duration'])}', style: const TextStyle(color: soft)),
              trailing: IconButton(
                  icon: const Icon(Icons.download_rounded),
                  onPressed: loading ? null : () => download(t))),
      ];
    }
    return [
      title('Поиск'),
      if (clientId.isEmpty) ...idForm(search),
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
        } else if (clientId.isNotEmpty) {
          debounce = Timer(const Duration(milliseconds: 350), search);
        }
      }, (_) => search()),
      chips(filter, (v) {
        setState(() => filter = v);
        search();
      }),
      if (busy) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
      if (searched && !busy && found.isEmpty)
        const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Ничего не нашли', style: TextStyle(color: soft)))),
      for (final t in found)
        ListTile(
            title: Text('${t['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${t['artist_name']}', style: const TextStyle(color: soft)),
            trailing: IconButton(
                icon: const Icon(Icons.download_rounded),
                onPressed: loading ? null : () => download(t))),
    ];
  }

  Widget playButton() => StreamBuilder<bool>(
      stream: player.playingStream,
      builder: (_, s) => IconButton(
          iconSize: 36,
          onPressed: player.playing ? player.pause : player.play,
          icon: Morph(player.playing, Colors.white)));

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
                  Text(item.title, maxLines: 2, textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
                  Text(item.artist ?? '', style: const TextStyle(color: soft, fontSize: 15)),
                  const SizedBox(height: 16),
                  seekBar(),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    IconButton(iconSize: 44, onPressed: player.seekToPrevious, icon: const Icon(Icons.skip_previous_rounded)),
                    playButton(),
                    IconButton(iconSize: 44, onPressed: player.seekToNext, icon: const Icon(Icons.skip_next_rounded)),
                  ]),
                  const Spacer(),
                ]));
          }));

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
                      decoration: BoxDecoration(color: pill, borderRadius: BorderRadius.circular(32)),
                      child: ListTile(
                          leading: cover(item.id, 44),
                          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(item.artist ?? '', maxLines: 1, style: const TextStyle(color: soft)),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                onPressed: () => react(true),
                                icon: const Icon(Icons.add_rounded)),
                            playButton(),
                          ]),
                          onTap: openPlayer)),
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
                              });
                              draftId = '';
                              if (i == 3 && clientId.isNotEmpty) radar();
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
        final dx = (x - s.width / 2) / (s.width * .44), dy = (y - s.height / 2) / (s.height * .45);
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
    final path = Path()..moveTo(0, mid);
    for (var v = 0.0; v < x; v += 2) {
      final p = phase;
      final fade = ((x - v) / 12).clamp(0.0, 1.0) * ((v + 6) / 12).clamp(0.0, 1.0);
      path.lineTo(v, mid + (p == null ? 0 : 6 * fade * sin((v - p) / 5)));
    }
    path.lineTo(x, mid);
    c.drawPath(path, line);
    c.drawLine(Offset(x, mid - 10), Offset(x, mid + 10), line);
    c.drawLine(Offset(min(x + 8, s.width), mid), Offset(s.width, mid), line..color = const Color(0xFF3A3A3C));
  }

  @override
  bool shouldRepaint(Wavy old) => true;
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
        d..moveTo(12, 6)..lineTo(10, 10)..lineTo(14, 13)..lineTo(12, 17);
      }
    } else if (name == 'home') {
      d
        ..addPolygon(const [Offset(12, 3), Offset(20, 9), Offset(20, 20), Offset(4, 20), Offset(4, 9)], true)
        ..moveTo(9, 16)
        ..lineTo(15, 16);
    } else if (name == 'bag') {
      d
        ..addRRect(RRect.fromLTRBR(5, 9, 19, 20, const Radius.circular(2)))
        ..moveTo(9, 9)
        ..cubicTo(9, 3, 15, 3, 15, 9);
    } else if (name == 'radar') {
      d
        ..addOval(Rect.fromCircle(center: const Offset(12, 12), radius: 9));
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
    return StreamBuilder<Duration>(
        stream: player.positionStream,
        builder: (_, __) => AnimatedBuilder(
            animation: widget.anim,
            builder: (_, __) {
              final total = player.duration?.inMilliseconds ?? 0;
              final at = drag ??
                  (total == 0 ? 0.0 : (player.position.inMilliseconds / total).clamp(0.0, 1.0));
              return SizedBox(
                  height: 44,
                  child: Stack(fit: StackFit.expand, children: [
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: CustomPaint(
                            painter: Wavy(at, player.playing && drag == null
                                ? widget.anim.value * 60 * pi
                                : null))),
                    SliderTheme(
                        data: const SliderThemeData(
                            trackHeight: 0,
                            activeTrackColor: Colors.transparent,
                            inactiveTrackColor: Colors.transparent,
                            thumbColor: Colors.transparent,
                            overlayColor: Colors.transparent,
                            thumbShape: RoundSliderThumbShape(enabledThumbRadius: 12, elevation: 0, pressedElevation: 0),
                            overlayShape: RoundSliderOverlayShape(overlayRadius: 12)),
                        child: Slider(
                            value: at,
                            onChanged: total == 0 ? null : (v) => setState(() => drag = v),
                            onChangeEnd: (v) async {
                              await player.seek(Duration(milliseconds: (v * total).round()));
                              if (mounted) setState(() => drag = null);
                            })),
                  ]));
            }));
  }
}
