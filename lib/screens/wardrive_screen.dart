import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import '../connector/meshcore_connector.dart';
import '../services/hike_recorder.dart';
import '../services/map_tile_cache_service.dart';
import 'coverage_screen.dart';

class WardriveScreen extends StatefulWidget {
  const WardriveScreen({super.key});

  @override
  State<WardriveScreen> createState() => _WardriveScreenState();
}

class _WardriveScreenState extends State<WardriveScreen> {
  static bool topo = false; // remembered while the app is running
  static double squareSize = 200;
  static bool colourBlind = false;
  final rec = HikeRecorder.instance;
  final map = MapController();
  bool follow = true, ready = false;
  late final Timer clock;

  @override
  void initState() {
    super.initState();
    rec.addListener(_update);
    unawaited(rec.loadHistory());
    clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (rec.recording) setState(() {});
    });
  }

  @override
  void dispose() {
    clock.cancel();
    rec.removeListener(_update);
    map.dispose();
    super.dispose();
  }

  void _update() {
    if (!mounted) return;
    setState(() {});
    if (ready && follow && rec.points.isNotEmpty) {
      map.move(rec.points.last, map.camera.zoom);
    }
  }

  /// Groups pings into squares of the chosen size, coloured by reply rate.
  List<Polygon> _squares() {
    final latStep = squareSize / 111320; // metres to degrees
    final cells = <(int, int), List<Ping>>{};
    double lonStep(int row) =>
        latStep / math.cos((row + 0.5) * latStep * math.pi / 180);
    for (final p in rec.history) {
      final row = (p.at.latitude / latStep).floor();
      final col = (p.at.longitude / lonStep(row)).floor();
      cells.putIfAbsent((row, col), () => []).add(p);
    }
    return cells.entries.map((e) {
      final (row, col) = e.key;
      final south = row * latStep, north = south + latStep;
      final west = col * lonStep(row), east = west + lonStep(row);
      final rate = e.value.where((p) => p.snr != null).length / e.value.length;
      // Colour-blind set: black = none, yellow = some, blue = most.
      final color = rate == 0
          ? (colourBlind ? Colors.black : Colors.red)
          : rate < 0.67
          ? (colourBlind ? const Color(0xFFF0E442) : Colors.orange)
          : (colourBlind ? const Color(0xFF0072B2) : Colors.green);
      return Polygon(
        points: [
          LatLng(south, west),
          LatLng(south, east),
          LatLng(north, east),
          LatLng(north, west),
        ],
        color: color.withValues(alpha: 0.3),
        borderColor: color,
        borderStrokeWidth: 1,
      );
    }).toList();
  }

  Future<void> _openSaved() async {
    final files = await rec.saved();
    if (!mounted) return;
    final picked = await showModalBottomSheet(
      context: context,
      builder: (context) => ListView(
        children: [
          if (files.isEmpty) const ListTile(title: Text('No saved hikes')),
          for (final f in files)
            ListTile(
              title: Text(f.uri.pathSegments.last.replaceAll('.jsonl', '')),
              onTap: () => Navigator.pop(context, f),
            ),
        ],
      ),
    );
    if (picked == null) return;
    follow = false;
    await rec.open(picked);
    if (ready && rec.points.isNotEmpty) map.move(rec.points.last, 14);
  }

  Future<void> _share() async {
    final gpx = await rec.exportGpx();
    if (gpx == null) return;
    await SharePlus.instance.share(ShareParams(files: [XFile(gpx.path)]));
  }

  @override
  Widget build(BuildContext context) {
    final connector = context.watch<MeshCoreConnector>();
    final time = rec.recording
        ? DateTime.now().difference(rec.started!)
        : rec.elapsed;
    final here = rec.points.isNotEmpty
        ? rec.points.last
        : LatLng(
            connector.selfLatitude ?? -27.47,
            connector.selfLongitude ?? 153.03,
          );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Wardrive'),
        actions: [
          IconButton(
            icon: const Icon(Icons.cell_tower),
            tooltip: 'Predicted coverage',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => CoverageScreen(start: here)),
            ),
          ),
          IconButton(
            icon: Icon(colourBlind ? Icons.visibility : Icons.palette),
            tooltip: 'Colour-blind square colours',
            onPressed: () => setState(() => colourBlind = !colourBlind),
          ),
          IconButton(
            icon: const Icon(Icons.folder_open),
            onPressed: rec.recording ? null : _openSaved,
          ),
          IconButton(icon: const Icon(Icons.share), onPressed: _share),
          IconButton(
            icon: Icon(topo ? Icons.terrain : Icons.map),
            tooltip: topo ? 'Show OpenStreetMap' : 'Show OpenTopoMap',
            onPressed: () => setState(() => topo = !topo),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: FlutterMap(
                mapController: map,
                options: MapOptions(
                  initialCenter: here,
                  initialZoom: 15,
                  onMapReady: () => ready = true,
                  onPositionChanged: (_, gesture) {
                    if (gesture) follow = false;
                  },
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
                  PolygonLayer(polygons: _squares()),
                  if (rec.points.length > 1)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: List.of(rec.points),
                          color: Colors.blue,
                          strokeWidth: 5,
                        ),
                      ],
                    ),
                  CircleLayer(
                    circles: [
                      for (final p in rec.pings)
                        CircleMarker(
                          point: p.at,
                          radius: 7,
                          color: p.snr == null
                              ? Colors.red
                              : p.snr! > 0
                              ? Colors.green
                              : Colors.orange,
                        ),
                      if (rec.points.isNotEmpty)
                        CircleMarker(
                          point: rec.points.last,
                          radius: 9,
                          color: Colors.blue,
                          borderColor: Colors.white,
                          borderStrokeWidth: 3,
                        ),
                    ],
                  ),
                  SimpleAttributionWidget(
                    source: Text(
                      topo
                          ? 'OpenStreetMap contributors, SRTM | '
                                'OpenTopoMap (CC-BY-SA)'
                          : 'OpenStreetMap contributors',
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                '${(rec.distance / 1000).toStringAsFixed(2)} km  •  '
                '${time.toString().split('.').first}  •  '
                '${(rec.speed * 3.6).toStringAsFixed(1)} km/h  •  '
                '↑ ${rec.climb.round()} m',
              ),
            ),
            if (rec.error != null) Text(rec.error!),
            SwitchListTile(
              title: const Text('Wardrive pings'),
              subtitle: Text(
                !connector.isConnected
                    ? 'Connect a radio to ping'
                    : connector.supportsNodeDiscover
                    ? '${rec.pings.length} pings'
                    : 'Radio firmware is too old for discovery',
              ),
              value: rec.wardrive,
              onChanged: rec.setWardrive,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Expanded(child: Text('Ping distance')),
                  DropdownButton<double>(
                    value: rec.pingEvery,
                    items: [
                      for (final m in const [50.0, 100.0, 200.0, 500.0, 1000.0])
                        DropdownMenuItem(value: m, child: Text('${m.round()} m')),
                    ],
                    onChanged: (m) => rec.setPingEvery(m!),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Expanded(child: Text('Square size')),
                  DropdownButton<double>(
                    value: squareSize,
                    items: [
                      for (final m in const [50.0, 100.0, 200.0, 500.0, 1000.0])
                        DropdownMenuItem(value: m, child: Text('${m.round()} m')),
                    ],
                    onChanged: (m) => setState(() => squareSize = m!),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                FilledButton.icon(
                  icon: Icon(rec.recording ? Icons.stop : Icons.play_arrow),
                  label: Text(rec.recording ? 'Stop' : 'Start'),
                  onPressed: () {
                    follow = true;
                    rec.recording ? rec.stop() : rec.start(connector);
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.my_location),
                  onPressed: () {
                    follow = true;
                    _update();
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
