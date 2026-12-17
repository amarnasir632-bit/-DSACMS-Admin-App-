package com.mohamedalahadi.dsacms_admin

import io.flutter.embedding.android.FlutterFragmentActivity

// FlutterFragmentActivity مطلوبة من local_auth لعرض نافذة البصمة/الوجه.
// تنبيه بناء: سير العمل يولّد بنية أندرويد بـ flutter create، فيجب حفظ هذا
// الملف في قائمة الحفظ قبل التوليد وإلا رجع FlutterActivity وانكسرت البصمة.
class MainActivity : FlutterFragmentActivity()
