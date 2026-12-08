import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'playlist_store.dart';
import 'track.dart';

enum PlayStatus { stopped, playing }

/// All playback rules live here. The screen and the ESP32 Bluetooth link
/// both just call play() / next() / previous() / stop().
class PlayerController extends ChangeNotifier {
  final PlaylistStore _store = PlaylistStore();
  final AudioPlayer _player = AudioPlayer();

  final List<Track> tracks = [];
  final Set<String> missingIds = {};
  int selectedIndex = 0;
  PlayStatus status = PlayStatus.stopped;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  String? message;
  bool importing = false;

  // Incremented on every stop / next / previous. A play() that is still
  // starting up checks it, so a late start can never override a stop.
  int _gen = 0;
  int _idCounter = 0;

  Track? get selectedTrack =>
      tracks.isEmpty ? null : tracks[selectedIndex.clamp(0, tracks.length - 1)];

  bool get isPlaying => status == PlayStatus.playing;

  /// Text sent to the ESP32 OLED: "<P|S>|<number>|<total>|<short name>"
  /// P = playing, S = stopped. Always 20 characters or fewer.
  String get oledMessage {
    final t = selectedTrack;
    if (t == null) return 'S|0|0|';
    final s = isPlaying ? 'P' : 'S';
    return '$s|${selectedIndex + 1}|${tracks.length}|${_ascii(t.shortName)}';
  }

  static String _ascii(String s) {
    final b = StringBuffer();
    for (final r in s.runes) {
      // The OLED font only has plain ASCII. "|" is our separator.
      b.write((r >= 32 && r < 127 && r != 124) ? String.fromCharCode(r) : '?');
    }
    return b.toString();
  }

  Future<void> init() async {
    final data = await _store.load();
    tracks.addAll(data.tracks);
    selectedIndex =
        tracks.isEmpty ? 0 : data.selected.clamp(0, tracks.length - 1);

    await _player.setReleaseMode(ReleaseMode.stop);

    _player.onPositionChanged.listen((p) {
      if (isPlaying) {
        position = p;
        notifyListeners();
      }
    });
    _player.onDurationChanged.listen((d) {
      duration = d;
      notifyListeners();
    });

    // Track finished naturally: select the next one, but DO NOT play it.
    _player.onPlayerComplete.listen((_) {
      if (!isPlaying) return;
      status = PlayStatus.stopped;
      position = Duration.zero;
      if (tracks.isNotEmpty) {
        selectedIndex = (selectedIndex + 1) % tracks.length;
      }
      _save();
      notifyListeners();
    });

    await refreshMissing();
    notifyListeners();
  }

  Future<void> refreshMissing() async {
    missingIds.clear();
    for (final t in tracks) {
      if (!await File(t.path).exists()) missingIds.add(t.id);
    }
    notifyListeners();
  }

  // ---------------- playback ----------------

  Future<void> play() async {
    if (tracks.isEmpty) return;
    if (isPlaying) return; // ignore a second PLAY press: no double playback
    final t = selectedTrack!;

    if (!await File(t.path).exists()) {
      missingIds.add(t.id);
      message = 'File missing: "${t.name}". Nothing was played.';
      notifyListeners();
      return;
    }
    missingIds.remove(t.id);
    message = null;

    status = PlayStatus.playing; // set first so a quick second press is ignored
    position = Duration.zero;
    duration = Duration.zero;
    final myGen = ++_gen;
    notifyListeners();

    try {
      await _player.stop(); // make sure nothing else is sounding
      if (myGen != _gen) return;
      await _player.play(DeviceFileSource(t.path));
      if (myGen != _gen) {
        // A STOP/NEXT/PREVIOUS arrived while starting: obey it.
        await _player.stop();
      }
    } catch (e) {
      if (myGen == _gen) {
        status = PlayStatus.stopped;
        message = 'Could not play "${t.name}": $e';
        notifyListeners();
      }
    }
  }

  Future<void> stop() async {
    await _halt();
    notifyListeners();
  }

  Future<void> next() async {
    if (tracks.isNotEmpty && selectedIndex < tracks.length - 1) selectedIndex++;
    // At the last track NEXT stays on it (the app never jumps around by itself).
    message = null;
    _save();
    await _halt();
    notifyListeners();
  }

  Future<void> previous() async {
    if (tracks.isNotEmpty && selectedIndex > 0) selectedIndex--;
    message = null;
    _save();
    await _halt();
    notifyListeners();
  }

  Future<void> _halt() async {
    _gen++;
    status = PlayStatus.stopped;
    position = Duration.zero;
    try {
      await _player.stop();
    } catch (_) {}
  }

  /// Tapping a track selects it. Ignored while playing so a stray tap
  /// cannot interrupt the show.
  void select(int index) {
    if (isPlaying) return;
    if (index < 0 || index >= tracks.length) return;
    selectedIndex = index;
    message = null;
    _save();
    notifyListeners();
  }

  // ---------------- playlist editing ----------------

  /// Copies every chosen file into the app's own folder, so the playlist
  /// keeps working even if the original files are moved or deleted
  /// (and on Android, where picked files are only temporary).
  Future<void> addFiles(List<String> paths) async {
    if (importing || paths.isEmpty) return;
    importing = true;
    message = null;
    notifyListeners();

    var failed = 0;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}tracks');
      await dir.create(recursive: true);
      final wasEmpty = tracks.isEmpty;

      for (final src in paths) {
        try {
          final id = '${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}';
          final file = src.split(RegExp(r'[\\/]')).last;
          final dest = '${dir.path}${Platform.pathSeparator}${id}_$file';
          await File(src).copy(dest);
          final dot = file.lastIndexOf('.');
          tracks.add(Track(
            id: id,
            path: dest,
            name: dot > 0 ? file.substring(0, dot) : file,
          ));
          notifyListeners();
        } catch (_) {
          failed++;
        }
      }
      if (wasEmpty && tracks.isNotEmpty) selectedIndex = 0;
    } catch (e) {
      message = 'Import failed: $e';
    }
    importing = false;
    if (failed > 0) message = '$failed file(s) could not be imported.';
    await _save();
    notifyListeners();
  }

  Future<void> remove(int index) async {
    if (index < 0 || index >= tracks.length) return;
    final removingSelected = index == selectedIndex;
    if (removingSelected && isPlaying) await _halt();
    final t = tracks[index];
    tracks.removeAt(index);
    missingIds.remove(t.id);
    if (tracks.isEmpty) {
      selectedIndex = 0;
    } else if (index < selectedIndex) {
      selectedIndex--;
    } else if (selectedIndex >= tracks.length) {
      selectedIndex = tracks.length - 1;
    }
    // Delete our own private copy of the audio (never the original file).
    try {
      final name = t.path.split(RegExp(r'[\\/]')).last;
      if (name.startsWith('${t.id}_')) await File(t.path).delete();
    } catch (_) {}
    await _save();
    notifyListeners();
  }

  Future<void> rename(int index, String name, String oledName) async {
    final t = tracks[index];
    if (name.trim().isNotEmpty) t.name = name.trim();
    final o = oledName.trim();
    t.oledName = o.isEmpty
        ? null
        : (o.length > Track.oledMaxChars ? o.substring(0, Track.oledMaxChars) : o);
    await _save();
    notifyListeners();
  }

  /// The selected track stays selected even when the list is re-ordered.
  Future<void> reorder(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    final selId = selectedTrack?.id;
    final t = tracks.removeAt(oldIndex);
    tracks.insert(newIndex, t);
    if (selId != null) {
      selectedIndex = tracks.indexWhere((x) => x.id == selId);
    }
    await _save();
    notifyListeners();
  }

  Future<void> _save() => _store.save(tracks, selectedIndex);

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }
}
