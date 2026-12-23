import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

typedef ApiResult = Map<String, dynamic>;
typedef FutureApiResult = Future<ApiResult>;
typedef FutureStringOrNull = Future<String?>;
typedef FutureApiResultOrNull = Future<ApiResult?>;
typedef FutureVoid = Future<void>;
typedef StringMap = Map<String, String>;
typedef FutureStringMap = Future<StringMap>;

class ApiService {
  
  static const String baseUrl = 'https://bell-worldwide-referral-informational.trycloudflare.com/api';

  static FutureStringOrNull getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('courier_token');
  }

  static FutureVoid saveSession(String token, ApiResult user) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('courier_token', token);
    await prefs.setString('courier_user', jsonEncode(user));
  }

  static FutureApiResultOrNull getSavedUser() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('courier_user');
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return ApiResult.from(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static FutureVoid clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('courier_token');
    await prefs.remove('courier_user');
  }

  static FutureStringMap _authHeaders() async {
    final token = await getToken();
    return {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  static ApiResult _parseResponse(http.Response res) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final result = ApiResult.from(decoded);
        result['statusCode'] = res.statusCode;
        return result;
      }
      return {
        'success': false,
        'statusCode': res.statusCode,
        'message': 'Format respons server tidak dikenali.',
      };
    } catch (_) {
      return {
        'success': false,
        'statusCode': res.statusCode,
        'message': 'Terjadi gangguan pada server (${res.statusCode}).',
      };
    }
  }

  static ApiResult? _extractUser(ApiResult data) {
    if (data['user'] is Map) {
      return ApiResult.from(data['user']);
    }
    if (data['data'] is Map) {
      final d = ApiResult.from(data['data']);
      if (d['user'] is Map) {
        return ApiResult.from(d['user']);
      }
      if (d.containsKey('verification_status') || d.containsKey('email')) {
        return d;
      }
    }
    return null;
  }

  static FutureApiResult login(String email, String password, {String? fcmToken}) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/courier/login'),
        headers: {'Accept': 'application/json', 'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          if (fcmToken != null) 'fcm_token': fcmToken,
        }),
      );
      final data = _parseResponse(res);
      if (res.statusCode == 200 && data['success'] == true && data['token'] != null) {
        final userMap = _extractUser(data) ?? ApiResult.from(data['user'] ?? {});
        await saveSession(data['token'].toString(), userMap);
      }
      return data;
    } catch (e) {
      return {'success': false, 'message': 'Gagal terhubung ke server: $e'};
    }
  }

  static FutureApiResult register({
    required String name,
    required String email,
    required String phone,
    required String password,
    required String vehicleType,
    required String plateNumber,
    Uint8List? photoBytes,
    String? photoFileName,
  }) async {
    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$baseUrl/courier/register'),
      );
      request.headers['Accept'] = 'application/json';
      request.fields['name'] = name;
      request.fields['email'] = email;
      request.fields['phone'] = phone;
      request.fields['password'] = password;
      request.fields['vehicle_type'] = vehicleType;
      request.fields['plate_number'] = plateNumber;

      if (photoBytes != null && photoBytes.isNotEmpty) {
        request.files.add(
          http.MultipartFile.fromBytes(
            'photo',
            photoBytes,
            filename: photoFileName ?? 'courier_photo.jpg',
          ),
        );
      }

      final streamed = await request.send();
      final res = await http.Response.fromStream(streamed);
      final data = _parseResponse(res);
      if ((res.statusCode == 200 || res.statusCode == 201) &&
          data['success'] == true &&
          data['token'] != null) {
        final userMap = _extractUser(data) ?? ApiResult.from(data['user'] ?? {});
        await saveSession(data['token'].toString(), userMap);
      }
      return data;
    } catch (e) {
      return {'success': false, 'message': 'Gagal terhubung ke server: $e'};
    }
  }

  static FutureApiResult getProfile() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/courier/profile'),
        headers: await _authHeaders(),
      );
      final data = _parseResponse(res);
      if (res.statusCode == 200 && data['success'] == true) {
        final latestUser = _extractUser(data);
        final token = await getToken();
        if (latestUser != null && token != null) {
          final existing = await getSavedUser() ?? {};
          await saveSession(token, {...existing, ...latestUser});
        }
      }
      return data;
    } catch (e) {
      return {'success': false, 'message': 'Gagal memuat profil: $e'};
    }
  }

  static FutureApiResult updateFcmToken(String fcmToken) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/courier/fcm-token'),
        headers: await _authHeaders(),
        body: jsonEncode({'fcm_token': fcmToken}),
      );
      return _parseResponse(res);
    } catch (e) {
      return {'success': false, 'message': 'Gagal memperbarui token notifikasi: $e'};
    }
  }

  static FutureApiResult toggleOnline() async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/courier/toggle-online'),
        headers: await _authHeaders(),
      );
      final data = _parseResponse(res);
      if (res.statusCode == 200 && data['success'] == true) {
        final token = await getToken();
        final existing = await getSavedUser();
        if (token != null && existing != null) {
          existing['is_online'] = data['is_online'];
          existing['verification_status'] = 'approved';
          await saveSession(token, existing);
        }
      }
      return data;
    } catch (e) {
      return {'success': false, 'message': 'Gagal mengubah status: $e'};
    }
  }

  static FutureApiResult getAvailableDeliveries() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/deliveries/available'),
        headers: await _authHeaders(),
      );
      return _parseResponse(res);
    } catch (e) {
      return {'success': false, 'message': 'Gagal memuat daftar order: $e'};
    }
  }

  static FutureApiResult getMyDeliveries() async {
    try {
      final res = await http.get(
        Uri.parse('$baseUrl/deliveries/my'),
        headers: await _authHeaders(),
      );
      return _parseResponse(res);
    } catch (e) {
      return {'success': false, 'message': 'Gagal memuat daftar pengantaran: $e'};
    }
  }

  static FutureApiResult acceptDelivery(int deliveryId) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/deliveries/$deliveryId/accept'),
        headers: await _authHeaders(),
      );
      return _parseResponse(res);
    } catch (e) {
      return {'success': false, 'message': 'Gagal mengambil order: $e'};
    }
  }

  static FutureApiResult updateDeliveryStatus(
    int deliveryId,
    String status, {
    double? lat,
    double? lng,
  }) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/deliveries/$deliveryId/status'),
        headers: await _authHeaders(),
        body: jsonEncode({
          'status': status,
          if (lat != null) 'lat': lat,
          if (lng != null) 'lng': lng,
        }),
      );
      return _parseResponse(res);
    } catch (e) {
      return {'success': false, 'message': 'Gagal memperbarui status: $e'};
    }
  }

  static FutureApiResult completeDelivery({
    required int deliveryId,
    required Uint8List imageBytes,
    required String fileName,
    String? notes,
  }) async {
    try {
      final token = await getToken();
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$baseUrl/deliveries/$deliveryId/complete'),
      );
      request.headers['Accept'] = 'application/json';
      if (token != null) {
        request.headers['Authorization'] = 'Bearer $token';
      }
      if (notes != null && notes.isNotEmpty) {
        request.fields['notes'] = notes;
      }
      request.files.add(
        http.MultipartFile.fromBytes('proof_photo', imageBytes, filename: fileName),
      );
      final streamed = await request.send();
      final res = await http.Response.fromStream(streamed);
      return _parseResponse(res);
    } catch (e) {
      return {'success': false, 'message': 'Gagal mengunggah bukti pengantaran: $e'};
    }
  }

  static FutureVoid logout() async {
    try {
      await http.post(
        Uri.parse('$baseUrl/courier/logout'),
        headers: await _authHeaders(),
      );
    } catch (_) {}
    await clearSession();
  }
}