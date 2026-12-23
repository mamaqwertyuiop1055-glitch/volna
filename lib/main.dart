import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';

const exts = ['mp3', 'm4a', 'aac', 'wav', 'flac'];
const accent = Color(0xFFFF7AB6);
const bg = Color(0xFF120F24);
const panel = Color(0xFF221D40);

Future<void> main() async {
  await JustAudioBackground.init(
    androidNotificationChannelId: 'volna.audio',
    androidNotificationChannelName: 'Волна',
  );
  runApp(MaterialApp(
    title: 'Волна',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
              seedColor: accent, brightness: Brightness.dark)
          .copyWith(primary: accent, onPrimary: bg),
      scaffoldBackgroundColor: bg,
    ),
    home: const Home(),
  ));
}

String keyOf(File f) => f.uri.pathSegments.last;
String nameOf(File f) {
  final n = keyOf(f);
  final dot = n.lastIndexOf('.');
  return dot > 0 ? n.substring(0, dot) : n;
}

Color tone(String s, [double light = .55]) => HSLColor.fromAHSL(1,
        (s.codeUnits.fold(0, (a, b) => a * 31 + b) % 360).toDouble(), .65, light)
    .toColor();

class Cover extends StatelessWidget {
  const Cover(this.title, this.size, {super.key});
  final String title;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * .18),
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [tone(title, .68), tone('$title~', .32)]),
        ),
        child: Icon(Icons.graphic_eq, size: size * .5, color: Colors.white),
      );
}

AudioSource sourceOf(File f) => AudioSource.uri(f.uri,
    tag: MediaItem(id: f.path, title: nameOf(f)));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final player = AudioPlayer();
  ConcatenatingAudioSource? queue;
  late Directory dir;
  List<File> songs = [];
  List<String> favs = [];
  List<String> recent = [];
  String query = '';
  int tab = 0;
  bool ready = false;
  StreamSubscription? sub;

  File store(String n) => File('${dir.path}/$n.txt');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
    sub = player.sequenceStateStream.listen((s) {
      final item = s?.currentSource?.tag as MediaItem?;
      if (item == null || !ready) return;
      final k = item.id.split('/').last;
      if (recent.isNotEmpty && recent.first == k) return;
      setState(() {
        recent = [k, ...recent.where((e) => e != k)].take(30).toList();
      });
      store('recent').writeAsString(recent.join('\n'));
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    sub?.cancel();
    player.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed && ready) scan();
  }

  Future<List<String>> read(String n) async =>
      await store(n).exists() ? await store(n).readAsLines() : [];

  Future<void> load() async {
    dir = await getApplicationDocumentsDirectory();
    favs = await read('favorites');
    recent = await read('recent');
    ready = true;
    await scan();
  }

  Future<void> scan() async {
    final found = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => exts.contains(f.path.split('.').last.toLowerCase()))
        .toList()
      ..sort((a, b) => nameOf(a).compareTo(nameOf(b)));
    if (mounted) setState(() => songs = found);
  }

  Future<void> addFiles() async {
    final res = await FilePicker.platform.pickFiles(
        allowMultiple: true, type: FileType.custom, allowedExtensions: exts);
    if (res == null) return;
    for (final p in res.paths.whereType<String>()) {
      final target = File('${dir.path}/${p.split('/').last}');
      if (!await target.exists()) await File(p).copy(target.path);
    }
    await scan();
  }

  void say(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> play(List<File> list, int i, {bool mix = false}) async {
    final q = ConcatenatingAudioSource(children: list.map(sourceOf).toList());
    queue = q;
    try {
      await player.setAudioSource(q, initialIndex: i);
      await player.setShuffleModeEnabled(mix);
      if (mix) await player.shuffle();
      player.play();
    } catch (_) {
      if (mounted) say('Не удалось открыть файл. Добавьте его заново.');
    }
  }

  Future<void> playNext(File f) async {
    final q = queue;
    if (q == null) return play([f], 0);
    await player.setShuffleModeEnabled(false);
    await q.insert((player.currentIndex ?? -1) + 1, sourceOf(f));
    if (mounted) say('Сыграет следующей');
  }

  void toggleFav(File f) {
    final k = keyOf(f);
    setState(() => favs.contains(k) ? favs.remove(k) : favs.add(k));
    store('favorites').writeAsString(favs.join('\n'));
  }

  List<File> get shown {
    final byKey = {for (final f in songs) keyOf(f): f};
    final base = tab == 0
        ? songs
        : (tab == 1 ? favs : recent)
            .map((k) => byKey[k])
            .whereType<File>()
            .toList();
    return base
        .where((f) => nameOf(f).toLowerCase().contains(query.toLowerCase()))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final list = shown;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: bg,
        title: Text(['Волна', 'Избранное', 'Недавние'][tab],
            style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w900)),
        actions: [
          IconButton(
              tooltip: 'Перемешать',
              onPressed: list.isEmpty
                  ? null
                  : () => play(list,
                      DateTime.now().millisecondsSinceEpoch % list.length,
                      mix: true),
              icon: const Icon(Icons.shuffle)),
          IconButton(
              tooltip: 'Добавить песни',
              onPressed: ready ? addFiles : null,
              icon: const Icon(Icons.add_circle, color: accent, size: 32)),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            onChanged: (v) => setState(() => query = v),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Найти песню',
              filled: true,
              fillColor: panel,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(30),
                  borderSide: BorderSide.none),
            ),
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? const Center(child: Text('Здесь пока нет песен'))
              : ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final f = list[i];
                    final fav = favs.contains(keyOf(f));
                    return ListTile(
                      leading: Cover(nameOf(f), 52),
                      title: Text(nameOf(f),
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => play(list, i),
                      onLongPress: () => playNext(f),
                      trailing: IconButton(
                        onPressed: () => toggleFav(f),
                        icon: Icon(
                            fav ? Icons.favorite : Icons.favorite_border,
                            color: fav ? accent : null),
                      ),
                    );
                  }),
        ),
        StreamBuilder<SequenceState?>(
          stream: player.sequenceStateStream,
          builder: (_, snap) {
            final item = snap.data?.currentSource?.tag as MediaItem?;
            if (item == null) return const SizedBox();
            return Padding(
              padding: const EdgeInsets.all(8),
              child: Material(
                color: panel,
                borderRadius: BorderRadius.circular(20),
                child: ListTile(
                  leading: Cover(item.title, 46),
                  title: Text(item.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: PlayButton(player, 24),
                  onTap: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => NowPlaying(player))),
                ),
              ),
            );
          },
        ),
      ]),
      bottomNavigationBar: NavigationBar(
        backgroundColor: bg,
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.library_music), label: 'Все песни'),
          NavigationDestination(
              icon: Icon(Icons.favorite), label: 'Избранное'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Недавние'),
        ],
      ),
    );
  }
}

class PlayButton extends StatelessWidget {
  const PlayButton(this.player, this.size, {super.key});
  final AudioPlayer player;
  final double size;
  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
        stream: player.playingStream,
        initialData: player.playing,
        builder: (_, s) => IconButton.filled(
          iconSize: size,
          onPressed: s.data == true ? player.pause : player.play,
          icon: Icon(s.data == true ? Icons.pause : Icons.play_arrow),
        ),
      );
}

Timer? sleepTimer;

class NowPlaying extends StatelessWidget {
  const NowPlaying(this.player, {super.key});
  final AudioPlayer player;

  String time(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<SequenceState?>(
      stream: player.sequenceStateStream,
      initialData: player.sequenceState,
      builder: (_, snap) {
        final title =
            (snap.data?.currentSource?.tag as MediaItem?)?.title ?? '';
        return Container(
          decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [tone(title, .3), bg])),
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(backgroundColor: Colors.transparent, actions: [
              PopupMenuButton<int>(
                icon: const Icon(Icons.bedtime),
                tooltip: 'Таймер сна',
                onSelected: (m) {
                  sleepTimer?.cancel();
                  if (m > 0) {
                    sleepTimer = Timer(Duration(minutes: m), player.pause);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 15, child: Text('15 минут')),
                  PopupMenuItem(value: 30, child: Text('30 минут')),
                  PopupMenuItem(value: 60, child: Text('1 час')),
                  PopupMenuItem(value: 0, child: Text('Выключить таймер')),
                ],
              ),
            ]),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(children: [
                  Expanded(
                    child: LayoutBuilder(
                        builder: (_, c) => Center(
                            child: Cover(title, c.biggest.shortestSide))),
                  ),
                  const SizedBox(height: 24),
                  Text(title,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 24, fontWeight: FontWeight.w800)),
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (_, p) {
                      final total = player.duration ?? Duration.zero;
                      final pos = p.data ?? Duration.zero;
                      final max = total.inMilliseconds.toDouble();
                      return Column(children: [
                        Slider(
                          max: max > 0 ? max : 1,
                          value: pos.inMilliseconds
                              .toDouble()
                              .clamp(0, max > 0 ? max : 1),
                          onChanged: (v) => player
                              .seek(Duration(milliseconds: v.round())),
                        ),
                        Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [Text(time(pos)), Text(time(total))]),
                      ]);
                    },
                  ),
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        StreamBuilder<bool>(
                          stream: player.shuffleModeEnabledStream,
                          builder: (_, s) => IconButton(
                              onPressed: () => player
                                  .setShuffleModeEnabled(s.data != true),
                              icon: Icon(Icons.shuffle,
                                  color: s.data == true ? accent : null)),
                        ),
                        IconButton(
                            iconSize: 40,
                            onPressed: player.seekToPrevious,
                            icon: const Icon(Icons.skip_previous)),
                        PlayButton(player, 48),
                        IconButton(
                            iconSize: 40,
                            onPressed: player.seekToNext,
                            icon: const Icon(Icons.skip_next)),
                        StreamBuilder<LoopMode>(
                          stream: player.loopModeStream,
                          builder: (_, s) {
                            final m = s.data ?? LoopMode.off;
                            return IconButton(
                                onPressed: () => player.setLoopMode(
                                    LoopMode.values[(m.index + 1) % 3]),
                                icon: Icon(
                                    m == LoopMode.one
                                        ? Icons.repeat_one
                                        : Icons.repeat,
                                    color:
                                        m == LoopMode.off ? null : accent));
                          },
                        ),
                      ]),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}
