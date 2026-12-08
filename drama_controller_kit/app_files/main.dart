import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'esp_link.dart';
import 'player_controller.dart';
import 'track.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = PlayerController();
  await controller.init();
  final link = EspLink(controller);
  runApp(DramaApp(controller: controller, link: link));
}

class DramaApp extends StatelessWidget {
  final PlayerController controller;
  final EspLink link;
  const DramaApp({super.key, required this.controller, required this.link});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Drama Sound Controller',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: Colors.deepOrange,
        useMaterial3: true,
      ),
      home: HomePage(c: controller, link: link),
    );
  }
}

class HomePage extends StatelessWidget {
  final PlayerController c;
  final EspLink link;
  const HomePage({super.key, required this.c, required this.link});

  Future<void> _addTracks(BuildContext context) async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'],
    );
    if (files.isEmpty) return;
    final paths = files.map((f) => f.path).whereType<String>().toList();
    await c.addFiles(paths);
  }

  Future<void> _rename(BuildContext context, int index) async {
    final t = c.tracks[index];
    final nameCtl = TextEditingController(text: t.name);
    final oledCtl = TextEditingController(text: t.oledName ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename track'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtl,
              decoration: const InputDecoration(labelText: 'Display name'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: oledCtl,
              maxLength: Track.oledMaxChars,
              decoration: const InputDecoration(
                labelText: 'OLED short name (max 10 characters)',
                helperText: 'Empty = first 10 letters of the name',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) await c.rename(index, nameCtl.text, oledCtl.text);
  }

  Future<void> _delete(BuildContext context, int index) async {
    final t = c.tracks[index];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete track?'),
        content: Text('Remove "${t.name}" from the playlist?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true) await c.remove(index);
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, link]),
      builder: (context, _) {
        final wide = MediaQuery.of(context).size.width > 800;
        final playlist = _playlistPanel(context);
        final controls = _controlPanel(context);
        return Scaffold(
          appBar: AppBar(title: const Text('Drama Sound Controller')),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: wide
                  ? Row(children: [
                      Expanded(flex: 5, child: playlist),
                      const SizedBox(width: 12),
                      Expanded(flex: 4, child: controls),
                    ])
                  : Column(children: [
                      Expanded(flex: 5, child: playlist),
                      const SizedBox(height: 12),
                      Expanded(flex: 6, child: controls),
                    ]),
            ),
          ),
        );
      },
    );
  }

  Widget _playlistPanel(BuildContext context) {
    return Card(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                const Text('PLAYLIST',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const Spacer(),
                FilledButton.icon(
                  onPressed: c.importing ? null : () => _addTracks(context),
                  icon: const Icon(Icons.add),
                  label: Text(c.importing ? 'Importing...' : 'Add tracks'),
                ),
              ],
            ),
          ),
          if (c.importing) const LinearProgressIndicator(),
          const Divider(height: 1),
          Expanded(
            child: c.tracks.isEmpty
                ? const Center(child: Text('No tracks yet. Press "Add tracks".'))
                : ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    itemCount: c.tracks.length,
                    onReorder: (o, n) => c.reorder(o, n),
                    itemBuilder: (context, i) {
                      final t = c.tracks[i];
                      final selected = i == c.selectedIndex;
                      final missing = c.missingIds.contains(t.id);
                      return Container(
                        key: ValueKey(t.id),
                        color: selected
                            ? Colors.deepOrange.shade900
                            : Colors.transparent,
                        child: ListTile(
                          onTap: () => c.select(i),
                          leading: CircleAvatar(
                            backgroundColor: selected
                                ? Colors.deepOrange
                                : Colors.grey.shade800,
                            child: Text('${i + 1}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white)),
                          ),
                          title: Text(t.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              missing ? 'FILE MISSING' : 'OLED: ${t.shortName}',
                              style: TextStyle(
                                  color: missing ? Colors.redAccent : null)),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (missing)
                                const Icon(Icons.warning,
                                    color: Colors.redAccent),
                              IconButton(
                                tooltip: 'Rename',
                                icon: const Icon(Icons.edit),
                                onPressed: () => _rename(context, i),
                              ),
                              IconButton(
                                tooltip: 'Delete',
                                icon: const Icon(Icons.delete),
                                onPressed: () => _delete(context, i),
                              ),
                              ReorderableDragStartListener(
                                index: i,
                                child: const Padding(
                                  padding: EdgeInsets.all(8),
                                  child: Icon(Icons.drag_handle),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _controlPanel(BuildContext context) {
    final t = c.selectedTrack;
    final playing = c.isPlaying;
    final progress = (c.duration.inMilliseconds > 0)
        ? (c.position.inMilliseconds / c.duration.inMilliseconds)
            .clamp(0.0, 1.0)
        : 0.0;

    final linkConnected = link.state == LinkState.connected;
    final linkBusy = link.state == LinkState.searching ||
        link.state == LinkState.connecting;
    final showDisconnect = linkConnected || linkBusy || link.wantsConnection;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t == null
                    ? 'No track'
                    : 'TRACK ${c.selectedIndex + 1} OF ${c.tracks.length}',
                style: const TextStyle(fontSize: 14, color: Colors.grey),
              ),
              const SizedBox(height: 4),
              Text(
                t?.name ?? '-',
                style:
                    const TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: playing ? Colors.green.shade800 : Colors.grey.shade800,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  playing ? 'PLAYING' : 'STOPPED',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 2),
                ),
              ),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress, minHeight: 10),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [Text(_fmt(c.position)), Text(_fmt(c.duration))],
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 90,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: Colors.green.shade700),
                  onPressed: t == null ? null : c.play,
                  icon: const Icon(Icons.play_arrow, size: 44),
                  label: const Text('PLAY',
                      style:
                          TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 64,
                      child: OutlinedButton.icon(
                        onPressed: t == null ? null : c.previous,
                        icon: const Icon(Icons.skip_previous),
                        label: const Text('PREVIOUS'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 64,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: Colors.red.shade800),
                        onPressed: t == null ? null : c.stop,
                        icon: const Icon(Icons.stop),
                        label: const Text('STOP'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 64,
                      child: OutlinedButton.icon(
                        onPressed: t == null ? null : c.next,
                        icon: const Icon(Icons.skip_next),
                        label: const Text('NEXT'),
                      ),
                    ),
                  ),
                ],
              ),
              if (c.message != null) ...[
                const SizedBox(height: 12),
                Text(c.message!,
                    style:
                        const TextStyle(color: Colors.redAccent, fontSize: 16)),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Chip(
                    avatar: Icon(
                      link.bluetoothOn
                          ? Icons.bluetooth
                          : Icons.bluetooth_disabled,
                      size: 18,
                      color: link.bluetoothOn
                          ? Colors.lightBlueAccent
                          : Colors.redAccent,
                    ),
                    label: Text(
                        link.bluetoothOn ? 'Bluetooth: ON' : 'Bluetooth: OFF'),
                  ),
                  Chip(
                    avatar: Icon(
                      Icons.memory,
                      size: 18,
                      color: linkConnected ? Colors.greenAccent : Colors.grey,
                    ),
                    label: Text(link.info),
                  ),
                  FilledButton.icon(
                    onPressed: showDisconnect ? link.disconnect : link.connect,
                    icon: Icon(showDisconnect
                        ? Icons.link_off
                        : Icons.bluetooth_searching),
                    label: Text(showDisconnect
                        ? 'Disconnect ESP32'
                        : 'Connect ESP32'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
