// 台中公車查詢 Flutter 版（fbus）
// 與網頁版 tbus（https://mtctw2030.github.io/tbus/）共用同一個資料代理與 Google Maps 介面設計。
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

// 資料代理網址（Cloudflare Worker，TDX 金鑰藏在代理裡，App 不放金鑰）
const String apiBase = 'https://bus.mtc98.dpdns.org';
// 定位失敗時的預設位置：中國醫藥大學
const LatLng fallbackPos = LatLng(24.1595, 120.6845);
// 附近顯示站數
const int maxStops = 8;

void main() => runApp(const FbusApp());

class FbusApp extends StatelessWidget {
  const FbusApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '台中公車查詢',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'TW'),
      supportedLocales: const [Locale('zh', 'TW')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      // 新版 Material 3 寫法
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1463C3)),
        useMaterial3: true,
      ),
      home: const SplashWrapper(child: HomePage()),
    );
  }
}

// 開機啟動畫面：顯示 3.5 秒品牌主視覺（背景同步載入主頁資料，輕觸可提前略過）
class SplashWrapper extends StatefulWidget {
  final Widget child;
  const SplashWrapper({super.key, required this.child});

  @override
  State<SplashWrapper> createState() => _SplashWrapperState();
}

class _SplashWrapperState extends State<SplashWrapper> {
  bool _fadingOut = false;
  bool _removed = false;
  Timer? _holdTimer;
  Timer? _removeTimer;

  @override
  void initState() {
    super.initState();
    // 停留 3.5 秒後開始淡出（3–5 秒區間）
    _holdTimer = Timer(const Duration(milliseconds: 3500), _startFadeOut);
  }

  void _startFadeOut() {
    if (_fadingOut || !mounted) return;
    setState(() => _fadingOut = true);
    _removeTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted) setState(() => _removed = true);
    });
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _removeTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (!_removed)
          Positioned.fill(
            child: GestureDetector(
              onTap: _startFadeOut,
              child: AnimatedOpacity(
                opacity: _fadingOut ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 420),
                curve: Curves.easeOut,
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFEEF6FF), Colors.white],
                    ),
                  ),
                  child: SafeArea(
                    child: Column(
                      children: [
                        const Spacer(flex: 2),
                        Image.asset(
                          'assets/fbus_brand.png',
                          width: 280,
                          fit: BoxFit.contain,
                        ),
                        const Spacer(flex: 2),
                        Text(
                          '輕觸任意處略過',
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade500,
                          ),
                        ),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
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
  final double? boardLat;
  final double? boardLon;
  final int walkMinutes; // 走到上車站分鐘
  final String alightName; // 下車站
  final int rideStops; // 共坐站數
  const TripPlan({
    required this.route,
    required this.directionLabel,
    required this.etaLabel,
    required this.boardName,
    this.boardLat,
    this.boardLon,
    required this.walkMinutes,
    required this.alightName,
    required this.rideStops,
  });

  factory TripPlan.fromJson(Map<String, dynamic> j) => TripPlan(
        route: j['route'] as String? ?? '',
        directionLabel: j['directionLabel'] as String? ?? '',
        etaLabel: j['etaLabel'] as String? ?? '暫無資料',
        boardName: j['boardName'] as String? ?? '',
        boardLat: (j['boardLat'] as num?)?.toDouble(),
        boardLon: (j['boardLon'] as num?)?.toDouble(),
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
  GoogleMapController? _mapController;
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _destController = TextEditingController();
  Timer? _searchTimer;

  // 圓形編號標記快取（與網頁版 tbus 相同的藍／紅圓點＋綠點起點）
  final Map<String, BitmapDescriptor> _markerIcons = {};
  BitmapDescriptor? _meIcon;

  LatLng _myPos = fallbackPos;
  bool _usingFallback = true; // 是否用預設位置（定位失敗）
  String? _customOriginName; // 使用者從全市搜尋切換的起點站名（null 表示真實定位／預設位置）
  String _status = '定位中…';
  bool _loading = false;
  String? _error;
  List<BusStop> _stops = [];
  int _selectedIdx = 0;
  bool _cardCollapsed = false;
  bool _cardClosed = false;
  // 上下欄自動收合與大頭針鎖定狀態（未鎖定時點地圖會自動收合上下欄）
  bool _panelsCollapsed = false;
  bool _panelsPinned = false;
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
    _prepareMarkerIcons();
    _init();
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _mapController?.dispose();
    _searchController.dispose();
    _destController.dispose();
    super.dispose();
  }

  // 安全移動 Google 地圖相機
  void _moveMap(LatLng target, double zoom) {
    _mapController?.animateCamera(CameraUpdate.newLatLngZoom(target, zoom));
  }

  // 收起鍵盤
  void _dismissKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  // 預先繪製圓形編號標記（1~maxStops 的藍／紅兩套）與綠色起點圓點
  Future<void> _prepareMarkerIcons() async {
    final me = await _drawDotIcon(const Color(0xFF1A9E54), size: 22);
    final icons = <String, BitmapDescriptor>{};
    for (var i = 1; i <= maxStops; i++) {
      icons['n_$i'] =
          await _drawNumberPinIcon('$i', const Color(0xFF1463C3));
      icons['s_$i'] =
          await _drawNumberPinIcon('$i', const Color(0xFFD93A2B));
    }
    if (!mounted) return;
    setState(() {
      _meIcon = me;
      _markerIcons.addAll(icons);
    });
  }

  // 繪製起點綠點（白框）
  Future<BitmapDescriptor> _drawDotIcon(Color color, {double size = 22}) async {
    const scale = 3.0;
    final px = size * scale;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final center = Offset(px / 2, px / 2);
    canvas.drawCircle(
        center, px / 2, Paint()..color = Colors.white);
    canvas.drawCircle(
        center, px / 2 - 3 * scale, Paint()..color = color);
    final img = await recorder.endRecording().toImage(px.round(), px.round());
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(
      data!.buffer.asUint8List(),
      imagePixelRatio: scale,
    );
  }

  // 繪製站牌圓形編號標記（白框＋白字）
  Future<BitmapDescriptor> _drawNumberPinIcon(String label, Color color) async {
    const size = 34.0;
    const scale = 3.0;
    final px = size * scale;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final center = Offset(px / 2, px / 2);
    canvas.drawCircle(center, px / 2, Paint()..color = Colors.white);
    canvas.drawCircle(center, px / 2 - 2.5 * scale, Paint()..color = color);
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 16 * scale,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
    final img = await recorder.endRecording().toImage(px.round(), px.round());
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(
      data!.buffer.asUint8List(),
      imagePixelRatio: scale,
    );
  }

  // 建立 Google Maps 標記集合
  Set<Marker> _buildMarkers() {
    final markers = <Marker>{
      Marker(
        markerId: const MarkerId('origin'),
        position: _myPos,
        anchor: const Offset(0.5, 0.5),
        icon: _meIcon ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
        infoWindow: InfoWindow(title: _customOriginName ?? '你在這裡'),
        zIndexInt: 2,
      ),
    };
    for (var i = 0; i < _stops.length; i++) {
      final stop = _stops[i];
      final selected = i == _selectedIdx;
      final iconKey = '${selected ? 's' : 'n'}_${i + 1}';
      markers.add(
        Marker(
          markerId: MarkerId('stop_$i'),
          position: stop.pos,
          anchor: const Offset(0.5, 0.5),
          icon: _markerIcons[iconKey] ??
              BitmapDescriptor.defaultMarkerWithHue(
                selected
                    ? BitmapDescriptor.hueRed
                    : BitmapDescriptor.hueAzure,
              ),
          infoWindow: InfoWindow(title: '${i + 1}. ${stop.name}'),
          zIndexInt: selected ? 3 : 1,
          onTap: () => setState(() {
            _selectedIdx = i;
            _cardClosed = false;
            _routeStopsTitle = null;
          }),
        ),
      );
    }
    return markers;
  }

  // 先定位，再查附近公車
  Future<void> _init() async {
    await _locate();
    await _load();
  }

  // 回到我的位置：清除自訂起點、重新定位並重載；若下欄有目的地則自動重算方案
  Future<void> _resetToMyLocation() async {
    setState(() {
      _customOriginName = null;
    });
    await _locate();
    await _load();
    if (_destController.text.trim().isNotEmpty) {
      await _findPlan();
    } else if (mounted) {
      setState(() {
        _plans = [];
        _planMessage = null;
      });
    }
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
        if (!mounted) return;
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
      if (!mounted) return;
      setState(() {
        _myPos = LatLng(pos.latitude, pos.longitude);
        _usingFallback = false;
        _status = '定位精度約 ${pos.accuracy.round()} 公尺';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _moveMap(_myPos, 16);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _usingFallback = true;
        _status = '定位失敗，先用中國醫藥大學附近';
      });
    }
  }

  // 起訖規劃：輸入目的地站名，代理算直達方案（搭哪條、哪站上、哪站下）
  Future<void> _findPlan() async {
    _dismissKeyboard();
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
      Map<String, dynamic>? data;
      try {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        if (decoded is Map<String, dynamic>) data = decoded;
      } catch (_) {}
      if (data?['error'] != null) {
        if (!mounted) return;
        setState(() {
          _planLoading = false;
          _planMessage = data!['error'].toString();
        });
        return;
      }
      if (res.statusCode != 200 || data == null) {
        throw Exception('代理回應 ${res.statusCode}');
      }
      final plans = (data['plans'] as List? ?? [])
          .map((e) => TripPlan.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
      if (!mounted) return;
      setState(() {
        _plans = plans;
        // 無直達或找不到站牌時顯示代理給的說明
        _planMessage = plans.isEmpty
            ? (data!['message'] as String? ?? '附近沒有直達車')
            : null;
        _planLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _planLoading = false;
        _planMessage = '規劃失敗：$msg';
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
      if (!mounted) return;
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
        if (!mounted) return;
        setState(() => _status = '查詢失敗，自動重試中…');
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        if (!mounted) return;
        return _load(isRetry: true);
      }
      if (!mounted) return;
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
      final uid = eta['StopUID'] as String?;
      if (uid == null) continue;
      etaByStop.putIfAbsent(uid, () => []).add(eta);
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
        final List<Map<String, dynamic>?> etas =
            etaByStop[stop['StopUID']] ?? const [null];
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
      if (res.statusCode != 200) throw Exception('代理回應 ${res.statusCode}');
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
      if (!mounted) return;
      setState(() => _routeStops = names.isEmpty ? ['查無站序'] : names);
    } catch (e) {
      if (!mounted) return;
      setState(() => _routeStops = ['站序查詢失敗，請再點一次']);
    }
  }

  // 全市站名搜尋：打「市政府」找全台中站牌，點結果跳過去
  Future<void> _searchCitywide(String q) async {
    try {
      final uri = Uri.parse('$apiBase/api/search-station?q=${Uri.encodeComponent(q)}');
      final res = await http.get(uri).timeout(const Duration(seconds: 25));
      if (res.statusCode != 200) return;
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
      _dismissKeyboard();
      final pos = (picked['StationPosition'] as Map).cast<String, dynamic>();
      final pickedName = (picked['StationName'] as Map?)?['Zh_tw'] as String?;
      setState(() {
        _myPos = LatLng((pos['PositionLat'] as num).toDouble(),
            (pos['PositionLon'] as num).toDouble());
        _usingFallback = false;
        _customOriginName = pickedName;
        _searchController.clear();
        if (_destController.text.trim().isEmpty) {
          _plans = [];
          _planMessage = null;
        }
      });
      _moveMap(_myPos, 16);
      await _load();
      // 若下欄已填目的地，自動以新起點重算方案
      if (_destController.text.trim().isNotEmpty) {
        await _findPlan();
      }
    } catch (_) {
      // 搜尋失敗就維持附近清單
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _stops.isEmpty ? null : _stops[_selectedIdx.clamp(0, _stops.length - 1)];
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _dismissKeyboard,
      child: Scaffold(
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
            icon: Icon(
              _panelsPinned ? Icons.push_pin : Icons.push_pin_outlined,
              color: _panelsPinned ? const Color(0xFF1463C3) : null,
            ),
            tooltip: _panelsPinned
                ? '已鎖定上下欄（點選解除自動收合）'
                : '點地圖會自動收合上下欄（點選大頭針鎖定）',
            onPressed: () {
              setState(() {
                _panelsPinned = !_panelsPinned;
                if (_panelsPinned) _panelsCollapsed = false;
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.my_location),
            tooltip: '回到我的位置',
            onPressed: _resetToMyLocation,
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
          // 上方控制區（搜尋、規劃、方案、狀態）：未鎖定時點地圖會平滑收合
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _panelsCollapsed
                ? const SizedBox.shrink()
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
          // 搜尋列：站名查全市、純數字路線號碼只篩附近
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: SearchBar(
              controller: _searchController,
              hintText: '搜尋全市站名或附近路線，例如 市政府、700',
              leading: const Icon(Icons.search),
              textInputAction: TextInputAction.search,
              trailing: _searchController.text.isEmpty
                  ? null
                  : [
                      IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: '清除',
                        onPressed: () {
                          _searchTimer?.cancel();
                          setState(() => _searchController.clear());
                        },
                      ),
                    ],
              onSubmitted: (value) {
                _searchTimer?.cancel();
                _dismissKeyboard();
                final q = value.trim();
                if (q.length >= 2 && !RegExp(r'^\d+$').hasMatch(q)) {
                  _searchCitywide(q);
                }
              },
              onChanged: (value) {
                setState(() {});
                _searchTimer?.cancel();
                final q = value.trim();
                // 純數字（例如 700、12）只篩選附近路線，不跳全市站名搜尋
                if (q.length < 2 || RegExp(r'^\d+$').hasMatch(q)) return;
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
                    decoration: InputDecoration(
                      hintText: '要去哪裡？例如 中友百貨',
                      prefixIcon: const Icon(Icons.flag),
                      suffixIcon: _destController.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              tooltip: '清除',
                              onPressed: () =>
                                  setState(() => _destController.clear()),
                            ),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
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
          // 方案提示訊息（可關閉）
          if (_planMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(_planMessage!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: '關閉',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _planMessage = null),
                  ),
                ],
              ),
            ),
          // 方案卡片：列在地圖上方，可關閉、點選連動地圖至上車站
          if (_plans.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '直達方案（共 ${_plans.length} 筆）・點選看上車站',
                      style: Theme.of(context)
                          .textTheme
                          .labelMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => setState(() {
                      _plans = [];
                      _planMessage = null;
                    }),
                    icon: const Icon(Icons.close, size: 16),
                    label: const Text('關閉'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.builder(
                shrinkWrap: true,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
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
                      trailing: const Icon(Icons.place, size: 18),
                      onTap: () {
                        if (p.boardLat != null && p.boardLon != null) {
                          _moveMap(LatLng(p.boardLat!, p.boardLon!), 17);
                        }
                        final idx =
                            _stops.indexWhere((s) => s.name == p.boardName);
                        if (idx >= 0) {
                          setState(() {
                            _selectedIdx = idx;
                            _cardClosed = false;
                            _routeStopsTitle = null;
                          });
                        }
                      },
                    ),
                  );
                },
              ),
            ),
          ],
          // 自訂起點提示列（附一鍵回到我的位置）
          if (_customOriginName != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 12, 0),
              child: Row(
                children: [
                  const Icon(Icons.location_on,
                      size: 16, color: Color(0xFF1A9E54)),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '目前起點：$_customOriginName',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: const Color(0xFF1A9E54),
                            fontWeight: FontWeight.bold,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _resetToMyLocation,
                    icon: const Icon(Icons.my_location, size: 16),
                    label: const Text('回到我的位置'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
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
                    ],
                  ),
          ),
          // 地圖＋浮動卡
          Expanded(
            flex: 5,
            child: Stack(
              children: [
                GoogleMap(
                  initialCameraPosition:
                      CameraPosition(target: _myPos, zoom: 16),
                  onMapCreated: (controller) => _mapController = controller,
                  onTap: (_) {
                    _dismissKeyboard();
                    if (!_panelsPinned && !_panelsCollapsed) {
                      setState(() => _panelsCollapsed = true);
                    }
                  },
                  onCameraMoveStarted: _dismissKeyboard,
                  markers: _buildMarkers(),
                  myLocationEnabled: false,
                  myLocationButtonEnabled: false,
                  mapToolbarEnabled: false,
                  zoomControlsEnabled: false,
                  compassEnabled: true,
                ),
                // 上下欄收合時，在地圖上方顯示精巧「展開搜尋・規劃」膠囊
                if (_panelsCollapsed)
                  Positioned(
                    top: 10,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Material(
                        elevation: 4,
                        borderRadius: BorderRadius.circular(24),
                        color: Colors.white.withValues(alpha: 0.94),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () => setState(() => _panelsCollapsed = false),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(
                                horizontal: 16, vertical: 8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.search,
                                    size: 18, color: Color(0xFF1463C3)),
                                SizedBox(width: 6),
                                Text(
                                  '展開搜尋・規劃',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF16202A),
                                  ),
                                ),
                                SizedBox(width: 4),
                                Icon(Icons.keyboard_arrow_down,
                                    size: 18, color: Color(0xFF1463C3)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // 上下欄收合且浮動卡關閉時，在地圖底部顯示「展開附近站牌清單」膠囊
                if (_panelsCollapsed && (selected == null || _cardClosed))
                  Positioned(
                    bottom: 14,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Material(
                        elevation: 4,
                        borderRadius: BorderRadius.circular(24),
                        color: Colors.white.withValues(alpha: 0.94),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () => setState(() => _panelsCollapsed = false),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.directions_bus,
                                    size: 18, color: Color(0xFF1463C3)),
                                const SizedBox(width: 6),
                                Text(
                                  '附近 ${_stops.length} 站清單',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Color(0xFF16202A),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(Icons.keyboard_arrow_up,
                                    size: 18, color: Color(0xFF1463C3)),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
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
                                  : Builder(builder: (context) {
                                      final q = _searchController.text.trim();
                                      final filtered = q.isEmpty
                                          ? selected.routes
                                          : selected.routes
                                              .where((r) =>
                                                  r.routeName.contains(q))
                                              .toList();
                                      if (filtered.isEmpty) {
                                        return ListTile(
                                          dense: true,
                                          title: Text('此站無符合「$q」的路線'),
                                        );
                                      }
                                      return ListView(
                                        shrinkWrap: true,
                                        children: [
                                          for (final r in filtered)
                                            _routeTile(r, selected.name),
                                        ],
                                      );
                                    }),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // 附近站牌清單（收合時隱藏，讓地圖撐滿全畫面）
          if (!_panelsCollapsed)
            Expanded(
              flex: 4,
              child: ListView.builder(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                        _moveMap(stop.pos, 16);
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
          // 鍵盤開啟時貼在鍵盤正上方的中文工具列：附簡短說明與「完成」收鍵盤按鈕
          if (keyboardOpen)
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                border: Border(
                  top: BorderSide(
                    color: Theme.of(context).dividerColor,
                  ),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '點地圖或按「完成」收起鍵盤，按鍵盤「搜尋」直接查詢',
                      style: Theme.of(context).textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: _dismissKeyboard,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text(
                      '完成',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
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
