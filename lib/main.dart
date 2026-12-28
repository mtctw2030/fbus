// 台中公車查詢 Flutter 版（fbus）
// 與網頁版 tbus（https://mtctw2030.github.io/tbus/）共用同一個資料代理，
// 差別只在畫面：這裡是 Flutter App，地圖先用 OpenStreetMap（免金鑰）。
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

// 資料代理網址（Cloudflare Worker，TDX 金鑰藏在代理裡，App 不放金鑰）
const String apiBase = 'https://bus.mtc98.dpdns.org';
// 定位失敗時的預設位置：中國醫藥大學
const LatLng fallbackPos = LatLng(24.1595, 120.6845);
// 附近顯示站數
const int maxStops = 8;

void main() => runApp(const FbusApp());

class FbusApp extends StatelessWidget {
  const FbusApp({super.key});

  // 起訖規劃：輸入目的地站名，代理算直達方案（搭哪條、哪站上、哪站下）
  Future<void> _findPlan() async {
    final dest = _destController.text.trim();
    if (dest.isEmpty) return;
    setState(() {
      _planLoading = true;
      _planMessage = null;
      _plans = [];
    });
    try {
      // 用目前定位；定位失敗時 _myPos 本來就是備援座標
      final uri = Uri.parse(
          '$apiBase/api/plan?lat=${_myPos.latitude}&lon=${_myPos.longitude}&dest=${Uri.encodeComponent(dest)}');
      final res = await http.get(uri).timeout(const Duration(seconds: 30));
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      if (data['error'] != null) throw Exception(data['error']);
      final plans = (data['plans'] as List? ?? [])
          .map((e) => TripPlan.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
      setState(() {
        _plans = plans;
        // 無直達或找不到站牌時顯示代理給的說明
        _planMessage = plans.isEmpty
            ? (data['message'] as String? ?? '附近沒有直達車')
            : null;
        _planLoading = false;
      });
    } catch (e) {
      setState(() {
        _planLoading = false;
        _planMessage = '規劃失敗：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '台中公車查詢',
      debugShowCheckedModeBanner: false,
      // 新版 Material 3 寫法
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1463C3)),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

// 一條路線在某站的到站資訊
class RouteEta {
  final String routeName;
  final int? direction; // 0 去程、1 返程
  final int? estimateTime; // 秒
  final int? stopStatus;
  final String? nextBusTime;
  const RouteEta({
    required this.routeName,
    this.direction,
    this.estimateTime,
    this.stopStatus,
    this.nextBusTime,
  });

  // 方向文字
  String get dirText => direction == 0 ? '（去程）' : direction == 1 ? '（返程）' : '';

  // 到站狀態文字（與網頁版相同邏輯）
  String get etaText {
    switch (stopStatus) {
      case 1:
        // 尚未發車：有下一班發車時間就一起顯示
        final t = nextBusTime == null ? null : DateTime.tryParse(nextBusTime!);
        if (t != null) {
          final hh = t.hour.toString().padLeft(2, '0');
          final mm = t.minute.toString().padLeft(2, '0');
          return '尚未發車・$hh:$mm 發車';
        }
        return '尚未發車';
      case 2:
        return '交管不停靠';
      case 3:
        return '末班車已過';
      case 4:
        return '今日未營運';
    }
    if (estimateTime == null) return '暫無資料';
    if (estimateTime! < 60) return '即將進站';
    return '約 ${estimateTime! ~/ 60} 分鐘';
  }
}

// 一個站位（同名合併後）
class BusStop {
  final String name;
  final LatLng pos;
  final double dist; // 與目前位置距離（公尺）
  final List<RouteEta> routes;
  const BusStop({
    required this.name,
    required this.pos,
    required this.dist,
    required this.routes,
  });
}

// 一個起訖規劃方案（代理 /api/plan 回傳）
class TripPlan {
  final String route;
  final String directionLabel; // 去程／返程
  final String etaLabel; // 到站標籤（即將進站／約 N 分鐘…）
  final String boardName; // 上車站
  final int walkMinutes; // 走到上車站分鐘
  final String alightName; // 下車站
  final int rideStops; // 共坐站數
  const TripPlan({
    required this.route,
    required this.directionLabel,
    required this.etaLabel,
    required this.boardName,
    required this.walkMinutes,
    required this.alightName,
    required this.rideStops,
  });

  factory TripPlan.fromJson(Map<String, dynamic> j) => TripPlan(
        route: j['route'] as String? ?? '',
        directionLabel: j['directionLabel'] as String? ?? '',
        etaLabel: j['etaLabel'] as String? ?? '暫無資料',
        boardName: j['boardName'] as String? ?? '',
        walkMinutes: (j['walkMinutes'] as num?)?.round() ?? 1,
        alightName: j['alightName'] as String? ?? '',
        rideStops: (j['rideStops'] as num?)?.round() ?? 0,
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final MapController _mapController = MapController();
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _destController = TextEditingController();
  Timer? _searchTimer;

  LatLng _myPos = fallbackPos;
  bool _usingFallback = true; // 是否用預設位置（定位失敗）
  String _status = '定位中…';
  bool _loading = false;
  String? _error;
  List<BusStop> _stops = [];
  int _selectedIdx = 0;
  bool _cardCollapsed = false;
  bool _cardClosed = false;
  // 點路線看站序時顯示的內容
  String? _routeStopsTitle;
  List<String> _routeStops = [];
  String? _routeStopsCurrent;
  // 起訖規劃：方案清單與提示訊息（無直達／忙碌）
  List<TripPlan> _plans = [];
  String? _planMessage;
  bool _planLoading = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _searchController.dispose();
    _destController.dispose();
    super.dispose();
  }

  // 先定位，再查附近公車
  Future<void> _init() async {
    await _locate();
    await _load();
  }

  // 定位：失敗就用中國醫藥大學並標示原因
  Future<void> _locate() async {
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        setState(() {
          _usingFallback = true;
          _status = '定位權限被拒，先用中國醫藥大學附近';
        });
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      setState(() {
        _myPos = LatLng(pos.latitude, pos.longitude);
        _usingFallback = false;
        _status = '定位精度約 ${pos.accuracy.round()} 公尺';
      });
      _mapController.move(_myPos, 16);
    } catch (e) {
      setState(() {
        _usingFallback = true;
        _status = '定位失敗，先用中國醫藥大學附近';
      });
    }
  }

  // 查附近站牌與即時到站；失敗自動重試一次（TDX 偶爾 429/502）
  Future<void> _load({bool isRetry = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final uri = Uri.parse(
          '$apiBase/api/nearby?lat=${_myPos.latitude}&lon=${_myPos.longitude}&radius=500');
      final res = await http.get(uri).timeout(const Duration(seconds: 25));
      if (res.statusCode != 200) throw Exception('代理回應 ${res.statusCode}');
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      if (data['error'] != null) throw Exception(data['error']);
      setState(() {
        _stops = _buildStops(data);
        _selectedIdx = 0;
        _cardClosed = false;
        _routeStopsTitle = null;
        _loading = false;
        final now = DateTime.now();
        _status =
            '最後更新 ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}・附近 ${_stops.length} 個站位';
      });
    } catch (e) {
      if (!isRetry) {
        setState(() => _status = '查詢失敗，自動重試中…');
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        return _load(isRetry: true);
      }
      setState(() {
        _loading = false;
        _error = '查詢失敗：$e';
      });
    }
  }

  // 資料整理：同名站位合併、依距離排序取最近 8 站（與網頁版相同）
  List<BusStop> _buildStops(Map<String, dynamic> data) {
    // 先把到站資料依 StopUID 分組
    final etaByStop = <String, List<Map<String, dynamic>>>{};
    for (final e in (data['etas'] as List? ?? [])) {
      final eta = (e as Map).cast<String, dynamic>();
      etaByStop.putIfAbsent(eta['StopUID'] as String, () => []).add(eta);
    }
    final merged = <String, Map<String, dynamic>>{};
    for (final s in (data['stations'] as List? ?? [])) {
      final st = (s as Map).cast<String, dynamic>();
      final name = (st['StationName'] as Map?)?['Zh_tw'] as String?;
      final pos = (st['StationPosition'] as Map?)?.cast<String, dynamic>();
      if (name == null || pos?['PositionLat'] == null) continue;
      final lat = (pos!['PositionLat'] as num).toDouble();
      final lon = (pos['PositionLon'] as num).toDouble();
      // 同名且座標接近視為同一站位
      final key = '$name@${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}';
      final entry = merged.putIfAbsent(
          key,
          () => {
                'name': name,
                'pos': LatLng(lat, lon),
                'routes': <String, RouteEta>{},
              });
      final routes = entry['routes'] as Map<String, RouteEta>;
      for (final raw in (st['Stops'] as List? ?? [])) {
        final stop = (raw as Map).cast<String, dynamic>();
        final routeName = (stop['RouteName'] as Map?)?['Zh_tw'] as String? ?? '';
        if (routeName.isEmpty) continue;
        final etas = etaByStop[stop['StopUID']] ?? [null];
        for (final eta in etas) {
          final dir = eta?['Direction'] as int?;
          final rKey = '$routeName|${dir ?? ''}';
          final candidate = RouteEta(
            routeName: routeName,
            direction: dir,
            estimateTime: eta?['EstimateTime'] as int?,
            stopStatus: eta?['StopStatus'] as int?,
            nextBusTime: eta?['NextBusTime'] as String?,
          );
          // 同路線同方向保留最快到站的一筆
          final prev = routes[rKey];
          final t = candidate.estimateTime ?? 1 << 30;
          final pt = prev?.estimateTime ?? 1 << 30;
          if (prev == null || t < pt) routes[rKey] = candidate;
        }
      }
    }
    final stops = merged.values.map((e) {
      final pos = e['pos'] as LatLng;
      final routes = (e['routes'] as Map<String, RouteEta>).values.toList()
        ..sort((a, b) =>
            (a.estimateTime ?? 1 << 30).compareTo(b.estimateTime ?? 1 << 30));
      return BusStop(
        name: e['name'] as String,
        pos: pos,
        dist: _distanceM(_myPos, pos),
        routes: routes,
      );
    }).toList()
      ..sort((a, b) => a.dist.compareTo(b.dist));
    return stops.take(maxStops).toList();
  }

  // 兩點距離（公尺）
  double _distanceM(LatLng a, LatLng b) {
    const r = 6371000.0;
    final rad = pi / 180;
    final dLat = (b.latitude - a.latitude) * rad;
    final dLon = (b.longitude - a.longitude) * rad;
    final s = pow(sin(dLat / 2), 2) +
        cos(a.latitude * rad) * cos(b.latitude * rad) * pow(sin(dLon / 2), 2);
    return 2 * r * asin(sqrt(s.toDouble()));
  }

  // 步行時間：每分鐘 80 公尺，至少 1 分鐘
  String _walkText(double dist) => '步行約 ${max(1, (dist / 80).ceil())} 分鐘';

  // 方位文字（往北、往東北…）
  String _bearingText(LatLng a, LatLng b) {
    final rad = pi / 180;
    final y = sin((b.longitude - a.longitude) * rad) * cos(b.latitude * rad);
    final x = cos(a.latitude * rad) * sin(b.latitude * rad) -
        sin(a.latitude * rad) * cos(b.latitude * rad) * cos((b.longitude - a.longitude) * rad);
    final deg = (atan2(y, x) / rad + 360) % 360;
    const names = ['往北', '往東北', '往東', '往東南', '往南', '往西南', '往西', '往西北'];
    return names[(deg / 45).round() % 8];
  }

  // 點路線：查站序顯示在浮動卡，標出目前站
  Future<void> _showRouteStops(RouteEta route, String currentStopName) async {
    setState(() {
      _routeStopsTitle = '${route.routeName} 路${route.dirText} 站序';
      _routeStops = ['查詢中…'];
      _routeStopsCurrent = currentStopName;
      _cardCollapsed = false;
      _cardClosed = false;
    });
    try {
      final uri = Uri.parse(
          '$apiBase/api/route-stops?route=${Uri.encodeComponent(route.routeName)}');
      final res = await http.get(uri).timeout(const Duration(seconds: 25));
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      if (data['error'] != null) throw Exception(data['error']);
      // 找同方向的那組站序
      final groups = (data['stops'] as List? ?? [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      final group = groups.firstWhere(
        (g) => g['Direction'] == route.direction,
        orElse: () => groups.isEmpty ? {} : groups.first,
      );
      final names = (group['Stops'] as List? ?? [])
          .map((e) => ((e as Map)['StopName'] as Map?)?['Zh_tw'] as String? ?? '')
          .where((n) => n.isNotEmpty)
          .toList();
      setState(() => _routeStops = names.isEmpty ? ['查無站序'] : names);
    } catch (e) {
      setState(() => _routeStops = ['站序查詢失敗，請再點一次']);
    }
  }

  // 全市站名搜尋：打「市政府」找全台中站牌，點結果跳過去
  Future<void> _searchCitywide(String q) async {
    try {
      final uri = Uri.parse('$apiBase/api/search-station?q=${Uri.encodeComponent(q)}');
      final res = await http.get(uri).timeout(const Duration(seconds: 25));
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      if (data['error'] != null) return;
      final seen = <String>{};
      final results = <Map<String, dynamic>>[];
      for (final s in (data['stations'] as List? ?? [])) {
        final st = (s as Map).cast<String, dynamic>();
        final name = (st['StationName'] as Map?)?['Zh_tw'] as String?;
        if (name == null || !seen.add(name)) continue;
        results.add(st);
        if (results.length >= 10) break;
      }
      if (results.isEmpty || !mounted) return;
      // 跳出搜尋結果清單讓使用者選
      final picked = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        builder: (context) => ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text('全市站名搜尋「$q」')),
            for (final st in results)
              ListTile(
                leading: const Icon(Icons.directions_bus),
                title: Text((st['StationName'] as Map)['Zh_tw'] as String),
                subtitle: const Text('點我看這站附近公車'),
                onTap: () => Navigator.pop(context, st),
              ),
          ],
        ),
      );
      if (picked == null) return;
      final pos = (picked['StationPosition'] as Map).cast<String, dynamic>();
      setState(() {
        _myPos = LatLng((pos['PositionLat'] as num).toDouble(),
            (pos['PositionLon'] as num).toDouble());
        _usingFallback = false;
        _searchController.clear();
      });
      _mapController.move(_myPos, 16);
      await _load();
    } catch (_) {
      // 搜尋失敗就維持附近清單
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _stops.isEmpty ? null : _stops[_selectedIdx.clamp(0, _stops.length - 1)];
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('台中公車查詢', style: TextStyle(fontWeight: FontWeight.bold)),
            Text('即時資料・交通部 TDX', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.my_location),
            tooltip: '重新定位',
            onPressed: () async {
              await _locate();
              await _load();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '重新整理',
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: Column(
        children: [
          // 搜尋列：站名查全市、路線號碼篩附近
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: SearchBar(
              controller: _searchController,
              hintText: '搜尋全市站名或附近路線，例如 市政府、700',
              leading: const Icon(Icons.search),
              onChanged: (value) {
                setState(() {});
                _searchTimer?.cancel();
                final q = value.trim();
                if (q.length < 2) return;
                _searchTimer = Timer(
                    const Duration(milliseconds: 600), () => _searchCitywide(q));
              },
            ),
          ),
          // 起訖規劃列：要去哪裡＋找公車
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _destController,
                    decoration: const InputDecoration(
                      hintText: '要去哪裡？例如 中友百貨',
                      prefixIcon: Icon(Icons.flag),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _findPlan(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _planLoading ? null : _findPlan,
                  child: const Text('找公車'),
                ),
              ],
            ),
          ),
          if (_planLoading) const LinearProgressIndicator(),
          // 方案卡片：列在地圖上方
          if (_planMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(_planMessage!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            ),
          if (_plans.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _plans.length,
                itemBuilder: (context, i) {
                  final p = _plans[i];
                  final soon = p.etaLabel == '即將進站';
                  return Card(
                    margin:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ListTile(
                      leading: const Icon(Icons.directions_bus),
                      title: Text(
                          '${p.route} 路（${p.directionLabel}）・${p.etaLabel}',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: soon ? const Color(0xFFD93A2B) : null,
                          )),
                      subtitle: Text(
                          '在「${p.boardName}」上車（步行約 ${p.walkMinutes} 分鐘）→「${p.alightName}」下車，共坐 ${p.rideStops} 站'),
                    ),
                  );
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _usingFallback ? '$_status（預設位置）' : _status,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              actions: [
                TextButton(onPressed: _load, child: const Text('重試')),
              ],
            ),
          // 地圖＋浮動卡
          Expanded(
            flex: 5,
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(initialCenter: _myPos, initialZoom: 16),
                  children: [
                    // OpenStreetMap 圖磚，免金鑰
                    TileLayer(
                      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.mtc98.fbus',
                    ),
                    MarkerLayer(markers: [
                      // 你在這裡
                      Marker(
                        point: _myPos,
                        width: 90,
                        height: 44,
                        child: const Column(
                          children: [
                            Icon(Icons.person_pin_circle,
                                color: Color(0xFF1A9E54), size: 28),
                            Text('你在這裡',
                                style: TextStyle(
                                    fontSize: 11, color: Color(0xFF1A9E54))),
                          ],
                        ),
                      ),
                      // 站牌編號標記
                      for (var i = 0; i < _stops.length; i++)
                        Marker(
                          point: _stops[i].pos,
                          width: 36,
                          height: 36,
                          child: GestureDetector(
                            onTap: () => setState(() {
                              _selectedIdx = i;
                              _cardClosed = false;
                              _routeStopsTitle = null;
                            }),
                            child: CircleAvatar(
                              backgroundColor: i == _selectedIdx
                                  ? const Color(0xFFD93A2B)
                                  : const Color(0xFF1463C3),
                              child: Text('${i + 1}',
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ),
                    ]),
                  ],
                ),
                // 浮動資訊卡：疊在地圖下方中央，可收合/關閉
                if (selected != null && !_cardClosed)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 12,
                    child: Card(
                      elevation: 6,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListTile(
                            title: Text(
                              _routeStopsTitle ?? selected.name,
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: _routeStopsTitle == null
                                ? Text(
                                    '${_bearingText(_myPos, selected.pos)}約 ${selected.dist.round()} 公尺・${_walkText(selected.dist)}')
                                : null,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _cardCollapsed = !_cardCollapsed),
                                  child: Text(_cardCollapsed ? '展開' : '收合'),
                                ),
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _cardClosed = true),
                                  child: const Text('關閉'),
                                ),
                              ],
                            ),
                          ),
                          if (!_cardCollapsed)
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 220),
                              child: _routeStopsTitle != null
                                  ? ListView.builder(
                                      shrinkWrap: true,
                                      itemCount: _routeStops.length,
                                      itemBuilder: (context, i) {
                                        final name = _routeStops[i];
                                        final isCurrent =
                                            name == _routeStopsCurrent;
                                        return ListTile(
                                          dense: true,
                                          leading: Text('${i + 1}'),
                                          title: Text(
                                            isCurrent ? '$name（你在這站）' : name,
                                            style: TextStyle(
                                              color: isCurrent
                                                  ? const Color(0xFFD93A2B)
                                                  : null,
                                              fontWeight: isCurrent
                                                  ? FontWeight.bold
                                                  : null,
                                            ),
                                          ),
                                        );
                                      },
                                    )
                                  : ListView(
                                      shrinkWrap: true,
                                      children: [
                                        for (final r in selected.routes)
                                          _routeTile(r, selected.name),
                                      ],
                                    ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // 附近站牌清單
          Expanded(
            flex: 4,
            child: ListView.builder(
              itemCount: _stops.length,
              itemBuilder: (context, i) {
                final stop = _stops[i];
                final q = _searchController.text.trim();
                final routes = q.isEmpty
                    ? stop.routes
                    : stop.routes
                        .where((r) => r.routeName.contains(q))
                        .toList();
                return Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  shape: i == _selectedIdx
                      ? RoundedRectangleBorder(
                          side: const BorderSide(
                              color: Color(0xFF1463C3), width: 2),
                          borderRadius: BorderRadius.circular(12))
                      : null,
                  child: ExpansionTile(
                    initiallyExpanded: i == _selectedIdx,
                    leading: CircleAvatar(child: Text('${i + 1}')),
                    title: Text(stop.name,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text(
                        '${_bearingText(_myPos, stop.pos)}約 ${stop.dist.round()} 公尺・${_walkText(stop.dist)}・${stop.routes.length} 條路線'),
                    onExpansionChanged: (expanded) {
                      if (expanded) {
                        setState(() {
                          _selectedIdx = i;
                          _cardClosed = false;
                          _routeStopsTitle = null;
                        });
                        _mapController.move(stop.pos, 16);
                      }
                    },
                    children: [
                      for (final r in routes) _routeTile(r, stop.name),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // 路線列：點了看站序
  Widget _routeTile(RouteEta r, String stopName) {
    final soon = r.etaText == '即將進站';
    return ListTile(
      dense: true,
      title: Text('${r.routeName} 路${r.dirText}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            r.etaText,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: soon ? const Color(0xFFD93A2B) : const Color(0xFF1463C3),
            ),
          ),
          const Icon(Icons.chevron_right, size: 18),
        ],
      ),
      onTap: () => _showRouteStops(r, stopName),
    );
  }
}
