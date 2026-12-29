import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/family_trails.dart';
import '../helpers/location_message.dart';
import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../models/channel_message.dart';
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
  int _liveCount = 0;
  bool _mapReady = false;
  late final Timer _clock;

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
    // Keeps the trail window moving while no messages arrive.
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

  void _fitAll(List<FamilyMember> members) {
    if (!_mapReady || members.isEmpty) return;
    _mapController.fitCamera(_fitFor(members));
  }

  CameraFit _fitFor(List<FamilyMember> members) => CameraFit.coordinates(
    coordinates: [for (final m in members) _point(m.latest)],
    padding: const EdgeInsets.all(64),
    maxZoom: 16,
  );

  String _timeLabel(BuildContext context, DateTime time) {
    final l10n = MaterialLocalizations.of(context);
    final clock = l10n.formatTimeOfDay(TimeOfDay.fromDateTime(time));
    return DateUtils.isSameDay(time, DateTime.now())
        ? clock
        : '${l10n.formatShortDate(time)} $clock';
  }

  String _memberLabel(BuildContext context, FamilyMember member) =>
      member.isSelf ? context.l10n.family_you(member.name) : member.name;

  void _showMember(FamilyMember member) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: CircleAvatar(backgroundColor: _colorFor(member.name)),
              title: Text(_memberLabel(context, member)),
              subtitle: Text(context.l10n.family_unverified),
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
    final members = buildFamilyMembers(
      live.followedBy(_stored),
      now: DateTime.now(),
      clearedBefore: family.config.clearedBefore,
      window: hours == 0 ? null : Duration(hours: hours),
    );
    if (members.isEmpty) _mapReady = false;

    return Column(
      children: [
        ListTile(
          dense: true,
          leading: Icon(
            family.config.share ? Icons.location_on : Icons.location_off,
          ),
          title: Text(familyStatusText(context, family.status)),
          subtitle: family.lastReading == null
              ? null
              : Text(
                  'GPS ${(family.lastReading!.latitude / 1e6).toStringAsFixed(5)}, '
                  '${(family.lastReading!.longitude / 1e6).toStringAsFixed(5)}'
                  ' · ${_timeLabel(context, family.lastReadingAt!)}',
                ),
          trailing: const Icon(Icons.tune),
          onTap: () => showFamilySettingsSheet(context, widget.channel),
        ),
        Expanded(
          child: members.isEmpty
              ? Center(child: Text(context.l10n.family_empty))
              : Stack(
                  children: [
                    _buildMap(context, members),
                    Positioned(
                      right: 12,
                      top: 12,
                      child: FloatingActionButton.small(
                        heroTag: null,
                        tooltip: context.l10n.family_fitAll,
                        onPressed: () => _fitAll(members),
                        child: const Icon(Icons.zoom_out_map),
                      ),
                    ),
                  ],
                ),
        ),
        if (members.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                for (final member in members)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      avatar: CircleAvatar(
                        backgroundColor: _colorFor(member.name),
                      ),
                      label: Text(
                        '${_memberLabel(context, member)} · '
                        '${_timeLabel(context, member.latest.time)}',
                      ),
                      onPressed: () {
                        if (_mapReady) {
                          _mapController.move(_point(member.latest), 16);
                        }
                        _showMember(member);
                      },
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildMap(BuildContext context, List<FamilyMember> members) {
    return FlutterMap(
      mapController: _mapController,
      options: MapOptions(
        initialCameraFit: _fitFor(members),
        minZoom: 2,
        maxZoom: 18,
        onMapReady: () => _mapReady = true,
      ),
      children: [
        context.read<MapTileCacheService>().buildTileLayer(context),
        PolylineLayer(
          polylines: [
            for (final member in members)
              if (member.trail.length > 1)
                Polyline(
                  points: [for (final fix in member.trail) _point(fix)],
                  color: _colorFor(member.name),
                  strokeWidth: 3,
                ),
          ],
        ),
        CircleLayer(
          circles: [
            for (final member in members)
              for (final fix in member.trail)
                CircleMarker(
                  point: _point(fix),
                  radius: 3,
                  color: _colorFor(member.name),
                ),
          ],
        ),
        MarkerLayer(
          markers: [
            for (final member in members)
              Marker(
                point: _point(member.latest),
                width: 120,
                height: 72,
                child: GestureDetector(
                  onTap: () => _showMember(member),
                  // The pin's tip sits on the marker's centre point.
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.location_pin,
                        size: 36,
                        color: _colorFor(member.name),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        color: Colors.black54,
                        child: Text(
                          member.name,
                          maxLines: 1,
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
