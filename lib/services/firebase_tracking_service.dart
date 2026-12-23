import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'api_service.dart';

class FirebaseTrackingService {
  static StreamSubscription<Position>? _positionSub;

  /// Ambil FCM token & simpan ke Laravel
  static Future<String?> initMessaging() async {
    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      final token = await messaging.getToken();
      if (token != null) {
        final authToken = await ApiService.getToken();
        if (authToken != null) {
          await ApiService.updateFcmToken(token);
        }
      }

      FirebaseMessaging.instance.onTokenRefresh.listen((newToken) async {
        final authToken = await ApiService.getToken();
        if (authToken != null) {
          await ApiService.updateFcmToken(newToken);
        }
      });

      return token;
    } catch (e) {
      debugPrint('FCM init skipped: $e');
      return null;
    }
  }

  static Future<void> _pushCoordinate({
    required int deliveryId,
    required String trackingCode,
    required int courierId,
    required String courierName,
    required Position pos,
  }) async {
    try {
      await FirebaseFirestore.instance
          .collection('active_deliveries')
          .doc(trackingCode)
          .set({
        'delivery_id': deliveryId,
        'tracking_code': trackingCode,
        'courier_id': courierId,
        'courier_name': courierName,
        'status': 'on_delivery',
        'latitude': pos.latitude,
        'longitude': pos.longitude,
        'speed': pos.speed,
        'updated_at': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Firestore location write error: $e');
    }
  }

  /// Mulai streaming GPS kurir ke Cloud Firestore selama pengantaran aktif
  static Future<void> startLiveLocation({
    required int deliveryId,
    required String trackingCode,
    required int courierId,
    required String courierName,
  }) async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return;

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      return;
    }

    await _positionSub?.cancel();

    // Kirim titik lokasi awal seketika agar langsung muncul di Firestore
    try {
      final initialPos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );
      await _pushCoordinate(
        deliveryId: deliveryId,
        trackingCode: trackingCode,
        courierId: courierId,
        courierName: courierName,
        pos: initialPos,
      );
    } catch (_) {}

    const settings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 15,
    );

    _positionSub = Geolocator.getPositionStream(locationSettings: settings)
        .listen((Position pos) async {
      await _pushCoordinate(
        deliveryId: deliveryId,
        trackingCode: trackingCode,
        courierId: courierId,
        courierName: courierName,
        pos: pos,
      );
    });
  }

  static Future<void> stopLiveLocation({String? trackingCode}) async {
    await _positionSub?.cancel();
    _positionSub = null;

    if (trackingCode != null && trackingCode.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection('active_deliveries')
            .doc(trackingCode)
            .set({
          'status': 'completed',
          'updated_at': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (_) {}
    }
  }
}