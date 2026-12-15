import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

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
  Session(this.username, this.name, this.role, this.token, this.mustChangePassword,
      [this.permissions = const []]);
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

InputDecoration dec(String label, {String? hint}) => InputDecoration(
      labelText: label,
      hintText: hint,
      border: const OutlineInputBorder(),
      filled: true,
      fillColor: Colors.white,
    );

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'إدارة موقع الهادي',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        fontFamily: 'Tajawal',
        scaffoldBackgroundColor: kCream,
        colorScheme: ColorScheme.fromSeed(seedColor: kNavy, primary: kNavy, secondary: kGold),
        appBarTheme: const AppBarTheme(backgroundColor: kNavy, foregroundColor: Colors.white),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(backgroundColor: kNavy, foregroundColor: Colors.white),
        ),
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
  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    try {
      final raw = await storage.read(key: 'session');
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        if (j['token'] != null && '${j['token']}'.isNotEmpty) {
          session = Session('${j['username'] ?? ''}', '${j['name'] ?? j['username'] ?? ''}',
              '${j['role'] ?? ''}', '${j['token']}', false,
              [for (final x in (j['permissions'] as List? ?? [])) '$x']);
          api.token = session!.token;
          // تحديث الصلاحيات من الخادم عند كل فتح: تغيير الدور/المنح يسري فوراً.
          try {
            final me = await api.call('/auth/me');
            if (me is Map) {
              session = Session('${me['username'] ?? session!.username}',
                  '${me['name'] ?? session!.name}', '${me['role'] ?? session!.role}',
                  session!.token, false,
                  [for (final x in (me['permissions'] as List? ?? [])) '$x']);
              await storage.write(key: 'session', value: jsonEncode({
                'username': session!.username, 'name': session!.name,
                'role': session!.role, 'token': session!.token,
                'permissions': session!.permissions,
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
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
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
          [for (final x in (u['permissions'] as List? ?? [])) '$x']);
      api.token = session!.token;
      await storage.write(key: 'session', value: jsonEncode({
        'username': session!.username, 'name': session!.name,
        'role': session!.role, 'token': session!.token,
        'permissions': session!.permissions,
      }));
      await audit('تسجيل دخول', session!.username);
      if (session!.mustChangePassword && mounted) {
        await showDialog(context: context, builder: (_) => ChangePasswordDialog(current: pass.text));
      }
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
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.menu_book, size: 72, color: kNavy),
            const SizedBox(height: 8),
            const Text('إدارة موقع الشيخ محمد أحمد الهادي الكرار',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: kNavy)),
            const SizedBox(height: 24),
            TextField(controller: user, decoration: dec('اسم المستخدم أو البريد الإلكتروني')),
            const SizedBox(height: 12),
            TextField(
              controller: pass, obscureText: !show,
              decoration: dec('كلمة المرور').copyWith(
                suffixIcon: IconButton(
                  icon: Icon(show ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => show = !show),
                ),
              ),
              onSubmitted: (_) => login(),
            ),
            if (err != null) ...[
              const SizedBox(height: 12),
              Text(err!, style: const TextStyle(color: Colors.red)),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: busy ? null : login,
                child: busy
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white))
                    : const Text('تسجيل الدخول'),
              ),
            ),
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
      if (mounted) {
        snack(context, 'تم تغيير كلمة المرور بنجاح.');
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

  @override
  void initState() {
    super.initState();
    api.onUnauthorized = () {
      if (mounted && session != null) {
        snack(context, 'انتهت الجلسة. سجّل الدخول مجدداً.', error: true);
        logout();
      }
    };
    refresh();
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
    } catch (e) {
      error = '$e';
      if (e is ApiError && e.status == 401) await logout();
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> logout() async {
    if (session == null) { widget.onLogout(); return; }
    await audit('تسجيل خروج', session?.username ?? '');
    session = null;
    api.token = null;
    await storage.delete(key: 'session');
    widget.onLogout();
  }

  Widget page(String title) {
    switch (title) {
      case 'نظرة عامة':
        return Overview(materials: materials, categories: categories, users: users,
            isAdmin: session!.can('users.manage'), go: (t) {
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
        return DeveloperPage();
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
    return Scaffold(
      appBar: AppBar(
        title: Text(t[index].$1),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: refresh, tooltip: 'تحديث'),
          IconButton(icon: const Icon(Icons.logout), onPressed: logout, tooltip: 'تسجيل الخروج'),
        ],
      ),
      drawer: Drawer(
        child: ListView(children: [
          DrawerHeader(
            decoration: const BoxDecoration(color: kNavy),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.menu_book, color: kGold, size: 40),
              const SizedBox(height: 8),
              Text(session!.name, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              Text(roleLabels[session!.role] ?? session!.role,
                  style: const TextStyle(color: kGold)),
            ]),
          ),
          for (var i = 0; i < t.length; i++)
            ListTile(
              leading: Icon(t[i].$2, color: i == index ? kGold : kNavy),
              title: Text(t[i].$1),
              selected: i == index,
              onTap: () { setState(() => index = i); Navigator.pop(context); },
            ),
        ]),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(error!, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: refresh, child: const Text('إعادة المحاولة')),
                ]))
              : page(t[index].$1),
      bottomNavigationBar: NavigationBar(
        selectedIndex: index < 4 ? index : 3,
        onDestinationSelected: (i) => setState(() => index = i),
        destinations: [
          for (var i = 0; i < 4 && i < t.length; i++)
            NavigationDestination(icon: Icon(t[i].$2), label: t[i].$1),
        ],
      ),
    );
  }
}

class Overview extends StatelessWidget {
  final List<dynamic> materials, categories, users;
  final bool isAdmin;
  final void Function(String) go;
  const Overview({super.key, required this.materials, required this.categories,
      required this.users, required this.isAdmin, required this.go});

  @override
  Widget build(BuildContext context) {
    int count(bool Function(dynamic) f) => materials.where(f).length;
    final cards = <(String, int, IconData)>[
      ('إجمالي المواد', materials.length, Icons.library_books),
      ('منشورة', count((m) => m['status'] == 'published'), Icons.publish),
      ('مسودات', count((m) => m['status'] == 'draft'), Icons.edit_note),
      ('مؤرشفة', count((m) => m['status'] == 'archived'), Icons.archive),
      ('بملفات صوتية', count((m) => '${m['audio_url'] ?? ''}'.isNotEmpty), Icons.audiotrack),
      ('التصنيفات', categories.length, Icons.folder),
      if (isAdmin) ('المستخدمون', users.length, Icons.people),
    ];
    final recent = [...materials]
      ..sort((a, b) => '${b['published_at'] ?? b['created_at'] ?? ''}'
          .compareTo('${a['published_at'] ?? a['created_at'] ?? ''}'));
    final recent5 = recent.take(5).toList();
    return ListView(padding: const EdgeInsets.all(16), children: [
      GridView.count(
        crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.5,
        children: [
          for (final c in cards)
            Card(
              color: Colors.white,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(c.$3, color: kGold, size: 28),
                Text('${c.$2}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: kNavy)),
                Text(c.$1),
              ]),
            ),
        ],
      ),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (session!.can('content.write'))
          FilledButton.icon(onPressed: () => go('إضافة مادة'), icon: const Icon(Icons.add), label: const Text('إضافة مادة')),
        if (session!.can('content.write') || session!.can('content.publish'))
          OutlinedButton.icon(onPressed: () => go('المحتوى'), icon: const Icon(Icons.search), label: const Text('إدارة المحتوى')),
        if (session!.can('categories.write'))
          OutlinedButton.icon(onPressed: () => go('التصنيفات'), icon: const Icon(Icons.folder), label: const Text('التصنيفات')),
        if (session!.can('questions.answer') || session!.can('questions.moderate'))
          FilledButton.icon(onPressed: () => go('الأسئلة'), icon: const Icon(Icons.question_answer), label: const Text('أسئلة الشيخ')),
        if (session!.isDeveloper)
          FilledButton.icon(onPressed: () => go('تطبيق خُطبة'), icon: const Icon(Icons.phone_android), label: const Text('بلاغات التطبيق وأسئلته')),
      ]),
      const SizedBox(height: 20),
      const Text('أحدث المواد', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kNavy)),
      for (final m in recent5)
        ListTile(
          leading: const Icon(Icons.audiotrack, color: kGold),
          title: Text('${m['title'] ?? 'بدون عنوان'}', maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${m['category_name'] ?? ''} · ${fmtDate(m['published_at'] ?? m['created_at'])}'),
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
          decoration: dec('بحث بالعنوان أو المؤلف أو التصنيف').copyWith(prefixIcon: const Icon(Icons.search)),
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
                label: Text(label),
                selected: statusFilter == value,
                onSelected: (_) => setState(() => statusFilter = value),
              ),
            ),
          Text('${list.length} مادة'),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: list.isEmpty
            ? const Center(child: Text('لا توجد مواد مطابقة.'))
            : ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final m = list[i];
                  return Card(
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    color: Colors.white,
                    child: ListTile(
                      title: Text('${m['title'] ?? 'بدون عنوان'}'),
                      subtitle: Text('${m['category_name'] ?? '—'} · ${statusLabel('${m['status']}')} · '
                          '${fmtDuration(m['duration_seconds'] ?? m['duration'])} · ${fmtDate(m['published_at'] ?? m['created_at'])}'),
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
                          const PopupMenuItem(value: 'edit', child: Text('تعديل')),
                          PopupMenuItem(value: 'status',
                              child: Text(m['status'] == 'published' ? 'أرشفة' : 'نشر')),
                          const PopupMenuItem(value: 'delete', child: Text('حذف')),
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
  const MaterialEditor({super.key, required this.categories, required this.refresh,
      this.existing, required this.done});
  @override
  State<MaterialEditor> createState() => _MaterialEditorState();
}

class _MaterialEditorState extends State<MaterialEditor> {
  int step = 0;
  bool busy = false;
  double? uploadProgress;
  String? uploadMsg;
  String? storageKey;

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
  }

  String driveFix(String v) {
    final m = RegExp(r'drive\.google\.com/file/d/([^/]+)').firstMatch(v);
    if (m != null) return 'https://drive.usercontent.google.com/download?id=${m.group(1)}&export=download';
    return v;
  }

  Future<void> pickAndUpload(bool isPdf) async {
    final picked = await FilePicker.platform.pickFiles(
      type: isPdf ? FileType.custom : FileType.audio,
      allowedExtensions: isPdf ? ['pdf'] : null,
    );
    if (picked == null || picked.files.isEmpty || picked.files.single.path == null) return;
    final f = File(picked.files.single.path!);
    final name = picked.files.single.name;
    final size = await f.length();
    if (size > 500 * 1024 * 1024) {
      if (mounted) snack(context, 'الحد الأقصى لحجم الملف 500 ميغابايت.', error: true);
      return;
    }
    final ext = name.split('.').last.toLowerCase();
    const audioTypes = {'mp3': 'audio/mpeg', 'wav': 'audio/wav', 'ogg': 'audio/ogg',
      'oga': 'audio/ogg', 'm4a': 'audio/mp4', 'aac': 'audio/aac', 'flac': 'audio/flac',
      'opus': 'audio/opus', 'wma': 'audio/x-ms-wma'};
    final contentType = isPdf ? 'application/pdf' : (audioTypes[ext] ?? 'audio/mpeg');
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
        uploadMsg = usedArchive
            ? 'تعذر R2؛ حُفظ الملف في أرشيف الإنترنت وأُدرج رابطه الاحتياطي.'
            : 'تم حفظ الملف في Cloudflare R2 وإدراج رابطه تلقائياً.';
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
        TextField(controller: audioUrl, decoration: dec('رابط الملف الصوتي', hint: 'https://media.mohamedalahadi.com/...mp3')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: busy ? null : () => pickAndUpload(false),
          icon: const Icon(Icons.upload_file),
          label: const Text('اختيار ملف صوتي ورفعه إلى R2 (حتى 500MB)'),
        ),
        const SizedBox(height: 12),
        TextField(controller: duration, keyboardType: TextInputType.number,
            decoration: dec('المدة بالثواني')),
        const SizedBox(height: 12),
        TextField(controller: pdfUrl, decoration: dec('رابط PDF', hint: 'https://media.mohamedalahadi.com/...pdf')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: busy ? null : () => pickAndUpload(true),
          icon: const Icon(Icons.picture_as_pdf),
          label: const Text('اختيار PDF ورفعه إلى R2'),
        ),
        if (uploadProgress != null) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: uploadProgress, color: kGold),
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
          if (step < 2)
            FilledButton(onPressed: () => setState(() => step++), child: const Text('التالي'))
          else
            FilledButton(onPressed: busy ? null : save,
                child: Text(widget.existing != null ? 'حفظ التعديلات' : 'حفظ المادة')),
          const SizedBox(width: 10),
          if (step > 0)
            OutlinedButton(onPressed: () => setState(() => step--), child: const Text('السابق')),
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
        child: Row(children: [
          Expanded(child: TextField(controller: name, maxLength: 50,
              decoration: dec('اسم التصنيف الجديد'))),
          const SizedBox(width: 8),
          FilledButton(onPressed: add, child: const Text('إضافة')),
        ]),
      ),
      Expanded(child: ListView.builder(
        itemCount: widget.categories.length,
        itemBuilder: (_, i) {
          final c = widget.categories[i];
          final n = countOf(c);
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            color: Colors.white,
            child: ListTile(
              leading: const Icon(Icons.folder, color: kGold),
              title: Text('${c['name']}'),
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
    return ListView(padding: const EdgeInsets.all(12), children: [
      const Text('قائمة تلاوة سورة البقرة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kNavy)),
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: busy ? null : importBaqara,
        icon: const Icon(Icons.download),
        label: const Text('استيراد تلاوات سورة البقرة الموجودة'),
      ),
      const SizedBox(height: 16),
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
          child: const Text('إضافة للقائمة'),
        ),
      ]),
      const SizedBox(height: 16),
      Text('${items.length} تسجيلاً — اسحب لإعادة الترتيب، ثم احفظ'),
      const SizedBox(height: 8),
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
            color: Colors.white,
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
      FilledButton(onPressed: busy ? null : save, child: const Text('حفظ القائمة')),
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
    return ListView(padding: const EdgeInsets.all(12), children: [
      Card(color: Colors.white, child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
            FilledButton(onPressed: save,
                child: Text(editing != null ? 'حفظ التعديلات' : 'إضافة المحاضرة')),
            if (editing != null) ...[
              const SizedBox(width: 10),
              OutlinedButton(onPressed: reset, child: const Text('إلغاء التعديل')),
            ],
          ]),
        ]),
      )),
      const SizedBox(height: 12),
      if (lectures.isEmpty) const Center(child: Text('لا توجد محاضرات مضافة.')),
      for (final l in lectures)
        Card(
          color: Colors.white,
          child: ListTile(
            leading: const Icon(Icons.event, color: kGold),
            title: Text('${l['title']}'),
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
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: StatefulBuilder(builder: (c, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${q['asker_name'] ?? 'بدون اسم'} · ${q['category'] ?? 'عام'}',
                style: const TextStyle(color: kGold, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text('${q['question_text'] ?? ''}', style: const TextStyle(fontSize: 16)),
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
              OutlinedButton(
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
        TabBar(labelColor: kNavy, indicatorColor: kGold, tabs: [
          Tab(text: 'بانتظار الإجابة (${pending.length})'),
          Tab(text: 'تمت إجابتها (${answered.length})'),
        ]),
        Expanded(child: TabBarView(children: [
          pending.isEmpty
              ? const Center(child: Text('لا أسئلة بانتظار الإجابة.'))
              : ListView(children: [for (final q in pending) item(q, false)]),
          answered.isEmpty
              ? const Center(child: Text('لا أسئلة مجاب عنها بعد.'))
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
    return ListView(padding: const EdgeInsets.all(12), children: [
      Card(color: Colors.white, child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('إضافة مستخدم', style: TextStyle(fontWeight: FontWeight.bold, color: kNavy)),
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
          FilledButton(onPressed: create, child: const Text('إنشاء المستخدم')),
        ]),
      )),
      const SizedBox(height: 12),
      for (final u in widget.users)
        Card(
          color: Colors.white,
          child: ListTile(
            leading: const Icon(Icons.person, color: kGold),
            title: Text('${u['name']}'),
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
          TextField(decoration: dec('تصفية السجل').copyWith(prefixIcon: const Icon(Icons.search)),
              onChanged: (v) => setState(() => q = v)),
          const SizedBox(height: 8),
          const Text('ملاحظة: سجل اللوحة الأصلي محفوظ في متصفح كل مدير فقط ولا يوجد له API؛ '
              'هذا السجل يوثق عملياتك من هذا التطبيق على هذا الجهاز.',
              style: TextStyle(fontSize: 12, color: Colors.grey)),
        ]),
      ),
      Expanded(
        child: list.isEmpty
            ? const Center(child: Text('لا عمليات مسجلة بعد.'))
            : ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final l = list[i];
                  return ListTile(
                    leading: const Icon(Icons.list_alt, color: kGold),
                    title: Text('${l['action']} — ${l['entity']}'),
                    subtitle: Text('${l['user']} · ${fmtDate(l['ts'])} · ${l['result']}'),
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
  const DeveloperPage({super.key});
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
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(error!, textAlign: TextAlign.center),
        const SizedBox(height: 12),
        FilledButton(onPressed: load, child: const Text('إعادة المحاولة')),
      ]));
    }
    const fbLabels = {'new': 'جديدة', 'read': 'مقروءة', 'resolved': 'تم حلها', 'archived': 'مؤرشفة'};
    const rvLabels = {'pending': 'بانتظار المراجعة', 'approved': 'منشورة', 'rejected': 'مرفوضة'};
    return RefreshIndicator(
      onRefresh: load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        Card(color: Colors.white, child: ListTile(
          leading: const Icon(Icons.phone_android, color: kGold),
          title: Text('إصدار التطبيق: ${release['version'] ?? '—'}'),
          subtitle: Text(release['status'] == 'published'
              ? 'منشور · ${release['downloads'] ?? 0} تحميل'
              : 'غير منشور بعد — الرفع والنشر من صفحة إدارة الإصدارات في الموقع'),
        )),
        const SizedBox(height: 16),
        Text('بلاغات المستخدمين (${feedback.length})',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kNavy)),
        if (feedback.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('لا توجد بلاغات.')),
        for (final item in feedback)
          Card(color: Colors.white, child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('${item['category'] ?? ''}',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy))),
                Chip(label: Text(fbLabels[item['status']] ?? '${item['status']}')),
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
        const SizedBox(height: 16),
        Text('أسئلة التطبيق وتقييماته (${reviews.length})',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kNavy)),
        if (reviews.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('لا توجد مشاركات.')),
        for (final item in reviews)
          Card(color: Colors.white, child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(
                    item['kind'] == 'rating' ? 'تقييم ${item['rating'] ?? ''} من 5' : 'سؤال للمطوّر',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: kNavy))),
                Chip(label: Text(rvLabels[item['status']] ?? '${item['status']}')),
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

class AccountPage extends StatelessWidget {
  final Future<void> Function() onLogout;
  const AccountPage({super.key, required this.onLogout});
  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(color: Colors.white, child: ListTile(
        leading: const Icon(Icons.account_circle, size: 40, color: kGold),
        title: Text(session!.name),
        subtitle: Text('${session!.username} · ${roleLabels[session!.role] ?? session!.role}'),
      )),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: () => showDialog(context: context, builder: (_) => const ChangePasswordDialog()),
        icon: const Icon(Icons.lock),
        label: const Text('تغيير كلمة المرور'),
      ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: onLogout,
        icon: const Icon(Icons.logout),
        label: const Text('تسجيل الخروج'),
      ),
    ]);
  }
}
