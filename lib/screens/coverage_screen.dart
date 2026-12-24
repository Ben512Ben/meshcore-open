import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import '../services/map_tile_cache_service.dart';

/// Predicted coverage from a pin: terrain line of sight only.
class CoverageScreen extends StatefulWidget {
  const CoverageScreen({super.key, required this.start});
  final LatLng start;

  @override
  State<CoverageScreen> createState() => _CoverageScreenState();
}

class _CoverageScreenState extends State<CoverageScreen> {
  static const colours = {
    'Blue': Color(0xFF0072B2),
    'Orange': Color(0xFFE69F00),
    'Yellow': Color(0xFFF0E442),
    'Purple': Color(0xFFCC79A7),
    'Black': Color(0xFF000000),
    'White': Color(0xFFFFFFFF),
  };
  static String colour = 'Blue'; // remembered while the app is running
  static double opacity = 0.45, height = 5, range = 5000;
  static bool topo = true;

  final map = MapController();
  late LatLng pin = widget.start;
  var areas = <List<LatLng>>[];
  String? message = 'Tap the map to drop a pin, then Calculate.';
  bool busy = false, ready = false;
  int job = 0; // changing it discards a calculation in progress

  @override
  void dispose() {
    job++;
    map.dispose();
    super.dispose();
  }

  void _clear() {
    job++;
    areas = [];
    busy = false;
    message = 'Tap Calculate.';
  }

  Future<void> _locate() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      if (!mounted) return;
      setState(() {
        _clear();
        pin = LatLng(pos.latitude, pos.longitude);
      });
      if (ready) map.move(pin, map.camera.zoom);
    } catch (_) {
      if (mounted) setState(() => message = 'Could not get your location.');
    }
  }

  /// One terrain tile as raw RGBA, saved on the phone for reuse.
  Future<ByteData> _tile(Directory dir, int z, int x, int y) async {
    final saved = File('${dir.path}/terrain_${z}_${x}_$y.png');
    final cached = await saved.exists();
    final Uint8List bytes;
    if (cached) {
      bytes = await saved.readAsBytes();
    } else {
      final res = await http
          .get(
            Uri.https(
              's3.amazonaws.com',
              '/elevation-tiles-prod/terrarium/$z/$x/$y.png',
            ),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw Exception('terrain server returned ${res.statusCode}');
      }
      bytes = res.bodyBytes;
    }
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!;
    image.dispose();
    codec.dispose();
    if (!cached) await saved.writeAsBytes(bytes);
    return data;
  }

  Future<List<double>> _elevations(List<LatLng> points, int id) async {
    final dir = await getApplicationSupportDirectory();
    final z = range > 100000
        ? 8
        : range > 50000
        ? 9
        : range > 20000
        ? 10
        : range > 5000
        ? 11
        : 12;
    final n = 1 << z;
    final tiles = <(int, int), ByteData>{};
    final out = <double>[];
    for (final p in points) {
      if (id != job) break;
      final lat = p.latitude * math.pi / 180;
      final x = (p.longitude + 180) / 360 * n;
      final y =
          (1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * n;
      final key = (x.floor() % n, y.floor());
      final data = tiles[key] ??= await _tile(dir, z, key.$1, key.$2);
      final px = ((x - x.floor()) * 256).floor().clamp(0, 255);
      final py = ((y - y.floor()) * 256).floor().clamp(0, 255);
      final i = (py * 256 + px) * 4;
      final height =
          data.getUint8(i) * 256 +
          data.getUint8(i + 1) +
          data.getUint8(i + 2) / 256 -
          32768;
      out.add(math.max(height, 0)); // sea bed counts as sea level
    }
    return out;
  }

  Future<void> _calculate() async {
    const rays = 180;
    final steps = (range / 100).round().clamp(100, 500);
    const geo = Distance();
    final id = ++job;
    final centre = pin;
    final step = range / steps;
    setState(() {
      busy = true;
      areas = [];
      message = 'Loading terrain...';
    });
    try {
      final points = [
        centre,
        for (var r = 0; r < rays; r++)
          for (var s = 1; s <= steps; s++)
            geo.offset(centre, s * step, -179.0 + r * 2),
      ];
      final ground = await _elevations(points, id);
      if (!mounted || id != job) return;
      final eye = ground.first + height;
      final found = <List<LatLng>>[];
      for (var r = 0; r < rays; r++) {
        final bearing = -179.0 + r * 2;
        var horizon = double.negativeInfinity;
        int? from;
        void close(int to) {
          if (from == null) return;
          final near = (from! - 0.5) * step;
          final far = math.min((to + 0.5) * step, range);
          found.add([
            geo.offset(centre, near, bearing - 1),
            geo.offset(centre, far, bearing - 1),
            geo.offset(centre, far, bearing + 1),
            geo.offset(centre, near, bearing + 1),
          ]);
          from = null;
        }

        for (var s = 1; s <= steps; s++) {
          final d = s * step;
          // Earth curvature with standard radio refraction (k = 4/3).
          final drop = d * d / (2 * 6371000 * 4 / 3);
          final land = ground[r * steps + s] - drop;
          // The other radio is held 1.5 m above the ground.
          if ((land + 1.5 - eye) / d >= horizon) {
            from ??= s;
          } else {
            close(s - 1);
          }
          horizon = math.max(horizon, (land - eye) / d);
        }
        close(steps);
      }
      if (ready) {
        map.fitCamera(
          CameraFit.coordinates(
            coordinates: [
              for (final b in [-90.0, 0.0, 90.0, 180.0])
                geo.offset(centre, range, b),
            ],
          ),
        );
      }
      setState(() {
        areas = found;
        message = 'Estimate from terrain only. Trees and buildings reduce it.';
      });
    } catch (e) {
      if (mounted && id == job) {
        setState(() => message = 'Failed (new areas need internet): $e');
      }
    } finally {
      if (mounted && id == job) setState(() => busy = false);
    }
  }

  Widget _choice(
    String label,
    double value,
    Map<double, String> items,
    ValueChanged<double> set,
  ) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text('$label '),
      DropdownButton<double>(
        value: value,
        items: [
          for (final e in items.entries)
            DropdownMenuItem(value: e.key, child: Text(e.value)),
        ],
        onChanged: (v) => setState(() {
          set(v!);
          _clear();
        }),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final shade = colours[colour]!;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Predicted coverage'),
        actions: [
          IconButton(
            icon: Icon(topo ? Icons.terrain : Icons.map),
            onPressed: () => setState(() => topo = !topo),
          ),
          IconButton(icon: const Icon(Icons.my_location), onPressed: _locate),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: FlutterMap(
                mapController: map,
                options: MapOptions(
                  initialCenter: widget.start,
                  initialZoom: 12,
                  onMapReady: () => ready = true,
                  onTap: (_, at) => setState(() {
                    _clear();
                    pin = at;
                  }),
                ),
                children: [
                  TileLayer(
                    key: ValueKey(topo),
                    urlTemplate: topo
                        ? 'https://tile.opentopomap.org/{z}/{x}/{y}.png'
                        : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    maxNativeZoom: topo ? 17 : 19,
                    tileProvider: context
                        .read<MapTileCacheService>()
                        .tileProvider,
                    userAgentPackageName:
                        MapTileCacheService.userAgentPackageName,
                  ),
                  PolygonLayer(
                    polygons: [
                      for (final a in areas)
                        Polygon(
                          points: a,
                          color: shade.withValues(alpha: opacity),
                        ),
                    ],
                  ),
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: pin,
                        width: 40,
                        height: 40,
                        alignment: Alignment.topCenter,
                        child: const Icon(Icons.location_pin, size: 40, color: Colors.black),
                      ),
                    ],
                  ),
                  SimpleAttributionWidget(
                    source: Text(
                      topo
                          ? 'OpenStreetMap contributors, SRTM | OpenTopoMap (CC-BY-SA) | Terrain: Mapzen'
                          : 'OpenStreetMap contributors | Terrain: Mapzen',
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(message ?? ''),
            ),
            Wrap(
              spacing: 16,
              alignment: WrapAlignment.center,
              children: [
                _choice('Antenna', height, {
                  5: '5 m', 10: '10 m', 20: '20 m', 30: '30 m', 50: '50 m', 100: '100 m',
                }, (v) => height = v),
                _choice('Range', range, {
                  2000: '2 km', 5000: '5 km', 10000: '10 km', 20000: '20 km', 50000: '50 km', 100000: '100 km', 200000: '200 km',
                }, (v) => range = v),
              ],
            ),
            Wrap(
              spacing: 4,
              alignment: WrapAlignment.center,
              children: [
                for (final e in colours.entries)
                  ChoiceChip(
                    avatar: CircleAvatar(backgroundColor: e.value),
                    showCheckmark: false,
                    label: Text(e.key),
                    selected: colour == e.key,
                    onSelected: (_) => setState(() => colour = e.key),
                  ),
              ],
            ),
            Slider(
              value: opacity,
              min: 0.2,
              max: 0.8,
              onChanged: (v) => setState(() => opacity = v),
            ),
            FilledButton(
              onPressed: busy ? null : _calculate,
              child: const Text('Calculate'),
            ),
          ],
        ),
      ),
    );
  }
}
