import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'track.dart';

class PlaylistData {
  final List<Track> tracks;
  final int selected;
  PlaylistData(this.tracks, this.selected);
}

/// Saves and loads the playlist (order, names, selected track) so it is
/// still there the next time the app is opened.
class PlaylistStore {
  static const _kTracks = 'playlist_v1';
  static const _kSelected = 'selected_v1';

  Future<PlaylistData> load() async {
    final prefs = await SharedPreferences.getInstance();
    var list = <Track>[];
    final raw = prefs.getString(_kTracks);
    if (raw != null) {
      try {
        list = (jsonDecode(raw) as List)
            .map((e) => Track.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {
        list = <Track>[]; // damaged data: start with an empty playlist
      }
    }
    return PlaylistData(list, prefs.getInt(_kSelected) ?? 0);
  }

  Future<void> save(List<Track> tracks, int selected) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kTracks, jsonEncode(tracks.map((t) => t.toJson()).toList()));
    await prefs.setInt(_kSelected, selected);
  }
}
