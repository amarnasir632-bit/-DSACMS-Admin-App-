// اختبار دخان لشاشة تسجيل الدخول (بدل قالب العداد الافتراضي المكسور).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsacms_admin/main.dart';

void main() {
  audioHelpersTest();
  notificationBadgeTest();
  appUpdateTest();
  biometricTest();
  testWidgets('شاشة الدخول تظهر الحقول وزر تسجيل الدخول', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: LoginPage(onDone: () {}),
      ),
    ));

    expect(find.text('تسجيل الدخول'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));

    // الضغط دون إدخال يعرض رسالة خطأ واضحة بدل الصمت
    await tester.tap(find.text('تسجيل الدخول'));
    await tester.pump();
    expect(find.text('أدخل اسم المستخدم وكلمة المرور.'), findsOneWidget);
  });
}

void audioHelpersTest() {
  test('عنوان المادة من اسم الملف المُشارك', () {
    expect(
        titleFromFilename('PTT-20261216-WA0001.opus'), 'PTT 20261216 WA0001');
    expect(titleFromFilename('/cache/خطبة_الجمعة.mp3'), 'خطبة الجمعة');
    expect(titleFromFilename('.opus'), 'تسجيل صوتي');
    expect(isAudioPath('a/b/rec.m4a'), isTrue);
    expect(isAudioPath('a/b/doc.pdf'), isFalse);
    expect(isAudioPath('noext'), isFalse);
  });
}

void notificationBadgeTest() {
  test('شارة إشعارات المطوّر تجمع الجديد فقط', () {
    expect(
        developerBadge(
            {'feedback_unseen': 2, 'reviews_unseen': 1, 'alerts_unread': 3}),
        6);
    expect(developerBadge({}), 0);
    expect(developerBadge({'feedback_unseen': 'x'}), 0);
  });
}

void appUpdateTest() {
  test('مقارنة الإصدارات ورقم البناء', () {
    expect(compareVersions('1.0.3', '1.0.2'), greaterThan(0));
    expect(compareVersions('1.0.2', '1.0.2'), 0);
    expect(compareVersions('1.0', '1.0.0'), 0);
    expect(compareVersions('2.0.0', '1.9.9'), greaterThan(0));
    // رقم بناء أحدث يكفي ولو تساوى رقم الإصدار الظاهر.
    expect(
        isNewerRelease(
            currentVersion: '1.0.2',
            currentCode: 215,
            latestVersion: '1.0.2',
            latestCode: 216),
        isTrue);
    expect(
        isNewerRelease(
            currentVersion: '1.0.2',
            currentCode: 215,
            latestVersion: '1.0.2',
            latestCode: 215),
        isFalse);
    expect(
        isNewerRelease(
            currentVersion: '1.0.3',
            currentCode: 216,
            latestVersion: '1.0.2',
            latestCode: 215),
        isFalse);
  });

  test('لاحقاً يؤجل 24 ساعة فقط وإصدار أحدث يظهر فوراً', () {
    final now = DateTime(2026, 12, 17, 6);
    expect(
        shouldRemindUpdate(
            latestVersion: '1.0.3',
            dismissedVersion: '1.0.3',
            dismissedAt: now.subtract(const Duration(hours: 2)),
            now: now),
        isFalse);
    expect(
        shouldRemindUpdate(
            latestVersion: '1.0.3',
            dismissedVersion: '1.0.3',
            dismissedAt: now.subtract(const Duration(hours: 25)),
            now: now),
        isTrue);
    expect(
        shouldRemindUpdate(
            latestVersion: '1.0.4',
            dismissedVersion: '1.0.3',
            dismissedAt: now,
            now: now),
        isTrue);
    expect(shouldRemindUpdate(latestVersion: '1.0.3', now: now), isTrue);
  });

  test('الجديد في الإصدار مرة واحدة وللإصدار المثبّت فقط', () {
    expect(
        shouldShowWhatsNew(
            currentVersion: '1.0.3',
            latestVersion: '1.0.3',
            lastSeenVersion: '1.0.2',
            hasWhatsNew: true),
        isTrue);
    expect(
        shouldShowWhatsNew(
            currentVersion: '1.0.3',
            latestVersion: '1.0.3',
            lastSeenVersion: '1.0.3',
            hasWhatsNew: true),
        isFalse);
    // جديد إصدار لم يُثبّت بعد لا يُعرض كأنه جديد المثبّت.
    expect(
        shouldShowWhatsNew(
            currentVersion: '1.0.2',
            latestVersion: '1.0.3',
            lastSeenVersion: null,
            hasWhatsNew: true),
        isFalse);
    expect(
        shouldShowWhatsNew(
            currentVersion: '1.0.3',
            latestVersion: '1.0.3',
            lastSeenVersion: null,
            hasWhatsNew: false),
        isFalse);
  });
}

void biometricTest() {
  test('سجل البصمة: جلسة فقط بلا كلمة سر، ومربوط بالحساب', () {
    final record = biometricRecordJson(Session(
        'ammar', 'عمار', 'admin', 'tok123', false, ['users.manage'], true));
    expect(record['username'], 'ammar');
    expect(record['token'], 'tok123');
    // لا كلمة سر ولا بصمة في السجل إطلاقاً.
    expect(record.containsKey('password'), isFalse);
    expect(
        record.keys.any((k) => k.contains('finger') || k.contains('biometric')),
        isFalse);

    final parsed = parseBiometricRecord(
        '{"username":"ammar","token":"tok123","role":"admin"}');
    expect(biometricEnabledFor(parsed, 'ammar'), isTrue);
    // حساب آخر على نفس الجهاز لا يفتح بسجل غيره.
    expect(biometricEnabledFor(parsed, 'sheikh'), isFalse);
    expect(biometricEnabledFor(null, 'ammar'), isFalse);

    // سجلات تالفة أو ناقصة تُعامل كأن البصمة غير مفعّلة.
    expect(parseBiometricRecord(null), isNull);
    expect(parseBiometricRecord(''), isNull);
    expect(parseBiometricRecord('ليس json'), isNull);
    expect(parseBiometricRecord('{"username":"ammar"}'), isNull);
    expect(parseBiometricRecord('{"token":"x"}'), isNull);
  });
}
