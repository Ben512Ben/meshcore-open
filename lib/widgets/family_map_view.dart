import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/family_trails.dart';
import '../helpers/location_message.dart';
import '../l10n/l10n.dart';
import '../models/app_settings.dart';
import '../models/channel.dart';
import '../models/channel_message.dart';
import '../services/app_settings_service.dart';
import '../services/family_tracking_service.dart';
import '../services/map_tile_cache_service.dart';
import '../storage/channel_message_store.dart';
import 'family_settings_sheet.dart';

const List<Color> _memberColors = [
  Color(0xFF1E88E5),
  Color(0xFFD81B60),
  Color(0xFF43A047),
  Color(0xFFFB8C00),
  Color(0xFF8E24AA),
  Color(0xFF00897B),
  Color(0xFF6D4C41),
  Color(0xFF3949AB),
];

const Duration _staleAfter = Duration(minutes: 45);

Color _colorFor(String name) =>
    _memberColors[name.codeUnits.fold(0, (a, b) => a + b) %
        _memberColors.length];

LatLng _point(LocationFix fix) => LatLng(fix.latitude, fix.longitude);

class FamilyMapView extends StatefulWidget {
  final Channel channel;

  const FamilyMapView({super.key, required this.channel});

  @override
  State<FamilyMapView> createState() => _FamilyMapViewState();
}

class _FamilyMapViewState extends State<FamilyMapView> {
  final MapController _mapController = MapController();
  List<ChannelMessage> _stored = const [];
  List<FamilyMember> _members = const [];
  int _liveCount = 0;
  bool _mapReady = false;
  late final Timer _clock;

  /// Camera mode: everyone in view, following one member, or (neither) free.
  bool _everyone = true;
  String? _followed;

  /// What the camera was last moved to, so it only moves on a change.
  String _cameraKey = '';

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
    // Keeps ages and the trail window moving while no messages arrive.
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    _mapController.dispose();
    super.dispose();
  }

  /// The connector keeps only the newest messages in memory, so trails also
  /// read the channel's stored history.
  Future<void> _loadHistory() async {
    final channelId = widget.channel.storageId;
    if (channelId == null) return;
    final store = ChannelMessageStore()
      ..setPublicKeyHex = context.read<MeshCoreConnector>().selfPublicKeyHex;
    final messages = await store.loadChannelMessages(channelId);
    if (mounted) setState(() => _stored = messages);
  }

  /// The phone's live position for this user, otherwise the last one sent.
  LatLng _memberPoint(FamilyMember member) {
    final phone = context.read<FamilyTrackingService>().phoneFix;
    if (member.isSelf && phone != null && phone.usableAt(DateTime.now())) {
      return LatLng(phone.latitude, phone.longitude);
    }
    return _point(member.latest);
  }

  LatLng? _ownPoint() {
    final phone = context.read<FamilyTrackingService>().phoneFix;
    if (phone != null && phone.usableAt(DateTime.now())) {
      return LatLng(phone.latitude, phone.longitude);
    }
    for (final member in _members) {
      if (member.isSelf) return _point(member.latest);
    }
    return null;
  }

  CameraFit _fitFor(List<LatLng> points) => CameraFit.coordinates(
    coordinates: points,
    padding: const EdgeInsets.all(64),
    maxZoom: 16,
  );

  void _applyCamera() {
    if (!mounted || !_mapReady || _members.isEmpty) return;
    if (_followed != null) {
      for (final member in _members) {
        if (member.name != _followed) continue;
        final point = _memberPoint(member);
        final key = 'follow $_followed $point';
        if (key == _cameraKey) return;
        _cameraKey = key;
        final zoom = _mapController.camera.zoom;
        _mapController.move(point, zoom < 14 ? 16 : zoom);
      }
    } else if (_everyone) {
      final points = [for (final m in _members) _point(m.latest)];
      final key = 'everyone $points';
      if (key == _cameraKey) return;
      _cameraKey = key;
      _mapController.fitCamera(_fitFor(points));
    }
  }

  void _setCamera({bool everyone = false, String? follow}) {
    setState(() {
      _everyone = everyone;
      _followed = follow;
      _cameraKey = '';
    });
  }

  String _timeLabel(BuildContext context, DateTime time) {
    final l10n = MaterialLocalizations.of(context);
    final clock = l10n.formatTimeOfDay(TimeOfDay.fromDateTime(time));
    return DateUtils.isSameDay(time, DateTime.now())
        ? clock
        : '${l10n.formatShortDate(time)} $clock';
  }

  String _memberLabel(BuildContext context, FamilyMember member) =>
      member.isSelf ? context.l10n.family_you(member.name) : member.name;

  bool _isStale(FamilyMember member) =>
      DateTime.now().difference(member.latest.time) > _staleAfter;

  /// "1.2 km NE" from this user, or null if unknown.
  String? _awayLabel(BuildContext context, FamilyMember member) {
    final own = _ownPoint();
    if (member.isSelf || own == null) return null;
    final there = _point(member.latest);
    final metres = const Distance().as(LengthUnit.Meter, own, there);
    final imperial =
        context.read<AppSettingsService>().settings.unitSystem ==
        UnitSystem.imperial;
    final distance = imperial
        ? (metres < 1609
              ? '${(metres * 3.28084).round()} ft'
              : '${(metres / 1609.344).toStringAsFixed(1)} mi')
        : (metres < 1000
              ? '${metres.round()} m'
              : '${(metres / 1000).toStringAsFixed(1)} km');
    const points = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    final bearing = (const Distance().bearing(own, there) + 360) % 360;
    return context.l10n.family_away(
      distance,
      points[(bearing / 45).round() % 8],
    );
  }

  void _showMember(FamilyMember member) {
    final away = _awayLabel(context, member);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: CircleAvatar(backgroundColor: _colorFor(member.name)),
              title: Text(_memberLabel(context, member)),
              subtitle: Text(context.l10n.family_unverified),
              trailing: FilledButton(
                onPressed: () {
                  Navigator.pop(sheet);
                  _setCamera(follow: member.name);
                },
                child: Text(context.l10n.family_follow),
              ),
            ),
            if (away != null)
              ListTile(
                leading: const Icon(Icons.near_me),
                title: Text(away),
              ),
            ListTile(
              leading: const Icon(Icons.schedule),
              title: Text(
                context.l10n.family_lastUpdate(
                  _timeLabel(context, member.latest.time),
                ),
              ),
              subtitle: Text(
                '${member.latest.latitude.toStringAsFixed(6)}, '
                '${member.latest.longitude.toStringAsFixed(6)}'
                '${(member.hops ?? 0) > 0 ? '  •  ${context.l10n.chat_hopsCount(member.hops!)}' : ''}',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.timeline),
              title: Text(context.l10n.family_points(member.trail.length)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendNow() async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = context.l10n.family_sendNowFailed;
    final sent = await context.read<FamilyTrackingService>().sendNow();
    if (!sent) messenger.showSnackBar(SnackBar(content: Text(failed)));
  }

  @override
  Widget build(BuildContext context) {
    final connector = context.watch<MeshCoreConnector>();
    final family = context.watch<FamilyTrackingService>();
    final live = connector.getChannelMessages(widget.channel);
    // History was cleared or trimmed by hand: drop the stale stored copy.
    if (live.length < _liveCount) {
      _stored = const [];
      unawaited(_loadHistory());
    }
    _liveCount = live.length;
    final hours = family.config.trailHours;
    _members = buildFamilyMembers(
      live.followedBy(_stored),
      now: DateTime.now(),
      clearedBefore: family.config.clearedBefore,
      window: hours == 0 ? null : Duration(hours: hours),
    );
    if (_members.isEmpty) _mapReady = false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyCamera());

    final fix = family.phoneFix;
    return Column(
      children: [
        ListTile(
          dense: true,
          leading: Icon(switch (family.status) {
            FamilyTrackingStatus.heard ||
            FamilyTrackingStatus.unmoved => Icons.done_all,
            FamilyTrackingStatus.waitingHeard => Icons.schedule,
            FamilyTrackingStatus.gaveUp ||
            FamilyTrackingStatus.sendFailed => Icons.error_outline,
            FamilyTrackingStatus.off => Icons.location_off,
            _ => Icons.location_searching,
          }),
          title: Text(familyStatusText(context, family.status)),
          subtitle: fix == null
              ? null
              : Text(
                  '${fix.latitude.toStringAsFixed(5)}, '
                  '${fix.longitude.toStringAsFixed(5)}'
                  ' · ±${fix.accuracy.round()} m'
                  ' · ${_timeLabel(context, fix.receivedAt)}',
                ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (family.config.share)
                IconButton(
                  icon: const Icon(Icons.send),
                  tooltip: context.l10n.family_sendNow,
                  onPressed: () => unawaited(_sendNow()),
                ),
              const Icon(Icons.tune),
            ],
          ),
          onTap: () => showFamilySettingsSheet(context, widget.channel),
        ),
        Expanded(
          child: _members.isEmpty
              ? Center(child: Text(context.l10n.family_empty))
              : Stack(
                  children: [
                    _buildMap(context),
                    Positioned(right: 12, top: 12, child: _buildButtons()),
                    if (context.read<AppSettingsService>().settings
                            .mapRasterSourceId ==
                        MapRasterSourceCatalog.openTopo.id)
                      const Positioned(
                        left: 4,
                        bottom: 4,
                        child: ColoredBox(
                          color: Colors.white70,
                          child: Text(
                            '© OpenStreetMap, SRTM · © OpenTopoMap (CC-BY-SA)',
                            style: TextStyle(
                              color: Colors.black,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        if (_members.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                for (final member in _members)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: InputChip(
                      avatar: CircleAvatar(
                        backgroundColor: _colorFor(member.name),
                      ),
                      selected: _followed == member.name,
                      showCheckmark: false,
                      label: Text(
                        [
                          _memberLabel(context, member),
                          _timeLabel(context, member.latest.time),
                          ?_awayLabel(context, member),
                        ].join(' · '),
                      ),
                      onPressed: () => _showMember(member),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildButtons() {
    final settings = context.read<AppSettingsService>();
    return Column(
      children: [
        FloatingActionButton.small(
          heroTag: null,
          tooltip: context.l10n.family_fitAll,
          backgroundColor: _everyone ? null : Colors.grey,
          onPressed: () => _setCamera(everyone: true),
          child: const Icon(Icons.zoom_out_map),
        ),
        const SizedBox(height: 8),
        Material(
          shape: const CircleBorder(),
          elevation: 3,
          child: PopupMenuButton<String>(
            icon: const Icon(Icons.layers),
            tooltip: context.l10n.family_mapStyle,
            onSelected: (id) =>
                unawaited(settings.setMapRasterSourceId(id)),
            itemBuilder: (context) => [
              for (final preset in MapRasterSourcePreset.selectable)
                CheckedPopupMenuItem(
                  value: preset.id,
                  checked: preset.id == settings.settings.mapRasterSourceId,
                  child: Text(MapRasterSourceCatalog.fromPreset(preset).label),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMap(BuildContext context) {
    final tiles = context.watch<MapTileCacheService>();
    final phone = context.read<FamilyTrackingService>().phoneFix;
    final messenger = ScaffoldMessenger.of(context);
    return FlutterMap(
      mapController: _mapController,
      options: MapOptions(
        initialCameraFit: _fitFor([
          for (final m in _members) _point(m.latest),
        ]),
        minZoom: 2,
        maxZoom: 18,
        onMapReady: () {
          _mapReady = true;
          _applyCamera();
        },
        // Touching the map stops it moving on its own.
        onPositionChanged: (camera, hasGesture) {
          if (hasGesture && (_everyone || _followed != null)) _setCamera();
        },
      ),
      children: [
        tiles.buildTileLayer(context),
        PolylineLayer(
          polylines: [
            for (final member in _members)
              if (member.trail.length > 1)
                Polyline(
                  points: [for (final fix in member.trail) _point(fix)],
                  color: _colorFor(member.name),
                  strokeWidth: 3,
                ),
          ],
        ),
        MarkerLayer(
          markers: [
            for (final member in _members)
              for (final fix in member.trail)
                Marker(
                  point: _point(fix),
                  width: 24,
                  height: 24,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      messenger.hideCurrentSnackBar();
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            '${member.name} · '
                            '${_timeLabel(context, fix.time)}',
                          ),
                        ),
                      );
                    },
                    child: Icon(
                      Icons.circle,
                      size: 9,
                      color: _colorFor(member.name),
                    ),
                  ),
                ),
          ],
        ),
        if (phone != null)
          CircleLayer(
            circles: [
              CircleMarker(
                point: LatLng(phone.latitude, phone.longitude),
                radius: 6,
                color: Colors.lightBlueAccent,
                borderColor: Colors.white,
                borderStrokeWidth: 2,
              ),
            ],
          ),
        MarkerLayer(
          markers: [
            for (final member in _members)
              Marker(
                point: _point(member.latest),
                width: 140,
                height: 100,
                child: Opacity(
                  opacity: _isStale(member) ? 0.45 : 1,
                  // The pin's tip sits on the marker's centre point.
                  child: Column(
                    children: [
                      const SizedBox(height: 14),
                      GestureDetector(
                        onTap: () => _showMember(member),
                        child: Icon(
                          Icons.location_pin,
                          size: 36,
                          color: _isStale(member)
                              ? Colors.grey
                              : _colorFor(member.name),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        color: Colors.black54,
                        child: Text(
                          _isStale(member)
                              ? '${member.name}\n${context.l10n.family_ago(DateTime.now().difference(member.latest.time).inMinutes)}'
                              : member.name,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
