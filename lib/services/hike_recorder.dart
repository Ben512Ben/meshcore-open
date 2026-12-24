import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import '../connector/meshcore_connector.dart';

class Ping {
  Ping(this.at, this.snr);
  final LatLng at;
  final double? snr; // null = nothing answered
}

/// Records a track (and optional coverage pings). Outlives the screen.
class HikeRecorder extends ChangeNotifier {
  HikeRecorder._();
  static final instance = HikeRecorder._();

  final points = <LatLng>[];
  final pings = <Ping>[];
  final history = <Ping>[]; // pings from every saved hike or drive
  double distance = 0, climb = 0, speed = 0;
  DateTime? started;
  Duration elapsed = Duration.zero;
  bool recording = false, wardrive = false;
  double pingEvery = 200;
  String? error;
  File? file;

  StreamSubscription<Position>? _sub;
  Future<void> _writes = Future.value();
  double? _altRef;
  LatLng? _lastPing;
  DateTime? _lastPingTime;
  bool _busy = false, _starting = false;

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    return Directory('${base.path}/hikes').create(recursive: true);
  }

  void _reset() {
    points.clear();
    pings.clear();
    distance = climb = speed = 0;
    elapsed = Duration.zero;
    started = null;
    _altRef = null;
    _lastPing = null;
    error = null;
  }

  Future<void> start(MeshCoreConnector connector) async {
    if (recording || _starting) return;
    _starting = true;
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.denied ||
          p == LocationPermission.deniedForever ||
          !await Geolocator.isLocationServiceEnabled()) {
        error = 'Turn on location and allow access for this app.';
        return;
      }
      _reset();
      started = DateTime.now();
      final name = started!.toIso8601String().replaceAll(':', '-');
      file = File('${(await _dir()).path}/$name.jsonl');
      _sub =
          Geolocator.getPositionStream(
            locationSettings: AndroidSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 5,
              foregroundNotificationConfig: const ForegroundNotificationConfig(
                notificationTitle: 'Recording track',
                notificationText: 'MeshCore is recording your route',
                enableWakeLock: true,
              ),
            ),
          ).listen(
            (pos) => _onPosition(pos, connector),
            onError: (Object e) {
              error = 'GPS error: $e';
              notifyListeners();
            },
          );
      recording = true;
    } catch (e) {
      error = 'Could not start: $e';
    } finally {
      _starting = false;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    recording = false;
    speed = 0;
    if (started != null) elapsed = DateTime.now().difference(started!);
    notifyListeners();
  }

  void setWardrive(bool value) {
    wardrive = value;
    notifyListeners();
  }

  void setPingEvery(double metres) {
    pingEvery = metres;
    notifyListeners();
  }

  void _save(Map<String, Object?> row) {
    final target = file!;
    _writes = _writes
        .then((_) async {
          await target.writeAsString(
            '${jsonEncode(row)}\n',
            mode: FileMode.append,
            flush: true,
          );
        })
        .catchError((Object e) {
          error = 'Save failed: $e';
        });
  }

  void _onPosition(Position pos, MeshCoreConnector connector) {
    if (pos.accuracy > 30) return; // poor fix
    final here = LatLng(pos.latitude, pos.longitude);
    if (points.isNotEmpty) {
      distance += const Distance().as(LengthUnit.Meter, points.last, here);
    }
    points.add(here);
    speed = pos.speed;
    // Ignore altitude noise under 8 m.
    _altRef ??= pos.altitude;
    final rise = pos.altitude - _altRef!;
    if (rise.abs() >= 8) {
      if (rise > 0) climb += rise;
      _altRef = pos.altitude;
    }
    _save({
      'lat': pos.latitude,
      'lon': pos.longitude,
      'ele': pos.altitude,
      'time': pos.timestamp.toUtc().toIso8601String(),
    });
    notifyListeners();
    if (wardrive) unawaited(_ping(here, connector));
  }

  Future<void> _ping(LatLng here, MeshCoreConnector connector) async {
    if (_busy || !connector.isConnected || !connector.supportsNodeDiscover) {
      return;
    }
    if (_lastPing != null &&
        const Distance().as(LengthUnit.Meter, _lastPing!, here) < pingEvery) {
      return;
    }
    // Repeaters limit how often they answer discovery requests.
    if (_lastPingTime != null &&
        DateTime.now().difference(_lastPingTime!).inSeconds < 30) {
      return;
    }
    _busy = true;
    _lastPing = here;
    _lastPingTime = DateTime.now();
    final session = file;
    try {
      final replies = await connector.discoverNearbyNodes().toList();
      // A dropped radio is not a dead zone.
      if (file != session || !connector.isConnected) return;
      final snr = replies.isEmpty
          ? null
          : replies.map((r) => r.snr).reduce((a, b) => a > b ? a : b);
      pings.add(Ping(here, snr));
      history.add(pings.last);
      _save({'ping': true, 'lat': here.latitude, 'lon': here.longitude, 'snr': snr});
      notifyListeners();
    } catch (e) {
      error = 'Ping failed: $e';
      notifyListeners();
    } finally {
      _busy = false;
    }
  }

  Future<List<File>> saved() async {
    final files = (await _dir()).listSync().whereType<File>().toList();
    return files..sort((a, b) => b.path.compareTo(a.path));
  }

  Future<List<Map<String, dynamic>>> _rows(File source) async {
    final rows = <Map<String, dynamic>>[];
    for (final line in await source.readAsLines()) {
      try {
        rows.add(jsonDecode(line) as Map<String, dynamic>);
      } catch (_) {} // half-written last line after a crash
    }
    return rows;
  }

  Future<void> loadHistory() async {
    await _writes;
    final all = <Ping>[];
    for (final source in await saved()) {
      try {
        for (final r in await _rows(source)) {
          if (r['ping'] != true) continue;
          all.add(
            Ping(
              LatLng((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble()),
              (r['snr'] as num?)?.toDouble(),
            ),
          );
        }
      } catch (e) {
        error = 'Could not read a saved hike: $e';
      }
    }
    history
      ..clear()
      ..addAll(all);
    notifyListeners();
  }

  Future<void> open(File source) async {
    if (recording) return;
    final rows = await _rows(source);
    _reset();
    file = source;
    for (final r in rows) {
      final at = LatLng((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble());
      if (r['ping'] == true) {
        pings.add(Ping(at, (r['snr'] as num?)?.toDouble()));
      } else {
        if (points.isNotEmpty) {
          distance += const Distance().as(LengthUnit.Meter, points.last, at);
        }
        points.add(at);
      }
    }
    notifyListeners();
  }

  Future<File?> exportGpx() async {
    if (file == null || points.isEmpty) return null;
    await _writes;
    final track = (await _rows(file!))
        .where((r) => r['ping'] != true)
        .map(
          (r) =>
              '<trkpt lat="${r['lat']}" lon="${r['lon']}">'
              '<ele>${r['ele']}</ele><time>${r['time']}</time></trkpt>',
        )
        .join('\n');
    final temp = await getTemporaryDirectory();
    final name = file!.uri.pathSegments.last.replaceAll('.jsonl', '.gpx');
    return File('${temp.path}/$name').writeAsString(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<gpx version="1.1" creator="MeshCore Open" '
      'xmlns="http://www.topografix.com/GPX/1/1">\n'
      '<trk><trkseg>\n$track\n</trkseg></trk></gpx>\n',
    );
  }
}
