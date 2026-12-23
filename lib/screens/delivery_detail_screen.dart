import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'delivery_completed_screen.dart';

class DeliveryDetailScreen extends StatefulWidget {
  final Map<String, dynamic> delivery;

  const DeliveryDetailScreen({super.key, required this.delivery});

  @override
  State<DeliveryDetailScreen> createState() => _DeliveryDetailScreenState();
}

class _DeliveryDetailScreenState extends State<DeliveryDetailScreen> {
  late Map<String, dynamic> _data;
  bool _loading = false;
  Uint8List? _proofBytes;
  String? _proofName;
  final _notesCtrl = TextEditingController();
  StreamSubscription<Position>? _gpsSub;

  final MapController _mapController = MapController();
  LatLng? _courierPos;
  double _courierHeading = 0;
  double _courierSpeedKmh = 0;
  LatLng? _pickupPos;
  LatLng? _dropoffPos;

  List<LatLng> _activeRoutePoints = [];
  List<LatLng> _secondaryRoutePoints = [];
  double? _routeDistanceKm;
  int? _routeDurationMin;
  bool _loadingRoute = true;

  String? _nextInstruction;
  double? _nextStepDistanceM;
  String _nextManeuverType = 'straight';
  String _nextManeuverModifier = '';

  bool _followCourier = true;
  bool _expandMap = false;
  DateTime? _lastRouteFetchAt;

  @override
  void initState() {
    super.initState();
    _data = Map<String, dynamic>.from(widget.delivery);
    _initMapAndRoute();

    final st = _data['status']?.toString() ?? '';
    if (st == 'picking_up' || st == 'delivering') {
      _syncFirestoreTracking(status: st);
      _startLiveGpsSync();
    }
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _handleApiFailure(Map<String, dynamic> res, String fallbackMessage) {
    final msg = res['message']?.toString() ?? fallbackMessage;
    final code = res['statusCode'];

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: AppColors.danger,
        behavior: SnackBarBehavior.floating,
      ),
    );

    if (code == 409 || code == 404) {
      _gpsSub?.cancel();
      Future.delayed(const Duration(milliseconds: 900), () {
        if (mounted) Navigator.pop(context);
      });
    }
  }

  double? _extractCoord(List<String> keys) {
    for (final k in keys) {
      final raw = _data[k];
      if (raw != null) {
        final val = double.tryParse(raw.toString().trim());
        if (val != null && val != 0 && val.abs() <= 180) return val;
      }
      for (final parent in ['order', 'delivery', 'shop', 'customer']) {
        if (_data[parent] is Map && (_data[parent] as Map)[k] != null) {
          final val = double.tryParse((_data[parent] as Map)[k].toString().trim());
          if (val != null && val != 0 && val.abs() <= 180) return val;
        }
      }
    }
    return null;
  }

  List<String> _buildAddressQueries(String raw) {
    final rawParts = raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final cleanParts = <String>[];
    for (final part in rawParts) {
      final p = part
          .replaceAll(RegExp(r'\b(?:RT|RW)\.?\s*\d+(?=\s|$)', caseSensitive: false), ' ')
          .replaceAll(RegExp(r'\bDusun\s+[IVX0-9]+(?=\s|$)', caseSensitive: false), ' ')
          .replaceAll(RegExp(r'\b(?:Blok\s*[A-Z0-9]+|Lt\.?\s*\d+)(?=\s|$)', caseSensitive: false), ' ')
          .replaceAll(
            RegExp(
              r'\b(?:No|Nomor|Gg|Gang|Lr|Lorong|Kel|Kelurahan|Kec|Kecamatan|Kab|Kabupaten|Kota|Desa|Ds|ujung)\.?(?=\s|$)',
              caseSensitive: false,
            ),
            ' ',
          )
          .replaceAll(RegExp(r'\b\d{5}\b'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

      if (p.isNotEmpty &&
          RegExp(r'[a-zA-Z]').hasMatch(p) &&
          !RegExp(r'^(dekat|dpn|depan|seberang|samping|belakang)\b', caseSensitive: false)
              .hasMatch(p)) {
        cleanParts.add(p);
      }
    }

    final queries = <String>{};
    final count = cleanParts.length;
    if (count > 0) {
      queries.add(cleanParts.join(', '));
      if (count >= 4) {
        queries.add('${cleanParts[0]}, ${cleanParts[count - 3]}, ${cleanParts[count - 2]}');
      }
      if (count >= 3) {
        queries.add('${cleanParts[0]}, ${cleanParts[count - 2]}');
      }
      for (var i = 1; i < count; i++) {
        final sub = cleanParts.sublist(i);
        if (sub.length >= 2) {
          queries.add(sub.join(', '));
        }
      }
    }

    return queries.where((q) => q.trim().length > 3).toList();
  }

  Future<LatLng?> _geocodeAddress(String address) async {
    final raw = address.trim();
    if (raw.isEmpty || raw == '-') return null;

    final queries = _buildAddressQueries(raw);

    for (final q in queries) {
      try {
        final uri = Uri.parse(
          'https://photon.komoot.io/api/?q=${Uri.encodeComponent(q)}&limit=3',
        );
        final res = await http.get(uri, headers: {
          'User-Agent': 'KebunKitaKurirApp/1.0',
        }).timeout(const Duration(seconds: 6));

        if (res.statusCode == 200) {
          final json = jsonDecode(res.body);
          final features = json['features'];
          if (features is List) {
            for (final f in features) {
              final cc = (f['properties']?['countrycode'] ?? '').toString().toUpperCase();
              final coords = f['geometry']?['coordinates'];
              if (cc == 'ID' && coords is List && coords.length >= 2) {
                // GeoJSON Photon urutannya [lng, lat]
                final lon = double.tryParse(coords[0].toString());
                final lat = double.tryParse(coords[1].toString());
                if (lat != null && lon != null) return LatLng(lat, lon);
              }
            }
          }
        }
      } catch (_) {}
    }
    return null;
  }

  Future<void> _initMapAndRoute() async {
    setState(() => _loadingRoute = true);

    final double? pLat = _extractCoord(['pickup_lat', 'origin_lat', 'shop_lat', 'lat_jemput']);
    final double? pLng = _extractCoord(['pickup_lng', 'pickup_lon', 'origin_lng', 'shop_lng', 'lng_jemput']);
    final double? dLat = _extractCoord(['dropoff_lat', 'destination_lat', 'delivery_lat', 'customer_lat', 'lat_antar']);
    final double? dLng = _extractCoord(['dropoff_lng', 'dropoff_lon', 'destination_lng', 'delivery_lng', 'customer_lng', 'lng_antar']);

    final pickupAddr = _data['pickup_address']?.toString() ?? '';
    final dropoffAddr = _data['dropoff_address']?.toString() ?? '';

    LatLng? pickup = (pLat != null && pLng != null)
        ? LatLng(pLat, pLng)
        : await _geocodeAddress(pickupAddr);
    LatLng? dropoff = (dLat != null && dLng != null)
        ? LatLng(dLat, dLng)
        : await _geocodeAddress(dropoffAddr);

    final bool pickupUnresolved = pickup == null;
    final bool dropoffUnresolved = dropoff == null;

    pickup ??= const LatLng(3.5590, 98.6503);
    dropoff ??= const LatLng(3.5896, 98.6738);

    LatLng? courier;
    double heading = 0;
    try {
      LocationPermission perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.always || perm == LocationPermission.whileInUse) {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 5),
          ),
        );
        courier = LatLng(pos.latitude, pos.longitude);
        if (pos.heading > 0) heading = pos.heading;
      }
    } catch (_) {
      final cLat = _extractCoord(['current_lat', 'courier_lat']);
      final cLng = _extractCoord(['current_lng', 'courier_lng']);
      if (cLat != null && cLng != null) {
        courier = LatLng(cLat, cLng);
      }
    }

    if (!mounted) return;
    setState(() {
      _pickupPos = pickup;
      _dropoffPos = dropoff;
      _courierPos = courier;
      _courierHeading = heading;
    });

    if ((pickupUnresolved || dropoffUnresolved) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            pickupUnresolved && dropoffUnresolved
                ? 'Koordinat jemput & tujuan belum tersedia, menggunakan titik perkiraan.'
                : pickupUnresolved
                    ? 'Titik kebun penjemputan memakai koordinat perkiraan.'
                    : 'Titik alamat pembeli memakai koordinat perkiraan.',
          ),
          backgroundColor: AppColors.warningText,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    }

    await _fetchNavigationRoutes(fitCamera: true);
  }

  Future<dynamic> _queryOsrmSegment(LatLng from, LatLng to) async {
    final coordString = '${from.longitude},${from.latitude};${to.longitude},${to.latitude}';
    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/$coordString?overview=full&geometries=geojson&steps=true',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final json = jsonDecode(res.body);
        if (json['routes'] is List && (json['routes'] as List).isNotEmpty) {
          final route = json['routes'][0];
          final coords = route['geometry']['coordinates'] as List;
          final points = coords
              .map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
              .toList();

          String? instruction;
          double? stepDist;
          String maneuverType = 'straight';
          String maneuverMod = '';

          final legs = route['legs'] as List?;
          if (legs != null && legs.isNotEmpty) {
            final steps = legs[0]['steps'] as List?;
            if (steps != null && steps.isNotEmpty) {
              Map<String, dynamic> targetStep = Map<String, dynamic>.from(steps[0]);
              if (steps.length > 1 && ((targetStep['distance'] as num?)?.toDouble() ?? 0) < 15) {
                targetStep = Map<String, dynamic>.from(steps[1]);
              }
              final maneuver = targetStep['maneuver'] as Map<String, dynamic>? ?? {};
              maneuverType = maneuver['type']?.toString() ?? 'straight';
              maneuverMod = maneuver['modifier']?.toString() ?? '';
              final roadName = targetStep['name']?.toString() ?? '';
              stepDist = (targetStep['distance'] as num?)?.toDouble();
              instruction = _formatIndonesianInstruction(maneuverType, maneuverMod, roadName);
            }
          }

          return {
            'points': points,
            'distanceKm': (route['distance'] as num).toDouble() / 1000.0,
            'durationMin': ((route['duration'] as num).toDouble() / 60.0).ceil().clamp(1, 240),
            'instruction': instruction,
            'stepDistanceM': stepDist,
            'maneuverType': maneuverType,
            'maneuverMod': maneuverMod,
          };
        }
      }
    } catch (_) {}
    return null;
  }

  String _formatIndonesianInstruction(String type, String modifier, String roadName) {
    final roadSuffix = roadName.trim().isNotEmpty ? ' ke $roadName' : '';
    if (type == 'arrive') {
      return 'Tiba di titik tujuan$roadSuffix';
    }
    if (type == 'roundabout' || type == 'rotary') {
      return 'Masuk bundaran$roadSuffix';
    }
    if (type == 'uturn' || modifier == 'uturn') {
      return 'Putar balik$roadSuffix';
    }
    switch (modifier) {
      case 'left':
        return 'Belok kiri$roadSuffix';
      case 'sharp left':
        return 'Belok tajam ke kiri$roadSuffix';
      case 'slight left':
        return 'Ambil jalur kiri$roadSuffix';
      case 'right':
        return 'Belok kanan$roadSuffix';
      case 'sharp right':
        return 'Belok tajam ke kanan$roadSuffix';
      case 'slight right':
        return 'Ambil jalur kanan$roadSuffix';
      default:
        return roadName.trim().isNotEmpty ? 'Lurus terus di $roadName' : 'Lurus mengikuti jalur';
    }
  }

  Future<void> _fetchNavigationRoutes({bool fitCamera = false}) async {
    if (_pickupPos == null || _dropoffPos == null) return;
    _lastRouteFetchAt = DateTime.now();

    final status = _data['status']?.toString() ?? 'pending';

    LatLng activeStart;
    LatLng activeEnd;
    bool hasSecondaryLeg = false;

    if (status == 'picking_up') {
      activeStart = _courierPos ?? _pickupPos!;
      activeEnd = _pickupPos!;
      hasSecondaryLeg = true;
    } else if (status == 'delivering') {
      activeStart = _courierPos ?? _pickupPos!;
      activeEnd = _dropoffPos!;
    } else {
      activeStart = _pickupPos!;
      activeEnd = _dropoffPos!;
    }

    final primaryRes = await _queryOsrmSegment(activeStart, activeEnd);
    dynamic secondaryRes;
    if (hasSecondaryLeg) {
      secondaryRes = await _queryOsrmSegment(_pickupPos!, _dropoffPos!);
    }

    if (!mounted) return;

    if (primaryRes != null) {
      final pts = primaryRes['points'] as List<LatLng>;
      setState(() {
        _activeRoutePoints = pts;
        _secondaryRoutePoints = secondaryRes != null
            ? (secondaryRes['points'] as List<LatLng>)
            : (hasSecondaryLeg ? [_pickupPos!, _dropoffPos!] : []);
        _routeDistanceKm = primaryRes['distanceKm'] as double;
        _routeDurationMin = primaryRes['durationMin'] as int;
        _nextInstruction = primaryRes['instruction'] as String?;
        _nextStepDistanceM = primaryRes['stepDistanceM'] as double?;
        _nextManeuverType = primaryRes['maneuverType'] as String? ?? 'straight';
        _nextManeuverModifier = primaryRes['maneuverMod'] as String? ?? '';
        _loadingRoute = false;
      });

      if (fitCamera) {
        _fitMapBounds([...pts, if (_courierPos != null) _courierPos!]);
      } else if (_followCourier && _courierPos != null) {
        _centerOnCourier();
      }
      return;
    }

    final fallbackPts = [activeStart, activeEnd];
    final dist = const Distance().as(LengthUnit.Kilometer, activeStart, activeEnd);
    setState(() {
      _activeRoutePoints = fallbackPts;
      _secondaryRoutePoints = hasSecondaryLeg ? [_pickupPos!, _dropoffPos!] : [];
      _routeDistanceKm = dist;
      _routeDurationMin = (dist * 3).ceil().clamp(2, 90);
      _nextInstruction = status == 'picking_up'
          ? 'Menuju lokasi kebun penjual'
          : 'Menuju alamat pengantaran pembeli';
      _nextStepDistanceM = dist * 1000;
      _loadingRoute = false;
    });

    if (fitCamera) {
      _fitMapBounds(fallbackPts);
    }
  }

  void _fitMapBounds(List<LatLng> pts) {
    final allPts = <LatLng>[
      ...pts,
      if (_courierPos != null) _courierPos!,
      if (_pickupPos != null) _pickupPos!,
      if (_dropoffPos != null) _dropoffPos!,
    ];
    if (allPts.isEmpty) return;

    setState(() => _followCourier = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        final bounds = LatLngBounds.fromPoints(allPts);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(44, 68, 44, 44),
          ),
        );
      } catch (_) {}
    });
  }

  void _centerOnCourier() {
    final target = _courierPos ?? _pickupPos;
    if (target == null) return;
    setState(() => _followCourier = true);
    try {
      _mapController.move(target, 16.2);
    } catch (_) {}
  }

  double _computeBearing(LatLng from, LatLng to) {
    final lat1 = from.latitude * math.pi / 180.0;
    final lat2 = to.latitude * math.pi / 180.0;
    final dLon = (to.longitude - from.longitude) * math.pi / 180.0;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    final brng = math.atan2(y, x) * 180.0 / math.pi;
    return (brng + 360.0) % 360.0;
  }

  Future<void> _syncFirestoreTracking({
    required String status,
    double? lat,
    double? lng,
    double speed = 0,
    double? heading,
  }) async {
    try {
      final trackingCode = _data['tracking_code']?.toString() ?? '';
      if (trackingCode.isEmpty) return;

      final savedUser = await ApiService.getSavedUser();
      final courierId = savedUser?['id'] ?? _data['courier_id'] ?? 0;
      final courierName = savedUser?['name']?.toString() ?? 'Mitra Kurir';

      double finalLat = lat ??
          _courierPos?.latitude ??
          _extractCoord(['current_lat', 'pickup_lat']) ??
          3.5590;
      double finalLng = lng ??
          _courierPos?.longitude ??
          _extractCoord(['current_lng', 'pickup_lng']) ??
          98.6503;

      if (lat == null || lng == null) {
        try {
          final pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 5),
            ),
          );
          finalLat = pos.latitude;
          finalLng = pos.longitude;
          speed = pos.speed;
          if (pos.heading > 0) heading = pos.heading;
        } catch (_) {}
      }

      final newPos = LatLng(finalLat, finalLng);
      double computedHeading = _courierHeading;
      if (heading != null && heading > 0) {
        computedHeading = heading;
      } else if (_courierPos != null &&
          const Distance().as(LengthUnit.Meter, _courierPos!, newPos) > 3) {
        computedHeading = _computeBearing(_courierPos!, newPos);
      }

      if (mounted) {
        setState(() {
          _courierPos = newPos;
          _courierHeading = computedHeading;
          _courierSpeedKmh = (speed > 0 ? speed * 3.6 : 0);
        });
        if (_followCourier) {
          try {
            _mapController.move(newPos, _mapController.camera.zoom);
          } catch (_) {}
        }
      }

      await FirebaseFirestore.instance
          .collection('active_deliveries')
          .doc(trackingCode)
          .set({
        'courier_id': courierId,
        'courier_name': courierName,
        'delivery_id': _data['id'],
        'latitude': finalLat,
        'longitude': finalLng,
        'heading': computedHeading,
        'speed': speed,
        'status': status,
        'tracking_code': trackingCode,
        'updated_at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Firestore sync error: $e');
    }
  }

  void _startLiveGpsSync() {
    _gpsSub?.cancel();
    try {
      _gpsSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          distanceFilter: 10,
        ),
      ).listen((pos) {
        final st = _data['status']?.toString() ?? 'delivering';
        if (st == 'picking_up' || st == 'delivering') {
          _syncFirestoreTracking(
            status: st,
            lat: pos.latitude,
            lng: pos.longitude,
            speed: pos.speed,
            heading: pos.heading,
          );

          final now = DateTime.now();
          if (_lastRouteFetchAt == null ||
              now.difference(_lastRouteFetchAt!).inSeconds >= 12) {
            _fetchNavigationRoutes(fitCamera: false);
          }
        }
      });
    } catch (_) {}
  }

  int _stepIndex(String status) {
    switch (status) {
      case 'pending':
        return 0;
      case 'picking_up':
        return 1;
      case 'delivering':
        return 2;
      case 'completed':
        return 3;
      default:
        return 0;
    }
  }

  Future<void> _openExternalRoute(String status) async {
    final origin = _courierPos != null
        ? '${_courierPos!.latitude},${_courierPos!.longitude}'
        : (_pickupPos != null
            ? '${_pickupPos!.latitude},${_pickupPos!.longitude}'
            : Uri.encodeComponent(_data['pickup_address']?.toString() ?? ''));

    final targetLatLng = status == 'picking_up' ? _pickupPos : _dropoffPos;
    final destination = targetLatLng != null
        ? '${targetLatLng.latitude},${targetLatLng.longitude}'
        : Uri.encodeComponent(
            status == 'picking_up'
                ? (_data['pickup_address']?.toString() ?? '')
                : (_data['dropoff_address']?.toString() ?? ''),
          );

    final url = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&origin=$origin&destination=$destination&travelmode=driving',
    );
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  Future<void> _openMapsAddress(String address, LatLng? coords) async {
    final query = coords != null
        ? '${coords.latitude},${coords.longitude}'
        : Uri.encodeComponent(address);
    final url = Uri.parse('https://www.google.com/maps/search/?api=1&query=$query');
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  Future<void> _callPhone(String phone) async {
    final clean = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (clean.isEmpty) return;
    await launchUrl(Uri.parse('tel:$clean'));
  }

  Future<void> _acceptOrder() async {
    setState(() => _loading = true);
    final res = await ApiService.acceptDelivery(_data['id']);
    if (!mounted) return;
    setState(() => _loading = false);

    if (res['success'] == true) {
      setState(() {
        _data = Map<String, dynamic>.from(
          res['delivery'] ?? {..._data, 'status': 'picking_up'},
        );
      });
      await _syncFirestoreTracking(status: 'picking_up');
      await _fetchNavigationRoutes(fitCamera: true);
      _startLiveGpsSync();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Order diambil! Navigasi menuju kebun penjemputan aktif.'),
          backgroundColor: AppColors.primary,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else {
      _handleApiFailure(res, 'Gagal mengambil order.');
    }
  }

  Future<void> _advanceToDelivering() async {
    setState(() => _loading = true);
    double? lat;
    double? lng;
    double speed = 0;
    double heading = _courierHeading;
    try {
      final pos = await Geolocator.getCurrentPosition();
      lat = pos.latitude;
      lng = pos.longitude;
      speed = pos.speed;
      if (pos.heading > 0) heading = pos.heading;
    } catch (_) {}

    final res = await ApiService.updateDeliveryStatus(
      _data['id'],
      'delivering',
      lat: lat,
      lng: lng,
    );
    if (!mounted) return;
    setState(() => _loading = false);

    if (res['success'] == true) {
      setState(() {
        _data = Map<String, dynamic>.from(
          res['delivery'] ?? {..._data, 'status': 'delivering'},
        );
      });
      await _syncFirestoreTracking(
        status: 'delivering',
        lat: lat,
        lng: lng,
        speed: speed,
        heading: heading,
      );
      await _fetchNavigationRoutes(fitCamera: true);
      _startLiveGpsSync();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tanaman dijemput! Rute dialihkan menuju alamat pembeli.'),
          backgroundColor: AppColors.primary,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else {
      _handleApiFailure(res, 'Gagal memperbarui status pengantaran.');
    }
  }

  Future<void> _pickProofPhoto(ImageSource source) async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: source, imageQuality: 75);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    setState(() {
      _proofBytes = bytes;
      _proofName = picked.name;
    });
  }

  Future<void> _submitComplete() async {
    if (_proofBytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Unggah foto bukti tanaman diterima pembeli terlebih dahulu.'),
          backgroundColor: AppColors.danger,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    setState(() => _loading = true);
    final res = await ApiService.completeDelivery(
      deliveryId: _data['id'],
      imageBytes: _proofBytes!,
      fileName: _proofName ?? 'bukti_kebunkita.jpg',
      notes: _notesCtrl.text.trim(),
    );
    if (!mounted) return;
    setState(() => _loading = false);

    if (res['success'] == true) {
      _gpsSub?.cancel();
      final updated = Map<String, dynamic>.from(
        res['delivery'] ?? {..._data, 'status': 'completed'},
      );
      _data = updated;
      await _syncFirestoreTracking(status: 'completed', speed: 0);

      if (!mounted) return;
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => DeliveryCompletedScreen(delivery: updated)),
      );
    } else {
      _handleApiFailure(res, 'Gagal menyelesaikan pengantaran.');
    }
  }

  IconData _maneuverIcon(String type, String mod) {
    if (type == 'arrive') return Icons.flag_rounded;
    if (type == 'roundabout' || type == 'rotary') return Icons.roundabout_left;
    if (type == 'uturn' || mod == 'uturn') return Icons.u_turn_left;
    if (mod.contains('left')) return Icons.turn_left;
    if (mod.contains('right')) return Icons.turn_right;
    return Icons.straight;
  }

  String _formatStepDistance(double? meters) {
    if (meters == null) return '';
    if (meters >= 1000) {
      return '${(meters / 1000).toStringAsFixed(1)} km';
    }
    return '${meters.round()} m';
  }

  @override
  Widget build(BuildContext context) {
    final status = _data['status']?.toString() ?? 'pending';
    final currentStep = _stepIndex(status);
    final code = _data['tracking_code']?.toString() ?? 'KRM-ORDER';
    final shopName = _data['shop_name']?.toString() ?? 'Kebun Penjual';
    final pickupPhone = _data['pickup_phone']?.toString() ?? '';
    final customerName = _data['customer_name']?.toString() ?? 'Pembeli KebunKita';
    final customerPhone = _data['customer_phone']?.toString() ?? '';
    final pickup = _data['pickup_address']?.toString() ?? '-';
    final dropoff = _data['dropoff_address']?.toString() ?? '-';
    final plantSummary = _data['plant_items']?.toString() ??
        _data['items_summary']?.toString() ??
        'Paket Tanaman Hias & Bibit Segar';
    final handlingNote = _data['handling_note']?.toString() ?? _data['notes']?.toString() ?? '';
    final isCod = _data['payment_method']?.toString() == 'cod';
    final codAmount = AppTheme.formatRupiah(_data['cod_amount'] ?? 0);
    final fee = AppTheme.formatRupiah(_data['shipping_fee'] ?? 0);

    final bool isPickingUp = status == 'picking_up';
    final bool isDelivering = status == 'delivering';
    final Color activeRouteColor = isPickingUp
        ? const Color(0xFF1D4ED8)
        : AppColors.primary;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text('Tugas • $code'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: TextButton.icon(
              onPressed: () => _openExternalRoute(status),
              style: TextButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
              ),
              icon: const Icon(Icons.navigation_outlined, size: 16),
              label: const Text(
                'Navigasi G-Maps',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: isPickingUp
                              ? const Color(0xFFEFF6FF)
                              : AppColors.surfaceHeader,
                          border: const Border(bottom: BorderSide(color: AppColors.divider)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: activeRouteColor,
                                borderRadius: BorderRadius.circular(3),
                              ),
                              child: Text(
                                isPickingUp
                                    ? 'TAHAP 1 • JEMPUT'
                                    : isDelivering
                                        ? 'TAHAP 2 • ANTAR'
                                        : 'RUTE ORDER',
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                isPickingUp
                                    ? 'Menuju $shopName'
                                    : isDelivering
                                        ? 'Menuju $customerName'
                                        : '$shopName → $customerName',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            if (_routeDistanceKm != null)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(3),
                                  border: Border.all(color: AppColors.border),
                                ),
                                child: Text(
                                  '${_routeDistanceKm!.toStringAsFixed(1)} km • ~${_routeDurationMin ?? 5} mnt',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: activeRouteColor,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        height: _expandMap ? 370 : 265,
                        width: double.infinity,
                        child: Stack(
                          children: [
                            FlutterMap(
                              mapController: _mapController,
                              options: MapOptions(
                                initialCenter: _courierPos ?? _pickupPos ?? const LatLng(3.5590, 98.6503),
                                initialZoom: 15,
                                onPositionChanged: (camera, hasGesture) {
                                  if (hasGesture && _followCourier) {
                                    setState(() => _followCourier = false);
                                  }
                                },
                              ),
                              children: [
                                TileLayer(
                                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                                  userAgentPackageName: 'com.kebunkita.kurir',
                                ),
                                if (_secondaryRoutePoints.length >= 2)
                                  PolylineLayer(
                                    polylines: [
                                      Polyline(
                                        points: _secondaryRoutePoints,
                                        strokeWidth: 3.5,
                                        color: const Color(0xFF94A3B8),
                                        pattern: StrokePattern.dashed(segments: const [8, 6]),
                                      ),
                                    ],
                                  ),
                                if (_activeRoutePoints.length >= 2)
                                  PolylineLayer(
                                    polylines: [
                                      Polyline(
                                        points: _activeRoutePoints,
                                        strokeWidth: 7.5,
                                        color: Colors.white,
                                      ),
                                      Polyline(
                                        points: _activeRoutePoints,
                                        strokeWidth: 5.0,
                                        color: activeRouteColor,
                                      ),
                                    ],
                                  ),
                                MarkerLayer(
                                  markers: [
                                    if (_pickupPos != null)
                                      Marker(
                                        point: _pickupPos!,
                                        width: 44,
                                        height: 44,
                                        child: _labeledPin(
                                          icon: Icons.storefront_rounded,
                                          bg: const Color(0xFF1D4ED8),
                                          badge: 'Jemput',
                                        ),
                                      ),
                                    if (_dropoffPos != null)
                                      Marker(
                                        point: _dropoffPos!,
                                        width: 44,
                                        height: 44,
                                        child: _labeledPin(
                                          icon: Icons.home_work_rounded,
                                          bg: AppColors.danger,
                                          badge: 'Tujuan',
                                        ),
                                      ),
                                    if (_courierPos != null)
                                      Marker(
                                        point: _courierPos!,
                                        width: 46,
                                        height: 46,
                                        child: _courierVehicleMarker(_courierHeading),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                            if (_nextInstruction != null && (isPickingUp || isDelivering))
                              Positioned(
                                top: 10,
                                left: 10,
                                right: 10,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF111827).withValues(alpha: 0.92),
                                    borderRadius: BorderRadius.circular(5),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Colors.black26,
                                        blurRadius: 6,
                                        offset: Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 34,
                                        height: 34,
                                        decoration: BoxDecoration(
                                          color: activeRouteColor,
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Icon(
                                          _maneuverIcon(_nextManeuverType, _nextManeuverModifier),
                                          color: Colors.white,
                                          size: 21,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (_nextStepDistanceM != null && _nextStepDistanceM! > 0)
                                              Text(
                                                'Dalam ${_formatStepDistance(_nextStepDistanceM)}',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: Color(0xFF93C5FD),
                                                ),
                                              ),
                                            Text(
                                              _nextInstruction!,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (_courierSpeedKmh > 1)
                                        Container(
                                          margin: const EdgeInsets.only(left: 8),
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: Colors.white.withValues(alpha: 0.14),
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                '${_courierSpeedKmh.round()}',
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                  color: Colors.white,
                                                ),
                                              ),
                                              const Text(
                                                'km/j',
                                                style: TextStyle(fontSize: 9, color: Colors.white70),
                                              ),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            if (_loadingRoute)
                              Container(
                                color: Colors.white.withValues(alpha: 0.72),
                                child: const Center(
                                  child: CircularProgressIndicator(color: AppColors.primary),
                                ),
                              ),
                            Positioned(
                              right: 10,
                              bottom: 10,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _mapControlButton(
                                    icon: _expandMap
                                        ? Icons.fullscreen_exit_rounded
                                        : Icons.fullscreen_rounded,
                                    tooltip: _expandMap ? 'Perkecil Peta' : 'Perbesar Peta',
                                    active: _expandMap,
                                    onTap: () => setState(() => _expandMap = !_expandMap),
                                  ),
                                  const SizedBox(height: 6),
                                  _mapControlButton(
                                    icon: Icons.my_location_rounded,
                                    tooltip: 'Ikuti Posisi Kurir',
                                    active: _followCourier,
                                    onTap: _centerOnCourier,
                                  ),
                                  const SizedBox(height: 6),
                                  _mapControlButton(
                                    icon: Icons.zoom_out_map_rounded,
                                    tooltip: 'Lihat Seluruh Rute',
                                    active: false,
                                    onTap: () => _fitMapBounds(_activeRoutePoints),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: const BoxDecoration(
                          color: AppColors.surfaceHeader,
                          border: Border(top: BorderSide(color: AppColors.divider)),
                        ),
                        child: Row(
                          children: [
                            _legendDot(AppColors.primary, 'Kurir'),
                            const SizedBox(width: 12),
                            _legendDot(const Color(0xFF1D4ED8), 'Kebun'),
                            const SizedBox(width: 12),
                            _legendDot(AppColors.danger, 'Pembeli'),
                            const Spacer(),
                            InkWell(
                              onTap: () => _fetchNavigationRoutes(fitCamera: false),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.refresh_rounded, size: 15, color: AppColors.primary),
                                  SizedBox(width: 3),
                                  Text(
                                    'Perbarui Rute',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (isCod) ...[
                  Container(
                    padding: const EdgeInsets.all(13),
                    decoration: BoxDecoration(
                      color: AppColors.warningBg,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppColors.warningBorder),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.payments_outlined, color: AppColors.warningText, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Pesanan Tunai (COD): Tagih pembayaran sebesar $codAmount saat tanaman diterima pembeli.',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: AppColors.warningText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    children: [
                      _locationBlock(
                        tag: 'TITIK PENJEMPUTAN • $shopName',
                        address: pickup,
                        phone: pickupPhone,
                        isActiveStep: isPickingUp,
                        onMapTap: () => _openMapsAddress(pickup, _pickupPos),
                        onPhoneTap: pickupPhone.isNotEmpty && pickupPhone != '-'
                            ? () => _callPhone(pickupPhone)
                            : null,
                      ),
                      const Divider(height: 1, color: AppColors.divider),
                      _locationBlock(
                        tag: 'ALAMAT PENGIRIMAN • $customerName',
                        address: dropoff,
                        phone: customerPhone,
                        isActiveStep: isDelivering,
                        onMapTap: () => _openMapsAddress(dropoff, _dropoffPos),
                        onPhoneTap: customerPhone.isNotEmpty && customerPhone != '-'
                            ? () => _callPhone(customerPhone)
                            : null,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Rincian Muatan Tanaman',
                                  style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  plantSummary,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              const Text(
                                'Ongkos Kirim',
                                style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                              ),
                              Text(
                                fee,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      if (handlingNote.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceHeader,
                            borderRadius: BorderRadius.circular(3),
                            border: Border.all(color: AppColors.divider),
                          ),
                          child: Text(
                            'Catatan: $handlingNote',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Status Pengantaran',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _timelineStep(
                        title: 'Tugas Diterima dari KebunKita',
                        subtitle: 'Order siap dijemput di lokasi kebun penjual',
                        done: currentStep >= 0,
                        isLast: false,
                      ),
                      _timelineStep(
                        title: 'Menuju Kebun Penjemputan',
                        subtitle: 'Periksa kondisi pot & pengikatan tanaman',
                        done: currentStep >= 1,
                        isLast: false,
                      ),
                      _timelineStep(
                        title: 'Dalam Perjalanan ke Pembeli',
                        subtitle: 'GPS menyinkronkan posisi kurir secara langsung',
                        done: currentStep >= 2,
                        isLast: false,
                      ),
                      _timelineStep(
                        title: 'Selesai & Bukti Terunggah',
                        subtitle: 'Pesanan telah diterima oleh pembeli',
                        done: currentStep >= 3,
                        isLast: true,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (status == 'delivering') ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Bukti Penerimaan Pembeli',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Lampirkan foto tanaman saat diterima pembeli untuk menyelesaikan pesanan.',
                          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                        ),
                        const SizedBox(height: 12),
                        if (_proofBytes != null) ...[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Image.memory(
                              _proofBytes!,
                              height: 180,
                              width: double.infinity,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _pickProofPhoto(ImageSource.camera),
                                icon: const Icon(Icons.camera_alt_outlined, size: 17),
                                label: const Text('Kamera'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _pickProofPhoto(ImageSource.gallery),
                                icon: const Icon(Icons.photo_library_outlined, size: 17),
                                label: const Text('Galeri'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _notesCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Catatan Serah Terima (Opsional)',
                            hintText: 'Contoh: Diterima langsung oleh penerima',
                            isDense: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (status == 'pending')
                  ElevatedButton(
                    onPressed: _loading ? null : _acceptOrder,
                    child: _loading
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Text('Ambil & Jemput Tanaman'),
                  )
                else if (status == 'picking_up')
                  ElevatedButton(
                    onPressed: _loading ? null : _advanceToDelivering,
                    child: _loading
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Text('Konfirmasi Tanaman Dijemput & Antar'),
                  )
                else if (status == 'delivering')
                  ElevatedButton(
                    onPressed: _loading ? null : _submitComplete,
                    child: _loading
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Text('Selesaikan Pengantaran'),
                  ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _mapControlButton({
    required IconData icon,
    required String tooltip,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Material(
      color: active ? AppColors.primary : Colors.white,
      borderRadius: BorderRadius.circular(5),
      elevation: 2,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Tooltip(
          message: tooltip,
          child: Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: active ? AppColors.primary : AppColors.borderInput,
              ),
            ),
            child: Icon(
              icon,
              size: 18,
              color: active ? Colors.white : AppColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _courierVehicleMarker(double headingDeg) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.22),
            shape: BoxShape.circle,
          ),
        ),
        Transform.rotate(
          angle: headingDeg * math.pi / 180.0,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AppColors.primary,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2.5),
              boxShadow: const [
                BoxShadow(color: Colors.black26, blurRadius: 5, offset: Offset(0, 2)),
              ],
            ),
            child: const Icon(Icons.navigation_rounded, color: Colors.white, size: 18),
          ),
        ),
      ],
    );
  }

  Widget _labeledPin({
    required IconData icon,
    required Color bg,
    required String badge,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(3),
          ),
          child: Text(
            badge,
            style: const TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 1),
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: bg,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 2)),
            ],
          ),
          child: Icon(icon, color: Colors.white, size: 15),
        ),
      ],
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _locationBlock({
    required String tag,
    required String address,
    required String phone,
    required bool isActiveStep,
    required VoidCallback onMapTap,
    VoidCallback? onPhoneTap,
  }) {
    return Container(
      color: isActiveStep ? AppColors.primarySoft.withValues(alpha: 0.45) : Colors.transparent,
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        tag,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ),
                    if (isActiveStep) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        child: const Text(
                          'TUJUAN SAAT INI',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  address,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                    height: 1.35,
                  ),
                ),
                if (phone.isNotEmpty && phone != '-') ...[
                  const SizedBox(height: 3),
                  Text(
                    phone,
                    style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            onPressed: onMapTap,
            tooltip: 'Buka Titik di Maps',
            icon: const Icon(Icons.map_outlined, size: 19, color: AppColors.primary),
          ),
          if (onPhoneTap != null)
            IconButton(
              onPressed: onPhoneTap,
              tooltip: 'Hubungi Telepon',
              icon: const Icon(Icons.phone_outlined, size: 19, color: AppColors.textSecondary),
            ),
        ],
      ),
    );
  }

  Widget _timelineStep({
    required String title,
    required String subtitle,
    required bool done,
    required bool isLast,
  }) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: done ? AppColors.primary : AppColors.surface,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: done ? AppColors.primary : AppColors.borderInput,
                    width: 2,
                  ),
                ),
                child: done ? const Icon(Icons.check, size: 11, color: Colors.white) : null,
              ),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 1.5,
                    color: done ? AppColors.primary : AppColors.border,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: done ? AppColors.textPrimary : AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}