import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:local_auth/local_auth.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:url_launcher/url_launcher.dart';

const kCream = Color(0xFFF7F3E8);
const kGold = Color(0xFFC9A24B);
const kNavy = Color(0xFF14213D);
const kApi = 'https://mohamedalahadi.com/api';

const roleLabels = {
  'admin': 'مدير النظام',
  'site_admin': 'مدير الموقع',
  'manager': 'مدير المحتوى',
  'app_developer': 'مطور تطبيقي',
  'SHEIKH': 'الشيخ',
  'sheikh': 'الشيخ',
  'viewer': 'مشاهد',
};

class Api {
  String? token;
  void Function()? onUnauthorized;
  Future<dynamic> call(String path,
      {String method = 'GET', Object? body, Duration timeout = const Duration(seconds: 30)}) async {
    final req = http.Request(method, Uri.parse('$kApi$path'));
    req.headers['Accept'] = 'application/json';
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    http.Response res;
    try {
      res = await http.Response.fromStream(await req.send().timeout(timeout));
    } on TimeoutException {
      throw ApiError(0, 'انتهت مهلة الاتصال بالخادم. تحقق من الإنترنت وحاول مجدداً.');
    } on SocketException {
      throw ApiError(0, 'تعذر الاتصال بالخادم. تحقق من الإنترنت وحاول مجدداً.');
    }
    dynamic data;
    try {
      data = res.body.isEmpty ? null : jsonDecode(res.body);
    } catch (_) {
      data = res.body;
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg = (data is Map && (data['error'] ?? data['message']) != null)
          ? '${data['error'] ?? data['message']}'
          : 'خطأ في الخادم (${res.statusCode})';
      if (res.statusCode == 401 && token != null) onUnauthorized?.call();
      throw ApiError(res.statusCode, msg);
    }
    return data;
  }

  // رفع صورة البروفايل (multipart) إلى /auth/avatar؛ الخادم يتحقق من النوع والحجم.
  Future<void> uploadAvatar(File file) async {
    final req = http.MultipartRequest('POST', Uri.parse('$kApi/auth/avatar'));
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    req.files.add(await http.MultipartFile.fromPath('image', file.path));
    http.Response res;
    try {
      res = await http.Response.fromStream(
          await req.send().timeout(const Duration(seconds: 60)));
    } on TimeoutException {
      throw ApiError(0, 'انتهت مهلة رفع الصورة. تحقق من الإنترنت وحاول مجدداً.');
    } on SocketException {
      throw ApiError(0, 'تعذر الاتصال بالخادم. تحقق من الإنترنت وحاول مجدداً.');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      dynamic data;
      try { data = jsonDecode(res.body); } catch (_) {}
      final msg = (data is Map && (data['error'] ?? data['message']) != null)
          ? '${data['error'] ?? data['message']}'
          : 'تعذر رفع الصورة (${res.statusCode}).';
      if (res.statusCode == 401 && token != null) onUnauthorized?.call();
      throw ApiError(res.statusCode, msg);
    }
  }

  Future<Uint8List> bytes(String path) async {
    final res = await http.get(Uri.parse('$kApi$path'), headers: {
      if (token != null) 'Authorization': 'Bearer $token',
    }).timeout(const Duration(seconds: 30));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiError(res.statusCode, 'تعذر تحميل الصورة (${res.statusCode}).');
    }
    return res.bodyBytes;
  }
}

class ApiError implements Exception {
  final int status;
  final String message;
  ApiError(this.status, this.message);
  @override
  String toString() => message;
}

class Session {
  final String username, name, role, token;
  final bool mustChangePassword;
  // الصلاحيات الفعلية من الخادم (الدور + منح/سحب فردي) — الخادم هو المرجع،
  // والتطبيق يعرض فقط ما يستطيع الحساب فعله فعلاً.
  final List<String> permissions;
  bool hasAvatar;
  Session(this.username, this.name, this.role, this.token, this.mustChangePassword,
      [this.permissions = const [], this.hasAvatar = false]);
  bool can(String permission) =>
      role.toLowerCase() == 'admin' || permissions.contains(permission);
  bool get isAdmin => can('users.manage');
  bool get isSheikh => can('questions.answer');
  bool get isManager => can('content.write');
  bool get isDeveloper => can('app_releases.manage');
}

final api = Api();
const storage = FlutterSecureStorage();
Session? session;

// ===== الدخول بالبصمة/الوجه =====
// الحقيقة التقنية: البصمة نفسها لا تُحفظ في الحساب ولا على الخادم ولا
// تغادر الجهاز أبداً؛ نظام الجهاز يتحقق منها محلياً، والتطبيق يفتح بعدها
// جلسة محفوظة مشفرة في تخزين الجهاز الآمن. لا كلمة سر محفوظة إطلاقاً.
// عدد البصمات يديره نظام الجهاز (أندرويد يسمح عادة حتى 5 بصمات مسجلة)،
// والتطبيق لا يرى ولا يميز أي إصبع: أي بصمة مسجلة في الهاتف تفتح الحساب.
const kBiometricKey = 'biometric_login';
const kBiometricDeclinedKey = 'biometric_offer_declined_for';
final localAuth = LocalAuthentication();

const kBiometricExplain =
    'بصمتك تبقى في هاتفك ولا تُرسل إلى الموقع ولا تُحفظ في حسابك. '
    'الهاتف يتحقق منها بنفسه، ثم يفتح التطبيق جلستك المحفوظة في هذا الجهاز.\n\n'
    'يمكنك تسجيل حتى 5 بصمات في إعدادات الهاتف، وأي بصمة مسجلة في هذا '
    'الهاتف ستفتح الحساب، فلا تسجّل بصمة شخص لا تثق به.';

/// سجل تفعيل البصمة المحفوظ محلياً، أو null إن لم يُفعَّل/كان تالفاً.
Map<String, dynamic>? parseBiometricRecord(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final j = jsonDecode(raw);
    if (j is! Map<String, dynamic>) return null;
    if ('${j['username'] ?? ''}'.isEmpty || '${j['token'] ?? ''}'.isEmpty) {
      return null;
    }
    return j;
  } catch (_) {
    return null;
  }
}

bool biometricEnabledFor(Map<String, dynamic>? record, String username) =>
    record != null && record['username'] == username;

/// ما يُحفظ عند التفعيل: جلسة الحساب فقط (رمز الجلسة لا كلمة السر)،
/// في التخزين الآمن للجهاز، مربوطة باسم المستخدم على هذا الجهاز.
Map<String, dynamic> biometricRecordJson(Session s) => {
      'username': s.username,
      'name': s.name,
      'role': s.role,
      'token': s.token,
      'permissions': s.permissions,
      'hasAvatar': s.hasAvatar,
      'enabledAt': DateTime.now().toIso8601String(),
    };

Future<Map<String, dynamic>?> readBiometricRecord() async {
  try {
    return parseBiometricRecord(await storage.read(key: kBiometricKey));
  } catch (_) {
    return null;
  }
}

const kBiometricNotEnabledMsg =
    'الدخول بالبصمة غير مفعّل بعد على هذا الجهاز. '
    'سجّل دخولك بكلمة المرور أولاً، ثم فعّل الدخول بالبصمة من الداخل '
    'من «حسابي»؛ وبعدها سيعمل هذا الزر.';

/// زر البصمة يظهر دائماً متى دعم الجهاز بصمة/وجهاً، حتى قبل التفعيل،
/// وضغطه قبل التفعيل يشرح التفعيل من الداخل بدل إخفائه.
bool showBiometricButton({required bool supported}) => supported;

/// هل في الجهاز عتاد بصمة/وجه أصلاً (حتى لو لم تُسجّل بصمة بعد)؟
Future<bool> biometricSupported() async {
  try {
    return await localAuth.isDeviceSupported() &&
        await localAuth.canCheckBiometrics;
  } catch (_) {
    return false;
  }
}

/// هل الجهاز يدعم البصمة/الوجه وفيه بصمة مسجلة فعلاً؟
Future<bool> biometricAvailable() async {
  try {
    if (!await localAuth.isDeviceSupported()) return false;
    if (!await localAuth.canCheckBiometrics) return false;
    return (await localAuth.getAvailableBiometrics()).isNotEmpty;
  } catch (_) {
    return false;
  }
}

/// تحقق محلي بالبصمة/الوجه فقط (لا رمز قفل الشاشة)، وفشله لا يحبس المستخدم.
Future<bool> authenticateBiometric(String reason) async {
  try {
    return await localAuth.authenticate(
      localizedReason: reason,
      options: const AuthenticationOptions(
          biometricOnly: true, stickyAuth: true),
    );
  } on PlatformException {
    return false;
  } catch (_) {
    return false;
  }
}

Future<void> enableBiometricForSession() async {
  if (session == null) return;
  await storage.write(
      key: kBiometricKey, value: jsonEncode(biometricRecordJson(session!)));
  await storage.delete(key: kBiometricDeclinedKey);
}

/// إلغاء التفعيل: عند تغيير كلمة السر، أو انتهاء الجلسة، أو طلب المستخدم.
/// لا يُلغى عند تسجيل الخروج: الخروج هو بالضبط متى يحتاج المستخدم زر
/// البصمة في شاشة الدخول، ومسحه هناك كان يخفي الزر بعد التفعيل.
Future<void> disableBiometric() async {
  try {
    await storage.delete(key: kBiometricKey);
  } catch (_) {}
}

/// تحديث نسخة الجلسة داخل سجل البصمة إن كان مفعّلاً للحساب الحالي
/// (مثلاً بعد تغيير صورة البروفايل أو تحديث الصلاحيات).
Future<void> syncBiometricRecord() async {
  if (session == null) return;
  final record = await readBiometricRecord();
  if (biometricEnabledFor(record, session!.username)) {
    await storage.write(
        key: kBiometricKey, value: jsonEncode(biometricRecordJson(session!)));
  }
}

/// عرض التفعيل بعد أول دخول ناجح بكلمة السر، بموافقة صريحة فقط.
/// الرفض يُحفظ لهذا الحساب فلا يتكرر العرض، والتفعيل متاح من «حسابي».
Future<void> offerBiometricAfterLogin(BuildContext context) async {
  if (session == null) return;
  final record = await readBiometricRecord();
  if (biometricEnabledFor(record, session!.username)) {
    await syncBiometricRecord(); // رمز جلسة جديد بعد دخول بكلمة السر
    return;
  }
  if (record != null) await disableBiometric(); // سجل حساب آخر على هذا الجهاز
  final declined = await storage.read(key: kBiometricDeclinedKey);
  if (declined == session!.username) return;
  if (!await biometricAvailable()) return;
  if (!context.mounted) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('تفعيل الدخول بالبصمة؟'),
      content: const SingleChildScrollView(
          child: Text(kBiometricExplain,
              style: TextStyle(fontSize: 15, height: 1.6))),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('ليس الآن')),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          style: FilledButton.styleFrom(
              backgroundColor: kGold, foregroundColor: kNavy),
          child: const Text('تفعيل البصمة'),
        ),
      ],
    ),
  );
  if (ok != true) {
    await storage.write(key: kBiometricDeclinedKey, value: session!.username);
    return;
  }
  final verified =
      await authenticateBiometric('أكّد بصمتك لتفعيل الدخول بها لحسابك');
  if (!context.mounted) return;
  if (!verified) {
    snack(context, 'لم يتم التفعيل. يمكنك تفعيل البصمة لاحقاً من «حسابي».',
        error: true);
    return;
  }
  await enableBiometricForSession();
  if (context.mounted) snack(context, 'فُعّل الدخول بالبصمة لحسابك على هذا الجهاز.');
}

// ملف صوتي وصل بمشاركة من تطبيق آخر (واتساب/مسجّل الصوت) وينتظر فتح شاشة الرفع.
// يبقى محفوظاً حتى بعد تسجيل الدخول إن وصل قبل الدخول.
String? pendingSharedAudioPath;
String? pendingSharedAudioName;
String? pendingSharedAudioMime;
final sharedAudioSignal = ValueNotifier<int>(0);

// Push حقيقي (FCM): يعمل والتطبيق مقفل بشرط النت وإذن الإشعارات.
// بلا google-services.json يفشل تهيئة Firebase بهدوء ويبقى إشعار داخل التطبيق.
bool pushReady = false;
final pushSignal = ValueNotifier<int>(0);
final pendingSection = ValueNotifier<String?>(null);
String? _pushToken;

@pragma('vm:entry-point')
Future<void> _pushBackgroundHandler(RemoteMessage message) async {
  // الإشعار نفسه يعرضه النظام؛ لا عمل إضافياً في الخلفية.
}

Future<void> initPush() async {
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(_pushBackgroundHandler);
    pushReady = true;
  } catch (_) {
    pushReady = false; // لم يُربط Firebase بعد (لا google-services.json)
    return;
  }
  FirebaseMessaging.onMessage.listen((_) => pushSignal.value++);
  FirebaseMessaging.onMessageOpenedApp.listen((m) {
    pendingSection.value = m.data['section']?.toString();
    pushSignal.value++;
  });
  try {
    final initial = await FirebaseMessaging.instance.getInitialMessage();
    if (initial != null) pendingSection.value = initial.data['section']?.toString();
  } catch (_) {}
}

// بعد الدخول: إذن الإشعارات (أندرويد 13+) ثم تسجيل توكن الجهاز مربوطاً بالمستخدم.
Future<void> registerPushToken() async {
  if (!pushReady || session == null) return;
  try {
    final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true, badge: true, sound: true);
    if (settings.authorizationStatus == AuthorizationStatus.denied) return;
    _pushToken = await FirebaseMessaging.instance.getToken();
    if (_pushToken != null) {
      await api.call('/admin/notifications/push-token', method: 'POST',
          body: {'registration_token': _pushToken});
    }
    FirebaseMessaging.instance.onTokenRefresh.listen((token) async {
      _pushToken = token;
      if (session != null) {
        try {
          await api.call('/admin/notifications/push-token', method: 'POST',
              body: {'registration_token': token});
        } catch (_) {}
      }
    });
  } catch (_) { /* Push اختياري: التطبيق يعمل بدونه */ }
}

Future<void> unregisterPushToken() async {
  if (!pushReady || _pushToken == null) return;
  try {
    await api.call('/admin/notifications/push-token', method: 'DELETE',
        body: {'registration_token': _pushToken});
  } catch (_) {}
  _pushToken = null;
}

const audioExtensions = {'mp3','wav','ogg','oga','m4a','aac','flac','opus','wma','amr','3gp'};
bool isAudioPath(String path) =>
    path.contains('.') && audioExtensions.contains(path.split('.').last.toLowerCase());
String fileBasename(String path) => path.split('/').last;
String titleFromFilename(String name) {
  final base = fileBasename(name).replaceAll(RegExp(r'\.[^.]+$'), '');
  final t = base.replaceAll(RegExp(r'[_\-]+'), ' ').trim();
  return t.isEmpty ? 'تسجيل صوتي' : t;
}
String driveFixUrl(String v) {
  final m = RegExp(r'drive\.google\.com/file/d/([^/]+)').firstMatch(v);
  if (m != null) return 'https://drive.usercontent.google.com/download?id=${m.group(1)}&export=download';
  return v;
}

// ضغط الصوت قبل الرفع (طلب الإدارة): تحويل أصلي في أندرويد عبر MediaCodec
// إلى Opus مونو بثلاثة خيارات، كلها بمعدلات آمنة لكلام واضح بلا تشويه:
// عالٍ 32kbps (Opus عند هذا المعدل كلام نقي)، متوسط 48kbps، سريع 64kbps.
// بلا مكتبة خارجية. القناة في MainActivity.kt ويجب حفظه في سير عمل البناء.
// إن غاب مشفّر Opus في الجهاز رجع AAC بنفس المعدل داخل .m4a.
const audioCompressChannel = MethodChannel('dsacms_admin/audio_compress');
const compressOptions = [
  (id: 'high', label: 'ضغط عالٍ', bitrate: 32000, sampleRate: 24000,
      desc: 'أصغر حجم، كلام واضح'),
  (id: 'medium', label: 'ضغط متوسط', bitrate: 48000, sampleRate: 48000,
      desc: 'توازن الحجم والجودة'),
  (id: 'fast', label: 'ضغط سريع', bitrate: 64000, sampleRate: 48000,
      desc: 'ضغط خفيف، جودة أعلى'),
];

/// هل يستحق الملف الضغط؟ ملف مضغوط أصلاً بمعدل بت منخفض (واتساب opus مثلاً)
/// لا يُعاد ضغطه: لا توفير ويخسر جودة. بلا مدة معروفة نضغط الكبير فقط.
bool shouldCompressAudio(
    {required String ext, required int sizeBytes, int? durationSeconds,
     int targetBitrate = 48000}) {
  if (sizeBytes < 1024 * 1024) return false; // أقل من 1MB لا يستحق الانتظار
  if (durationSeconds != null && durationSeconds > 0) {
    final bitrate = sizeBytes * 8 / durationSeconds;
    // قريب من هدف الضغط أو أقل: اتركه كما هو.
    if (bitrate <= targetBitrate * 1.25) return false;
    return true;
  }
  // بلا مدة: الصيغ المضغوطة أصلاً بمعدل منخفض عادة تُترك، والباقي الكبير يُضغط.
  if (const {'opus', 'amr'}.contains(ext)) return false;
  return sizeBytes > 2 * 1024 * 1024;
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes بايت';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} كيلوبايت';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} ميغابايت';
}

int savingsPercent(int before, int after) =>
    before <= 0 ? 0 : ((before - after) * 100 / before).round();

String compressedAudioName(String name, [String ext = 'opus']) =>
    '${fileBasename(name).replaceAll(RegExp(r'\.[^.]+$'), '')}.$ext';

// عدّاد شارة قسم تطبيق خُطبة: بلاغات وأسئلة جديدة لم تُشاهد + تنبيهات مطوّر غير مقروءة.
int developerBadge(Map<dynamic, dynamic> n) =>
    (int.tryParse('${n['feedback_unseen'] ?? 0}') ?? 0) +
    (int.tryParse('${n['reviews_unseen'] ?? 0}') ?? 0) +
    (int.tryParse('${n['alerts_unread'] ?? 0}') ?? 0);

// ===== تحديث التطبيق و«الجديد في الإصدار» =====
// بيانات أحدث إصدار تأتي من الموقع فقط: GET /api/admin-app/release
// (مصدرها الوحيد ثابت ADMIN_APP_RELEASE في خادم الموقع؛ تحديثه هناك
// يكفي ليعرف التطبيق واللوحة معاً، بلا أي رقم مكرر هنا).
// إصدار التطبيق الحالي يُقرأ من الحزمة المثبّتة فعلياً حتى لا ينحرف مع البناء.

/// مقارنة رقمي إصدار مثل 1.0.2 و1.1.0؛ تعيد موجباً إن كان [a] أحدث من [b].
int compareVersions(String a, String b) {
  List<int> parts(String v) => v
      .split('+')
      .first
      .split('.')
      .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();
  final pa = parts(a), pb = parts(b);
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// هل إصدار الخادم أحدث من المثبّت؟ رقم البناء أولاً ثم رقم الإصدار.
bool isNewerRelease({
  required String currentVersion,
  required int currentCode,
  required String latestVersion,
  required int latestCode,
}) {
  if (latestCode > 0 && currentCode > 0 && latestCode != currentCode) {
    return latestCode > currentCode;
  }
  return compareVersions(latestVersion, currentVersion) > 0;
}

/// «لاحقاً» يؤجل التذكير 24 ساعة فقط، وإصدار أحدث من المؤجَّل يظهر فوراً.
bool shouldRemindUpdate({
  required String latestVersion,
  String? dismissedVersion,
  DateTime? dismissedAt,
  required DateTime now,
}) {
  if (dismissedVersion == null || dismissedAt == null) return true;
  if (compareVersions(latestVersion, dismissedVersion) > 0) return true;
  return now.difference(dismissedAt) >= const Duration(hours: 24);
}

/// «الجديد في الإصدار» يظهر مرة واحدة لكل إصدار مثبّت لم يُشاهد بعد،
/// وفقط إن كان الجديد القادم من الخادم يخص الإصدار المثبّت نفسه لا أحدث منه.
bool shouldShowWhatsNew({
  required String currentVersion,
  required String latestVersion,
  String? lastSeenVersion,
  required bool hasWhatsNew,
}) {
  if (!hasWhatsNew) return false;
  // الجديد القادم من الخادم يخص إصداره هو؛ لا يُعرض إلا للإصدار المثبّت نفسه.
  if (compareVersions(latestVersion, currentVersion) != 0) return false;
  return lastSeenVersion != currentVersion;
}

class AppRelease {
  final String version;
  final int versionCode;
  final String downloadUrl;
  final String sizeLabel;
  final List<String> whatsNew;
  const AppRelease(this.version, this.versionCode, this.downloadUrl,
      this.sizeLabel, this.whatsNew);
  factory AppRelease.fromJson(Map<dynamic, dynamic> j) => AppRelease(
        '${j['version'] ?? ''}',
        int.tryParse('${j['versionCode'] ?? 0}') ?? 0,
        '${j['downloadUrl'] ?? ''}',
        '${j['sizeLabel'] ?? ''}',
        [for (final x in (j['whatsNew'] as List? ?? [])) '$x'],
      );
}

Widget whatsNewList(List<String> items) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.check_circle, size: 20, color: kGold),
              const SizedBox(width: 8),
              Expanded(child: Text(item, style: const TextStyle(fontSize: 15, height: 1.5))),
            ]),
          ),
      ],
    );

// يتغير عند تغيير صورة البروفايل فتتحدث كل مواضع عرضها فوراً.
final avatarVersion = ValueNotifier<int>(0);

// صورة بروفايل المستخدم الحالي (تُجلب بجلسته فقط)، أو أيقونة افتراضية.
class ProfileAvatar extends StatelessWidget {
  final double radius;
  final IconData fallbackIcon;
  const ProfileAvatar({super.key, this.radius = 28, this.fallbackIcon = Icons.person});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: avatarVersion,
      builder: (_, __, ___) {
        if (session?.hasAvatar != true) {
          return CircleAvatar(radius: radius, backgroundColor: kGold,
              child: Icon(fallbackIcon, color: kNavy, size: radius));
        }
        return FutureBuilder<Uint8List>(
          future: api.bytes('/auth/avatar'),
          builder: (_, snap) => CircleAvatar(
            radius: radius, backgroundColor: kGold,
            backgroundImage: snap.hasData ? MemoryImage(snap.data!) : null,
            child: snap.hasData ? null : Icon(fallbackIcon, color: kNavy, size: radius),
          ),
        );
      },
    );
  }
}

// تشغيل الصوت عند الضغط على اسمه: ورقة سفلية بمشغّل كامل (تشغيل/إيقاف/تقديم).
Future<void> showAudioPlayer(BuildContext c, String title, String source, {bool localFile = false}) {
  return showModalBottomSheet<void>(
    context: c,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => AudioPlayerSheet(title: title, source: source, localFile: localFile),
  );
}

class AudioPlayerSheet extends StatefulWidget {
  final String title, source;
  final bool localFile;
  const AudioPlayerSheet({super.key, required this.title, required this.source, this.localFile = false});
  @override
  State<AudioPlayerSheet> createState() => _AudioPlayerSheetState();
}

class _AudioPlayerSheetState extends State<AudioPlayerSheet> {
  final player = AudioPlayer();
  bool loading = true;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (widget.localFile) {
        await player.setFilePath(widget.source);
      } else {
        await player.setUrl(driveFixUrl(widget.source.trim()));
      }
      if (mounted) setState(() => loading = false);
      await player.play();
    } catch (_) {
      if (mounted) setState(() {
        loading = false;
        error = 'تعذر تشغيل هذا الصوت. تحقق من الاتصال أو من صيغة الملف.';
      });
    }
  }

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(width: 44, height: 4,
              decoration: BoxDecoration(color: kGold, borderRadius: BorderRadius.circular(4)))),
          const SizedBox(height: 14),
          Row(children: [
            const CircleAvatar(backgroundColor: kCream,
                child: Icon(Icons.audiotrack, color: kGold)),
            const SizedBox(width: 10),
            Expanded(child: Text(widget.title,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: kNavy))),
          ]),
          const SizedBox(height: 8),
          if (error != null)
            Padding(padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(error!, textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.red, fontSize: 15)))
          else if (loading)
            const Padding(padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()))
          else ...[
            StreamBuilder<Duration>(
              stream: player.positionStream,
              builder: (c, snap) {
                final pos = snap.data ?? Duration.zero;
                final dur = player.duration ?? Duration.zero;
                final maxMs = dur.inMilliseconds.toDouble();
                final valMs = pos.inMilliseconds.toDouble().clamp(0.0, maxMs == 0 ? 1.0 : maxMs);
                return Column(children: [
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Slider(
                      value: valMs,
                      max: maxMs == 0 ? 1.0 : maxMs,
                      activeColor: kGold, inactiveColor: kNavy.withValues(alpha: 0.2),
                      onChanged: maxMs == 0 ? null
                          : (v) => player.seek(Duration(milliseconds: v.round())),
                    ),
                  ),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text(fmtDuration(pos.inSeconds), style: const TextStyle(color: kNavy)),
                    Text(fmtDuration(dur.inSeconds), style: const TextStyle(color: kNavy)),
                  ]),
                ]);
              },
            ),
            const SizedBox(height: 6),
            StreamBuilder<PlayerState>(
              stream: player.playerStateStream,
              builder: (c, snap) {
                final st = snap.data;
                final done = st?.processingState == ProcessingState.completed;
                final playing = (st?.playing ?? false) && !done;
                return Center(child: FilledButton.icon(
                  onPressed: () async {
                    if (done) {
                      await player.seek(Duration.zero);
                      await player.play();
                    } else if (playing) {
                      await player.pause();
                    } else {
                      await player.play();
                    }
                  },
                  icon: Icon(done ? Icons.replay : playing ? Icons.pause : Icons.play_arrow),
                  label: Text(done ? 'إعادة التشغيل' : playing ? 'إيقاف مؤقت' : 'تشغيل'),
                ));
              },
            ),
          ],
        ]),
      ),
    );
  }
}

// سجل عمليات محلي داخل التطبيق (اللوحة نفسها تحفظه في localStorage فقط، لا يوجد endpoint)
Future<void> audit(String action, String entity) async {
  final raw = await storage.read(key: 'audit') ?? '[]';
  final list = (jsonDecode(raw) as List).cast<dynamic>();
  list.insert(0, {
    'ts': DateTime.now().toIso8601String(),
    'user': session?.name ?? 'زائر',
    'action': action,
    'entity': entity,
    'result': 'OK',
  });
  await storage.write(key: 'audit', value: jsonEncode(list.take(500).toList()));
}

String fmtDate(dynamic v) {
  if (v == null) return '—';
  final d = DateTime.tryParse('$v'.replaceFirst(' ', 'T'))?.toLocal();
  if (d == null) return '$v';
  const months = ['يناير','فبراير','مارس','أبريل','مايو','يونيو','يوليو','أغسطس','سبتمبر','أكتوبر','نوفمبر','ديسمبر'];
  const days = ['الاثنين','الثلاثاء','الأربعاء','الخميس','الجمعة','السبت','الأحد'];
  return '${days[d.weekday - 1]} ${d.day} ${months[d.month - 1]} ${d.year}';
}

String fmtDuration(dynamic sec) {
  final s = int.tryParse('${sec ?? 0}') ?? 0;
  if (s <= 0) return '—';
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, r = s % 60;
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  return '$m:${r.toString().padLeft(2, '0')}';
}

void snack(BuildContext c, String msg, {bool error = false}) {
  ScaffoldMessenger.of(c).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? Colors.red.shade800 : kNavy,
    behavior: SnackBarBehavior.floating,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    margin: const EdgeInsets.all(16),
  ));
}

Future<bool> confirm(BuildContext c, String title, String body, {String ok = 'تأكيد'}) async {
  return await showDialog<bool>(
        context: c,
        builder: (_) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
          ],
        ),
      ) ??
      false;
}

InputDecoration dec(String label, {String? hint, IconData? icon}) => InputDecoration(
      labelText: label,
      hintText: hint,
      counterText: '',
      prefixIcon: icon == null ? null : Icon(icon, color: kGold),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: kNavy.withValues(alpha: 0.25))),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: kGold, width: 2)),
      filled: true,
      fillColor: Colors.white,
    );

// مكوّنات موحّدة لكل الشاشات (Ctrl-UX: نظام تصميم واحد)
Widget sectionTitle(String text, {int? count}) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Row(children: [
        Container(width: 4, height: 22, color: kGold),
        const SizedBox(width: 8),
        Expanded(child: Text(text,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kNavy))),
        if (count != null)
          Chip(label: Text('$count', style: const TextStyle(color: kNavy, fontWeight: FontWeight.bold)),
            visualDensity: VisualDensity.compact),
      ]),
    );

Widget emptyState(IconData icon, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 56, color: kGold),
        const SizedBox(height: 12),
        Text(text, textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, color: kNavy.withValues(alpha: 0.7))),
      ]),
    );

Widget statusChip(String status) {
  final (label, bg, fg) = switch (status) {
    'published' => ('منشور', kNavy, Colors.white),
    'draft' => ('مسودة', kGold.withValues(alpha: 0.25), kNavy),
    _ => ('مؤرشف', Colors.grey.shade300, Colors.black87),
  };
  return Chip(
    label: Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.bold)),
    backgroundColor: bg, side: BorderSide.none,
    visualDensity: VisualDensity.compact,
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initPush();
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'إدارة موقع الهادي',
      debugShowCheckedModeBanner: false,
      // الثيم الفاتح هو الافتراضي دائماً (طلب عمار 2026-12-17)، لا اتباع للنظام.
      themeMode: ThemeMode.light,
      theme: ThemeData(
        fontFamily: 'Tajawal',
        scaffoldBackgroundColor: kCream,
        colorScheme: ColorScheme.fromSeed(seedColor: kNavy, primary: kNavy, secondary: kGold),
        appBarTheme: const AppBarTheme(
          backgroundColor: kNavy, foregroundColor: Colors.white, elevation: 0,
          titleTextStyle: TextStyle(fontFamily: 'Tajawal', fontSize: 20,
              fontWeight: FontWeight.bold, color: Colors.white),
          shape: Border(bottom: BorderSide(color: kGold, width: 2)),
        ),
        cardTheme: CardThemeData(
          color: Colors.white, elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: kNavy.withValues(alpha: 0.08)),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: kNavy, foregroundColor: Colors.white,
            minimumSize: const Size(0, 52),
            textStyle: const TextStyle(fontFamily: 'Tajawal', fontSize: 16, fontWeight: FontWeight.bold),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: kNavy,
            side: BorderSide(color: kNavy.withValues(alpha: 0.4)),
            minimumSize: const Size(0, 52),
            textStyle: const TextStyle(fontFamily: 'Tajawal', fontSize: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: kNavy, minimumSize: const Size(0, 48),
            textStyle: const TextStyle(fontFamily: 'Tajawal', fontSize: 15),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: Colors.white,
          selectedColor: kNavy,
          // لون صريح إلزامي: بدونه ظهرت الشرائح مستطيلات فارغة في تلفون عمار.
          labelStyle: const TextStyle(fontFamily: 'Tajawal', color: kNavy),
          side: BorderSide(color: kNavy.withValues(alpha: 0.25)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: Colors.white,
          indicatorColor: kGold.withValues(alpha: 0.35),
          labelTextStyle: WidgetStateProperty.all(
              const TextStyle(fontFamily: 'Tajawal', fontSize: 12, fontWeight: FontWeight.bold)),
        ),
        dialogTheme: DialogThemeData(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(color: kGold),
      ),
      builder: (c, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const Gate(),
    );
  }
}

class Gate extends StatefulWidget {
  const Gate({super.key});
  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  bool loading = true;
  StreamSubscription<List<SharedMediaFile>>? _shareSub;
  @override
  void initState() {
    super.initState();
    _restore();
    _initSharing();
  }

  @override
  void dispose() {
    _shareSub?.cancel();
    super.dispose();
  }

  // استقبال صوت مُشارك من واتساب/مسجّل الصوت: يُحفظ ويُفتح في شاشة الرفع مباشرة.
  void _initSharing() {
    try {
      _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(
          _onShared, onError: (_) {});
      ReceiveSharingIntent.instance.getInitialMedia()
          .then(_onShared).catchError((_) {});
    } catch (_) { /* منصة لا تدعم المشاركة: نتجاهل */ }
  }

  void _onShared(List<SharedMediaFile> files) {
    // receive_sharing_intent 1.8.1 لا تعرّف SharedMediaType.audio؛ الامتداد يكفي.
    final audios = files.where((f) => isAudioPath(f.path)).toList();
    if (audios.isEmpty) return;
    final f = audios.first;
    pendingSharedAudioPath = f.path;
    pendingSharedAudioName = fileBasename(f.path);
    pendingSharedAudioMime = f.mimeType;
    sharedAudioSignal.value++;
    ReceiveSharingIntent.instance.reset();
    if (mounted && session == null) {
      snack(context, 'وصل ملف صوتي. سجّل الدخول وسيُفتح للرفع مباشرة.');
    }
  }

  Future<void> _restore() async {
    try {
      // البصمة مفعّلة لهذا الجهاز: لا دخول تلقائي، شاشة الدخول تعرض البصمة
      // وكلمة السر معاً، والجلسة لا تُفتح إلا بعد تحقق الجهاز من البصمة.
      if (await readBiometricRecord() != null) {
        if (mounted) setState(() => loading = false);
        return;
      }
      final raw = await storage.read(key: 'session');
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        if (j['token'] != null && '${j['token']}'.isNotEmpty) {
          session = Session('${j['username'] ?? ''}', '${j['name'] ?? j['username'] ?? ''}',
              '${j['role'] ?? ''}', '${j['token']}', false,
              [for (final x in (j['permissions'] as List? ?? [])) '$x'],
              j['hasAvatar'] == true);
          api.token = session!.token;
          // تحديث الصلاحيات من الخادم عند كل فتح: تغيير الدور/المنح يسري فوراً.
          try {
            final me = await api.call('/auth/me');
            if (me is Map) {
              session = Session('${me['username'] ?? session!.username}',
                  '${me['name'] ?? session!.name}', '${me['role'] ?? session!.role}',
                  session!.token, false,
                  [for (final x in (me['permissions'] as List? ?? [])) '$x'],
                  me['hasAvatar'] == true);
              await storage.write(key: 'session', value: jsonEncode({
                'username': session!.username, 'name': session!.name,
                'role': session!.role, 'token': session!.token,
                'permissions': session!.permissions,
                'hasAvatar': session!.hasAvatar,
              }));
            }
          } catch (_) { /* بلا إنترنت: نكمل بالصلاحيات المحفوظة */ }
        }
      }
    } catch (_) {
      session = null;
      api.token = null;
      await storage.delete(key: 'session');
    }
    if (session != null) registerPushToken();
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.menu_book, size: 64, color: kNavy),
        SizedBox(height: 16),
        CircularProgressIndicator(),
        SizedBox(height: 12),
        Text('جارٍ التحميل…', style: TextStyle(fontSize: 16, color: kNavy)),
      ])));
    }
    if (session == null) {
      return LoginPage(onDone: () => setState(() {}));
    }
    return HomePage(onLogout: () => setState(() {}));
  }
}

class LoginPage extends StatefulWidget {
  final VoidCallback onDone;
  const LoginPage({super.key, required this.onDone});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final user = TextEditingController();
  final pass = TextEditingController();
  bool busy = false, show = false;
  String? err;
  Map<String, dynamic>? biometricRecord;
  bool biometricBusy = false;
  bool biometricDeviceSupported = false;

  @override
  void initState() {
    super.initState();
    _loadBiometric();
  }

  Future<void> _loadBiometric() async {
    final record = await readBiometricRecord();
    final supported = await biometricSupported();
    if (!mounted) return;
    setState(() {
      biometricDeviceSupported = supported;
      biometricRecord = record;
    });
    if (record == null || !supported) return;
    // طلب البصمة مرة واحدة تلقائياً، وزرها يبقى متاحاً مع كلمة السر دائماً.
    WidgetsBinding.instance.addPostFrameCallback((_) => biometricLogin());
  }

  void biometricNotEnabled() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('الدخول بالبصمة'),
        content: const Text(kBiometricNotEnabledMsg,
            style: TextStyle(fontSize: 15, height: 1.6)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            style: FilledButton.styleFrom(
                backgroundColor: kGold, foregroundColor: kNavy),
            child: const Text('حسناً'),
          ),
        ],
      ),
    );
  }

  Future<void> biometricLogin() async {
    final record = biometricRecord;
    if (record == null || biometricBusy || busy) return;
    setState(() { biometricBusy = true; err = null; });
    try {
      final verified = await authenticateBiometric(
          'استخدم بصمتك للدخول إلى حساب ${record['username']}');
      if (!mounted) return;
      if (!verified) {
        setState(() => err =
            'لم يتم التحقق من البصمة. جرّب مجدداً أو ادخل بكلمة المرور.');
        return;
      }
      session = Session('${record['username']}', '${record['name'] ?? record['username']}',
          '${record['role'] ?? ''}', '${record['token']}', false,
          [for (final x in (record['permissions'] as List? ?? [])) '$x'],
          record['hasAvatar'] == true);
      api.token = session!.token;
      // التأكد أن الجلسة ما تزال صالحة وتحديث الصلاحيات من الخادم.
      try {
        final me = await api.call('/auth/me');
        if (me is Map) {
          session = Session('${me['username'] ?? session!.username}',
              '${me['name'] ?? session!.name}', '${me['role'] ?? session!.role}',
              session!.token, false,
              [for (final x in (me['permissions'] as List? ?? [])) '$x'],
              me['hasAvatar'] == true);
        }
      } on ApiError catch (e) {
        if (e.status == 401) {
          // الجلسة انتهت: يُلغى تفعيل البصمة ويلزم دخول بكلمة السر.
          session = null;
          api.token = null;
          await disableBiometric();
          await storage.delete(key: 'session');
          if (mounted) {
            setState(() {
              biometricRecord = null;
              err = 'انتهت جلستك. ادخل بكلمة المرور، ويمكنك إعادة تفعيل البصمة.';
            });
          }
          return;
        }
        // بلا إنترنت: نكمل بالصلاحيات المحفوظة كما في الاستعادة العادية.
      }
      await storage.write(key: 'session', value: jsonEncode({
        'username': session!.username, 'name': session!.name,
        'role': session!.role, 'token': session!.token,
        'permissions': session!.permissions,
        'hasAvatar': session!.hasAvatar,
      }));
      await syncBiometricRecord();
      await audit('تسجيل دخول بالبصمة', session!.username);
      registerPushToken();
      widget.onDone();
    } finally {
      if (mounted) setState(() => biometricBusy = false);
    }
  }

  Future<void> login() async {
    if (user.text.trim().isEmpty || pass.text.isEmpty) {
      setState(() => err = 'أدخل اسم المستخدم وكلمة المرور.');
      return;
    }
    setState(() { busy = true; err = null; });
    try {
      final r = await api.call('/auth/login', method: 'POST',
          body: {'username': user.text.trim(), 'password': pass.text});
      final u = r['user'] as Map<String, dynamic>;
      session = Session('${u['username']}', '${u['name'] ?? u['username']}',
          '${u['role']}', '${r['token']}', u['mustChangePassword'] == true,
          [for (final x in (u['permissions'] as List? ?? [])) '$x'],
          u['hasAvatar'] == true);
      api.token = session!.token;
      await storage.write(key: 'session', value: jsonEncode({
        'username': session!.username, 'name': session!.name,
        'role': session!.role, 'token': session!.token,
        'permissions': session!.permissions,
        'hasAvatar': session!.hasAvatar,
      }));
      await audit('تسجيل دخول', session!.username);
      registerPushToken();
      if (session!.mustChangePassword && mounted) {
        await showDialog(context: context, builder: (_) => ChangePasswordDialog(current: pass.text));
      }
      if (mounted) await offerBiometricAfterLogin(context);
      widget.onDone();
    } catch (e) {
      setState(() => err = (e is ApiError && e.status == 0)
          ? e.message
          : 'بيانات الدخول غير صحيحة. تحقق من اسم المستخدم أو كلمة المرور وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(24, 48, 24, 32),
              decoration: const BoxDecoration(
                color: kNavy,
                border: Border(bottom: BorderSide(color: kGold, width: 3)),
              ),
              child: const Column(children: [
                CircleAvatar(
                  radius: 40, backgroundColor: kGold,
                  child: Icon(Icons.menu_book, size: 44, color: kNavy),
                ),
                SizedBox(height: 16),
                Text('إدارة موقع الشيخ محمد أحمد الهادي الكرار',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold, color: Colors.white)),
                SizedBox(height: 6),
                Text('لوحة إدارة الموقع', style: TextStyle(fontSize: 15, color: kGold)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    TextField(
                      controller: user,
                      textInputAction: TextInputAction.next,
                      decoration: dec('اسم المستخدم أو البريد الإلكتروني', icon: Icons.person),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: pass, obscureText: !show,
                      decoration: dec('كلمة المرور', icon: Icons.lock).copyWith(
                        suffixIcon: IconButton(
                          icon: Icon(show ? Icons.visibility_off : Icons.visibility),
                          tooltip: show ? 'إخفاء كلمة المرور' : 'إظهار كلمة المرور',
                          onPressed: () => setState(() => show = !show),
                        ),
                      ),
                      onSubmitted: (_) => login(),
                    ),
                    if (err != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Row(children: [
                          Icon(Icons.error_outline, color: Colors.red.shade800),
                          const SizedBox(width: 8),
                          Expanded(child: Text(err!,
                              style: TextStyle(color: Colors.red.shade900, fontSize: 15))),
                        ]),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: busy ? null : login,
                      child: busy
                          ? const SizedBox(height: 22, width: 22,
                              child: CircularProgressIndicator(color: Colors.white))
                          : const Text('تسجيل الدخول'),
                    ),
                    if (showBiometricButton(
                        supported: biometricDeviceSupported)) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: (busy || biometricBusy)
                            ? null
                            : (biometricRecord != null
                                ? biometricLogin
                                : biometricNotEnabled),
                        icon: biometricBusy
                            ? const SizedBox(height: 20, width: 20,
                                child: CircularProgressIndicator())
                            : const Icon(Icons.fingerprint, color: kGold),
                        label: Text(biometricRecord != null
                            ? 'الدخول بالبصمة (${biometricRecord!['username']})'
                            : 'الدخول بالبصمة'),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                          'بصمتك تبقى في هاتفك ولا تُرسل إلى الموقع. '
                          'كلمة المرور متاحة دائماً إن لم تعمل البصمة.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: Colors.grey, height: 1.5)),
                    ],
                  ]),
                ),
              ),
            ),
            const Text('mohamedalahadi.com',
                style: TextStyle(color: Colors.grey, fontSize: 13)),
          ]),
        ),
      ),
    );
  }
}

String? passwordPolicy(String pw) {
  if (pw.length < 8) return 'كلمة المرور يجب ألا تقل عن 8 أحرف.';
  if (!RegExp(r'[A-Za-z\u0621-\u064a]').hasMatch(pw)) return 'يجب أن تحتوي على حرف واحد على الأقل.';
  if (!RegExp(r'[0-9]').hasMatch(pw)) return 'يجب أن تحتوي على رقم واحد على الأقل.';
  if (!RegExp(r'[A-Z\u0621-\u064a]').hasMatch(pw)) return 'يجب أن تحتوي على حرف كبير أو حرف عربي.';
  return null;
}

class ChangePasswordDialog extends StatefulWidget {
  final String? current;
  const ChangePasswordDialog({super.key, this.current});
  @override
  State<ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<ChangePasswordDialog> {
  late final cur = TextEditingController(text: widget.current ?? '');
  final nw = TextEditingController();
  final cf = TextEditingController();
  String? err;
  bool busy = false;

  Future<void> save() async {
    final p = passwordPolicy(nw.text);
    if (p != null || nw.text != cf.text) {
      setState(() => err = p ?? 'كلمتا المرور غير متطابقتين.');
      return;
    }
    setState(() => busy = true);
    try {
      await api.call('/auth/change-password', method: 'POST',
          body: {'currentPassword': cur.text, 'newPassword': nw.text});
      // تغيير كلمة السر يلغي تفعيل البصمة؛ يعاد تفعيلها من «حسابي».
      await disableBiometric();
      if (mounted) {
        snack(context, 'تم تغيير كلمة المرور بنجاح، وأُلغي الدخول بالبصمة. فعّله من «حسابي» إن أردت.');
        Navigator.pop(context);
      }
    } catch (e) {
      setState(() => err = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('تغيير كلمة المرور'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: cur, obscureText: true, decoration: dec('كلمة المرور الحالية')),
        const SizedBox(height: 10),
        TextField(controller: nw, obscureText: true, decoration: dec('كلمة المرور الجديدة')),
        const SizedBox(height: 10),
        TextField(controller: cf, obscureText: true, decoration: dec('تأكيد كلمة المرور')),
        if (err != null) ...[const SizedBox(height: 10), Text(err!, style: const TextStyle(color: Colors.red))],
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('لاحقاً')),
        FilledButton(onPressed: busy ? null : save, child: const Text('حفظ')),
      ],
    );
  }
}

class HomePage extends StatefulWidget {
  final VoidCallback onLogout;
  const HomePage({super.key, required this.onLogout});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int index = 0;
  List<dynamic> materials = [];
  List<dynamic> categories = [];
  List<dynamic> users = [];
  Map<String, dynamic> notif = {};
  bool loading = true;
  String? error;

  // تطبيق واحد لكل الحسابات: الأقسام تظهر حسب صلاحيات الحساب فقط.
  // الشيخ يرى الأسئلة، المطوّر يرى بلاغات التطبيق وأسئلته وإصداراته،
  // مدير المحتوى يرى المحتوى، ومدير النظام يرى الكل.
  List<(String, IconData)> get tabs => [
        ('نظرة عامة', Icons.dashboard),
        if (session!.can('content.write') || session!.can('content.publish') ||
            session!.can('content.delete'))
          ('المحتوى', Icons.library_books),
        if (session!.can('content.write')) ('إضافة مادة', Icons.add_circle),
        if (session!.can('categories.write')) ('التصنيفات', Icons.folder),
        if (session!.can('content.write')) ('قائمة التلاوة', Icons.playlist_play),
        if (session!.can('content.write')) ('المحاضرات', Icons.event),
        if (session!.can('questions.answer') || session!.can('questions.moderate'))
          ('الأسئلة', Icons.question_answer),
        if (session!.isDeveloper) ('تطبيق خُطبة', Icons.phone_android),
        if (session!.can('users.manage')) ('المستخدمون', Icons.people),
        if (session!.can('audit.view')) ('سجل العمليات', Icons.list_alt),
        ('حسابي', Icons.account_circle),
      ];

  bool _openingShared = false;

  @override
  void initState() {
    super.initState();
    sharedAudioSignal.addListener(_consumeSharedAudio);
    pushSignal.addListener(_onPush);
    pendingSection.addListener(_openPendingSection);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPendingSection());
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeSharedAudio());
    api.onUnauthorized = () {
      if (mounted && session != null) {
        snack(context, 'انتهت الجلسة. سجّل الدخول مجدداً.', error: true);
        logout();
      }
    };
    refresh();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkAppUpdate());
  }

  bool _checkingUpdate = false;

  // فحص التحديث عند فتح التطبيق بعد الدخول: صامت تماماً عند الفشل أو بلا نت.
  Future<void> _checkAppUpdate() async {
    if (_checkingUpdate || !mounted) return;
    _checkingUpdate = true;
    try {
      // مهلة قصيرة حتى لا يزاحم تحميل النظرة العامة أو شاشة الصوت المُشارك.
      await Future.delayed(const Duration(milliseconds: 800));
      if (!mounted || _openingShared || pendingSharedAudioPath != null) return;
      final data = await api.call('/admin-app/release',
          timeout: const Duration(seconds: 10));
      if (!mounted || data is! Map) return;
      final release = AppRelease.fromJson(data);
      if (release.version.isEmpty) return;
      var currentVersion = '';
      var currentCode = 0;
      try {
        final info = await PackageInfo.fromPlatform();
        currentVersion = info.version;
        currentCode = int.tryParse(info.buildNumber) ?? 0;
      } catch (_) { /* منصة بلا بيانات حزمة: نتوقف بصمت */ }
      if (!mounted || currentVersion.isEmpty) return;

      if (isNewerRelease(
          currentVersion: currentVersion,
          currentCode: currentCode,
          latestVersion: release.version,
          latestCode: release.versionCode)) {
        String? dismissedVersion;
        DateTime? dismissedAt;
        try {
          final raw = await storage.read(key: 'app_update_dismissed');
          if (raw != null) {
            final j = jsonDecode(raw) as Map<String, dynamic>;
            dismissedVersion = '${j['version'] ?? ''}';
            dismissedAt = DateTime.tryParse('${j['at'] ?? ''}');
          }
        } catch (_) {}
        if (!mounted ||
            !shouldRemindUpdate(
                latestVersion: release.version,
                dismissedVersion: dismissedVersion,
                dismissedAt: dismissedAt,
                now: DateTime.now())) {
          return;
        }
        await _showUpdateDialog(release, currentVersion);
        return;
      }

      // لا إصدار أحدث: أول فتح بعد تثبيت هذا الإصدار يعرض «الجديد فيه» مرة واحدة.
      final lastSeen = await storage.read(key: 'app_last_seen_version');
      if (!mounted ||
          !shouldShowWhatsNew(
              currentVersion: currentVersion,
              latestVersion: release.version,
              lastSeenVersion: lastSeen,
              hasWhatsNew: release.whatsNew.isNotEmpty)) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('الجديد في الإصدار $currentVersion'),
          content: SingleChildScrollView(child: whatsNewList(release.whatsNew)),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              style: FilledButton.styleFrom(
                  backgroundColor: kGold, foregroundColor: kNavy),
              child: const Text('حسناً'),
            ),
          ],
        ),
      );
      await storage.write(key: 'app_last_seen_version', value: currentVersion);
    } catch (_) {
      // بلا نت أو خادم أقدم بلا نقطة النهاية: التطبيق يعمل عادياً بلا إزعاج.
    } finally {
      _checkingUpdate = false;
    }
  }

  Future<void> _showUpdateDialog(AppRelease release, String currentVersion) async {
    final download = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('يوجد إصدار جديد'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                'إصدارك الحالي $currentVersion، والجديد ${release.version}'
                '${release.sizeLabel.isEmpty ? '' : ' (${release.sizeLabel})'}.',
                style: const TextStyle(fontSize: 15, height: 1.5)),
            if (release.whatsNew.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('الجديد في الإصدار:',
                  style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold, color: kNavy)),
              const SizedBox(height: 8),
              whatsNewList(release.whatsNew),
            ],
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('لاحقاً')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
                backgroundColor: kGold, foregroundColor: kNavy),
            child: const Text('تحميل الإصدار الجديد'),
          ),
        ],
      ),
    );
    if (download == true) {
      final uri = Uri.tryParse(release.downloadUrl);
      var opened = false;
      if (uri != null && uri.scheme == 'https') {
        try {
          opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        } catch (_) {}
      }
      if (!opened && mounted) {
        snack(context, 'تعذر فتح رابط التحميل. جرّب من صفحة «تطبيق الإدارة» في إدارة الموقع.',
            error: true);
      }
    } else if (download == false) {
      // «لاحقاً»: تذكير بعد 24 ساعة، لا إخفاء للأبد.
      await storage.write(
          key: 'app_update_dismissed',
          value: jsonEncode({
            'version': release.version,
            'at': DateTime.now().toIso8601String(),
          }));
    }
  }

  @override
  void dispose() {
    sharedAudioSignal.removeListener(_consumeSharedAudio);
    pushSignal.removeListener(_onPush);
    pendingSection.removeListener(_openPendingSection);
    super.dispose();
  }

  void _onPush() {
    if (!mounted) return;
    refreshNotifications();
    snack(context, 'وصل إشعار جديد. راجع «يحتاج انتباهك» في النظرة العامة.');
  }

  void _openPendingSection() {
    final section = pendingSection.value;
    if (!mounted || section == null) return;
    pendingSection.value = null;
    final title = section == 'developer' ? 'تطبيق خُطبة'
        : section == 'questions' ? 'الأسئلة' : 'نظرة عامة';
    final i = tabs.indexWhere((e) => e.$1 == title);
    if (i >= 0) setState(() => index = i);
    refreshNotifications();
  }

  // فتح شاشة إضافة مادة بالملف المُشارك، والرفع يبدأ تلقائياً داخلها.
  void _consumeSharedAudio() {
    if (!mounted || _openingShared || loading) return;
    final path = pendingSharedAudioPath;
    if (path == null) return;
    if (!session!.can('content.write')) {
      pendingSharedAudioPath = null;
      snack(context, 'وصل ملف صوتي، لكن حسابك لا يملك صلاحية إضافة مواد.', error: true);
      return;
    }
    final name = pendingSharedAudioName;
    final mime = pendingSharedAudioMime;
    pendingSharedAudioPath = null;
    pendingSharedAudioName = null;
    pendingSharedAudioMime = null;
    _openingShared = true;
    Navigator.push(context, MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: const Text('رفع صوت مُشارك')),
        body: MaterialEditor(categories: categories, refresh: refresh,
            sharedPath: path, sharedName: name, sharedMime: mime,
            done: () { if (mounted) Navigator.pop(ctx); }),
      ),
    )).whenComplete(() => _openingShared = false);
  }

  Future<void> refresh() async {
    setState(() { loading = true; error = null; });
    try {
      final r = await Future.wait([
        api.call('/materials'),
        api.call('/categories'),
        if (session!.can('users.manage')) api.call('/auth/users').catchError((_) => []),
      ]);
      materials = (r[0] is List ? r[0] : (r[0]['items'] ?? [])) as List<dynamic>;
      categories = (r[1] is List ? r[1] : (r[1]['items'] ?? [])) as List<dynamic>;
      if (r.length > 2 && r[2] is List) users = r[2] as List<dynamic>;
      await refreshNotifications();
    } catch (e) {
      error = '$e';
      if (e is ApiError && e.status == 401) await logout();
    } finally {
      if (mounted) setState(() => loading = false);
      _consumeSharedAudio();
    }
  }

  // إشعارات داخل التطبيق: تُجلب عند الفتح والتحديث فقط (لا push خارجي).
  Future<void> refreshNotifications() async {
    try {
      final n = await api.call('/admin/notifications');
      if (n is Map && mounted) {
        setState(() => notif = Map<String, dynamic>.from(n));
      }
    } catch (_) { /* خادم أقدم بلا إشعارات: نتجاهل بصمت */ }
  }

  int badgeFor(String title) => switch (title) {
        'تطبيق خُطبة' => developerBadge(notif),
        'الأسئلة' => int.tryParse('${notif['sheikh_questions_pending'] ?? 0}') ?? 0,
        _ => 0,
      };

  Future<void> sendDeveloperAlert() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('تنبيه المطوّر'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('اكتب تنبيهاً قصيراً، وسيظهر للمطوّر داخل تطبيق الإدارة عند فتحه.'),
        const SizedBox(height: 12),
        TextField(controller: ctrl, maxLines: 4, maxLength: 500,
            decoration: dec('نص التنبيه')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(context, true),
            child: const Text('إرسال التنبيه')),
      ],
    ));
    if (ok != true || ctrl.text.trim().length < 3) {
      if (ok == true && mounted) snack(context, 'اكتب التنبيه أولاً.', error: true);
      return;
    }
    try {
      await api.call('/admin/notifications/alert', method: 'POST',
          body: {'message': ctrl.text.trim()});
      if (mounted) snack(context, 'أُرسل التنبيه إلى المطوّر.');
      await refreshNotifications();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> markAlertsRead() async {
    try {
      await api.call('/admin/notifications/alerts/read', method: 'POST');
      await refreshNotifications();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> logout() async {
    if (session == null) { widget.onLogout(); return; }
    await unregisterPushToken();
    await audit('تسجيل خروج', session?.username ?? '');
    // لا نمسح تفعيل البصمة عند الخروج حتى يظهر زرها في شاشة الدخول
    // ويعمل؛ يُلغى فقط من «حسابي» أو بتغيير كلمة المرور أو انتهاء الجلسة.
    session = null;
    api.token = null;
    await storage.delete(key: 'session');
    widget.onLogout();
  }

  Widget page(String title) {
    switch (title) {
      case 'نظرة عامة':
        return Overview(materials: materials, categories: categories, users: users,
            isAdmin: session!.can('users.manage'), notif: notif,
            onSendAlert: sendDeveloperAlert, onMarkAlertsRead: markAlertsRead,
            go: (t) {
          final i = tabs.indexWhere((e) => e.$1 == t);
          if (i >= 0) setState(() => index = i);
        });
      case 'المحتوى':
        return ContentList(materials: materials, categories: categories, refresh: refresh);
      case 'إضافة مادة':
        return MaterialEditor(categories: categories, refresh: refresh,
            done: () => setState(() => index = tabs.indexWhere((e) => e.$1 == 'المحتوى').clamp(0, tabs.length - 1)));
      case 'التصنيفات':
        return CategoriesPage(categories: categories, materials: materials, refresh: refresh);
      case 'قائمة التلاوة':
        return MushafPage(materials: materials);
      case 'المحاضرات':
        return LecturesPage();
      case 'الأسئلة':
        return QuestionsPage();
      case 'تطبيق خُطبة':
        return DeveloperPage(onSeen: refreshNotifications);
      case 'المستخدمون':
        return UsersPage(users: users, refresh: refresh);
      case 'سجل العمليات':
        return AuditPage();
      default:
        return AccountPage(onLogout: logout);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = tabs;
    if (index >= t.length) index = 0;
    // التنقل السفلي: الأقسام كلها إن كانت قليلة، وإلا أول ثلاثة + «المزيد» يفتح الدرج.
    // (قبلاً كان يُظهر أربعة فقط ويُبرز الرابع خطأً عند فتح قسم بعده.)
    final shown = t.length <= 5 ? t.length : 3;
    final hasMore = t.length > 5;
    return Scaffold(
      appBar: AppBar(
        title: Text(t[index].$1),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: refresh, tooltip: 'تحديث'),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: const BoxDecoration(
                color: kNavy,
                border: Border(bottom: BorderSide(color: kGold, width: 3)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const ProfileAvatar(radius: 28, fallbackIcon: Icons.menu_book),
                const SizedBox(height: 12),
                Text(session!.name,
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                Text(roleLabels[session!.role] ?? session!.role,
                    style: const TextStyle(color: kGold, fontSize: 14)),
              ]),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < t.length; i++)
              ListTile(
                leading: Icon(t[i].$2, color: i == index ? kGold : kNavy),
                title: Text(t[i].$1,
                    style: TextStyle(fontWeight: i == index ? FontWeight.bold : FontWeight.normal)),
                selected: i == index,
                selectedTileColor: kGold.withValues(alpha: 0.15),
                trailing: badgeFor(t[i].$1) > 0
                    ? Badge(label: Text('${badgeFor(t[i].$1)}'))
                    : null,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                onTap: () { setState(() => index = i); Navigator.pop(context); },
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.logout, color: Colors.red),
              title: const Text('تسجيل الخروج'),
              onTap: () { Navigator.pop(context); logout(); },
            ),
          ]),
        ),
      ),
      body: loading
          ? const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('جارٍ التحميل…', style: TextStyle(fontSize: 16, color: kNavy)),
            ]))
          : error != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.cloud_off, size: 56, color: kGold),
                    const SizedBox(height: 12),
                    Text(error!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
                    const SizedBox(height: 16),
                    FilledButton.icon(onPressed: refresh,
                        icon: const Icon(Icons.refresh), label: const Text('إعادة المحاولة')),
                  ]),
                ))
              : page(t[index].$1),
      bottomNavigationBar: Builder(builder: (ctx) => NavigationBar(
        selectedIndex: index < shown ? index : shown,
        onDestinationSelected: (i) {
          if (hasMore && i == shown) {
            Scaffold.of(ctx).openDrawer();
          } else {
            setState(() => index = i);
          }
        },
        destinations: [
          for (var i = 0; i < shown; i++)
            NavigationDestination(
              icon: Badge(
                isLabelVisible: badgeFor(t[i].$1) > 0,
                label: Text('${badgeFor(t[i].$1)}'),
                child: Icon(t[i].$2),
              ),
              label: t[i].$1,
            ),
          if (hasMore)
            const NavigationDestination(icon: Icon(Icons.more_horiz), label: 'المزيد'),
        ],
      )),
    );
  }
}

class Overview extends StatelessWidget {
  final List<dynamic> materials, categories, users;
  final bool isAdmin;
  final Map<String, dynamic> notif;
  final Future<void> Function() onSendAlert;
  final Future<void> Function() onMarkAlertsRead;
  final void Function(String) go;
  const Overview({super.key, required this.materials, required this.categories,
      required this.users, required this.isAdmin, required this.notif,
      required this.onSendAlert, required this.onMarkAlertsRead, required this.go});

  @override
  Widget build(BuildContext context) {
    int count(bool Function(dynamic) f) => materials.where(f).length;
    final published = count((m) => m['status'] == 'published');
    final drafts = count((m) => m['status'] == 'draft');
    final archived = count((m) => m['status'] == 'archived');
    final withAudio = count((m) => '${m['audio_url'] ?? ''}'.isNotEmpty);
    // الزر الأساسي الواحد حسب مهمة الدور الرئيسية
    final (primaryLabel, primaryIcon, primaryTarget) =
        session!.can('questions.answer')
            ? ('الإجابة عن أسئلة الزوار', Icons.question_answer, 'الأسئلة')
            : session!.can('content.write')
                ? ('إضافة مادة جديدة', Icons.add, 'إضافة مادة')
                : session!.isDeveloper
                    ? ('بلاغات تطبيق خُطبة وأسئلته', Icons.phone_android, 'تطبيق خُطبة')
                    : ('إدارة المحتوى', Icons.library_books, 'المحتوى');
    final stats = <(String, int, IconData)>[
      ('إجمالي المواد', materials.length, Icons.library_books),
      ('منشورة', published, Icons.publish),
      ('مسودات', drafts, Icons.edit_note),
      isAdmin
          ? ('المستخدمون', users.length, Icons.people)
          : ('التصنيفات', categories.length, Icons.folder),
    ];
    final recent = [...materials]
      ..sort((a, b) => '${b['published_at'] ?? b['created_at'] ?? ''}'
          .compareTo('${a['published_at'] ?? a['created_at'] ?? ''}'));
    final recent5 = recent.take(5).toList();
    return ListView(padding: const EdgeInsets.all(16), children: [
      // بطاقة الترحيب + الزر الأساسي
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: kNavy,
          borderRadius: BorderRadius.circular(16),
          border: const Border(bottom: BorderSide(color: kGold, width: 3)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('السلام عليكم، ${session!.name}',
              style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(roleLabels[session!.role] ?? session!.role,
              style: const TextStyle(color: kGold, fontSize: 14)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => go(primaryTarget),
            icon: Icon(primaryIcon, color: kNavy),
            label: Text(primaryLabel, style: const TextStyle(color: kNavy)),
            style: FilledButton.styleFrom(backgroundColor: kGold),
          ),
        ]),
      ),
      // بطاقة الإشعارات: تظهر فقط عند وجود جديد (بلاغ/سؤال/تنبيه مطوّر).
      if (developerBadge(notif) > 0 ||
          (int.tryParse('${notif['sheikh_questions_pending'] ?? 0}') ?? 0) > 0) ...[
        sectionTitle('يحتاج انتباهك'),
        Card(
          margin: EdgeInsets.zero,
          color: kGold.withValues(alpha: 0.18),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if ((int.tryParse('${notif['feedback_unseen'] ?? 0}') ?? 0) > 0)
                Text('بلاغات جديدة عن تطبيق خُطبة: ${notif['feedback_unseen']}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: kNavy)),
              if ((int.tryParse('${notif['reviews_unseen'] ?? 0}') ?? 0) > 0)
                Text('أسئلة أو تقييمات جديدة بانتظار المراجعة: ${notif['reviews_unseen']}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: kNavy)),
              if ((int.tryParse('${notif['alerts_unread'] ?? 0}') ?? 0) > 0)
                Text('تنبيهات غير مقروءة للمطوّر: ${notif['alerts_unread']}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: kNavy)),
              if ((int.tryParse('${notif['sheikh_questions_pending'] ?? 0}') ?? 0) > 0)
                Text('أسئلة للشيخ بانتظار الإجابة: ${notif['sheikh_questions_pending']}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: kNavy)),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (developerBadge(notif) > 0)
                  FilledButton.icon(onPressed: () => go('تطبيق خُطبة'),
                      icon: const Icon(Icons.notifications_active),
                      label: const Text('عرض الجديد')),
                if ((int.tryParse('${notif['sheikh_questions_pending'] ?? 0}') ?? 0) > 0 &&
                    session!.can('questions.moderate'))
                  OutlinedButton.icon(onPressed: () => go('الأسئلة'),
                      icon: const Icon(Icons.question_answer),
                      label: const Text('أسئلة الشيخ')),
              ]),
            ]),
          ),
        ),
      ],
      // تنبيهات المطوّر الواردة (لأصحاب صلاحية تطبيق خُطبة).
      if ((notif['alerts'] as List? ?? []).isNotEmpty) ...[
        sectionTitle('تنبيهات للمطوّر'),
        Card(
          margin: EdgeInsets.zero,
          child: Column(children: [
            for (final a in (notif['alerts'] as List).take(5))
              ListTile(
                leading: Icon(a['is_read'] == true
                    ? Icons.mark_email_read : Icons.mark_email_unread, color: kGold),
                title: Text('${a['message'] ?? ''}'),
                subtitle: Text('${a['sender_name'] ?? ''} · ${fmtDate(a['created_at'])}'),
              ),
            if ((int.tryParse('${notif['alerts_unread'] ?? 0}') ?? 0) > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: OutlinedButton.icon(onPressed: onMarkAlertsRead,
                    icon: const Icon(Icons.done_all),
                    label: const Text('تعليم الكل كمقروء')),
              ),
          ]),
        ),
      ],
      sectionTitle('أرقام سريعة'),
      GridView.count(
        crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.6,
        children: [
          for (final c in stats)
            Card(
              margin: EdgeInsets.zero,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(c.$3, color: kGold, size: 26),
                const SizedBox(height: 4),
                Text('${c.$2}',
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: kNavy)),
                Text(c.$1, style: const TextStyle(fontSize: 14)),
              ]),
            ),
        ],
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        Chip(label: Text('مواد مؤرشفة: $archived',
            style: const TextStyle(color: kNavy, fontWeight: FontWeight.bold))),
        Chip(label: Text('مواد بملفات صوتية: $withAudio',
            style: const TextStyle(color: kNavy, fontWeight: FontWeight.bold))),
      ]),
      sectionTitle('إجراءات سريعة'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (session!.can('content.write') || session!.can('content.publish'))
          OutlinedButton.icon(onPressed: () => go('المحتوى'),
              icon: const Icon(Icons.search), label: const Text('إدارة المحتوى')),
        if (session!.can('categories.write'))
          OutlinedButton.icon(onPressed: () => go('التصنيفات'),
              icon: const Icon(Icons.folder), label: const Text('التصنيفات')),
        if (session!.can('questions.moderate') && !session!.can('questions.answer'))
          OutlinedButton.icon(onPressed: () => go('الأسئلة'),
              icon: const Icon(Icons.question_answer), label: const Text('أسئلة الشيخ')),
        if (session!.isDeveloper && session!.can('content.write'))
          OutlinedButton.icon(onPressed: () => go('تطبيق خُطبة'),
              icon: const Icon(Icons.phone_android), label: const Text('تطبيق خُطبة')),
        if (notif['can_send_alert'] == true)
          OutlinedButton.icon(onPressed: onSendAlert,
              icon: const Icon(Icons.campaign), label: const Text('تنبيه المطوّر')),
      ]),
      sectionTitle('أحدث المواد'),
      Card(
        margin: EdgeInsets.zero,
        child: recent5.isEmpty
            ? emptyState(Icons.library_books, 'لا توجد مواد بعد.')
            : Column(children: [
                for (var i = 0; i < recent5.length; i++) ...[
                  ListTile(
                    onTap: '${recent5[i]['audio_url'] ?? ''}'.isEmpty ? null
                        : () => showAudioPlayer(context,
                            '${recent5[i]['title'] ?? 'بدون عنوان'}',
                            '${recent5[i]['audio_url']}'),
                    leading: CircleAvatar(
                      backgroundColor: kCream,
                      child: Icon(
                          '${recent5[i]['audio_url'] ?? ''}'.isEmpty
                              ? Icons.audiotrack : Icons.play_arrow,
                          color: kGold),
                    ),
                    title: Text('${recent5[i]['title'] ?? 'بدون عنوان'}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        '${recent5[i]['category_name'] ?? ''} · ${fmtDate(recent5[i]['published_at'] ?? recent5[i]['created_at'])}'),
                    trailing: statusChip('${recent5[i]['status']}'),
                  ),
                  if (i < recent5.length - 1) const Divider(height: 1, indent: 72),
                ],
              ]),
      ),
    ]);
  }
}

String statusLabel(String s) =>
    s == 'published' ? 'منشور' : s == 'draft' ? 'مسودة' : 'مؤرشف';

class ContentList extends StatefulWidget {
  final List<dynamic> materials, categories;
  final Future<void> Function() refresh;
  const ContentList({super.key, required this.materials, required this.categories, required this.refresh});
  @override
  State<ContentList> createState() => _ContentListState();
}

class _ContentListState extends State<ContentList> {
  String q = '';
  String? statusFilter;

  Future<void> toggleStatus(dynamic m) async {
    final next = m['status'] == 'published' ? 'archived' : 'published';
    if (!await confirm(context, next == 'archived' ? 'أرشفة المادة' : 'نشر المادة',
        'تأكيد تغيير حالة «${m['title']}» إلى ${statusLabel(next)}.')) return;
    try {
      await api.call('/materials/${m['id']}/status', method: 'PATCH', body: {'status': next});
      await audit(next == 'archived' ? 'أرشفة مادة' : 'نشر مادة', '${m['title']}');
      if (mounted) snack(context, next == 'archived' ? 'تمت أرشفة المادة.' : 'تم نشر المادة.');
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> delete(dynamic m) async {
    if (!await confirm(context, 'حذف المادة',
        'سيتم حذف «${m['title']}» نهائياً من الأرشيف. هل تريد المتابعة؟', ok: 'حذف')) return;
    try {
      await api.call('/materials/${m['id']}', method: 'DELETE');
      await audit('حذف مادة', '${m['title']}');
      if (mounted) snack(context, 'تم حذف المادة.');
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.materials.where((m) {
      if (statusFilter != null && m['status'] != statusFilter) return false;
      if (q.isEmpty) return true;
      return '${m['title']} ${m['author']} ${m['category_name']}'.toLowerCase().contains(q.toLowerCase());
    }).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: TextField(
          decoration: dec('بحث بالعنوان أو المؤلف أو التصنيف', icon: Icons.search),
          onChanged: (v) => setState(() => q = v),
        ),
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          for (final (label, value) in [('الكل', null), ('منشور', 'published'), ('مسودة', 'draft'), ('مؤرشف', 'archived')])
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: ChoiceChip(
                label: Text(label, style: TextStyle(
                    color: statusFilter == value ? Colors.white : kNavy,
                    fontWeight: FontWeight.bold)),
                checkmarkColor: Colors.white,
                selected: statusFilter == value,
                onSelected: (_) => setState(() => statusFilter = value),
              ),
            ),
          Chip(label: Text('${list.length} مادة', style: const TextStyle(color: kNavy, fontWeight: FontWeight.bold)),
              visualDensity: VisualDensity.compact),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: list.isEmpty
            ? Center(child: emptyState(Icons.search_off, 'لا توجد مواد مطابقة. جرّب كلمة بحث أخرى أو غيّر المرشّح.'))
            : ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final m = list[i];
                  return Card(
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ListTile(
                      onTap: () {
                        final url = '${m['audio_url'] ?? ''}';
                        if (url.isEmpty) {
                          snack(context, 'لا يوجد ملف صوتي لهذه المادة.', error: true);
                        } else {
                          showAudioPlayer(context, '${m['title'] ?? 'بدون عنوان'}', url);
                        }
                      },
                      leading: CircleAvatar(
                        backgroundColor: kCream,
                        child: Icon(
                            '${m['audio_url'] ?? ''}'.isEmpty
                                ? Icons.audiotrack : Icons.play_arrow,
                            color: kGold),
                      ),
                      title: Text('${m['title'] ?? 'بدون عنوان'}',
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy)),
                      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const SizedBox(height: 4),
                        Text('${m['category_name'] ?? '—'} · '
                            '${fmtDuration(m['duration_seconds'] ?? m['duration'])} · ${fmtDate(m['published_at'] ?? m['created_at'])}'),
                        const SizedBox(height: 6),
                        statusChip('${m['status']}'),
                      ]),
                      trailing: PopupMenuButton<String>(
                        onSelected: (a) async {
                          if (a == 'edit') {
                            await Navigator.push(context, MaterialPageRoute(
                              builder: (_) => Scaffold(
                                appBar: AppBar(title: const Text('تعديل مادة')),
                                body: MaterialEditor(categories: widget.categories,
                                    refresh: widget.refresh, existing: m,
                                    done: () => Navigator.pop(context)),
                              ),
                            ));
                          } else if (a == 'status') {
                            await toggleStatus(m);
                          } else if (a == 'delete') {
                            await delete(m);
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(value: 'edit',
                              child: ListTile(leading: Icon(Icons.edit, color: kNavy), title: Text('تعديل'))),
                          PopupMenuItem(value: 'status',
                              child: ListTile(
                                leading: Icon(m['status'] == 'published' ? Icons.archive : Icons.publish, color: kNavy),
                                title: Text(m['status'] == 'published' ? 'أرشفة' : 'نشر'))),
                          const PopupMenuItem(value: 'delete',
                              child: ListTile(leading: Icon(Icons.delete, color: Colors.red), title: Text('حذف'))),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    ]);
  }
}

class MaterialEditor extends StatefulWidget {
  final List<dynamic> categories;
  final Future<void> Function() refresh;
  final dynamic existing;
  final VoidCallback done;
  // ملف صوتي وصل بمشاركة من تطبيق آخر: يُرفع تلقائياً عند فتح الشاشة.
  final String? sharedPath, sharedName, sharedMime;
  const MaterialEditor({super.key, required this.categories, required this.refresh,
      this.existing, required this.done,
      this.sharedPath, this.sharedName, this.sharedMime});
  @override
  State<MaterialEditor> createState() => _MaterialEditorState();
}

class _MaterialEditorState extends State<MaterialEditor> {
  int step = 0;
  bool busy = false;
  double? uploadProgress;
  String? uploadMsg;
  String? storageKey;
  bool compressAudio = true; // ضغط الصوت قبل الرفع، يمكن إيقافه من الشاشة
  String compressLevel = 'medium';
  bool compressing = false;

  final audioUrl = TextEditingController();
  final pdfUrl = TextEditingController();
  final duration = TextEditingController();
  final title = TextEditingController();
  final author = TextEditingController(text: 'الشيخ محمد أحمد الهادي الكرار');
  final description = TextEditingController();
  final keywords = TextEditingController();
  final archiveUrl = TextEditingController();
  final body = TextEditingController();
  String? categoryId;
  String type = 'audio';
  String status = 'published';
  DateTime date = DateTime.now();
  double fontSize = 1.125, lineHeight = 2;
  bool preview = false;

  @override
  void initState() {
    super.initState();
    final m = widget.existing;
    if (m != null) {
      audioUrl.text = '${m['audio_url'] ?? ''}';
      pdfUrl.text = '${m['document_url'] ?? ''}';
      final dur = int.tryParse('${m['duration_seconds'] ?? m['duration'] ?? ''}') ?? 0;
      duration.text = dur > 0 ? '$dur' : '';
      title.text = '${m['title'] ?? ''}';
      author.text = '${m['author'] ?? ''}';
      description.text = '${m['description'] ?? ''}';
      keywords.text = (m['keywords'] is List) ? (m['keywords'] as List).join('، ') : '${m['keywords'] ?? ''}';
      archiveUrl.text = '${m['archive_url'] ?? ''}';
      body.text = (m['body'] is List) ? (m['body'] as List).join('\n\n') : '${m['body'] ?? ''}';
      categoryId = m['category_id']?.toString();
      type = '${m['content_type'] ?? 'audio'}';
      status = '${m['status'] ?? 'published'}';
      date = DateTime.tryParse('${m['published_at'] ?? m['created_at'] ?? ''}'.replaceFirst(' ', 'T')) ?? DateTime.now();
      storageKey = m['storage_key']?.toString();
      final rs = m['reading_settings'];
      if (rs is Map) {
        const sizes = [1.0, 1.125, 1.25, 1.5, 1.75];
        const heights = [1.7, 2.0, 2.4, 2.8, 3.2];
        final fs = double.tryParse('${rs['fontSize'] ?? ''}');
        final lh = double.tryParse('${rs['lineHeight'] ?? ''}');
        if (fs != null && sizes.contains(fs)) fontSize = fs;
        if (lh != null && heights.contains(lh)) lineHeight = lh;
      }
      if (!['audio', 'article', 'book'].contains(type)) type = 'audio';
      if (!['published', 'draft', 'archived'].contains(status)) status = 'published';
      if (categoryId != null &&
          !widget.categories.any((c) => '${c['id']}' == categoryId)) {
        categoryId = null;
      }
    }
    if (widget.sharedPath != null && title.text.trim().isEmpty) {
      title.text = titleFromFilename(widget.sharedName ?? widget.sharedPath!);
    }
  }

  String driveFix(String v) => driveFixUrl(v);

  Future<void> pickAndUpload(bool isPdf) async {
    final picked = await FilePicker.platform.pickFiles(
      type: isPdf ? FileType.custom : FileType.audio,
      allowedExtensions: isPdf ? ['pdf'] : null,
    );
    if (picked == null || picked.files.isEmpty || picked.files.single.path == null) return;
    await uploadFile(File(picked.files.single.path!), picked.files.single.name, isPdf);
  }

  Future<void> uploadFile(File f, String rawName, bool isPdf, {String? mimeType}) async {
    var name = rawName;
    // ملفات المشاركة قد تصل بلا امتداد: نضيفه من نوعها حتى يقبلها التخزين.
    if (!name.contains('.') && mimeType != null && mimeType.contains('/')) {
      name = '$name.${mimeType.split('/').last.split(';').first}';
    }
    if (!await f.exists()) {
      if (mounted) snack(context, 'تعذر العثور على الملف. شاركه من جديد.', error: true);
      return;
    }
    var size = await f.length();
    if (size > 500 * 1024 * 1024) {
      if (mounted) snack(context, 'الحد الأقصى لحجم الملف 500 ميغابايت.', error: true);
      return;
    }
    var ext = name.split('.').last.toLowerCase();
    // مدة الملف: لتعبئة حقل المدة ولقرار الضغط معاً.
    int? durationSeconds = int.tryParse(duration.text.trim());
    if (!isPdf && (durationSeconds == null || durationSeconds <= 0)) {
      try {
        final probe = AudioPlayer();
        final d = await probe.setFilePath(f.path);
        if (d != null && d.inSeconds > 0) {
          durationSeconds = d.inSeconds;
          if (duration.text.trim().isEmpty) duration.text = '${d.inSeconds}';
        }
        await probe.dispose();
      } catch (_) {}
    }
    // ضغط الصوت قبل الرفع إن استحق. الأصلي لا يُمسّ أبداً؛ المضغوط ملف مؤقت.
    String? compressNote;
    final compressOption =
        compressOptions.firstWhere((o) => o.id == compressLevel);
    if (!isPdf && compressAudio &&
        shouldCompressAudio(ext: ext, sizeBytes: size,
            durationSeconds: durationSeconds,
            targetBitrate: compressOption.bitrate)) {
      final before = size;
      setState(() {
        busy = true; compressing = true; uploadProgress = 0;
        uploadMsg = 'جارٍ ضغط الصوت قبل الرفع… الحجم الحالي ${formatBytes(before)}';
      });
      // تقدّم الضغط يصل من أندرويد عبر نفس القناة.
      audioCompressChannel.setMethodCallHandler((call) async {
        if (call.method == 'progress' && mounted && compressing) {
          final p = (call.arguments as num?)?.toDouble() ?? 0;
          setState(() {
            uploadProgress = p;
            uploadMsg = 'جارٍ ضغط الصوت قبل الرفع… ${(p * 100).round()}٪ '
                '(الحجم الحالي ${formatBytes(before)})';
          });
        }
      });
      try {
        final outPath = '${Directory.systemTemp.path}/dsacms_compressed_'
            '${DateTime.now().millisecondsSinceEpoch}.opus';
        final result = await audioCompressChannel.invokeMapMethod<String, dynamic>(
            'compress', {'input': f.path, 'output': outPath,
              'bitrate': compressOption.bitrate,
              'sampleRate': compressOption.sampleRate});
        final outFile = File(outPath);
        final outSize = (result?['size'] as num?)?.toInt() ??
            (await outFile.exists() ? await outFile.length() : 0);
        if (outSize > 0 && outSize < before) {
          f = outFile;
          ext = result?['format']?.toString() == 'aac' ? 'm4a' : 'opus';
          name = compressedAudioName(name, ext);
          mimeType = ext == 'opus' ? 'audio/opus' : 'audio/mp4';
          size = outSize;
          compressNote = 'ضُغط الصوت من ${formatBytes(before)} إلى '
              '${formatBytes(outSize)} (توفير ${savingsPercent(before, outSize)}٪). ';
        } else {
          // الضغط لم يوفّر شيئاً: ارفع الأصلي كما هو.
          if (await outFile.exists()) await outFile.delete();
          compressNote = 'الضغط لم يقلل الحجم، فيُرفع الأصلي (${formatBytes(before)}). ';
        }
      } on PlatformException catch (e) {
        if (e.code == 'cancelled') {
          if (mounted) {
            setState(() { busy = false; uploadMsg = 'أُلغي الضغط، ولم يُرفع شيء. الملف الأصلي كما هو.';
              uploadProgress = null; });
          }
          return;
        }
        // فشل الضغط (صيغة لا يدعمها الجهاز مثلاً): لا فقدان، الخيار للمستخدم.
        if (!mounted) return;
        final uploadOriginal = await confirm(context, 'تعذر ضغط الصوت',
            'لم يستطع الجهاز ضغط هذا الملف (${e.message ?? e.code}). '
            'الملف الأصلي سليم كما هو (${formatBytes(before)}). هل يُرفع الأصلي دون ضغط؟',
            ok: 'ارفع الأصلي');
        if (!uploadOriginal) {
          if (mounted) {
            setState(() { busy = false; uploadMsg = 'توقف الرفع. الملف الأصلي كما هو.';
              uploadProgress = null; });
          }
          return;
        }
        compressNote = 'رُفع الأصلي دون ضغط (${formatBytes(before)}). ';
      } finally {
        audioCompressChannel.setMethodCallHandler(null);
        if (mounted) setState(() => compressing = false);
      }
    }
    const audioTypes = {'mp3': 'audio/mpeg', 'wav': 'audio/wav', 'ogg': 'audio/ogg',
      'oga': 'audio/ogg', 'm4a': 'audio/mp4', 'aac': 'audio/aac', 'flac': 'audio/flac',
      'opus': 'audio/opus', 'wma': 'audio/x-ms-wma', 'amr': 'audio/amr', '3gp': 'audio/3gpp'};
    final contentType = isPdf
        ? 'application/pdf'
        : (mimeType != null && mimeType.startsWith('audio/')
            ? mimeType.split(';').first
            : (audioTypes[ext] ?? 'audio/mpeg'));
    setState(() { busy = true; uploadProgress = 0; uploadMsg = 'جارٍ تجهيز الرفع إلى Cloudflare R2…'; });
    try {
      final prepared = await api.call('/media-upload', method: 'POST', body: {
        'filename': name, 'contentType': contentType, 'size': size,
        'title': title.text.trim().isEmpty ? name : title.text.trim(),
        'description': description.text.trim(),
      });
      var uploadUrl = prepared['uploadUrl'] as String?;
      if (uploadUrl == null) throw Exception('تعذر تجهيز رابط الرفع حالياً.');
      var usedArchive = prepared['provider'] == 'internet-archive-fallback';
      var uploadToken = (usedArchive ? prepared['archiveUploadToken'] : prepared['uploadToken'])?.toString();
      if (usedArchive && size > (int.tryParse('${prepared['archiveMaxBytes'] ?? 0}') ?? 0)) {
        throw Exception('تعذر R2 والملف أكبر من الحد المسموح للأرشيف الاحتياطي (90 ميغابايت).');
      }
      Future<http.Response> put(String url, String? token) async {
        final isR2 = url.contains('r2.cloudflarestorage.com') || url.contains('X-Amz-Signature=');
        final req = http.StreamedRequest('PUT', Uri.parse(url));
        req.contentLength = size;
        req.headers['Content-Type'] = contentType;
        final bearer = token ?? api.token;
        if (!isR2 && bearer != null) req.headers['Authorization'] = 'Bearer $bearer';
        var sent = 0;
        f.openRead().listen((chunk) {
          sent += chunk.length;
          if (mounted) setState(() {
            uploadProgress = size == 0 ? 1 : sent / size;
            uploadMsg = 'جارٍ رفع الملف… ${((size == 0 ? 1 : sent / size) * 100).round()}٪';
          });
          req.sink.add(chunk);
        }, onDone: () => req.sink.close(), onError: (e) => req.sink.addError(e));
        return http.Response.fromStream(await req.send());
      }

      var res = await put(uploadUrl, uploadToken);
      if ((res.statusCode < 200 || res.statusCode >= 300) &&
          !usedArchive && prepared['archiveUploadUrl'] != null) {
        if (size > (int.tryParse('${prepared['archiveMaxBytes'] ?? 0}') ?? 0)) {
          throw Exception('تعذر الرفع إلى R2، والملف أكبر من الحد المسموح للأرشيف الاحتياطي (90 ميغابايت).');
        }
        usedArchive = true;
        uploadUrl = '${prepared['archiveUploadUrl']}';
        if (mounted) setState(() => uploadMsg = 'تعذر الحفظ في R2؛ جارٍ التحويل إلى أرشيف الإنترنت…');
        res = await put(uploadUrl, prepared['archiveUploadToken']?.toString());
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception('فشل الرفع (${res.statusCode}). تحقق من الاتصال وإعدادات R2.');
      }
      String? fileUrl = prepared['fileUrl']?.toString();
      try {
        final j = jsonDecode(res.body);
        if (j is Map && j['fileUrl'] != null) fileUrl = '${j['fileUrl']}';
      } catch (_) {}
      if (fileUrl == null) throw Exception('اكتمل النقل لكن لم يُرجع التخزين رابطاً صالحاً.');
      setState(() {
        if (isPdf) { pdfUrl.text = fileUrl!; } else { audioUrl.text = fileUrl!; }
        storageKey = usedArchive ? null : prepared['storageKey']?.toString();
        if (usedArchive) archiveUrl.text = fileUrl!;
        uploadMsg = (compressNote ?? '') + (usedArchive
            ? 'تعذر R2؛ حُفظ الملف في أرشيف الإنترنت وأُدرج رابطه الاحتياطي.'
            : 'تم حفظ الملف في Cloudflare R2 وإدراج رابطه تلقائياً.');
        uploadProgress = null;
      });
      if (mounted) snack(context, 'تم رفع الملف بنجاح.');
    } catch (e) {
      setState(() { uploadMsg = '$e'; uploadProgress = null; });
      if (mounted) snack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    if (title.text.trim().isEmpty || author.text.trim().isEmpty || categoryId == null) {
      snack(context, 'العنوان والمؤلف والتصنيف حقول مطلوبة.', error: true);
      setState(() => step = 1);
      return;
    }
    final ok = await confirm(context, 'تأكيد حالة المادة',
        'الحالة المختارة: ${statusLabel(status)}. هل تريد المتابعة؟', ok: 'حفظ بالحالة المختارة');
    if (!ok) return;
    setState(() => busy = true);
    final dateStr = '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    final payload = {
      'title': title.text.trim(),
      'description': description.text.trim(),
      'author': author.text.trim(),
      'categoryId': categoryId,
      'audioUrl': driveFix(audioUrl.text.trim()),
      'documentUrl': pdfUrl.text.trim().isEmpty ? null : driveFix(pdfUrl.text.trim()),
      'contentType': type,
      'storageKey': storageKey,
      'archiveUrl': archiveUrl.text.trim().isEmpty ? null : archiveUrl.text.trim(),
      'archiveStatus': storageKey != null ? 'UPLOADED_TO_R2' : 'ARCHIVED',
      'body': body.text.split(RegExp(r'\n\s*\n')).map((p) => p.trim()).where((p) => p.isNotEmpty).toList(),
      'readingSettings': {'fontSize': fontSize, 'lineHeight': lineHeight},
      'keywords': keywords.text.split(RegExp(r'[،,]')).map((k) => k.trim()).where((k) => k.isNotEmpty).toList(),
      'durationSeconds': int.tryParse(duration.text.trim()) ?? 0,
      'status': status,
      'pubDate': dateStr, 'publishedAt': dateStr, 'published_at': dateStr,
      'date': dateStr, 'createdAt': dateStr, 'created_at': dateStr,
    };
    try {
      final existing = widget.existing;
      final saved = await api.call(
          existing != null ? '/materials/${existing['id']}' : '/materials',
          method: existing != null ? 'PUT' : 'POST', body: payload);
      final savedRow = (saved is Map && saved['material'] is Map) ? saved['material'] : saved;
      final savedId = '${(savedRow as Map)['id'] ?? ''}';
      if (savedId.isEmpty) throw Exception('وصل طلب الحفظ لكن الخادم لم يؤكد إنشاء المادة.');
      final persisted = await api.call('/materials/$savedId');
      if (persisted == null || '${persisted['id']}' != savedId) {
        throw Exception('لم تظهر المادة في قاعدة البيانات بعد الحفظ.');
      }
      await audit(existing != null ? 'تعديل مادة' : 'إضافة مادة', title.text.trim());
      if (mounted) snack(context, 'تم حفظ المادة والتحقق من ظهورها في النظام.');
      await widget.refresh();
      widget.done();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget stepFiles() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.sharedPath != null) ...[
          Card(
            margin: EdgeInsets.zero, color: kCream,
            child: ListTile(
              leading: const CircleAvatar(backgroundColor: Colors.white,
                  child: Icon(Icons.play_arrow, color: kGold)),
              title: Text(widget.sharedName ?? 'ملف صوتي مُشارك',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: const Text('اختر جودة الضغط ثم اضغط «ارفع الآن»'),
              onTap: () => showAudioPlayer(context,
                  widget.sharedName ?? 'ملف صوتي مُشارك', widget.sharedPath!,
                  localFile: true),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (widget.existing != null)
          TextField(controller: audioUrl, decoration: dec('رابط الملف الصوتي', hint: 'https://media.mohamedalahadi.com/...mp3')),
        if (widget.existing != null)
          ValueListenableBuilder<TextEditingValue>(
          valueListenable: audioUrl,
          builder: (c, v, _) => v.text.trim().isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: OutlinedButton.icon(
                    onPressed: () => showAudioPlayer(context,
                        title.text.trim().isEmpty ? 'معاينة الصوت' : title.text.trim(),
                        v.text.trim()),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('تشغيل الصوت للمعاينة'),
                  ),
                ),
        ),
        if (widget.sharedPath != null) ...[
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: busy
                ? null
                : () => uploadFile(File(widget.sharedPath!),
                    widget.sharedName ?? fileBasename(widget.sharedPath!), false,
                    mimeType: widget.sharedMime),
            icon: const Icon(Icons.cloud_upload),
            label: const Text('ارفع الآن'),
          ),
        ],
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: busy ? null : () => pickAndUpload(false),
          icon: const Icon(Icons.upload_file),
          label: const Text('اختيار ملف صوتي ورفعه إلى R2 (حتى 500MB)'),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('ضغط الصوت قبل الرفع'),
          subtitle: const Text(
              'يقلل حجم التسجيل كثيراً بجودة كلام واضحة. الملف الأصلي لا يُمسّ.'),
          value: compressAudio,
          onChanged: busy ? null : (v) => setState(() => compressAudio = v),
        ),
        if (compressAudio)
          Wrap(spacing: 8, children: [
            for (final o in compressOptions)
              ChoiceChip(
                label: Text('${o.label} — ${o.desc}',
                    style: TextStyle(
                        color: compressLevel == o.id ? Colors.white : null)),
                selectedColor: kNavy,
                selected: compressLevel == o.id,
                onSelected: busy
                    ? null
                    : (_) => setState(() => compressLevel = o.id),
              ),
          ]),
        if (compressing)
          OutlinedButton.icon(
            onPressed: () => audioCompressChannel.invokeMethod('cancel'),
            icon: const Icon(Icons.cancel_outlined),
            label: const Text('إلغاء الضغط'),
          ),
        const SizedBox(height: 12),
        TextField(controller: duration, keyboardType: TextInputType.number,
            decoration: dec('المدة بالثواني')),
        const SizedBox(height: 12),
        if (widget.existing != null) ...[
          TextField(controller: pdfUrl, decoration: dec('رابط PDF', hint: 'https://media.mohamedalahadi.com/...pdf')),
          const SizedBox(height: 8),
        ],
        OutlinedButton.icon(
          onPressed: busy ? null : () => pickAndUpload(true),
          icon: const Icon(Icons.picture_as_pdf),
          label: const Text('اختيار PDF ورفعه إلى R2'),
        ),
        if (uploadProgress != null) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: uploadProgress, color: kGold, minHeight: 8,
              borderRadius: BorderRadius.circular(8)),
        ],
        if (uploadMsg != null) ...[
          const SizedBox(height: 8),
          Text(uploadMsg!),
        ],
        const SizedBox(height: 12),
        const Text('يمكنك أيضاً لصق رابط مباشر من Internet Archive أو Google Drive وسيُحوَّل تلقائياً عند الحفظ.'),
      ]);

  Widget stepData() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(controller: title, maxLength: 150, decoration: dec('العنوان *')),
        const SizedBox(height: 10),
        TextField(controller: author, maxLength: 100, decoration: dec('المؤلف *')),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          key: ValueKey('cat-$categoryId'),
          initialValue: categoryId,
          decoration: dec('التصنيف *'),
          items: [for (final c in widget.categories)
            DropdownMenuItem(value: '${c['id']}', child: Text('${c['name']}'))],
          onChanged: (v) => setState(() => categoryId = v),
        ),
        const SizedBox(height: 10),
        TextField(controller: description, maxLines: 3, maxLength: 1000, decoration: dec('الوصف')),
        const SizedBox(height: 10),
        TextField(controller: keywords, decoration: dec('الكلمات المفتاحية', hint: 'افصل بينها بفاصلة')),
        const SizedBox(height: 10),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('تاريخ النشر'),
          subtitle: Text(fmtDate(date.toIso8601String())),
          trailing: const Icon(Icons.calendar_month),
          onTap: () async {
            final d = await showDatePicker(context: context, initialDate: date,
                firstDate: DateTime(2000), lastDate: DateTime(2100));
            if (d != null) setState(() => date = d);
          },
        ),
        DropdownButtonFormField<String>(
          key: ValueKey('type-$type'),
          initialValue: type,
          decoration: dec('نوع المحتوى'),
          items: const [
            DropdownMenuItem(value: 'audio', child: Text('صوتية')),
            DropdownMenuItem(value: 'article', child: Text('مقال نصي')),
            DropdownMenuItem(value: 'book', child: Text('PDF / كتاب')),
          ],
          onChanged: (v) => setState(() => type = v ?? 'audio'),
        ),
        const SizedBox(height: 10),
        TextField(controller: archiveUrl, decoration: dec('رابط احتياطي (Internet Archive)')),
      ]);

  Widget stepBody() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 6, children: [
          for (final (label, insert) in [('عنوان', '## '), ('غامق', '**'), ('قائمة', '- '), ('اقتباس', '> ')])
            ActionChip(label: Text(label), onPressed: () {
              final sel = body.selection;
              final t = body.text;
              final at = sel.isValid ? sel.start : t.length;
              body.text = t.replaceRange(at, at, insert);
              body.selection = TextSelection.collapsed(offset: at + insert.length);
            }),
          ActionChip(
            label: Text(preview ? 'العودة للتحرير' : 'معاينة التنسيق'),
            onPressed: () => setState(() => preview = !preview),
          ),
        ]),
        const SizedBox(height: 10),
        if (preview)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: kGold)),
            child: Text(body.text, style: TextStyle(fontSize: fontSize * 16, height: lineHeight)),
          )
        else
          TextField(controller: body, maxLines: 10,
              decoration: dec('النص الكامل (Markdown)', hint: 'ضع كل فقرة في سطر مستقل')),
        const SizedBox(height: 12),
        DropdownButtonFormField<double>(
          key: ValueKey('fs-$fontSize'),
          initialValue: fontSize,
          decoration: dec('حجم الخط'),
          items: const [
            DropdownMenuItem(value: 1.0, child: Text('صغير')),
            DropdownMenuItem(value: 1.125, child: Text('متوسط')),
            DropdownMenuItem(value: 1.25, child: Text('كبير')),
            DropdownMenuItem(value: 1.5, child: Text('كبير جداً')),
            DropdownMenuItem(value: 1.75, child: Text('الأكبر')),
          ],
          onChanged: (v) => setState(() => fontSize = v ?? 1.125),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<double>(
          key: ValueKey('lh-$lineHeight'),
          initialValue: lineHeight,
          decoration: dec('تباعد الأسطر'),
          items: const [
            DropdownMenuItem(value: 1.7, child: Text('ضيق')),
            DropdownMenuItem(value: 2.0, child: Text('عادي')),
            DropdownMenuItem(value: 2.4, child: Text('واسع')),
            DropdownMenuItem(value: 2.8, child: Text('واسع جداً')),
            DropdownMenuItem(value: 3.2, child: Text('الأوسع')),
          ],
          onChanged: (v) => setState(() => lineHeight = v ?? 2),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          key: ValueKey('status-$status'),
          initialValue: status,
          decoration: dec('حالة النشر'),
          items: const [
            DropdownMenuItem(value: 'published', child: Text('منشور — يظهر للزوار')),
            DropdownMenuItem(value: 'draft', child: Text('مسودة — لا تظهر للزوار')),
            DropdownMenuItem(value: 'archived', child: Text('مؤرشف — مخفي عن الزوار')),
          ],
          onChanged: (v) => setState(() => status = v ?? 'published'),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    return Stepper(
      currentStep: step,
      onStepTapped: (i) => setState(() => step = i),
      controlsBuilder: (c, details) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Row(children: [
          Expanded(
            child: step < 2
                ? FilledButton.icon(onPressed: () => setState(() => step++),
                    icon: const Icon(Icons.arrow_back), label: const Text('التالي'))
                : FilledButton.icon(onPressed: busy ? null : save,
                    icon: const Icon(Icons.save),
                    label: Text(widget.existing != null ? 'حفظ التعديلات' : 'حفظ المادة')),
          ),
          if (step > 0) ...[
            const SizedBox(width: 10),
            OutlinedButton(onPressed: () => setState(() => step--), child: const Text('السابق')),
          ],
        ]),
      ),
      steps: [
        Step(title: const Text('الملفات'), isActive: step >= 0, content: stepFiles()),
        Step(title: const Text('بيانات المادة'), isActive: step >= 1, content: stepData()),
        Step(title: const Text('النص والحفظ'), isActive: step >= 2, content: stepBody()),
      ],
    );
  }
}

class CategoriesPage extends StatefulWidget {
  final List<dynamic> categories, materials;
  final Future<void> Function() refresh;
  const CategoriesPage({super.key, required this.categories, required this.materials, required this.refresh});
  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  final name = TextEditingController();

  int countOf(dynamic c) =>
      widget.materials.where((m) => '${m['category_id']}' == '${c['id']}').length;

  Future<void> add() async {
    final n = name.text.trim();
    if (n.isEmpty) return;
    if (widget.categories.any((c) => '${c['name']}'.trim() == n)) {
      snack(context, 'يوجد تصنيف بهذا الاسم مسبقاً.', error: true);
      return;
    }
    try {
      await api.call('/categories', method: 'POST',
          body: {'name': n, 'description': 'تصنيف مضاف عبر لوحة الإدارة'});
      await audit('إضافة تصنيف', n);
      name.clear();
      if (mounted) snack(context, 'تم إضافة التصنيف.');
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> rename(dynamic c) async {
    final ctrl = TextEditingController(text: '${c['name']}');
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
          title: const Text('تعديل اسم التصنيف'),
          content: TextField(controller: ctrl, decoration: dec('الاسم الجديد')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('حفظ')),
          ],
        ));
    if (ok != true || ctrl.text.trim().isEmpty || ctrl.text.trim() == '${c['name']}') return;
    try {
      await api.call('/categories/${c['id']}', method: 'PATCH', body: {'name': ctrl.text.trim()});
      await audit('تعديل تصنيف', '${c['name']} ← ${ctrl.text.trim()}');
      if (mounted) snack(context, 'تم تعديل اسم التصنيف.');
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> delete(dynamic c) async {
    if (!await confirm(context, 'حذف التصنيف', 'سيتم حذف تصنيف «${c['name']}». هل تريد المتابعة؟', ok: 'حذف')) return;
    try {
      await api.call('/categories/${c['id']}', method: 'DELETE');
      await audit('حذف تصنيف', '${c['name']}');
      if (mounted) snack(context, 'تم حذف التصنيف.');
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(child: TextField(controller: name, maxLength: 50,
                  decoration: dec('اسم التصنيف الجديد', icon: Icons.folder),
                  onSubmitted: (_) => add())),
              const SizedBox(width: 8),
              FilledButton.icon(onPressed: add, icon: const Icon(Icons.add),
                  label: const Text('إضافة')),
            ]),
          ),
        ),
      ),
      Expanded(child: widget.categories.isEmpty
          ? Center(child: emptyState(Icons.folder_open, 'لا توجد تصنيفات بعد. أضف أول تصنيف من الأعلى.'))
          : ListView.builder(
        itemCount: widget.categories.length,
        itemBuilder: (_, i) {
          final c = widget.categories[i];
          final n = countOf(c);
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: kCream,
                child: Icon(Icons.folder, color: kGold),
              ),
              title: Text('${c['name']}',
                  style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy)),
              subtitle: Text('$n مادة'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: const Icon(Icons.edit), tooltip: 'تعديل الاسم', onPressed: () => rename(c)),
                IconButton(
                  icon: const Icon(Icons.delete),
                  tooltip: n > 0 ? 'لا يمكن حذف تصنيف يحتوي على مواد' : 'حذف',
                  onPressed: n > 0 ? null : () => delete(c),
                ),
              ]),
            ),
          );
        },
          )),
    ]);
  }
}

class MushafPage extends StatefulWidget {
  final List<dynamic> materials;
  const MushafPage({super.key, required this.materials});
  @override
  State<MushafPage> createState() => _MushafPageState();
}

class _MushafPageState extends State<MushafPage> {
  List<Map<String, dynamic>> items = [];
  bool loading = true, busy = false;
  String? selectedId;
  final start = TextEditingController();
  final end = TextEditingController();

  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    try {
      final r = await api.call('/mushaf/playlist');
      items = ((r['items'] ?? []) as List).map((e) => Map<String, dynamic>.from(e)).toList()
        ..sort((a, b) => ((a['start_ayah'] as num?) ?? 0).compareTo((b['start_ayah'] as num?) ?? 0));
    } catch (e) {
      if (mounted) snack(context, 'تعذر تحميل القائمة: $e', error: true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  List<dynamic> get candidates {
    final inList = items.map((e) => '${e['material_id']}').toSet();
    return widget.materials.where((m) =>
        m['audio_url'] != null && m['status'] == 'published' && !inList.contains('${m['id']}')).toList();
  }

  Future<void> importBaqara() async {
    if (!await confirm(context, 'استيراد التلاوات',
        'سيتم العثور على تلاوات سورة البقرة الموجودة وترتيبها في القائمة. متابعة؟')) return;
    setState(() => busy = true);
    try {
      final r = await api.call('/mushaf/playlist/import-baqara', method: 'POST');
      items = ((r['items'] ?? []) as List).map((e) => Map<String, dynamic>.from(e)).toList();
      await audit('استيراد تلاوة المصحف', '${items.length} جزء');
      if (mounted) snack(context, 'تم إدراج ${items.length} أجزاء في القائمة.');
      setState(() {});
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    for (final e in items) {
      final s = int.tryParse('${e['start_ayah']}'), en = int.tryParse('${e['end_ayah']}');
      if (s == null || en == null || s < 1 || en > 286 || s > en) {
        snack(context, 'نطاق آيات غير صحيح في «${e['title'] ?? ''}» (1–286).', error: true);
        return;
      }
      e['start_ayah'] = s;
      e['end_ayah'] = en;
    }
    setState(() => busy = true);
    try {
      await api.call('/mushaf/playlist', method: 'PUT', body: {
        'items': [for (final e in items) {
          'material_id': '${e['material_id']}',
          'start_ayah': e['start_ayah'],
          'end_ayah': e['end_ayah'],
        }],
      });
      await audit('تعديل قائمة تلاوة المصحف', '${items.length} جزء');
      if (mounted) snack(context, 'تم حفظ القائمة؛ سيجري تشغيل الأجزاء حسب ترتيب الآيات.');
      await load();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('قائمة تلاوة سورة البقرة',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: kNavy)),
      const SizedBox(height: 4),
      const Text('رتّب التسجيلات حسب الآيات، ثم احفظ القائمة لتشغيلها متصلة في الموقع.',
          style: TextStyle(fontSize: 14, color: Colors.black54)),
      sectionTitle('إضافة تسجيل'),
      Card(margin: EdgeInsets.zero, child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DropdownButtonFormField<String>(
        key: ValueKey('sel-$selectedId'),
        initialValue: selectedId,
        decoration: dec('إضافة تسجيل منشور'),
        items: [for (final m in candidates)
          DropdownMenuItem(value: '${m['id']}',
              child: Text('${m['title']}', overflow: TextOverflow.ellipsis))],
        onChanged: (v) {
          setState(() => selectedId = v);
          final m = candidates.where((e) => '${e['id']}' == v).firstOrNull;
          final match = RegExp(r'(\d{1,3})\s*[-–—]\s*(\d{1,3})')
              .firstMatch('${m?['title'] ?? ''} ${m?['description'] ?? ''}');
          if (match != null) { start.text = match.group(1)!; end.text = match.group(2)!; }
        },
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: TextField(controller: start, keyboardType: TextInputType.number, decoration: dec('من الآية'))),
        const SizedBox(width: 10),
        Expanded(child: TextField(controller: end, keyboardType: TextInputType.number, decoration: dec('إلى الآية'))),
        const SizedBox(width: 10),
        OutlinedButton(
          onPressed: () {
            final s = int.tryParse(start.text), e = int.tryParse(end.text);
            final m = candidates.where((x) => '${x['id']}' == selectedId).firstOrNull;
            if (m == null || s == null || e == null || s < 1 || e > 286 || s > e) {
              snack(context, 'اختر تسجيلاً وحدد نطاق آيات صحيحاً من 1 إلى 286.', error: true);
              return;
            }
            setState(() {
              items.add({'material_id': m['id'], 'title': m['title'], 'start_ayah': s, 'end_ayah': e});
              items.sort((a, b) => (a['start_ayah'] as num).compareTo(b['start_ayah'] as num));
              selectedId = null; start.clear(); end.clear();
            });
          },
          child: const Text('إضافة'),
        ),
      ]),
        ]),
      )),
      sectionTitle('القائمة الحالية', count: items.length),
      const Text('اسحب أي تسجيل لإعادة ترتيبه، ثم اضغط «حفظ القائمة».',
          style: TextStyle(fontSize: 14, color: Colors.black54)),
      const SizedBox(height: 8),
      if (items.isEmpty)
        emptyState(Icons.playlist_play, 'القائمة فارغة. أضف تسجيلاً من الأعلى أو استورد تلاوات سورة البقرة الموجودة.'),
      ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: items.length,
        onReorder: (oldI, newI) => setState(() {
          if (newI > oldI) newI--;
          items.insert(newI, items.removeAt(oldI));
        }),
        itemBuilder: (_, i) {
          final e = items[i];
          return Card(
            key: ValueKey('${e['material_id']}-$i'),
            margin: const EdgeInsets.symmetric(vertical: 4),
            child: ListTile(
              leading: const Icon(Icons.drag_handle),
              title: Text('${e['title'] ?? 'تلاوة سورة البقرة'}', maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('الآيات ${e['start_ayah']} – ${e['end_ayah']}'),
              trailing: IconButton(
                icon: const Icon(Icons.remove_circle_outline, color: Colors.red),
                tooltip: 'إزالة من القائمة',
                onPressed: () => setState(() => items.removeAt(i)),
              ),
            ),
          );
        },
      ),
      const SizedBox(height: 16),
      FilledButton.icon(onPressed: busy ? null : save,
          icon: const Icon(Icons.save), label: const Text('حفظ القائمة')),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: busy ? null : importBaqara,
        icon: const Icon(Icons.download),
        label: const Text('استيراد تلاوات سورة البقرة الموجودة'),
      ),
    ]);
  }
}

class LecturesPage extends StatefulWidget {
  const LecturesPage({super.key});
  @override
  State<LecturesPage> createState() => _LecturesPageState();
}

class _LecturesPageState extends State<LecturesPage> {
  List<dynamic> lectures = [];
  bool loading = true;
  dynamic editing;
  DateTime date = DateTime.now();
  String prayer = 'بعد صلاة المغرب';
  final title = TextEditingController();
  final mosque = TextEditingController();
  static const prayers = ['بعد صلاة الفجر', 'بعد صلاة الظهر', 'بعد صلاة العصر', 'بعد صلاة المغرب', 'بعد صلاة العشاء'];

  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    try {
      final r = await api.call('/lectures');
      lectures = r is List ? r : [];
      lectures.sort((a, b) => '${a['lecture_date']}'.compareTo('${b['lecture_date']}'));
    } catch (e) {
      if (mounted) snack(context, 'تعذر تحميل جدول المحاضرات: $e', error: true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void reset() {
    setState(() {
      editing = null; title.clear(); mosque.clear();
      date = DateTime.now(); prayer = 'بعد صلاة المغرب';
    });
  }

  Future<void> save() async {
    if (title.text.trim().isEmpty || mosque.text.trim().isEmpty) {
      snack(context, 'اسم المحاضرة والمسجد مطلوبان.', error: true);
      return;
    }
    final payload = {
      'lecture_date': '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
      'lecture_time': prayer,
      'title': title.text.trim(),
      'mosque': mosque.text.trim(),
    };
    try {
      await api.call(editing != null ? '/lectures/${editing['id']}' : '/lectures',
          method: editing != null ? 'PUT' : 'POST', body: payload);
      await audit(editing != null ? 'تعديل محاضرة' : 'إضافة محاضرة', title.text.trim());
      if (mounted) snack(context, editing != null ? 'تم تحديث المحاضرة.' : 'تمت إضافة المحاضرة.');
      reset();
      await load();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(margin: EdgeInsets.zero, child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(editing != null ? 'تعديل المحاضرة' : 'إضافة محاضرة جديدة',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: kNavy)),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('التاريخ'),
            subtitle: Text(fmtDate(date.toIso8601String())),
            trailing: const Icon(Icons.calendar_month),
            onTap: () async {
              final d = await showDatePicker(context: context, initialDate: date,
                  firstDate: DateTime(2000), lastDate: DateTime(2100));
              if (d != null) setState(() => date = d);
            },
          ),
          DropdownButtonFormField<String>(
            key: ValueKey('prayer-$prayer'),
            initialValue: prayer,
            decoration: dec('وقت الصلاة'),
            items: [for (final p in prayers) DropdownMenuItem(value: p, child: Text(p))],
            onChanged: (v) => setState(() => prayer = v ?? prayer),
          ),
          const SizedBox(height: 10),
          TextField(controller: title, maxLength: 300, decoration: dec('اسم المحاضرة *')),
          const SizedBox(height: 10),
          TextField(controller: mosque, maxLength: 300, decoration: dec('المسجد *')),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: FilledButton.icon(onPressed: save,
                icon: Icon(editing != null ? Icons.save : Icons.add),
                label: Text(editing != null ? 'حفظ التعديلات' : 'إضافة المحاضرة'))),
            if (editing != null) ...[
              const SizedBox(width: 10),
              OutlinedButton(onPressed: reset, child: const Text('إلغاء')),
            ],
          ]),
        ]),
      )),
      sectionTitle('جدول المحاضرات', count: lectures.length),
      if (lectures.isEmpty)
        emptyState(Icons.event_busy, 'لا توجد محاضرات مضافة بعد. أضف أول محاضرة من النموذج أعلاه.'),
      for (final l in lectures)
        Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: ListTile(
            leading: const CircleAvatar(
              backgroundColor: kCream,
              child: Icon(Icons.event, color: kGold),
            ),
            title: Text('${l['title']}',
                style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy)),
            subtitle: Text('${fmtDate(l['lecture_date'])} · ${l['lecture_time']} · ${l['mosque']}'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(icon: const Icon(Icons.edit), tooltip: 'تعديل', onPressed: () => setState(() {
                editing = l;
                date = DateTime.tryParse('${l['lecture_date']}'.replaceFirst(' ', 'T')) ?? DateTime.now();
                prayer = prayers.contains(l['lecture_time']) ? l['lecture_time'] : 'بعد صلاة المغرب';
                title.text = '${l['title']}';
                mosque.text = '${l['mosque']}';
              })),
              IconButton(icon: const Icon(Icons.delete), tooltip: 'حذف', onPressed: () async {
                if (!await confirm(context, 'حذف المحاضرة', 'هل تريد حذف «${l['title']}»؟', ok: 'حذف')) return;
                try {
                  await api.call('/lectures/${l['id']}', method: 'DELETE');
                  await audit('حذف محاضرة', '${l['title']}');
                  await load();
                } catch (e) {
                  if (mounted) snack(context, '$e', error: true);
                }
              }),
            ]),
          ),
        ),
    ]);
  }
}

class QuestionsPage extends StatefulWidget {
  const QuestionsPage({super.key});
  @override
  State<QuestionsPage> createState() => _QuestionsPageState();
}

class _QuestionsPageState extends State<QuestionsPage> {
  List<dynamic> pending = [], answered = [];
  bool loading = true;
  static const cats = ['عام', 'العقيدة', 'العبادات', 'الأسرة', 'المعاملات', 'الآداب والسلوك', 'أخرى'];

  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    try {
      final r = await Future.wait([
        api.call('/questions/sheikh/pending'),
        api.call('/questions/sheikh/answered'),
      ]);
      pending = (r[0] is List ? r[0] : []) as List<dynamic>;
      answered = (r[1] is List ? r[1] : []) as List<dynamic>;
    } catch (e) {
      if (mounted) snack(context, 'تعذر تحميل الأسئلة: $e', error: true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget item(dynamic q, bool isAnswered) {
    final answerCtrl = TextEditingController(text: '${q['answer_text'] ?? ''}');
    String category = cats.contains(q['category']) ? q['category'] : 'عام';
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: StatefulBuilder(builder: (c, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const CircleAvatar(
                radius: 16, backgroundColor: kCream,
                child: Icon(Icons.person, color: kGold, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text('${q['asker_name'] ?? 'بدون اسم'}',
                  style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy))),
              Chip(label: Text('${q['category'] ?? 'عام'}', style: const TextStyle(color: kNavy)),
                  visualDensity: VisualDensity.compact),
            ]),
            const SizedBox(height: 10),
            Text('${q['question_text'] ?? ''}',
                style: const TextStyle(fontSize: 17, height: 1.6)),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: ValueKey('qcat-$category'),
              initialValue: category,
              decoration: dec('تصنيف السؤال'),
              items: [for (final x in cats) DropdownMenuItem(value: x, child: Text(x))],
              onChanged: (v) => setLocal(() => category = v ?? 'عام'),
            ),
            const SizedBox(height: 10),
            TextField(controller: answerCtrl, maxLines: 4, decoration: dec('الإجابة')),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              if ('${q['answer_audio_url'] ?? ''}'.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => showAudioPlayer(context, 'الإجابة الصوتية',
                      '${q['answer_audio_url']}'),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('تشغيل الإجابة الصوتية'),
                ),
              FilledButton(
                onPressed: () async {
                  if (answerCtrl.text.trim().isEmpty && '${q['answer_audio_url'] ?? ''}'.isEmpty) {
                    snack(context, 'اكتب الإجابة أولاً.', error: true);
                    return;
                  }
                  try {
                    await api.call('/questions/sheikh/${q['id']}/category',
                        method: 'PATCH', body: {'category': category});
                    await api.call(
                        '/questions/sheikh/${q['id']}/${isAnswered ? 'edit' : 'answer'}',
                        method: 'PATCH',
                        body: {'answer_text': answerCtrl.text, 'answer_audio_url': q['answer_audio_url']});
                    final qt = '${q['question_text'] ?? ''}';
                    await audit(isAnswered ? 'تعديل إجابة' : 'نشر إجابة',
                        qt.length > 40 ? qt.substring(0, 40) : qt);
                    if (mounted) snack(context, 'تم حفظ الإجابة.');
                    await load();
                  } catch (e) {
                    if (mounted) snack(context, '$e', error: true);
                  }
                },
                child: Text(isAnswered ? 'حفظ التعديل' : 'نشر الإجابة'),
              ),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Colors.red.shade800),
                onPressed: () async {
                  final ok = await confirm(context,
                      isAnswered ? 'حذف نهائي' : 'رفض / تجاهل',
                      'هل أنت متأكد؟', ok: isAnswered ? 'حذف' : 'رفض');
                  if (!ok) return;
                  try {
                    if (isAnswered) {
                      await api.call('/questions/sheikh/${q['id']}', method: 'DELETE');
                    } else {
                      await api.call('/questions/sheikh/${q['id']}/reject', method: 'PATCH');
                    }
                    await load();
                  } catch (e) {
                    if (mounted) snack(context, '$e', error: true);
                  }
                },
                child: Text(isAnswered ? 'حذف نهائي' : 'رفض / تجاهل'),
              ),
            ]),
          ],
        )),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    return DefaultTabController(
      length: 2,
      child: Column(children: [
        Container(
          color: Colors.white,
          child: TabBar(
            labelColor: kNavy, unselectedLabelColor: Colors.black54,
            indicatorColor: kGold, indicatorWeight: 3,
            labelStyle: const TextStyle(fontFamily: 'Tajawal', fontSize: 15, fontWeight: FontWeight.bold),
            tabs: [
          Tab(text: 'بانتظار الإجابة (${pending.length})'),
          Tab(text: 'تمت إجابتها (${answered.length})'),
            ],
          ),
        ),
        Expanded(child: TabBarView(children: [
          pending.isEmpty
              ? Center(child: emptyState(Icons.mark_email_read, 'لا أسئلة بانتظار الإجابة. كل شيء مُجاب عنه.'))
              : ListView(children: [for (final q in pending) item(q, false)]),
          answered.isEmpty
              ? Center(child: emptyState(Icons.question_answer, 'لا أسئلة مجاب عنها بعد.'))
              : ListView(children: [for (final q in answered) item(q, true)]),
        ])),
      ]),
    );
  }
}

class UsersPage extends StatefulWidget {
  final List<dynamic> users;
  final Future<void> Function() refresh;
  const UsersPage({super.key, required this.users, required this.refresh});
  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> {
  final name = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  String role = 'manager';
  static const roles = ['admin', 'site_admin', 'manager', 'app_developer', 'SHEIKH', 'viewer'];

  Future<void> create() async {
    final p = passwordPolicy(password.text);
    if (name.text.trim().isEmpty || username.text.trim().isEmpty || p != null) {
      snack(context, p ?? 'جميع الحقول مطلوبة لإنشاء مستخدم.', error: true);
      return;
    }
    if (widget.users.any((u) =>
        '${u['username']}'.toLowerCase() == username.text.trim().toLowerCase())) {
      snack(context, 'اسم المستخدم مستخدم مسبقاً.', error: true);
      return;
    }
    try {
      await api.call('/auth/users', method: 'POST', body: {
        'name': name.text.trim(),
        'username': username.text.trim().toLowerCase(),
        'password': password.text,
        'role': role == 'site_admin' ? 'admin' : role,
      });
      await audit('إنشاء مستخدم', username.text.trim());
      name.clear(); username.clear(); password.clear();
      if (mounted) snack(context, 'تم إنشاء المستخدم بنجاح.');
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> patch(dynamic u, Map<String, dynamic> body, String okMsg, String action) async {
    try {
      await api.call('/auth/users/${u['id']}', method: 'PATCH', body: body);
      await audit(action, '${u['username']}');
      if (mounted) snack(context, okMsg);
      await widget.refresh();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(margin: EdgeInsets.zero, child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('إضافة مستخدم جديد',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: kNavy)),
          const SizedBox(height: 10),
          TextField(controller: name, maxLength: 80, decoration: dec('الاسم *')),
          const SizedBox(height: 10),
          TextField(controller: username, maxLength: 40, decoration: dec('اسم المستخدم *')),
          const SizedBox(height: 10),
          TextField(controller: password, obscureText: true,
              decoration: dec('كلمة المرور *', hint: '8+ أحرف مع رقم وحرف كبير')),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('role-$role'),
            initialValue: role,
            decoration: dec('الدور'),
            items: [for (final r in roles)
              DropdownMenuItem(value: r, child: Text(roleLabels[r] ?? r))],
            onChanged: (v) => setState(() => role = v ?? 'manager'),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(onPressed: create, icon: const Icon(Icons.person_add),
              label: const Text('إنشاء المستخدم')),
        ]),
      )),
      sectionTitle('المستخدمون الحاليون', count: widget.users.length),
      if (widget.users.isEmpty)
        emptyState(Icons.people_outline, 'لا يوجد مستخدمون بعد.'),
      for (final u in widget.users)
        Card(
          margin: const EdgeInsets.symmetric(vertical: 4),
          child: ListTile(
            leading: const CircleAvatar(
              backgroundColor: kNavy,
              child: Icon(Icons.person, color: kGold),
            ),
            title: Text('${u['name']}',
                style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy)),
            subtitle: Text('${u['username']} · ${roleLabels[u['role']] ?? u['role']} · '
                '${u['status'] == 'inactive' ? 'معطّل' : 'نشط'}'),
            trailing: PopupMenuButton<String>(
              onSelected: (a) async {
                final isSelf = '${u['username']}' == session!.username;
                if (a == 'role') {
                  if (isSelf) { snack(context, 'لا يمكن تغيير دورك الحالي أثناء الجلسة.', error: true); return; }
                  final picked = await showDialog<String>(context: context, builder: (_) => SimpleDialog(
                        title: const Text('تغيير الدور'),
                        children: [for (final r in roles)
                          SimpleDialogOption(onPressed: () => Navigator.pop(context, r),
                              child: Text(roleLabels[r] ?? r))],
                      ));
                  if (picked != null) {
                    await patch(u, {'role': picked == 'site_admin' ? 'admin' : picked},
                        'تم تغيير الدور.', 'تعديل دور');
                  }
                } else if (a == 'status') {
                  if (isSelf) { snack(context, 'لا يمكنك تعطيل حسابك الحالي.', error: true); return; }
                  final next = u['status'] == 'inactive' ? 'active' : 'inactive';
                  if (await confirm(context, next == 'inactive' ? 'تعطيل المستخدم' : 'تفعيل المستخدم',
                      'تأكيد ${next == 'inactive' ? 'تعطيل' : 'تفعيل'} حساب «${u['name']}».')) {
                    await patch(u, {'status': next}, 'تم تحديث حالة المستخدم.', 'تغيير حالة مستخدم');
                  }
                } else if (a == 'reset') {
                  final ctrl = TextEditingController();
                  final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
                        title: Text('استعادة كلمة سر «${u['name']}»'),
                        content: TextField(controller: ctrl, obscureText: true,
                            decoration: dec('كلمة المرور الجديدة')),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
                          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('حفظ')),
                        ],
                      ));
                  if (ok == true) {
                    final p = passwordPolicy(ctrl.text);
                    if (p != null) { if (mounted) snack(context, p, error: true); return; }
                    await patch(u, {'password': ctrl.text}, 'تمت استعادة كلمة المرور.', 'استعادة كلمة سر');
                  }
                } else if (a == 'delete') {
                  if (isSelf) { snack(context, 'لا يمكنك حذف حسابك الحالي.', error: true); return; }
                  if (await confirm(context, 'حذف المستخدم',
                      'سيتم حذف حساب «${u['name']}» (${u['username']}). هل أنت متأكد؟', ok: 'حذف')) {
                    try {
                      await api.call('/auth/users/${u['id']}', method: 'DELETE');
                      await audit('حذف مستخدم', '${u['username']}');
                      if (mounted) snack(context, 'تم حذف المستخدم.');
                      await widget.refresh();
                    } catch (e) {
                      if (mounted) snack(context, '$e', error: true);
                    }
                  }
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'role', child: Text('تغيير الدور')),
                PopupMenuItem(value: 'status', child: Text('تعطيل / تفعيل')),
                PopupMenuItem(value: 'reset', child: Text('استعادة كلمة السر')),
                PopupMenuItem(value: 'delete', child: Text('حذف')),
              ],
            ),
          ),
        ),
    ]);
  }
}

class AuditPage extends StatefulWidget {
  const AuditPage({super.key});
  @override
  State<AuditPage> createState() => _AuditPageState();
}

class _AuditPageState extends State<AuditPage> {
  List<dynamic> logs = [];
  String q = '';
  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async {
    final raw = await storage.read(key: 'audit') ?? '[]';
    setState(() => logs = jsonDecode(raw) as List<dynamic>);
  }

  @override
  Widget build(BuildContext context) {
    final list = logs.where((l) =>
        q.isEmpty || '${l['user']} ${l['action']} ${l['entity']}'.contains(q)).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          TextField(decoration: dec('تصفية السجل', icon: Icons.search),
              onChanged: (v) => setState(() => q = v)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: kGold.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Row(children: [
              Icon(Icons.info_outline, color: kNavy),
              SizedBox(width: 8),
              Expanded(child: Text(
                'هذا السجل يوثق عملياتك من هذا التطبيق على هذا الجهاز فقط.',
                style: TextStyle(fontSize: 13, color: kNavy))),
            ]),
          ),
        ]),
      ),
      Expanded(
        child: list.isEmpty
            ? Center(child: emptyState(Icons.list_alt, 'لا عمليات مسجلة بعد على هذا الجهاز.'))
            : ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final l = list[i];
                  return Card(
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ListTile(
                      leading: const CircleAvatar(
                        backgroundColor: kCream,
                        child: Icon(Icons.list_alt, color: kGold),
                      ),
                      title: Text('${l['action']} — ${l['entity']}'),
                      subtitle: Text('${l['user']} · ${fmtDate(l['ts'])} · ${l['result']}'),
                    ),
                  );
                },
              ),
      ),
    ]);
  }
}

// قسم مطوّر تطبيق خُطبة: بلاغات المستخدمين (مع الصورة المرفقة)،
// وأسئلة التطبيق وتقييماته بمراجعة قبل النشر، وحالة الإصدار.
// يظهر فقط لمن لديه صلاحية app_releases.manage (المطوّر ومدير الموقع والنظام).
class DeveloperPage extends StatefulWidget {
  final Future<void> Function()? onSeen;
  const DeveloperPage({super.key, this.onSeen});
  @override
  State<DeveloperPage> createState() => _DeveloperPageState();
}

class _DeveloperPageState extends State<DeveloperPage> {
  bool loading = true;
  String? error;
  List<dynamic> feedback = [];
  List<dynamic> reviews = [];
  Map<String, dynamic> release = {};

  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    setState(() { loading = true; error = null; });
    try {
      final r = await Future.wait([
        api.call('/admin/app-feedback'),
        api.call('/admin/app-reviews'),
        api.call('/admin/app-release'),
      ]);
      feedback = (r[0]['items'] ?? []) as List<dynamic>;
      reviews = (r[1]['items'] ?? []) as List<dynamic>;
      release = Map<String, dynamic>.from(r[2] as Map);
      // الاطلاع هنا يُنقص شارة الجديد في النظرة العامة والتنقل.
      try {
        await api.call('/admin/notifications/seen', method: 'POST');
        await widget.onSeen?.call();
      } catch (_) {}
    } catch (e) {
      error = '$e';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> act(Future<dynamic> Function() fn, String ok) async {
    try {
      await fn();
      if (mounted) snack(context, ok);
      await load();
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> showImage(dynamic item) async {
    try {
      final bytes = await api.bytes('/admin/app-feedback/${item['id']}/image');
      if (!mounted) return;
      await showDialog(context: context, builder: (_) => AlertDialog(
        title: const Text('الصورة المرفقة مع البلاغ'),
        content: InteractiveViewer(child: Image.memory(bytes)),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('إغلاق'))],
      ));
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
  }

  Future<void> answerReview(dynamic item) async {
    final ctrl = TextEditingController(text: '${item['answer'] ?? ''}');
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('الرد على السؤال ونشره'),
      content: TextField(controller: ctrl, maxLines: 5, decoration: dec('إجابة المطوّر')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('نشر مع الإجابة')),
      ],
    ));
    if (ok == true) {
      await act(() => api.call('/admin/app-reviews/${item['id']}', method: 'PATCH',
          body: {'status': 'approved', 'answer': ctrl.text.trim()}), 'تم نشر المشاركة مع الإجابة.');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error != null) {
      return Center(child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.cloud_off, size: 56, color: kGold),
          const SizedBox(height: 12),
          Text(error!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: load,
              icon: const Icon(Icons.refresh), label: const Text('إعادة المحاولة')),
        ]),
      ));
    }
    const fbLabels = {'new': 'جديدة', 'read': 'مقروءة', 'resolved': 'تم حلها', 'archived': 'مؤرشفة'};
    const rvLabels = {'pending': 'بانتظار المراجعة', 'approved': 'منشورة', 'rejected': 'مرفوضة'};
    return RefreshIndicator(
      onRefresh: load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: kNavy,
            borderRadius: BorderRadius.circular(16),
            border: const Border(bottom: BorderSide(color: kGold, width: 3)),
          ),
          child: Row(children: [
            const CircleAvatar(
              radius: 26, backgroundColor: kGold,
              child: Icon(Icons.phone_android, color: kNavy, size: 28),
            ),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('تطبيق خُطبة — الإصدار ${release['version'] ?? '—'}',
                  style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(release['status'] == 'published'
                  ? 'منشور · ${release['downloads'] ?? 0} تحميل'
                  : 'غير منشور بعد — الرفع والنشر من صفحة إدارة الإصدارات في الموقع',
                  style: const TextStyle(color: kGold, fontSize: 14)),
            ])),
          ]),
        ),
        sectionTitle('بلاغات المستخدمين', count: feedback.length),
        if (feedback.isEmpty)
          emptyState(Icons.mark_email_read, 'لا توجد بلاغات. كل شيء على ما يرام.'),
        for (final item in feedback)
          Card(margin: const EdgeInsets.symmetric(vertical: 4), child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('${item['category'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy))),
                Chip(label: Text(fbLabels[item['status']] ?? '${item['status']}',
                    style: const TextStyle(color: kNavy, fontWeight: FontWeight.bold))),
              ]),
              Text('${item['message'] ?? ''}'),
              const SizedBox(height: 4),
              Text('${fmtDate(item['created_at'])}${item['has_image'] == 1 ? ' · مع صورة مرفقة' : ''}',
                  style: const TextStyle(color: Colors.grey)),
              Wrap(spacing: 8, children: [
                if (item['has_image'] == 1)
                  OutlinedButton.icon(onPressed: () => showImage(item),
                      icon: const Icon(Icons.image), label: const Text('الصورة')),
                if (item['status'] != 'read')
                  TextButton(onPressed: () => act(() => api.call(
                      '/admin/app-feedback/${item['id']}', method: 'PATCH', body: {'status': 'read'}),
                      'عُلّمت كمقروءة.'), child: const Text('مقروءة')),
                if (item['status'] != 'resolved')
                  TextButton(onPressed: () => act(() => api.call(
                      '/admin/app-feedback/${item['id']}', method: 'PATCH', body: {'status': 'resolved'}),
                      'عُلّمت كمحلولة.'), child: const Text('تم حلها')),
                TextButton(onPressed: () async {
                  if (await confirm(context, 'حذف البلاغ', 'سيُحذف البلاغ وصورته نهائياً.', ok: 'حذف')) {
                    await act(() => api.call('/admin/app-feedback/${item['id']}', method: 'DELETE'),
                        'حُذف البلاغ.');
                  }
                }, child: const Text('حذف')),
              ]),
            ]),
          )),
        sectionTitle('أسئلة التطبيق وتقييماته', count: reviews.length),
        if (reviews.isEmpty)
          emptyState(Icons.rate_review_outlined, 'لا توجد مشاركات بعد.'),
        for (final item in reviews)
          Card(margin: const EdgeInsets.symmetric(vertical: 4), child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(
                    item['kind'] == 'rating' ? 'تقييم ${item['rating'] ?? ''} من 5' : 'سؤال للمطوّر',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy))),
                Chip(label: Text(rvLabels[item['status']] ?? '${item['status']}',
                    style: const TextStyle(color: kNavy, fontWeight: FontWeight.bold))),
              ]),
              Text('${item['message'] ?? ''}'),
              if ('${item['answer'] ?? ''}'.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('إجابة المطوّر: ${item['answer']}'),
              ],
              Wrap(spacing: 8, children: [
                if (item['status'] != 'approved')
                  FilledButton(onPressed: () => answerReview(item), child: const Text('رد ونشر')),
                if (item['status'] == 'approved')
                  TextButton(onPressed: () => answerReview(item), child: const Text('تعديل الإجابة')),
                if (item['status'] != 'rejected')
                  TextButton(onPressed: () => act(() => api.call(
                      '/admin/app-reviews/${item['id']}', method: 'PATCH',
                      body: {'status': 'rejected', 'answer': '${item['answer'] ?? ''}'}),
                      'رُفضت المشاركة ولن تظهر.'), child: const Text('رفض')),
                TextButton(onPressed: () async {
                  if (await confirm(context, 'حذف المشاركة', 'ستُحذف نهائياً.', ok: 'حذف')) {
                    await act(() => api.call('/admin/app-reviews/${item['id']}', method: 'DELETE'),
                        'حُذفت المشاركة.');
                  }
                }, child: const Text('حذف')),
              ]),
            ]),
          )),
      ]),
    );
  }
}

class AccountPage extends StatefulWidget {
  final Future<void> Function() onLogout;
  const AccountPage({super.key, required this.onLogout});
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  File? picked;
  bool busy = false;
  bool? biometricOn;
  bool biometricSupported = false;
  bool biometricBusy = false;

  @override
  void initState() {
    super.initState();
    _loadBiometricState();
  }

  Future<void> _loadBiometricState() async {
    final record = await readBiometricRecord();
    final supported = await biometricAvailable();
    if (!mounted) return;
    setState(() {
      biometricOn = biometricEnabledFor(record, session!.username);
      biometricSupported = supported;
    });
  }

  Future<void> toggleBiometric(bool enable) async {
    if (biometricBusy) return;
    setState(() => biometricBusy = true);
    try {
      if (enable) {
        final verified = await authenticateBiometric(
            'أكّد بصمتك لتفعيل الدخول بها لحسابك');
        if (!mounted) return;
        if (!verified) {
          snack(context, 'لم يتم التفعيل. تأكد أن بصمتك مسجلة في إعدادات الهاتف.',
              error: true);
          return;
        }
        await enableBiometricForSession();
        if (mounted) {
          setState(() => biometricOn = true);
          snack(context, 'فُعّل الدخول بالبصمة لحسابك على هذا الجهاز.');
        }
      } else {
        await disableBiometric();
        if (mounted) {
          setState(() => biometricOn = false);
          snack(context, 'أُلغي الدخول بالبصمة. الدخول بكلمة المرور فقط الآن.');
        }
      }
    } finally {
      if (mounted) setState(() => biometricBusy = false);
    }
  }

  Future<void> pickAvatar() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = result?.files.single.path;
    if (path == null) return;
    final file = File(path);
    final size = await file.length();
    if (!mounted) return;
    if (size > 2 * 1024 * 1024) {
      snack(context, 'حجم الصورة أكبر من 2 ميغابايت. اختر صورة أصغر.', error: true);
      return;
    }
    setState(() => picked = file);
  }

  Future<void> saveAvatar() async {
    if (picked == null) return;
    setState(() => busy = true);
    try {
      await api.uploadAvatar(picked!);
      session!.hasAvatar = true;
      avatarVersion.value++;
      // حفظ الحالة محلياً حتى تظهر الصورة عند الفتح التالي دون انتظار الخادم.
      final raw = await storage.read(key: 'session');
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        j['hasAvatar'] = true;
        await storage.write(key: 'session', value: jsonEncode(j));
      }
      await syncBiometricRecord();
      if (mounted) {
        setState(() => picked = null);
        snack(context, 'تم حفظ صورة البروفايل.');
      }
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> removeAvatar() async {
    if (!await confirm(context, 'حذف صورة البروفايل',
        'ستُحذف صورتك الحالية وترجع الأيقونة الافتراضية.', ok: 'حذف')) return;
    setState(() => busy = true);
    try {
      await api.call('/auth/avatar', method: 'DELETE');
      session!.hasAvatar = false;
      avatarVersion.value++;
      final raw = await storage.read(key: 'session');
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        j['hasAvatar'] = false;
        await storage.write(key: 'session', value: jsonEncode(j));
      }
      await syncBiometricRecord();
      if (mounted) snack(context, 'حُذفت صورة البروفايل.');
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: kNavy,
          borderRadius: BorderRadius.circular(16),
          border: const Border(bottom: BorderSide(color: kGold, width: 3)),
        ),
        child: Column(children: [
          if (picked != null)
            CircleAvatar(radius: 36, backgroundColor: kGold,
                backgroundImage: FileImage(picked!))
          else
            const ProfileAvatar(radius: 36),
          const SizedBox(height: 12),
          Text(session!.name,
              style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('${session!.username} · ${roleLabels[session!.role] ?? session!.role}',
              style: const TextStyle(color: kGold, fontSize: 14)),
        ]),
      ),
      const SizedBox(height: 20),
      // الزر الأساسي الواحد: اختيار صورة، ثم حفظها بعد المعاينة.
      if (picked == null)
        FilledButton.icon(
          onPressed: busy ? null : pickAvatar,
          icon: const Icon(Icons.photo_camera),
          label: Text(session!.hasAvatar ? 'تغيير صورة البروفايل' : 'إضافة صورة بروفايل'),
        )
      else ...[
        FilledButton.icon(
          onPressed: busy ? null : saveAvatar,
          icon: busy
              ? const SizedBox(height: 20, width: 20,
                  child: CircularProgressIndicator(color: Colors.white))
              : const Icon(Icons.save),
          label: const Text('حفظ الصورة'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: busy ? null : () => setState(() => picked = null),
          icon: const Icon(Icons.close),
          label: const Text('إلغاء الاختيار'),
        ),
      ],
      if (session!.hasAvatar && picked == null) ...[
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: busy ? null : removeAvatar,
          icon: const Icon(Icons.delete_outline),
          label: const Text('حذف صورة البروفايل'),
        ),
      ],
      const SizedBox(height: 20),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Row(children: [
              Icon(Icons.fingerprint, color: kGold, size: 28),
              SizedBox(width: 10),
              Expanded(child: Text('الدخول بالبصمة',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: kNavy))),
            ]),
            const SizedBox(height: 10),
            const Text(kBiometricExplain,
                style: TextStyle(fontSize: 14, height: 1.6)),
            const SizedBox(height: 12),
            if (biometricOn == null)
              const Center(child: CircularProgressIndicator())
            else if (!biometricSupported && biometricOn != true)
              const Text(
                  'هذا الجهاز لا يدعم البصمة أو لا توجد بصمة مسجلة فيه. '
                  'سجّل بصمتك في إعدادات الهاتف أولاً، والدخول بكلمة المرور يعمل كالمعتاد.',
                  style: TextStyle(fontSize: 14, height: 1.6))
            else
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(biometricOn == true
                    ? 'مفعّلة لحسابك على هذا الجهاز'
                    : 'تفعيلها لحسابك على هذا الجهاز'),
                subtitle: const Text(
                    'تبقى مفعّلة بعد تسجيل الخروج، وتُلغى من هنا أو بتغيير كلمة المرور.'),
                value: biometricOn == true,
                activeThumbColor: kGold,
                onChanged: biometricBusy ? null : toggleBiometric,
              ),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: () => showDialog(context: context, builder: (_) => const ChangePasswordDialog()),
        icon: const Icon(Icons.lock),
        label: const Text('تغيير كلمة المرور'),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: widget.onLogout,
        icon: const Icon(Icons.logout, color: Colors.red),
        label: const Text('تسجيل الخروج'),
        style: OutlinedButton.styleFrom(foregroundColor: Colors.red.shade800),
      ),
      const SizedBox(height: 24),
      const Center(child: Text('إدارة موقع الشيخ محمد أحمد الهادي الكرار',
          style: TextStyle(color: Colors.grey, fontSize: 13))),
    ]);
  }
}
