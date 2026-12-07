import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show File, Directory, FileSystemEntity, FileSystemException, Platform;
import 'dart:isolate' show Isolate;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';
import 'package:file_picker/file_picker.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'class_schedule.dart';
import 'features/excel_reader/excel_reader_constants.dart';
import 'features/excel_reader/repositories/excel_repository.dart';
import 'features/excel_reader/screens/excel_home_screen.dart';
import 'features/excel_reader/screens/spreadsheet_viewer_screen.dart';
import 'features/excel_reader/services/excel_file_service.dart';
import 'features/excel_reader/services/excel_folder_service.dart';
import 'features/excel_reader/widgets/excel_reader_theme.dart';

// ───────────────────────── helpers ─────────────────────────
const kExam = Color(0xFFFF6B8A);
const kAssign = Color(0xFF5CB8FF);
const kHabit = Color(0xFF4ADE80);
const kAccent = Color(0xFF8B5CF6);

String dayKey(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);
bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;
String newId() => DateTime.now().microsecondsSinceEpoch.toString();
Color typeColor(String t) => t == 'Exam' ? kExam : kAssign;
Color taskPriorityColor(String priority) => switch (priority) {
      'high' => const Color(0xFFEF4444),
      'medium' => const Color(0xFFEAB308),
      _ => const Color(0xFF9CA3AF),
    };
bool isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color onSurf(BuildContext c) => Theme.of(c).colorScheme.onSurface;

/// Positions creation sheets within the usable viewport while the Android keyboard
/// is visible. The supplied content stays mounted and can scroll within this bound.
Widget keyboardAwareSheet(BuildContext context, Widget child) {
  final media = MediaQuery.of(context);
  final maxHeight =
      (media.size.height - media.viewInsets.bottom - media.padding.top - 24)
          .clamp(180.0, media.size.height)
          .toDouble();
  return AnimatedPadding(
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeOutCubic,
    padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
    child: SafeArea(
      top: true,
      bottom: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: child,
          ),
        ),
      ),
    ),
  );
}

String rel(DateTime d) {
  final diff = dateOnly(d).difference(dateOnly(DateTime.now())).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Tomorrow';
  if (diff == -1) return 'Yesterday';
  if (diff > 0) return 'in $diff days';
  return '${-diff} days ago';
}

int streak(Habit h) {
  final completed = h.days.toSet();
  final today = dateOnly(DateTime.now());
  var day = today;
  if (!completed.contains(dayKey(day))) day = addDays(day, -1);
  // Walk backwards from today (or yesterday if today isn't completed yet).
  // For weekday-scheduled habits, unscheduled rest days do not break a streak.
  final createdDay = h.created == null ? null : DateTime.tryParse(h.created!);
  final floor =
      createdDay == null ? addDays(today, -3650) : dateOnly(createdDay);
  var count = 0;
  var guard = 0;
  while (guard < 3660) {
    final k = dayKey(day);
    if (completed.contains(k)) {
      count++;
    } else if (h.isEveryDay || h.isScheduledOn(day)) {
      break;
    } else if (day.isBefore(floor)) {
      break;
    }
    day = addDays(day, -1);
    guard++;
  }
  return count;
}

// ───────────────────────── shared interface icon system ─────────────────────────
/// Stable icon keys are stored in the existing Habit JSON `emoji` field so
/// previously saved habits remain readable without a data migration.
const Map<String, Map<String, IconData>> habitIconGroups = {
  'Health & Fitness': {
    'Water': Icons.water_drop_rounded,
    'Exercise': Icons.fitness_center_rounded,
    'Running': Icons.directions_run_rounded,
    'Gym': Icons.sports_gymnastics_rounded,
    'Yoga': Icons.self_improvement_rounded,
    'Meditation': Icons.spa_rounded,
    'Sleep': Icons.bedtime_rounded,
    'Walking': Icons.directions_walk_rounded,
    'Nutrition': Icons.restaurant_rounded,
    'Cycling': Icons.directions_bike_rounded,
  },
  'Learning & Productivity': {
    'Reading': Icons.menu_book_rounded,
    'Studying': Icons.school_rounded,
    'Coding': Icons.code_rounded,
    'Writing': Icons.edit_note_rounded,
    'Journaling': Icons.bookmark_added_rounded,
    'Research': Icons.travel_explore_rounded,
    'Language learning': Icons.translate_rounded,
    'Goal setting': Icons.flag_rounded,
    'Time management': Icons.schedule_rounded,
  },
  'Lifestyle & Personal Growth': {
    'Morning routine': Icons.wb_sunny_rounded,
    'Evening routine': Icons.nights_stay_rounded,
    'Skincare': Icons.face_retouching_natural_rounded,
    'Cleaning': Icons.cleaning_services_rounded,
    'Music': Icons.music_note_rounded,
    'Gardening': Icons.yard_rounded,
    'Saving money': Icons.savings_rounded,
    'Digital detox': Icons.phonelink_off_rounded,
    'Mindfulness': Icons.spa_outlined,
  },
};

String habitIconKey(String label) => label.toLowerCase().replaceAll(' ', '_');

String habitIconLabel(String key) {
  for (final group in habitIconGroups.values) {
    for (final entry in group.entries) {
      if (habitIconKey(entry.key) == key) return entry.key;
    }
  }
  return 'Water';
}

IconData habitIconData(String key) {
  for (final group in habitIconGroups.values) {
    for (final entry in group.entries) {
      if (habitIconKey(entry.key) == key) return entry.value;
    }
  }
  // Legacy emoji values are normalized when Habit.fromJson reads old saves.
  return Icons.water_drop_rounded;
}

String legacyHabitIconKey(dynamic value) {
  const legacy = {
    '💧': 'water',
    '📚': 'reading',
    '🏃': 'running',
    '🧘': 'yoga',
    '💪': 'exercise',
    '🥗': 'nutrition',
    '😴': 'sleep',
    '✍️': 'writing',
    '🎧': 'music',
    '🧹': 'cleaning',
    '💻': 'coding',
    '🙏': 'meditation',
    '✨': 'mindfulness',
  };
  final raw = value?.toString() ?? 'water';
  if (legacy.containsKey(raw)) return legacy[raw]!;
  for (final group in habitIconGroups.values) {
    for (final label in group.keys) {
      if (habitIconKey(label) == raw) return raw;
    }
  }
  return raw;
}

// ───────────────────────── models ─────────────────────────
class Assignment {
  String id, title, subject, type, faculty, priority, examTime, classroom;
  String startTime, endTime;
  DateTime date;
  bool done;
  Assignment({
    required this.id,
    required this.title,
    required this.subject,
    required this.type,
    required this.date,
    this.done = false,
    this.faculty = '',
    this.priority = 'low',
    this.examTime = '',
    this.classroom = '',
    this.startTime = '',
    this.endTime = '',
  });
  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subject': subject,
        'type': type,
        'date': date.millisecondsSinceEpoch,
        'done': done,
        'faculty': faculty,
        'priority': priority,
        'examTime': examTime,
        'classroom': classroom,
        'startTime': startTime,
        'endTime': endTime,
      };
  factory Assignment.fromJson(Map<String, dynamic> j) => Assignment(
        id: j['id'],
        title: j['title'],
        subject: j['subject'] ?? '',
        type: j['type'] ?? 'Assignment',
        date: DateTime.fromMillisecondsSinceEpoch(j['date']),
        done: j['done'] ?? false,
        faculty: j['faculty'] ?? '',
        priority: const {'high', 'medium', 'low'}.contains(j['priority'])
            ? j['priority']
            : 'low',
        examTime: j['examTime'] ?? '',
        classroom: j['classroom'] ?? '',
        startTime: j['startTime'] ?? '',
        endTime: j['endTime'] ?? '',
      );
}

String assignmentHeading(Assignment assignment) {
  final subject = assignment.subject.trim();
  if (subject.isNotEmpty) return subject;
  final legacyTitle = assignment.title.trim();
  return legacyTitle.isNotEmpty ? legacyTitle : 'Untitled subject';
}

class Habit {
  String id, name, iconKey;
  String? created;
  String type; // 'binary' | 'count' | 'time'
  int target; // 1 for binary, count target for count, seconds for time
  int step; // count increment per tap (used when type == 'count')
  String unit; // optional unit label for count mode (e.g. pages, glasses, km)
  List<int> weekdays; // ISO weekdays 1..7; empty = every day
  bool reminderEnabled;
  int? reminderMinutes; // minutes since midnight (0..1439)
  Map<String, int> progress;
  List<String> days;
  Habit({
    required this.id,
    required this.name,
    required this.iconKey,
    List<String>? days,
    this.created,
    this.type = 'binary',
    this.target = 1,
    this.step = 1,
    this.unit = '',
    List<int>? weekdays,
    this.reminderEnabled = false,
    this.reminderMinutes,
    Map<String, int>? progress,
  })  : days = days ?? [],
        weekdays = _normalizeWeekdays(weekdays),
        progress = progress ?? {};

  static List<int> _normalizeWeekdays(List<int>? raw) {
    if (raw == null || raw.isEmpty) return [];
    final set = raw.where((d) => d >= 1 && d <= 7).toSet().toList()..sort();
    return set.length == 7 ? [] : set;
  }

  bool get isBinary => type == 'binary';
  bool get isCount => type == 'count';
  bool get isTime => type == 'time';
  bool get isEveryDay => weekdays.isEmpty || weekdays.length == 7;
  int get tapStep => isCount
      ? (step > 0 ? step : 1)
      : (isTime ? (target > 0 ? target : 1) : 1);

  bool isScheduledOn(DateTime d) => isEveryDay || weekdays.contains(d.weekday);

  String get scheduleSummary {
    if (isEveryDay) return 'Every day';
    if (weekdays.length == 5 &&
        weekdays.every((d) => d >= DateTime.monday && d <= DateTime.friday)) {
      return 'Weekdays';
    }
    if (weekdays.length == 2 &&
        weekdays.contains(DateTime.saturday) &&
        weekdays.contains(DateTime.sunday)) {
      return 'Weekend';
    }
    const names = {
      1: 'Mon',
      2: 'Tue',
      3: 'Wed',
      4: 'Thu',
      5: 'Fri',
      6: 'Sat',
      7: 'Sun'
    };
    return weekdays
        .map((d) => names[d] ?? '')
        .where((s) => s.isNotEmpty)
        .join(', ');
  }

  String get targetSummary {
    if (isBinary) return 'Once a day';
    if (isTime) return fmtDur(target > 0 ? target : 60);
    final u = unit.trim();
    return u.isEmpty ? '$target / day' : '$target $u / day';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'emoji': iconKey,
        'days': days,
        'created': created,
        'type': type,
        'target': target,
        'step': step,
        'unit': unit,
        'weekdays': weekdays,
        'reminderEnabled': reminderEnabled,
        'reminderMinutes': reminderMinutes,
        'progress': progress,
      };

  factory Habit.fromJson(Map<String, dynamic> j) {
    final d = List<String>.from(j['days'] ?? []);
    final earliest = d.isEmpty ? null : (List<String>.from(d)..sort()).first;
    final rawTarget = j['target'] is int ? j['target'] as int : 1;
    final safeTarget = rawTarget > 0 ? rawTarget : 1;
    final rawType = j['type']?.toString();
    final String resolvedType;
    if (rawType == 'binary' || rawType == 'count' || rawType == 'time') {
      resolvedType = rawType!;
    } else {
      // Backward compatibility for legacy saves without explicit 'type'
      resolvedType = safeTarget > 1 ? 'count' : 'binary';
    }
    final rawStep = j['step'] is int ? j['step'] as int : 1;
    final rawDays = j['weekdays'] is List
        ? (j['weekdays'] as List).whereType<int>().toList()
        : <int>[];
    final rawRemMin =
        j['reminderMinutes'] is int ? j['reminderMinutes'] as int : null;
    final safeRemMin =
        rawRemMin != null ? rawRemMin.clamp(0, 1439).toInt() : null;
    return Habit(
      id: j['id'],
      name: j['name'],
      iconKey: legacyHabitIconKey(j['emoji']),
      days: d,
      created: j['created'] ?? earliest,
      type: resolvedType,
      target: resolvedType == 'binary' ? 1 : safeTarget,
      step: rawStep > 0 ? rawStep : 1,
      unit: (j['unit'] ?? '').toString(),
      weekdays: rawDays,
      reminderEnabled: j['reminderEnabled'] == true && safeRemMin != null,
      reminderMinutes: safeRemMin,
      progress: Map<String, int>.from(j['progress'] ?? {}),
    );
  }
}

// ───────────────────────── store ─────────────────────────
enum HabitToggleResult { completed, undone, partial, unchanged, failed }

class Store extends ChangeNotifier {
  List<Assignment> assignments = [];
  List<Habit> habits = [];
  List<ClassSchedule> classSchedules = [];
  ThemeMode mode = ThemeMode.dark;
  Map<String, String> attendance = {};
  int thGreen = 85, thYellow = 75;
  List<Notif> inbox = [];
  List<Notif> plan = [];
  Map<String, bool> nOn = {
    'habit': true,
    'assignment': true,
    'exam': true,
    'attendance': true
  };
  Map<String, int> nTime = {
    'habit': 1200,
    'assignment': 540,
    'exam': 480,
    'attendance': 510
  };
  bool permAsked = false;
  List<QuickLink> links = [];
  bool quickLinksHorizontal = true;
  bool toolsHubHorizontal = false;
  bool hapticFeedbackEnabled = true;
  bool swipeActions = true;
  bool compactHabitView = false;
  String profileDisplayName = 'Student';
  String? profileImagePath;
  String profileDateOfBirth = '';
  String profileEmail = '';
  List<LibDoc> pdfs = [];
  int pdfScanAt = 0;
  final Map<String, Map<String, int>> _pdfSavedMeta = {};
  String pdfSort = 'modNew';
  String pdfBg = 'white'; // white | sepia | blue | black
  double pdfBright = 1.0;
  bool pdfKeepOn = false, pdfHoriz = false, pdfPaged = false;
  // 'focus' and 'short' are held in seconds
  Map<String, int> pomoCfg = {'focus': 1500, 'short': 300, 'cycles': 3};
  bool pomoSound = true;
  bool pomoNotify = true;
  String? pomoSoundPath, pomoSoundName;
  String pomoDate = '';
  int pomoCycles = 0, pomoBreaks = 0, pomoFocusSec = 0;
  SharedPreferences? _p;

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    try {
      final a = _p!.getString('assignments');
      final h = _p!.getString('habits');
      if (a != null) {
        assignments = (jsonDecode(a) as List)
            .map((e) => Assignment.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      if (h != null) {
        habits = (jsonDecode(h) as List)
            .map((e) => Habit.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      mode =
          _p!.getString('mode') == 'light' ? ThemeMode.light : ThemeMode.dark;
      final att = _p!.getString('attendance');
      if (att != null) {
        attendance = Map<String, String>.from(jsonDecode(att) as Map);
      }
      thGreen = _p!.getInt('thGreen') ?? 85;
      thYellow = _p!.getInt('thYellow') ?? 75;
      final ib = _p!.getString('inbox');
      if (ib != null) {
        inbox = (jsonDecode(ib) as List)
            .map((e) => Notif.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      final pl = _p!.getString('plan');
      if (pl != null) {
        plan = (jsonDecode(pl) as List)
            .map((e) => Notif.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      final no = _p!.getString('nOn');
      if (no != null)
        nOn = {...nOn, ...Map<String, bool>.from(jsonDecode(no) as Map)};
      final nt = _p!.getString('nTime');
      if (nt != null)
        nTime = {...nTime, ...Map<String, int>.from(jsonDecode(nt) as Map)};
      permAsked = _p!.getBool('permAsked') ?? false;
      for (final h in habits) {
        h.created ??= dayKey(DateTime.now());
      }
      final ql = _p!.getString('links');
      if (ql != null) {
        links = (jsonDecode(ql) as List)
            .map((e) => QuickLink.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      final pc = _p!.getString('pomoCfg');
      if (pc != null) {
        final m = Map<String, int>.from(jsonDecode(pc) as Map);
        // older versions saved whole minutes under 'focus' / 'short'
        final focusSec = m['focusSec'] ?? (m['focus'] ?? 25) * 60;
        final shortSec = m['shortSec'] ?? (m['short'] ?? 5) * 60;
        pomoCfg = {
          'focus': focusSec.clamp(1, 59940).toInt(),
          'short': shortSec.clamp(1, 59940).toInt(),
          'cycles': (m['cycles'] ?? 3).clamp(3, 12).toInt(),
        };
      }
      pomoSound = _p!.getBool('pomoSound') ?? true;
      pomoNotify = _p!.getBool('pomoNotify') ?? true;
      hapticFeedbackEnabled = _p!.getBool('hapticFeedbackEnabled') ?? true;
      swipeActions = _p!.getBool('swipeActions') ?? true;
      quickLinksHorizontal = _p!.getBool('quickLinksHorizontal') ?? true;
      toolsHubHorizontal = _p!.getBool('toolsHubHorizontal') ?? false;
      compactHabitView = _p!.getBool('compactHabitView') ?? false;
      final pi = _p!.getString('pdfIndex');
      if (pi != null) {
        pdfs = (jsonDecode(pi) as List)
            .map((e) => LibDoc.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final pm = _p!.getString('pdfMeta');
        if (pm != null) {
          final meta = Map<String, dynamic>.from(jsonDecode(pm) as Map);
          for (final entry in meta.entries) {
            if (entry.value is Map) {
              final values = Map<String, dynamic>.from(entry.value as Map);
              final saved = <String, int>{
                'f': (values['f'] as num?)?.toInt() ?? 0,
                'l': (values['l'] as num?)?.toInt() ?? 0,
                'c': (values['c'] as num?)?.toInt() ?? 0,
              };
              if (values['s'] is num) saved['s'] = (values['s'] as num).toInt();
              if (values['m'] is num) saved['m'] = (values['m'] as num).toInt();
              _pdfSavedMeta[entry.key] = saved;
            }
          }
          for (final d in pdfs) {
            final m = _pdfSavedMeta[d.metadataKey] ??
                _pdfSavedMeta[d.id] ??
                _pdfSavedMeta[d.path];
            if (m != null) {
              d.fav = m['f'] == 1;
              d.lastPage = m['l'] ?? 0;
              d.pageCount = m['c'] ?? 0;
              m['s'] ??= d.size;
              m['m'] ??= d.modified;
            }
          }
        }
      }
      pdfScanAt = _p!.getInt('pdfScanAt') ?? 0;
      pdfSort = _p!.getString('pdfSort') ?? 'modNew';
      pdfBg = _p!.getString('pdfBg') ?? 'white';
      pdfBright = _p!.getDouble('pdfBright') ?? 1.0;
      pdfKeepOn = _p!.getBool('pdfKeepOn') ?? false;
      pdfHoriz = _p!.getBool('pdfHoriz') ?? false;
      pdfPaged = _p!.getBool('pdfPaged') ?? false;
      pomoSoundPath = _p!.getString('pomoSoundPath');
      pomoSoundName = _p!.getString('pomoSoundName');
      final pd = _p!.getString('pomoDay');
      if (pd != null) {
        final m = Map<String, dynamic>.from(jsonDecode(pd) as Map);
        pomoDate = m['date'] ?? '';
        pomoCycles = m['cycles'] ?? 0;
        pomoBreaks = m['breaks'] ?? 0;
        pomoFocusSec = m['focusSec'] ?? 0;
      }
      final savedClasses = _p!.getString('classSchedules');
      if (savedClasses != null) {
        try {
          classSchedules = (jsonDecode(savedClasses) as List)
              .map((item) => ClassSchedule.fromJson(
                  Map<String, dynamic>.from(item as Map)))
              .toList();
        } catch (_) {
          // Keep the rest of the user's saved data available if this new key
          // is malformed or from a future version.
          classSchedules = [];
        }
      }
      final savedProfile = _p!.getString('userProfile');
      if (savedProfile != null) {
        try {
          final profile = Map<String, dynamic>.from(
              jsonDecode(savedProfile) as Map);
          final savedName = profile['name'];
          if (savedName is String && savedName.trim().isNotEmpty) {
            profileDisplayName = savedName.trim();
          }
          final savedImage = profile['image'];
          profileImagePath = savedImage is String && savedImage.isNotEmpty
              ? savedImage
              : null;
          profileDateOfBirth = profile['dob'] is String ? profile['dob'] : '';
          profileEmail = profile['email'] is String ? profile['email'] : '';
        } catch (_) {
          // A malformed profile must not prevent the rest of StudyFlow loading.
        }
      }
      rollPomoDay();
    } catch (_) {}
  }

  Future<bool> saveProfile({
    required String displayName,
    required String? imagePath,
    required String dateOfBirth,
    required String email,
  }) async {
    final encoded = jsonEncode({
      'name': displayName,
      'image': imagePath,
      'dob': dateOfBirth,
      'email': email,
    });
    try {
      final saved = await _p?.setString('userProfile', encoded) ?? false;
      if (!saved) return false;
      profileDisplayName = displayName;
      profileImagePath = imagePath;
      profileDateOfBirth = dateOfBirth;
      profileEmail = email;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _save() {
    _p?.setString(
        'assignments', jsonEncode(assignments.map((e) => e.toJson()).toList()));
    _p?.setString('habits', jsonEncode(habits.map((e) => e.toJson()).toList()));
    _p?.setString('mode', mode == ThemeMode.light ? 'light' : 'dark');
    _p?.setString('attendance', jsonEncode(attendance));
    _p?.setInt('thGreen', thGreen);
    _p?.setInt('thYellow', thYellow);
    _p?.setString('nOn', jsonEncode(nOn));
    _p?.setString('nTime', jsonEncode(nTime));
    _p?.setBool('swipeActions', swipeActions);
    _p?.setBool('compactHabitView', compactHabitView);
    _p?.setString('links', jsonEncode(links.map((e) => e.toJson()).toList()));
    notifyListeners();
    notifier.requestSync();
  }

  List<Assignment> get sorted =>
      [...assignments]..sort((a, b) => a.date.compareTo(b.date));

  List<Assignment> get upcoming {
    final t = dateOnly(DateTime.now());
    return sorted
        .where((a) => !a.done && !dateOnly(a.date).isBefore(t))
        .toList();
  }

  void setAttendance(DateTime d, String? status) {
    final k = dayKey(d);
    if (status == null) {
      attendance.remove(k);
    } else {
      attendance[k] = status;
    }
    _save();
  }

  void setThresholds(int green, int yellow) {
    thGreen = green;
    thYellow = yellow;
    _save();
  }

  int get unread => inbox.where((n) => !n.read).length;

  /// Persists the notification inbox and plan without triggering a re-sync.
  void saveNotifs() {
    _p?.setString('inbox', jsonEncode(inbox.map((e) => e.toJson()).toList()));
    _p?.setString('plan', jsonEncode(plan.map((e) => e.toJson()).toList()));
    _p?.setBool('permAsked', permAsked);
    notifyListeners();
  }

  void markRead(String key) {
    for (final n in inbox) {
      if (n.key == key) n.read = true;
    }
    saveNotifs();
  }

  void markAllRead() {
    for (final n in inbox) {
      n.read = true;
    }
    saveNotifs();
  }

  void deleteNotif(String key) {
    inbox.removeWhere((n) => n.key == key);
    saveNotifs();
  }

  void setNotifOn(String cat, bool v) {
    nOn[cat] = v;
    _save();
  }

  void setNotifTime(String cat, int minutes) {
    nTime[cat] = minutes;
    _save();
  }

  void toggleMode() {
    mode = mode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _save();
  }

  void setMode(ThemeMode value) {
    if (mode == value) return;
    mode = value;
    _save();
  }

  void addAssignment(Assignment a) {
    assignments.add(a);
    _save();
  }

  void updateAssignment(Assignment a) => _save();

  void deleteAssignment(String id) {
    assignments.removeWhere((a) => a.id == id);
    _save();
  }

  List<ClassSchedule> classesFor(DateTime localDate) =>
      classesForDate(classSchedules, localDate);

  void addClassSchedule(ClassSchedule schedule) {
    classSchedules.add(schedule);
    _saveClassSchedules();
  }

  void updateClassSchedule(ClassSchedule schedule) {
    final index = classSchedules.indexWhere((item) => item.id == schedule.id);
    if (index < 0) return;
    classSchedules[index] = schedule;
    _saveClassSchedules();
  }

  void deleteClassSchedule(String id) {
    classSchedules.removeWhere((item) => item.id == id);
    _saveClassSchedules();
  }

  void _saveClassSchedules() {
    _p?.setString(
      'classSchedules',
      jsonEncode(classSchedules.map((item) => item.toJson()).toList()),
    );
    notifyListeners();
  }

  void addHabit(Habit h) {
    habits.add(h);
    _save();
  }

  /// Today's Pomodoro counters reset when the local calendar date changes.
  void rollPomoDay() {
    final t = dayKey(DateTime.now());
    if (pomoDate != t) {
      pomoDate = t;
      pomoCycles = 0;
      pomoBreaks = 0;
      pomoFocusSec = 0;
    }
  }

  void savePomo() {
    _p?.setString(
        'pomoCfg',
        jsonEncode({
          'focusSec': pomoCfg['focus'],
          'shortSec': pomoCfg['short'],
          'cycles': pomoCfg['cycles'],
        }));
    _p?.setBool('pomoSound', pomoSound);
    _p?.setBool('pomoNotify', pomoNotify);
    if (pomoSoundPath == null) {
      _p?.remove('pomoSoundPath');
      _p?.remove('pomoSoundName');
    } else {
      _p?.setString('pomoSoundPath', pomoSoundPath!);
      _p?.setString('pomoSoundName', pomoSoundName ?? 'Custom sound');
    }
    _p?.setString(
        'pomoDay',
        jsonEncode({
          'date': pomoDate,
          'cycles': pomoCycles,
          'breaks': pomoBreaks,
          'focusSec': pomoFocusSec,
        }));
    notifyListeners();
  }

  void setPomo(String key, int v) {
    pomoCfg[key] = v;
    savePomo();
  }

  void resetPomoConfig() {
    pomoCfg = {'focus': 1500, 'short': 300, 'cycles': 3};
    savePomo();
  }

  void setPomoSound(String path, String name) {
    pomoSoundPath = path;
    pomoSoundName = name;
    savePomo();
  }

  void clearPomoSound() {
    pomoSoundPath = null;
    pomoSoundName = null;
    savePomo();
  }

  void togglePomoNotify() {
    pomoNotify = !pomoNotify;
    savePomo();
  }

  void togglePomoSound() {
    pomoSound = !pomoSound;
    savePomo();
  }

  void addPomoFocus(int seconds) {
    rollPomoDay();
    pomoCycles++;
    pomoFocusSec += seconds;
    savePomo();
  }

  void addPomoBreak() {
    rollPomoDay();
    pomoBreaks++;
    savePomo();
  }

  void addLink(QuickLink l) {
    links.add(l);
    _save();
  }

  void setHapticFeedbackEnabled(bool value) {
    if (hapticFeedbackEnabled == value) return;
    hapticFeedbackEnabled = value;
    _p?.setBool('hapticFeedbackEnabled', value);
    notifyListeners();
  }

  void setQuickLinksHorizontal(bool value) {
    if (quickLinksHorizontal == value) return;
    quickLinksHorizontal = value;
    _p?.setBool('quickLinksHorizontal', value);
    notifyListeners();
  }

  void setToolsHubHorizontal(bool value) {
    if (toolsHubHorizontal == value) return;
    toolsHubHorizontal = value;
    _p?.setBool('toolsHubHorizontal', value);
    notifyListeners();
  }

  void updateLink(QuickLink l) => _save();

  void deleteLink(String id) {
    links.removeWhere((l) => l.id == id);
    _save();
  }

  // ── PDF library ──
  void savePdfIndex() {
    _p?.setString('pdfIndex', jsonEncode(pdfs.map((e) => e.toJson()).toList()));
    _p?.setInt('pdfScanAt', pdfScanAt);
    notifyListeners();
  }

  void savePdfMeta({bool notify = true}) {
    for (final d in pdfs) {
      _pdfSavedMeta[d.metadataKey ?? d.id] = {
        'f': d.fav ? 1 : 0,
        'l': d.lastPage,
        'c': d.pageCount,
        's': d.size,
        'm': d.modified,
      };
    }
    _p?.setString('pdfMeta', jsonEncode(_pdfSavedMeta));
    if (notify) notifyListeners();
  }

  void setPdfIndex(List<LibDoc> next) {
    pdfs = next;
    pdfScanAt = DateTime.now().millisecondsSinceEpoch;
    savePdfMeta(notify: false);
    savePdfIndex();
  }

  LibDoc registerIncomingPdf(LibDoc incoming) {
    bool matches(LibDoc current) {
      if (current.id == incoming.id || current.path == incoming.path) {
        return true;
      }
      if (incoming.uri != null && current.uri == incoming.uri) return true;
      final key = incoming.canonicalPath;
      return key != null &&
          (current.canonicalPath == key || current.path == key);
    }

    final previous = pdfs.where(matches).toList();
    if (previous.isNotEmpty) {
      final existing = previous.first;
      final sameVersion = (incoming.size <= 0 ||
              existing.size <= 0 ||
              incoming.size == existing.size) &&
          (incoming.modified <= 0 ||
              existing.modified <= 0 ||
              incoming.modified == existing.modified);
      if (sameVersion) {
        incoming.metadataKey = existing.metadataKey ?? existing.id;
        incoming.fav = existing.fav;
        incoming.lastPage = existing.lastPage;
        incoming.pageCount = existing.pageCount;
      } else {
        incoming.metadataKey =
            '${incoming.id}::${incoming.size}::${incoming.modified}';
      }
    } else {
      String? savedKey;
      Map<String, int>? saved;
      for (final key in [incoming.id, incoming.canonicalPath, incoming.path]) {
        if (key != null && _pdfSavedMeta.containsKey(key)) {
          savedKey = key;
          saved = _pdfSavedMeta[key];
          break;
        }
      }
      final sameVersion = saved != null &&
          (incoming.size <= 0 ||
              saved['s'] == null ||
              incoming.size == saved['s']) &&
          (incoming.modified <= 0 ||
              saved['m'] == null ||
              incoming.modified == saved['m']);
      if (sameVersion) {
        incoming.metadataKey = savedKey;
        incoming.fav = saved['f'] == 1;
        incoming.lastPage = saved['l'] ?? 0;
        incoming.pageCount = saved['c'] ?? 0;
      } else if (saved != null) {
        incoming.metadataKey =
            '${incoming.id}::${incoming.size}::${incoming.modified}';
      } else {
        incoming.metadataKey = incoming.id;
      }
    }

    pdfs.removeWhere(matches);
    pdfs.add(incoming);
    savePdfMeta(notify: false);
    savePdfIndex();
    return incoming;
  }

  /// Drops entries whose file no longer exists. Cheap: one stat per entry.
  void pruneMissingPdfs() {
    final before = pdfs.length;
    pdfs.removeWhere((d) => !File(d.path).existsSync());
    if (pdfs.length != before) {
      savePdfMeta(notify: false);
      savePdfIndex();
    }
  }

  void removePdf(String path) {
    pdfs.removeWhere((d) => d.path == path || d.id == path || d.uri == path);
    savePdfMeta(notify: false);
    savePdfIndex();
  }

  void togglePdfFav(LibDoc d) {
    d.fav = !d.fav;
    savePdfMeta();
  }

  void renamePdf(LibDoc d, String newPath) {
    d.path = newPath;
    d.canonicalPath = d.uri == null ? newPath : d.canonicalPath;
    d.displayName ??= newPath.split('/').last;
    d.metadataKey = d.id;
    savePdfMeta(notify: false);
    savePdfIndex();
  }

  void renamePdfUri(LibDoc d, String newUri, String newName) {
    d.path = newUri;
    d.uri = newUri;
    d.displayName = newName;
    final currentPath = d.canonicalPath;
    if (currentPath != null) {
      d.canonicalPath =
          '${currentPath.substring(0, currentPath.lastIndexOf('/') + 1)}$newName';
    }
    d.metadataKey = d.id;
    savePdfMeta(notify: false);
    savePdfIndex();
  }

  void setPdfPage(LibDoc d, int page, {int? count}) {
    d.lastPage = page;
    if (count != null) d.pageCount = count;
    savePdfMeta(notify: false);
  }

  void setPdfSort(String v) {
    pdfSort = v;
    _p?.setString('pdfSort', v);
    notifyListeners();
  }

  void savePdfPrefs() {
    _p?.setString('pdfBg', pdfBg);
    _p?.setDouble('pdfBright', pdfBright);
    _p?.setBool('pdfKeepOn', pdfKeepOn);
    _p?.setBool('pdfHoriz', pdfHoriz);
    _p?.setBool('pdfPaged', pdfPaged);
    notifyListeners();
  }

  void toggleSwipe() {
    swipeActions = !swipeActions;
    _save();
  }

  void updateHabit(Habit h) => _save();

  void setCompactHabitView(bool value) {
    if (compactHabitView == value) return;
    compactHabitView = value;
    _p?.setBool('compactHabitView', value);
    notifyListeners();
  }

  void reorderHabits(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex -= 1;
    final h = habits.removeAt(oldIndex);
    habits.insert(newIndex, h);
    _save();
  }

  Future<bool> deleteHabit(String id) async {
    final next = habits.where((h) => h.id != id).toList();
    if (next.length == habits.length) return true;
    try {
      final saved = _p == null ||
          await _p!.setString(
              'habits', jsonEncode(next.map((h) => h.toJson()).toList()));
      if (!saved) return false;
    } catch (_) {
      return false;
    }
    habits = next;
    notifyListeners();
    notifier.requestSync();
    return true;
  }

  final Map<String, int> _lastHabitToggleAt = {};

  /// Applies one daily progress step and reports the persisted state change.
  /// A short per-habit/day guard prevents accidental duplicate taps.
  Future<HabitToggleResult> toggleHabit(Habit h, DateTime day) async {
    final k = dayKey(day);
    final guardKey = '${h.id}|$k';
    final now = DateTime.now().microsecondsSinceEpoch;
    final previous = _lastHabitToggleAt[guardKey] ?? 0;
    if (now - previous < 250000) return HabitToggleResult.unchanged;
    _lastHabitToggleAt[guardKey] = now;
    final wasCompleted = h.days.contains(k);
    final oldDays = List<String>.from(h.days);
    final oldProgress = Map<String, int>.from(h.progress);
    var result = HabitToggleResult.partial;
    if (wasCompleted) {
      h.days.remove(k);
      h.progress.remove(k);
      result = HabitToggleResult.undone;
    } else {
      final target = h.target > 0 ? h.target : 1;
      final c = (h.progress[k] ?? 0) + h.tapStep;
      if (c >= target) {
        h.progress.remove(k);
        if (!h.days.contains(k)) h.days.add(k);
        result = HabitToggleResult.completed;
      } else {
        h.progress[k] = c;
      }
    }
    // Persist before sending haptic confirmation. Roll back in-memory state if
    // the preference write fails so the UI and stored record cannot diverge.
    try {
      final encoded = jsonEncode(habits.map((item) => item.toJson()).toList());
      final saved = _p == null ? true : await _p!.setString('habits', encoded);
      if (!saved) {
        h.days = oldDays;
        h.progress = oldProgress;
        return HabitToggleResult.failed;
      }
    } catch (_) {
      h.days = oldDays;
      h.progress = oldProgress;
      return HabitToggleResult.failed;
    }
    notifyListeners();
    notifier.requestSync();
    return result;
  }

  /// Sets a historical calendar date to an explicit completed/incomplete state.
  /// Unlike toggleHabit, this is idempotent and does not increment partial targets.
  void setHabitDay(Habit habit, DateTime day, bool completed) {
    Habit? current;
    for (final item in habits) {
      if (item.id == habit.id) {
        current = item;
        break;
      }
    }
    if (current == null) return;
    final key = dayKey(day);
    if (completed) {
      if (!current.days.contains(key)) current.days.add(key);
      current.progress.remove(key);
    } else {
      current.days.remove(key);
      current.progress.remove(key);
    }
    current.days.sort();
    _save();
  }
}

final store = Store();

void _runHaptic(Future<void> Function() feedback) {
  if (!store.hapticFeedbackEnabled) return;
  try {
    unawaited(feedback().catchError((Object _) {}));
  } catch (_) {}
}

void lightHaptic() => _runHaptic(HapticFeedback.lightImpact);
void selectionHaptic() => _runHaptic(HapticFeedback.selectionClick);
void completionHaptic() => _runHaptic(HapticFeedback.heavyImpact);

// ───────────────────────── app ─────────────────────────
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  pdfrxFlutterInitialize();
  await store.load();
  runApp(const StudyFlowApp());
  WidgetsBinding.instance.addObserver(_LifecycleSync());
  notifier.init();
}

class _LifecycleSync with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      pomodoro.onResume();
      notifier.refreshPermission().then((_) => notifier.requestSync());
    } else if (state == AppLifecycleState.paused) {
      pomodoro.onBackground();
    }
  }
}

ThemeData buildTheme(Brightness b) => ThemeData(
      useMaterial3: true,
      brightness: b,
      filledButtonTheme: FilledButtonThemeData(style: _motionButtonStyle()),
      outlinedButtonTheme: OutlinedButtonThemeData(style: _motionButtonStyle()),
      textButtonTheme: TextButtonThemeData(style: _motionButtonStyle()),
      iconButtonTheme: IconButtonThemeData(style: _motionButtonStyle()),
      pageTransitionsTheme: PageTransitionsTheme(builders: {
        for (final p in TargetPlatform.values) p: const _DriftTransitions(),
      }),
      colorScheme: ColorScheme.fromSeed(seedColor: kAccent, brightness: b),
      dialogBackgroundColor:
          b == Brightness.dark ? const Color(0xFF1B1636) : Colors.white,
    );

ButtonStyle _motionButtonStyle() => ButtonStyle(
      animationDuration: const Duration(milliseconds: 150),
      overlayColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.pressed)) {
          return kAccent.withValues(alpha: 0.14);
        }
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return kAccent.withValues(alpha: 0.08);
        }
        return null;
      }),
    );

class StudyFlowApp extends StatelessWidget {
  const StudyFlowApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (_, __) => MaterialApp(
        navigatorKey: navKey,
        title: 'StudyFlow',
        debugShowCheckedModeBanner: false,
        themeMode: store.mode,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        home: _IncomingPdfHost(
          child: _IncomingExcelHost(child: const Shell()),
        ),
      ),
    );
  }
}

class _IncomingPdfHost extends StatefulWidget {
  final Widget child;
  const _IncomingPdfHost({required this.child});

  @override
  State<_IncomingPdfHost> createState() => _IncomingPdfHostState();
}

class _IncomingPdfHostState extends State<_IncomingPdfHost> {
  StreamSubscription<dynamic>? _subscription;
  final List<Map<String, dynamic>> _queue = [];
  final Set<String> _seenRequestIds = {};
  bool _pendingLoaded = false, _processing = false;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) {
      _pendingLoaded = true;
      return;
    }
    _subscription = _incomingPdfEvents.receiveBroadcastStream().listen(
      _acceptIncoming,
      onError: (_) {},
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadPendingIncoming());
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _acceptIncoming(dynamic value) {
    if (value is! Map) return;
    late final Map<String, dynamic> message;
    try {
      message = Map<String, dynamic>.from(value);
    } catch (_) {
      return;
    }
    final requestId = message['requestId']?.toString();
    if (requestId == null ||
        requestId.isEmpty ||
        !_seenRequestIds.add(requestId)) {
      return;
    }
    if (_seenRequestIds.length > 128) {
      _seenRequestIds.remove(_seenRequestIds.first);
    }
    _queue.add(message);
    if (_pendingLoaded) unawaited(_processQueue());
  }

  Future<void> _loadPendingIncoming() async {
    try {
      final messages = await _pdfStorageChannel
              .invokeListMethod<Object?>('consumePendingIncomingPdfs') ??
          const <Object?>[];
      for (final value in messages) {
        _acceptIncoming(value);
      }
    } catch (_) {
      // Keep the app usable if a non-Android test host has no native bridge.
    }
    if (!mounted) return;
    _queue.sort((a, b) => ((a['sequence'] as num?)?.toInt() ?? 0).compareTo(
          (b['sequence'] as num?)?.toInt() ?? 0,
        ));
    _pendingLoaded = true;
    unawaited(_processQueue());
  }

  Future<void> _processQueue() async {
    if (_processing || !_pendingLoaded) return;
    _processing = true;
    try {
      while (mounted && _queue.isNotEmpty) {
        _queue.sort((a, b) => ((a['sequence'] as num?)?.toInt() ?? 0).compareTo(
              (b['sequence'] as num?)?.toInt() ?? 0,
            ));
        _openIncoming(_queue.removeAt(0));
      }
    } finally {
      _processing = false;
      if (mounted && _queue.isNotEmpty) unawaited(_processQueue());
    }
  }

  void _openIncoming(Map<String, dynamic> message) {
    final openTimer = kDebugMode ? (Stopwatch()..start()) : null;
    if (kDebugMode) _logPdfPerformance('open_requested', Duration.zero);
    if (message['error'] != null) {
      pdfSnack(context, message['error'].toString());
      return;
    }
    try {
      final incoming = LibDoc.fromIncomingMessage(message);
      if (incoming.uri == null && !File(incoming.path).existsSync()) {
        throw const FormatException('The PDF is no longer available.');
      }
      final document = store.registerIncomingPdf(incoming);
      unawaited(openScreen(
        context,
        PdfReaderPage(doc: document, openTimer: openTimer),
        bypassDebounce: true,
      ));
    } catch (_) {
      pdfSnack(context,
          "Couldn't open this PDF. Check that the file is valid and accessible.");
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _IncomingExcelHost extends StatefulWidget {
  final Widget child;
  const _IncomingExcelHost({required this.child});

  @override
  State<_IncomingExcelHost> createState() => _IncomingExcelHostState();
}

class _IncomingExcelHostState extends State<_IncomingExcelHost> {
  final ExcelFolderService _service = const ExcelFolderService();
  final ExcelRepository _repository = const ExcelRepository();
  final List<Map<String, dynamic>> _queue = [];
  final Set<String> _seenRequestIds = {};
  StreamSubscription<dynamic>? _subscription;
  bool _pendingLoaded = false;
  bool _processing = false;
  String? _activeUri;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) {
      _pendingLoaded = true;
      return;
    }
    _subscription = _service.incomingExcelEvents.listen(
      _acceptIncoming,
      onError: (_) {},
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadPendingIncoming());
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _acceptIncoming(dynamic value) {
    if (value is! Map) return;
    late final Map<String, dynamic> message;
    try {
      message = Map<String, dynamic>.from(value);
    } catch (_) {
      return;
    }
    final requestId = message['requestId']?.toString();
    final incomingUri = message['uri']?.toString();
    if (requestId == null ||
        requestId.isEmpty ||
        (incomingUri != null &&
            (incomingUri == _activeUri ||
                _queue.any((item) => item['uri'] == incomingUri))) ||
        !_seenRequestIds.add(requestId)) {
      return;
    }
    if (_seenRequestIds.length > 128) {
      _seenRequestIds.remove(_seenRequestIds.first);
    }
    _queue.add(message);
    if (_pendingLoaded) unawaited(_processQueue());
  }

  Future<void> _loadPendingIncoming() async {
    try {
      for (final message in await _service.consumePendingIncomingExcel()) {
        _acceptIncoming(message);
      }
    } catch (_) {
      // Keep StudyFlow usable if the host platform has no Android bridge.
    }
    if (!mounted) return;
    _queue.sort((a, b) => ((a['sequence'] as num?)?.toInt() ?? 0).compareTo(
          (b['sequence'] as num?)?.toInt() ?? 0,
        ));
    _pendingLoaded = true;
    unawaited(_processQueue());
  }

  Future<void> _processQueue() async {
    if (_processing || !_pendingLoaded) return;
    _processing = true;
    try {
      while (mounted && _queue.isNotEmpty) {
        _queue.sort((a, b) => ((a['sequence'] as num?)?.toInt() ?? 0).compareTo(
              (b['sequence'] as num?)?.toInt() ?? 0,
            ));
        await _openIncoming(_queue.removeAt(0));
      }
    } finally {
      _processing = false;
      if (mounted && _queue.isNotEmpty) unawaited(_processQueue());
    }
  }

  Future<void> _openIncoming(Map<String, dynamic> message) async {
    if (message['error'] != null) {
      await _showIncomingError(message['error'].toString());
      return;
    }
    final uri = message['uri'] as String?;
    if (uri == null || uri.isEmpty) {
      await _showIncomingError(
        'The incoming workbook did not include a document.',
      );
      return;
    }
    if (_activeUri == uri) return;
    _activeUri = uri;
    final name = message['name'] as String? ?? 'Incoming workbook.xlsx';
    final canReopen = message['canReopen'] == true;
    final identifier = (message['canonicalPath'] as String?) ?? uri;
    try {
      final workbook = await _repository.openIncomingWorkbook(
        uri: uri,
        fileName: name,
        identifier: identifier,
        canReopen: canReopen,
      );
      if (!mounted) return;
      await openScreen(
        context,
        SpreadsheetViewerScreen(
          title: workbook.displayTitle,
          initialWorkbook: workbook,
          repository: _repository,
        ),
        bypassDebounce: true,
      );
      if (mounted && !canReopen) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'This workbook was opened, but the sender only granted temporary access, so it was not added to recent files.',
              style: TextStyle(color: Colors.white),
            ),
            backgroundColor: Color(0xFF1B1636),
          ),
        );
      }
    } on ExcelReaderException catch (error) {
      await _showIncomingError(error.userMessage);
    } catch (_) {
      await _showIncomingError(
        'Could not open this workbook. Check that it is a valid and accessible XLSX file.',
      );
    } finally {
      _activeUri = null;
    }
  }

  Future<void> _showIncomingError(String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Theme(
        data: ExcelReaderTheme.lightTheme,
        child: AlertDialog(
          title: const Text('Could not open workbook'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                unawaited(openScreen(
                  context,
                  const ExcelHomeScreen(),
                  bypassDebounce: true,
                ));
              },
              child: const Text('Go to Excel Reader'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ───────────────────────── glass widgets ─────────────────────────
class Glass extends StatefulWidget {
  final Widget child;
  final EdgeInsets padding;
  final double radius;
  final VoidCallback? onTap;
  final double? opacity;
  final bool animatePress;
  const Glass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 24,
    this.onTap,
    this.opacity,
    this.animatePress = true,
  });

  @override
  State<Glass> createState() => _GlassState();
}

class _GlassState extends State<Glass> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final d = isDark(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final o = widget.opacity ?? (d ? 0.10 : 0.65);
    final r = BorderRadius.circular(widget.radius);
    final box = RepaintBoundary(
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: AnimatedContainer(
            duration:
                reduce ? Duration.zero : const Duration(milliseconds: 220),
            padding: widget.padding,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withOpacity(o),
                  Colors.white.withOpacity(o * 0.45)
                ],
              ),
              borderRadius: r,
              border:
                  Border.all(color: Colors.white.withOpacity(d ? 0.16 : 0.85)),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
    if (widget.onTap == null) return box;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown:
          widget.animatePress ? (_) => setState(() => _down = true) : null,
      onTapUp:
          widget.animatePress ? (_) => setState(() => _down = false) : null,
      onTapCancel:
          widget.animatePress ? () => setState(() => _down = false) : null,
      onTap: widget.onTap,
      child: widget.animatePress
          ? AnimatedScale(
              scale: _down && !reduce ? 0.975 : 1,
              duration:
                  reduce ? Duration.zero : const Duration(milliseconds: 115),
              curve: Curves.easeOutCubic,
              child: box,
            )
          : box,
    );
  }
}

class Orb extends StatelessWidget {
  final Color color;
  final double size;
  const Orb(this.color, this.size, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [color, color.withOpacity(0)]),
        ),
      );
}

class Background extends StatelessWidget {
  const Background({super.key});
  @override
  Widget build(BuildContext context) {
    final d = isDark(context);
    return Stack(fit: StackFit.expand, children: [
      AnimatedContainer(
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeInOut,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: d
                ? const [
                    Color(0xFF0A0A18),
                    Color(0xFF15102E),
                    Color(0xFF0B1426)
                  ]
                : const [
                    Color(0xFFEDE9FE),
                    Color(0xFFE0ECFF),
                    Color(0xFFFCE7F3)
                  ],
          ),
        ),
      ),
      Positioned(
          top: -90,
          left: -80,
          child: Orb(kAccent.withOpacity(d ? 0.55 : 0.40), 320)),
      Positioned(
          top: 260,
          right: -140,
          child:
              Orb(const Color(0xFF22D3EE).withOpacity(d ? 0.35 : 0.30), 360)),
      Positioned(
          bottom: -120,
          left: -60,
          child:
              Orb(const Color(0xFFEC4899).withOpacity(d ? 0.35 : 0.28), 340)),
    ]);
  }
}

class GlassIconBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final Color? color;
  const GlassIconBtn(this.icon, this.onTap, {super.key, this.color});
  @override
  Widget build(BuildContext context) => Glass(
        radius: 16,
        padding: const EdgeInsets.all(11),
        onTap: onTap,
        child: Icon(icon, size: 22, color: color ?? onSurf(context)),
      );
}

class PageHeader extends StatelessWidget {
  final String title, subtitle;
  final Widget? action;
  final Widget? trailingAction;
  const PageHeader(
      {super.key,
      required this.title,
      required this.subtitle,
      this.action,
      this.trailingAction});
  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
      child: LayoutBuilder(builder: (context, constraints) {
        final actionCount =
            1 + (action == null ? 0 : 1) + (trailingAction == null ? 0 : 1);
        final actionWidth = actionCount * 44.0 + (actionCount - 1) * 8.0;
        final headingWidth = constraints.maxWidth - actionWidth - 12;
        final titleSize =
            headingWidth < 145 ? 21.0 : (headingWidth < 190 ? 24.0 : 28.0);
        final subtitleSize = headingWidth < 145 ? 12.0 : 13.5;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: titleSize,
                            fontWeight: FontWeight.w800,
                            color: on)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: subtitleSize,
                            color: on.withOpacity(0.6))),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (action != null) ...[action!, const SizedBox(width: 8)],
              const NotificationBell(),
              if (trailingAction != null) ...[
                const SizedBox(width: 8),
                trailingAction!
              ],
            ]),
          ],
        );
      }),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 10, 20, 12),
        child: Row(children: [
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: onSurf(context))),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

class EmptyCard extends StatelessWidget {
  final IconData icon;
  final String text;
  const EmptyCard(this.icon, this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Glass(
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
          child: SizedBox(
            width: double.infinity,
            child: Column(children: [
              Icon(icon, size: 34, color: kAccent),
              const SizedBox(height: 8),
              Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: onSurf(context).withOpacity(0.65))),
            ]),
          ),
        ),
      );
}

class Pill extends StatelessWidget {
  final String text;
  final Color color;
  const Pill(this.text, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: color.withOpacity(0.2),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
      );
}

Future<bool> confirmDelete(BuildContext c, String what) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (x) => AlertDialog(
      title: const Text('Delete?'),
      content: Text('Delete "$what"? This cannot be undone.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(x, false),
            child: const Text('Cancel')),
        TextButton(
            onPressed: () => Navigator.pop(x, true),
            child: const Text('Delete')),
      ],
    ),
  );
  return r ?? false;
}

Future<bool> confirmAndDeleteHabit(BuildContext context, Habit habit) async {
  if (!await confirmDelete(context, habit.name) || !context.mounted)
    return false;
  final deleted = await store.deleteHabit(habit.id);
  if (!deleted && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('Could not delete this habit. Please try again.')),
    );
  }
  return deleted;
}

InputDecoration deco(BuildContext c, String label) => InputDecoration(
      labelText: label,
      filled: true,
      fillColor: onSurf(c).withOpacity(0.07),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
    );

// ───────────────────────── shell ─────────────────────────
final navIndex = ValueNotifier<int>(0);
final assignmentsFilter = ValueNotifier<String>('Assignment');

class Shell extends StatelessWidget {
  const Shell({super.key});
  @override
  Widget build(BuildContext context) {
    final d = isDark(context);
    const pages = [
      DashboardPage(),
      AssignmentsPage(),
      CalendarPage(),
      AttendancePage()
    ];
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (d ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(statusBarColor: Colors.transparent),
      child: Stack(children: [
        const Positioned.fill(child: Background()),
        Scaffold(
          extendBody: true,
          backgroundColor: Colors.transparent,
          body: SafeArea(
            bottom: false,
            child: ValueListenableBuilder<int>(
              valueListenable: navIndex,
              builder: (c, idx, _) => AnimatedPage(index: idx, pages: pages),
            ),
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: ValueListenableBuilder<int>(
                valueListenable: navIndex,
                builder: (c, idx, _) =>
                    NavBar(idx: idx, onTap: (i) => navIndex.value = i),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class NavBar extends StatelessWidget {
  final int idx;
  final ValueChanged<int> onTap;
  const NavBar({super.key, required this.idx, required this.onTap});
  @override
  Widget build(BuildContext context) {
    const icons = [
      Icons.dashboard_rounded,
      Icons.assignment_rounded,
      Icons.calendar_month_rounded,
      Icons.how_to_reg_rounded,
    ];
    const labels = ['Dashboard', 'Assignments', 'Calendar', 'Attendance'];
    final on = onSurf(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    return Glass(
      radius: 28,
      padding: const EdgeInsets.all(6),
      opacity: isDark(context) ? 0.12 : 0.75,
      child: Row(
        children: List.generate(4, (i) {
          final sel = i == idx;
          return Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (!sel) selectionHaptic();
                onTap(i);
              },
              child: AnimatedContainer(
                duration:
                    reduce ? Duration.zero : const Duration(milliseconds: 210),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: sel ? kAccent.withOpacity(0.28) : Colors.transparent,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AnimatedScale(
                    scale: sel ? 1.08 : 1,
                    duration: reduce
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: Icon(icons[i],
                        color: sel ? kAccent : on.withOpacity(0.55)),
                  ),
                  const SizedBox(height: 2),
                  Text(labels[i],
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                        color: sel ? kAccent : on.withOpacity(0.55),
                      )),
                ]),
              ),
            ),
          );
        }),
      ),
    );
  }
}

// ───────────────────────── dashboard ─────────────────────────
class StatCard extends StatelessWidget {
  final String value, label;
  final Color color;
  final VoidCallback? onTap;
  const StatCard(this.value, this.label, this.color, {super.key, this.onTap});
  @override
  Widget build(BuildContext context) => Glass(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 14),
        onTap: onTap,
        child: SizedBox(
          width: double.infinity,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value,
                style: TextStyle(
                    fontSize: 26, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    fontSize: 12, color: onSurf(context).withOpacity(0.65))),
          ]),
        ),
      );
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with WidgetsBindingObserver {
  DateTime _now = DateTime.now();
  Timer? _clockTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleClockRefresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshClock();
  }

  void _scheduleClockRefresh() {
    _clockTimer?.cancel();
    final now = DateTime.now();
    final boundaries = [0, 5, 12, 17, 21]
        .map((hour) => DateTime(now.year, now.month, now.day, hour))
        .where((time) => time.isAfter(now))
        .toList();
    final next = boundaries.isNotEmpty
        ? boundaries.first
        : DateTime(now.year, now.month, now.day + 1);
    _clockTimer = Timer(
      next.difference(now) + const Duration(milliseconds: 50),
      _refreshClock,
    );
  }

  void _refreshClock() {
    if (!mounted) return;
    setState(() => _now = DateTime.now());
    _scheduleClockRefresh();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final today = _now;
        final up = store.upcoming;
        final exams = up.where((a) => a.type == 'Exam').length;
        final assignments = up.length - exams;
        return RevealList(
          page: 'dash',
          padding: const EdgeInsets.only(bottom: 130),
          children: [
            PageHeader(
              title: 'Dashboard',
              subtitle: DateFormat('EEEE, d MMMM').format(today),
              action: GlassIconBtn(
                Icons.grid_view_rounded,
                () => openScreen(c, const ToolsHubPage()),
              ),
              trailingAction: GlassIconBtn(
                Icons.settings_rounded,
                () => openScreen(c, const SettingsPage()),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: _DashboardProfileCard(
                now: today,
                onTap: () => openScreen(c, const MyProfilePage()),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: HabitsTodayCard(
                examCount: exams,
                assignmentCount: assignments,
                onExamsTap: () {
                  assignmentsFilter.value = 'Exam';
                  navIndex.value = 1;
                },
                onAssignmentsTap: () {
                  assignmentsFilter.value = 'Assignment';
                  navIndex.value = 1;
                },
              ),
            ),
            const SizedBox(height: 14),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: TodayClassesCard(),
            ),
          ],
        );
      },
    );
  }
}

class _DashboardProfileCard extends StatelessWidget {
  final DateTime now;
  final VoidCallback onTap;
  const _DashboardProfileCard({required this.now, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final hour = now.hour;
    final greeting = hour < 12
        ? 'Good morning'
        : hour < 17
        ? 'Good afternoon'
        : hour < 21
        ? 'Good evening'
        : 'Good night';
    final imagePath = store.profileImagePath;
    return Glass(
      radius: 22,
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Row(
        children: [
          ClipOval(
            child: Container(
              width: 72,
              height: 72,
              color: kAccent.withValues(alpha: 0.22),
              child: imagePath != null && File(imagePath).existsSync()
                  ? Image.file(
                      File(imagePath),
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.person_rounded,
                        size: 38,
                        color: on.withValues(alpha: 0.75),
                      ),
                    )
                  : Icon(
                      Icons.person_rounded,
                      size: 38,
                      color: on.withValues(alpha: 0.75),
                    ),
            ),
          ),
          const SizedBox(width: 14),
          Container(width: 1, height: 60, color: on.withValues(alpha: 0.2)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$greeting, 👋',
                  style: TextStyle(
                    color: on.withValues(alpha: 0.7),
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  store.profileDisplayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: on,
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Ready to make today productive?',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: on.withValues(alpha: 0.7),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.chevron_right_rounded,
            color: on.withValues(alpha: 0.75),
            size: 24,
          ),
        ],
      ),
    );
  }
}
Color classPriorityColor(ClassPriority priority) => switch (priority) {
      ClassPriority.high => const Color(0xFFEF4444),
      ClassPriority.medium => const Color(0xFFEAB308),
      ClassPriority.low => const Color(0xFF9CA3AF),
    };

String classPriorityLabel(ClassPriority priority) => switch (priority) {
      ClassPriority.high => 'High priority',
      ClassPriority.medium => 'Medium priority',
      ClassPriority.low => 'Low priority',
    };

String classTimeLabel(int minutes) {
  final time = DateTime(2000, 1, 1, minutes ~/ 60, minutes % 60);
  return DateFormat('hh:mm a').format(time);
}

class TodayClassesCard extends StatefulWidget {
  const TodayClassesCard({super.key});

  @override
  State<TodayClassesCard> createState() => _TodayClassesCardState();
}

class _TodayClassesCardState extends State<TodayClassesCard>
    with WidgetsBindingObserver {
  Timer? _midnightTimer;
  DateTime _today = dateOnly(DateTime.now());
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleMidnightRefresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnightTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshDate();
  }

  void _scheduleMidnightRefresh() {
    _midnightTimer?.cancel();
    final now = DateTime.now();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    _midnightTimer = Timer(nextMidnight.difference(now), _refreshDate);
  }

  void _refreshDate() {
    if (!mounted) return;
    setState(() => _today = dateOnly(DateTime.now()));
    _scheduleMidnightRefresh();
  }

  void _openManager(BuildContext context) =>
      openScreen(context, const ClassesManagerPage());

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final on = onSurf(context);
          final classes = store.classesFor(_today);
          final hasMore = classes.length > 3;
          final shown = _expanded ? classes : classes.take(3).toList();
          return Glass(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
            radius: 22,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Today\'s Classes',
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: on)),
                        const SizedBox(height: 1),
                        Text(DateFormat('EEEE, d MMMM').format(_today),
                            style: TextStyle(
                                fontSize: 12,
                                color: on.withValues(alpha: 0.58))),
                      ]),
                ),
                if (classes.isNotEmpty)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: kAccent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                        '${classes.length} ${classes.length == 1 ? 'class' : 'classes'}',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: on)),
                  ),
              ]),
              const SizedBox(height: 10),
              if (shown.isEmpty)
                Text('No classes scheduled for today.',
                    style: TextStyle(
                        fontSize: 13, color: on.withValues(alpha: 0.68)))
              else
                AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeInOutCubic,
                  alignment: Alignment.topCenter,
                  child: Column(
                    key: ValueKey(_expanded),
                    children: [
                      for (final item in shown) ...[
                        _TodayClassRow(schedule: item),
                        if (item != shown.last) const SizedBox(height: 6),
                      ],
                    ],
                  ),
                ),
              if (hasMore)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(_expanded ? 'Show Less' : 'View More'),
                  ),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _openManager(context),
                  icon: const Icon(Icons.edit_calendar_rounded, size: 15),
                  label: const Text('Manage Classes'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    textStyle: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ]),
          );
        },
      );
}

class _TodayClassRow extends StatelessWidget {
  final ClassSchedule schedule;
  const _TodayClassRow({required this.schedule});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: on.withValues(alpha: isDark(context) ? 0.055 : 0.045),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        Container(
          width: 4,
          height: 36,
          decoration: BoxDecoration(
            color: classPriorityColor(schedule.priority),
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(schedule.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w700, color: on)),
            const SizedBox(height: 2),
            Text(
                '${schedule.classroom}  ·  ${classTimeLabel(schedule.startMinutes)} – ${classTimeLabel(schedule.endMinutes)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11.5, color: on.withValues(alpha: 0.65))),
          ]),
        ),
      ]),
    );
  }
}

class SettingsPage extends StatefulWidget {
  final bool showAssignmentsFirst;
  const SettingsPage({super.key, this.showAssignmentsFirst = false});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _assignmentsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.showAssignmentsFirst) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _assignmentsKey.currentContext;
        if (target != null) {
          Scrollable.ensureVisible(target,
              alignment: 0.08, duration: const Duration(milliseconds: 260));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final on = onSurf(context);
          return screenFrame(
            context,
            Column(children: [
              const SubHeader(
                  title: 'Settings', subtitle: 'Make StudyFlow work for you'),
              Expanded(
                child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                    children: [
                      _SettingsGroup(
                        title: 'My Profile',
                        icon: Icons.person_outline_rounded,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.person_outline_rounded,
                              color: kAccent),
                          title: const Text('My Profile'),
                          subtitle: const Text('Manage your name, photo and details'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () =>
                              openScreen(context, const MyProfilePage()),
                        ),
                      ),
                      const SizedBox(height: 14),
                      _SettingsGroup(
                        title: 'Appearance',
                        icon: Icons.palette_outlined,
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Choose your theme',
                                  style: TextStyle(
                                      fontSize: 14,
                                      color: on.withValues(alpha: 0.68))),
                              const SizedBox(height: 12),
                              Wrap(spacing: 10, children: [
                                ChoiceChip(
                                  avatar: const Icon(Icons.light_mode_rounded,
                                      size: 18),
                                  label: const Text('Light mode'),
                                  selected: store.mode == ThemeMode.light,
                                  selectedColor: kAccent.withValues(alpha: 0.3),
                                  onSelected: (_) =>
                                      store.setMode(ThemeMode.light),
                                ),
                                ChoiceChip(
                                  avatar: const Icon(Icons.dark_mode_rounded,
                                      size: 18),
                                  label: const Text('Dark mode'),
                                  selected: store.mode == ThemeMode.dark,
                                  selectedColor: kAccent.withValues(alpha: 0.3),
                                  onSelected: (_) =>
                                      store.setMode(ThemeMode.dark),
                                ),
                              ]),
                            ]),
                      ),
                      const SizedBox(height: 14),
                      _SettingsGroup(
                        title: 'Haptics',
                        icon: Icons.vibration_rounded,
                        child: _SettingsSwitchRow(
                          icon: Icons.vibration_rounded,
                          title: 'Haptic feedback',
                          description: 'Use subtle vibration for actions',
                          value: store.hapticFeedbackEnabled,
                          onChanged: store.setHapticFeedbackEnabled,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _SettingsGroup(
                        key: _assignmentsKey,
                        title: 'Assignments',
                        icon: Icons.assignment_outlined,
                        child: _SettingsSwitchRow(
                          icon: Icons.swipe_rounded,
                          title: 'Swipe actions',
                          description:
                              'Swipe right to mark done, swipe left to delete.',
                          value: store.swipeActions,
                          onChanged: (_) => store.toggleSwipe(),
                        ),
                      ),
                      const SizedBox(height: 14),
                      _SettingsGroup(
                        title: 'About',
                        icon: Icons.info_outline_rounded,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.info_outline_rounded,
                              color: kAccent),
                          title: const Text('StudyFlow and its developer'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => openScreen(context, const AboutPage()),
                        ),
                      ),
                    ]),
              ),
            ]),
          );
        },
      );
}

class MyProfilePage extends StatefulWidget {
  const MyProfilePage({super.key});

  @override
  State<MyProfilePage> createState() => _MyProfilePageState();
}

class _MyProfilePageState extends State<MyProfilePage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _emailController;
  String _dateOfBirth = '';
  Uint8List? _pendingImage;
  String _pendingExtension = 'jpg';
  bool _removeImage = false;
  bool _saving = false;
  bool _allowPop = false;

  bool get _hasChanges =>
      _nameController.text.trim() != store.profileDisplayName ||
      _emailController.text.trim() != store.profileEmail ||
      _dateOfBirth != store.profileDateOfBirth ||
      _pendingImage != null ||
      _removeImage;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: store.profileDisplayName);
    _emailController = TextEditingController(text: store.profileEmail);
    _dateOfBirth = store.profileDateOfBirth;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pickImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: true,
      );
      if (!mounted || result == null || result.files.isEmpty) return;
      final file = result.files.single;
      final dot = file.name.lastIndexOf('.');
      final extension = dot < 0
          ? ''
          : file.name.substring(dot + 1).toLowerCase();
      const supported = {'jpg', 'jpeg', 'png', 'webp', 'bmp'};
      final bytes = file.bytes;
      if (!supported.contains(extension) || bytes == null || bytes.isEmpty) {
        _message('Choose a JPG, PNG, WEBP or BMP image.');
        return;
      }
      if (bytes.length > 8 * 1024 * 1024) {
        _message('Choose an image smaller than 8 MB.');
        return;
      }
      final codec = await instantiateImageCodec(bytes);
      codec.dispose();
      if (!mounted) return;
      setState(() {
        _pendingImage = bytes;
        _pendingExtension = extension == 'jpeg' ? 'jpg' : extension;
        _removeImage = false;
      });
    } catch (_) {
      if (mounted) _message("Couldn't read that image. Choose another file.");
    }
  }

  Future<Directory> _profileImageDirectory() async {
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/studyflow_profile_images');
    await directory.create(recursive: true);
    return directory;
  }

  Future<void> _deleteManagedImage(String? path, Directory directory) async {
    if (path == null || path.isEmpty) return;
    final file = File(path).absolute;
    final directoryUri = directory.absolute.uri;
    final fileUri = file.uri;
    final filename = fileUri.pathSegments.isEmpty
        ? ''
        : fileUri.pathSegments.last;
    if (!fileUri.path.startsWith(directoryUri.path) ||
        !filename.startsWith('profile_')) {
      return;
    }
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // A stale image should not block profile saving or removal.
    }
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) return;
    final name = _nameController.text.trim();
    final email = _emailController.text.trim();
    final oldImagePath = store.profileImagePath;
    var imagePath = _removeImage ? null : store.profileImagePath;
    String? newImagePath;
    Directory? imageDirectory;
    setState(() => _saving = true);
    try {
      if (_pendingImage != null) {
        imageDirectory = await _profileImageDirectory();
        newImagePath =
            '${imageDirectory.path}/profile_${DateTime.now().microsecondsSinceEpoch}.$_pendingExtension';
        await File(newImagePath).writeAsBytes(_pendingImage!, flush: true);
        imagePath = newImagePath;
      }
      final saved = await store.saveProfile(
        displayName: name,
        imagePath: imagePath,
        dateOfBirth: _dateOfBirth,
        email: email,
      );
      if (!saved) {
        if (imageDirectory != null) {
          await _deleteManagedImage(newImagePath, imageDirectory);
        }
        if (mounted) _message("Couldn't save your profile. Please try again.");
        return;
      }
      if (oldImagePath != imagePath) {
        final directory = imageDirectory ?? await _profileImageDirectory();
        await _deleteManagedImage(oldImagePath, directory);
      }
      if (!mounted) return;
      setState(() {
        _pendingImage = null;
        _removeImage = false;
      });
      _message('Profile saved.');
    } catch (_) {
      if (imageDirectory != null) {
        await _deleteManagedImage(newImagePath, imageDirectory);
      }
      if (mounted) _message("Couldn't save your profile. Please try again.");
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _handleBack() async {
    if (_saving) return;
    if (!_hasChanges) {
      Navigator.of(context).pop();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your unsaved profile changes will be lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      setState(() => _allowPop = true);
      Navigator.of(context).pop();
    }
  }

  Widget _sectionTitle(BuildContext context, String title, IconData icon) =>
      Row(
        children: [
          Icon(icon, size: 18, color: kAccent),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: onSurf(context),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final savedImagePath = store.profileImagePath;
    final hasCustomImage = savedImagePath != null || _pendingImage != null;
    final canShowSavedImage =
        !_removeImage &&
        savedImagePath != null &&
        File(savedImagePath).existsSync();
    return PopScope(
      canPop: !_hasChanges || _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _hasChanges) _handleBack();
      },
      child: screenFrame(
        context,
        Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: SizedBox(
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Text(
                      'My Profile',
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: on,
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: GlassIconBtn(
                        Icons.arrow_back_ios_new_rounded,
                        _handleBack,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Form(
                key: _formKey,
                child: ListView(
                  clipBehavior: Clip.hardEdge,
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                  children: [
                    Glass(
                      radius: 22,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        children: [
                          _sectionTitle(
                            context,
                            'Profile picture',
                            Icons.account_circle_outlined,
                          ),
                          const SizedBox(height: 16),
                          ClipOval(
                            child: Container(
                              width: 104,
                              height: 104,
                              color: kAccent.withValues(alpha: 0.18),
                              child: _pendingImage != null
                                  ? Image.memory(
                                      _pendingImage!,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Icon(
                                        Icons.person_rounded,
                                        size: 52,
                                        color: on.withValues(alpha: 0.7),
                                      ),
                                    )
                                  : canShowSavedImage
                                  ? Image.file(
                                      File(savedImagePath),
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Icon(
                                        Icons.person_rounded,
                                        size: 52,
                                        color: on.withValues(alpha: 0.7),
                                      ),
                                    )
                                  : Icon(
                                      Icons.person_rounded,
                                      size: 52,
                                      color: on.withValues(alpha: 0.7),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: _saving ? null : _pickImage,
                                icon: const Icon(Icons.photo_library_outlined),
                                label: Text(
                                  hasCustomImage && !_removeImage
                                      ? 'Change photo'
                                      : 'Choose photo',
                                ),
                              ),
                              if (hasCustomImage && !_removeImage)
                                IconButton(
                                  tooltip: 'Remove photo',
                                  onPressed: _saving
                                      ? null
                                      : () => setState(() {
                                          _pendingImage = null;
                                          _removeImage = true;
                                        }),
                                  icon: const Icon(Icons.delete_outline_rounded),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Glass(
                      radius: 22,
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _sectionTitle(
                            context,
                            'Personal details',
                            Icons.badge_outlined,
                          ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _nameController,
                            textCapitalization: TextCapitalization.words,
                            decoration: deco(context, 'Display name'),
                            maxLength: 40,
                            validator: (value) {
                              final name = value?.trim() ?? '';
                              if (name.isEmpty) return 'Enter a display name.';
                              if (name.length > 40)
                                return 'Use 40 characters or fewer.';
                              return null;
                            },
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 18),
                          TextFormField(
                            controller: _emailController,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: const [AutofillHints.email],
                            decoration: deco(
                              context,
                              'Email address (optional)',
                            ),
                            validator: (value) {
                              final email = value?.trim() ?? '';
                              if (email.isEmpty) return null;
                              if (!RegExp(
                                r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
                              ).hasMatch(email)) {
                                return 'Enter a valid email address.';
                              }
                              return null;
                            },
                            onChanged: (_) => setState(() {}),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      height: 52,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: kAccent,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _saving || !_hasChanges
                            ? null
                            : _saveProfile,
                        icon: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_rounded),
                        label: Text(
                          _saving ? 'Saving…' : 'Save profile',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entrance;

  @override
  void initState() {
    super.initState();
    _entrance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !MediaQuery.disableAnimationsOf(context)) {
        _entrance.forward();
      } else if (mounted) {
        _entrance.value = 1;
      }
    });
  }

  @override
  void dispose() {
    _entrance.dispose();
    super.dispose();
  }

  Widget _arrive(double index, Widget child) => _AboutEntrance(
        controller: _entrance,
        begin: index * 0.1,
        end: (index * 0.1 + 0.42).clamp(0.0, 1.0),
        child: child,
      );

  Future<void> _openLink(BuildContext context, Uri uri) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
            content: Text("Couldn't open this link. Please try again.")));
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final muted = on.withValues(alpha: 0.72);
    final mono = const TextStyle(fontFamily: 'JetBrainsMono');
    final sans = const TextStyle(fontFamily: 'Montserrat');
    final heading = TextStyle(
        fontFamily: 'JetBrainsMono',
        color: on,
        fontSize: 18,
        fontWeight: FontWeight.w700);
    final body = TextStyle(
        fontFamily: 'Montserrat', color: muted, fontSize: 14, height: 1.55);
    return screenFrame(
      context,
      Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
          child: SizedBox(
            height: 48,
            child: Stack(alignment: Alignment.center, children: [
              _arrive(0, Text('About', style: mono.copyWith(color: on, fontSize: 22, fontWeight: FontWeight.w700))),
              Align(alignment: Alignment.centerLeft, child: GlassIconBtn(Icons.arrow_back_ios_new_rounded, () => Navigator.of(context).pop())),
            ]),
          ),
        ),
        Expanded(
          child: ListView(
            clipBehavior: Clip.hardEdge,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
            children: [
              _arrive(1, Glass(
                radius: 22,
                padding: const EdgeInsets.all(20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Text('StudyFlow',
                          textAlign: TextAlign.left, style: heading),
                    ),
                    const SizedBox(width: 12),
                    Image.asset('assets/studyflow_icon.png', width: 42, height: 42),
                  ]),
                  const SizedBox(height: 14),
                  Text('StudyFlow is an all-in-one student productivity application designed to simplify academic life. Manage assignments, exams, attendance, habits and daily schedules while enjoying a seamless offline PDF reading experience.', style: body),
                ]),
              )),
              const SizedBox(height: 16),
              _arrive(2, Glass(
                radius: 22,
                padding: const EdgeInsets.all(20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  Center(
                    child: _arrive(3, Container(
                      width: 112,
                      height: 112,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: kAccent.withValues(alpha: 0.12),
                        border: Border.all(color: on.withValues(alpha: 0.25), width: 2),
                      ),
                      child: ClipOval(
                        child: Image.asset(
                          'assets/images/developer_profile.png',
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stack) => Icon(Icons.person_rounded, size: 54, color: on.withValues(alpha: 0.45)),
                        ),
                      ),
                    )),
                  ),
                  const SizedBox(height: 14),
                  _arrive(4, Column(children: [
                    Text('Md Rasheed', style: heading),
                    const SizedBox(height: 4),
                    Text('Creator & Lead Developer', textAlign: TextAlign.center, style: sans.copyWith(color: muted, fontSize: 13.5)),
                    const SizedBox(height: 12),
                    Text("I'm the creator and lead developer of StudyFlow, passionate about building practical applications with thoughtful design and meaningful functionality.", textAlign: TextAlign.center, style: body),
                  ])),
                ]),
              )),
              const SizedBox(height: 16),
              _arrive(5, Glass(
                radius: 22,
                padding: const EdgeInsets.all(12),
                child: LayoutBuilder(builder: (context, constraints) {
                  final stacked = constraints.maxWidth < 390;
                  final email = _AboutContactButton(
                    icon: Icons.mail_outline_rounded,
                    title: 'Email',
                    detail: 'codewithrasheed@gmail.com',
                    onTap: () => _openLink(context, Uri(scheme: 'mailto', path: 'codewithrasheed@gmail.com')),
                  );
                  final github = _AboutContactButton(
                    icon: Icons.code_rounded,
                    title: 'GitHub',
                    detail: 'github.com/codebyrasheed',
                    onTap: () => _openLink(context, Uri.parse('https://www.github.com/codebyrasheed/')),
                  );
                  final emailEntrance = _arrive(6, email);
                  final githubEntrance = _arrive(6.4, github);
                  return stacked
                      ? Column(children: [emailEntrance, const SizedBox(height: 10), githubEntrance])
                      : Row(children: [Expanded(child: emailEntrance), const SizedBox(width: 10), Expanded(child: githubEntrance)]);
                }),
              )),
              const SizedBox(height: 20),
              _arrive(7, Center(child: Text('Made with ♥️ and ☕ in India 🇮🇳', textAlign: TextAlign.center, style: sans.copyWith(color: muted, fontSize: 12.5)))),
            ],
          ),
        ),
      ]),
    );
  }
}

class _AboutEntrance extends StatelessWidget {
  final AnimationController controller;
  final double begin, end;
  final Widget child;
  const _AboutEntrance({required this.controller, required this.begin, required this.end, required this.child});

  @override
  Widget build(BuildContext context) {
    final animation = CurvedAnimation(parent: controller, curve: Interval(begin, end, curve: Curves.easeOutCubic));
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) => Opacity(
        opacity: animation.value,
        child: Transform.translate(offset: Offset(0, 10 * (1 - animation.value)), child: child),
      ),
    );
  }
}

class _AboutContactButton extends StatefulWidget {
  final IconData icon;
  final String title, detail;
  final VoidCallback onTap;
  const _AboutContactButton({required this.icon, required this.title, required this.detail, required this.onTap});

  @override
  State<_AboutContactButton> createState() => _AboutContactButtonState();
}

class _AboutContactButtonState extends State<_AboutContactButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final child = Material(
      color: on.withValues(alpha: isDark(context) ? 0.07 : 0.06),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        child: SizedBox(
          height: 78,
          child: Row(children: [
            const SizedBox(width: 13),
            Icon(widget.icon, size: 23, color: kAccent),
            const SizedBox(width: 11),
            Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.title, style: TextStyle(fontFamily: 'Montserrat', color: on, fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 3),
              Text(widget.detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontFamily: 'Montserrat', color: on.withValues(alpha: 0.65), fontSize: 10.5)),
            ])),
            const SizedBox(width: 10),
          ]),
        ),
      ),
    );
    return AnimatedScale(scale: _pressed ? 0.975 : 1, duration: const Duration(milliseconds: 120), curve: Curves.easeOut, child: child);
  }
}

class _SettingsGroup extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;
  const _SettingsGroup(
      {super.key,
      required this.title,
      required this.icon,
      required this.child});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 9),
        child: Row(children: [
          Icon(icon, size: 19, color: kAccent),
          const SizedBox(width: 8),
          Text(title,
              style: TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w700, color: on)),
        ]),
      ),
      Glass(radius: 22, padding: const EdgeInsets.all(16), child: child),
    ]);
  }
}

class _SettingsSwitchRow extends StatelessWidget {
  final IconData icon;
  final String title, description;
  final bool value;
  final ValueChanged<bool> onChanged;
  const _SettingsSwitchRow(
      {required this.icon,
      required this.title,
      required this.description,
      required this.value,
      required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Row(children: [
      Icon(icon, color: kAccent),
      const SizedBox(width: 12),
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title,
            style: TextStyle(
                fontSize: 15, fontWeight: FontWeight.w700, color: on)),
        const SizedBox(height: 2),
        Text(description,
            style: TextStyle(fontSize: 12.5, color: on.withValues(alpha: 0.6))),
      ])),
      Switch(value: value, activeTrackColor: kAccent, onChanged: onChanged),
    ]);
  }
}

class HabitCompletionButton extends StatelessWidget {
  final Habit habit;
  final double size;
  const HabitCompletionButton({super.key, required this.habit, this.size = 42});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final today = dateOnly(DateTime.now());
          final key = dayKey(today);
          final done = habit.days.contains(key);
          final partial = !done && (habit.progress[key] ?? 0) > 0;
          final reduce = MediaQuery.disableAnimationsOf(context);
          return Semantics(
            button: true,
            label: done
                ? 'Mark ${habit.name} incomplete'
                : 'Complete ${habit.name}',
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () async {
                  final result = await store.toggleHabit(habit, today);
                  if (!context.mounted) return;
                  if (result == HabitToggleResult.completed) {
                    lightHaptic();
                  } else if (result == HabitToggleResult.partial ||
                      result == HabitToggleResult.undone) {
                    selectionHaptic();
                  }
                },
                child: AnimatedContainer(
                  duration: reduce
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  width: size,
                  height: size,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: done
                        ? kHabit
                        : (partial
                            ? const Color(0xFF3A3114)
                            : const Color(0xFF123B2A)),
                    border: Border.all(
                      color: done
                          ? kHabit
                          : (partial ? kPartial : const Color(0xFF3E9B68)),
                      width: 1.4,
                    ),
                  ),
                  child: AnimatedSwitcher(
                    duration: reduce
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: animation,
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: done
                        ? Icon(Icons.check_rounded,
                            key: const ValueKey('done'),
                            size: size * 0.52,
                            color: Colors.white)
                        : Icon(Icons.add_rounded,
                            key: const ValueKey('add'),
                            size: size * 0.58,
                            color:
                                partial ? kPartial : const Color(0xFF8CF0B1)),
                  ),
                ),
              ),
            ),
          );
        },
      );
}

class _HabitStreakLine extends StatelessWidget {
  final int value;
  final Color color;
  final double fontSize;
  const _HabitStreakLine(
      {required this.value, required this.color, required this.fontSize});

  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(Icons.local_fire_department_rounded,
            size: 14, color: value > 0 ? kWarn : color.withOpacity(0.65)),
        const SizedBox(width: 3),
        Expanded(
            child: Text(
          value > 0 ? '$value day streak' : 'Start your streak today',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: fontSize, color: color),
        )),
      ]);
}

class HabitTile extends StatelessWidget {
  final Habit h;
  const HabitTile({super.key, required this.h});
  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final s = streak(h);
    final remMin = h.reminderMinutes;
    final meta = <String>[
      if (!h.isEveryDay) h.scheduleSummary,
      if (!h.isBinary) h.targetSummary,
      if (h.reminderEnabled && remMin != null)
        TimeOfDay(hour: remMin ~/ 60, minute: remMin % 60).format(context),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 118),
        child: GestureDetector(
          onLongPress: () => confirmAndDeleteHabit(context, h),
          child: Glass(
            padding: const EdgeInsets.all(14),
            onTap: () => openHabitDetailPage(context, h),
            child: Row(children: [
              Container(
                width: 50,
                height: 50,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: kHabit.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(habitIconData(h.iconKey), size: 24, color: kHabit),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(h.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: on)),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5, color: on.withOpacity(0.56)),
                      ),
                    ],
                    const SizedBox(height: 6),
                    HabitProgressBar(habit: h),
                    const SizedBox(height: 6),
                    _HabitStreakLine(
                        value: s, color: on.withOpacity(0.6), fontSize: 11.5),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              HabitCompletionButton(habit: h, size: 40),
            ]),
          ),
        ),
      ),
    );
  }
}

Future<String?> showHabitIconPicker(BuildContext context,
    {required String selectedKey}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _HabitIconPickerSheet(selectedKey: selectedKey),
  );
}

class _HabitIconPickerSheet extends StatefulWidget {
  final String selectedKey;
  const _HabitIconPickerSheet({required this.selectedKey});

  @override
  State<_HabitIconPickerSheet> createState() => _HabitIconPickerSheetState();
}

class _HabitIconPickerSheetState extends State<_HabitIconPickerSheet> {
  final TextEditingController _search = TextEditingController();
  late String _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.selectedKey;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final query = _search.text.trim().toLowerCase();
    final filteredGroups = <String, Map<String, IconData>>{};
    for (final group in habitIconGroups.entries) {
      final matches =
          Map<String, IconData>.fromEntries(group.value.entries.where(
        (e) =>
            query.isEmpty ||
            e.key.toLowerCase().contains(query) ||
            group.key.toLowerCase().contains(query),
      ));
      if (matches.isNotEmpty) filteredGroups[group.key] = matches;
    }

    return keyboardAwareSheet(
      context,
      Glass(
        radius: 28,
        opacity: isDark(context) ? 0.2 : 0.94,
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: Text('Choose Icon',
                  style: TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w800, color: on)),
            ),
            IconButton(
              tooltip: 'Close',
              visualDensity: VisualDensity.compact,
              onPressed: () => Navigator.pop(context),
              icon: Icon(Icons.close_rounded, color: on.withOpacity(0.72)),
            ),
          ]),
          const SizedBox(height: 10),
          TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: deco(context, 'Search icons').copyWith(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() => _search.clear()),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final group in filteredGroups.entries) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8, top: 4),
                        child: Text(
                          group.key,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: on.withOpacity(0.7),
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 9,
                        runSpacing: 9,
                        children: group.value.entries.map((entry) {
                          final key = habitIconKey(entry.key);
                          final selected = key == _selected;
                          return Tooltip(
                            message: entry.key,
                            child: Semantics(
                              button: true,
                              selected: selected,
                              label: entry.key,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () {
                                  selectionHaptic();
                                  Navigator.pop(context, key);
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 140),
                                  width: 50,
                                  height: 50,
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? kAccent.withOpacity(0.24)
                                        : on.withOpacity(0.07),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: selected
                                          ? kAccent
                                          : on.withOpacity(0.1),
                                      width: selected ? 2 : 1,
                                    ),
                                  ),
                                  child: Icon(
                                    entry.value,
                                    size: 23,
                                    color: selected
                                        ? kAccent
                                        : on.withOpacity(0.84),
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (filteredGroups.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: Text('No matching icons',
                              style: TextStyle(color: on.withOpacity(0.6))),
                        ),
                      ),
                  ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _WeekdaySelector extends StatelessWidget {
  final Set<int> selectedDays;
  final ValueChanged<Set<int>> onChanged;
  const _WeekdaySelector({required this.selectedDays, required this.onChanged});

  static const _days = [
    (DateTime.monday, 'Mon', 'M'),
    (DateTime.tuesday, 'Tue', 'T'),
    (DateTime.wednesday, 'Wed', 'W'),
    (DateTime.thursday, 'Thu', 'T'),
    (DateTime.friday, 'Fri', 'F'),
    (DateTime.saturday, 'Sat', 'S'),
    (DateTime.sunday, 'Sun', 'S'),
  ];

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final isWeekdays = selectedDays.length == 5 &&
        selectedDays.containsAll(const [1, 2, 3, 4, 5]);
    final isWeekend =
        selectedDays.length == 2 && selectedDays.containsAll(const [6, 7]);
    final isAllDays = selectedDays.length == 7;

    Widget shortcut(String label, bool active, Set<int> target) => InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            selectionHaptic();
            onChanged(Set<int>.from(target));
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: active ? kAccent.withOpacity(0.22) : on.withOpacity(0.06),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: active ? kAccent.withOpacity(0.75) : on.withOpacity(0.1),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: active ? kAccent : on.withOpacity(0.75),
              ),
            ),
          ),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      LayoutBuilder(builder: (ctx, box) {
        final chipSize = ((box.maxWidth - 36) / 7).clamp(32.0, 42.0).toDouble();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: _days.map((d) {
            final sel = selectedDays.contains(d.$1);
            return Semantics(
              button: true,
              selected: sel,
              label: d.$2,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  selectionHaptic();
                  final next = Set<int>.from(selectedDays);
                  if (sel) {
                    next.remove(d.$1);
                  } else {
                    next.add(d.$1);
                  }
                  onChanged(next);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  width: chipSize,
                  height: chipSize,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color:
                        sel ? kAccent.withOpacity(0.26) : on.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: sel ? kAccent : on.withOpacity(0.1),
                      width: sel ? 1.6 : 1,
                    ),
                  ),
                  child: Text(
                    d.$3,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: sel ? FontWeight.w800 : FontWeight.w600,
                      color: sel ? kAccent : on.withOpacity(0.72),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        );
      }),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 6, children: [
        shortcut('Weekdays', isWeekdays, const {1, 2, 3, 4, 5}),
        shortcut('Weekend', isWeekend, const {6, 7}),
        shortcut('All days', isAllDays, const {1, 2, 3, 4, 5, 6, 7}),
      ]),
    ]);
  }
}

Future<void> showHabitSheet(BuildContext context, {Habit? habit}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _HabitFormSheet(habit: habit),
  );
}

class _HabitFormSheet extends StatefulWidget {
  final Habit? habit;
  const _HabitFormSheet({this.habit});

  @override
  State<_HabitFormSheet> createState() => _HabitFormSheetState();
}

class _HabitFormSheetState extends State<_HabitFormSheet> {
  late final TextEditingController _nameCtl;
  late final TextEditingController _countTargetCtl;
  late final TextEditingController _countStepCtl;
  late final TextEditingController _countUnitCtl;
  late final TextEditingController _timeMinCtl;
  late final TextEditingController _timeSecCtl;

  late String _iconKey;
  late bool _isTarget; // false = binary, true = target
  late String _targetMode; // 'count' | 'time'
  late bool _everyDay;
  late Set<int> _weekdays;
  late bool _reminderEnabled;
  late TimeOfDay _reminderTime;
  bool _permissionDenied = false;

  @override
  void initState() {
    super.initState();
    final h = widget.habit;
    _nameCtl = TextEditingController(text: h?.name ?? '');
    _iconKey = h?.iconKey ?? 'water';
    _isTarget = h != null && !h.isBinary;
    _targetMode = h != null && h.isTime ? 'time' : 'count';

    final initCountTarget =
        (h != null && h.isCount && h.target > 0) ? h.target : 8;
    final initCountStep = (h != null && h.isCount && h.step > 0) ? h.step : 1;
    final initUnit = h != null && h.isCount ? h.unit : '';

    final initTimeSecs =
        (h != null && h.isTime && h.target > 0) ? h.target : 900;
    _countTargetCtl = TextEditingController(text: '$initCountTarget');
    _countStepCtl = TextEditingController(text: '$initCountStep');
    _countUnitCtl = TextEditingController(text: initUnit);
    _timeMinCtl = TextEditingController(text: '${initTimeSecs ~/ 60}');
    _timeSecCtl = TextEditingController(
        text: (initTimeSecs % 60).toString().padLeft(2, '0'));

    _everyDay = h == null || h.isEveryDay;
    _weekdays =
        h == null || h.isEveryDay ? {1, 2, 3, 4, 5} : Set<int>.from(h.weekdays);

    _reminderEnabled = h?.reminderEnabled ?? false;
    final remMin = h?.reminderMinutes ?? store.nTime['habit'] ?? 480;
    _reminderTime = TimeOfDay(hour: remMin ~/ 60, minute: remMin % 60);
    _permissionDenied = _reminderEnabled && !notifier.allowed.value;
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    _countTargetCtl.dispose();
    _countStepCtl.dispose();
    _countUnitCtl.dispose();
    _timeMinCtl.dispose();
    _timeSecCtl.dispose();
    super.dispose();
  }

  int? get _parsedCountTarget {
    final v = int.tryParse(_countTargetCtl.text.trim());
    return (v != null && v > 0) ? v : null;
  }

  int? get _parsedCountStep {
    final v = int.tryParse(_countStepCtl.text.trim());
    return (v != null && v > 0) ? v : null;
  }

  int? get _parsedTimeSeconds {
    final mTxt = _timeMinCtl.text.trim();
    final sTxt = _timeSecCtl.text.trim();
    if (mTxt.isEmpty && sTxt.isEmpty) return null;
    final m = int.tryParse(mTxt.isEmpty ? '0' : mTxt);
    final s = int.tryParse(sTxt.isEmpty ? '0' : sTxt);
    if (m == null || s == null || m < 0 || s < 0 || s > 59) return null;
    final total = m * 60 + s;
    return total > 0 ? total : null;
  }

  String? get _validationError {
    if (_nameCtl.text.trim().isEmpty) return 'Enter a habit name';
    if (_isTarget) {
      if (_targetMode == 'count') {
        final t = _parsedCountTarget;
        final st = _parsedCountStep;
        if (t == null) return 'Daily target must be at least 1';
        if (st == null) return 'Amount per tap must be at least 1';
      } else {
        if (_parsedTimeSeconds == null) {
          return 'Enter valid minutes and seconds (0–59), greater than 0s';
        }
      }
    }
    if (!_everyDay && _weekdays.isEmpty) return 'Select at least one weekday';
    return null;
  }

  Future<void> _pickIcon() async {
    final picked = await showHabitIconPicker(context, selectedKey: _iconKey);
    if (picked != null && mounted) {
      setState(() => _iconKey = picked);
    }
  }

  Future<void> _toggleReminder(bool value) async {
    if (!value) {
      setState(() {
        _reminderEnabled = false;
        _permissionDenied = false;
      });
      return;
    }
    await notifier.refreshPermission();
    var ok = notifier.allowed.value;
    if (!ok) {
      ok = await notifier.requestPermission();
    }
    if (!mounted) return;
    setState(() {
      _reminderEnabled = ok;
      _permissionDenied = !ok;
    });
  }

  Future<void> _pickReminderTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _reminderTime,
    );
    if (picked != null && mounted) {
      setState(() => _reminderTime = picked);
    }
  }

  void _save() {
    if (_validationError != null) return;
    final cleanName = _nameCtl.text.trim();
    final type = !_isTarget ? 'binary' : _targetMode;
    final target = !_isTarget
        ? 1
        : (_targetMode == 'count' ? _parsedCountTarget! : _parsedTimeSeconds!);
    final step = (_isTarget && _targetMode == 'count') ? _parsedCountStep! : 1;
    final unit =
        (_isTarget && _targetMode == 'count') ? _countUnitCtl.text.trim() : '';
    final weekdays = _everyDay ? <int>[] : (_weekdays.toList()..sort());
    final remMinutes = _reminderEnabled
        ? _reminderTime.hour * 60 + _reminderTime.minute
        : null;

    final existing = widget.habit;
    if (existing == null) {
      store.addHabit(Habit(
        id: newId(),
        name: cleanName,
        iconKey: _iconKey,
        type: type,
        target: target,
        step: step,
        unit: unit,
        weekdays: weekdays,
        reminderEnabled: _reminderEnabled,
        reminderMinutes: remMinutes,
        created: dayKey(DateTime.now()),
      ));
    } else {
      existing.name = cleanName;
      existing.iconKey = _iconKey;
      existing.type = type;
      existing.target = target;
      existing.step = step;
      existing.unit = unit;
      existing.weekdays = Habit._normalizeWeekdays(weekdays);
      existing.reminderEnabled = _reminderEnabled;
      existing.reminderMinutes = remMinutes;
      final promote = existing.progress.entries
          .where((e) => e.value >= target)
          .map((e) => e.key)
          .toList();
      for (final k in promote) {
        existing.progress.remove(k);
        if (!existing.days.contains(k)) existing.days.add(k);
      }
      store.updateHabit(existing);
    }
    Navigator.pop(context);
  }

  Future<void> _delete() async {
    final habit = widget.habit;
    if (habit == null) return;
    if (await confirmAndDeleteHabit(context, habit) && mounted) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final isEdit = widget.habit != null;
    final valid = _validationError == null;

    Widget chipBtn({
      required String label,
      required bool selected,
      required VoidCallback onTap,
      IconData? icon,
    }) =>
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () {
              selectionHaptic();
              onTap();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
              decoration: BoxDecoration(
                color:
                    selected ? kAccent.withOpacity(0.24) : on.withOpacity(0.06),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? kAccent : on.withOpacity(0.1),
                  width: selected ? 1.5 : 1,
                ),
              ),
              child:
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (icon != null) ...[
                  Icon(icon,
                      size: 16,
                      color: selected ? kAccent : on.withOpacity(0.7)),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: selected ? kAccent : on.withOpacity(0.78),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        );

    return keyboardAwareSheet(
      context,
      Glass(
        radius: 28,
        opacity: isDark(context) ? 0.2 : 0.94,
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(isEdit ? 'Edit habit' : 'New habit',
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: on)),
                ),
                IconButton(
                  tooltip: 'Close',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close_rounded, color: on.withOpacity(0.72)),
                ),
              ]),
              const SizedBox(height: 10),
              Flexible(
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _nameCtl,
                          textCapitalization: TextCapitalization.sentences,
                          onChanged: (_) => setState(() {}),
                          decoration:
                              deco(context, 'Habit name (e.g. Drink water)')
                                  .copyWith(isDense: true),
                        ),
                        const SizedBox(height: 10),
                        InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: _pickIcon,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: on.withOpacity(0.06),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: on.withOpacity(0.09)),
                            ),
                            child: Row(children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: kHabit.withOpacity(0.18),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(habitIconData(_iconKey),
                                    color: kHabit, size: 21),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text('Choose Icon',
                                          style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700,
                                              color: on)),
                                      Text(habitIconLabel(_iconKey),
                                          style: TextStyle(
                                              fontSize: 11.5,
                                              color: on.withOpacity(0.6))),
                                    ]),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: kAccent.withOpacity(0.18),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Text('Choose',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: kAccent)),
                              ),
                            ]),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text('Tracking type',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: on.withOpacity(0.72))),
                        const SizedBox(height: 6),
                        Row(children: [
                          chipBtn(
                            label: 'Binary',
                            icon: Icons.check_circle_outline_rounded,
                            selected: !_isTarget,
                            onTap: () => setState(() => _isTarget = false),
                          ),
                          const SizedBox(width: 8),
                          chipBtn(
                            label: 'Target',
                            icon: Icons.track_changes_rounded,
                            selected: _isTarget,
                            onTap: () => setState(() => _isTarget = true),
                          ),
                        ]),
                        if (_isTarget) ...[
                          const SizedBox(height: 10),
                          Row(children: [
                            chipBtn(
                              label: 'Count',
                              icon: Icons.plus_one_rounded,
                              selected: _targetMode == 'count',
                              onTap: () =>
                                  setState(() => _targetMode = 'count'),
                            ),
                            const SizedBox(width: 8),
                            chipBtn(
                              label: 'Time',
                              icon: Icons.timer_outlined,
                              selected: _targetMode == 'time',
                              onTap: () => setState(() => _targetMode = 'time'),
                            ),
                          ]),
                          const SizedBox(height: 10),
                          if (_targetMode == 'count') ...[
                            Row(children: [
                              Expanded(
                                child: TextField(
                                  controller: _countTargetCtl,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(5),
                                  ],
                                  onChanged: (_) => setState(() {}),
                                  decoration:
                                      deco(context, 'Daily target').copyWith(
                                    isDense: true,
                                    errorText:
                                        _countTargetCtl.text.isNotEmpty &&
                                                _parsedCountTarget == null
                                            ? 'Min 1'
                                            : null,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: _countStepCtl,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(4),
                                  ],
                                  onChanged: (_) => setState(() {}),
                                  decoration: deco(context, 'Per tap').copyWith(
                                    isDense: true,
                                    errorText: _countStepCtl.text.isNotEmpty &&
                                            _parsedCountStep == null
                                        ? 'Min 1'
                                        : null,
                                  ),
                                ),
                              ),
                            ]),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _countUnitCtl,
                              onChanged: (_) => setState(() {}),
                              decoration: deco(context,
                                      'Unit (optional, e.g. pages, glasses, km)')
                                  .copyWith(isDense: true),
                            ),
                          ] else ...[
                            Row(children: [
                              Expanded(
                                child: TextField(
                                  controller: _timeMinCtl,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(3),
                                  ],
                                  onChanged: (_) => setState(() {}),
                                  decoration: deco(context, 'Minutes')
                                      .copyWith(isDense: true),
                                ),
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 8),
                                child: Text(':',
                                    style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w800)),
                              ),
                              Expanded(
                                child: TextField(
                                  controller: _timeSecCtl,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(2),
                                  ],
                                  onChanged: (_) => setState(() {}),
                                  decoration: deco(context, 'Seconds (0–59)')
                                      .copyWith(isDense: true),
                                ),
                              ),
                            ]),
                            if (_parsedTimeSeconds == null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                    'Enter a positive duration with seconds 0–59.',
                                    style:
                                        TextStyle(fontSize: 11.5, color: kBad)),
                              ),
                          ],
                        ],
                        const SizedBox(height: 12),
                        Text('Repeat',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: on.withOpacity(0.72))),
                        const SizedBox(height: 6),
                        Row(children: [
                          chipBtn(
                            label: 'Every day',
                            selected: _everyDay,
                            onTap: () => setState(() => _everyDay = true),
                          ),
                          const SizedBox(width: 8),
                          chipBtn(
                            label: 'Selected weekdays',
                            selected: !_everyDay,
                            onTap: () => setState(() {
                              _everyDay = false;
                              if (_weekdays.isEmpty)
                                _weekdays = {1, 2, 3, 4, 5};
                            }),
                          ),
                        ]),
                        if (!_everyDay) ...[
                          const SizedBox(height: 10),
                          _WeekdaySelector(
                            selectedDays: _weekdays,
                            onChanged: (next) =>
                                setState(() => _weekdays = next),
                          ),
                          if (_weekdays.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text('Pick at least one day.',
                                  style:
                                      TextStyle(fontSize: 11.5, color: kBad)),
                            ),
                        ],
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: on.withOpacity(0.05),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(children: [
                                  Icon(
                                    _reminderEnabled
                                        ? Icons.notifications_active_rounded
                                        : Icons.notifications_none_rounded,
                                    size: 20,
                                    color: _reminderEnabled
                                        ? kAccent
                                        : on.withOpacity(0.6),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text('Daily reminder',
                                        style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: on)),
                                  ),
                                  if (_reminderEnabled)
                                    InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: _pickReminderTime,
                                      child: Container(
                                        margin: const EdgeInsets.only(right: 6),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: kAccent.withOpacity(0.18),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          _reminderTime.format(context),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: kAccent,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Switch(
                                    value: _reminderEnabled,
                                    activeTrackColor: kAccent,
                                    onChanged: _toggleReminder,
                                  ),
                                ]),
                                if (_permissionDenied)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                        top: 4, bottom: 6),
                                    child: Row(children: [
                                      const Expanded(
                                        child: Text(
                                          'Notifications are blocked. Allow them in Settings to schedule reminders.',
                                          style: TextStyle(
                                              fontSize: 11.5, color: kBad),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: openAppSettings,
                                        child: const Text('Settings'),
                                      ),
                                    ]),
                                  ),
                              ]),
                        ),
                        const SizedBox(height: 6),
                      ]),
                ),
              ),
              const SizedBox(height: 12),
              if (isEdit) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: kBad,
                      side: BorderSide(color: kBad.withOpacity(0.5)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _delete,
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('Delete habit'),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: kAccent,
                    disabledBackgroundColor: on.withOpacity(0.14),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: valid ? _save : null,
                  child: Text(
                    isEdit ? 'Save changes' : 'Add Habit',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: valid ? Colors.white : on.withOpacity(0.45),
                    ),
                  ),
                ),
              ),
            ]),
      ),
    );
  }
}

// ───────────────────────── assignments ─────────────────────────
class AssignmentTile extends StatelessWidget {
  final Assignment a;
  final bool swipe;
  const AssignmentTile({super.key, required this.a, this.swipe = false});

  @override
  Widget build(BuildContext context) {
    final card = _card(context);
    if (!swipe) return card;
    return Dismissible(
      key: ValueKey('swipe_${a.id}'),
      direction: DismissDirection.horizontal,
      dismissThresholds: const {
        DismissDirection.startToEnd: 0.35,
        DismissDirection.endToStart: 0.35,
      },
      confirmDismiss: (dir) async {
        if (dir == DismissDirection.startToEnd) {
          // swipe right: toggle done, the card stays in place
          selectionHaptic();
          a.done = !a.done;
          store.updateAssignment(a);
          return false;
        }
        return true;
      },
      onDismissed: (_) => store.deleteAssignment(a.id),
      background: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 26),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        decoration: BoxDecoration(
          color: kHabit.withOpacity(0.22),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Icon(a.done ? Icons.undo_rounded : Icons.check_rounded,
            color: kHabit),
      ),
      secondaryBackground: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 26),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        decoration: BoxDecoration(
          color: kBad.withOpacity(0.22),
          borderRadius: BorderRadius.circular(24),
        ),
        child: const Icon(Icons.delete_outline_rounded, color: kBad),
      ),
      child: card,
    );
  }

  Widget _card(BuildContext context) {
    final on = onSurf(context);
    final c = typeColor(a.type);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Glass(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        onTap: () => showAssignmentDetails(context, a),
        child: Row(children: [
          Container(
            width: 54,
            height: 58,
            decoration: BoxDecoration(
              color: c.withOpacity(0.18),
              borderRadius: BorderRadius.circular(16),
            ),
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(DateFormat('d').format(a.date),
                  style: TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w800, color: c)),
              Text(DateFormat('MMM').format(a.date).toUpperCase(),
                  style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w700, color: c)),
            ]),
          ),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeOutCubic,
                maxLines: null,
                overflow: TextOverflow.visible,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: on.withOpacity(a.done ? 0.5 : 1),
                  decoration: a.done ? TextDecoration.lineThrough : null,
                ),
                child: Text(a.title),
              ),
              if (a.subject.isNotEmpty)
                Text(a.subject,
                    softWrap: true,
                    style: TextStyle(fontSize: 13, color: on.withOpacity(0.6))),
              const SizedBox(height: 6),
              Row(children: [
                Pill(a.type, c),
                const SizedBox(width: 8),
                Text(rel(a.date),
                    style: TextStyle(fontSize: 12, color: on.withOpacity(0.6))),
              ]),
            ]),
          ),
          Column(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                switchInCurve: Curves.easeOutBack,
                transitionBuilder: (child, anim) => ScaleTransition(
                  scale: anim,
                  child: FadeTransition(opacity: anim, child: child),
                ),
                child: Icon(
                  a.done
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  key: ValueKey(a.done),
                  color: a.done ? kHabit : on.withOpacity(0.5),
                ),
              ),
              onPressed: () {
                a.done = !a.done;
                store.updateAssignment(a);
              },
            ),
          ]),
        ]),
      ),
    );
  }
}

Future<void> showAssignmentSheet(BuildContext context,
    {Assignment? a, DateTime? date}) {
  final subject = TextEditingController(
      text:
          a == null ? '' : (a.subject.trim().isNotEmpty ? a.subject : a.title));
  final faculty = TextEditingController(text: a?.faculty ?? '');
  final classroom = TextEditingController(text: a?.classroom ?? '');
  String type = a?.type ?? 'Assignment';
  String priority = a?.priority ?? 'low';
  String startTime = a?.startTime ?? '';
  String endTime = a?.endTime ?? '';
  final legacyExamTime = a?.examTime ?? '';
  bool clearLegacyTime = false;
  DateTime d = a?.date ?? date ?? DateTime.now();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      Future<void> editTimeRange() async {
        await showDialog<void>(
          context: ctx,
          builder: (dialogContext) => StatefulBuilder(
            builder: (dialogContext, setDialog) {
              Future<void> pickTime(bool isStart) async {
                final value = isStart ? startTime : endTime;
                final picked = await showTimePicker(
                  context: dialogContext,
                  initialTime: value.isEmpty
                      ? TimeOfDay(hour: isStart ? 9 : 10, minute: 0)
                      : _parseExamTime(value),
                );
                if (picked == null) return;
                final stored =
                    '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
                set(() {
                  if (isStart) {
                    startTime = stored;
                  } else {
                    endTime = stored;
                  }
                  clearLegacyTime = false;
                });
                setDialog(() {});
              }

              Widget timePickerButton(
                      String label, String value, bool isStart) =>
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => pickTime(isStart),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Row(children: [
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(label,
                                    maxLines: 1,
                                    style: const TextStyle(fontSize: 11)),
                                Text(
                                  value.isEmpty
                                      ? 'Optional'
                                      : _formatExamTime(value),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700),
                                ),
                              ]),
                        ),
                        const Icon(Icons.access_time_rounded, size: 16),
                      ]),
                    ),
                  );

              return AlertDialog(
                title: const Text('Optional time range'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    timePickerButton('Start', startTime, true),
                    const SizedBox(width: 8),
                    timePickerButton('End', endTime, false),
                  ]),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () {
                        set(() {
                          startTime = '';
                          endTime = '';
                          clearLegacyTime = true;
                        });
                        setDialog(() {});
                      },
                      child: const Text('Clear times'),
                    ),
                  ),
                ]),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Done'),
                  ),
                ],
              );
            },
          ),
        );
      }

      final timeLabel = taskTimeRange(
        startTime,
        endTime,
        legacy: clearLegacyTime ? '' : legacyExamTime,
      );
      final roomInput = SizedBox(
        height: 64,
        child: TextField(
          controller: classroom,
          textCapitalization: TextCapitalization.words,
          decoration: deco(ctx, 'Room Number').copyWith(
            isDense: true,
            hintText: 'Optional',
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide:
                  BorderSide(color: onSurf(ctx).withValues(alpha: 0.22)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide:
                  BorderSide(color: onSurf(ctx).withValues(alpha: 0.22)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: kAccent, width: 1.5),
            ),
          ),
        ),
      );
      final timeInput = SizedBox(
        height: 64,
        child: OutlinedButton(
          key: const ValueKey('task_time_range'),
          onPressed: editTimeRange,
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            side: BorderSide(color: onSurf(ctx).withValues(alpha: 0.22)),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          child: Row(children: [
            const Icon(Icons.access_time_rounded, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text('Time range',
                        maxLines: 1,
                        style: TextStyle(
                            fontSize: 11,
                            color: onSurf(ctx).withValues(alpha: 0.7))),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(timeLabel.isEmpty ? 'Optional' : timeLabel,
                          maxLines: 1,
                          softWrap: false,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w700)),
                    ),
                  ]),
            ),
          ]),
        ),
      );
      return keyboardAwareSheet(
        ctx,
        Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a == null ? 'New entry' : 'Edit entry',
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: onSurf(ctx))),
                  const SizedBox(height: 16),
                  TextField(
                      controller: subject,
                      textCapitalization: TextCapitalization.words,
                      decoration: deco(ctx, 'Subject Name *')),
                  const SizedBox(height: 12),
                  TextField(
                      controller: faculty,
                      textCapitalization: TextCapitalization.words,
                      decoration: deco(ctx, 'Subject Faculty (optional)')),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(
                            value: 'Assignment',
                            label: Text('Assignment'),
                            icon: Icon(Icons.edit_note_rounded)),
                        ButtonSegment(
                            value: 'Exam',
                            label: Text('Exam'),
                            icon: Icon(Icons.school_rounded)),
                      ],
                      selected: {type},
                      onSelectionChanged: (s) => set(() => type = s.first),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (MediaQuery.sizeOf(ctx).width < 380) ...[
                    timeInput,
                    const SizedBox(height: 10),
                    roomInput,
                  ] else
                    Row(children: [
                      Expanded(child: timeInput),
                      const SizedBox(width: 10),
                      Expanded(child: roomInput),
                    ]),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                      icon: const Icon(Icons.event_rounded),
                      label: Text(DateFormat('EEE, d MMM yyyy').format(d)),
                      onPressed: () async {
                        final p = await showDatePicker(
                          context: ctx,
                          initialDate: d,
                          firstDate: DateTime(2020),
                          lastDate: DateTime(2100),
                        );
                        if (p != null) set(() => d = p);
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('Task Priority',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: onSurf(ctx))),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: const ['high', 'medium', 'low'].map((value) {
                      final label = switch (value) {
                        'high' => 'High',
                        'medium' => 'Medium',
                        _ => 'Low',
                      };
                      final color = switch (value) {
                        'high' => Color(0xFFEF4444),
                        'medium' => Color(0xFFEAB308),
                        _ => Color(0xFF9CA3AF),
                      };
                      return ChoiceChip(
                        label: Text(label),
                        avatar: CircleAvatar(radius: 5, backgroundColor: color),
                        selected: priority == value,
                        selectedColor: color.withValues(alpha: 0.24),
                        onSelected: (_) => set(() => priority = value),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: kAccent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: () {
                        if (subject.text.trim().isEmpty) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(
                                content: Text('Enter a subject name.')),
                          );
                          return;
                        }
                        if (a == null) {
                          store.addAssignment(Assignment(
                            id: newId(),
                            title: subject.text.trim(),
                            subject: subject.text.trim(),
                            type: type,
                            date: d,
                            faculty: faculty.text.trim(),
                            priority: priority,
                            classroom: classroom.text.trim(),
                            startTime: startTime,
                            endTime: endTime,
                          ));
                        } else {
                          a.subject = subject.text.trim();
                          a.faculty = faculty.text.trim();
                          a.priority = priority;
                          a.type = type;
                          a.date = d;
                          a.classroom = classroom.text.trim();
                          a.startTime = startTime;
                          a.endTime = endTime;
                          if (clearLegacyTime) a.examTime = '';
                          store.updateAssignment(a);
                        }
                        Navigator.pop(ctx);
                      },
                      child: Text(
                        a == null ? 'Add' : 'Save changes',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ]),
          ),
        ),
      );
    }),
  ).whenComplete(() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      subject.dispose();
      faculty.dispose();
      classroom.dispose();
    });
  });
}

TimeOfDay _parseExamTime(String value) {
  final parts = value.split(':');
  if (parts.length != 2) return const TimeOfDay(hour: 9, minute: 0);
  return TimeOfDay(
    hour: (int.tryParse(parts[0]) ?? 9).clamp(0, 23),
    minute: (int.tryParse(parts[1]) ?? 0).clamp(0, 59),
  );
}

String _formatExamTime(String value) {
  final parts = value.split(':');
  if (parts.length != 2) return value;
  final hour = int.tryParse(parts[0]);
  final minute = int.tryParse(parts[1]);
  if (hour == null ||
      minute == null ||
      hour < 0 ||
      hour > 23 ||
      minute < 0 ||
      minute > 59) {
    return value;
  }
  return DateFormat('hh:mm a').format(DateTime(2000, 1, 1, hour, minute));
}

String taskTimeRange(String start, String end, {String legacy = ''}) {
  start = start.trim();
  end = end.trim();
  if (start.isNotEmpty && end.isNotEmpty) {
    return '${_formatExamTime(start)} – ${_formatExamTime(end)}';
  }
  if (start.isNotEmpty) return _formatExamTime(start);
  if (end.isNotEmpty) return _formatExamTime(end);
  // Keep displaying the single examination time stored by older versions.
  return legacy.isNotEmpty ? _formatExamTime(legacy) : '';
}

String assignmentTimeLabel(Assignment assignment) => taskTimeRange(
      assignment.startTime,
      assignment.endTime,
      legacy: assignment.examTime,
    );

class _AssignmentSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<Assignment> items;
  final bool swipe;
  final bool completed;

  const _AssignmentSection({
    super.key,
    required this.title,
    required this.icon,
    required this.items,
    required this.swipe,
    this.completed = false,
  });

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Glass(
        radius: 22,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 18, color: kAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w800, color: on)),
            ),
            Text('${items.length}',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: on.withValues(alpha: 0.58))),
          ]),
          const SizedBox(height: 10),
          for (var index = 0; index < items.length; index++)
            Reveal(
              id: 'assignment-task-${items[index].id}',
              index: index,
              child: _AssignmentTaskCard(
                key: ValueKey('task_${items[index].id}'),
                assignment: items[index],
                swipe: swipe,
                completed: completed,
              ),
            ),
        ]),
      ),
    );
  }
}

class _AssignmentTaskCard extends StatelessWidget {
  final Assignment assignment;
  final bool swipe;
  final bool completed;

  const _AssignmentTaskCard({
    super.key,
    required this.assignment,
    required this.swipe,
    required this.completed,
  });

  @override
  Widget build(BuildContext context) {
    final card = _buildCard(context);
    if (!swipe) return card;
    return Dismissible(
      key: ValueKey('task_swipe_${assignment.id}'),
      direction: DismissDirection.horizontal,
      dismissThresholds: const {
        DismissDirection.startToEnd: 0.35,
        DismissDirection.endToStart: 0.35,
      },
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          selectionHaptic();
          assignment.done = !assignment.done;
          store.updateAssignment(assignment);
          return false;
        }
        return true;
      },
      onDismissed: (_) => store.deleteAssignment(assignment.id),
      background: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 18),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: kHabit.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Icon(assignment.done ? Icons.undo_rounded : Icons.check_rounded,
            color: kHabit),
      ),
      secondaryBackground: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: kBad.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(18),
        ),
        child: const Icon(Icons.delete_outline_rounded, color: kBad),
      ),
      child: card,
    );
  }

  Widget _buildCard(BuildContext context) {
    final on = onSurf(context);
    final muted = on.withValues(alpha: completed ? 0.58 : 0.9);
    final locationAndTime = <String>[];
    if (assignment.classroom.trim().isNotEmpty) {
      locationAndTime.add('Room ${assignment.classroom.trim()}');
    }
    final time = assignmentTimeLabel(assignment);
    if (time.isNotEmpty) locationAndTime.add(time);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Glass(
        key: ValueKey('assignment_card_${assignment.id}'),
        radius: 18,
        padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
        // Press-scale animation was being started as vertical drags began,
        // causing visible flicker while scrolling the task list.
        animatePress: false,
        onTap: () => showAssignmentDetails(context, assignment),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Container(
            width: 4,
            height: 58,
            decoration: BoxDecoration(
              color: taskPriorityColor(assignment.priority),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: assignmentHeading(assignment),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: muted,
                      decoration: completed ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  if (assignment.faculty.trim().isNotEmpty)
                    TextSpan(
                      text: '  ·  ${assignment.faculty.trim()}',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w400,
                          color: on.withValues(alpha: 0.58)),
                    ),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (locationAndTime.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(locationAndTime.join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5, color: on.withValues(alpha: 0.68))),
                ),
              const SizedBox(height: 5),
              Row(children: [
                Pill(assignment.type, typeColor(assignment.type)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                      DateFormat('EEE, d MMM yyyy').format(assignment.date),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5, color: on.withValues(alpha: 0.62))),
                ),
              ]),
            ]),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: completed ? 'Reset completion' : 'Mark complete',
            icon: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Icon(
                assignment.done
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                key: ValueKey(assignment.done),
                color: assignment.done ? kHabit : on.withValues(alpha: 0.5),
              ),
            ),
            onPressed: () {
              assignment.done = !assignment.done;
              store.updateAssignment(assignment);
            },
          ),
        ]),
      ),
    );
  }
}

class AssignmentsPage extends StatefulWidget {
  const AssignmentsPage({super.key});
  @override
  State<AssignmentsPage> createState() => _AssignmentsPageState();
}

class _AssignmentsPageState extends State<AssignmentsPage> {
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, assignmentsFilter]),
      builder: (c, _) {
        final filter = assignmentsFilter.value;
        final all = store.sorted
            .where((a) => filter == 'All' || a.type == filter)
            .toList();
        final upcoming = all.where((a) => !a.done).toList();
        // Assignment records do not currently store a completion timestamp, so
        // keep the existing stable due-date order instead of inventing one.
        final done = all.where((a) => a.done).toList();
        final upcomingAssignments = upcoming
            .where((assignment) => assignment.type == 'Assignment')
            .toList();
        final upcomingExams =
            upcoming.where((assignment) => assignment.type == 'Exam').toList();
        final completedAssignments = done
            .where((assignment) => assignment.type == 'Assignment')
            .toList();
        final completedExams =
            done.where((assignment) => assignment.type == 'Exam').toList();
        final completed = filter == 'All'
            ? done
            : filter == 'Exam'
                ? completedExams
                : completedAssignments;
        return Stack(children: [
          Positioned.fill(
            child: RevealList(
              page: 'asg',
              padding: const EdgeInsets.only(bottom: 190),
              children: [
                PageHeader(
                  title: 'Assignments',
                  subtitle: 'Exams & deadlines by date',
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                  child: Wrap(
                    spacing: 8,
                    children: ['All', 'Exam', 'Assignment'].map((f) {
                      return ChoiceChip(
                        label: Text(f == 'All' ? 'All' : '${f}s'),
                        selected: filter == f,
                        selectedColor: kAccent.withOpacity(0.35),
                        onSelected: (_) => assignmentsFilter.value = f,
                      );
                    }).toList(),
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeInOutCubic,
                  alignment: Alignment.topCenter,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 210),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.025),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                    child: Column(
                      key: ValueKey('assignment_sections_$filter'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if ((filter == 'All' || filter == 'Assignment') &&
                            upcomingAssignments.isNotEmpty)
                          _AssignmentSection(
                            key: const ValueKey('upcoming_assignments'),
                            title: 'Upcoming Assignments',
                            icon: Icons.edit_note_rounded,
                            items: upcomingAssignments,
                            swipe: store.swipeActions,
                          ),
                        if ((filter == 'All' || filter == 'Exam') &&
                            upcomingExams.isNotEmpty)
                          _AssignmentSection(
                            key: const ValueKey('upcoming_exams'),
                            title: 'Upcoming Exams',
                            icon: Icons.school_rounded,
                            items: upcomingExams,
                            swipe: store.swipeActions,
                          ),
                        if (completed.isNotEmpty)
                          _AssignmentSection(
                            key: const ValueKey('completed_tasks'),
                            title: filter == 'All'
                                ? 'Completed'
                                : filter == 'Exam'
                                    ? 'Completed Exams'
                                    : 'Completed Assignments',
                            icon: Icons.check_circle_outline_rounded,
                            items: completed,
                            swipe: store.swipeActions,
                            completed: true,
                          ),
                        if (all.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 20),
                            child: EmptyCard(Icons.event_note_rounded,
                                'Nothing here yet. Tap + to add an exam or assignment.'),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            right: 20,
            bottom: MediaQuery.paddingOf(c).bottom + 16,
            child: FabButton(
                icon: Icons.add_rounded, onTap: () => showAssignmentSheet(c)),
          ),
        ]);
      },
    );
  }
}

// ───────────────────────── calendar ─────────────────────────
enum CalendarDayKind { none, assignment, exam, combined }

CalendarDayKind calendarDayKind(
    DateTime day, Iterable<Assignment> assignments) {
  var hasAssignment = false;
  var hasExam = false;
  for (final assignment in assignments) {
    if (assignment.done || !sameDay(assignment.date, day)) continue;
    if (assignment.type == 'Assignment') hasAssignment = true;
    if (assignment.type == 'Exam') hasExam = true;
  }
  if (hasAssignment && hasExam) return CalendarDayKind.combined;
  if (hasExam) return CalendarDayKind.exam;
  if (hasAssignment) return CalendarDayKind.assignment;
  return CalendarDayKind.none;
}

class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key});
  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  DateTime focused = DateTime.now();
  DateTime selected = DateTime.now();

  Widget _calendarDayCell(BuildContext context, DateTime day,
      {bool selected = false, bool today = false}) {
    final on = onSurf(context);
    final kind = calendarDayKind(day, store.assignments);
    final gradient = switch (kind) {
      CalendarDayKind.assignment => const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2E6FA8), Color(0xFF357BB8)],
        ),
      CalendarDayKind.exam => const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFB8424E), Color(0xFFC14B58)],
        ),
      CalendarDayKind.combined => const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFD4A437), Color(0xFFE0B54D)],
        ),
      CalendarDayKind.none => null,
    };
    final foreground = switch (kind) {
      CalendarDayKind.assignment || CalendarDayKind.exam => Colors.white,
      CalendarDayKind.combined => const Color(0xFF30220A),
      CalendarDayKind.none => selected ? Colors.white : on,
    };
    final borderColor = selected
        ? kAccent
        : today
            ? kAccent.withValues(alpha: 0.8)
            : on.withValues(alpha: 0.14);
    return Container(
      key: ValueKey('calendar_day_${dayKey(day)}'),
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: kind == CalendarDayKind.none
            ? selected
                ? kAccent
                : on.withValues(alpha: isDark(context) ? 0.07 : 0.06)
            : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: borderColor,
          width: selected
              ? 2
              : today
                  ? 1.4
                  : 0.7,
        ),
      ),
      child: Text('${day.day}',
          style: TextStyle(
              color: foreground,
              fontSize: 13,
              fontWeight: selected || kind != CalendarDayKind.none
                  ? FontWeight.w800
                  : FontWeight.w400)),
    );
  }

  Widget legend(String text, Color background, Color foreground) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: foreground.withValues(alpha: 0.65)),
          ),
        ),
        const SizedBox(width: 6),
        Text(text,
            style: TextStyle(
                fontSize: 12.5, color: onSurf(context).withValues(alpha: 0.7))),
      ]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final on = onSurf(c);
        // Keep completed records visible for historical inspection, while only
        // active records determine a date's heatmap colour and overload state.
        final dayAssign =
            store.sorted.where((a) => sameDay(a.date, selected)).toList();
        return RevealList(
          page: 'cal',
          padding: const EdgeInsets.only(bottom: 130),
          children: [
            const PageHeader(
                title: 'Calendar', subtitle: 'Exams, assignments & habits'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Glass(
                padding: const EdgeInsets.fromLTRB(6, 8, 6, 10),
                child: TableCalendar<Object>(
                  firstDay: DateTime.utc(2020, 1, 1),
                  lastDay: DateTime.utc(2100, 12, 31),
                  focusedDay: focused,
                  rowHeight: 48,
                  sixWeekMonthsEnforced: true,
                  pageAnimationDuration: const Duration(milliseconds: 300),
                  pageAnimationCurve: Curves.easeInOutCubic,
                  startingDayOfWeek: StartingDayOfWeek.monday,
                  selectedDayPredicate: (d) => isSameDay(selected, d),
                  onDaySelected: (s, f) => setState(() {
                    selected = s;
                    focused = f;
                  }),
                  onPageChanged: (f) => focused = f,
                  eventLoader: (day) => store.assignments
                      .where((a) =>
                          !a.done &&
                          sameDay(a.date, day) &&
                          (a.type == 'Assignment' || a.type == 'Exam'))
                      .toList(),
                  headerStyle: HeaderStyle(
                    formatButtonVisible: false,
                    titleCentered: true,
                    titleTextStyle: TextStyle(
                        color: on, fontSize: 17, fontWeight: FontWeight.w700),
                    leftChevronIcon:
                        Icon(Icons.chevron_left_rounded, color: on),
                    rightChevronIcon:
                        Icon(Icons.chevron_right_rounded, color: on),
                  ),
                  daysOfWeekStyle: DaysOfWeekStyle(
                    weekdayStyle:
                        TextStyle(color: on.withOpacity(0.6), fontSize: 12),
                    weekendStyle:
                        TextStyle(color: on.withOpacity(0.6), fontSize: 12),
                  ),
                  calendarStyle: CalendarStyle(
                    outsideDaysVisible: false,
                    defaultTextStyle: TextStyle(color: on),
                    weekendTextStyle: TextStyle(color: on.withOpacity(0.85)),
                    cellMargin: const EdgeInsets.symmetric(vertical: 3),
                  ),
                  calendarBuilders: CalendarBuilders<Object>(
                    markerBuilder: (ctx, day, events) => null,
                    defaultBuilder: (ctx, day, _) => _calendarDayCell(ctx, day),
                    todayBuilder: (ctx, day, _) => _calendarDayCell(ctx, day,
                        today: true, selected: isSameDay(selected, day)),
                    selectedBuilder: (ctx, day, _) => _calendarDayCell(ctx, day,
                        selected: true, today: isSameDay(DateTime.now(), day)),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 20, 0),
              child: Wrap(spacing: 18, children: [
                legend('Assignment', const Color(0xFF357BB8),
                    const Color(0xFF241B31)),
                legend('Exam', const Color(0xFFC14B58),
                    const Color(0xFF241B31)),
                legend('Assignment + Exam', const Color(0xFFD4A437),
                    const Color(0xFF241B31)),
              ]),
            ),
            const SizedBox(height: 6),
            SectionTitle(DateFormat('EEEE, d MMM').format(selected)),
            if (dayAssign.isEmpty)
              const EmptyCard(
                  Icons.event_note_rounded, 'Nothing scheduled for this day.'),
            ...dayAssign.map((assignment) => _CalendarEventCard(
                  key: ValueKey('calendar_event_${assignment.id}'),
                  assignment: assignment,
                )),
          ],
        );
      },
    );
  }
}

class _CalendarEventCard extends StatelessWidget {
  final Assignment assignment;

  const _CalendarEventCard({super.key, required this.assignment});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final completed = assignment.done;
    final dateLabel = DateFormat('EEE, d MMM yyyy').format(assignment.date);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
      child: Glass(
        radius: 18,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Container(
            width: 4,
            height: 56,
            decoration: BoxDecoration(
              color: taskPriorityColor(assignment.priority),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: assignmentHeading(assignment),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: on.withValues(alpha: completed ? 0.58 : 0.92),
                      decoration: completed ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  if (assignment.faculty.trim().isNotEmpty)
                    TextSpan(
                      text: '  ·  ${assignment.faculty.trim()}',
                      style: TextStyle(
                          fontSize: 11, color: on.withValues(alpha: 0.58)),
                    ),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 5),
              if (assignment.classroom.trim().isNotEmpty ||
                  assignmentTimeLabel(assignment).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                      [
                        if (assignment.classroom.trim().isNotEmpty)
                          'Room ${assignment.classroom.trim()}',
                        if (assignmentTimeLabel(assignment).isNotEmpty)
                          assignmentTimeLabel(assignment),
                      ].join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5, color: on.withValues(alpha: 0.68))),
                ),
              const SizedBox(height: 5),
              Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Pill(assignment.type, typeColor(assignment.type)),
                    if (completed) ...[
                      Pill('Completed', kHabit),
                    ],
                    Text(dateLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5, color: on.withValues(alpha: 0.62))),
                  ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── attendance ─────────────────────────
const kPresent = Color(0xFF42D987);
const kSelfLeave = Color(0xFFF45B91);
const kHoliday = Color(0xFFF5B942);
const kWarn = Color(0xFFFACC15);
const kBad = Color(0xFFF87171);

bool isWeekend(DateTime d) => d.weekday >= 6;
DateTime prevDay(DateTime d) => DateTime(d.year, d.month, d.day - 1);
DateTime nextDay(DateTime d) => DateTime(d.year, d.month, d.day + 1);

/// 'holiday' is the status used for new entries. Records saved earlier as
/// 'public' or 'college' stay exactly as they are and count as holidays too.
bool isHoliday(String? v) => v == 'holiday' || v == 'public' || v == 'college';

Color attColor(String s) =>
    s == 'present' ? kPresent : (s == 'self' ? kSelfLeave : kHoliday);

String attLabel(String s) {
  if (s == 'present') return 'Present';
  if (s == 'self') return 'Self leave';
  return 'Holiday';
}

IconData attIcon(String? s) {
  if (s == 'present') return Icons.event_available_rounded;
  if (s == 'self') return Icons.event_busy_rounded;
  if (s == null) return Icons.edit_calendar_rounded;
  return Icons.celebration_rounded;
}

class AttStats {
  int present = 0, absent = 0, holidays = 0;
  int get working => present + absent;
  double? get pct => working == 0 ? null : present * 100 / working;
}

AttStats attStats({int? year, int? month}) {
  final st = AttStats();
  store.attendance.forEach((k, v) {
    final d = DateTime.parse(k);
    if (year != null && (d.year != year || d.month != month)) return;
    if (v == 'present') {
      st.present++;
    } else if (v == 'self') {
      st.absent++;
    } else {
      st.holidays++;
    }
  });
  return st;
}

Color pctColor(double? p) {
  if (p == null) return kHoliday;
  if (p >= store.thGreen) return kPresent;
  if (p >= store.thYellow) return kWarn;
  return kBad;
}

/// Gradient palette for attendance analytics, driven by the existing thresholds.
(Color, Color) attendanceGradient(double? p) {
  if (p != null && p >= store.thGreen) {
    return (
      const Color(0xFF10B981),
      const Color(0xFF2DD4BF)
    ); // emerald → turquoise
  }
  if (p != null && p >= store.thYellow) {
    return (
      const Color(0xFFFBBF24),
      const Color(0xFFA3E635)
    ); // golden yellow → light green
  }
  return (
    const Color(0xFFEF4444),
    const Color(0xFFF97316)
  ); // red → dragon orange
}

String pctLabel(double? p) {
  if (p == null) return 'No data yet';
  if (p >= store.thGreen) return 'On track';
  if (p >= store.thYellow) return 'Needs attention';
  return 'Low attendance';
}

/// Returns [current, longest] streak of attended days.
/// Weekends and holidays are skipped. Self leave and unrecorded weekdays break a streak.
List<int> attStreaks() {
  final a = store.attendance;
  if (a.isEmpty) return [0, 0];
  final today = dateOnly(DateTime.now());
  final first =
      a.keys.map(DateTime.parse).reduce((x, y) => x.isBefore(y) ? x : y);

  var cur = 0;
  var d = today;
  while (!d.isBefore(first)) {
    final v = a[dayKey(d)];
    if (v == 'present') {
      cur++;
    } else if (isHoliday(v)) {
    } else if (v == null && (isWeekend(d) || sameDay(d, today))) {
    } else {
      break;
    }
    d = prevDay(d);
  }

  var run = 0, best = 0;
  for (var x = first; !x.isAfter(today); x = nextDay(x)) {
    final v = a[dayKey(x)];
    if (v == 'present') {
      run++;
      if (run > best) best = run;
    } else if (isHoliday(v)) {
    } else if (v == null && (isWeekend(x) || sameDay(x, today))) {
    } else {
      run = 0;
    }
  }
  return [cur, best];
}

/// Present days divided by elapsed weekdays (holidays excluded). Unrecorded weekdays count against it.
double? attConsistency(int year, int month) {
  final today = dateOnly(DateTime.now());
  final dim = DateUtils.getDaysInMonth(year, month);
  var den = 0, att = 0;
  for (var i = 1; i <= dim; i++) {
    final d = DateTime(year, month, i);
    if (d.isAfter(today)) break;
    final v = store.attendance[dayKey(d)];
    if (sameDay(d, today) && v == null) continue;
    if (v == 'present') att++;
    if (!isWeekend(d) && !isHoliday(v)) den++;
  }
  if (den == 0) return null;
  return (att * 100 / den).clamp(0, 100).toDouble();
}

Future<void> showAttendanceSheet(BuildContext context, DateTime day) {
  final today = dateOnly(DateTime.now());
  final isFuture = dateOnly(day).isAfter(today);
  final current = store.attendance[dayKey(day)];
  String? choice = current;
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final on = onSurf(ctx);

      Widget option(String code, String label, IconData icon) {
        final sel = code == 'holiday' ? isHoliday(choice) : choice == code;
        final col = attColor(code);
        return Expanded(
          child: GestureDetector(
            onTap: () => set(() {
              if (code == 'holiday') {
                if (!isHoliday(choice))
                  choice = 'holiday'; // an older holiday type stays as it is
              } else {
                choice = code;
              }
            }),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
              decoration: BoxDecoration(
                color: sel ? col.withOpacity(0.22) : on.withOpacity(0.07),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                    color: sel ? col : Colors.transparent, width: 1.6),
              ),
              child: Row(children: [
                Icon(icon, size: 20, color: col),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: sel ? FontWeight.w800 : FontWeight.w600,
                          color: on)),
                ),
              ]),
            ),
          ),
        );
      }

      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(DateFormat('EEEE, d MMMM yyyy').format(day),
                    style: TextStyle(
                        fontSize: 20, fontWeight: FontWeight.w800, color: on)),
                const SizedBox(height: 8),
                Row(children: [
                  Text('Current status',
                      style:
                          TextStyle(fontSize: 13, color: on.withOpacity(0.6))),
                  const SizedBox(width: 8),
                  Pill(current == null ? 'Not recorded' : attLabel(current),
                      current == null ? kAccent : attColor(current)),
                ]),
                const SizedBox(height: 18),
                if (isFuture) ...[
                  Text("Attendance can't be recorded for future dates.",
                      style:
                          TextStyle(fontSize: 14, color: on.withOpacity(0.7))),
                  const SizedBox(height: 18),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      backgroundColor: kAccent,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text(
                      'Got it',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ] else ...[
                  Row(children: [
                    option('present', 'Present', Icons.check_circle_rounded),
                    const SizedBox(width: 10),
                    option('self', 'Self leave', Icons.person_off_rounded),
                  ]),
                  const SizedBox(height: 10),
                  Row(children: [
                    option('holiday', 'Holiday', Icons.celebration_rounded),
                  ]),
                  const SizedBox(height: 18),
                  Row(children: [
                    if (current != null) ...[
                      TextButton(
                        onPressed: () {
                          store.setAttendance(day, null);
                          Navigator.pop(ctx);
                        },
                        child: const Text('Clear'),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: kAccent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 15),
                        ),
                        onPressed: (choice == null || choice == current)
                            ? null
                            : () {
                                store.setAttendance(day, choice);
                                Navigator.pop(ctx);
                              },
                        child: const Text(
                          'Save',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ]),
                ],
              ]),
        ),
      );
    }),
  );
}

Future<void> showNoReasonSheet(BuildContext context, DateTime day) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final on = onSurf(ctx);
      Widget reason(
              IconData icon, String t, String sub, String code, Color col) =>
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Glass(
              radius: 18,
              padding: const EdgeInsets.all(14),
              onTap: () {
                store.setAttendance(day, code);
                Navigator.pop(ctx);
              },
              child: Row(children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: col.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, color: col),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t,
                            style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                color: on)),
                        Text(sub,
                            style: TextStyle(
                                fontSize: 12.5, color: on.withOpacity(0.6))),
                      ]),
                ),
              ]),
            ),
          );
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Why not?',
                    style: TextStyle(
                        fontSize: 21, fontWeight: FontWeight.w800, color: on)),
                const SizedBox(height: 14),
                reason(Icons.celebration_rounded, 'Holiday',
                    'Excluded from working days', 'holiday', kHoliday),
                reason(Icons.person_off_rounded, 'Self leave',
                    'Counts as absent', 'self', kSelfLeave),
              ]),
        ),
      );
    },
  );
}

Future<void> showThresholdSheet(BuildContext context) {
  var g = store.thGreen;
  var y = store.thYellow;
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final on = onSurf(ctx);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Attendance thresholds',
                    style: TextStyle(
                        fontSize: 21, fontWeight: FontWeight.w800, color: on)),
                const SizedBox(height: 4),
                Text('Choose where green and yellow start.',
                    style: TextStyle(fontSize: 13, color: on.withOpacity(0.6))),
                const SizedBox(height: 18),
                Row(children: [
                  const Icon(Icons.circle, size: 12, color: kPresent),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text('Green from $g%',
                          style: TextStyle(
                              fontWeight: FontWeight.w600, color: on))),
                ]),
                Slider(
                  value: g.toDouble(),
                  min: 51,
                  max: 100,
                  divisions: 49,
                  label: '$g%',
                  onChanged: (v) => set(() {
                    g = v.round();
                    if (y >= g) y = g - 1;
                  }),
                  onChangeEnd: (_) => store.setThresholds(g, y),
                ),
                Row(children: [
                  const Icon(Icons.circle, size: 12, color: kWarn),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text('Yellow from $y%',
                          style: TextStyle(
                              fontWeight: FontWeight.w600, color: on))),
                ]),
                Slider(
                  value: y.toDouble(),
                  min: 50,
                  max: 99,
                  divisions: 49,
                  label: '$y%',
                  onChanged: (v) => set(() {
                    y = v.round();
                    if (g <= y) g = y + 1;
                  }),
                  onChangeEnd: (_) => store.setThresholds(g, y),
                ),
                Row(children: [
                  const Icon(Icons.circle, size: 12, color: kBad),
                  const SizedBox(width: 8),
                  Text('Red below $y%',
                      style: TextStyle(fontWeight: FontWeight.w600, color: on)),
                ]),
              ]),
        ),
      );
    }),
  );
}

class AttendanceSummary extends StatelessWidget {
  const AttendanceSummary({super.key});
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: store, builder: (c, _) => _body(c));

  Widget _body(BuildContext context) {
    final on = onSurf(context);
    final v = store.attendance[dayKey(DateTime.now())];
    final p = attStats().pct;
    final st = attStreaks();
    final col = v == null ? kAccent : attColor(v);
    return Glass(
      padding: const EdgeInsets.all(14),
      onTap: () => navIndex.value = 3,
      child: Row(children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: col.withOpacity(0.2),
            borderRadius: BorderRadius.circular(15),
          ),
          child: Icon(attIcon(v), color: col),
        ),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Attendance today',
                style: TextStyle(fontSize: 12.5, color: on.withOpacity(0.6))),
            Text(v == null ? 'Not marked yet' : attLabel(v),
                style: TextStyle(
                    fontSize: 15.5, fontWeight: FontWeight.w700, color: on)),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(p == null ? '–' : '${p.round()}%',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: pctColor(p))),
          Text('overall',
              style: TextStyle(fontSize: 11, color: on.withOpacity(0.6))),
        ]),
        const SizedBox(width: 16),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('${st[0]}',
              style: const TextStyle(
                  fontSize: 18, fontWeight: FontWeight.w800, color: kWarn)),
          Text('streak',
              style: TextStyle(fontSize: 11, color: on.withOpacity(0.6))),
        ]),
      ]),
    );
  }
}

class MiniStat extends StatelessWidget {
  final String value, label;
  final Color color;
  const MiniStat(this.value, this.label, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
        decoration: BoxDecoration(
          color: onSurf(context).withOpacity(0.06),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(children: [
          Text(value,
              style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w800, color: color)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(label,
                style: TextStyle(
                    fontSize: 12, color: onSurf(context).withOpacity(0.65))),
          ),
        ]),
      );
}

class Heatmap extends StatelessWidget {
  final DateTime month, selected;
  final ValueChanged<DateTime> onSelect;
  const Heatmap(
      {super.key,
      required this.month,
      required this.selected,
      required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final today = dateOnly(DateTime.now());
    final dim = DateUtils.getDaysInMonth(month.year, month.month);
    final offset = DateTime(month.year, month.month, 1).weekday - 1;
    final cols = ((offset + dim) / 7).ceil();
    const labels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    return LayoutBuilder(builder: (c, box) {
      const gap = 6.0;
      const lw = 22.0;
      final cell = ((box.maxWidth - lw - cols * gap) / cols)
          .clamp(20.0, 42.0)
          .toDouble();
      return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              children: List.generate(
                7,
                (r) => SizedBox(
                  width: lw,
                  height: cell + gap,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(labels[r],
                        style: TextStyle(
                            fontSize: 11, color: on.withOpacity(0.5))),
                  ),
                ),
              ),
            ),
            ...List.generate(
              cols,
              (col) => Column(
                children: List.generate(7, (r) {
                  final day = col * 7 + r - offset + 1;
                  if (day < 1 || day > dim) {
                    return SizedBox(width: cell + gap, height: cell + gap);
                  }
                  final date = DateTime(month.year, month.month, day);
                  final v = store.attendance[dayKey(date)];
                  final sel = sameDay(date, selected);
                  final isToday = sameDay(date, today);
                  final presentGradient = const [
                    Color(0xFF10B981),
                    Color(0xFF2DD4BF)
                  ];
                  final selfGradient = const [
                    Color(0xFFFB7185),
                    Color(0xFFEC4899)
                  ];
                  final holidayGradient = const [
                    Color(0xFFFBBF24),
                    Color(0xFFA3E635)
                  ];
                  final List<Color>? cellGradient = v == null
                      ? null
                      : (v == 'present'
                          ? presentGradient
                          : (v == 'self' ? selfGradient : holidayGradient));
                  final radius = BorderRadius.circular(cell * 0.28);
                  final mutedFill = isDark(context)
                      ? on.withOpacity(0.085)
                      : on.withOpacity(0.065);
                  final glowColor = cellGradient?.first;
                  final txt = sel
                      ? Colors.white
                      : (v == null
                          ? on.withOpacity(isDark(context) ? 0.72 : 0.78)
                          : (v == 'present'
                              ? const Color(0xFF06281F)
                              : (v == 'self'
                                  ? const Color(0xFF3B1020)
                                  : const Color(0xFF3B2A08))));
                  return SizedBox(
                    width: cell + gap,
                    height: cell + gap,
                    child: Padding(
                      padding: const EdgeInsets.only(right: gap, bottom: gap),
                      child: GestureDetector(
                        onTap: () => onSelect(date),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          transformAlignment: Alignment.center,
                          transform: Matrix4.diagonal3Values(
                              sel ? 1.1 : 1.0, sel ? 1.1 : 1.0, 1.0),
                          decoration: BoxDecoration(
                            color:
                                cellGradient == null && !sel ? mutedFill : null,
                            gradient: sel
                                ? const LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Color(0xFF8B5CF6),
                                      Color(0xFF6D28D9)
                                    ],
                                  )
                                : (cellGradient == null
                                    ? null
                                    : LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: cellGradient,
                                      )),
                            borderRadius: radius,
                            border: isToday && !sel
                                ? Border.all(
                                    color: on.withOpacity(0.7), width: 1.5)
                                : null,
                            boxShadow: sel
                                ? [
                                    BoxShadow(
                                      color: kAccent.withOpacity(0.28),
                                      blurRadius: 8,
                                      spreadRadius: 0.5,
                                    )
                                  ]
                                : (glowColor == null
                                    ? null
                                    : [
                                        BoxShadow(
                                          color: glowColor.withOpacity(
                                              isDark(context) ? 0.22 : 0.16),
                                          blurRadius: 7,
                                          spreadRadius: 0.2,
                                        )
                                      ]),
                          ),
                          child: Stack(alignment: Alignment.center, children: [
                            Text('$day',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: txt)),
                            if (sel && v != null)
                              Positioned(
                                bottom: 3,
                                child: Container(
                                  width: 5,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    color: attColor(v),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                          ]),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
          ]);
    });
  }
}

class AttendanceGradientButton extends StatefulWidget {
  final String label;
  final List<Color> colors;
  final Color glow;
  final VoidCallback onPressed;

  const AttendanceGradientButton({
    super.key,
    required this.label,
    required this.colors,
    required this.glow,
    required this.onPressed,
  });

  @override
  State<AttendanceGradientButton> createState() =>
      _AttendanceGradientButtonState();
}

class _AttendanceGradientButtonState extends State<AttendanceGradientButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedScale(
      scale: _pressed && !reduce ? 0.97 : 1,
      duration: reduce ? Duration.zero : const Duration(milliseconds: 110),
      curve: Curves.easeOut,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: () {
          lightHaptic();
          widget.onPressed();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: widget.colors,
            ),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: widget.glow.withOpacity(_pressed ? 0.16 : 0.25),
                blurRadius: _pressed ? 5 : 10,
                spreadRadius: _pressed ? 0 : 0.4,
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: widget.label == 'Yes'
                  ? const Color(0xFF06281F)
                  : const Color(0xFF3B1020),
            ),
          ),
        ),
      ),
    );
  }
}

class AttendancePage extends StatefulWidget {
  const AttendancePage({super.key});
  @override
  State<AttendancePage> createState() => _AttendancePageState();
}

class _AttendancePageState extends State<AttendancePage> {
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime selected = dateOnly(DateTime.now());

  bool overall = false;

  void goMonth(int delta) {
    final m = DateTime(month.year, month.month + delta);
    final now = DateTime.now();
    setState(() {
      month = m;
      selected =
          (m.year == now.year && m.month == now.month) ? dateOnly(now) : m;
    });
  }

  Widget legendItem(String t, Color c) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 11,
          height: 11,
          decoration:
              BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
        ),
        const SizedBox(width: 6),
        Text(t,
            style: TextStyle(
                fontSize: 12, color: onSurf(context).withOpacity(0.7))),
      ]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final on = onSurf(c);
        final today = dateOnly(DateTime.now());
        final todayV = store.attendance[dayKey(today)];
        final ms = attStats(year: month.year, month: month.month);
        final all = attStats();
        final shown = overall ? all : ms;
        final p = shown.pct;
        final pc = pctColor(p);
        final other = overall ? ms.pct : all.pct;
        final st = attStreaks();
        final cons = attConsistency(month.year, month.month);

        return RevealList(
          page: 'att',
          padding: const EdgeInsets.only(bottom: 130),
          children: [
            PageHeader(
              title: 'Attendance',
              subtitle: 'Track your college days',
              action:
                  GlassIconBtn(Icons.tune_rounded, () => showThresholdSheet(c)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Glass(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  child: todayV == null
                      ? Column(
                          key: const ValueKey('ask'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text('Are you going to college today?',
                                style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: on)),
                            const SizedBox(height: 14),
                            Row(children: [
                              Expanded(
                                child: AttendanceGradientButton(
                                  label: 'Yes',
                                  colors: const [
                                    Color(0xFF10B981),
                                    Color(0xFF2DD4BF)
                                  ],
                                  glow: const Color(0xFF10B981),
                                  onPressed: () =>
                                      store.setAttendance(today, 'present'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: AttendanceGradientButton(
                                  label: 'No',
                                  colors: const [
                                    Color(0xFFFB7185),
                                    Color(0xFFF97316)
                                  ],
                                  glow: const Color(0xFFFB7185),
                                  onPressed: () => showNoReasonSheet(c, today),
                                ),
                              ),
                            ]),
                          ],
                        )
                      : Row(key: const ValueKey('done'), children: [
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: attColor(todayV).withOpacity(0.2),
                              borderRadius: BorderRadius.circular(15),
                            ),
                            child:
                                Icon(attIcon(todayV), color: attColor(todayV)),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      'Today · ${DateFormat('EEE, d MMM').format(today)}',
                                      style: TextStyle(
                                          fontSize: 12.5,
                                          color: on.withOpacity(0.6))),
                                  Text(attLabel(todayV),
                                      style: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w800,
                                          color: on)),
                                ]),
                          ),
                        ]),
                ),
              ),
            ),
            SectionTitle(
              'Analytics',
              trailing: Wrap(spacing: 8, children: [
                ChoiceChip(
                  label: Text(DateFormat('MMMM').format(month)),
                  selected: !overall,
                  selectedColor: kAccent.withOpacity(0.35),
                  onSelected: (_) => setState(() => overall = false),
                ),
                ChoiceChip(
                  label: const Text('Overall'),
                  selected: overall,
                  selectedColor: kAccent.withOpacity(0.35),
                  onSelected: (_) => setState(() => overall = true),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Glass(
                child: Column(children: [
                  Row(children: [
                    SizedBox(
                      width: 96,
                      height: 96,
                      child: Stack(alignment: Alignment.center, children: [
                        Builder(builder: (ctx) {
                          final gradient = attendanceGradient(p);
                          return TweenAnimationBuilder<Color?>(
                            tween: ColorTween(end: gradient.$1),
                            duration: const Duration(milliseconds: 420),
                            curve: Curves.easeInOut,
                            builder: (ctx, c1, _) =>
                                TweenAnimationBuilder<Color?>(
                              tween: ColorTween(end: gradient.$2),
                              duration: const Duration(milliseconds: 420),
                              curve: Curves.easeInOut,
                              builder: (ctx, c2, _) =>
                                  TweenAnimationBuilder<double>(
                                tween: Tween<double>(
                                    begin: 0, end: (p ?? 0) / 100),
                                duration: const Duration(milliseconds: 800),
                                curve: Curves.easeOutCubic,
                                builder: (ctx, v, _) => CustomPaint(
                                  size: const Size.square(96),
                                  painter: RingPainter(
                                    v,
                                    c1 ?? gradient.$1,
                                    c2 ?? gradient.$2,
                                    on.withOpacity(0.1),
                                    stroke: 9,
                                    inset: 8,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                        Text(p == null ? '–' : '${p.round()}%',
                            style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                color: on)),
                      ]),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                overall
                                    ? 'All time'
                                    : DateFormat('MMMM yyyy').format(month),
                                style: TextStyle(
                                    fontSize: 13, color: on.withOpacity(0.6))),
                            const SizedBox(height: 4),
                            Pill(pctLabel(p), pc),
                            const SizedBox(height: 8),
                            Text(
                              other == null
                                  ? (overall
                                      ? 'This month: no data'
                                      : 'Overall: no data')
                                  : (overall
                                      ? 'This month: ${other.round()}%'
                                      : 'Overall: ${other.round()}%'),
                              style: TextStyle(
                                  fontSize: 13, color: on.withOpacity(0.7)),
                            ),
                          ]),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                        child: MiniStat(
                            '${shown.working}', 'Working days', kAssign)),
                    const SizedBox(width: 10),
                    Expanded(
                        child:
                            MiniStat('${shown.present}', 'Present', kPresent)),
                  ]),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                        child:
                            MiniStat('${shown.absent}', 'Absent', kSelfLeave)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: MiniStat(
                            '${shown.holidays}', 'Holidays', kHoliday)),
                  ]),
                  const SizedBox(height: 12),
                  Text(
                    'Present days divided by working days. Holidays and unrecorded days are left out.',
                    style:
                        TextStyle(fontSize: 11.5, color: on.withOpacity(0.55)),
                  ),
                ]),
              ),
            ),
            SectionTitle('Attendance Calendar'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Glass(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                child: Column(children: [
                  Row(children: [
                    IconButton(
                      icon: Icon(Icons.chevron_left_rounded, color: on),
                      onPressed: () => goMonth(-1),
                    ),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 250),
                        child: Text(
                          DateFormat('MMMM yyyy').format(month),
                          key: ValueKey(month),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: on),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.chevron_right_rounded, color: on),
                      onPressed: () => goMonth(1),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 280),
                    child: KeyedSubtree(
                      key: ValueKey(month),
                      child: Heatmap(
                        month: month,
                        selected: selected,
                        onSelect: (d) {
                          setState(() => selected = d);
                          showAttendanceSheet(c, d);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(spacing: 14, runSpacing: 6, children: [
                    legendItem('Present', kPresent),
                    legendItem('Self leave', kSelfLeave),
                    legendItem('Holiday', kHoliday),
                  ]),
                ]),
              ),
            ),
            SectionTitle('Streaks & Consistency'),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Glass(
                child: Row(children: [
                  Expanded(
                      child: _streakCell(Icons.local_fire_department_rounded,
                          '${st[0]}', 'Current', kWarn)),
                  Expanded(
                      child: _streakCell(Icons.emoji_events_rounded, '${st[1]}',
                          'Longest', kAccent)),
                  Expanded(
                    child: _streakCell(
                        Icons.insights_rounded,
                        cons == null ? '–' : '${cons.round()}%',
                        'Consistency',
                        kPresent),
                  ),
                ]),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _streakCell(IconData icon, String value, String label, Color color) {
    final on = onSurf(context);
    return Column(children: [
      Icon(icon, color: color, size: 26),
      const SizedBox(height: 6),
      Text(value,
          style:
              TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: on)),
      Text(label, style: TextStyle(fontSize: 12, color: on.withOpacity(0.6))),
    ]);
  }
}

// ───────────────────────── smart notifications ─────────────────────────
const kNotifCats = ['habit', 'assignment', 'exam', 'attendance'];

final navKey = GlobalKey<NavigatorState>();
final notifier = Notifier();

String catLabel(String c) {
  if (c == 'habit') return 'Habits';
  if (c == 'assignment') return 'Assignments';
  if (c == 'exam') return 'Exams';
  return 'Attendance';
}

IconData catIcon(String c) {
  if (c == 'habit') return Icons.task_alt_rounded;
  if (c == 'assignment') return Icons.assignment_rounded;
  if (c == 'exam') return Icons.school_rounded;
  return Icons.how_to_reg_rounded;
}

Color catColor(String c) {
  if (c == 'habit') return kHabit;
  if (c == 'assignment') return kAssign;
  if (c == 'exam') return kExam;
  return kAccent;
}

int tabFor(String cat) => cat == 'habit' ? 0 : (cat == 'attendance' ? 3 : 1);

String notifTime(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final diff = now.difference(t);
  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  final time = DateFormat('h:mm a').format(t);
  if (sameDay(t, now)) return 'Today, $time';
  if (sameDay(t, DateTime(now.year, now.month, now.day - 1)))
    return 'Yesterday, $time';
  return '${DateFormat('d MMM').format(t)}, $time';
}

class Notif {
  String key, cat, title, body;
  int at;
  bool read;
  Notif({
    required this.key,
    required this.cat,
    required this.title,
    required this.body,
    required this.at,
    this.read = false,
  });
  Map<String, dynamic> toJson() => {
        'key': key,
        'cat': cat,
        'title': title,
        'body': body,
        'at': at,
        'read': read
      };
  factory Notif.fromJson(Map<String, dynamic> j) => Notif(
        key: j['key'],
        cat: j['cat'],
        title: j['title'],
        body: j['body'],
        at: j['at'],
        read: j['read'] ?? false,
      );
}

class Notifier {
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final ValueNotifier<bool> allowed = ValueNotifier<bool>(true);
  bool ready = false;
  bool _syncing = false, _again = false;
  Timer? _debounce, _tick;

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  Future<void> init() async {
    try {
      await _plugin.initialize(
        const InitializationSettings(
            android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: (r) => _open(r.payload),
      );
      final a = _android;
      for (final c in kNotifCats) {
        await a?.createNotificationChannel(AndroidNotificationChannel(
          'studyflow_$c',
          '${catLabel(c)} reminders',
          description: 'Reminders for ${catLabel(c).toLowerCase()}',
          importance: Importance.high,
        ));
      }
      ready = true;
      final d = await _plugin.getNotificationAppLaunchDetails();
      if (d != null && d.didNotificationLaunchApp)
        _open(d.notificationResponse?.payload);
    } catch (_) {
      return;
    }
    try {
      if (!store.permAsked) {
        await requestPermission();
        store.permAsked = true;
        store.saveNotifs();
      } else {
        await refreshPermission();
      }
    } catch (_) {}
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => deliverDue());
    await sync();
  }

  void _open(String? payload) {
    if (payload == null || payload == 'pomodoro') return;
    navKey.currentState?.popUntil((r) => r.isFirst);
    navIndex.value = tabFor(payload);
  }

  Future<bool> requestPermission() async {
    var ok = true;
    try {
      ok = await _android?.requestNotificationsPermission() ?? true;
    } catch (_) {}
    allowed.value = ok;
    if (ok) requestSync();
    return ok;
  }

  Future<void> refreshPermission() async {
    try {
      allowed.value = await _android?.areNotificationsEnabled() ?? true;
    } catch (_) {}
  }

  void requestSync() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), sync);
  }

  int _id(String s) {
    var h = 0x811C9DC5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h & 0x7FFFFFFF;
  }

  NotificationDetails _details(String cat, String body) => NotificationDetails(
        android: AndroidNotificationDetails(
          'studyflow_$cat',
          '${catLabel(cat)} reminders',
          channelDescription: 'Reminders for ${catLabel(cat).toLowerCase()}',
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.reminder,
          styleInformation: BigTextStyleInformation(body),
        ),
      );

  NotificationDetails _pomoDetails(bool sound, String body) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          sound ? 'studyflow_pomo' : 'studyflow_pomo_quiet',
          sound ? 'Pomodoro alerts' : 'Pomodoro alerts (silent)',
          channelDescription: 'Pomodoro session alerts',
          importance: Importance.high,
          priority: Priority.high,
          playSound: sound,
          category: AndroidNotificationCategory.reminder,
          styleInformation: BigTextStyleInformation(body),
        ),
      );

  Future<void> pomoNow(String title, String body, bool sound) async {
    if (!ready || !allowed.value) return;
    try {
      await _plugin.show(9001, title, body, _pomoDetails(sound, body),
          payload: 'pomodoro');
    } catch (_) {}
  }

  Future<void> pomoSchedule(
      DateTime at, String title, String body, bool sound) async {
    if (!ready || !allowed.value || !at.isAfter(DateTime.now())) return;
    try {
      var exact = false;
      try {
        exact = await _android?.canScheduleExactNotifications() ?? false;
      } catch (_) {}
      final u = at.toUtc();
      await _plugin.zonedSchedule(
        9001,
        title,
        body,
        tz.TZDateTime.utc(u.year, u.month, u.day, u.hour, u.minute, u.second),
        _pomoDetails(sound, body),
        androidScheduleMode: exact
            ? AndroidScheduleMode.exactAllowWhileIdle
            : AndroidScheduleMode.inexactAllowWhileIdle,
        payload: 'pomodoro',
      );
    } catch (_) {}
  }

  Future<void> pomoCancel() async {
    try {
      await _plugin.cancel(9001);
    } catch (_) {}
  }

  Future<void> sendTest() async {
    const body =
        'Reminders are working. You will get them at the times you chose.';
    try {
      await _plugin.show(
          7, 'StudyFlow notifications are on', body, _details('habit', body));
    } catch (_) {}
  }

  /// Moves notifications whose time has passed from the plan into the inbox.
  void deliverDue() {
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    final keep = <Notif>[];
    for (final p in store.plan) {
      if (p.at <= now) {
        if (!store.inbox.any((n) => n.key == p.key)) {
          store.inbox.add(Notif(
              key: p.key, cat: p.cat, title: p.title, body: p.body, at: p.at));
        }
        changed = true;
      } else {
        keep.add(p);
      }
    }
    if (changed) {
      store.plan = keep;
      _prune();
      store.saveNotifs();
    }
  }

  /// Removes inbox items that are old or no longer relevant to the current data.
  void _prune() {
    final cutoff = DateTime.now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    store.inbox.removeWhere((n) {
      if (n.at < cutoff) return true;
      final p = n.key.split(':');
      if (p.length < 2) return false;
      if (p[0] == 'asg' || p[0] == 'exam') {
        final a = store.assignments.where((x) => x.id == p[1]);
        return a.isEmpty || a.first.done;
      }
      if (p[0] == 'habit_item') {
        final h = store.habits.where((x) => x.id == p[1]);
        return h.isEmpty || !h.first.reminderEnabled;
      }
      if (p[0] == 'att') return store.attendance.containsKey(p[1]);
      return false;
    });
    store.inbox.sort((a, b) => b.at.compareTo(a.at));
    if (store.inbox.length > 150) store.inbox = store.inbox.sublist(0, 150);
  }

  List<Notif> _build(DateTime now) {
    final out = <Notif>[];
    final today = dateOnly(now);
    DateTime at(DateTime d, int m) =>
        DateTime(d.year, d.month, d.day, m ~/ 60, m % 60);
    void add(String key, String cat, String title, String body, DateTime when) {
      if (!when.isAfter(now)) return;
      out.add(Notif(
          key: key,
          cat: cat,
          title: title,
          body: body,
          at: when.millisecondsSinceEpoch));
    }

    final on = store.nOn;
    final tm = store.nTime;

    if (on['habit'] == true && store.habits.isNotEmpty) {
      for (var i = 0; i < 14; i++) {
        final day = DateTime(today.year, today.month, today.day + i);
        final scheduled =
            store.habits.where((h) => h.isScheduledOn(day)).toList();
        if (scheduled.isEmpty) continue;
        String body;
        if (i == 0) {
          final left =
              scheduled.where((h) => !h.days.contains(dayKey(day))).toList();
          if (left.isEmpty) continue;
          body = left.length == 1
              ? 'Still to do today: ${left.first.name}'
              : '${left.length} habits left today: ${left.take(3).map((h) => h.name).join(", ")}${left.length > 3 ? "..." : ""}';
        } else {
          final n = scheduled.length;
          body = 'Check in on your $n habit${n == 1 ? "" : "s"} today';
        }
        add('habit:${dayKey(day)}', 'habit', 'Habit check-in', body,
            at(day, tm['habit']!));
      }
    }

    for (final h in store.habits) {
      if (!h.reminderEnabled || h.reminderMinutes == null) continue;
      for (var i = 0; i < 14; i++) {
        final day = DateTime(today.year, today.month, today.day + i);
        if (!h.isScheduledOn(day)) continue;
        if (i == 0 && h.days.contains(dayKey(day))) continue;
        final subtitle = h.isBinary
            ? 'Time to complete your habit'
            : 'Daily target: ${h.targetSummary}';
        add(
          'habit_item:${h.id}:${dayKey(day)}',
          'habit',
          h.name,
          subtitle,
          at(day, h.reminderMinutes!),
        );
      }
    }

    if (on['attendance'] == true) {
      for (var i = 0; i < 14; i++) {
        final day = DateTime(today.year, today.month, today.day + i);
        if (isWeekend(day) || store.attendance.containsKey(dayKey(day)))
          continue;
        add(
            'att:${dayKey(day)}',
            'attendance',
            'Are you going to college today?',
            'Tap to mark your attendance.',
            at(day, tm['attendance']!));
      }
    }

    final horizon = DateTime(today.year, today.month, today.day + 30);
    for (final a in store.assignments) {
      if (a.done) continue;
      final d = dateOnly(a.date);
      if (d.isBefore(today)) continue;
      final isExam = a.type == 'Exam';
      final cat = isExam ? 'exam' : 'assignment';
      if (on[cat] != true) continue;
      final offsets = isExam ? [3, 1, 0] : [1, 0];
      for (final o in offsets) {
        final day = DateTime(d.year, d.month, d.day - o);
        if (day.isAfter(horizon)) continue;
        String title;
        if (isExam) {
          title = o == 0
              ? 'Exam today'
              : (o == 1 ? 'Exam tomorrow' : 'Exam in $o days');
        } else {
          title = o == 0 ? 'Assignment due today' : 'Assignment due tomorrow';
        }
        final sub = a.subject.isEmpty ? '' : ' · ${a.subject}';
        add(
            '${isExam ? "exam" : "asg"}:${a.id}:$o',
            cat,
            title,
            '${a.title}$sub · ${DateFormat("EEE, d MMM").format(a.date)}',
            at(day, tm[cat]!));
      }
    }
    return out;
  }

  Future<void> sync() async {
    if (!ready) return;
    if (_syncing) {
      _again = true;
      return;
    }
    _syncing = true;
    try {
      deliverDue();
      _prune();
      final now = DateTime.now();
      final desired = <String, Notif>{for (final n in _build(now)) n.key: n};
      final old = <String, Notif>{for (final p in store.plan) p.key: p};

      var exact = false;
      try {
        exact = await _android?.canScheduleExactNotifications() ?? false;
      } catch (_) {}

      var pendingIds = <int>{};
      try {
        final pending = await _plugin.pendingNotificationRequests();
        final desiredIds = desired.keys.map(_id).toSet();
        for (final p in pending) {
          if (p.id != 9001 && !desiredIds.contains(p.id))
            await _plugin.cancel(p.id);
        }
        pendingIds = pending.map((p) => p.id).toSet();
      } catch (_) {}

      if (allowed.value) {
        for (final n in desired.values) {
          final o = old[n.key];
          final same = o != null &&
              o.at == n.at &&
              o.title == n.title &&
              o.body == n.body;
          if (same && pendingIds.contains(_id(n.key))) continue;
          try {
            final u = DateTime.fromMillisecondsSinceEpoch(n.at).toUtc();
            await _plugin.zonedSchedule(
              _id(n.key),
              n.title,
              n.body,
              tz.TZDateTime.utc(
                  u.year, u.month, u.day, u.hour, u.minute, u.second),
              _details(n.cat, n.body),
              androidScheduleMode: exact
                  ? AndroidScheduleMode.exactAllowWhileIdle
                  : AndroidScheduleMode.inexactAllowWhileIdle,
              payload: n.cat,
            );
          } catch (_) {}
        }
      }

      store.plan = desired.values.toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      store.saveNotifs();
    } finally {
      _syncing = false;
      if (_again) {
        _again = false;
        requestSync();
      }
    }
  }
}

// ───────────────────────── notification UI ─────────────────────────
DateTime? _lastPush;

/// Pushes a screen with a fluid horizontal drift and fade: the new screen enters
/// from the right and the one below drifts subtly left; going back plays the reverse.
/// A rapid double-tap within 260 ms is ignored so a destination is never pushed twice.
Future<void> openScreen(BuildContext context, Widget page,
    {bool bypassDebounce = false}) {
  final now = DateTime.now();
  if (!bypassDebounce &&
      _lastPush != null &&
      now.difference(_lastPush!) < const Duration(milliseconds: 260)) {
    return Future.value();
  }
  _lastPush = now;
  final reduce = MediaQuery.disableAnimationsOf(context);
  return Navigator.of(context).push(PageRouteBuilder(
    transitionDuration:
        reduce ? Duration.zero : const Duration(milliseconds: 260),
    reverseTransitionDuration:
        reduce ? Duration.zero : const Duration(milliseconds: 220),
    pageBuilder: (_, __, ___) => page,
    transitionsBuilder: (ctx, anim, secondary, child) {
      if (MediaQuery.disableAnimationsOf(ctx)) return child;
      final inC = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic);
      final outC = CurvedAnimation(
          parent: secondary,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic);
      final fadeIn = CurvedAnimation(
          parent: anim,
          curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
          reverseCurve: Curves.easeIn);
      return SlideTransition(
        position: Tween<Offset>(begin: Offset.zero, end: const Offset(-0.09, 0))
            .animate(outC),
        child: SlideTransition(
          position:
              Tween<Offset>(begin: const Offset(0.16, 0), end: Offset.zero)
                  .animate(inC),
          child: FadeTransition(opacity: fadeIn, child: child),
        ),
      );
    },
  ));
}

/// Used for MaterialPageRoute and the first (home) route so transitions stay
/// consistent with openScreen and respect reduced-motion preferences.
class _DriftTransitions extends PageTransitionsBuilder {
  const _DriftTransitions();
  @override
  Widget buildTransitions<T>(
      PageRoute<T> route,
      BuildContext context,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final out = CurvedAnimation(
        parent: secondaryAnimation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic);
    final drifted = SlideTransition(
      position: Tween<Offset>(begin: Offset.zero, end: const Offset(-0.09, 0))
          .animate(out),
      child: child,
    );
    if (route.isFirst) return drifted;
    final inC = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic);
    final fadeIn = CurvedAnimation(
        parent: animation,
        curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
        reverseCurve: Curves.easeIn);
    return SlideTransition(
      position: Tween<Offset>(begin: const Offset(0.16, 0), end: Offset.zero)
          .animate(inC),
      child: FadeTransition(opacity: fadeIn, child: drifted),
    );
  }
}

Widget screenFrame(BuildContext c, Widget body) {
  final d = isDark(c);
  return AnnotatedRegion<SystemUiOverlayStyle>(
    value: (d ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
        .copyWith(statusBarColor: Colors.transparent),
    child: Stack(children: [
      const Positioned.fill(child: Background()),
      Scaffold(
          backgroundColor: Colors.transparent, body: SafeArea(child: body)),
    ]),
  );
}

class SubHeader extends StatelessWidget {
  final String title, subtitle;
  final List<Widget> actions;
  const SubHeader(
      {super.key,
      required this.title,
      required this.subtitle,
      this.actions = const []});
  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
      child: Row(children: [
        GlassIconBtn(Icons.arrow_back_ios_new_rounded,
            () => Navigator.of(context).pop()),
        const SizedBox(width: 14),
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: TextStyle(
                      fontSize: 26, fontWeight: FontWeight.w800, color: on)),
              Text(subtitle,
                  style: TextStyle(fontSize: 13.5, color: on.withOpacity(0.6))),
            ]),
          ),
        ),
        for (final a in actions) ...[const SizedBox(width: 10), a],
      ]),
    );
  }
}

class NotificationBell extends StatelessWidget {
  const NotificationBell({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final n = store.unread;
        return Stack(clipBehavior: Clip.none, children: [
          GlassIconBtn(
            n > 0
                ? Icons.notifications_active_rounded
                : Icons.notifications_none_rounded,
            () => openScreen(c, const NotificationCenterPage()),
          ),
          Positioned(
            top: -5,
            right: -5,
            child: AnimatedScale(
              scale: n > 0 ? 1 : 0,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutBack,
              child: Container(
                constraints: const BoxConstraints(minWidth: 19),
                height: 19,
                padding: const EdgeInsets.symmetric(horizontal: 5),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: kExam,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isDark(c) ? const Color(0xFF15102E) : Colors.white,
                    width: 1.5,
                  ),
                ),
                child: Text(n > 9 ? '9+' : '$n',
                    style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white)),
              ),
            ),
          ),
        ]);
      },
    );
  }
}

class NotificationCenterPage extends StatefulWidget {
  const NotificationCenterPage({super.key});
  @override
  State<NotificationCenterPage> createState() => _NotificationCenterPageState();
}

class _NotificationCenterPageState extends State<NotificationCenterPage> {
  String filter = 'all';

  String _group(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    if (sameDay(t, now)) return 'TODAY';
    if (sameDay(t, DateTime(now.year, now.month, now.day - 1)))
      return 'YESTERDAY';
    return DateFormat('d MMMM yyyy').format(t).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final on = onSurf(c);
          final items = store.inbox
              .where((n) => filter == 'all' || n.cat == filter)
              .toList()
            ..sort((a, b) => b.at.compareTo(a.at));
          final unread = store.unread;
          final children = <Widget>[];
          String? last;
          for (var i = 0; i < items.length; i++) {
            final g = _group(items[i].at);
            if (g != last) {
              children.add(Padding(
                key: ValueKey('g_$g'),
                padding: const EdgeInsets.fromLTRB(24, 6, 20, 10),
                child: Text(g,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: on.withOpacity(0.5))),
              ));
              last = g;
            }
            children.add(NotifTile(
                key: ValueKey('n_${items[i].key}'), n: items[i], index: i));
          }
          return Column(children: [
            SubHeader(
              title: 'Notifications',
              subtitle: unread == 0 ? 'All caught up' : '$unread unread',
              actions: [
                GlassIconBtn(Icons.tune_rounded,
                    () => openScreen(c, const NotificationSettingsPage())),
              ],
            ),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: ['all', ...kNotifCats].map((f) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(f == 'all' ? 'All' : catLabel(f)),
                      selected: filter == f,
                      selectedColor: kAccent.withOpacity(0.35),
                      onSelected: (_) => setState(() => filter = f),
                    ),
                  );
                }).toList(),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOutCubic,
              child: unread > 0
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: store.markAllRead,
                          icon: const Icon(Icons.done_all_rounded, size: 18),
                          label: const Text('Mark all as read'),
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity, height: 8),
            ),
            Expanded(
              child: items.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.only(top: 20),
                      children: const [
                        EmptyCard(Icons.notifications_none_rounded,
                            'Nothing here yet.\nYour reminders will show up as they arrive.'),
                      ],
                    )
                  : RevealList(
                      page: 'nc',
                      padding: const EdgeInsets.only(bottom: 30),
                      children: children,
                    ),
            ),
          ]);
        },
      ),
    );
  }
}

class NotifTile extends StatelessWidget {
  final Notif n;
  final int index;
  const NotifTile({super.key, required this.n, required this.index});
  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final col = catColor(n.cat);
    final unread = !n.read;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: Duration.zero,
      curve: Curves.easeOutCubic,
      builder: (ctx, v, child) => Opacity(
        opacity: v,
        child:
            Transform.translate(offset: Offset(0, (1 - v) * 14), child: child),
      ),
      child: Dismissible(
        key: ValueKey(n.key),
        direction: DismissDirection.endToStart,
        onDismissed: (_) => store.deleteNotif(n.key),
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 26),
          margin: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          decoration: BoxDecoration(
            color: kBad.withOpacity(0.22),
            borderRadius: BorderRadius.circular(24),
          ),
          child: const Icon(Icons.delete_outline_rounded, color: kBad),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Glass(
            padding: const EdgeInsets.all(14),
            onTap: () {
              store.markRead(n.key);
              Navigator.of(context).pop();
              navIndex.value = tabFor(n.cat);
            },
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: col.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(catIcon(n.cat), color: col),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(n.title,
                          style: TextStyle(
                              fontSize: 15.5,
                              fontWeight:
                                  unread ? FontWeight.w800 : FontWeight.w600,
                              color: on.withOpacity(unread ? 1 : 0.8))),
                      const SizedBox(height: 2),
                      Text(n.body,
                          style: TextStyle(
                              fontSize: 13, color: on.withOpacity(0.65))),
                      const SizedBox(height: 8),
                      Row(children: [
                        Pill(catLabel(n.cat), col),
                        const SizedBox(width: 8),
                        Text(notifTime(n.at),
                            style: TextStyle(
                                fontSize: 12, color: on.withOpacity(0.55))),
                      ]),
                    ]),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  width: unread ? 10 : 0,
                  height: unread ? 10 : 0,
                  decoration: const BoxDecoration(
                      color: kAccent, shape: BoxShape.circle),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class NotificationSettingsPage extends StatelessWidget {
  const NotificationSettingsPage({super.key});

  static const Map<String, String> desc = {
    'habit': 'A daily nudge, skipped once all your habits are done',
    'assignment': 'The day before and on the due date',
    'exam': '3 days before, the day before and on exam day',
    'attendance': 'Weekday prompt, skipped once you have marked it',
  };

  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final on = onSurf(c);
          return RevealList(
            page: 'ns',
            padding: const EdgeInsets.only(bottom: 40),
            children: [
              const SubHeader(
                  title: 'Reminder settings', subtitle: 'Choose what and when'),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                child: ValueListenableBuilder<bool>(
                  valueListenable: notifier.allowed,
                  builder: (ctx, ok, _) => Glass(
                    padding: const EdgeInsets.all(14),
                    child: Row(children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: (ok ? kPresent : kBad).withOpacity(0.2),
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Icon(
                          ok
                              ? Icons.notifications_active_rounded
                              : Icons.notifications_off_rounded,
                          color: ok ? kPresent : kBad,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                  ok
                                      ? 'Notifications are on'
                                      : 'Notifications are blocked',
                                  style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                      color: on)),
                              Text(
                                ok
                                    ? 'Reminders arrive even when the app is closed'
                                    : "Allow them in your phone's Settings > Apps > StudyFlow",
                                style: TextStyle(
                                    fontSize: 12.5, color: on.withOpacity(0.6)),
                              ),
                            ]),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () async {
                          if (ok) {
                            await notifier.sendTest();
                          } else {
                            await notifier.requestPermission();
                          }
                        },
                        child: Text(ok ? 'Test' : 'Allow'),
                      ),
                    ]),
                  ),
                ),
              ),
              ...kNotifCats.map((cat) {
                final enabled = store.nOn[cat] == true;
                final mins = store.nTime[cat]!;
                final col = catColor(cat);
                return Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Glass(
                    padding: const EdgeInsets.all(14),
                    child: Column(children: [
                      Row(children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: col.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Icon(catIcon(cat), color: col),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(catLabel(cat),
                                    style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        color: on)),
                                Text(desc[cat]!,
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: on.withOpacity(0.6))),
                              ]),
                        ),
                        Switch(
                          value: enabled,
                          activeTrackColor: kAccent,
                          onChanged: (v) => store.setNotifOn(cat, v),
                        ),
                      ]),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: enabled
                            ? Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () async {
                                    final t = await showTimePicker(
                                      context: c,
                                      initialTime: TimeOfDay(
                                          hour: mins ~/ 60, minute: mins % 60),
                                    );
                                    if (t != null)
                                      store.setNotifTime(
                                          cat, t.hour * 60 + t.minute);
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 12),
                                    decoration: BoxDecoration(
                                      color: on.withOpacity(0.07),
                                      borderRadius: BorderRadius.circular(16),
                                    ),
                                    child: Row(children: [
                                      Icon(Icons.schedule_rounded,
                                          size: 20, color: col),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text('Remind me at',
                                            style: TextStyle(
                                                color: on.withOpacity(0.7))),
                                      ),
                                      Text(
                                        TimeOfDay(
                                                hour: mins ~/ 60,
                                                minute: mins % 60)
                                            .format(c),
                                        style: TextStyle(
                                            fontWeight: FontWeight.w800,
                                            color: on),
                                      ),
                                      const SizedBox(width: 6),
                                      Icon(Icons.edit_rounded,
                                          size: 16, color: on.withOpacity(0.5)),
                                    ]),
                                  ),
                                ),
                              )
                            : const SizedBox(width: double.infinity),
                      ),
                    ]),
                  ),
                );
              }),
              Padding(
                padding: const EdgeInsets.fromLTRB(26, 4, 26, 0),
                child: Text(
                  'Reminders stay in sync with your habits, assignments, exams and attendance. Completed or deleted items never send reminders.',
                  style: TextStyle(fontSize: 12, color: on.withOpacity(0.5)),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ───────────────────────── motion system ─────────────────────────
const kRevealDuration = Duration(milliseconds: 240);
const int kStaggerMs = 30;
const double kRevealShift = 10;

class _RevealData extends InheritedWidget {
  final Set<String> seen;
  const _RevealData({required this.seen, required super.child});
  static Set<String>? of(BuildContext c) =>
      c.getInheritedWidgetOfExactType<_RevealData>()?.seen;
  @override
  bool updateShouldNotify(_RevealData old) => false;
}

/// Remembers which items were already revealed while a screen is open,
/// so scrolling back never replays an animation. A new screen visit starts fresh.
class RevealScope extends StatefulWidget {
  final Widget child;
  const RevealScope({super.key, required this.child});
  @override
  State<RevealScope> createState() => _RevealScopeState();
}

class _RevealScopeState extends State<RevealScope> {
  final Set<String> _seen = {};
  @override
  Widget build(BuildContext context) =>
      _RevealData(seen: _seen, child: widget.child);
}

/// Fade + upward slide. Staggered when the item is on screen as the page opens,
/// and triggered individually when it scrolls into view.
class Reveal extends StatefulWidget {
  final String id;
  final int index;
  final Widget child;
  Reveal({required this.id, this.index = 0, required this.child})
      : super(key: ValueKey('rv_$id'));
  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> {
  bool _shown = false;
  bool _first = true;
  Timer? _timer;
  ScrollPosition? _pos;
  Set<String>? _seen;

  @override
  void initState() {
    super.initState();
    _seen = _RevealData.of(context);
    if (_seen?.contains(widget.id) ?? false) {
      _shown = true;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _attach();
    });
  }

  void _attach() {
    if (_shown) return;
    _pos = Scrollable.maybeOf(context)?.position;
    _pos?.addListener(_check);
    _check();
  }

  void _check() {
    if (_shown || !mounted) return;
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return;
    final top = ro.localToGlobal(Offset.zero).dy;
    final h = MediaQuery.sizeOf(context).height;
    if (top < h - 100) {
      _pos?.removeListener(_check);
      _seen?.add(widget.id);
      final delay =
          _first ? (widget.index < 5 ? widget.index : 5) * kStaggerMs : 0;
      if (delay == 0) {
        setState(() => _shown = true);
      } else {
        _timer = Timer(Duration(milliseconds: delay), () {
          if (mounted) setState(() => _shown = true);
        });
      }
    }
    _first = false;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pos?.removeListener(_check);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: _shown ? 1.0 : 0.0),
      duration: kRevealDuration,
      curve: Curves.easeOutCubic,
      builder: (c, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
            offset: Offset(0, (1 - v) * kRevealShift), child: child),
      ),
      child: widget.child,
    );
  }
}

String _revealId(Widget w, Map<String, int> counts) {
  final k = w.key;
  if (k is ValueKey) return 'k:${k.value}';
  if (w is SectionTitle) return 'st:${w.text}';
  if (w is EmptyCard) return 'ec:${w.text}';
  final t = w.runtimeType.toString();
  final n = counts[t] ?? 0;
  counts[t] = n + 1;
  return '$t#$n';
}

/// Drop-in replacement for ListView(children: ...) that adds entrance and scroll reveals.
class RevealList extends StatelessWidget {
  final String page;
  final EdgeInsetsGeometry? padding;
  final List<Widget> children;
  const RevealList(
      {super.key, required this.page, this.padding, required this.children});

  @override
  Widget build(BuildContext context) {
    final counts = <String, int>{};
    return RevealScope(
      child: ListView(
        padding: padding,
        children: [
          for (var i = 0; i < children.length; i++)
            Reveal(
                id: '$page/${_revealId(children[i], counts)}',
                index: i,
                child: children[i]),
        ],
      ),
    );
  }
}

/// Small scale + fade pop used for calendar event markers.
class PopIn extends StatelessWidget {
  final Widget child;
  const PopIn({super.key, required this.child});
  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      builder: (c, v, ch) => Opacity(
        opacity: v,
        child: Transform.scale(scale: 0.6 + 0.4 * v, child: ch),
      ),
      child: child,
    );
  }
}

/// Tab transition: incoming screen slides in from the direction of travel,
/// the outgoing screen fades out the other way.
class AnimatedPage extends StatefulWidget {
  final int index;
  final List<Widget> pages;
  const AnimatedPage({super.key, required this.index, required this.pages});
  @override
  State<AnimatedPage> createState() => _AnimatedPageState();
}

class _AnimatedPageState extends State<AnimatedPage> {
  int _dir = 1;

  @override
  void didUpdateWidget(AnimatedPage old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) _dir = widget.index > old.index ? 1 : -1;
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 240),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) {
        final incoming = child.key == ValueKey<int>(widget.index);
        final dx = 0.06 * _dir;
        final slide = SlideTransition(
          position: Tween<Offset>(
                  begin: Offset(incoming ? dx : -dx, 0), end: Offset.zero)
              .animate(anim),
          child: child,
        );
        return FadeTransition(opacity: anim, child: slide);
      },
      child: KeyedSubtree(
          key: ValueKey<int>(widget.index), child: widget.pages[widget.index]),
    );
  }
}

// ───────────────────────── habits: states, progress, streak tracker ─────────────────────────
enum HDay { inactive, complete, partial, missed, upcoming }

const kMissed = Color(0xFFDC2626);
const kPartial = kWarn;

DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

String fastKey(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, "0")}-${d.day.toString().padLeft(2, "0")}';

/// One shared rule for habit week indicators, graph and streak calculations.
/// Complete = daily target reached. Partial = progress made, target not reached.
/// Missed = a finished day with no completion. Days before the habit existed are
/// inactive; today (not yet over) and future days with no progress are upcoming.
HDay habitDay(Habit h, DateTime d, DateTime today) {
  final k = dayKey(d);
  if (h.days.contains(k)) return HDay.complete;
  if ((h.progress[k] ?? 0) > 0) return HDay.partial;
  if (!h.isScheduledOn(d)) return HDay.inactive;
  final c =
      h.created == null ? today : (DateTime.tryParse(h.created!) ?? today);
  if (d.isBefore(dateOnly(c))) return HDay.inactive;
  if (d.isBefore(today)) return HDay.missed;
  return HDay.upcoming;
}

BoxDecoration squareDeco(HDay st, Color on) {
  switch (st) {
    case HDay.complete:
      return BoxDecoration(
          color: kHabit, borderRadius: BorderRadius.circular(3.5));
    case HDay.partial:
      return BoxDecoration(
          color: kPartial, borderRadius: BorderRadius.circular(3.5));
    case HDay.missed:
      return BoxDecoration(
          color: kMissed.withOpacity(0.92),
          borderRadius: BorderRadius.circular(3.5));
    case HDay.upcoming:
      return BoxDecoration(
        borderRadius: BorderRadius.circular(3.5),
        border: Border.all(color: on.withOpacity(0.3), width: 1.2),
      );
    case HDay.inactive:
      return BoxDecoration(
          color: on.withOpacity(0.06),
          borderRadius: BorderRadius.circular(3.5));
  }
}

class HabitsTodayCard extends StatelessWidget {
  final int examCount;
  final int assignmentCount;
  final VoidCallback onExamsTap;
  final VoidCallback onAssignmentsTap;

  const HabitsTodayCard({
    super.key,
    required this.examCount,
    required this.assignmentCount,
    required this.onExamsTap,
    required this.onAssignmentsTap,
  });

  Widget _countTile({
    required BuildContext context,
    required String count,
    required String label,
    required IconData icon,
    required Color accent,
    required VoidCallback onTap,
  }) {
    final on = onSurf(context);
    final radius = BorderRadius.circular(16);
    return Material(
      color: accent.withValues(alpha: isDark(context) ? 0.13 : 0.1),
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Container(
          constraints: const BoxConstraints(minHeight: 70),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: accent.withValues(alpha: 0.22)),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.17),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: accent, size: 19),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      count,
                      style: TextStyle(
                        color: accent,
                        fontSize: 22,
                        height: 1,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: on.withValues(alpha: 0.76),
                        fontSize: 10.5,
                        height: 1.1,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final on = onSurf(c);
        final today = dateOnly(DateTime.now());
        final key = dayKey(today);
        final active = store.habits
            .where(
              (h) =>
                  h.isScheduledOn(today) ||
                  h.days.contains(key) ||
                  (h.progress[key] ?? 0) > 0,
            )
            .toList();
        final total = active.length;
        final done = active.where((h) => h.days.contains(key)).length;
        final remaining = total - done;
        final pct = total == 0 ? 0 : (done * 100 / total).round();
        final statusMessage = total == 0
            ? store.habits.isEmpty
                  ? 'Add a habit to get started.'
                  : 'No habits scheduled today.'
            : done == total
            ? 'All habits completed!'
            : null;
        final reduceMotion = MediaQuery.disableAnimationsOf(c);
        return Glass(
          padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
          onTap: () => openScreen(c, const HabitTrackerPage()),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Today\'s Habits Progress',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: on,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Build consistency, one habit at a time.',
                style: TextStyle(
                  fontSize: 12.5,
                  color: on.withValues(alpha: 0.65),
                ),
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  return SizedBox(
                    height: 33,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: Container(
                              color: on.withValues(
                                alpha: isDark(context) ? 0.14 : 0.11,
                              ),
                            ),
                          ),
                          TweenAnimationBuilder<double>(
                            tween: Tween<double>(begin: 0, end: pct / 100),
                            duration: reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 420),
                            curve: Curves.easeOutCubic,
                            builder: (context, progress, _) => Container(
                              width: constraints.maxWidth * progress,
                              height: 33,
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Color(0xFF8153E8),
                                    Color(0xFFB17AF5),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          Center(
                            child: Text(
                              '$pct%',
                              style: TextStyle(
                                color: pct >= 50 ? Colors.white : on,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                shadows: const [
                                  Shadow(
                                    color: Color(0x66000000),
                                    blurRadius: 3,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 10),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 12,
                runSpacing: 6,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        total > 0 && done == total
                            ? Icons.check_circle_rounded
                            : Icons.check_circle_outline_rounded,
                        color: kAccent,
                        size: 17,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '$done of $total completed',
                        style: TextStyle(
                          color: on.withValues(alpha: 0.76),
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                  if (total > 0)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.radio_button_unchecked_rounded,
                          color: on.withValues(alpha: 0.65),
                          size: 16,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '$remaining remaining',
                          style: TextStyle(
                            color: on.withValues(alpha: 0.76),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
              if (statusMessage != null) ...[
                const SizedBox(height: 5),
                Text(
                  statusMessage,
                  style: TextStyle(
                    color: on.withValues(alpha: 0.64),
                    fontSize: 11.5,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Divider(height: 1, color: on.withValues(alpha: 0.16)),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _countTile(
                      context: context,
                      count: '$examCount',
                      label: 'Upcoming Exams',
                      icon: Icons.event_note_rounded,
                      accent: kExam,
                      onTap: onExamsTap,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _countTile(
                      context: context,
                      count: '$assignmentCount',
                      label: 'Assignments Due',
                      icon: Icons.assignment_rounded,
                      accent: kAssign,
                      onTap: onAssignmentsTap,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
class HabitReorderList extends StatelessWidget {
  const HabitReorderList({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) => ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        itemCount: store.habits.length,
        onReorder: store.reorderHabits,
        proxyDecorator: (child, index, anim) => AnimatedBuilder(
          animation: anim,
          builder: (ctx, ch) {
            final t = Curves.easeOut.transform(anim.value);
            return Transform.scale(
              scale: 1 + 0.03 * t,
              child: Opacity(opacity: 1 - 0.12 * t, child: ch),
            );
          },
          child: Material(type: MaterialType.transparency, child: child),
        ),
        itemBuilder: (ctx, i) {
          final h = store.habits[i];
          return HabitTile(key: ValueKey('hab_${h.id}'), h: h);
        },
      ),
    );
  }
}

void openHabitDetailPage(BuildContext context, Habit habit) {
  openScreen(context, HabitDetailPage(habitId: habit.id));
}

class HabitDetailPage extends StatefulWidget {
  final String habitId;
  const HabitDetailPage({super.key, required this.habitId});
  @override
  State<HabitDetailPage> createState() => _HabitDetailPageState();
}

class _HabitDetailPageState extends State<HabitDetailPage> {
  bool editing = false;
  String historyPeriod = 'Month';
  DateTime historyAnchor = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final matches = store.habits.where((h) => h.id == widget.habitId);
        if (matches.isEmpty) {
          return screenFrame(context,
              const Center(child: Text('This habit is no longer available.')));
        }
        final habit = matches.first;
        final on = onSurf(context);
        final reduce = MediaQuery.disableAnimationsOf(context);
        final remMin = habit.reminderMinutes;
        final remLabel = habit.reminderEnabled && remMin != null
            ? TimeOfDay(hour: remMin ~/ 60, minute: remMin % 60).format(context)
            : null;
        return screenFrame(
            context,
            Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
                child: Row(children: [
                  GlassIconBtn(Icons.arrow_back_ios_new_rounded,
                      () => Navigator.of(context).pop()),
                  const SizedBox(width: 14),
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: kHabit.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(14)),
                    child: Icon(habitIconData(habit.iconKey),
                        color: kHabit, size: 23),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(habit.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              color: on))),
                  IconButton(
                    tooltip: 'Edit habit',
                    onPressed: () => showHabitSheet(context, habit: habit),
                    icon: Icon(Icons.edit_rounded, color: on.withOpacity(0.72)),
                  ),
                ]),
              ),
              Expanded(
                  child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 28),
                      children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Wrap(spacing: 8, runSpacing: 6, children: [
                        Pill(habit.scheduleSummary, kAccent),
                        Pill(habit.targetSummary, kHabit),
                        if (remLabel != null)
                          Pill('Reminder · $remLabel', kWarn),
                      ]),
                    ),
                    if (!habit.isBinary) ...[
                      Glass(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                        child: Row(children: [
                          Expanded(child: HabitProgressBar(habit: habit)),
                          const SizedBox(width: 12),
                          HabitCompletionButton(habit: habit, size: 42),
                        ]),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Row(children: [
                      const Expanded(child: SectionTitle('Calendar')),
                      Text(editing ? 'Editing' : 'View only',
                          style: TextStyle(
                              fontSize: 11,
                              color: editing ? kHabit : on.withOpacity(0.5),
                              fontWeight: FontWeight.w700)),
                    ]),
                    HabitCalendarHeatmap(
                      habit: habit,
                      editing: editing,
                      onDateTap: (date) => _editDate(context, habit, date),
                    ),
                    const SizedBox(height: 8),
                    Center(
                        child: TextButton.icon(
                      onPressed: () => setState(() => editing = !editing),
                      icon: Icon(
                          editing
                              ? Icons.check_rounded
                              : Icons.edit_calendar_rounded,
                          size: 18),
                      label: Text(editing ? 'Done' : 'Edit'),
                      style: TextButton.styleFrom(foregroundColor: kAccent),
                    )),
                    const SizedBox(height: 12),
                    Row(children: [
                      const Expanded(child: SectionTitle('History')),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Previous ${historyPeriod.toLowerCase()}',
                        onPressed: () => setState(() => historyAnchor =
                            _shiftHistory(historyAnchor, historyPeriod, -1)),
                        icon: const Icon(Icons.chevron_left_rounded),
                      ),
                      PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        onSelected: (value) => setState(() {
                          historyPeriod = value;
                          historyAnchor = _periodStart(DateTime.now(), value);
                        }),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'Week', child: Text('Week')),
                          PopupMenuItem(value: 'Month', child: Text('Month')),
                          PopupMenuItem(
                              value: 'Quarter', child: Text('Quarter')),
                          PopupMenuItem(value: 'Year', child: Text('Year')),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 2, vertical: 8),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(_historyLabel(historyAnchor, historyPeriod),
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: on)),
                            Icon(Icons.arrow_drop_down_rounded,
                                size: 16, color: on.withOpacity(0.65)),
                          ]),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Next ${historyPeriod.toLowerCase()}',
                        onPressed: () => setState(() => historyAnchor =
                            _shiftHistory(historyAnchor, historyPeriod, 1)),
                        icon: const Icon(Icons.chevron_right_rounded),
                      ),
                    ]),
                    AnimatedSwitcher(
                      duration: reduce
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: HabitHistoryChart(
                        key: ValueKey(
                          '$historyPeriod|${dayKey(historyAnchor)}|${habit.days.join(",")}|${habit.progress.entries.map((e) => "${e.key}:${e.value}").join(",")}',
                        ),
                        habit: habit,
                        period: historyPeriod,
                        selectedMonth: historyAnchor,
                      ),
                    ),
                  ])),
            ]));
      },
    );
  }

  DateTime _periodStart(DateTime date, String period) {
    final d = dateOnly(date);
    if (period == 'Week') return addDays(d, -(d.weekday - 1));
    if (period == 'Quarter')
      return DateTime(d.year, ((d.month - 1) ~/ 3) * 3 + 1);
    if (period == 'Year') return DateTime(d.year);
    return DateTime(d.year, d.month);
  }

  DateTime _shiftHistory(DateTime anchor, String period, int amount) {
    if (period == 'Week') return addDays(anchor, 7 * amount);
    if (period == 'Quarter')
      return DateTime(anchor.year, anchor.month + 3 * amount);
    if (period == 'Year') return DateTime(anchor.year + amount);
    return DateTime(anchor.year, anchor.month + amount);
  }

  String _historyLabel(DateTime anchor, String period) {
    if (period == 'Week') {
      final start = addDays(dateOnly(anchor), -(dateOnly(anchor).weekday - 1));
      final end = addDays(start, 6);
      if (start.year != end.year) {
        return '${DateFormat('d MMM yyyy').format(start)}–${DateFormat('d MMM yyyy').format(end)}';
      }
      return '${DateFormat('d MMM').format(start)}–${DateFormat('d MMM yyyy').format(end)}';
    }
    if (period == 'Quarter')
      return 'Q${((anchor.month - 1) ~/ 3) + 1} ${anchor.year}';
    if (period == 'Year') return '${anchor.year}';
    return DateFormat('MMM yyyy').format(anchor);
  }

  Future<void> _editDate(
      BuildContext context, Habit habit, DateTime date) async {
    if (dateOnly(date).isAfter(dateOnly(DateTime.now()))) return;
    final on = onSurf(context);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 34),
        child: Glass(
          radius: 24,
          padding: EdgeInsets.zero,
          opacity: isDark(dialogContext) ? 0.22 : 0.94,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 22),
                child: Column(children: [
                  Text('Notes',
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: on)),
                  const SizedBox(height: 5),
                  Text(DateFormat('EEE, d MMM yyyy').format(date),
                      style:
                          TextStyle(fontSize: 12, color: on.withOpacity(0.55))),
                ])),
            Divider(height: 1, color: on.withOpacity(0.12)),
            Row(children: [
              Expanded(
                  child: InkWell(
                borderRadius:
                    const BorderRadius.only(bottomLeft: Radius.circular(24)),
                onTap: () {
                  store.setHabitDay(habit, date, true);
                  Navigator.pop(dialogContext);
                },
                child: const SizedBox(
                    height: 68,
                    child: Center(
                        child: Icon(Icons.check_rounded,
                            color: kHabit, size: 30))),
              )),
              Container(width: 1, height: 68, color: on.withOpacity(0.12)),
              Expanded(
                  child: InkWell(
                borderRadius:
                    const BorderRadius.only(bottomRight: Radius.circular(24)),
                onTap: () {
                  store.setHabitDay(habit, date, false);
                  Navigator.pop(dialogContext);
                },
                child: SizedBox(
                    height: 68,
                    child: Center(
                        child: Icon(Icons.close_rounded,
                            color: on.withOpacity(0.55), size: 30))),
              )),
            ]),
          ]),
        ),
      ),
    );
  }
}

class HabitCalendarHeatmap extends StatefulWidget {
  final Habit habit;
  final bool editing;
  final ValueChanged<DateTime> onDateTap;
  const HabitCalendarHeatmap(
      {super.key,
      required this.habit,
      required this.editing,
      required this.onDateTap});

  @override
  State<HabitCalendarHeatmap> createState() => _HabitCalendarHeatmapState();
}

class _HabitCalendarHeatmapState extends State<HabitCalendarHeatmap> {
  late DateTime _selectedMonth;
  int _monthDir = 1;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedMonth = DateTime(now.year, now.month);
  }

  @override
  void didUpdateWidget(covariant HabitCalendarHeatmap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.habit.id != widget.habit.id) {
      final now = DateTime.now();
      _selectedMonth = DateTime(now.year, now.month);
      _monthDir = 1;
    }
  }

  void _shiftMonth(int delta) {
    setState(() {
      _monthDir = delta >= 0 ? 1 : -1;
      _selectedMonth =
          DateTime(_selectedMonth.year, _selectedMonth.month + delta);
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = dateOnly(DateTime.now());
    final on = onSurf(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    return Glass(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Previous month',
            onPressed: () => _shiftMonth(-1),
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration:
                  reduce ? Duration.zero : const Duration(milliseconds: 200),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: child,
              ),
              child: Center(
                key: ValueKey(
                    'cal_hdr_${_selectedMonth.year}_${_selectedMonth.month}'),
                child: Text(DateFormat('MMMM yyyy').format(_selectedMonth),
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w800, color: on)),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Next month',
            onPressed: () => _shiftMonth(1),
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ]),
        AnimatedSize(
          duration: reduce ? Duration.zero : const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: widget.editing
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                      'Select a past or current date to update its status.',
                      style:
                          TextStyle(fontSize: 11, color: on.withOpacity(0.58))),
                )
              : const SizedBox(width: double.infinity),
        ),
        AnimatedSize(
          duration: reduce ? Duration.zero : const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.hardEdge,
          child: AnimatedSwitcher(
            duration:
                reduce ? Duration.zero : const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              alignment: Alignment.topCenter,
              clipBehavior: Clip.none,
              children: [
                for (final prev in previousChildren)
                  Positioned(top: 0, left: 0, right: 0, child: prev),
                if (currentChild != null) currentChild,
              ],
            ),
            transitionBuilder: (child, anim) {
              if (reduce) return child;
              final isIncoming = child.key ==
                  ValueKey(
                      'cal_${_selectedMonth.year}_${_selectedMonth.month}');
              final offsetX = (isIncoming ? 0.05 : -0.05) * _monthDir;
              return FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position:
                      Tween<Offset>(begin: Offset(offsetX, 0), end: Offset.zero)
                          .animate(anim),
                  child: child,
                ),
              );
            },
            child: KeyedSubtree(
              key: ValueKey(
                  'cal_${_selectedMonth.year}_${_selectedMonth.month}'),
              child: _month(context, _selectedMonth, now, on, reduce),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _month(BuildContext context, DateTime month, DateTime today, Color on,
      bool reduce) {
    final first = DateTime(month.year, month.month, 1);
    final offset = first.weekday - 1;
    final count = DateUtils.getDaysInMonth(month.year, month.month);
    final completed = widget.habit.days.toSet();
    final weeks = ((offset + count + 6) ~/ 7);
    return LayoutBuilder(builder: (context, constraints) {
      final cellSize = (constraints.maxWidth / 7).clamp(32.0, 42.0).toDouble();
      return Center(
        child: Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (final label in const ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
              SizedBox(
                width: cellSize,
                height: 25,
                child: Center(
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: on.withOpacity(0.48))),
                ),
              ),
          ]),
          for (int week = 0; week < weeks; week++)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(7, (weekday) {
                final day = week * 7 + weekday - offset + 1;
                if (day < 1 || day > count)
                  return SizedBox(width: cellSize, height: cellSize);
                final date = DateTime(month.year, month.month, day);
                final k = dayKey(date);
                final future = date.isAfter(today);
                final done = completed.contains(k);
                final partial = !done && (widget.habit.progress[k] ?? 0) > 0;
                final scheduled = widget.habit.isScheduledOn(date);
                final isToday = sameDay(date, today);
                final fill = done
                    ? kHabit
                    : (partial
                        ? kPartial.withOpacity(0.28)
                        : on.withOpacity(
                            future ? 0.025 : (scheduled ? 0.075 : 0.03)));
                return SizedBox(
                  width: cellSize,
                  height: cellSize,
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(9),
                        onTap: widget.editing && !future
                            ? () => widget.onDateTap(date)
                            : null,
                        child: AnimatedContainer(
                          duration: reduce
                              ? Duration.zero
                              : const Duration(milliseconds: 160),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: fill,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: isToday
                                  ? kAccent
                                  : (partial
                                      ? kPartial.withOpacity(0.75)
                                      : (widget.editing && !future
                                          ? kAccent.withOpacity(0.34)
                                          : on.withOpacity(0.045))),
                              width: isToday ? 1.8 : 1,
                            ),
                          ),
                          child: Text(
                            '$day',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: done || isToday || partial
                                  ? FontWeight.w800
                                  : FontWeight.w500,
                              color: done
                                  ? Colors.white
                                  : (partial
                                      ? on
                                      : on.withOpacity(future
                                          ? 0.22
                                          : (scheduled ? 0.72 : 0.36))),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
        ]),
      );
    });
  }
}

class _HabitBucket {
  final String label;
  final int value;
  final double partialRatio;
  const _HabitBucket(this.label, this.value, {this.partialRatio = 0});
}

class HabitHistoryReport {
  final DateTime start;
  final DateTime end;
  final List<_HabitBucket> buckets;
  final int totalCompleted;
  final int totalDays;
  final int scheduledDays;
  final bool hasPartial;
  const HabitHistoryReport({
    required this.start,
    required this.end,
    required this.buckets,
    required this.totalCompleted,
    required this.totalDays,
    required this.scheduledDays,
    required this.hasPartial,
  });
}

HabitHistoryReport computeHabitHistory(Habit habit, String period,
    [DateTime? selectedPeriod]) {
  final dates = <DateTime>{};
  for (final raw in habit.days) {
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) dates.add(dateOnly(parsed));
  }
  final now = dateOnly(DateTime.now());
  final anchor = dateOnly(selectedPeriod ??
      DateTime(now.year, now.month, period == 'Week' ? now.day : 1));
  final target = habit.target > 0 ? habit.target : 1;

  late final DateTime start;
  late final DateTime end;
  late final List<_HabitBucket> buckets;

  if (period == 'Week') {
    start = addDays(anchor, -(anchor.weekday - 1));
    end = addDays(start, 6);
    buckets = List.generate(7, (i) {
      final day = addDays(start, i);
      final done = dates.contains(day);
      final prog = done ? 0 : (habit.progress[dayKey(day)] ?? 0);
      final partial = (!done && prog > 0)
          ? (prog / target).clamp(0.08, 0.96).toDouble()
          : 0.0;
      return _HabitBucket(DateFormat('E d').format(day), done ? 1 : 0,
          partialRatio: partial);
    });
  } else if (period == 'Month') {
    start = DateTime(anchor.year, anchor.month, 1);
    final daysInMonth = DateUtils.getDaysInMonth(start.year, start.month);
    end = DateTime(start.year, start.month, daysInMonth);
    buckets = List.generate(daysInMonth, (i) {
      final day = DateTime(start.year, start.month, i + 1);
      final done = dates.contains(day);
      final prog = done ? 0 : (habit.progress[dayKey(day)] ?? 0);
      final partial = (!done && prog > 0)
          ? (prog / target).clamp(0.08, 0.96).toDouble()
          : 0.0;
      return _HabitBucket('${i + 1}', done ? 1 : 0, partialRatio: partial);
    });
  } else if (period == 'Quarter') {
    final qStartMonth = ((anchor.month - 1) ~/ 3) * 3 + 1;
    start = DateTime(anchor.year, qStartMonth, 1);
    end = DateTime(anchor.year, qStartMonth + 3, 0);
    buckets = List.generate(3, (i) {
      final month = DateTime(start.year, start.month + i, 1);
      final value = dates
          .where((d) => d.year == month.year && d.month == month.month)
          .length;
      return _HabitBucket(DateFormat('MMM').format(month), value);
    });
  } else {
    start = DateTime(anchor.year, 1, 1);
    end = DateTime(anchor.year, 12, 31);
    buckets = List.generate(12, (i) {
      final month = DateTime(start.year, i + 1, 1);
      final value = dates
          .where((d) => d.year == month.year && d.month == month.month)
          .length;
      return _HabitBucket(DateFormat('MMM').format(month), value);
    });
  }

  var totalCompleted = 0;
  var totalDays = 0;
  var scheduledDays = 0;
  var hasPartial = false;
  for (var d = start; !d.isAfter(end); d = addDays(d, 1)) {
    totalDays++;
    if (habit.isScheduledOn(d)) scheduledDays++;
    if (dates.contains(d)) totalCompleted++;
    if ((habit.progress[dayKey(d)] ?? 0) > 0) hasPartial = true;
  }

  return HabitHistoryReport(
    start: start,
    end: end,
    buckets: buckets,
    totalCompleted: totalCompleted,
    totalDays: totalDays,
    scheduledDays: scheduledDays,
    hasPartial: hasPartial,
  );
}

List<_HabitBucket> _habitBuckets(Habit habit, String period,
        [DateTime? selectedPeriod]) =>
    computeHabitHistory(habit, period, selectedPeriod).buckets;

class HabitHistoryChart extends StatelessWidget {
  final Habit habit;
  final String period;
  final DateTime? selectedMonth;
  const HabitHistoryChart(
      {super.key,
      required this.habit,
      required this.period,
      this.selectedMonth});
  @override
  Widget build(BuildContext context) {
    final report = computeHabitHistory(habit, period, selectedMonth);
    final buckets = report.buckets;
    final on = onSurf(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final maxValue = buckets.fold<int>(0, (m, b) => m > b.value ? m : b.value);
    final denom = habit.isEveryDay ? report.totalDays : report.scheduledDays;
    final pct = denom > 0
        ? ((report.totalCompleted * 100) / denom).round().clamp(0, 100)
        : 0;
    final summaryText =
        '${report.totalCompleted} ${report.totalCompleted == 1 ? 'day' : 'days'} completed';
    final rateText = denom > 0
        ? '$pct% of $denom ${habit.isEveryDay ? 'days' : 'scheduled'}'
        : 'No scheduled days';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Glass(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Row(children: [
                Expanded(
                  child: Text(summaryText,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: on)),
                ),
                Text(rateText,
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: on.withOpacity(0.58))),
              ]),
            ),
            if (report.totalCompleted == 0 && !report.hasPartial)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  habit.days.isEmpty
                      ? 'No completed days recorded yet.'
                      : 'No activity recorded in this ${period.toLowerCase()}.',
                  style: TextStyle(fontSize: 12, color: on.withOpacity(0.58)),
                ),
              ),
            SizedBox(
              height: 205,
              child: LayoutBuilder(builder: (context, constraints) {
                final minBarWidth = period == 'Month' ? 18.0 : 32.0;
                final contentWidth = math
                    .max(constraints.maxWidth, buckets.length * minBarWidth)
                    .toDouble();
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: contentWidth,
                    height: 205,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: reduce ? 1 : 0, end: 1),
                      duration: reduce
                          ? Duration.zero
                          : const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                      builder: (context, t, _) => CustomPaint(
                        painter: _HabitBarsPainter(
                          buckets,
                          maxValue,
                          kHabit,
                          kPartial,
                          on.withOpacity(0.12),
                          on.withOpacity(0.62),
                          t,
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
            const SizedBox(height: 8),
            Text(
              period == 'Week' || period == 'Month'
                  ? 'Daily completions'
                  : 'Monthly completions',
              style: TextStyle(fontSize: 11, color: on.withOpacity(0.52)),
            ),
          ])),
    );
  }
}

class _HabitBarsPainter extends CustomPainter {
  final List<_HabitBucket> buckets;
  final int maxValue;
  final Color barColor, partialColor, gridColor, labelColor;
  final double progress;
  _HabitBarsPainter(
    this.buckets,
    this.maxValue,
    this.barColor,
    this.partialColor,
    this.gridColor,
    this.labelColor,
    this.progress,
  );
  @override
  void paint(Canvas canvas, Size size) {
    const left = 24.0, right = 8.0, top = 22.0, bottom = 42.0;
    final chart =
        Rect.fromLTRB(left, top, size.width - right, size.height - bottom);
    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    final bars = Paint()..color = barColor;
    final partialPaint = Paint()..color = partialColor;
    final maxScale = math.max(1, maxValue);
    for (int i = 0; i <= 4; i++) {
      final y = chart.bottom - chart.height * i / 4;
      canvas.drawLine(Offset(chart.left, y), Offset(chart.right, y), grid);
    }
    void drawAxisTick(String text, double y) {
      final tp = TextPainter(
        text: TextSpan(
            text: text, style: TextStyle(color: labelColor, fontSize: 9.5)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(left - tp.width - 5, y - tp.height / 2));
    }

    drawAxisTick('$maxScale', chart.top);
    if (maxScale >= 2)
      drawAxisTick('${(maxScale / 2).round()}', chart.top + chart.height / 2);
    drawAxisTick('0', chart.bottom);

    if (buckets.isEmpty) return;
    final slot = chart.width / buckets.length;
    final barWidth = math.min(22.0, slot * 0.56).toDouble();
    for (int i = 0; i < buckets.length; i++) {
      final bucket = buckets[i];
      final effectiveRatio = bucket.value > 0
          ? bucket.value / maxScale
          : bucket.partialRatio / maxScale;
      final height = chart.height * effectiveRatio * progress;
      final x = chart.left + slot * i + (slot - barWidth) / 2;
      if (bucket.value > 0 || bucket.partialRatio > 0) {
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(x, chart.bottom - height, barWidth, height),
          const Radius.circular(5),
        );
        canvas.drawRRect(rect, bucket.value > 0 ? bars : partialPaint);
      }
      if (bucket.value > 0) {
        final label = TextPainter(
          text: TextSpan(
            text: '${bucket.value}',
            style: TextStyle(
                color: barColor, fontSize: 10, fontWeight: FontWeight.w800),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        label.paint(
          canvas,
          Offset(chart.left + slot * i + (slot - label.width) / 2,
              chart.bottom - height - label.height - 4),
        );
      }
      final xLabel = TextPainter(
        text: TextSpan(
            text: bucket.label,
            style: TextStyle(color: labelColor, fontSize: 9)),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
        maxLines: 2,
      )..layout(maxWidth: slot);
      xLabel.paint(
          canvas,
          Offset(chart.left + slot * i + (slot - xLabel.width) / 2,
              chart.bottom + 7));
    }
  }

  @override
  bool shouldRepaint(covariant _HabitBarsPainter old) =>
      old.buckets != buckets ||
      old.maxValue != maxValue ||
      old.barColor != barColor ||
      old.partialColor != partialColor ||
      old.gridColor != gridColor ||
      old.labelColor != labelColor ||
      old.progress != progress;
}

Future<void> showHabitDetails(BuildContext context, Habit h) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final on = onSurf(ctx);
      final since = h.created == null ? null : DateTime.parse(h.created!);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Container(
                    width: 56,
                    height: 56,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: kHabit.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child:
                        Icon(habitIconData(h.iconKey), size: 28, color: kHabit),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(h.name,
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: on)),
                          if (since != null)
                            Text(
                                'Tracking since ${DateFormat("d MMM yyyy").format(since)}',
                                style: TextStyle(
                                    fontSize: 13, color: on.withOpacity(0.6))),
                        ]),
                  ),
                ]),
                const SizedBox(height: 18),
                Row(children: [
                  Expanded(
                      child: MiniStat('${streak(h)}', 'Day streak', kWarn)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: MiniStat('${h.days.length}', 'Days done', kHabit)),
                ]),
                const SizedBox(height: 18),
                Row(children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        showHabitSheet(context, habit: h);
                      },
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: const Text('Edit'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: kBad,
                        side: BorderSide(color: kBad.withOpacity(0.5)),
                      ),
                      onPressed: () async {
                        if (await confirmAndDeleteHabit(ctx, h)) {
                          if (ctx.mounted) Navigator.pop(ctx);
                        }
                      },
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('Delete'),
                    ),
                  ),
                ]),
              ]),
        ),
      );
    },
  );
}

Future<void> showAssignmentDetails(BuildContext context, Assignment a) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final on = onSurf(ctx);
      final c = typeColor(a.type);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Pill(a.type, c),
                  const SizedBox(width: 8),
                  Pill(a.done ? 'Completed' : rel(a.date),
                      a.done ? kHabit : kAccent),
                ]),
                const SizedBox(height: 14),
                Text(assignmentHeading(a),
                    style: TextStyle(
                        fontSize: 22, fontWeight: FontWeight.w800, color: on)),
                if (a.faculty.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(a.faculty,
                        style: TextStyle(
                            fontSize: 13, color: on.withValues(alpha: 0.6))),
                  ),
                const SizedBox(height: 16),
                Row(children: [
                  Icon(Icons.event_rounded, size: 18, color: c),
                  const SizedBox(width: 8),
                  Text(DateFormat('EEEE, d MMMM yyyy').format(a.date),
                      style:
                          TextStyle(fontSize: 14, color: on.withOpacity(0.8))),
                ]),
                if (assignmentTimeLabel(a).isNotEmpty ||
                    a.classroom.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(spacing: 12, runSpacing: 6, children: [
                    if (a.classroom.trim().isNotEmpty)
                      Text('Room ${a.classroom.trim()}',
                          style: TextStyle(
                              fontSize: 13, color: on.withOpacity(0.7))),
                    if (assignmentTimeLabel(a).isNotEmpty)
                      Text(assignmentTimeLabel(a),
                          style: TextStyle(
                              fontSize: 13, color: on.withOpacity(0.7))),
                  ]),
                ],
                const SizedBox(height: 20),
                Row(children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        backgroundColor: kAccent,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        showAssignmentSheet(context, a: a);
                      },
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: const Text(
                        'Edit',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: kBad,
                        side: BorderSide(color: kBad.withOpacity(0.5)),
                      ),
                      onPressed: () async {
                        if (await confirmDelete(ctx, assignmentHeading(a))) {
                          store.deleteAssignment(a.id);
                          if (ctx.mounted) Navigator.pop(ctx);
                        }
                      },
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('Delete'),
                    ),
                  ),
                ]),
              ]),
        ),
      );
    },
  );
}

class GPoint {
  final String label;
  final double? value;
  const GPoint(this.label, this.value);
}

/// Completion rate (%) per bucket, from the same records as everything else.
/// Only finished days (or days already completed) count, so an unfinished
/// today never lowers the rate.
List<GPoint> graphPoints(String period, String habitId) {
  final today = dateOnly(DateTime.now());
  final habits = habitId == 'all'
      ? store.habits
      : store.habits.where((h) => h.id == habitId).toList();
  final sets = {for (final h in habits) h.id: h.days.toSet()};
  final created = {
    for (final h in habits)
      h.id: h.created == null ? today : DateTime.parse(h.created!),
  };

  double? rate(DateTime a, DateTime b) {
    var done = 0.0, total = 0;
    for (var d = a; !d.isAfter(b) && !d.isAfter(today); d = addDays(d, 1)) {
      final k = fastKey(d);
      for (final h in habits) {
        if (sets[h.id]!.contains(k)) {
          done += 1;
          total++;
        } else if ((h.progress[k] ?? 0) > 0) {
          done += h.progress[k]! / h.target;
          total++;
        } else if (!d.isBefore(created[h.id]!) && d.isBefore(today)) {
          total++;
        }
      }
    }
    return total == 0 ? null : done * 100 / total;
  }

  final pts = <GPoint>[];
  if (period == 'Day') {
    for (var i = 13; i >= 0; i--) {
      final d = addDays(today, -i);
      pts.add(GPoint('${d.day}', rate(d, d)));
    }
  } else if (period == 'Week') {
    final mon = addDays(today, -(today.weekday - 1));
    for (var i = 11; i >= 0; i--) {
      final st = addDays(mon, -7 * i);
      pts.add(GPoint('${st.day}/${st.month}', rate(st, addDays(st, 6))));
    }
  } else if (period == 'Month') {
    for (var i = 11; i >= 0; i--) {
      final st = DateTime(today.year, today.month - i, 1);
      pts.add(GPoint(DateFormat('MMM').format(st),
          rate(st, DateTime(st.year, st.month + 1, 0))));
    }
  } else if (period == 'Quarter') {
    final q0 = DateTime(today.year, ((today.month - 1) ~/ 3) * 3 + 1, 1);
    for (var i = 7; i >= 0; i--) {
      final st = DateTime(q0.year, q0.month - 3 * i, 1);
      pts.add(GPoint('Q${(st.month - 1) ~/ 3 + 1} ${st.year % 100}',
          rate(st, DateTime(st.year, st.month + 3, 0))));
    }
  } else {
    for (var i = 4; i >= 0; i--) {
      final y = today.year - i;
      pts.add(GPoint('$y', rate(DateTime(y, 1, 1), DateTime(y, 12, 31))));
    }
  }
  return pts;
}

class LineGraphPainter extends CustomPainter {
  final List<GPoint> pts;
  final Color line, text, grid;
  LineGraphPainter(this.pts, this.line, this.text, this.grid);

  void _label(Canvas canvas, String t, Offset at, double size, Color color,
      {bool center = false}) {
    final tp = TextPainter(
      text: TextSpan(text: t, style: TextStyle(fontSize: size, color: color)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, center ? Offset(at.dx - tp.width / 2, at.dy) : at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const left = 34.0, right = 10.0, top = 10.0, bottom = 24.0;
    final w = size.width - left - right;
    final h = size.height - top - bottom;
    final n = pts.length;
    if (n == 0 || w <= 0 || h <= 0) return;
    double xAt(int i) => n == 1 ? left + w / 2 : left + w * i / (n - 1);
    double yAt(double v) => top + h * (1 - v / 100);

    final gp = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final v in [0, 50, 100]) {
      final y = yAt(v.toDouble());
      canvas.drawLine(Offset(left, y), Offset(size.width - right, y), gp);
      _label(canvas, '$v%', Offset(0, y - 6), 10.5, text.withOpacity(0.55));
    }

    final linePaint = Paint()
      ..color = line
      ..strokeWidth = 2.4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    var run = <Offset>[];
    void flush() {
      if (run.length >= 2) {
        final path = Path()..moveTo(run.first.dx, run.first.dy);
        for (final o in run.skip(1)) {
          path.lineTo(o.dx, o.dy);
        }
        final area = Path.from(path)
          ..lineTo(run.last.dx, top + h)
          ..lineTo(run.first.dx, top + h)
          ..close();
        canvas.drawPath(
          area,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [line.withOpacity(0.28), line.withOpacity(0)],
            ).createShader(Rect.fromLTWH(left, top, w, h)),
        );
        canvas.drawPath(path, linePaint);
      }
      run = <Offset>[];
    }

    for (var i = 0; i < n; i++) {
      final v = pts[i].value;
      if (v == null) {
        flush();
      } else {
        run.add(Offset(xAt(i), yAt(v)));
      }
    }
    flush();

    for (var i = 0; i < n; i++) {
      final v = pts[i].value;
      if (v == null) continue;
      final o = Offset(xAt(i), yAt(v));
      canvas.drawCircle(o, 6.5, Paint()..color = line.withOpacity(0.22));
      canvas.drawCircle(o, 3.6, Paint()..color = line);
    }

    final dx = n == 1 ? w : w / (n - 1);
    final step = (38 / dx).ceil().clamp(1, n).toInt();
    for (var i = n - 1; i >= 0; i -= step) {
      _label(canvas, pts[i].label, Offset(xAt(i), size.height - bottom + 7), 10,
          text.withOpacity(0.6),
          center: true);
    }
  }

  @override
  bool shouldRepaint(LineGraphPainter old) => true;
}

class HabitGraphCard extends StatefulWidget {
  const HabitGraphCard({super.key});
  @override
  State<HabitGraphCard> createState() => _HabitGraphCardState();
}

class _HabitGraphCardState extends State<HabitGraphCard> {
  DateTime historyMonth = DateTime(DateTime.now().year, DateTime.now().month);
  String period = 'Week';
  String habitId = 'all';

  Widget _dropdown<T>(BuildContext c, T value, List<DropdownMenuItem<T>> items,
      ValueChanged<T?> onCh) {
    final on = onSurf(c);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: on.withOpacity(0.07),
        borderRadius: BorderRadius.circular(14),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          borderRadius: BorderRadius.circular(16),
          dropdownColor: isDark(c) ? const Color(0xFF1B1636) : Colors.white,
          icon: Icon(Icons.keyboard_arrow_down_rounded,
              color: on.withOpacity(0.6)),
          style:
              TextStyle(color: on, fontSize: 14, fontWeight: FontWeight.w600),
          items: items,
          onChanged: onCh,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final on = onSurf(c);
        final habits = store.habits;
        final sel = (habitId == 'all' || habits.any((h) => h.id == habitId))
            ? habitId
            : 'all';
        final pts = graphPoints(period, sel);
        final vals =
            pts.where((p) => p.value != null).map((p) => p.value!).toList();
        final avg =
            vals.isEmpty ? null : vals.reduce((a, b) => a + b) / vals.length;
        var cur = 0;
        for (final h in habits) {
          if (sel == 'all' || h.id == sel) {
            final s = streak(h);
            if (s > cur) cur = s;
          }
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          child: Glass(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: _dropdown<String>(
                    c,
                    period,
                    const ['Day', 'Week', 'Month', 'Quarter', 'Year']
                        .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                        .toList(),
                    (v) => setState(() => period = v ?? period),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: _dropdown<String>(
                    c,
                    sel,
                    [
                      const DropdownMenuItem(
                          value: 'all', child: Text('Overall')),
                      ...habits.map((h) => DropdownMenuItem(
                            value: h.id,
                            child:
                                Text(h.name, overflow: TextOverflow.ellipsis),
                          )),
                    ],
                    (v) => setState(() => habitId = v ?? 'all'),
                  ),
                ),
              ]),
              const SizedBox(height: 14),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: SizedBox(
                  key: ValueKey('$period|$sel'),
                  height: 190,
                  width: double.infinity,
                  child: CustomPaint(
                    painter:
                        LineGraphPainter(pts, kHabit, on, on.withOpacity(0.1)),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: MiniStat(avg == null ? '–' : '${avg.round()}%',
                        'Avg rate', kHabit)),
                const SizedBox(width: 10),
                Expanded(
                    child: MiniStat('$cur',
                        sel == 'all' ? 'Best streak' : 'Streak', kWarn)),
              ]),
            ]),
          ),
        );
      },
    );
  }
}

// ───────────────────────── tools hub ─────────────────────────
/// Every tool in the hub is described by a ToolDef. Adding a future tool means
/// adding one entry to kTools plus its page; nothing else changes.
class ToolDef {
  final String name, desc;
  final IconData icon;
  final Color color;
  final Widget Function() page;
  const ToolDef({
    required this.name,
    required this.desc,
    required this.icon,
    required this.color,
    required this.page,
  });
}

const kHabitTool = Color(0xFF6366F1);

final List<ToolDef> kTools = [
  ToolDef(
    name: 'Classes Manager',
    desc: 'Organise your weekly college timetable.',
    icon: Icons.calendar_month_rounded,
    color: kAccent,
    page: () => const ClassesManagerPage(),
  ),
  ToolDef(
    name: 'Habit Tracker',
    desc: 'Build consistency, track progress and develop better daily habits.',
    icon: Icons.track_changes_rounded,
    color: kHabitTool,
    page: () => const HabitTrackerPage(),
  ),
  ToolDef(
    name: 'Quick Links',
    desc: 'Shortcuts to the websites you use most',
    icon: Icons.link_rounded,
    color: kAccent,
    page: () => const QuickLinksPage(),
  ),
  ToolDef(
    name: 'Pomodoro Timer',
    desc: 'Focus, take breaks and stay productive.',
    icon: Icons.timer_rounded,
    color: kPomo,
    page: () => const PomodoroSetupPage(),
  ),
  ToolDef(
    name: 'PDF Reader',
    desc: 'Read, search and organise your PDFs offline.',
    icon: Icons.picture_as_pdf_rounded,
    color: kPdfTool,
    page: () => const PdfLibraryPage(),
  ),
  ToolDef(
    name: 'Excel Reader',
    desc: 'View and search .xlsx spreadsheets offline.',
    icon: Icons.table_chart_rounded,
    color: kExcelAccent,
    page: () => const ExcelHomeScreen(),
  ),
];

class ToolsHubPage extends StatelessWidget {
  const ToolsHubPage({super.key});
  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final horizontal = store.toolsHubHorizontal;
          final Widget tools = horizontal
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: LayoutBuilder(
                    builder: (ctx, constraints) {
                      final columns = (constraints.maxWidth / 160)
                          .floor()
                          .clamp(1, 3)
                          .toInt();
                      return GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: EdgeInsets.zero,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.85,
                        ),
                        itemCount: kTools.length,
                        itemBuilder: (ctx, index) => Reveal(
                          id: 'tool_${kTools[index].name}',
                          index: index,
                          child: ToolTile(
                            key: ValueKey('tool_${kTools[index].name}'),
                            tool: kTools[index],
                            horizontalView: true,
                          ),
                        ),
                      );
                    },
                  ),
                )
              : Column(
                  children: [
                    for (var index = 0; index < kTools.length; index++)
                      Reveal(
                        id: 'tool_${kTools[index].name}',
                        index: index,
                        child: ToolTile(
                          key: ValueKey('tool_${kTools[index].name}'),
                          tool: kTools[index],
                          horizontalView: false,
                        ),
                      ),
                  ],
                );
          return RevealList(
            page: 'tools',
            padding: const EdgeInsets.only(bottom: 40),
            children: [
              SubHeader(
                title: 'Tools Hub',
                subtitle: 'Handy utilities in one place',
                actions: [
                  Tooltip(
                    message: horizontal
                        ? 'Switch to vertical view'
                        : 'Switch to horizontal view',
                    child: GlassIconBtn(
                      horizontal
                          ? Icons.view_agenda_outlined
                          : Icons.grid_view_rounded,
                      () => store
                          .setToolsHubHorizontal(!store.toolsHubHorizontal),
                    ),
                  ),
                ],
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeInOutCubic,
                alignment: Alignment.topCenter,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.025),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: KeyedSubtree(
                    key: ValueKey(horizontal),
                    child: tools,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

const _classWeekdays = <int, String>{
  DateTime.monday: 'Monday',
  DateTime.tuesday: 'Tuesday',
  DateTime.wednesday: 'Wednesday',
  DateTime.thursday: 'Thursday',
  DateTime.friday: 'Friday',
  DateTime.saturday: 'Saturday',
};

ButtonStyle _classPrimaryButtonStyle() => FilledButton.styleFrom(
      backgroundColor: kAccent,
      foregroundColor: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
    );

class ClassesManagerPage extends StatelessWidget {
  const ClassesManagerPage({super.key});

  Future<void> _delete(BuildContext context, ClassSchedule schedule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete class schedule?'),
        content:
            Text('Delete "${schedule.name}" from your recurring schedule?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed == true) store.deleteClassSchedule(schedule.id);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final sections = <Widget>[];
          for (final entry in _classWeekdays.entries) {
            final dayClasses = store.classSchedules
                .where((schedule) => schedule.weekdays.contains(entry.key))
                .toList()
              ..sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
            if (dayClasses.isEmpty) continue;
            sections.add(_ClassDaySection(
              weekday: entry.value,
              schedules: dayClasses,
              onEdit: (item) => showClassScheduleForm(context, schedule: item),
              onDelete: (item) => _delete(context, item),
            ));
            sections.add(const SizedBox(height: 12));
          }
          return screenFrame(
            context,
            RevealList(
              page: 'classes',
              padding: const EdgeInsets.only(bottom: 36),
              children: [
                SubHeader(
                  title: 'Classes Manager',
                  subtitle: 'Your recurring weekly schedule',
                  actions: [
                    GlassIconBtn(Icons.add_rounded,
                        () => showClassScheduleForm(context)),
                  ],
                ),
                if (store.classSchedules.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: Glass(
                      child: Column(children: [
                        Icon(Icons.calendar_month_rounded,
                            size: 34, color: kAccent.withValues(alpha: 0.8)),
                        const SizedBox(height: 8),
                        Text('No classes added yet',
                            style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: onSurf(context))),
                        const SizedBox(height: 4),
                        Text(
                            'Add a class once and it will repeat on your selected weekdays.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 13,
                                color:
                                    onSurf(context).withValues(alpha: 0.65))),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          style: _classPrimaryButtonStyle(),
                          onPressed: () => showClassScheduleForm(context),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('Add class'),
                        ),
                      ]),
                    ),
                  )
                else
                  ...sections,
              ],
            ),
          );
        },
      );
}

class _ClassDaySection extends StatelessWidget {
  final String weekday;
  final List<ClassSchedule> schedules;
  final ValueChanged<ClassSchedule> onEdit;
  final ValueChanged<ClassSchedule> onDelete;
  const _ClassDaySection({
    required this.weekday,
    required this.schedules,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
          child: Row(children: [
            Text(weekday,
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w800, color: on)),
            const SizedBox(width: 8),
            Text('${schedules.length}',
                style:
                    TextStyle(fontSize: 12, color: on.withValues(alpha: 0.58))),
          ]),
        ),
        for (final schedule in schedules) ...[
          _ManagedClassTile(
            schedule: schedule,
            onEdit: () => onEdit(schedule),
            onDelete: () => onDelete(schedule),
          ),
          if (schedule != schedules.last) const SizedBox(height: 7),
        ],
      ]),
    );
  }
}

class _ManagedClassTile extends StatelessWidget {
  final ClassSchedule schedule;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  const _ManagedClassTile({
    required this.schedule,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    return Glass(
      radius: 18,
      padding: const EdgeInsets.fromLTRB(11, 9, 7, 9),
      child: Row(children: [
        Container(
          width: 4,
          height: 43,
          decoration: BoxDecoration(
            color: classPriorityColor(schedule.priority),
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(schedule.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w700, color: on)),
            const SizedBox(height: 2),
            Text(
                '${schedule.classroom}  ·  ${classTimeLabel(schedule.startMinutes)} – ${classTimeLabel(schedule.endMinutes)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11.5, color: on.withValues(alpha: 0.65))),
            const SizedBox(height: 3),
            Text(classPriorityLabel(schedule.priority),
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: classPriorityColor(schedule.priority))),
          ]),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Edit class',
          onPressed: onEdit,
          icon: Icon(Icons.edit_outlined,
              size: 19, color: on.withValues(alpha: 0.7)),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Delete class',
          onPressed: onDelete,
          icon: const Icon(Icons.delete_outline_rounded, size: 19, color: kBad),
        ),
      ]),
    );
  }
}

Future<void> showClassScheduleForm(
  BuildContext context, {
  ClassSchedule? schedule,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ClassScheduleForm(schedule: schedule),
    );

class ClassScheduleForm extends StatefulWidget {
  final ClassSchedule? schedule;
  const ClassScheduleForm({super.key, this.schedule});

  @override
  State<ClassScheduleForm> createState() => _ClassScheduleFormState();
}

class _ClassScheduleFormState extends State<ClassScheduleForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _classroom;
  late DateTime _startDate;
  late DateTime _endDate;
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  late ClassPriority _priority;
  late Set<int> _weekdays;
  bool _missingDays = false;
  bool _invalidTime = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.schedule;
    final today = dateOnly(DateTime.now());
    _name = TextEditingController(text: existing?.name ?? '');
    _classroom = TextEditingController(text: existing?.classroom ?? '');
    _startDate = existing?.startDate ?? today;
    _endDate =
        existing?.endDate ?? DateTime(today.year + 1, today.month, today.day);
    _startTime = existing == null
        ? const TimeOfDay(hour: 9, minute: 0)
        : TimeOfDay(
            hour: existing.startMinutes ~/ 60,
            minute: existing.startMinutes % 60);
    _endTime = existing == null
        ? const TimeOfDay(hour: 9, minute: 50)
        : TimeOfDay(
            hour: existing.endMinutes ~/ 60, minute: existing.endMinutes % 60);
    _priority = existing?.priority ?? ClassPriority.medium;
    _weekdays = existing?.weekdays.toSet() ?? {};
  }

  @override
  void dispose() {
    _name.dispose();
    _classroom.dispose();
    super.dispose();
  }

  int _minutes(TimeOfDay time) => time.hour * 60 + time.minute;

  Future<void> _pickDate({required bool start}) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: start ? _startDate : _endDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (start) {
        _startDate = dateOnly(selected);
        if (_endDate.isBefore(_startDate)) _endDate = _startDate;
      } else {
        _endDate = dateOnly(selected);
      }
    });
  }

  Future<void> _pickTime({required bool start}) async {
    final selected = await showTimePicker(
      context: context,
      initialTime: start ? _startTime : _endTime,
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (start) {
        _startTime = selected;
      } else {
        _endTime = selected;
      }
      _invalidTime = false;
    });
  }

  Future<void> _save() async {
    final valid = _formKey.currentState?.validate() ?? false;
    setState(() {
      _missingDays = _weekdays.isEmpty;
      _invalidTime = _minutes(_startTime) >= _minutes(_endTime);
    });
    if (!valid || _missingDays || _invalidTime || _endDate.isBefore(_startDate))
      return;
    final existing = widget.schedule;
    final draft = ClassSchedule(
      id: existing?.id ?? newId(),
      name: _name.text.trim(),
      classroom: _classroom.text.trim(),
      startMinutes: _minutes(_startTime),
      endMinutes: _minutes(_endTime),
      weekdays: _weekdays.toList(),
      priority: _priority,
      startDate: _startDate,
      endDate: _endDate,
    );
    final conflicts = store.classSchedules
        .where(
            (item) => item.id != draft.id && classSchedulesOverlap(draft, item))
        .toList();
    if (conflicts.isNotEmpty) {
      final names = conflicts.map((item) => item.name).toSet().join(', ');
      final saveAnyway = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Overlapping class time'),
          content: Text(
              'This schedule overlaps with $names on at least one selected weekday. You can still save both entries.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Review schedule')),
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Save anyway')),
          ],
        ),
      );
      if (saveAnyway != true) return;
    }
    if (existing == null) {
      store.addClassSchedule(draft);
    } else {
      store.updateClassSchedule(draft);
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final existing = widget.schedule;
    return keyboardAwareSheet(
      context,
      Glass(
        radius: 28,
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: Text(existing == null ? 'Add class' : 'Edit class',
                  style: TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w800, color: on)),
            ),
            IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: Icon(Icons.close_rounded, color: on)),
          ]),
          Expanded(
            child: Form(
              key: _formKey,
              child: ListView(padding: EdgeInsets.zero, children: [
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  decoration:
                      const InputDecoration(labelText: 'Class / subject name'),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Enter a class name'
                      : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _classroom,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                      labelText: 'Classroom number or location'),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Enter a classroom'
                      : null,
                ),
                const SizedBox(height: 14),
                Text('Repeat on',
                    style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w700, color: on)),
                const SizedBox(height: 7),
                Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    children: _classWeekdays.entries.map((entry) {
                      final selected = _weekdays.contains(entry.key);
                      return FilterChip(
                        label: Text(entry.value.substring(0, 3)),
                        selected: selected,
                        selectedColor: kAccent.withValues(alpha: 0.28),
                        onSelected: (value) => setState(() {
                          if (value) {
                            _weekdays.add(entry.key);
                          } else {
                            _weekdays.remove(entry.key);
                          }
                          _missingDays = false;
                        }),
                      );
                    }).toList()),
                if (_missingDays)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text('Select at least one weekday.',
                        style: TextStyle(color: kBad, fontSize: 12)),
                  ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                      child: _FormChoiceButton(
                    title: 'Start time',
                    value: _startTime.format(context),
                    onPressed: () => _pickTime(start: true),
                  )),
                  const SizedBox(width: 10),
                  Expanded(
                      child: _FormChoiceButton(
                    title: 'End time',
                    value: _endTime.format(context),
                    onPressed: () => _pickTime(start: false),
                  )),
                ]),
                if (_invalidTime)
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: Text('End time must be after start time.',
                        style: TextStyle(color: kBad, fontSize: 12)),
                  ),
                const SizedBox(height: 12),
                Text('Priority',
                    style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w700, color: on)),
                const SizedBox(height: 6),
                Wrap(
                    spacing: 7,
                    children: ClassPriority.values.map((priority) {
                      return ChoiceChip(
                        label: Text(classPriorityLabel(priority)),
                        selected: _priority == priority,
                        selectedColor: classPriorityColor(priority)
                            .withValues(alpha: 0.22),
                        avatar: Icon(Icons.circle,
                            size: 12, color: classPriorityColor(priority)),
                        onSelected: (_) => setState(() => _priority = priority),
                      );
                    }).toList()),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                      child: _FormChoiceButton(
                    title: 'Start date',
                    value: DateFormat('d MMM yyyy').format(_startDate),
                    onPressed: () => _pickDate(start: true),
                  )),
                  const SizedBox(width: 10),
                  Expanded(
                      child: _FormChoiceButton(
                    title: 'Repeat until',
                    value: DateFormat('d MMM yyyy').format(_endDate),
                    onPressed: () => _pickDate(start: false),
                  )),
                ]),
                if (_endDate.isBefore(_startDate))
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: Text('End date must be on or after the start date.',
                        style: TextStyle(color: kBad, fontSize: 12)),
                  ),
                const SizedBox(height: 18),
                FilledButton(
                    style: _classPrimaryButtonStyle(),
                    onPressed: _save,
                    child:
                        Text(existing == null ? 'Add class' : 'Save changes')),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _FormChoiceButton extends StatelessWidget {
  final String title;
  final String value;
  final VoidCallback onPressed;
  const _FormChoiceButton(
      {required this.title, required this.value, required this.onPressed});

  @override
  Widget build(BuildContext context) => OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: TextStyle(
                  fontSize: 10.5,
                  color: onSurf(context).withValues(alpha: 0.62))),
          const SizedBox(height: 3),
          Text(value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: onSurf(context))),
        ]),
      );
}

class ToolTile extends StatelessWidget {
  final ToolDef tool;
  final bool horizontalView;
  const ToolTile({super.key, required this.tool, required this.horizontalView});
  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final isHabitTracker = tool.name == 'Habit Tracker';
    final icon = Container(
      width: horizontalView ? 48 : 52,
      height: horizontalView ? 48 : 52,
      decoration: BoxDecoration(
        color: tool.color.withOpacity(0.2),
        borderRadius: BorderRadius.circular(horizontalView ? 15 : 16),
      ),
      child: Icon(tool.icon, color: tool.color, size: horizontalView ? 24 : 26),
    );
    final title = Text(
      tool.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: horizontalView ? TextAlign.center : TextAlign.left,
      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: on),
    );
    final description = Text(
      tool.desc,
      maxLines: horizontalView ? 2 : null,
      overflow: horizontalView ? TextOverflow.ellipsis : null,
      textAlign: horizontalView ? TextAlign.center : TextAlign.left,
      style: TextStyle(fontSize: 12.5, color: on.withOpacity(0.6)),
    );
    if (horizontalView) {
      return Glass(
        radius: 22,
        padding: const EdgeInsets.all(14),
        onTap: () => openScreen(context, tool.page()),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            icon,
            const SizedBox(height: 10),
            title,
            const SizedBox(height: 4),
            description,
          ]),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Glass(
        padding: const EdgeInsets.all(16),
        onTap: () => openScreen(context, tool.page()),
        child: Row(children: [
          icon,
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              title,
              const SizedBox(height: 2),
              description,
            ]),
          ),
          if (!isHabitTracker)
            Icon(Icons.chevron_right_rounded, color: on.withOpacity(0.5)),
        ]),
      ),
    );
  }
}

// ───────────────────────── quick links ─────────────────────────
const Map<String, IconData> kLinkIcons = {
  'link': Icons.link_rounded,
  'leave': Icons.event_busy_rounded,
  'results': Icons.emoji_events_rounded,
  'materials': Icons.menu_book_rounded,
  'fee': Icons.payments_rounded,
  'school': Icons.school_rounded,
  'assignment': Icons.assignment_rounded,
  'calendar': Icons.calendar_month_rounded,
  'library': Icons.local_library_rounded,
  'mail': Icons.mail_rounded,
  'video': Icons.play_circle_rounded,
  'forum': Icons.forum_rounded,
  'cloud': Icons.cloud_rounded,
  'work': Icons.work_rounded,
  'code': Icons.code_rounded,
  'science': Icons.science_rounded,
  'web': Icons.language_rounded,
  'bank': Icons.account_balance_rounded,
  'badge': Icons.badge_rounded,
  'news': Icons.newspaper_rounded,
  'download': Icons.download_rounded,
  'quiz': Icons.quiz_rounded,
};

const List<Color> kLinkColors = [kAccent, kAssign, kHabit, kExam, kWarn];

IconData linkIcon(String key) => kLinkIcons[key] ?? Icons.link_rounded;

Color linkColor(String key) {
  final i = kLinkIcons.keys.toList().indexOf(key);
  return kLinkColors[(i < 0 ? 0 : i) % kLinkColors.length];
}

class QuickLink {
  String id, name, url, icon;
  QuickLink(
      {required this.id,
      required this.name,
      required this.url,
      required this.icon});
  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'url': url, 'icon': icon};
  factory QuickLink.fromJson(Map<String, dynamic> j) => QuickLink(
        id: j['id'],
        name: j['name'],
        url: j['url'],
        icon: j['icon'] ?? 'link',
      );
}

/// Returns a clean http(s) URL, adding https:// when no scheme was typed,
/// or null when the text is not a usable web address.
String? normalizeUrl(String raw) {
  var t = raw.trim();
  if (t.isEmpty || t.contains(' ')) return null;
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://').hasMatch(t)) t = 'https://$t';
  final u = Uri.tryParse(t);
  if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return null;
  if (u.host.isEmpty || !u.host.contains('.') || u.host.endsWith('.'))
    return null;
  return u.toString();
}

Future<void> openQuickLink(BuildContext context, QuickLink l) async {
  var ok = false;
  final uri = Uri.tryParse(l.url);
  if (uri != null) {
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      ok = false;
    }
  }
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content:
            Text("Couldn't open \"${l.name}\". Check the link and try again."),
      ));
  }
}

Future<void> showQuickLinkSheet(BuildContext context, {QuickLink? link}) {
  final name = TextEditingController(text: link?.name ?? '');
  final url = TextEditingController(text: link?.url ?? '');
  var icon = link?.icon ?? 'link';
  String? nameErr, urlErr;
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final on = onSurf(ctx);

      void save() {
        final n = name.text.trim();
        final u = normalizeUrl(url.text);
        set(() {
          nameErr = n.isEmpty ? 'Enter a card name' : null;
          urlErr = url.text.trim().isEmpty
              ? 'Enter a website link'
              : (u == null ? 'Enter a valid link, like example.com' : null);
        });
        if (n.isEmpty || u == null) return;
        if (link == null) {
          store.addLink(QuickLink(id: newId(), name: n, url: u, icon: icon));
          lightHaptic();
        } else {
          link.name = n;
          link.url = u;
          link.icon = icon;
          store.updateLink(link);
        }
        Navigator.pop(ctx);
      }

      return keyboardAwareSheet(
        ctx,
        Glass(
          radius: 30,
          opacity: isDark(ctx) ? 0.18 : 0.9,
          padding: const EdgeInsets.all(22),
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(link == null ? 'New quick link' : 'Edit quick link',
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: on)),
                  const SizedBox(height: 16),
                  TextField(
                    controller: name,
                    textInputAction: TextInputAction.next,
                    textCapitalization: TextCapitalization.sentences,
                    inputFormatters: [LengthLimitingTextInputFormatter(40)],
                    decoration: deco(ctx, 'Card name (e.g. Apply for Leave)')
                        .copyWith(errorText: nameErr),
                    onChanged: (_) {
                      if (nameErr != null) set(() => nameErr = null);
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: url,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    decoration: deco(ctx, 'Website URL (e.g. example.com)')
                        .copyWith(errorText: urlErr),
                    onChanged: (_) {
                      if (urlErr != null) set(() => urlErr = null);
                    },
                    onSubmitted: (_) => save(),
                  ),
                  const SizedBox(height: 16),
                  Text('Icon',
                      style:
                          TextStyle(fontSize: 13, color: on.withOpacity(0.6))),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: kLinkIcons.entries.map((e) {
                      final sel = e.key == icon;
                      final col = linkColor(e.key);
                      return GestureDetector(
                        onTap: () => set(() => icon = e.key),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeOutCubic,
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: sel
                                ? col.withOpacity(0.25)
                                : on.withOpacity(0.07),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: sel ? col : Colors.transparent,
                                width: 2),
                          ),
                          child: Icon(e.value,
                              size: 22,
                              color: sel ? col : on.withOpacity(0.65)),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: kAccent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 15),
                      ),
                      onPressed: save,
                      child:
                          Text(link == null ? 'Add quick link' : 'Save changes',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              )),
                    ),
                  ),
                ]),
          ),
        ),
      );
    }),
  );
}

class QuickLinksPage extends StatefulWidget {
  const QuickLinksPage({super.key});
  @override
  State<QuickLinksPage> createState() => _QuickLinksPageState();
}

class _QuickLinksPageState extends State<QuickLinksPage> {
  final Set<String> _removing = {};

  Widget _linkCard(BuildContext context, QuickLink link, int index) => SizedBox(
        height: store.quickLinksHorizontal ? null : 88,
        child: QuickLinkCard(
          key: ValueKey(link.id),
          link: link,
          index: index,
          horizontalView: store.quickLinksHorizontal,
          removing: _removing.contains(link.id),
          onOpen: () => openQuickLink(context, link),
          onEdit: () => showQuickLinkSheet(context, link: link),
          onDelete: () => _delete(context, link),
        ),
      );

  Widget _linksLayout(BuildContext context, List<QuickLink> links) {
    if (store.quickLinksHorizontal) {
      return GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.0,
        ),
        itemCount: links.length,
        itemBuilder: (context, index) =>
            _linkCard(context, links[index], index),
      );
    }
    return Column(
      children: [
        for (var i = 0; i < links.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _linkCard(context, links[i], i),
        ],
      ],
    );
  }

  Future<void> _delete(BuildContext c, QuickLink l) async {
    if (!await confirmDelete(c, l.name)) return;
    if (mounted) setState(() => _removing.add(l.id));
    await Future.delayed(const Duration(milliseconds: 240));
    store.deleteLink(l.id);
    if (mounted) setState(() => _removing.remove(l.id));
  }

  Widget _empty(BuildContext c) {
    final on = onSurf(c);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Glass(
        padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 22),
        child: SizedBox(
          width: double.infinity,
          child: Column(children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: kAccent.withOpacity(0.2),
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Icon(Icons.link_rounded, size: 30, color: kAccent),
            ),
            const SizedBox(height: 14),
            Text('No quick links yet',
                style: TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w800, color: on)),
            const SizedBox(height: 6),
            Text(
              'Save the websites you open most, like results, fee payment or leave forms.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: on.withOpacity(0.6)),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: kAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => showQuickLinkSheet(c),
              icon: const Icon(Icons.add_rounded),
              label: const Text(
                'Add quick link',
                style:
                    TextStyle(fontWeight: FontWeight.w700, color: Colors.white),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final links = store.links;
          return ListView(
            padding: const EdgeInsets.only(bottom: 40),
            children: [
              SubHeader(
                title: 'Quick Links',
                subtitle: links.isEmpty
                    ? 'Save your favourite websites'
                    : '${links.length} saved',
                actions: [
                  Tooltip(
                    message: store.quickLinksHorizontal
                        ? 'Switch to vertical view'
                        : 'Switch to horizontal view',
                    child: GlassIconBtn(
                      store.quickLinksHorizontal
                          ? Icons.view_agenda_outlined
                          : Icons.grid_view_rounded,
                      () => store
                          .setQuickLinksHorizontal(!store.quickLinksHorizontal),
                    ),
                  ),
                  GlassIconBtn(Icons.add_rounded, () => showQuickLinkSheet(c)),
                ],
              ),
              if (links.isEmpty)
                _empty(c)
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 280),
                    curve: Curves.easeInOutCubic,
                    alignment: Alignment.topCenter,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.025),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      ),
                      child: KeyedSubtree(
                        key: ValueKey(store.quickLinksHorizontal),
                        child: _linksLayout(c, links),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class QuickLinkCard extends StatelessWidget {
  final QuickLink link;
  final int index;
  final bool removing, horizontalView;
  final VoidCallback onOpen, onEdit, onDelete;
  const QuickLinkCard({
    super.key,
    required this.link,
    required this.index,
    required this.horizontalView,
    required this.removing,
    required this.onOpen,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final col = linkColor(link.icon);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final icon = AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      transitionBuilder: (child, anim) => ScaleTransition(
          scale: anim, child: FadeTransition(opacity: anim, child: child)),
      child: Container(
        key: ValueKey(link.icon),
        width: horizontalView ? 58 : 48,
        height: horizontalView ? 58 : 48,
        decoration: BoxDecoration(
          color: col.withOpacity(0.2),
          borderRadius: BorderRadius.circular(horizontalView ? 18 : 15),
        ),
        child: Icon(linkIcon(link.icon),
            size: horizontalView ? 28 : 24, color: col),
      ),
    );
    final name = Text(
      link.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: horizontalView ? TextAlign.center : TextAlign.left,
      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: on),
    );
    final menu = SizedBox(
      width: 36,
      height: 36,
      child: PopupMenuButton<String>(
        padding: EdgeInsets.zero,
        tooltip: 'More',
        icon: Icon(Icons.more_vert_rounded,
            size: 20, color: on.withOpacity(0.55)),
        color: isDark(context) ? const Color(0xFF1B1636) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        onSelected: (v) => v == 'edit' ? onEdit() : onDelete(),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'edit',
            child: Row(children: [
              Icon(Icons.edit_rounded, size: 18, color: on),
              const SizedBox(width: 10),
              Text('Edit', style: TextStyle(color: on)),
            ]),
          ),
          const PopupMenuItem(
            value: 'delete',
            child: Row(children: [
              Icon(Icons.delete_outline_rounded, size: 18, color: kBad),
              SizedBox(width: 10),
              Text('Delete', style: TextStyle(color: kBad)),
            ]),
          ),
        ],
      ),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: reduce
          ? Duration.zero
          : Duration(milliseconds: 320 + (index < 8 ? index : 8) * 40),
      curve: Curves.easeOutCubic,
      builder: (c, v, child) => Opacity(
        opacity: v,
        child: Transform.scale(scale: 0.92 + 0.08 * v, child: child),
      ),
      child: AnimatedScale(
        scale: removing ? 0.85 : 1,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInCubic,
        child: AnimatedOpacity(
          opacity: removing ? 0 : 1,
          duration: const Duration(milliseconds: 220),
          child: Glass(
            padding: EdgeInsets.all(horizontalView ? 14 : 12),
            onTap: removing ? null : onOpen,
            child: horizontalView
                ? Stack(clipBehavior: Clip.none, children: [
                    Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        icon,
                        const SizedBox(height: 12),
                        name,
                      ]),
                    ),
                    Positioned(top: -4, right: -6, child: menu),
                  ])
                : Row(children: [
                    icon,
                    const SizedBox(width: 12),
                    Expanded(child: name),
                    const SizedBox(width: 4),
                    menu,
                  ]),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── pomodoro ─────────────────────────
const kPomo = Color(0xFFEC4899);

enum PomoPhase { focus, shortBreak }

enum PomoStatus { idle, running, paused, awaiting }

String phaseLabel(PomoPhase p) =>
    p == PomoPhase.focus ? 'Focus' : 'Short Break';

(Color, Color) phaseColors(PomoPhase p) {
  if (p == PomoPhase.focus)
    return (const Color(0xFF8B5CF6), const Color(0xFF38BDF8));
  return (const Color(0xFF4ADE80), const Color(0xFF22D3EE));
}

String fmtFocusTime(int seconds) {
  if (seconds < 60) return '${seconds}s';
  final m = seconds ~/ 60;
  if (m >= 60) return '${m ~/ 60}h ${m % 60}m';
  final r = seconds % 60;
  return r == 0 ? '${m}m' : '${m}m ${r}s';
}

// ───────── completion sound ─────────
final pomoAudio = PomoAudio();

/// Plays the user's chosen completion sound. Playback is guarded against rapid
/// duplicate triggers, and a missing file simply reports failure.
class PomoAudio {
  AudioPlayer? _p;
  final ValueNotifier<bool> playing = ValueNotifier<bool>(false);
  DateTime? _last;

  AudioPlayer _player() {
    var p = _p;
    if (p == null) {
      p = AudioPlayer();
      p.onPlayerStateChanged
          .listen((st) => playing.value = st == PlayerState.playing);
      _p = p;
    }
    return p;
  }

  /// One shared player: it is always stopped before anything new is played, so
  /// two instances can never overlap. [loop] repeats until stop() is called.
  Future<bool> play(String path,
      {bool preview = false, bool loop = false}) async {
    final now = DateTime.now();
    if (!preview &&
        _last != null &&
        now.difference(_last!) < const Duration(milliseconds: 800)) {
      return true;
    }
    _last = now;
    try {
      if (!File(path).existsSync()) return false;
      final p = _player();
      await p.stop();
      await p.setReleaseMode(loop ? ReleaseMode.loop : ReleaseMode.stop);
      await p.play(DeviceFileSource(path));
      return true;
    } catch (_) {
      playing.value = false;
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await _p?.stop();
      await _p?.setReleaseMode(ReleaseMode.stop);
      await _p?.release();
    } catch (_) {}
    playing.value = false;
  }

  Uint8List? _chime;

  /// A short two-note chime generated in code (no audio asset needed).
  Uint8List _chimeBytes() {
    final cached = _chime;
    if (cached != null) return cached;
    const sr = 44100;
    final n = (sr * 1.1).toInt();
    final data = ByteData(44 + n * 2);
    void tag(int o, String t) {
      for (var i = 0; i < t.length; i++) {
        data.setUint8(o + i, t.codeUnitAt(i));
      }
    }

    tag(0, 'RIFF');
    data.setUint32(4, 36 + n * 2, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, sr, Endian.little);
    data.setUint32(28, sr * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    data.setUint32(40, n * 2, Endian.little);
    for (var i = 0; i < n; i++) {
      final t = i / sr;
      var v = math.sin(2 * math.pi * 880 * t) * math.exp(-4.0 * t);
      final t2 = t - 0.28;
      if (t2 >= 0)
        v += math.sin(2 * math.pi * 1318.5 * t2) * math.exp(-3.5 * t2);
      final attack = math.min(1.0, t * 200);
      final sample =
          (v * 0.35 * attack * 32767).round().clamp(-32768, 32767).toInt();
      data.setInt16(44 + i * 2, sample, Endian.little);
    }
    return _chime = data.buffer.asUint8List();
  }

  Future<void> playChime() async {
    try {
      final p = _player();
      await p.stop();
      await p.setReleaseMode(ReleaseMode.stop);
      await p.play(BytesSource(_chimeBytes(), mimeType: 'audio/wav'));
    } catch (_) {
      playing.value = false;
    }
  }
}

/// Opens the system picker (Storage Access Framework, no storage permission),
/// then keeps a private copy so the choice survives restarts. Returns an error
/// message, or null on success or cancel.
Future<String?> pickPomoSound() async {
  try {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.audio, allowMultiple: false);
    if (res == null || res.files.isEmpty) return null;
    final f = res.files.first;
    final src = f.path;
    if (src == null) return "Couldn't read that file. Try another one.";
    final dot = f.name.lastIndexOf('.');
    final ext = dot >= 0 && dot < f.name.length - 1
        ? f.name.substring(dot + 1).toLowerCase()
        : 'mp3';
    final dir = await getApplicationSupportDirectory();
    final dest =
        '${dir.path}/pomodoro_sound_${DateTime.now().millisecondsSinceEpoch}.$ext';
    await File(src).copy(dest);
    final old = store.pomoSoundPath;
    store.setPomoSound(dest, f.name);
    if (old != null) {
      try {
        await File(old).delete();
      } catch (_) {}
    }
    return null;
  } catch (_) {
    return "Couldn't load that sound. Try another file.";
  }
}

Future<void> removePomoSound() async {
  final old = store.pomoSoundPath;
  store.clearPomoSound();
  if (old != null) {
    try {
      await File(old).delete();
    } catch (_) {}
  }
}

final pomodoro = PomodoroEngine();

/// Deadline-based timer. The remaining time is always computed from the wall
/// clock, so it stays correct across pauses, backgrounding and screen changes.
/// When a countdown ends the engine stops and waits (awaiting) until the user
/// confirms the next session; nothing ever starts on its own.
class PomodoroEngine extends ChangeNotifier {
  PomoPhase phase = PomoPhase.focus;
  PomoStatus status = PomoStatus.idle;
  bool sessionActive = false;
  int focusSec = 1500, shortSec = 300, cycles = 4; // durations in seconds
  int focusIndex =
      0; // focus sessions moved past (completed or skipped) in this cycle
  bool _foreground = true;
  DateTime? _endAt;
  Duration _left = const Duration(minutes: 25);
  Timer? _timer;

  bool get awaiting => status == PomoStatus.awaiting;

  Duration dur(PomoPhase p) =>
      Duration(seconds: p == PomoPhase.focus ? focusSec : shortSec);

  Duration get total => dur(phase);

  Duration get remaining {
    if (status == PomoStatus.running && _endAt != null) {
      final d = _endAt!.difference(DateTime.now());
      return d.isNegative ? Duration.zero : d;
    }
    return _left;
  }

  double get fraction {
    final t = total.inMilliseconds;
    return t == 0
        ? 0
        : (remaining.inMilliseconds / t).clamp(0.0, 1.0).toDouble();
  }

  /// Session number for the current phase. While a focus session is waiting for
  /// confirmation, or during its break, it is the session that was just finished.
  int get sessionNumber {
    if (phase == PomoPhase.focus) return (focusIndex % cycles) + 1;
    return focusIndex < 1 ? 1 : (focusIndex > cycles ? cycles : focusIndex);
  }

  void configure({required int focus, required int shortB, required int cyc}) {
    focusSec = focus;
    shortSec = shortB;
    cycles = cyc < 1 ? 1 : cyc;
    if (status == PomoStatus.idle && !sessionActive) {
      phase = PomoPhase.focus;
      focusIndex = 0;
      _left = dur(phase);
    }
    notifyListeners();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) => tick());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void start() {
    if (status == PomoStatus.running || status == PomoStatus.awaiting) return;
    _endAt = DateTime.now().add(_left);
    status = PomoStatus.running;
    sessionActive = true;
    _startTimer();
    notifyListeners();
  }

  void pause() {
    if (status != PomoStatus.running) return;
    _left = remaining;
    _endAt = null;
    _stopTimer();
    status = PomoStatus.paused;
    notifier.pomoCancel();
    notifyListeners();
  }

  void reset() {
    if (status == PomoStatus.awaiting) return;
    _stopTimer();
    _endAt = null;
    status = PomoStatus.idle;
    _left = dur(phase);
    notifier.pomoCancel();
    notifyListeners();
  }

  void stop() {
    _stopTimer();
    pomoAudio.stop();
    _endAt = null;
    status = PomoStatus.idle;
    phase = PomoPhase.focus;
    focusIndex = 0;
    sessionActive = false;
    _left = dur(PomoPhase.focus);
    notifier.pomoCancel();
    notifyListeners();
  }

  /// Moves to the next phase, ready but not started, without counting the
  /// skipped one as completed.
  void skip() {
    if (status == PomoStatus.awaiting) return;
    _stopTimer();
    _endAt = null;
    _moveToNext();
    status = PomoStatus.idle;
    notifier.pomoCancel();
    notifyListeners();
  }

  /// Focus is always followed by a short break, and a break by the next focus.
  /// After the last focus session of a cycle (and its break) a new cycle begins.
  void _moveToNext() {
    if (phase == PomoPhase.focus) {
      focusIndex++;
      phase = PomoPhase.shortBreak;
    } else {
      phase = PomoPhase.focus;
      if (focusIndex >= cycles) focusIndex = 0;
    }
    _left = dur(phase);
  }

  void tick() {
    if (status != PomoStatus.running || _endAt == null) return;
    final now = DateTime.now();
    if (now.isBefore(_endAt!)) return;
    _complete(now.difference(_endAt!));
  }

  /// Runs exactly once per countdown: the status leaves "running" before
  /// anything else happens, so a second tick can never record it again.
  void _complete(Duration lateness) {
    _stopTimer();
    status = PomoStatus.awaiting;
    _endAt = null;
    _left = Duration.zero;
    final wasFocus = phase == PomoPhase.focus;
    if (wasFocus) {
      store.addPomoFocus(dur(phase).inSeconds);
    } else {
      store.addPomoBreak();
    }
    _announce(wasFocus, lateness);
    notifyListeners();
  }

  /// The user confirmed the next session: the sound stops first, then the next
  /// countdown begins.
  Future<void> startNext() async {
    if (status != PomoStatus.awaiting) return;
    try {
      await pomoAudio.stop().timeout(const Duration(milliseconds: 800));
    } catch (_) {}
    if (status != PomoStatus.awaiting) return;
    _moveToNext();
    _endAt = DateTime.now().add(_left);
    status = PomoStatus.running;
    sessionActive = true;
    _startTimer();
    notifier.pomoCancel();
    notifyListeners();
  }

  String _nextText(bool wasFocus) => wasFocus
      ? 'Time for a short break.'
      : 'Ready for your next focus session.';

  /// Sound and notifications are independent:
  /// - sound on         -> the custom sound loops until the next session is started
  ///                       (a built-in chime plays once when there is no custom file
  ///                       and no notification to carry the default sound);
  /// - notifications on -> one completion notification is shown.
  void _announce(bool wasFocus, Duration lateness) {
    if (!_foreground || lateness > const Duration(seconds: 5)) return;
    final soundOn = store.pomoSound;
    final notifyOn = store.pomoNotify;
    String? custom = soundOn ? store.pomoSoundPath : null;
    if (custom != null && !File(custom).existsSync()) {
      store
          .clearPomoSound(); // the file was deleted: fall back to the default sound
      custom = null;
    }
    if (soundOn) completionHaptic();
    final title = wasFocus ? 'Focus session complete' : 'Break over';
    final body = _nextText(wasFocus);
    if (notifyOn) notifier.pomoNow(title, body, soundOn && custom == null);
    if (custom != null) {
      pomoAudio.play(custom, loop: true).then((ok) {
        if (ok) return;
        store.clearPomoSound();
        if (notifyOn) {
          notifier.pomoNow(title, body, true);
        } else {
          pomoAudio.playChime();
        }
      });
    } else if (soundOn && !notifyOn) {
      pomoAudio.playChime();
    }
  }

  void onBackground() {
    _foreground = false;
    if (store.pomoNotify && status == PomoStatus.running && _endAt != null) {
      final wasFocus = phase == PomoPhase.focus;
      notifier.pomoSchedule(
          _endAt!,
          wasFocus ? 'Focus session complete' : 'Break over',
          _nextText(wasFocus),
          store.pomoSound);
    }
  }

  void onResume() {
    notifier.pomoCancel();
    tick();
    _foreground = true;
    store.rollPomoDay();
    notifyListeners();
  }
}

// ───────── focus orb ─────────
/// Animated fluid-gradient orb. Everything is drawn with Flutter gradients:
/// colour blobs drift inside a dark glass sphere and mix additively, a rim
/// light, shading and a glossy highlight give depth, and the whole orb breathes.
/// It repaints at about 30 fps and stops when the screen is covered.
class FocusOrb extends StatefulWidget {
  final double size;
  const FocusOrb({super.key, required this.size});
  @override
  State<FocusOrb> createState() => _FocusOrbState();
}

class _FocusOrbState extends State<FocusOrb>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _t = ValueNotifier<double>(2.0);
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((e) {
      if ((e - _last).inMilliseconds >= 32) {
        _last = e;
        _t.value = e.inMicroseconds / 1e6;
      }
    });
    _ticker.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _ticker.stop();
    } else if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: OrbPainter(_t, isDark(context)),
        ),
      ),
    );
  }
}

class OrbPainter extends CustomPainter {
  final ValueListenable<double> time;
  final bool dark;
  OrbPainter(this.time, this.dark) : super(repaint: time);

  static const _violet = Color(0xFF7C3AED);
  static const _blue = Color(0xFF3B82F6);
  static const _cyan = Color(0xFF22D3EE);
  static const _magenta = Color(0xFFD946EF);
  static const _indigo = Color(0xFF6366F1);

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value;
    final c = size.center(Offset.zero);
    final breathe = 1 + 0.035 * math.sin(t * 2 * math.pi / 4.2);
    final r = size.width * 0.29 * breathe;
    final rect = Rect.fromCircle(center: c, radius: r);

    // soft outer glow whose hue drifts between violet and magenta
    final hue = Color.lerp(_violet, _magenta, (math.sin(t * 0.55) + 1) / 2)!;
    final glowA = (dark ? 0.55 : 0.4) * (0.82 + 0.18 * math.sin(t * 1.1));
    final glowR = size.width * 0.5;
    canvas.drawCircle(
      c,
      glowR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            hue.withOpacity(glowA),
            _blue.withOpacity(glowA * 0.35),
            Colors.transparent
          ],
          stops: const [0.5, 0.74, 1.0],
        ).createShader(Rect.fromCircle(center: c, radius: glowR)),
    );

    // light pooling on the ground below the orb
    final ground = Rect.fromCenter(
        center: c.translate(0, r * 1.28), width: r * 1.5, height: r * 0.22);
    canvas.drawOval(
      ground,
      Paint()
        ..shader =
            RadialGradient(colors: [hue.withOpacity(0.35), Colors.transparent])
                .createShader(ground),
    );

    // sphere body
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.3, -0.35),
          radius: 1.05,
          colors: [Color(0xFF2B2A6B), Color(0xFF14123D), Color(0xFF080721)],
          stops: [0, 0.6, 1],
        ).createShader(rect),
    );

    canvas.save();
    canvas.clipPath(Path()..addOval(rect));

    // drifting colour blobs, blended additively so they mix like liquid light
    void blob(Color col, double fx, double fy, double ph, double base) {
      final pos = c +
          Offset(r * 0.5 * math.sin(t * fx + ph),
              r * 0.5 * math.cos(t * fy + ph * 1.3));
      final br = r * (base + 0.12 * math.sin(t * (fx + fy) * 0.7 + ph));
      canvas.save();
      canvas.translate(pos.dx, pos.dy);
      canvas.rotate(t * 0.25 + ph);
      canvas.scale(1 + 0.28 * math.sin(t * fx * 1.3 + ph),
          1 - 0.22 * math.sin(t * fy * 1.1 + ph));
      canvas.drawCircle(
        Offset.zero,
        br,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = RadialGradient(
            colors: [col.withOpacity(0.95), col.withOpacity(0.0)],
            stops: const [0.15, 1.0],
          ).createShader(Rect.fromCircle(center: Offset.zero, radius: br)),
      );
      canvas.restore();
    }

    blob(_violet, 0.9, 0.7, 0.0, 0.85);
    blob(_blue, 0.7, 1.1, 1.7, 0.8);
    blob(_cyan, 1.2, 0.8, 3.1, 0.65);
    blob(_magenta, 0.8, 1.0, 4.6, 0.6);
    blob(_indigo, 1.0, 0.6, 5.9, 0.7);

    // depth: shaded lower right, bright rim, glossy highlight
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0.5, 0.6),
          radius: 0.95,
          colors: [Colors.transparent, Color(0x73000000)],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          colors: [
            Colors.transparent,
            Colors.transparent,
            _cyan.withOpacity(0.3),
            Colors.white.withOpacity(0.5),
          ],
          stops: const [0.0, 0.78, 0.92, 1.0],
        ).createShader(rect),
    );
    canvas.save();
    canvas.translate(c.dx - r * 0.34, c.dy - r * 0.42);
    canvas.rotate(-0.55);
    final hl =
        Rect.fromCenter(center: Offset.zero, width: r * 0.62, height: r * 0.3);
    canvas.drawOval(
      hl,
      Paint()
        ..shader = RadialGradient(
          colors: [
            Colors.white.withOpacity(0.75),
            Colors.white.withOpacity(0.0)
          ],
        ).createShader(hl),
    );
    canvas.restore();
    canvas.restore();

    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withOpacity(0.18),
    );
  }

  @override
  bool shouldRepaint(OrbPainter old) => old.dark != dark;
}

// ───────── shared bits ─────────
class GradientButton extends StatefulWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  const GradientButton(
      {super.key,
      required this.label,
      required this.icon,
      required this.onTap});
  @override
  State<GradientButton> createState() => _GradientButtonState();
}

class _GradientButtonState extends State<GradientButton> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: () {
        lightHaptic();
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _down && !reduce ? 0.975 : 1,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 115),
        curve: Curves.easeOutCubic,
        child: Container(
          height: 58,
          width: double.infinity,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xFF8B5CF6), Color(0xFF3B82F6)]),
            borderRadius: BorderRadius.circular(29),
            boxShadow: [
              BoxShadow(
                color: kAccent.withOpacity(0.35),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Center(
            child: AnimatedSwitcher(
              duration:
                  reduce ? Duration.zero : const Duration(milliseconds: 180),
              child: Row(
                key: ValueKey(widget.label),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, color: Colors.white, size: 24),
                  const SizedBox(width: 8),
                  Text(widget.label,
                      style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Numeric entry dialog used by the tappable values in the timer settings.
Future<int?> askNumber(
  BuildContext context, {
  required String title,
  required int value,
  required int min,
  required int max,
  required String unit,
}) {
  final ctl = TextEditingController(text: '$value');
  ctl.selection = TextSelection(baseOffset: 0, extentOffset: ctl.text.length);
  String? err;
  return showDialog<int>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      void submit() {
        final v = int.tryParse(ctl.text.trim());
        if (v == null || v < min || v > max) {
          set(() => err = 'Enter a number from $min to $max');
          return;
        }
        Navigator.pop(ctx, v);
      }

      return AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(3)
          ],
          decoration: deco(ctx, unit)
              .copyWith(errorText: err, helperText: 'Between $min and $max'),
          onChanged: (_) {
            if (err != null) set(() => err = null);
          },
          onSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: submit, child: const Text('Save')),
        ],
      );
    }),
  );
}

String fmtDur(int seconds) {
  final m = seconds ~/ 60, r = seconds % 60;
  return '${m.toString().padLeft(2, "0")}:${r.toString().padLeft(2, "0")}';
}

/// Minutes + seconds entry. The total must be between [min] and [max] seconds.
Future<int?> askDuration(
  BuildContext context, {
  required String title,
  required int seconds,
  required int min,
  required int max,
}) {
  final mCtl = TextEditingController(text: '${seconds ~/ 60}');
  final sCtl =
      TextEditingController(text: (seconds % 60).toString().padLeft(2, '0'));
  mCtl.selection = TextSelection(baseOffset: 0, extentOffset: mCtl.text.length);
  String? err;
  return showDialog<int>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      void submit() {
        final m =
            int.tryParse(mCtl.text.trim().isEmpty ? '0' : mCtl.text.trim());
        final r =
            int.tryParse(sCtl.text.trim().isEmpty ? '0' : sCtl.text.trim());
        if (m == null || r == null || r > 59) {
          set(() => err = 'Seconds must be between 0 and 59');
          return;
        }
        final total = m * 60 + r;
        if (total < min || total > max) {
          set(() => err = 'Enter a time from ${fmtDur(min)} to ${fmtDur(max)}');
          return;
        }
        Navigator.pop(ctx, total);
      }

      Widget field(
              TextEditingController c, String label, int len, bool first) =>
          Expanded(
            child: TextField(
              controller: c,
              autofocus: first,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              textInputAction:
                  first ? TextInputAction.next : TextInputAction.done,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(len)
              ],
              decoration: deco(ctx, label),
              onChanged: (_) {
                if (err != null) set(() => err = null);
              },
              onSubmitted: (_) {
                if (!first) submit();
              },
            ),
          );

      return AlertDialog(
        title: Text(title),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                field(mCtl, 'Minutes', 3, true),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: Text(':',
                      style:
                          TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                ),
                field(sCtl, 'Seconds', 2, false),
              ]),
              const SizedBox(height: 10),
              Text(err ?? 'From ${fmtDur(min)} to ${fmtDur(max)}',
                  style: TextStyle(
                      fontSize: 12.5,
                      color:
                          err != null ? kBad : onSurf(ctx).withOpacity(0.6))),
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: submit, child: const Text('Save')),
        ],
      );
    }),
  );
}

// ───────── screen one: configuration ─────────
class PomodoroSetupPage extends StatelessWidget {
  const PomodoroSetupPage({super.key});

  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: Listenable.merge([store, pomodoro]),
        builder: (c, _) {
          store.rollPomoDay();
          final on = onSurf(c);
          final dark = isDark(c);
          final cfg = store.pomoCfg;
          Widget durCard(IconData icon, Color tint, String title, String key) {
            final secs = cfg[key]!;
            return Expanded(
              child: Glass(
                radius: 24,
                opacity: dark ? 0.14 : 0.78,
                padding: EdgeInsets.zero,
                onTap: () async {
                  final v = await askDuration(c,
                      title: title, seconds: secs, min: 1, max: 59940);
                  if (v != null) store.setPomo(key, v);
                },
                child: Container(
                  height: 160,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        tint.withOpacity(dark ? 0.08 : 0.06),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: tint.withOpacity(dark ? 0.2 : 0.16),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                                color: tint.withOpacity(dark ? 0.25 : 0.2)),
                          ),
                          child: Icon(icon, size: 20, color: tint),
                        ),
                        const SizedBox(height: 12),
                        Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: on)),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(fmtDur(secs),
                              style: TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.w800,
                                  color: on)),
                        ),
                        const Spacer(),
                        Row(children: [
                          Icon(Icons.edit_rounded,
                              size: 13, color: on.withOpacity(0.55)),
                          const SizedBox(width: 5),
                          Text('Tap to edit',
                              style: TextStyle(
                                  fontSize: 11.5, color: on.withOpacity(0.6))),
                        ]),
                      ]),
                ),
              ),
            );
          }

          Widget setupControls(BuildContext ctx) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionTitle('Session Setup'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: Row(children: [
                      durCard(
                          Icons.timer_rounded, kAccent, 'Focus Time', 'focus'),
                      const SizedBox(width: 12),
                      durCard(
                          Icons.coffee_rounded, kHabit, 'Short Break', 'short'),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: Glass(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      onTap: () async {
                        final v = await askNumber(c,
                            title: 'Focus Cycles',
                            value: cfg['cycles']!,
                            min: 3,
                            max: 12,
                            unit: 'Value');
                        if (v != null) store.setPomo('cycles', v);
                      },
                      child: Row(children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: kPomo.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: const Icon(Icons.all_inclusive_rounded,
                              size: 22, color: kPomo),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text('Focus Cycles',
                              style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: on)),
                        ),
                        Text('${cfg['cycles']}',
                            style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                color: on)),
                        const SizedBox(width: 4),
                        Icon(Icons.chevron_right_rounded,
                            color: on.withOpacity(0.5)),
                      ]),
                    ),
                  ),
                  if (pomodoro.sessionActive)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(26, 0, 20, 10),
                      child: Text('Changes apply to your next session.',
                          style: TextStyle(
                              fontSize: 12, color: on.withOpacity(0.55))),
                    ),
                ],
              );

          Widget orbHero(double orbSize) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Center(child: FocusOrb(size: orbSize)),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
                    child: Column(children: [
                      Text('Find Your Focus',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: on)),
                      const SizedBox(height: 4),
                      Text('Make time for what matters.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 14, color: on.withOpacity(0.6))),
                    ]),
                  ),
                ],
              );

          return Column(children: [
            SubHeader(
              title: 'Pomodoro',
              subtitle: 'Focus. Study. Achieve.',
              actions: [
                GlassIconBtn(Icons.settings_rounded, () => showPomoSettings(c))
              ],
            ),
            Expanded(
              child: LayoutBuilder(builder: (ctx, box) {
                final compactHeight = box.maxHeight < 360;
                final orb =
                    (box.maxHeight * 0.25).clamp(108.0, 162.0).toDouble();
                if (compactHeight) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(children: [
                      orbHero(orb),
                      setupControls(ctx),
                    ]),
                  );
                }
                return Column(children: [
                  orbHero(orb),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(top: 4, bottom: 16),
                      child: setupControls(ctx),
                    ),
                  ),
                ]);
              }),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 16),
              child: GradientButton(
                label:
                    pomodoro.sessionActive ? 'Resume Session' : 'Start Session',
                icon: Icons.play_arrow_rounded,
                onTap: () {
                  if (!pomodoro.sessionActive) {
                    pomodoro.configure(
                      focus: cfg['focus']!,
                      shortB: cfg['short']!,
                      cyc: cfg['cycles']!,
                    );
                  }
                  openScreen(c, const PomodoroTimerPage());
                },
              ),
            ),
          ]);
        },
      ),
    );
  }
}

Future<void> showPomoSettings(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => const PomoSettingsSheet(),
  ).whenComplete(pomoAudio.stop);
}

class PomoSettingsSheet extends StatefulWidget {
  const PomoSettingsSheet({super.key});
  @override
  State<PomoSettingsSheet> createState() => _PomoSettingsSheetState();
}

class _PomoSettingsSheetState extends State<PomoSettingsSheet> {
  bool _busy = false;
  String? _error;

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await pickPomoSound();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final on = onSurf(c);
        final path = store.pomoSoundPath;
        final exists = path != null && File(path).existsSync();
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: ConstrainedBox(
            constraints:
                BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.88),
            child: Glass(
              radius: 30,
              opacity: isDark(c) ? 0.18 : 0.9,
              padding: const EdgeInsets.all(22),
              child: SingleChildScrollView(
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Pomodoro settings',
                          style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              color: on)),
                      const SizedBox(height: 14),
                      Row(children: [
                        Icon(
                            store.pomoSound
                                ? Icons.volume_up_rounded
                                : Icons.volume_off_rounded,
                            color: kPomo),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Sound & vibration',
                                    style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: on)),
                                Text('Completion sound and vibration',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: on.withOpacity(0.6))),
                              ]),
                        ),
                        Switch(
                          value: store.pomoSound,
                          activeTrackColor: kAccent,
                          onChanged: (_) => store.togglePomoSound(),
                        ),
                      ]),
                      const SizedBox(height: 14),
                      Row(children: [
                        Icon(
                            store.pomoNotify
                                ? Icons.notifications_active_rounded
                                : Icons.notifications_off_rounded,
                            color: kPomo),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Notifications',
                                    style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: on)),
                                Text('Show an alert when a session ends',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: on.withOpacity(0.6))),
                              ]),
                        ),
                        Switch(
                          value: store.pomoNotify,
                          activeTrackColor: kAccent,
                          onChanged: (_) async {
                            store.togglePomoNotify();
                            if (store.pomoNotify && !notifier.allowed.value) {
                              await notifier.requestPermission();
                            }
                          },
                        ),
                      ]),
                      const SizedBox(height: 18),
                      Text('Custom completion sound',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: on)),
                      const SizedBox(height: 2),
                      Text('Plays when a focus session or a break ends.',
                          style: TextStyle(
                              fontSize: 12.5, color: on.withOpacity(0.6))),
                      const SizedBox(height: 10),
                      if (path == null)
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : _pick,
                            icon: const Icon(Icons.library_music_rounded,
                                size: 20),
                            label: Text(_busy ? 'Loading...' : 'Select Sound'),
                          ),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: on.withOpacity(0.06),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(children: [
                                  const Icon(Icons.music_note_rounded,
                                      color: kPomo, size: 22),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                        store.pomoSoundName ?? 'Custom sound',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: on)),
                                  ),
                                  if (!exists) const Pill('File missing', kBad),
                                ]),
                                const SizedBox(height: 10),
                                Wrap(spacing: 8, runSpacing: 8, children: [
                                  ValueListenableBuilder<bool>(
                                    valueListenable: pomoAudio.playing,
                                    builder: (ctx, playing, _) =>
                                        FilledButton.tonalIcon(
                                      onPressed: exists
                                          ? () => playing
                                              ? pomoAudio.stop()
                                              : pomoAudio.play(path,
                                                  preview: true)
                                          : null,
                                      icon: Icon(
                                          playing
                                              ? Icons.stop_rounded
                                              : Icons.play_arrow_rounded,
                                          size: 18),
                                      label: Text(playing ? 'Stop' : 'Preview'),
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _busy ? null : _pick,
                                    icon: const Icon(Icons.swap_horiz_rounded,
                                        size: 18),
                                    label:
                                        Text(_busy ? 'Loading...' : 'Replace'),
                                  ),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: kBad,
                                      side: BorderSide(
                                          color: kBad.withOpacity(0.5)),
                                    ),
                                    onPressed: _busy
                                        ? null
                                        : () async {
                                            await pomoAudio.stop();
                                            await removePomoSound();
                                          },
                                    icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 18),
                                    label: const Text('Remove'),
                                  ),
                                ]),
                              ]),
                        ),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(_error!,
                              style:
                                  const TextStyle(fontSize: 12.5, color: kBad)),
                        ),
                      const SizedBox(height: 18),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: store.resetPomoConfig,
                          icon: const Icon(Icons.restart_alt_rounded, size: 18),
                          label: const Text('Reset durations to default'),
                        ),
                      ),
                    ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ───────── screen two: minimal timer ─────────
/// Bold, rounded countdown. Poppins Bold supplies the geometric numerals and a
/// round-joined outline softens every corner. Each character sits in a fixed
/// cell, so digits never shift as the time changes, and the optical centre of
/// the digits is aligned with the middle of the box.
class RoundedClock extends StatelessWidget {
  final String text;
  final double fontSize;
  final Color color;
  const RoundedClock(
      {super.key,
      required this.text,
      required this.fontSize,
      required this.color});

  TextStyle _style({required bool outline}) => TextStyle(
        fontFamily: 'Poppins',
        fontWeight: FontWeight.w700,
        fontSize: fontSize,
        height: 1.0,
        leadingDistribution: TextLeadingDistribution.even,
        color: outline ? null : color,
        foreground: outline
            ? (Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = fontSize * 0.05
              ..strokeJoin = StrokeJoin.round
              ..strokeCap = StrokeCap.round
              ..color = color)
            : null,
      );

  @override
  Widget build(BuildContext context) {
    final fs = fontSize;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final ch in text.split(''))
          SizedBox(
            width: fs * (ch == ':' ? 0.34 : 0.66),
            height: fs,
            child: Transform.translate(
              offset: Offset(0, fs * (ch == ':' ? -0.06 : 0.02)),
              child: OverflowBox(
                maxWidth: fs * 1.2,
                child: Stack(alignment: Alignment.center, children: [
                  Text(ch,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: _style(outline: true)),
                  Text(ch,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: _style(outline: false)),
                ]),
              ),
            ),
          ),
      ],
    );
  }
}

class RingPainter extends CustomPainter {
  final double fraction;
  final Color c1, c2, track;
  final double stroke, inset;
  RingPainter(this.fraction, this.c1, this.c2, this.track,
      {this.stroke = 14.0, this.inset = 18.0});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - inset;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    final sweep = 2 * math.pi * fraction;
    if (sweep < 0.02) return;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final shader = SweepGradient(
      startAngle: 0,
      endAngle: sweep,
      colors: [c1, c2],
      transform: const GradientRotation(-math.pi / 2),
    ).createShader(rect);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..shader = shader
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke + 8
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke * 12 / 14)
        ..color = Colors.white.withOpacity(0.55),
    );
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..shader = shader
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
    final endAngle = -math.pi / 2 + sweep;
    canvas.drawCircle(
      Offset(center.dx + radius * math.cos(endAngle),
          center.dy + radius * math.sin(endAngle)),
      stroke * 4.5 / 14,
      Paint()..color = Colors.white.withOpacity(0.95),
    );
  }

  @override
  bool shouldRepaint(RingPainter old) => true;
}

class TimerRing extends StatefulWidget {
  final double size;
  const TimerRing({super.key, required this.size});
  @override
  State<TimerRing> createState() => _TimerRingState();
}

class _TimerRingState extends State<TimerRing>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => setState(() {}));
    pomodoro.addListener(_sync);
    if (pomodoro.status == PomoStatus.running) _ticker.start();
  }

  void _sync() {
    if (!mounted) return;
    final run = pomodoro.status == PomoStatus.running;
    if (run && !_ticker.isActive) {
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
    setState(() {});
  }

  @override
  void dispose() {
    pomodoro.removeListener(_sync);
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final size = widget.size;
    final secs = (pomodoro.remaining.inMilliseconds / 1000).ceil();
    final mm = (secs ~/ 60).toString().padLeft(2, '0');
    final ss = (secs % 60).toString().padLeft(2, '0');
    final pair = phaseColors(pomodoro.phase);
    final idle = pomodoro.status == PomoStatus.idle;
    final phase = pomodoro.phase;
    // Time is laid out on its own at the exact centre; the labels hang below it.
    final units = (mm.length + 2) * 0.66 + 0.34;
    final fs = math.min(size * 0.215, size * 0.64 / units);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: pomodoro.status == PomoStatus.running ? null : pomodoro.start,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(children: [
          Positioned.fill(
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: pair.$1),
              duration: const Duration(milliseconds: 500),
              builder: (c, c1, _) => TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: pair.$2),
                duration: const Duration(milliseconds: 500),
                builder: (c, c2, _) => RepaintBoundary(
                  child: CustomPaint(
                    painter: RingPainter(
                      pomodoro.fraction,
                      c1 ?? pair.$1,
                      c2 ?? pair.$2,
                      on.withOpacity(0.08),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Center(child: RoundedClock(text: '$mm:$ss', fontSize: fs, color: on)),
          Positioned(
            left: 0,
            right: 0,
            top: size / 2 + fs / 2 + size * 0.03,
            child: Center(
              child: SizedBox(
                width: size * 0.56,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      child: Container(
                        key: ValueKey(phase),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 7),
                        decoration: BoxDecoration(
                          color: on.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(
                            phase == PomoPhase.focus
                                ? Icons.timer_rounded
                                : Icons.coffee_rounded,
                            size: 17,
                            color: pair.$2,
                          ),
                          const SizedBox(width: 7),
                          Text(phaseLabel(phase),
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: on)),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 8),
                    AnimatedOpacity(
                      opacity: idle ? 1 : 0,
                      duration: const Duration(milliseconds: 250),
                      child: Text('Tap to start',
                          style: TextStyle(
                              fontSize: 13, color: on.withOpacity(0.55))),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Shown instead of the ring once a countdown ends, until the user confirms.
class CompletionPanel extends StatelessWidget {
  const CompletionPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final focus = pomodoro.phase == PomoPhase.focus;
    final pair = phaseColors(pomodoro.phase);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Glass(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(colors: [pair.$1, pair.$2]),
                boxShadow: [
                  BoxShadow(
                      color: pair.$2.withOpacity(0.45),
                      blurRadius: 22,
                      offset: const Offset(0, 6)),
                ],
              ),
              child: const Icon(Icons.check_rounded,
                  color: Colors.white, size: 42),
            ),
            const SizedBox(height: 18),
            Text(focus ? 'Focus Session Completed!' : 'Break Completed!',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 22, fontWeight: FontWeight.w800, color: on)),
            const SizedBox(height: 8),
            Text(
              focus
                  ? 'Great work! Take a short break to recharge.'
                  : "Break's over. Ready for the next focus session?",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: on.withOpacity(0.65)),
            ),
          ]),
        ),
      ),
    );
  }
}

class PomodoroTimerPage extends StatelessWidget {
  const PomodoroTimerPage({super.key});

  Widget _mini(
      BuildContext c, IconData icon, String label, VoidCallback onTap) {
    final on = onSurf(c);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      GlassIconBtn(icon, onTap),
      const SizedBox(height: 6),
      Text(label, style: TextStyle(fontSize: 11.5, color: on.withOpacity(0.6))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // leaving a finished session silences its alert
      onPopInvokedWithResult: (didPop, result) {
        if (didPop && pomodoro.awaiting) pomoAudio.stop();
      },
      child: screenFrame(
        context,
        ListenableBuilder(
          listenable: pomodoro,
          builder: (c, _) {
            final on = onSurf(c);
            final st = pomodoro.status;
            final done = st == PomoStatus.awaiting;
            final focusDone = pomodoro.phase == PomoPhase.focus;
            final line =
                '${phaseLabel(pomodoro.phase)} • Session ${pomodoro.sessionNumber} of ${pomodoro.cycles}';
            String label;
            IconData icon;
            VoidCallback onTap;
            if (done) {
              label =
                  focusDone ? 'Start Short Break' : 'Start Next Focus Session';
              icon =
                  focusDone ? Icons.coffee_rounded : Icons.play_arrow_rounded;
              onTap = () => pomodoro.startNext();
            } else if (st == PomoStatus.running) {
              label = 'Pause';
              icon = Icons.pause_rounded;
              onTap = pomodoro.pause;
            } else {
              label = st == PomoStatus.paused ? 'Resume' : 'Start';
              icon = Icons.play_arrow_rounded;
              onTap = pomodoro.start;
            }
            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: GlassIconBtn(Icons.arrow_back_ios_new_rounded,
                      () => Navigator.of(c).pop()),
                ),
              ),
              Expanded(
                child: LayoutBuilder(builder: (ctx, box) {
                  final size = math.max(
                      0.0,
                      math.min(math.min(box.maxWidth - 48, box.maxHeight - 16),
                          340.0));
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 350),
                    child: done
                        ? CompletionPanel(
                            key: ValueKey('done-${pomodoro.phase}'))
                        : Center(
                            key: const ValueKey('ring'),
                            child: TimerRing(size: size)),
                  );
                }),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  child: Text(line,
                      key: ValueKey(line),
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: on.withOpacity(0.7))),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AnimatedSize(
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOutCubic,
                    child: pomodoro.sessionActive
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: [
                                  if (!done)
                                    _mini(c, Icons.restart_alt_rounded, 'Reset',
                                        pomodoro.reset),
                                  if (!done)
                                    _mini(c, Icons.skip_next_rounded, 'Skip',
                                        pomodoro.skip),
                                  _mini(c, Icons.stop_rounded, 'Stop', () {
                                    pomodoro.stop();
                                    Navigator.of(c).pop();
                                  }),
                                ]),
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                  GradientButton(label: label, icon: icon, onTap: onTap),
                ]),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

// ───────────────────────── assignments: FAB + settings ─────────────────────────
class FabButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback onTap;
  const FabButton({super.key, required this.icon, required this.onTap});
  @override
  State<FabButton> createState() => _FabButtonState();
}

class _FabButtonState extends State<FabButton> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: () {
        selectionHaptic();
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _down && !reduce ? 0.93 : 1,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 115),
        curve: Curves.easeOutCubic,
        child: Container(
          width: 60,
          height: 60,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF8B5CF6), Color(0xFF3B82F6)],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withOpacity(0.28)),
            boxShadow: [
              BoxShadow(
                color: kAccent.withOpacity(0.4),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Icon(widget.icon, color: Colors.white, size: 30),
        ),
      ),
    );
  }
}

// ───────────────────────── habit tracker (Tools Hub) ─────────────────────────
/// Longest run of consecutive completed days for one habit (same completion
/// records as streak() and every other habit view).
int longestStreak(Habit h) {
  if (h.days.isEmpty) return 0;
  final completed =
      h.days.map(DateTime.tryParse).whereType<DateTime>().map(dateOnly).toSet();
  if (completed.isEmpty) return 0;
  final ds = completed.toList()..sort();
  if (h.isEveryDay) {
    var best = 1, run = 1;
    for (var i = 1; i < ds.length; i++) {
      if (sameDay(nextDay(ds[i - 1]), ds[i])) {
        run++;
      } else if (!sameDay(ds[i - 1], ds[i])) {
        run = 1;
      }
      if (run > best) best = run;
    }
    return best;
  }
  var best = 0, run = 0;
  for (var d = ds.first; !d.isAfter(ds.last); d = addDays(d, 1)) {
    if (completed.contains(d)) {
      run++;
      if (run > best) best = run;
    } else if (h.isScheduledOn(d)) {
      run = 0;
    }
  }
  return best;
}

class HabitGradientProgressTrack extends StatelessWidget {
  final double progress;
  final double height;
  final Color trackColor;
  const HabitGradientProgressTrack({
    super.key,
    required this.progress,
    required this.height,
    required this.trackColor,
  });

  @override
  Widget build(BuildContext context) {
    final value = progress.clamp(0.0, 1.0).toDouble();
    final colors = attendanceGradient(value * 100);
    final reduce = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) => Container(
        height: height,
        width: double.infinity,
        decoration: BoxDecoration(
          color: trackColor,
          borderRadius: BorderRadius.circular(30),
        ),
        clipBehavior: Clip.antiAlias,
        child: Align(
          alignment: Alignment.centerLeft,
          child: AnimatedContainer(
            duration:
                reduce ? Duration.zero : const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            width: constraints.maxWidth * value,
            height: height,
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [colors.$1, colors.$2]),
              borderRadius: BorderRadius.circular(30),
              boxShadow: [
                BoxShadow(
                  color: colors.$2.withOpacity(0.22),
                  blurRadius: 7,
                  spreadRadius: 0.5,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class HabitProgressBar extends StatelessWidget {
  final Habit habit;
  final bool compact;
  const HabitProgressBar(
      {super.key, required this.habit, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final key = dayKey(DateTime.now());
    final target = habit.target > 0 ? habit.target : 1;
    final done = habit.days.contains(key);
    final current = done ? target : (habit.progress[key] ?? 0).clamp(0, target);
    final ratio = (current / target).clamp(0.0, 1.0).toDouble();
    final on = onSurf(context);
    final String statusText;
    if (habit.isTime) {
      statusText = done
          ? 'Completed · ${fmtDur(target)}'
          : '${fmtDur(current)} / ${fmtDur(target)}';
    } else if (habit.isCount) {
      final u = habit.unit.trim().isEmpty ? '' : ' ${habit.unit.trim()}';
      statusText =
          done ? 'Target completed ($target$u)' : '$current / $target$u today';
    } else {
      statusText = done ? 'Completed today' : 'Not completed today';
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text(statusText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: compact ? 9.5 : 10.5,
                  fontWeight: FontWeight.w700,
                  color: done ? kHabit : on.withOpacity(0.68))),
        ),
        const SizedBox(width: 6),
        Text('${(ratio * 100).round()}%',
            style: TextStyle(
                fontSize: compact ? 10 : 11, color: on.withOpacity(0.52))),
      ]),
      const SizedBox(height: 5),
      HabitGradientProgressTrack(
        progress: ratio,
        height: compact ? 5 : 6,
        trackColor: on.withOpacity(0.09),
      ),
    ]);
  }
}

class HabitDailyProgress extends StatelessWidget {
  const HabitDailyProgress({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final today = dateOnly(DateTime.now());
          final key = dayKey(today);
          final active = store.habits
              .where((h) =>
                  h.isScheduledOn(today) ||
                  h.days.contains(key) ||
                  (h.progress[key] ?? 0) > 0)
              .toList();
          final total = active.length;
          final completed = active.where((h) => h.days.contains(key)).length;
          final ratio = total == 0 ? 0.0 : completed / total;
          final on = onSurf(context);
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Glass(
              padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Text('Today · $completed',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: on)),
                      const Spacer(),
                      Text(
                          total == 0 && store.habits.isNotEmpty
                              ? 'Rest day'
                              : '$total ${total == 1 ? 'habit' : 'habits'}',
                          style: TextStyle(
                              fontSize: 12, color: on.withOpacity(0.55))),
                    ]),
                    const SizedBox(height: 9),
                    HabitGradientProgressTrack(
                      progress: ratio,
                      height: 8,
                      trackColor: on.withOpacity(0.09),
                    ),
                  ]),
            ),
          );
        },
      );
}

class HabitStatsCard extends StatelessWidget {
  const HabitStatsCard({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (c, _) {
        final on = onSurf(c);
        var cur = 0, best = 0;
        for (final h in store.habits) {
          final s = streak(h);
          if (s > cur) cur = s;
          final l = longestStreak(h);
          if (l > best) best = l;
        }
        final cons = graphPoints('Month', 'all').last.value;
        Widget cell(IconData icon, Color col, String value, String label) =>
            Expanded(
              child: Column(children: [
                Icon(icon, color: col, size: 26),
                const SizedBox(height: 6),
                Text(value,
                    style: TextStyle(
                        fontSize: 22, fontWeight: FontWeight.w800, color: on)),
                const SizedBox(height: 2),
                Text(label,
                    style: TextStyle(fontSize: 12, color: on.withOpacity(0.6))),
              ]),
            );
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
          child: Glass(
            child: Row(children: [
              cell(Icons.local_fire_department_rounded, kWarn, '$cur',
                  'Current streak'),
              cell(Icons.emoji_events_rounded, kAccent, '$best',
                  'Longest streak'),
              cell(Icons.insights_rounded, kHabit,
                  cons == null ? '–' : '${cons.round()}%', 'Consistency'),
            ]),
          ),
        );
      },
    );
  }
}

class HabitCompactCard extends StatelessWidget {
  final Habit habit;
  const HabitCompactCard({super.key, required this.habit});

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final currentStreak = streak(habit);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 176),
      child: GestureDetector(
        onLongPress: () => confirmAndDeleteHabit(context, habit),
        child: Glass(
          radius: 22,
          padding: const EdgeInsets.all(13),
          onTap: () => openHabitDetailPage(context, habit),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: kHabit.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(14)),
                child:
                    Icon(habitIconData(habit.iconKey), size: 22, color: kHabit),
              ),
              const Spacer(),
              HabitCompletionButton(habit: habit, size: 44),
            ]),
            const SizedBox(height: 10),
            Text(habit.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    color: on)),
            if (!habit.isEveryDay || !habit.isBinary) ...[
              const SizedBox(height: 3),
              Text(
                !habit.isEveryDay ? habit.scheduleSummary : habit.targetSummary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: on.withOpacity(0.55)),
              ),
            ],
            const SizedBox(height: 6),
            HabitProgressBar(habit: habit, compact: true),
            const SizedBox(height: 4),
            _HabitStreakLine(
                value: currentStreak,
                color: on.withOpacity(0.62),
                fontSize: 10.5),
          ]),
        ),
      ),
    );
  }
}

class HabitCompactGrid extends StatelessWidget {
  const HabitCompactGrid({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: store,
        builder: (context, _) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final gap = constraints.maxWidth < 340 ? 8.0 : 10.0;
              final cardWidth = (constraints.maxWidth - gap) / 2;
              return Wrap(
                alignment: WrapAlignment.start,
                runAlignment: WrapAlignment.start,
                crossAxisAlignment: WrapCrossAlignment.start,
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final habit in store.habits)
                    SizedBox(
                      width: cardWidth,
                      child: HabitCompactCard(
                        key: ValueKey('compact_hab_${habit.id}'),
                        habit: habit,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
}

class HabitViewSelector extends StatelessWidget {
  final bool compact;
  const HabitViewSelector({super.key, required this.compact});
  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    Widget option(
            {required bool selected,
            required IconData icon,
            required String label,
            required VoidCallback tap}) =>
        Semantics(
          button: true,
          selected: selected,
          label: label,
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: () {
              if (!selected) selectionHaptic();
              tap();
            },
            child: AnimatedContainer(
              duration:
                  reduce ? Duration.zero : const Duration(milliseconds: 160),
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color:
                    selected ? kAccent.withOpacity(0.22) : Colors.transparent,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                    color: selected
                        ? kAccent.withOpacity(0.7)
                        : Colors.transparent),
              ),
              child: Icon(icon,
                  size: 19, color: selected ? kAccent : on.withOpacity(0.62)),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
          color: on.withOpacity(0.06), borderRadius: BorderRadius.circular(14)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        option(
            selected: compact,
            icon: Icons.grid_view_rounded,
            label: 'Compact view',
            tap: () => store.setCompactHabitView(true)),
        option(
            selected: !compact,
            icon: Icons.view_agenda_rounded,
            label: 'List view',
            tap: () => store.setCompactHabitView(false)),
      ]),
    );
  }
}

class HabitTrackerPage extends StatelessWidget {
  const HabitTrackerPage({super.key});
  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: store,
        builder: (c, _) => Stack(children: [
          Positioned.fill(
            child: RevealList(
              page: 'habits',
              padding: const EdgeInsets.only(bottom: 120),
              children: [
                const SubHeader(
                    title: 'Habit Tracker',
                    subtitle: 'Build habits and track your streaks.'),
                const HabitDailyProgress(),
                SectionTitle(
                  'My Habits',
                  trailing: HabitViewSelector(compact: store.compactHabitView),
                ),
                if (store.habits.isEmpty)
                  const EmptyCard(Icons.flag_circle_rounded,
                      'No habits yet.\nTap + to start tracking one.')
                else
                  AnimatedSize(
                    duration: MediaQuery.disableAnimationsOf(c)
                        ? Duration.zero
                        : const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(c)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      layoutBuilder: (current, previous) =>
                          current ?? const SizedBox.shrink(),
                      transitionBuilder: (child, animation) =>
                          FadeTransition(opacity: animation, child: child),
                      child: store.compactHabitView
                          ? const HabitCompactGrid(
                              key: ValueKey('habit_compact_grid'))
                          : const HabitReorderList(
                              key: ValueKey('habit_list_view')),
                    ),
                  ),
              ],
            ),
          ),
          Positioned(
            right: 20,
            bottom: 16,
            child: FabButton(
                icon: Icons.add_rounded, onTap: () => showHabitSheet(c)),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── pdf reader ─────────────────────────
const kPdfTool = Color(0xFFE5484D);
const _pdfStorageChannel = MethodChannel('studyflow/pdf_storage');
const _pdfStorageEvents = EventChannel('studyflow/pdf_storage_changes');
const _incomingPdfEvents = EventChannel('studyflow/incoming_pdfs');

void _logPdfPerformance(String event, Duration elapsed, {int? page}) {
  if (!kDebugMode) return;
  final pageDetail = page == null ? '' : ' page=$page';
  debugPrint(
    '[StudyFlow PDF perf] $event elapsedMs=${elapsed.inMilliseconds}$pageDetail',
  );
}

Future<void> _updatePdfCacheLease(LibDoc document, String method) async {
  if (!Platform.isAndroid || document.uri == null) return;
  try {
    await _pdfStorageChannel.invokeMethod<bool>(method, {
      'uri': document.uri,
      'modified': document.modified,
    });
  } catch (_) {
    // Cache cleanup is best-effort; a failed lease must not block PDF reading.
  }
}

/// One PDF in the local index. Legacy entries remain filesystem paths; newer
/// Android entries may use a persisted content URI and a canonical path key.
class LibDoc {
  String path;
  int size, modified;
  String? uri, displayName, canonicalPath;
  String? metadataKey;
  bool fav;
  int lastPage, pageCount;
  LibDoc(this.path, this.size, this.modified,
      {this.uri,
      this.displayName,
      this.canonicalPath,
      this.metadataKey,
      this.fav = false,
      this.lastPage = 0,
      this.pageCount = 0});
  String get id => uri ?? canonicalPath ?? path;
  String get identityKey => canonicalPath ?? uri ?? path;
  bool get isUriBacked => uri != null;
  String get name =>
      displayName ??
      (path.startsWith('content://')
          ? Uri.parse(path).pathSegments.last
          : path.split('/').last);
  String get title {
    final n = name;
    return n.toLowerCase().endsWith('.pdf') ? n.substring(0, n.length - 4) : n;
  }

  Map<String, dynamic> toJson() => {
        'p': path,
        's': size,
        'm': modified,
        if (uri != null) 'u': uri,
        if (displayName != null) 'n': displayName,
        if (canonicalPath != null) 'k': canonicalPath,
        if (metadataKey != null) 'x': metadataKey,
      };
  factory LibDoc.fromJson(Map<String, dynamic> j) => LibDoc(
        j['p'] as String,
        (j['s'] as num?)?.toInt() ?? 0,
        (j['m'] as num?)?.toInt() ?? 0,
        uri: j['u'] as String?,
        displayName: j['n'] as String?,
        canonicalPath: j['k'] as String?,
        metadataKey: j['x'] as String?,
      );

  factory LibDoc.fromStorageRow(Map<String, dynamic> row) {
    final uri = row['uri'] as String?;
    final canonicalPath = row['canonicalPath'] as String?;
    final path = uri ?? canonicalPath ?? '';
    return LibDoc(
      path,
      (row['size'] as num?)?.toInt() ?? 0,
      (row['modified'] as num?)?.toInt() ?? 0,
      uri: uri,
      displayName: row['name'] as String?,
      canonicalPath: canonicalPath,
    );
  }

  factory LibDoc.fromIncomingMessage(Map<String, dynamic> message) {
    final rawUri = message['uri'];
    if (rawUri is! String || rawUri.isEmpty) {
      throw const FormatException('The incoming PDF has no URI.');
    }
    final parsed = Uri.tryParse(rawUri);
    if (parsed == null) {
      throw const FormatException('The incoming PDF URI is malformed.');
    }
    final size = (message['size'] as num?)?.toInt() ?? 0;
    final modified = (message['modified'] as num?)?.toInt() ?? 0;
    final name = message['name'] as String?;
    final canonicalPath = message['canonicalPath'] as String?;
    if (parsed.scheme == 'content' && parsed.hasAuthority) {
      return LibDoc(
        rawUri,
        size,
        modified,
        uri: rawUri,
        displayName: name,
        canonicalPath: canonicalPath,
      );
    }
    if (parsed.scheme == 'file') {
      final path = message['path'] as String? ?? parsed.toFilePath();
      if (!path.startsWith('/')) {
        throw const FormatException('The incoming file path is invalid.');
      }
      return LibDoc(
        path,
        size,
        modified,
        displayName: name,
        canonicalPath: canonicalPath ?? path,
      );
    }
    throw const FormatException('Only local PDF documents can be opened.');
  }
}

String fmtBytes(int b) {
  if (b < 1024) return '$b B';
  final kb = b / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}

/// Walks shared storage and returns [path, size, modifiedMs] for every PDF.
/// Runs in a background isolate. Unreadable folders are skipped, hidden folders
/// and the Android/ data area are ignored.
List<List<Object>> scanForPdfs() {
  final roots = <String>['/storage/emulated/0'];
  try {
    for (final e in Directory('/storage').listSync(followLinks: false)) {
      final n = e.path.split('/').last;
      if (e is Directory && n != 'emulated' && n != 'self') roots.add(e.path);
    }
  } catch (_) {}
  final skip = <String>{for (final r in roots) '$r/Android'};
  final out = <List<Object>>[];
  final stack = <Directory>[for (final r in roots) Directory(r)];
  while (stack.isNotEmpty) {
    final dir = stack.removeLast();
    List<FileSystemEntity> items;
    try {
      items = dir.listSync(followLinks: false);
    } catch (_) {
      continue;
    }
    for (final e in items) {
      final name = e.path.split('/').last;
      if (name.startsWith('.')) continue;
      if (e is Directory) {
        if (!skip.contains(e.path)) stack.add(e);
      } else if (e is File && name.toLowerCase().endsWith('.pdf')) {
        try {
          final st = e.statSync();
          out.add([e.path, st.size, st.modified.millisecondsSinceEpoch]);
        } catch (_) {}
      }
    }
  }
  return out;
}

Future<bool> hasPdfAccess() async {
  if (!Platform.isAndroid) return Permission.storage.isGranted;
  if (await Permission.manageExternalStorage.isGranted) return true;
  return Permission.storage.isGranted;
}

/// Android 11+: opens the "All files access" screen. Android 10 and below:
/// the normal storage permission dialog.
Future<bool> requestPdfAccess() async {
  if (!Platform.isAndroid)
    return (await Permission.storage.request()).isGranted;
  final st = await Permission.manageExternalStorage.request();
  if (st.isGranted) return true;
  final legacy = await Permission.storage.request();
  return legacy.isGranted;
}

Future<List<LibDoc>> _readNativePdfRows(String method) async {
  final rows = await _pdfStorageChannel.invokeListMethod<Object?>(method);
  return [
    for (final row in rows ?? const <Object?>[])
      if (row is Map) LibDoc.fromStorageRow(Map<String, dynamic>.from(row)),
  ];
}

Future<List<LibDoc>> _discoverPdfDocuments() async {
  if (!Platform.isAndroid) {
    final found = await Isolate.run(scanForPdfs);
    return [
      for (final row in found)
        LibDoc(row[0] as String, row[1] as int, row[2] as int),
    ];
  }

  var mediaStoreSucceeded = false;
  var foldersSucceeded = false;
  final discovered = <LibDoc>[];
  try {
    discovered.addAll(await _readNativePdfRows('scanMediaStore'));
    mediaStoreSucceeded = true;
  } catch (_) {
    // SAF folder results can still be used when MediaStore is restricted.
  }
  try {
    discovered.addAll(await _readNativePdfRows('scanSelectedFolders'));
    foldersSucceeded = true;
  } catch (_) {
    // Keep the accessible MediaStore results when a provider is unavailable.
  }
  if (!mediaStoreSucceeded && await hasPdfAccess()) {
    final found = await Isolate.run(scanForPdfs);
    discovered.addAll([
      for (final row in found)
        LibDoc(row[0] as String, row[1] as int, row[2] as int),
    ]);
  } else if (!mediaStoreSucceeded && !foldersSucceeded) {
    throw StateError('Android PDF storage APIs are unavailable.');
  }

  final unique = <String, LibDoc>{};
  for (final document in discovered) {
    final key = document.identityKey;
    if (key.isNotEmpty) unique.putIfAbsent(key, () => document);
  }
  return unique.values.toList();
}

Future<int>? _pdfScanInFlight;

/// Queries the shared document index and only walks user-selected folders.
/// The previous filesystem walk is retained as a permission-backed fallback.
Future<int> scanPdfLibrary() {
  final active = _pdfScanInFlight;
  if (active != null) return active;
  late final Future<int> task;
  task = _scanPdfLibrary().whenComplete(() {
    if (identical(_pdfScanInFlight, task)) _pdfScanInFlight = null;
  });
  _pdfScanInFlight = task;
  return task;
}

Future<int> _scanPdfLibrary() async {
  final found = await _discoverPdfDocuments();
  final old = <String, LibDoc>{};
  for (final document in store.pdfs) {
    old[document.id] = document;
    old[document.path] = document;
    if (document.metadataKey != null) {
      old[document.metadataKey!] = document;
    }
    if (document.uri != null) old[document.uri!] = document;
    if (document.canonicalPath != null) {
      old[document.canonicalPath!] = document;
    }
  }
  for (final document in found) {
    final previous = old[document.id] ??
        (document.canonicalPath == null
            ? null
            : old[document.canonicalPath!]) ??
        (document.uri == null ? null : old[document.uri!]) ??
        old[document.path];
    if (previous == null) {
      final savedKey = store._pdfSavedMeta.containsKey(document.id)
          ? document.id
          : document.path;
      final saved = store._pdfSavedMeta[savedKey];
      if (saved != null &&
          (document.size <= 0 ||
              saved['s'] == null ||
              saved['s'] == document.size) &&
          (document.modified <= 0 ||
              saved['m'] == null ||
              saved['m'] == document.modified)) {
        document.metadataKey = savedKey;
        document.fav = saved['f'] == 1;
        document.lastPage = saved['l'] ?? 0;
        document.pageCount = saved['c'] ?? 0;
      } else if (saved != null) {
        document.metadataKey =
            '${document.id}::${document.size}::${document.modified}';
      }
    } else {
      final sameVersion = (document.size <= 0 ||
              previous.size <= 0 ||
              document.size == previous.size) &&
          (document.modified <= 0 ||
              previous.modified <= 0 ||
              document.modified == previous.modified);
      if (sameVersion) {
        document.metadataKey = previous.metadataKey;
        document.fav = previous.fav;
        document.lastPage = previous.lastPage;
        document.pageCount = previous.pageCount;
      } else {
        document.metadataKey =
            '${document.id}::${document.size}::${document.modified}';
      }
    }
  }
  store.setPdfIndex(found);
  return found.length;
}

Future<int?> pdfPageCount(LibDoc document) async {
  await _updatePdfCacheLease(document, 'retainPdfCache');
  try {
    final d = document.uri == null
        ? await PdfDocument.openFile(document.path)
        : await _pdfDocumentRef(document).loadDocument((_, [__]) {});
    final n = d.pages.length;
    await d.dispose();
    return n;
  } catch (_) {
    return null;
  } finally {
    await _updatePdfCacheLease(document, 'releasePdfCache');
  }
}

PdfDocumentRef _pdfDocumentRef(LibDoc document,
    {PdfPasswordProvider? passwordProvider}) {
  final uri = document.uri;
  if (uri == null) {
    return PdfDocumentRefFile(document.path,
        passwordProvider: passwordProvider);
  }
  return _StoragePdfDocumentRef(
    uri,
    document.size,
    document.modified,
    passwordProvider: passwordProvider,
  );
}

class _StoragePdfDocumentRef extends PdfDocumentRef {
  final String uri;
  final int size, modified;
  @override
  final PdfPasswordProvider? passwordProvider;
  @override
  bool get firstAttemptByEmptyPassword => true;

  _StoragePdfDocumentRef(this.uri, this.size, this.modified,
      {this.passwordProvider})
      : super(key: PdfDocumentRefKey(uri));

  @override
  Future<PdfDocument> loadDocument(
      PdfDocumentLoaderProgressCallback progressCallback) async {
    final stopwatch = kDebugMode ? (Stopwatch()..start()) : null;
    await pdfrxFlutterInitialize();
    final actualSize = size > 0
        ? size
        : await _pdfStorageChannel.invokeMethod<int>(
              'getPdfSize',
              {'uri': uri, 'modified': modified},
            ) ??
            0;
    if (actualSize <= 0) {
      throw FileSystemException('The PDF size is unavailable.', uri);
    }
    final document = await PdfDocument.openCustom(
      read: (buffer, position, length) async {
        final bytes = await _pdfStorageChannel.invokeMethod<Uint8List>(
          'readPdfRange',
          {
            'uri': uri,
            'position': position,
            'length': length,
            'fileSize': actualSize,
            'modified': modified,
          },
        );
        if (bytes == null) {
          throw FileSystemException('The PDF is no longer accessible.', uri);
        }
        buffer.setRange(0, bytes.length, bytes);
        return bytes.length;
      },
      fileSize: actualSize,
      sourceName: uri,
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: true,
    );
    if (stopwatch != null) {
      _logPdfPerformance('custom_document_initialized', stopwatch.elapsed);
    }
    return document;
  }
}

List<LibDoc> sortedPdfs(List<LibDoc> src, String mode) {
  final l = [...src];
  int byName(LibDoc a, LibDoc b) =>
      a.title.toLowerCase().compareTo(b.title.toLowerCase());
  switch (mode) {
    case 'modOld':
      l.sort((a, b) => a.modified.compareTo(b.modified));
    case 'nameAz':
      l.sort(byName);
    case 'nameZa':
      l.sort((a, b) => byName(b, a));
    case 'sizeBig':
      l.sort((a, b) => b.size.compareTo(a.size));
    case 'sizeSmall':
      l.sort((a, b) => a.size.compareTo(b.size));
    default:
      l.sort((a, b) => b.modified.compareTo(a.modified));
  }
  return l;
}

const Map<String, String> kPdfSortLabels = {
  'modNew': 'Last modified · newest first',
  'modOld': 'Last modified · oldest first',
  'nameAz': 'Name · A to Z',
  'nameZa': 'Name · Z to A',
  'sizeBig': 'Size · largest first',
  'sizeSmall': 'Size · smallest first',
};

void pdfSnack(BuildContext c, String msg) {
  if (!c.mounted) return;
  ScaffoldMessenger.of(c)
    ..hideCurrentSnackBar()
    ..showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, content: Text(msg)));
}

// ───────── library ─────────
class PdfLibraryPage extends StatefulWidget {
  const PdfLibraryPage({super.key});
  @override
  State<PdfLibraryPage> createState() => _PdfLibraryPageState();
}

class _PdfLibraryPageState extends State<PdfLibraryPage>
    with WidgetsBindingObserver {
  bool? _perm; // null = checking
  bool _scanning = false;
  bool _scanAgain = false;
  bool _favOnly = false;
  String _query = '';
  String? _note;
  StreamSubscription<dynamic>? _storageEvents;
  Timer? _storageRefreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid) {
      _storageEvents = _pdfStorageEvents.receiveBroadcastStream().listen(
            (_) => _scheduleStorageRefresh(),
            onError: (_) {},
          );
    }
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _storageRefreshTimer?.cancel();
    _storageEvents?.cancel();
    super.dispose();
  }

  // returning from Android settings (or a revoked permission) is picked up here
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    final ok = await hasPdfAccess();
    if (!mounted) return;
    setState(() => _perm = ok);
    await _scan();
  }

  void _scheduleStorageRefresh() {
    _storageRefreshTimer?.cancel();
    _storageRefreshTimer = Timer(const Duration(milliseconds: 700), _scan);
  }

  Future<void> _scan() async {
    if (_scanning) {
      _scanAgain = true;
      await scanPdfLibrary();
      return;
    }
    setState(() {
      _scanning = true;
      _note = null;
    });
    try {
      await scanPdfLibrary();
    } catch (_) {
      _note = "Couldn't finish scanning your storage.";
    }
    if (mounted) {
      setState(() => _scanning = false);
      if (_scanAgain) {
        _scanAgain = false;
        unawaited(_scan());
      }
    }
  }

  Future<void> _ask() async {
    final ok = await requestPdfAccess();
    if (!mounted) return;
    setState(() => _perm = ok);
    if (ok) await _scan();
  }

  Future<List<Map<String, dynamic>>> _loadFolders() async {
    final rows = await _pdfStorageChannel.invokeListMethod<Object?>(
          'listPdfFolders',
        ) ??
        const <Object?>[];
    return [
      for (final row in rows)
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }

  Future<void> _manageFolders(BuildContext c) async {
    if (!Platform.isAndroid) {
      pdfSnack(c, 'Folder selection is available on Android.');
      return;
    }
    var folders = <Map<String, dynamic>>[];
    try {
      folders = await _loadFolders();
    } catch (_) {
      if (c.mounted) pdfSnack(c, "Couldn't load your selected folders.");
      return;
    }
    if (!c.mounted) return;
    await showModalBottomSheet<void>(
      context: c,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          Future<void> reload() async {
            try {
              final next = await _loadFolders();
              if (ctx.mounted) setModal(() => folders = next);
            } catch (_) {
              if (ctx.mounted) {
                setModal(() => _note = "Couldn't load your selected folders.");
              }
            }
          }

          Future<void> addFolder() async {
            try {
              final picked = await _pdfStorageChannel
                  .invokeMapMethod<String, Object?>('pickPdfFolder');
              if (picked != null) {
                await reload();
                await _scan();
              }
            } catch (_) {
              if (ctx.mounted)
                pdfSnack(ctx, "Couldn't keep access to that folder.");
            }
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
              child: Glass(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: onSurf(ctx).withOpacity(0.3),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    Text('PDF folders',
                        style: TextStyle(
                            color: onSurf(ctx),
                            fontSize: 18,
                            fontWeight: FontWeight.w800)),
                    const SizedBox(height: 6),
                    Text(
                      'Android can discover PDFs it exposes in shared storage. Choose folders to include other shared locations; private app storage remains unavailable.',
                      style: TextStyle(
                          color: onSurf(ctx).withOpacity(0.65), height: 1.35),
                    ),
                    const SizedBox(height: 10),
                    if (folders.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text('No folders selected yet.',
                            style: TextStyle(
                                color: onSurf(ctx).withOpacity(0.65))),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 250),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: folders.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final folder = folders[index];
                            final available = folder['available'] == true;
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                available
                                    ? Icons.folder_rounded
                                    : Icons.folder_off_rounded,
                                color: available ? kAccent : kBad,
                              ),
                              title: Text(folder['name'] as String? ??
                                  'Selected folder'),
                              subtitle: Text(available
                                  ? 'Access saved'
                                  : 'Access unavailable · select again'),
                              trailing: IconButton(
                                tooltip: 'Remove folder',
                                icon: const Icon(Icons.close_rounded),
                                onPressed: () async {
                                  try {
                                    await _pdfStorageChannel.invokeMethod<bool>(
                                      'removePdfFolder',
                                      {'uri': folder['uri']},
                                    );
                                    await reload();
                                    await _scan();
                                  } catch (_) {
                                    if (ctx.mounted) {
                                      pdfSnack(
                                          ctx, "Couldn't remove that folder.");
                                    }
                                  }
                                },
                              ),
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: addFolder,
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('Choose folder'),
                      ),
                    ),
                    if (_perm == false) ...[
                      const SizedBox(height: 4),
                      SizedBox(
                        width: double.infinity,
                        child: TextButton.icon(
                          onPressed: _ask,
                          icon: const Icon(Icons.search_rounded),
                          label: const Text(
                              'Enable automatic shared-storage search'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _open(BuildContext c, LibDoc d) {
    final openTimer = kDebugMode ? (Stopwatch()..start()) : null;
    if (kDebugMode) _logPdfPerformance('open_requested', Duration.zero);
    if (d.uri == null && !File(d.path).existsSync()) {
      store.removePdf(d.id);
      pdfSnack(c, 'That file is no longer available. Refresh to search again.');
      return;
    }
    openScreen(c, PdfReaderPage(doc: d, openTimer: openTimer));
  }

  Future<void> _rename(BuildContext c, LibDoc d) async {
    final ctl = TextEditingController(text: d.title);
    ctl.selection = TextSelection(baseOffset: 0, extentOffset: ctl.text.length);
    String? err;
    final dir = d.path.substring(0, d.path.lastIndexOf('/'));
    final name = await showDialog<String>(
      context: c,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        void submit() {
          final t = ctl.text.trim();
          if (t.isEmpty || t.contains('/') || t.startsWith('.')) {
            set(() => err = 'Enter a valid file name');
            return;
          }
          if (d.uri == null &&
              t != d.title &&
              File('$dir/$t.pdf').existsSync()) {
            set(() => err = 'A file with that name already exists');
            return;
          }
          Navigator.pop(ctx, t);
        }

        return AlertDialog(
          title: const Text('Rename PDF'),
          content: TextField(
            controller: ctl,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration:
                deco(ctx, 'Name').copyWith(errorText: err, suffixText: '.pdf'),
            onChanged: (_) {
              if (err != null) set(() => err = null);
            },
            onSubmitted: (_) => submit(),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(onPressed: submit, child: const Text('Rename')),
          ],
        );
      }),
    );
    if (name == null || name == d.title) return;
    if (d.uri != null) {
      final newName = '$name.pdf';
      try {
        final newUri = await _pdfStorageChannel.invokeMethod<String>(
          'renamePdf',
          {'uri': d.uri, 'name': newName},
        );
        if (newUri == null) throw FileSystemException('Rename failed.');
        store.renamePdfUri(d, newUri, newName);
      } catch (_) {
        if (c.mounted) pdfSnack(c, "Couldn't rename this PDF.");
      }
      return;
    }
    try {
      await File(d.path).rename('$dir/$name.pdf');
      store.renamePdf(d, '$dir/$name.pdf');
    } on FileSystemException {
      if (c.mounted)
        pdfSnack(c,
            "Couldn't rename the file. Check that StudyFlow still has file access.");
    }
  }

  Future<void> _share(BuildContext c, LibDoc d) async {
    try {
      if (d.uri != null) {
        await _pdfStorageChannel.invokeMethod<bool>('sharePdf', {'uri': d.uri});
      } else {
        if (!File(d.path).existsSync()) {
          store.removePdf(d.id);
          pdfSnack(c, 'That file is no longer available.');
          return;
        }
        await Share.shareXFiles([XFile(d.path)]);
      }
    } catch (_) {
      if (c.mounted) pdfSnack(c, "Couldn't share this file.");
    }
  }

  Future<void> _delete(BuildContext c, LibDoc d) async {
    if (!await confirmDelete(c, d.name)) return;
    try {
      if (d.uri != null) {
        await _pdfStorageChannel.invokeMethod<bool>(
          'deletePdf',
          {'uri': d.uri},
        );
      } else {
        await File(d.path).delete();
      }
      store.removePdf(d.id);
    } catch (_) {
      if (c.mounted)
        pdfSnack(c,
            "Couldn't delete this PDF. Check that StudyFlow still has access.");
    }
  }

  Future<void> _info(BuildContext c, LibDoc d) async {
    final count = d.pageCount > 0 ? d.pageCount : await pdfPageCount(d);
    if (count != null && count != d.pageCount)
      store.setPdfPage(d, d.lastPage, count: count);
    if (!c.mounted) return;
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
                width: 84,
                child: Text(k,
                    style: TextStyle(color: onSurf(c).withOpacity(0.6)))),
            Expanded(child: Text(v)),
          ]),
        );
    await showDialog<void>(
      context: c,
      builder: (ctx) => AlertDialog(
        title: const Text('PDF information'),
        content: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                row('Name', d.name),
                row('Size', fmtBytes(d.size)),
                row('Pages', count == null ? 'Unavailable' : '$count'),
                row(
                    'Modified',
                    DateFormat('d MMM yyyy, h:mm a').format(
                        DateTime.fromMillisecondsSinceEpoch(d.modified))),
                row('Location', d.path),
                row('Favourite', d.fav ? 'Yes' : 'No'),
              ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close'))
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return screenFrame(
      context,
      ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final on = onSurf(c);
          Widget header = SubHeader(
            title: 'PDF Reader',
            subtitle: _perm == null
                ? 'Checking available folders...'
                : '${store.pdfs.length} documents',
            actions: [
              GlassIconBtn(Icons.folder_open_rounded, () => _manageFolders(c)),
              GlassIconBtn(Icons.refresh_rounded, _scan),
              PopupMenuButton<String>(
                tooltip: 'Sort',
                color: isDark(c) ? const Color(0xFF1B1636) : Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
                onSelected: store.setPdfSort,
                itemBuilder: (_) => [
                  for (final e in kPdfSortLabels.entries)
                    PopupMenuItem(
                      value: e.key,
                      child: Row(children: [
                        Icon(Icons.check_rounded,
                            size: 18,
                            color: store.pdfSort == e.key
                                ? kAccent
                                : Colors.transparent),
                        const SizedBox(width: 8),
                        Text(e.value),
                      ]),
                    ),
                ],
                child: Glass(
                  radius: 16,
                  padding: const EdgeInsets.all(11),
                  child: Icon(Icons.sort_rounded, size: 22, color: on),
                ),
              ),
            ],
          );
          if (_perm == null) {
            return Column(children: [
              header,
              const Expanded(child: Center(child: CircularProgressIndicator()))
            ]);
          }
          final q = _query.trim().toLowerCase();
          var items = sortedPdfs(store.pdfs, store.pdfSort);
          if (_favOnly) items = items.where((d) => d.fav).toList();
          if (q.isNotEmpty)
            items =
                items.where((d) => d.name.toLowerCase().contains(q)).toList();

          return Column(children: [
            header,
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: deco(c, 'Search PDFs by name').copyWith(
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: !_favOnly,
                  selectedColor: kAccent.withOpacity(0.35),
                  onSelected: (_) => setState(() => _favOnly = false),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  avatar:
                      const Icon(Icons.star_rounded, size: 18, color: kWarn),
                  label: const Text('Favourites'),
                  selected: _favOnly,
                  selectedColor: kAccent.withOpacity(0.35),
                  onSelected: (_) => setState(() => _favOnly = true),
                ),
              ]),
            ),
            if (_scanning) const LinearProgressIndicator(minHeight: 2),
            if (_note != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
                child: Text(_note!,
                    style: const TextStyle(fontSize: 12.5, color: kBad)),
              ),
            Expanded(
              child: items.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.only(top: 20),
                      children: [
                          EmptyCard(
                            Icons.picture_as_pdf_rounded,
                            _scanning
                                ? 'Looking for PDFs on your phone...'
                                : (store.pdfs.isEmpty
                                    ? (_perm == false
                                        ? 'No PDFs found in available folders.\nChoose folders to add PDFs.'
                                        : 'No PDFs found yet.\nChoose folders or tap refresh to search again.')
                                    : 'No PDFs match.'),
                          ),
                        ])
                  : ListView.builder(
                      physics: const ClampingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: const EdgeInsets.only(bottom: 30),
                      itemCount: items.length,
                      itemBuilder: (ctx, i) => PdfTile(
                        key: ValueKey(items[i].path),
                        doc: items[i],
                        onOpen: () => _open(ctx, items[i]),
                        onRename: () => _rename(ctx, items[i]),
                        onShare: () => _share(ctx, items[i]),
                        onInfo: () => _info(ctx, items[i]),
                        onDelete: () => _delete(ctx, items[i]),
                      ),
                    ),
            ),
          ]);
        },
      ),
    );
  }
}

/// Library row. It uses a flat translucent card instead of the blurred Glass so
/// long lists scroll smoothly.
class PdfTile extends StatelessWidget {
  final LibDoc doc;
  final VoidCallback onOpen, onRename, onShare, onInfo, onDelete;
  const PdfTile({
    super.key,
    required this.doc,
    required this.onOpen,
    required this.onRename,
    required this.onShare,
    required this.onInfo,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final on = onSurf(context);
    final d = isDark(context);
    final sub = [
      fmtBytes(doc.size),
      DateFormat('d MMM yyyy')
          .format(DateTime.fromMillisecondsSinceEpoch(doc.modified)),
      if (doc.lastPage > 0)
        'page ${doc.lastPage}${doc.pageCount > 0 ? '/${doc.pageCount}' : ''}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onOpen,
          child: Ink(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(d ? 0.08 : 0.6),
              borderRadius: BorderRadius.circular(20),
              border:
                  Border.all(color: Colors.white.withOpacity(d ? 0.14 : 0.8)),
            ),
            child: Row(children: [
              Container(
                width: 44,
                height: 52,
                decoration: BoxDecoration(
                  color: kPdfTool.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.picture_as_pdf_rounded,
                    color: kPdfTool, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(doc.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: on)),
                      const SizedBox(height: 3),
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: on.withOpacity(0.6))),
                    ]),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip:
                    doc.fav ? 'Remove from favourites' : 'Add to favourites',
                icon: Icon(
                    doc.fav ? Icons.star_rounded : Icons.star_border_rounded,
                    color: doc.fav ? kWarn : on.withOpacity(0.5)),
                onPressed: () => store.togglePdfFav(doc),
              ),
              PopupMenuButton<String>(
                icon:
                    Icon(Icons.more_vert_rounded, color: on.withOpacity(0.55)),
                color: d ? const Color(0xFF1B1636) : Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
                onSelected: (v) {
                  if (v == 'rename') onRename();
                  if (v == 'share') onShare();
                  if (v == 'info') onInfo();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  const PopupMenuItem(value: 'share', child: Text('Share')),
                  const PopupMenuItem(
                      value: 'info', child: Text('Information')),
                  const PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete', style: TextStyle(color: kBad))),
                ],
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ───────── reader ─────────
Color pdfBgColor(String m) {
  if (m == 'sepia') return const Color(0xFFF1E4C8);
  if (m == 'blue') return const Color(0xFFD7E8F7);
  if (m == 'black') return Colors.black;
  return Colors.white;
}

/// Reading backgrounds are applied as a colour filter over the rendered pages;
/// the PDF file itself is never changed.
ColorFilter pdfFilter(String m) {
  if (m == 'sepia')
    return const ColorFilter.mode(Color(0xFFF1E4C8), BlendMode.multiply);
  if (m == 'blue')
    return const ColorFilter.mode(Color(0xFFD7E8F7), BlendMode.multiply);
  if (m == 'black') {
    return const ColorFilter.matrix(<double>[
      -1, 0, 0, 0, 255, //
      0, -1, 0, 0, 255,
      0, 0, -1, 0, 255,
      0, 0, 0, 1, 0,
    ]);
  }
  return const ColorFilter.mode(Colors.transparent, BlendMode.dst);
}

PdfPageLayout horizontalPdfLayout(List<PdfPage> pages, PdfViewerParams params) {
  final height = pages.fold<double>(0, (p, e) => math.max(p, e.height)) +
      params.margin * 2;
  final rects = <Rect>[];
  var x = params.margin;
  for (final pg in pages) {
    rects.add(Rect.fromLTWH(x, (height - pg.height) / 2, pg.width, pg.height));
    x += pg.width + params.margin;
  }
  return PdfPageLayout(pageLayouts: rects, documentSize: Size(x, height));
}

class PdfReaderPage extends StatefulWidget {
  final LibDoc doc;
  final Stopwatch? openTimer;
  const PdfReaderPage({super.key, required this.doc, this.openTimer});
  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage> {
  late PdfViewerController _ctrl = PdfViewerController();
  PdfTextSearcher? _searcher;
  final TextEditingController _q = TextEditingController();
  int _viewerGen =
      0; // bumped to give the viewer a fresh start when the layout mode changes
  bool _ready = false, _searchOpen = false, _hasText = true;
  bool _firstPageImageReady = false, _documentLoadFinished = false;
  bool _textLayerDetectionStarted = false;
  PdfDocument? _readyDocument;
  int _page = 1, _pages = 0;
  Timer? _saveT, _snapT;
  bool _lastHoriz = false;
  // page-by-page bookkeeping
  double? _navScale;
  int _pointers = 0, _startPage = 1;
  bool _multi = false;
  Offset _downPos = Offset.zero;

  @override
  void initState() {
    super.initState();
    unawaited(_updatePdfCacheLease(widget.doc, 'retainPdfCache'));
    _lastHoriz = store.pdfHoriz;
    WakelockPlus.toggle(enable: store.pdfKeepOn);
  }

  @override
  void dispose() {
    _saveT?.cancel();
    _snapT?.cancel();
    unawaited(_updatePdfCacheLease(widget.doc, 'releasePdfCache'));
    if (_ready) store.setPdfPage(widget.doc, _page);
    WakelockPlus.disable();
    _searcher?.removeListener(_onSearch);
    _searcher?.dispose();
    _searcher = null;
    _q.dispose();
    super.dispose();
  }

  void _onSearch() {
    if (mounted) setState(() {});
  }

  Duration get _openElapsed => widget.openTimer?.elapsed ?? Duration.zero;

  void _onDocumentChanged(PdfDocument? document) {
    if (document == null) return;
    _logPdfPerformance('document_initialized', _openElapsed);
  }

  void _onDocumentLoadFinished(PdfDocumentRef documentRef, bool succeeded) {
    if (!mounted || _documentLoadFinished) return;
    _documentLoadFinished = true;
    if (!succeeded) {
      _logPdfPerformance('document_load_failed', _openElapsed);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeStartTextLayerDetection();
      });
      return;
    }
    // pdfrx invokes this after the initial page image is in its image cache.
    _firstPageImageReady = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _logPdfPerformance('first_page_frame_after_image_ready', _openElapsed);
      _maybeStartTextLayerDetection();
    });
    _maybeStartTextLayerDetection();
  }

  void _maybeStartTextLayerDetection() {
    if (!_ready || !_documentLoadFinished || _textLayerDetectionStarted) return;
    final document = _readyDocument;
    if (document == null) return;
    _textLayerDetectionStarted = true;
    final stopwatch = kDebugMode ? (Stopwatch()..start()) : null;
    _detectTextLayer(document).then((hasText) {
      if (!mounted) return;
      if (stopwatch != null) {
        _logPdfPerformance('text_layer_detection_complete', stopwatch.elapsed);
      }
      setState(() => _hasText = hasText);
    });
  }

  Future<String?> _askPassword() async {
    final ctl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Password required'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          obscureText: true,
          decoration: deco(ctx, 'Password'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctl.text),
              child: const Text('Open')),
        ],
      ),
    );
  }

  Future<bool> _detectTextLayer(PdfDocument doc) async {
    try {
      final n = math.min(5, doc.pages.length);
      for (var i = 0; i < n; i++) {
        final t = await doc.pages[i].loadText();
        if ((t?.fullText ?? '').trim().isNotEmpty) return true;
      }
      return false;
    } catch (_) {
      return true;
    }
  }

  void _onReady(PdfDocument doc, PdfViewerController ctrl) {
    if (!mounted) return;
    _readyDocument = doc;
    _logPdfPerformance('viewer_ready', _openElapsed);

    // PdfTextSearcher registers for document changes in its constructor.
    // Create it only after PdfViewer reports that its document is ready.
    if (_searcher != null) {
      _searcher?.removeListener(_onSearch);
      _searcher?.dispose();
    }
    _searcher = PdfTextSearcher(ctrl)..addListener(_onSearch);

    setState(() {
      _ready = true;
      _pages = doc.pages.length;
    });
    store.setPdfPage(widget.doc, widget.doc.lastPage, count: doc.pages.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _navScale = _ctrl.value.getMaxScaleOnAxis();
    });
    _maybeStartTextLayerDetection();
  }

  void _onPage(int? n) {
    if (n == null || !mounted) return;
    final previousPage = _page;
    setState(() => _page = n);
    if (kDebugMode && _firstPageImageReady && n != previousPage) {
      final frameTimer = Stopwatch()..start();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _page != n) return;
        // pdfrx exposes no later-page image-completion callback; this is a frame marker.
        _logPdfPerformance(
          'subsequent_page_navigation_frame',
          frameTimer.elapsed,
          page: n,
        );
      });
    }
    _saveT?.cancel();
    _saveT = Timer(const Duration(milliseconds: 600),
        () => store.setPdfPage(widget.doc, n));
  }

  void _go(int n) {
    if (!_ready) return;
    final t = n.clamp(1, _pages).toInt();
    _ctrl.goToPage(
        pageNumber: t, anchor: store.pdfHoriz ? PdfPageAnchor.center : null);
  }

  Future<void> _gotoDialog() async {
    if (!_ready) return;
    final v = await askNumber(context,
        title: 'Go to page',
        value: _page,
        min: 1,
        max: _pages,
        unit: 'Page number');
    if (v != null) _go(v);
  }

  // ── page-by-page: after a single-finger drag ends, settle on exactly one page ──
  void _pointerDown(PointerDownEvent e) {
    _pointers++;
    if (_pointers == 1) {
      _downPos = e.position;
      _startPage = _page;
      _multi = false;
    } else {
      _multi = true;
    }
  }

  void _pointerUp(PointerUpEvent e) {
    _pointers = math.max(0, _pointers - 1);
    if (_pointers != 0 || _multi || !store.pdfPaged || !_ready) return;
    final delta = e.position - _downPos;
    _snapT?.cancel();
    _snapT = Timer(const Duration(milliseconds: 90), () => _snap(delta));
  }

  void _pointerCancel(PointerCancelEvent e) =>
      _pointers = math.max(0, _pointers - 1);

  Future<void> _snap(Offset delta) async {
    if (!mounted || !_ready) return;
    final scale = _ctrl.value.getMaxScaleOnAxis();
    _navScale ??= scale;
    if (scale > _navScale! * 1.12)
      return; // zoomed in: let the reader pan freely
    final dist = store.pdfHoriz ? delta.dx : delta.dy;
    var target = _ctrl.pageNumber ?? _page;
    if (dist.abs() > 36) target = _startPage + (dist < 0 ? 1 : -1);
    target = target.clamp(1, _pages).toInt();
    await _ctrl.goToPage(
        pageNumber: target,
        anchor: store.pdfHoriz ? PdfPageAnchor.center : null);
    if (mounted) _navScale = _ctrl.value.getMaxScaleOnAxis();
  }

  void _modeChanged() {
    WakelockPlus.toggle(enable: store.pdfKeepOn);
    if (_lastHoriz == store.pdfHoriz) return;
    _lastHoriz = store.pdfHoriz;
    // pdfrx 2.4 has no relayout(): a new viewer with its own controller is
    // created, and its searcher is initialized when the new viewer is ready.
    if (_ready) store.setPdfPage(widget.doc, _page);
    _searcher?.removeListener(_onSearch);
    _searcher?.dispose();
    _searcher = null;
    _q.clear();
    setState(() {
      _ctrl = PdfViewerController();
      _viewerGen++;
      _ready = false;
      _firstPageImageReady = false;
      _documentLoadFinished = false;
      _readyDocument = null;
      _navScale = null;
    });
  }

  void _search(String v) {
    final t = v.trim();
    final searcher = _searcher;
    if (searcher == null) return;
    if (t.isEmpty) {
      searcher.resetTextSearch();
    } else {
      searcher.startTextSearch(t, caseInsensitive: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (didPop, result) {
        if (didPop && _ready) store.setPdfPage(widget.doc, _page);
      },
      child: ListenableBuilder(
        listenable: store,
        builder: (c, _) {
          final bg = store.pdfBg;
          final fg = bg == 'black' ? Colors.white : const Color(0xFF1B1636);
          final dim = (1 - store.pdfBright).clamp(0.0, 0.75).toDouble();
          final searcher = _searcher;
          final matches = searcher?.matches.length ?? 0;
          final cur = searcher?.currentIndex;

          Widget barBtn(IconData i, VoidCallback? f, {String? tip}) =>
              IconButton(
                tooltip: tip,
                icon: Icon(i, color: f == null ? fg.withOpacity(0.3) : fg),
                onPressed: f,
              );

          final top = Container(
            color: pdfBgColor(bg),
            child: SafeArea(
              bottom: false,
              child: Container(
                height: 54,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                color: fg.withOpacity(0.06),
                child: Row(children: [
                  barBtn(Icons.arrow_back_ios_new_rounded,
                      () => Navigator.of(c).pop(),
                      tip: 'Back'),
                  Expanded(
                    child: Text(widget.doc.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: fg)),
                  ),
                  barBtn(Icons.search_rounded,
                      () => setState(() => _searchOpen = !_searchOpen),
                      tip: 'Search'),
                  barBtn(Icons.tune_rounded,
                      () => showReaderSettings(c, _modeChanged),
                      tip: 'Reading settings'),
                ]),
              ),
            ),
          );

          final searchBar = AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: !_searchOpen
                ? const SizedBox(width: double.infinity)
                : Container(
                    color: pdfBgColor(bg),
                    child: Container(
                      color: fg.withOpacity(0.06),
                      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Expanded(
                                child: TextField(
                                  controller: _q,
                                  autofocus: true,
                                  textInputAction: TextInputAction.search,
                                  style: TextStyle(color: fg),
                                  cursorColor: fg,
                                  decoration: InputDecoration(
                                    hintText: 'Search in this PDF',
                                    hintStyle:
                                        TextStyle(color: fg.withOpacity(0.5)),
                                    border: InputBorder.none,
                                    isDense: true,
                                  ),
                                  onSubmitted: _search,
                                ),
                              ),
                              if (searcher?.isSearching ?? false)
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 8),
                                  child: SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2)),
                                )
                              else if (_q.text.trim().isNotEmpty)
                                Text(
                                    matches == 0
                                        ? 'No matches'
                                        : '${(cur ?? 0) + 1} / $matches',
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: fg.withOpacity(0.8))),
                              barBtn(Icons.keyboard_arrow_up_rounded,
                                  matches > 0 ? searcher?.goToPrevMatch : null,
                                  tip: 'Previous match'),
                              barBtn(Icons.keyboard_arrow_down_rounded,
                                  matches > 0 ? searcher?.goToNextMatch : null,
                                  tip: 'Next match'),
                              barBtn(Icons.close_rounded, () {
                                _q.clear();
                                searcher?.resetTextSearch();
                                setState(() => _searchOpen = false);
                              }, tip: 'Close search'),
                            ]),
                            if (!_hasText)
                              Padding(
                                padding:
                                    const EdgeInsets.only(bottom: 4, right: 8),
                                child: Text(
                                  'This PDF looks scanned, so it has no searchable text. Text search needs a text layer (OCR is not included).',
                                  style: TextStyle(
                                      fontSize: 12, color: fg.withOpacity(0.7)),
                                ),
                              ),
                          ]),
                    ),
                  ),
          );

          final bottom = Container(
            color: pdfBgColor(bg),
            child: SafeArea(
              top: false,
              child: Container(
                height: 52,
                color: fg.withOpacity(0.06),
                child:
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  barBtn(Icons.chevron_left_rounded,
                      _page > 1 ? () => _go(_page - 1) : null,
                      tip: 'Previous page'),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _gotoDialog,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 10),
                      child: Text(_pages == 0 ? '– / –' : '$_page / $_pages',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: fg)),
                    ),
                  ),
                  barBtn(Icons.chevron_right_rounded,
                      _page < _pages ? () => _go(_page + 1) : null,
                      tip: 'Next page'),
                ]),
              ),
            ),
          );

          return Scaffold(
            backgroundColor: pdfBgColor(bg),
            body: Column(children: [
              top,
              searchBar,
              Expanded(
                child: Stack(children: [
                  Positioned.fill(
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: _pointerDown,
                      onPointerUp: _pointerUp,
                      onPointerCancel: _pointerCancel,
                      child: ColorFiltered(
                        colorFilter: pdfFilter(bg),
                        child: PdfViewer(
                          _pdfDocumentRef(widget.doc,
                              passwordProvider: _askPassword),
                          key: ValueKey('pdf_${widget.doc.id}_$_viewerGen'),
                          controller: _ctrl,
                          params: PdfViewerParams(
                            backgroundColor: Colors.white,
                            layoutPages:
                                store.pdfHoriz ? horizontalPdfLayout : null,
                            pagePaintCallbacks: searcher == null
                                ? const []
                                : [searcher.pageTextMatchPaintCallback],
                            calculateInitialPageNumber: (doc, ctrl) {
                              final n = widget.doc.lastPage;
                              return (n >= 1 && n <= doc.pages.length) ? n : 1;
                            },
                            onDocumentChanged: _onDocumentChanged,
                            onDocumentLoadFinished: _onDocumentLoadFinished,
                            onViewerReady: _onReady,
                            onPageChanged: _onPage,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (dim > 0)
                    Positioned.fill(
                      child: IgnorePointer(
                          child:
                              ColoredBox(color: Colors.black.withOpacity(dim))),
                    ),
                ]),
              ),
              bottom,
            ]),
          );
        },
      ),
    );
  }
}

Future<void> showReaderSettings(BuildContext context, VoidCallback onChanged) {
  const panelBackground = Color(0xF21D1A30);
  const panelTop = Color(0xF226203D);
  const panelBorder = Color(0x35FFFFFF);
  const primaryText = Color(0xFFF7F5FF);
  const secondaryText = Color(0xFFB9B1D0);
  const violet = Color(0xFF9B75FF);
  const violetSoft = Color(0xFF7654D6);

  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (ctx) {
      // The reader's selected page background is deliberately not consulted here.
      // This modal owns a stable dark palette regardless of White/Sepia/Blue/Black.
      final modalTheme = Theme.of(ctx).copyWith(
        brightness: Brightness.dark,
        colorScheme: const ColorScheme.dark(
          primary: violet,
          secondary: violetSoft,
          surface: panelBackground,
          onSurface: primaryText,
        ),
        scaffoldBackgroundColor: panelBackground,
        canvasColor: panelBackground,
        iconTheme: const IconThemeData(color: violet, size: 22),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? Colors.white
                  : secondaryText),
          trackColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? violet.withOpacity(0.78)
                  : Colors.white.withOpacity(0.20)),
          trackOutlineColor:
              WidgetStateProperty.all(Colors.white.withOpacity(0.16)),
        ),
        sliderTheme: const SliderThemeData(
          activeTrackColor: violet,
          inactiveTrackColor: Color(0xFF514A67),
          thumbColor: Color(0xFFF7F5FF),
          overlayColor: Color(0x339B75FF),
          valueIndicatorColor: violetSoft,
        ),
      );

      return Theme(
        data: modalTheme,
        child: ListenableBuilder(
          listenable: store,
          builder: (c, _) {
            Widget settingRow(
                IconData icon, String title, bool value, VoidCallback toggle) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 30,
                      height: 42,
                      child: Icon(icon, color: violet, size: 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: primaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      value: value,
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      onChanged: (_) {
                        toggle();
                        onChanged();
                      },
                    ),
                  ],
                ),
              );
            }

            Widget swatch(String key, String label) {
              final selected = store.pdfBg == key;
              return Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: '$label reading background',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (store.pdfBg != key) {
                        store.pdfBg = key;
                        store.savePdfPrefs();
                        onChanged();
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Column(
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: pdfBgColor(key),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected
                                    ? violet
                                    : Colors.white.withOpacity(0.34),
                                width: selected ? 3 : 1,
                              ),
                              boxShadow: selected
                                  ? [
                                      BoxShadow(
                                        color: violet.withOpacity(0.30),
                                        blurRadius: 9,
                                        spreadRadius: 1,
                                      ),
                                    ]
                                  : null,
                            ),
                            child: selected
                                ? const Center(
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: violet,
                                        shape: BoxShape.circle,
                                      ),
                                      child: SizedBox(width: 9, height: 9),
                                    ),
                                  )
                                : null,
                          ),
                          const SizedBox(height: 7),
                          Text(
                            label,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  selected ? FontWeight.w800 : FontWeight.w500,
                              color: selected ? primaryText : secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }

            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(c).height * 0.88,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(30),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [panelTop, panelBackground],
                          ),
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(color: panelBorder, width: 1),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.24),
                              blurRadius: 24,
                              offset: const Offset(0, 10),
                            ),
                          ],
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Reading settings',
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w800,
                                  color: primaryText,
                                ),
                              ),
                              const SizedBox(height: 18),
                              const Text(
                                'Background',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: secondaryText,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  swatch('white', 'White'),
                                  swatch('sepia', 'Sepia'),
                                  swatch('blue', 'Light blue'),
                                  swatch('black', 'Black'),
                                ],
                              ),
                              const SizedBox(height: 15),
                              Divider(
                                  color: Colors.white.withOpacity(0.12),
                                  height: 1),
                              const SizedBox(height: 14),
                              Row(
                                children: const [
                                  Icon(Icons.brightness_6_rounded,
                                      color: violet, size: 22),
                                  SizedBox(width: 12),
                                  Text(
                                    'Brightness',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: primaryText,
                                    ),
                                  ),
                                ],
                              ),
                              Slider(
                                value:
                                    store.pdfBright.clamp(0.25, 1.0).toDouble(),
                                min: 0.25,
                                max: 1.0,
                                onChanged: (value) {
                                  store.pdfBright = value;
                                  store.savePdfPrefs();
                                },
                              ),
                              const SizedBox(height: 5),
                              Divider(
                                  color: Colors.white.withOpacity(0.12),
                                  height: 1),
                              const SizedBox(height: 7),
                              settingRow(
                                Icons.screen_lock_portrait_rounded,
                                'Keep screen on',
                                store.pdfKeepOn,
                                () {
                                  store.pdfKeepOn = !store.pdfKeepOn;
                                  store.savePdfPrefs();
                                },
                              ),
                              Divider(
                                  color: Colors.white.withOpacity(0.10),
                                  height: 1),
                              settingRow(
                                Icons.swap_horiz_rounded,
                                'Horizontal reading',
                                store.pdfHoriz,
                                () {
                                  store.pdfHoriz = !store.pdfHoriz;
                                  store.savePdfPrefs();
                                },
                              ),
                              Divider(
                                  color: Colors.white.withOpacity(0.10),
                                  height: 1),
                              settingRow(
                                Icons.auto_stories_rounded,
                                'Page by page',
                                store.pdfPaged,
                                () {
                                  store.pdfPaged = !store.pdfPaged;
                                  store.savePdfPrefs();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}
