import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';

const exts = ['mp3', 'm4a', 'aac', 'wav', 'flac'];
const accent = Color(0xFF3DD6C6);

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
          seedColor: accent, brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xFF0E1B2A),
    ),
    home: const Home(),
  ));
}

String nameOf(File f) {
  final n = f.uri.pathSegments.last;
  final dot = n.lastIndexOf('.');
  return dot > 0 ? n.substring(0, dot) : n;
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final player = AudioPlayer();
  late Directory dir;
  List<File> songs = [];
  Set<String> favs = {};
  List<File> queue = [];
  String query = '';
  bool onlyFavs = false;
  bool ready = false;

  File get favFile => File('${dir.path}/favorites.txt');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    player.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed && ready) scan();
  }

  Future<void> load() async {
    dir = await getApplicationDocumentsDirectory();
    if (await favFile.exists()) {
      favs = (await favFile.readAsLines()).toSet();
    }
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
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: exts);
    if (res == null) return;
    for (final p in res.paths.whereType<String>()) {
      final name = p.split('/').last;
      final target = File('${dir.path}/$name');
      if (!await target.exists()) await File(p).copy(target.path);
    }
    await scan();
  }

  Future<void> play(List<File> list, int i) async {
    queue = List.of(list);
    try {
      await player.setAudioSource(
        ConcatenatingAudioSource(children: [
          for (final f in queue)
            AudioSource.uri(f.uri,
                tag: MediaItem(id: f.path, title: nameOf(f))),
        ]),
        initialIndex: i,
      );
      player.play();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Не удалось открыть файл. Добавьте его заново.')));
    }
  }

  Future<void> toggleFav(File f) async {
    final key = f.uri.pathSegments.last;
    setState(() => favs.contains(key) ? favs.remove(key) : favs.add(key));
    await favFile.writeAsString(favs.join('\n'));
  }

  @override
  Widget build(BuildContext context) {
    final shown = songs
        .where((f) =>
            (!onlyFavs || favs.contains(f.uri.pathSegments.last)) &&
            nameOf(f).toLowerCase().contains(query.toLowerCase()))
        .toList();
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Волна',
            style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
              tooltip: 'Добавить песни',
              onPressed: ready ? addFiles : null,
              icon: const Icon(Icons.add, size: 30)),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            onChanged: (v) => setState(() => query = v),
            decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search), hintText: 'Найти песню'),
          ),
        ),
        Expanded(
          child: shown.isEmpty
              ? const Center(child: Text('Нажмите +, чтобы добавить песни'))
              : StreamBuilder<SequenceState?>(
                  stream: player.sequenceStateStream,
                  builder: (_, snap) {
                    final now =
                        (snap.data?.currentSource?.tag as MediaItem?)?.id;
                    return ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final f = shown[i];
                        final fav = favs.contains(f.uri.pathSegments.last);
                        return ListTile(
                          selected: f.path == now,
                          selectedColor: accent,
                          leading: const Icon(Icons.music_note),
                          title: Text(nameOf(f), maxLines: 2),
                          onTap: () => play(shown, i),
                          trailing: IconButton(
                            tooltip: 'Избранное',
                            onPressed: () => toggleFav(f),
                            icon: Icon(
                                fav ? Icons.favorite : Icons.favorite_border),
                          ),
                        );
                      },
                    );
                  }),
        ),
        MiniPlayer(player),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: onlyFavs ? 1 : 0,
        onDestinationSelected: (i) => setState(() => onlyFavs = i == 1),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.library_music), label: 'Все песни'),
          NavigationDestination(
              icon: Icon(Icons.favorite), label: 'Избранное'),
        ],
      ),
    );
  }
}

class MiniPlayer extends StatelessWidget {
  const MiniPlayer(this.player, {super.key});
  final AudioPlayer player;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<SequenceState?>(
      stream: player.sequenceStateStream,
      builder: (_, snap) {
        final item = snap.data?.currentSource?.tag as MediaItem?;
        if (item == null) return const SizedBox();
        return Material(
          color: const Color(0xFF17293D),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            StreamBuilder<Duration>(
              stream: player.positionStream,
              builder: (_, p) {
                final total = player.duration?.inMilliseconds ?? 0;
                final pos = p.data?.inMilliseconds ?? 0;
                return Slider(
                  max: total > 0 ? total.toDouble() : 1,
                  value: total > 0 ? pos.clamp(0, total).toDouble() : 0,
                  onChanged: (v) =>
                      player.seek(Duration(milliseconds: v.round())),
                );
              },
            ),
            Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(
                  onPressed: player.seekToPrevious,
                  icon: const Icon(Icons.skip_previous)),
              StreamBuilder<bool>(
                stream: player.playingStream,
                builder: (_, s) => IconButton.filled(
                  onPressed: s.data == true ? player.pause : player.play,
                  icon: Icon(
                      s.data == true ? Icons.pause : Icons.play_arrow),
                ),
              ),
              IconButton(
                  onPressed: player.seekToNext,
                  icon: const Icon(Icons.skip_next)),
            ]),
          ]),
        );
      },
    );
  }
}
