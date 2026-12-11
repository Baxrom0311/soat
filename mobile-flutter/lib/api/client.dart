import 'dart:convert';
import 'package:http/http.dart' as http;

import '../update/app_identity.dart';
import 'models.dart';

/// Fixed at build time rather than configurable in the app. The app is
/// installed by the vendor onto clinic phones; a settings field for the server
/// address is one more thing that can be typed wrong on a device nobody will
/// debug in person.
///
/// The build-time override exists for one case only: running the real app
/// locally in a browser behind a proxy that serves the page and the API from
/// the same origin, so the real screens can be driven against the real server
/// without the browser's cross-origin rules getting in the way. Every shipped
/// build leaves it at the default, so an APK is unaffected.
///
///     flutter build web --dart-define=API_BASE_URL=
const String baseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'https://nurcecall.boos.uz',
);

/// Short on purpose. This app's job is to tell a nurse that somebody is waiting;
/// a request still hanging after ten seconds has already failed at that, and the
/// caller needs to fall back rather than sit on it.
const Duration _timeout = Duration(seconds: 10);

class ApiClient {
  ApiClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;
  String? _token;
  String? get accessToken => _token;

  /// Called by the session store on login, restore and logout (with null).
  void setToken(String? token) => _token = token;

  AppIdentity _identity = AppIdentity.unknown;

  /// Set once at startup, after the native side has been asked who we are.
  /// Until then every request goes out as the desk identity, which the server
  /// never gates -- the safe way round for the handful of calls that may
  /// happen first.
  void setIdentity(AppIdentity identity) => _identity = identity;

  /// Called when the server answers 426: this build is older than the minimum
  /// it will serve. Set by the update service; the exception is still thrown
  /// to the caller either way.
  void Function()? onUpgradeRequired;

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, String> _headers({bool auth = true, bool json = false}) => {
    if (json) 'Content-Type': 'application/json',
    'Accept': 'application/json',
    if (auth && _token != null) 'Authorization': 'Bearer $_token',
    // Who is asking, so the server can refuse a phone build it no longer
    // serves. The desk builds send no version, and the server only gates a
    // client that names itself the phone AND states a version it can read --
    // see enforce_min_app_version in app/core/deps.py.
    'X-Client': _identity.client,
    if (_identity.versionCode != null)
      'X-App-Version': '${_identity.versionCode}',
  };

  /// Maps the backend's `{"detail": "..."}` error shape onto [ApiException].
  /// Anything that is not 2xx throws, so no caller can accidentally treat an
  /// error body as data.
  dynamic _decode(http.Response r) {
    final ok = r.statusCode >= 200 && r.statusCode < 300;
    dynamic body;
    try {
      body = r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      // A proxy's HTML error page. Still an error with a status, so a caller
      // can tell 502 from 401; a success that is not JSON stays a failure.
      if (ok) rethrow;
    }
    if (ok) return body;
    // 426 is the server saying this build is too old for anything but the
    // alerting path. Announced here because it is the single place every
    // response passes through, and still thrown, so no caller treats the
    // error body as data.
    if (r.statusCode == 426) onUpgradeRequired?.call();
    throw ApiException(r.statusCode, errorDetail(body, r.statusCode));
  }

  /// Every English sentence the server can put in `detail` on a route this app
  /// calls, in Uzbek.
  ///
  /// The server speaks English to its own API clients and the app used to show
  /// whatever came back, so a nurse adding a room saw the snackbar "This room
  /// number already exists in this clinic" and an admin adding a colleague saw
  /// "Email already registered" — English, in an app that has no other English
  /// in it. Translating at the one place every error passes through fixes all
  /// of them at once; a `detail` that is not in this table is passed through
  /// unchanged, because some routes already answer in Uzbek.
  static const Map<String, String> _detailUz = {
    'Invalid email or password': 'Email yoki parol noto‘g‘ri',
    'update_required': 'Ilovaning yangi versiyasi kerak',
    'Current password is incorrect': 'Joriy parol noto‘g‘ri',
    'Invalid or expired token': 'Sessiya tugadi — qaytadan kiring',
    'Missing bearer token': 'Sessiya tugadi — qaytadan kiring',
    'Account no longer exists': 'Bu hisob o‘chirilgan',
    'Admin role required': 'Bu amal faqat administrator uchun',
    'Clinic account required': 'Bu amal faqat klinika hisobi uchun',
    'Clinic not found': 'Klinika topilmadi',
    'Call not found': 'Chaqiruv topilmadi',
    'Call already acknowledged': 'Chaqiruvni boshqa hamshira qabul qildi',
    'Call is outside your assigned floors':
        'Bu chaqiruv sizga biriktirilmagan qavatdan',
    'This room number already exists in this clinic':
        'Bunday xona bu klinikada allaqachon bor',
    'Room not found': 'Xona topilmadi',
    'Email already registered': 'Bu email allaqachon ro‘yxatdan o‘tgan',
    'Staff not found': 'Xodim topilmadi',
    'Cannot delete your own account': 'O‘z hisobingizni o‘chira olmaysiz',
    'Clinic must keep at least one admin':
        'Klinikada kamida bitta administrator qolishi kerak',
    'Button not found': 'Tugma topilmadi',
    'Signal not found': 'Signal topilmadi',
    'Unknown code': 'Noma’lum tugma kodi',
    'ev1527_code already bound in this clinic':
        'Bu tugma bu klinikada allaqachon biriktirilgan',
    'Chip already bound to a device':
        'Bu tugma allaqachon qurilmaga biriktirilgan',
    'Device not found': 'Qabul qilgich topilmadi',
    'Device already claimed':
        'Bu qabul qilgich allaqachon boshqa klinikaga biriktirilgan',
    'device_id already registered': 'Bu qabul qilgich allaqachon ro‘yxatda',
    'Discovered device not found': 'Qabul qilgich topilmadi',
    'Invalid device key': 'Qabul qilgich kaliti noto‘g‘ri',
  };

  /// The server's `detail`, which is a sentence on most routes and, on a
  /// validation failure, FastAPI's list of `{loc, msg, type}` entries. Both
  /// are read; neither shape may turn into a cast error in a catch block.
  static String errorDetail(dynamic body, int status) {
    final fallback = 'Server xatosi ($status)';
    if (body is! Map) return fallback;
    final detail = body['detail'];
    if (detail is String && detail.isNotEmpty) {
      final known = _detailUz[detail];
      if (known != null) return known;
      // A 422 is never a sentence written for a user. This server folds
      // pydantic's error list into "field: message" text, so the fields are
      // read out of the string; an older server sends the list itself.
      if (status == 422) return _validationUz(_fieldsInText(detail));
      return detail;
    }
    if (detail is List) {
      final fields = <String>{
        for (final e in detail)
          if (e is Map && e['loc'] is List)
            for (final part in e['loc'] as List)
              if (part is String) part,
      };
      if (fields.isNotEmpty) return _validationUz(fields);
    }
    return fallback;
  }

  /// The field names in `"room_number: String should have at most 16
  /// characters; floor: Input should be a valid integer"`.
  static Set<String> _fieldsInText(String detail) => {
    for (final part in detail.split('; '))
      if (part.contains(': ')) part.split(': ').first.trim(),
  };

  /// What a validation failure says to a nurse. Pydantic's own `msg` is a
  /// developer's sentence in English — "email: value is not a valid email
  /// address: An email address must have an @-sign." was being printed under
  /// the login form — so the field is named instead of the message quoted.
  static String _validationUz(Set<String> fields) {
    if (fields.contains('email')) return 'Email manzili noto‘g‘ri';
    if (fields.contains('password') ||
        fields.contains('new_password') ||
        fields.contains('current_password')) {
      return 'Parol talabga mos emas';
    }
    if (fields.contains('room_number')) return 'Xona raqami noto‘g‘ri';
    if (fields.contains('floor')) return 'Qavat noto‘g‘ri';
    if (fields.contains('name')) return 'Ism noto‘g‘ri';
    return 'Kiritilgan ma’lumot noto‘g‘ri';
  }

  Future<Session> login(String email, String password) async {
    final r = await _http
        .post(
          _uri('/api/v1/auth/login'),
          headers: _headers(auth: false, json: true),
          body: jsonEncode({
            // Trimmed and lowercased here rather than trusting the keyboard: a
            // capitalised first letter is what an Android keyboard does by
            // default, and it would otherwise read as a wrong password.
            'email': email.trim().toLowerCase(),
            'password': password,
          }),
        )
        .timeout(_timeout);
    return Session.fromJson(_decode(r) as Map<String, dynamic>);
  }

  Future<Session> refresh() async {
    final r = await _http
        .post(_uri('/api/v1/auth/refresh'), headers: _headers())
        .timeout(_timeout);
    return Session.fromJson(_decode(r) as Map<String, dynamic>);
  }

  /// Changes this nurse's own password.
  ///
  /// Matters more than it looks on a shared ward phone: an account is created by
  /// the clinic admin, which means the password was chosen by somebody else and
  /// is usually known to several people. Until now there was no way to change it
  /// from the phone at all.
  Future<void> changePassword({
    required String current,
    required String next,
  }) async {
    final r = await _http
        .post(
          _uri('/api/v1/auth/change-password'),
          headers: _headers(json: true),
          body: jsonEncode({'current_password': current, 'new_password': next}),
        )
        .timeout(_timeout);
    _decode(r);
  }

  Future<List<Call>> activeCalls() async {
    final r = await _http
        .get(_uri('/api/v1/calls/active'), headers: _headers())
        .timeout(_timeout);
    final list = _decode(r) as List<dynamic>;
    return list
        .map((e) => Call.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Acknowledge a call.
  ///
  /// Sends no `acknowledged_by`: the server falls back to the authenticated
  /// user's own name, which is the one attribution a client cannot get wrong or
  /// fake. The old app sent its stored email, which is why history rows read
  /// `hamshira1@profmedmax.uz` instead of a person's name.
  ///
  /// A 409 means another nurse answered first. That is a normal race on a ward,
  /// not a failure, and the caller treats it as success.
  Future<void> acknowledge(int callId) async {
    final r = await _http
        .post(
          _uri('/api/v1/calls/$callId/ack'),
          headers: _headers(json: true),
          body: jsonEncode(const <String, dynamic>{}),
        )
        .timeout(_timeout);
    try {
      _decode(r);
    } on ApiException catch (e) {
      if (e.isAlreadyAcknowledged) return;
      rethrow;
    }
  }

  /// Recent calls on the floors this nurse covers. Billing-gated, so a blocked
  /// clinic simply loses the statistics strip -- which is management data, and
  /// exactly the sort of thing that should stop before an alert ever does.
  Future<List<HistoryCall>> history({int limit = 200}) async {
    final r = await _http
        .get(_uri('/api/v1/calls/history?limit=$limit'), headers: _headers())
        .timeout(_timeout);
    final list = _decode(r) as List<dynamic>;
    return list
        .map((e) => HistoryCall.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Ungated, like the billing notice: a blocked clinic still has a name and
  /// still has patients in it.
  Future<Clinic> clinic() async {
    final r = await _http
        .get(_uri('/api/v1/clinic/me'), headers: _headers())
        .timeout(_timeout);
    return Clinic.fromJson(_decode(r) as Map<String, dynamic>);
  }

  Future<BillingNotice> billingNotice() async {
    final r = await _http
        .get(_uri('/api/v1/clinic/billing-notice'), headers: _headers())
        .timeout(_timeout);
    return BillingNotice.fromJson(_decode(r) as Map<String, dynamic>);
  }

  Future<VersionInfo> versionInfo() async {
    final r = await _http
        .get(_uri('/api/v1/meta/version'), headers: _headers(auth: false))
        .timeout(_timeout);
    return VersionInfo.fromJson(_decode(r) as Map<String, dynamic>);
  }

  /// The field is still called `expo_push_token` on the wire. The backend tells
  /// an Expo token from an FCM one by its shape, so both app generations can be
  /// served while clinics migrate; renaming the field would break the app that
  /// is in production today.
  Future<void> registerPushToken(String token) async {
    final r = await _http
        .post(
          _uri('/api/v1/push-tokens'),
          headers: _headers(json: true),
          body: jsonEncode({'expo_push_token': token}),
        )
        .timeout(_timeout);
    _decode(r);
  }

  Future<void> unregisterPushToken(String token, {String? accessToken}) async {
    final r = await _http
        .delete(
          _uri('/api/v1/push-tokens'),
          headers: {
            ..._headers(json: true),
            if (accessToken != null) 'Authorization': 'Bearer $accessToken',
          },
          body: jsonEncode({'expo_push_token': token}),
        )
        .timeout(_timeout);
    _decode(r);
  }

  // -------------------------------------------------------------- management
  //
  // Admin-only on the server. These are the routes the web dashboard has always
  // had and the phone never did -- which mattered because the person who
  // installs the hardware is standing in the room with a phone, not sitting at
  // a laptop.

  Future<List<Device>> devices() async {
    final r = await _http
        .get(_uri('/api/v1/devices'), headers: _headers())
        .timeout(_timeout);
    return (_decode(r) as List<dynamic>)
        .map((e) => Device.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<List<Room>> rooms() async {
    final r = await _http
        .get(_uri('/api/v1/rooms'), headers: _headers())
        .timeout(_timeout);
    return (_decode(r) as List<dynamic>)
        .map((e) => Room.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<Room> createRoom({required String number, required int floor}) async {
    final r = await _http
        .post(
          _uri('/api/v1/rooms'),
          headers: _headers(json: true),
          body: jsonEncode({'room_number': number, 'floor': floor}),
        )
        .timeout(_timeout);
    return Room.fromJson(_decode(r) as Map<String, dynamic>);
  }

  Future<void> deleteRoom(int roomId) async {
    final r = await _http
        .delete(_uri('/api/v1/rooms/$roomId'), headers: _headers())
        .timeout(_timeout);
    if (r.statusCode != 204) _decode(r);
  }

  Future<List<Staff>> staff() async {
    final r = await _http
        .get(_uri('/api/v1/staff'), headers: _headers())
        .timeout(_timeout);
    return (_decode(r) as List<dynamic>)
        .map((e) => Staff.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<Staff> createStaff({
    required String name,
    required String email,
    required String password,
    required String role,
    List<int> floors = const [],
  }) async {
    final r = await _http
        .post(
          _uri('/api/v1/staff'),
          headers: _headers(json: true),
          body: jsonEncode({
            'name': name.trim(),
            'email': email.trim().toLowerCase(),
            'password': password,
            'role': role,
            'floors': floors,
          }),
        )
        .timeout(_timeout);
    return Staff.fromJson(_decode(r) as Map<String, dynamic>);
  }

  /// Floors only. Everything else about a colleague's account is left to the
  /// dashboard: this exists because floor coverage is the one thing that
  /// changes between shifts, and changing it is what decides whose phone rings.
  Future<Staff> setStaffFloors(int staffId, List<int> floors) async {
    final r = await _http
        .patch(
          _uri('/api/v1/staff/$staffId'),
          headers: _headers(json: true),
          body: jsonEncode({'floors': floors}),
        )
        .timeout(_timeout);
    return Staff.fromJson(_decode(r) as Map<String, dynamic>);
  }

  Future<void> deleteStaff(int staffId) async {
    final r = await _http
        .delete(_uri('/api/v1/staff/$staffId'), headers: _headers())
        .timeout(_timeout);
    if (r.statusCode != 204) _decode(r);
  }

  Future<List<ButtonPairing>> buttons() async {
    final r = await _http
        .get(_uri('/api/v1/buttons'), headers: _headers())
        .timeout(_timeout);
    return (_decode(r) as List<dynamic>)
        .map((e) => ButtonPairing.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Pairs a transmitter to a room. This is the last step of installing a
  /// button, and the first moment pressing it does anything.
  Future<ButtonPairing> pairButton({
    required int code,
    required int roomId,
  }) async {
    final r = await _http
        .post(
          _uri('/api/v1/buttons'),
          headers: _headers(json: true),
          body: jsonEncode({'ev1527_code': code, 'room_id': roomId}),
        )
        .timeout(_timeout);
    return ButtonPairing.fromJson(_decode(r) as Map<String, dynamic>);
  }

  Future<void> deleteButton(int buttonId) async {
    final r = await _http
        .delete(_uri('/api/v1/buttons/$buttonId'), headers: _headers())
        .timeout(_timeout);
    if (r.statusCode != 204) _decode(r);
  }

  Future<List<UnassignedSignal>> unassignedSignals() async {
    final r = await _http
        .get(_uri('/api/v1/unassigned-signals'), headers: _headers())
        .timeout(_timeout);
    return (_decode(r) as List<dynamic>)
        .map((e) => UnassignedSignal.fromJson(e as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<void> dismissSignal(int signalId) async {
    final r = await _http
        .delete(
          _uri('/api/v1/unassigned-signals/$signalId'),
          headers: _headers(),
        )
        .timeout(_timeout);
    if (r.statusCode != 204) _decode(r);
  }

  void close() => _http.close();
}
