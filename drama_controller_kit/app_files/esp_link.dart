import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:universal_ble/universal_ble.dart';

import 'player_controller.dart';

enum LinkState { disconnected, searching, connecting, connected }

/// Bluetooth Low Energy link to the ESP32-C3 "TrackCtl".
///
/// BLE protocol (all text is plain ASCII):
///   Service  d7a40001-5b3e-4c1a-9a5e-0d4a7c1f0001
///   Command  d7a40002-...  ESP32 -> app, NOTIFY:  "PLAY" | "NEXT" | "PREV"
///   Display  d7a40003-...  app -> ESP32, WRITE:   "<P|S>|<number>|<total>|<short name>"
///                          P = playing, S = stopped, e.g. "S|3|7|Fight"
class EspLink extends ChangeNotifier {
  static const String deviceName = 'TrackCtl';
  static const String serviceUuid = 'd7a40001-5b3e-4c1a-9a5e-0d4a7c1f0001';
  static const String commandUuid = 'd7a40002-5b3e-4c1a-9a5e-0d4a7c1f0001';
  static const String displayUuid = 'd7a40003-5b3e-4c1a-9a5e-0d4a7c1f0001';

  final PlayerController player;

  LinkState state = LinkState.disconnected;
  String info = 'ESP32: not connected';
  bool bluetoothOn = true;

  bool get wantsConnection => _wantConnected;

  BleDevice? _device;
  BleCharacteristic? _displayChar;
  StreamSubscription? _connSub;
  StreamSubscription? _cmdSub;
  StreamSubscription? _availSub;
  Timer? _retryTimer;

  bool _wantConnected = false;
  bool _busy = false;
  DateTime _connectedAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _lastCmd = '';
  DateTime _lastCmdAt = DateTime.fromMillisecondsSinceEpoch(0);

  String? _pending;
  String _lastQueued = '';
  bool _writing = false;

  EspLink(this.player) {
    player.addListener(_onPlayerChanged);
    try {
      UniversalBle.getBluetoothAvailabilityState().then((s) {
        bluetoothOn = s == AvailabilityState.poweredOn;
        notifyListeners();
      }).catchError((_) {});
      _availSub = UniversalBle.availabilityStream.listen((s) {
        bluetoothOn = s == AvailabilityState.poweredOn;
        notifyListeners();
      });
    } catch (_) {}
  }

  void _setState(LinkState s, String text) {
    state = s;
    info = text;
    notifyListeners();
  }

  // ---------------- connect / disconnect ----------------

  Future<void> connect() async {
    _wantConnected = true;
    _retryTimer?.cancel();
    notifyListeners();
    await _attempt();
  }

  Future<void> disconnect() async {
    _wantConnected = false;
    _retryTimer?.cancel();
    final d = _device;
    _cleanup();
    _setState(LinkState.disconnected, 'ESP32: not connected');
    try {
      await UniversalBle.stopScan();
    } catch (_) {}
    try {
      await d?.disconnect();
    } catch (_) {}
  }

  Future<void> _attempt() async {
    if (_busy || state == LinkState.connected) return;
    _busy = true;
    StreamSubscription<BleDevice>? scanSub;
    try {
      final avail = await UniversalBle.getBluetoothAvailabilityState();
      bluetoothOn = avail == AvailabilityState.poweredOn;
      if (!bluetoothOn) {
        _setState(LinkState.disconnected, 'Bluetooth is turned off');
        _scheduleRetry();
        return;
      }

      _setState(LinkState.searching, 'Searching for $deviceName...');
      final found = Completer<BleDevice>();
      scanSub = UniversalBle.scanStream.listen((d) {
        final n = d.name ?? '';
        final hasService =
            d.services.any((s) => BleUuidParser.compare(s, serviceUuid));
        if ((n.startsWith(deviceName) || hasService) && !found.isCompleted) {
          found.complete(d);
        }
      });
      await UniversalBle.startScan(
        scanFilter: ScanFilter(
          withServices: [serviceUuid],
          withNamePrefix: [deviceName],
        ),
        // The ESP32 uses classic (legacy) BLE advertising.
        platformConfig: PlatformConfig(android: AndroidOptions(legacy: true)),
      );

      BleDevice? dev;
      try {
        dev = await found.future.timeout(const Duration(seconds: 12));
      } on TimeoutException {
        dev = null;
      }
      await scanSub.cancel();
      scanSub = null;
      try {
        await UniversalBle.stopScan();
      } catch (_) {}

      if (!_wantConnected) {
        _setState(LinkState.disconnected, 'ESP32: not connected');
        return;
      }
      if (dev == null) {
        _setState(LinkState.disconnected, '$deviceName not found');
        _scheduleRetry();
        return;
      }

      _setState(LinkState.connecting, 'Connecting...');
      await dev.connect();
      _device = dev;
      _connSub = dev.connectionStream.listen((isConnected) {
        if (!isConnected) _onLinkLost();
      });

      await dev.discoverServices();
      final cmd = await dev.getCharacteristic(serviceUuid, commandUuid);
      _displayChar = await dev.getCharacteristic(serviceUuid, displayUuid);
      _cmdSub = cmd.onValueReceived.listen(_onBytes);
      await cmd.notifications.subscribe();

      _connectedAt = DateTime.now();
      _setState(LinkState.connected, 'ESP32: connected');
      _syncNow(); // show the current track and status on the OLED
    } catch (e) {
      final d = _device;
      _cleanup();
      try {
        await d?.disconnect();
      } catch (_) {}
      _setState(LinkState.disconnected, 'Connection failed, retrying...');
      _scheduleRetry();
    } finally {
      await scanSub?.cancel();
      _busy = false;
    }
  }

  void _onLinkLost() {
    if (state == LinkState.disconnected) return;
    _cleanup();
    _setState(LinkState.disconnected, 'ESP32 connection lost');
    _scheduleRetry();
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    if (!_wantConnected) return;
    _retryTimer = Timer(const Duration(seconds: 4), () {
      if (_wantConnected) _attempt();
    });
  }

  void _cleanup() {
    _connSub?.cancel();
    _cmdSub?.cancel();
    _connSub = null;
    _cmdSub = null;
    _device = null;
    _displayChar = null;
    _pending = null;
    _lastQueued = '';
  }

  // ---------------- ESP32 -> app (button commands) ----------------

  void _onBytes(Uint8List v) {
    final cmd = utf8.decode(v, allowMalformed: true).trim().toUpperCase();
    final now = DateTime.now();

    // Safety 1: ignore anything in the first 1.5 s after connecting, so a
    // reconnect can never start a track by itself.
    if (now.difference(_connectedAt) < const Duration(milliseconds: 1500)) {
      return;
    }
    // Safety 2: ignore a repeated identical command within 300 ms.
    if (cmd == _lastCmd &&
        now.difference(_lastCmdAt) < const Duration(milliseconds: 300)) {
      return;
    }
    _lastCmd = cmd;
    _lastCmdAt = now;

    switch (cmd) {
      case 'PLAY':
        player.play();
        break;
      case 'NEXT':
        player.next();
        break;
      case 'PREV':
        player.previous();
        break;
      default:
        break;
    }
  }

  // ---------------- app -> ESP32 (display text) ----------------

  void _onPlayerChanged() {
    if (state != LinkState.connected) return;
    final m = player.oledMessage;
    if (m == _lastQueued) return;
    _lastQueued = m;
    _pending = m;
    _pump();
  }

  void _syncNow() {
    _lastQueued = player.oledMessage;
    _pending = _lastQueued;
    _pump();
  }

  Future<void> _pump() async {
    if (_writing) return;
    _writing = true;
    try {
      while (_pending != null &&
          state == LinkState.connected &&
          _displayChar != null) {
        final text = _pending!;
        _pending = null;
        await _displayChar!.write(Uint8List.fromList(utf8.encode(text)));
      }
    } catch (_) {
      // A failed write usually means the link dropped; _onLinkLost handles it.
    } finally {
      _writing = false;
    }
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    player.removeListener(_onPlayerChanged);
    _availSub?.cancel();
    _connSub?.cancel();
    _cmdSub?.cancel();
    super.dispose();
  }
}
