import 'dart:convert';

/// Reusable quick-add task suggestion template.
///
/// Templates NEVER create tasks automatically; they only pre-fill the task
/// creation form when the user explicitly selects one.
class TodoTemplateItem {
  const TodoTemplateItem({
    required this.id,
    required this.categoryKey,
    required this.titleAr,
    required this.titleTr,
    this.descriptionAr,
    this.descriptionTr,
    this.defaultPriority = 'medium',
    this.isCustom = false,
  });

  final String id;
  final String categoryKey;
  final String titleAr;
  final String titleTr;
  final String? descriptionAr;
  final String? descriptionTr;
  final String defaultPriority;
  final bool isCustom;

  String localizedTitle(bool isTurkish) => isTurkish ? titleTr : titleAr;

  String? localizedDescription(bool isTurkish) =>
      isTurkish ? descriptionTr : descriptionAr;

  Map<String, dynamic> toJson() => {
    'id': id,
    'categoryKey': categoryKey,
    'titleAr': titleAr,
    'titleTr': titleTr,
    'descriptionAr': descriptionAr,
    'descriptionTr': descriptionTr,
    'defaultPriority': defaultPriority,
    'isCustom': isCustom,
  };

  factory TodoTemplateItem.fromJson(Map<String, dynamic> json) {
    return TodoTemplateItem(
      id: (json['id'] ?? '').toString(),
      categoryKey: (json['categoryKey'] ?? 'other').toString(),
      titleAr: (json['titleAr'] ?? json['title'] ?? '').toString(),
      titleTr: (json['titleTr'] ?? json['title'] ?? '').toString(),
      descriptionAr: json['descriptionAr']?.toString(),
      descriptionTr: json['descriptionTr']?.toString(),
      defaultPriority: (json['defaultPriority'] ?? 'medium').toString(),
      isCustom: json['isCustom'] == true,
    );
  }

  static List<TodoTemplateItem> decodeCustomList(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (m) => TodoTemplateItem.fromJson(
              m.map((k, v) => MapEntry(k.toString(), v)),
            ),
          )
          .where(
            (t) =>
                t.id.isNotEmpty &&
                (t.titleAr.isNotEmpty || t.titleTr.isNotEmpty),
          )
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static String encodeCustomList(List<TodoTemplateItem> items) =>
      jsonEncode(items.map((e) => e.toJson()).toList());
}

class TodoBuiltInTemplates {
  TodoBuiltInTemplates._();

  static const List<TodoTemplateItem> all = [
    // Programming — برمجة
    TodoTemplateItem(
      id: 'prog_project',
      categoryKey: 'programming',
      titleAr: 'العمل على مشروع شخصي',
      titleTr: 'Kişisel proje üzerinde çalış',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'prog_bug',
      categoryKey: 'programming',
      titleAr: 'إصلاح خطأ برمجي',
      titleTr: 'Bir yazılım hatasını düzelt',
      defaultPriority: 'high',
    ),
    TodoTemplateItem(
      id: 'prog_review',
      categoryKey: 'programming',
      titleAr: 'مراجعة الكود',
      titleTr: 'Kod incelemesi yap',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'prog_learn',
      categoryKey: 'programming',
      titleAr: 'تعلم تقنية جديدة',
      titleTr: 'Yeni bir teknoloji öğren',
      defaultPriority: 'low',
    ),
    TodoTemplateItem(
      id: 'prog_finish',
      categoryKey: 'programming',
      titleAr: 'إنهاء مهمة تطوير',
      titleTr: 'Geliştirme görevini tamamla',
      defaultPriority: 'high',
    ),

    // Study — دراسة
    TodoTemplateItem(
      id: 'study_lesson',
      categoryKey: 'study',
      titleAr: 'دراسة درس اليوم',
      titleTr: 'Bugünkü dersi çalış',
      defaultPriority: 'high',
    ),
    TodoTemplateItem(
      id: 'study_review',
      categoryKey: 'study',
      titleAr: 'مراجعة المادة السابقة',
      titleTr: 'Önceki konuyu tekrar et',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'study_exercises',
      categoryKey: 'study',
      titleAr: 'حل التمارين',
      titleTr: 'Alıştırmaları çöz',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'study_exam',
      categoryKey: 'study',
      titleAr: 'التحضير للامتحان',
      titleTr: 'Sınava hazırlan',
      defaultPriority: 'high',
    ),
    TodoTemplateItem(
      id: 'study_video',
      categoryKey: 'study',
      titleAr: 'مشاهدة درس تعليمي',
      titleTr: 'Eğitim videosu izle',
      defaultPriority: 'low',
    ),

    // Cleaning — تنظيف
    TodoTemplateItem(
      id: 'clean_room',
      categoryKey: 'cleaning',
      titleAr: 'تنظيف الغرفة',
      titleTr: 'Odayı temizle',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'clean_desk',
      categoryKey: 'cleaning',
      titleAr: 'ترتيب المكتب',
      titleTr: 'Masayı düzenle',
      defaultPriority: 'low',
    ),
    TodoTemplateItem(
      id: 'clean_kitchen',
      categoryKey: 'cleaning',
      titleAr: 'تنظيف المطبخ',
      titleTr: 'Mutfağı temizle',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'clean_belongings',
      categoryKey: 'cleaning',
      titleAr: 'ترتيب الأغراض الشخصية',
      titleTr: 'Kişisel eşyaları düzenle',
      defaultPriority: 'low',
    ),

    // Exercise — رياضة
    TodoTemplateItem(
      id: 'ex_walk',
      categoryKey: 'exercise',
      titleAr: 'الخروج للمشي',
      titleTr: 'Yürüyüşe çık',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'ex_workout',
      categoryKey: 'exercise',
      titleAr: 'إكمال تمرين اليوم',
      titleTr: 'Bugünkü antrenmanı tamamla',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'ex_stretch',
      categoryKey: 'exercise',
      titleAr: 'تمارين إطالة لمدة 15 دقيقة',
      titleTr: '15 dakika esneme yap',
      defaultPriority: 'low',
    ),

    // Personal — شخصي
    TodoTemplateItem(
      id: 'pers_call',
      categoryKey: 'personal',
      titleAr: 'الاتصال بشخص مهم',
      titleTr: 'Birini ara',
      defaultPriority: 'medium',
    ),
    TodoTemplateItem(
      id: 'pers_bill',
      categoryKey: 'personal',
      titleAr: 'دفع فاتورة',
      titleTr: 'Fatura öde',
      defaultPriority: 'high',
    ),
    TodoTemplateItem(
      id: 'pers_errand',
      categoryKey: 'personal',
      titleAr: 'إنجاز مشوار مهم',
      titleTr: 'Önemli bir işi hallet',
      defaultPriority: 'medium',
    ),

    // Work — عمل
    TodoTemplateItem(
      id: 'work_plan',
      categoryKey: 'work',
      titleAr: 'مراجعة مهام العمل اليومية',
      titleTr: 'Günlük iş planını gözden geçir',
      defaultPriority: 'medium',
    ),

    // Shopping — تسوق
    TodoTemplateItem(
      id: 'shop_groceries',
      categoryKey: 'shopping',
      titleAr: 'شراء احتياجات المنزل',
      titleTr: 'Ev alışverişi yap',
      defaultPriority: 'medium',
    ),

    // Reading — قراءة
    TodoTemplateItem(
      id: 'read_chapter',
      categoryKey: 'reading',
      titleAr: 'قراءة فصل من كتاب',
      titleTr: 'Kitaptan bir bölüm oku',
      defaultPriority: 'low',
    ),

    // Appointments — مواعيد
    TodoTemplateItem(
      id: 'appt_confirm',
      categoryKey: 'appointments',
      titleAr: 'تأكيد موعد قادم',
      titleTr: 'Yaklaşan randevuyu onayla',
      defaultPriority: 'high',
    ),
  ];

  /// Maps Arabic/Turkish built-in category names back to a template key.
  static String categoryKeyForNames(String nameAr, String nameTr) {
    final ar = nameAr.trim();
    final tr = nameTr.trim().toLowerCase();
    if (ar.contains('برمجة') || tr.contains('program')) return 'programming';
    if (ar.contains('دراسة') ||
        tr.contains('ders') ||
        tr.contains('eğitim') ||
        tr.contains('çalış')) {
      return 'study';
    }
    if (ar.contains('تنظيف') || tr.contains('temiz')) return 'cleaning';
    if (ar.contains('عمل') || tr.contains('iş')) return 'work';
    if (ar.contains('رياضة') ||
        tr.contains('spor') ||
        tr.contains('egzersiz')) {
      return 'exercise';
    }
    if (ar.contains('تسوق') || tr.contains('alışveriş')) return 'shopping';
    if (ar.contains('قراءة') || tr.contains('okuma')) return 'reading';
    if (ar.contains('شخصي') || tr.contains('kişisel')) return 'personal';
    if (ar.contains('مواعيد') || tr.contains('randevu')) return 'appointments';
    return 'other';
  }

  static List<TodoTemplateItem> forCategoryKey(
    String categoryKey, {
    List<TodoTemplateItem> customTemplates = const [],
  }) {
    final combined = [...customTemplates, ...all];
    if (categoryKey == 'other' || categoryKey.isEmpty) {
      return combined;
    }
    final matching = combined
        .where((t) => t.categoryKey == categoryKey)
        .toList();
    return matching.isEmpty ? combined : matching;
  }
}
