import 'dart:convert';
import 'dart:io';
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
    final d = r.readSync(num(h.sublist(6), 7));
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
ImageProvider? artOf(String path) => artCache.putIfAbsent(path, () {
      final side = File('$path.jpg');
      if (side.existsSync()) return FileImage(side);
      final b = id3Art(File(path));
      return b == null ? null : MemoryImage(b);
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
  late final anim = AnimationController(vsync: this, duration: const Duration(seconds: 4))..repeat();
  late Directory dir;
  ConcatenatingAudioSource? queue;
  List<String> songs = [], recent = [];
  Set<String> likes = {};
  Map<String, String> mood = {};
  List<Map> found = [];
  String clientId = '', query = '', filter = '', flow = '';
  int tab = 0;
  bool busy = false, ready = false;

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
    likes = Set<String>.from(s['likes'] ?? []);
    recent = List<String>.from(s['recent'] ?? []);
    mood = Map<String, String>.from(s['mood'] ?? {});
    clientId = s['id'] ?? '';
    scan();
    ready = true;
    // вернуть последнюю песню после перезапуска
    final last = songs.indexWhere((p) => recent.isNotEmpty && keyOf(p) == recent.first);
    if (last >= 0) await play(songs, last, start: false);
    player.sequenceStateStream.listen((q) {
      final item = q?.currentSource?.tag as MediaItem?;
      if (item == null) return;
      final k = keyOf(item.id);
      setState(() => recent = [k, ...recent.where((e) => e != k)].take(30).toList());
      save();
    });
  }

  void save() => state.writeAsStringSync(jsonEncode({
        'likes': likes.toList(),
        'recent': recent,
        'mood': mood,
        'id': clientId
      }));

  void scan() => setState(() {
        artCache.clear();
        songs = dir
            .listSync(recursive: true)
            .whereType<File>()
            .map((f) => f.path)
            .where((p) => exts.contains(p.split('.').last.toLowerCase()))
            .toList()
          ..sort((a, b) => nameOf(a).compareTo(nameOf(b)));
      });

  void say(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  AudioSource source(String p) =>
      AudioSource.uri(Uri.file(p), tag: MediaItem(id: p, title: nameOf(p)));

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
    final list = songs.where((p) => flow.isEmpty || mood[keyOf(p)] == flow).toList();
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

  Future<List<int>> get(Uri u) async {
    final c = HttpClient();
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
    setState(() => busy = true);
    try {
      final j = jsonDecode(utf8.decode(await get(Uri.https('api.jamendo.com', '/v3.0/tracks/', {
        'client_id': clientId,
        'format': 'json',
        'limit': '40',
        'audiodlformat': 'mp32',
        if (query.isNotEmpty) 'search': query,
        if (filter.isNotEmpty) 'fuzzytags': filter,
      }))));
      if (j['headers']['status'] != 'success') throw const FormatException();
      found = [
        for (final Map t in j['results'])
          if (t['audiodownload_allowed'] == true) t
      ];
      if (found.isEmpty) say('Ничего не найдено. Попробуйте по-английски');
    } catch (_) {
      say('Поиск не удался: проверьте интернет и Client ID');
    }
    setState(() => busy = false);
  }

  Future<void> download(Map t) async {
    setState(() => busy = true);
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
    setState(() => busy = false);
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
          item(Icons.sentiment_very_satisfied_rounded, 'Весёлая', () => mood[keyOf(p)] = 'happy'),
          item(Icons.sentiment_dissatisfied_rounded, 'Грустная', () => mood[keyOf(p)] = 'sad'),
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
        trailing: IconButton(
            icon: Icon(likes.contains(k) ? Icons.favorite_rounded : Icons.favorite_border_rounded),
            onPressed: () {
              setState(() => likes.contains(k) ? likes.remove(k) : likes.add(k));
              save();
            }));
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
              onSelected: (_) => setState(() => set(m.key)))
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

  List<Widget> get page {
    if (tab == 0) {
      final byKey = {for (final p in songs) keyOf(p): p};
      final last = recent.map((k) => byKey[k]).whereType<String>().take(10).toList();
      return [
        SizedBox(
            height: 180,
            child: AnimatedBuilder(
                animation: anim,
                builder: (_, __) => CustomPaint(painter: Dots(player.playing ? anim.value : 0)))),
        const Center(child: Text('Мой поток', style: TextStyle(fontSize: 38, fontWeight: FontWeight.w800))),
        const SizedBox(height: 12),
        chips(flow, (v) => flow = v),
        const SizedBox(height: 16),
        Center(
            child: IconButton.filled(
                iconSize: 44,
                padding: const EdgeInsets.all(16),
                onPressed: startFlow,
                icon: const Icon(Icons.play_arrow_rounded))),
        if (last.isNotEmpty) title('Недавнее'),
        for (var i = 0; i < last.length; i++) row(last, i),
      ];
    }
    if (tab == 1) {
      final list = songs.where((p) => nameOf(p).toLowerCase().contains(query.toLowerCase())).toList();
      return [
        title('Мои песни'),
        field('Найти у себя', (v) => setState(() => query = v)),
        Center(child: TextButton.icon(onPressed: ready ? add : null, icon: const Icon(Icons.add_rounded), label: const Text('Добавить файлы'))),
        for (var i = 0; i < list.length; i++) row(list, i),
      ];
    }
    return [
      title('Поиск'),
      if (clientId.isEmpty)
        field('Client ID с devportal.jamendo.com', (_) {}, (v) {
          setState(() => clientId = v.trim());
          save();
        }),
      field('Артист или название', (v) => query = v, (_) => search()),
      chips(filter, (v) {
        filter = v;
        search();
      }),
      if (busy) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
      for (final t in found)
        ListTile(
            title: Text('${t['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${t['artist_name']}', style: const TextStyle(color: soft)),
            trailing: IconButton(
                icon: const Icon(Icons.download_rounded),
                onPressed: busy ? null : () => download(t))),
    ];
  }

  Widget playButton() => StreamBuilder<bool>(
      stream: player.playingStream,
      builder: (_, s) => IconButton(
          iconSize: 36,
          onPressed: player.playing ? player.pause : player.play,
          icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded)));

  void openPlayer() => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.black,
      builder: (_) => StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, s) {
            final item = player.sequenceState?.currentSource?.tag as MediaItem?;
            if (item == null) return const SizedBox();
            final total = player.duration?.inMilliseconds ?? 0;
            final at = total == 0 ? 0.0 : ((s.data?.inMilliseconds ?? 0) / total).clamp(0.0, 1.0);
            final width = MediaQuery.sizeOf(context).width;
            void seek(double x) => player.seek(Duration(
                milliseconds: (((x - 24) / (width - 48)).clamp(0, 1) * total).round()));
            return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(children: [
                  const Icon(Icons.keyboard_arrow_down_rounded, color: soft),
                  const Spacer(),
                  cover(item.id, min(width - 80, 320)),
                  const Spacer(),
                  Text(item.title, maxLines: 2, textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 16),
                  GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (d) => seek(d.globalPosition.dx),
                      onHorizontalDragUpdate: (d) => seek(d.globalPosition.dx),
                      child: CustomPaint(
                          size: const Size(double.infinity, 44),
                          painter: Wavy(at, player.playing ? (s.data?.inMilliseconds ?? 0) / 120 : null))),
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
                          trailing: playButton(),
                          onTap: openPlayer)),
                Container(
                    decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(30)),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                      for (final (i, icon) in [Icons.home_rounded, Icons.library_music_rounded, Icons.search_rounded].indexed)
                        IconButton(
                            iconSize: 28,
                            color: tab == i ? Colors.white : soft,
                            onPressed: () {
                              query = '';
                              setState(() => tab = i);
                            },
                            icon: Icon(icon))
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
      path.lineTo(v, mid + (phase == null ? 0 : 4 * sin((v - phase!) / 5)));
    }
    c.drawPath(path, line);
    c.drawLine(Offset(x, mid - 10), Offset(x, mid + 10), line);
    c.drawLine(Offset(min(x + 8, s.width), mid), Offset(s.width, mid), line..color = pill);
  }

  @override
  bool shouldRepaint(Wavy old) => true;
}
