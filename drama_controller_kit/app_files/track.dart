/// One audio track in the playlist.
class Track {
  final String id; // unique, never changes
  String path; // full path of the audio file on this device
  String name; // display name shown in the app
  String? oledName; // optional short name for the OLED (max 10 chars)

  Track({
    required this.id,
    required this.path,
    required this.name,
    this.oledName,
  });

  static const int oledMaxChars = 10;

  /// Short name sent to the ESP32 OLED. Uses oledName if set, otherwise the
  /// first 10 characters of the display name.
  String get shortName {
    final custom = (oledName ?? '').trim();
    final base = custom.isNotEmpty ? custom : name.trim();
    return base.length <= oledMaxChars ? base : base.substring(0, oledMaxChars);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'name': name,
        'oledName': oledName,
      };

  factory Track.fromJson(Map<String, dynamic> j) => Track(
        id: j['id'] as String,
        path: j['path'] as String,
        name: j['name'] as String,
        oledName: j['oledName'] as String?,
      );
}
