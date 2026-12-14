import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';
import 'records_models.dart';
import 'services/cloud_sync_service.dart';
import 'services/auth_service.dart';
import 'firebase_config_flag.dart';

class AppState extends ChangeNotifier {
  static const _remindersKey = 'reminders';
  static const _seatsKey = 'seats';
  static const _diaryKey = 'diary';
  static const _timePeriodsKey = 'timePeriods';
  static const _teacherNoticeKey = 'teacherNotice';
  static const _punishmentsKey = 'punishments';
  static const _materialFoldersKey = 'materialFolders';
  static const _chromeProfilesKey = 'chromeProfiles';
  static const _policyTextKey = 'policyText';
  static const _materialOpenDelayKey = 'materialOpenDelay';
  static const _rewardsKey = 'rewards';
  static const _autoNoticesKey = 'autoNotices';
  static const _dismissedAutoNoticesKey = 'dismissedAutoNotices';
  static const _lessonRatingsKey = 'lessonRatings';
  static const _dismissedNoticeKey = 'dismissedNoticeId';
  static const _notifSeenKey = 'notifSeenAt';
  static const _diaryTextScaleKey = 'diaryTextScale';
  static const _scheduleKey = 'schedule';
  static const _darkModeKey = 'darkMode';
  static const _testNowKey = 'testNow';
  static const _attendanceKey = 'attendance';
  static const _studentRecordsKey = 'studentRecords';
  static const _cleanlinessKey = 'cleanliness';
  static const _photosKey = 'classPhotos';
  static const _lateThresholdKey = 'lateThreshold';
  static const _weeklySelectionsKey = 'weeklySelections';
  static const _classIdKey = 'classId';
  static const _deviceRoleKey = 'deviceRole';
  static const _bigScreenExitPinVerifierKey = 'bigScreenExitPinVerifier';
  static const _officerPinVerifierKey = 'officerPinVerifier';

  final CloudSyncService cloud = CloudSyncService();
  String classId = '';
  bool cloudSyncEnabled = false;
  String deviceRole = '';
  String bigScreenExitPinVerifier = '';
  /// 管理者 PIN 碼（進入大屏蓋章頁要輸入）
  String officerPinVerifier = '';
  StreamSubscription<Map<String, dynamic>?>? _publicCloudSubscription;
  StreamSubscription<Map<String, dynamic>?>? _teacherCloudSubscription;
  StreamSubscription<List<Map<String, dynamic>>>? _registrationSubscription;
  String _watchedPublicClassId = '';
  String _watchedTeacherClassId = '';
  String? cloudSyncError;
  DateTime? lastCloudSyncAt;

  String _normalizeClassId(String value) {
    final trimmed = value.trim();
    return trimmed;
  }

  void setCloudSyncError(String? error) {
    cloudSyncError = error;
    notifyListeners();
  }

  int? get officerPinLength {
    final parts = officerPinVerifier.split(':');
    return parts.length == 3 ? int.tryParse(parts[0]) : null;
  }

  Future<void> setOfficerPin(String pin) async {
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      throw const FormatException('PIN 碼必須是 4 至 8 位數字');
    }
    final salt = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final digest = sha256.convert([...salt, ...utf8.encode(pin)]).toString();
    officerPinVerifier = '${pin.length}:${base64UrlEncode(salt)}:$digest';
    await _save();
    notifyListeners();
  }

  bool verifyOfficerPin(String pin) => _verifyPin(officerPinVerifier, pin);

  bool _verifyPin(String verifier, String pin) {
    final parts = verifier.split(':');
    if (parts.length != 3 || int.tryParse(parts[0]) != pin.length) return false;
    try {
      final salt = base64Url.decode(parts[1]);
      final expected = parts[2];
      final actual = sha256.convert([...salt, ...utf8.encode(pin)]).toString();
      if (actual.length != expected.length) return false;
      var difference = 0;
      for (var i = 0; i < actual.length; i++) {
        difference |= actual.codeUnitAt(i) ^ expected.codeUnitAt(i);
      }
      return difference == 0;
    } on FormatException {
      return false;
    }
  }

  int? get bigScreenExitPinLength {
    final parts = bigScreenExitPinVerifier.split(':');
    return parts.length == 3 ? int.tryParse(parts[0]) : null;
  }

  Future<void> setBigScreenExitPin(String pin) async {
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      throw const FormatException('PIN 碼必須是 4 至 8 位數字');
    }
    final salt = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final saltText = base64UrlEncode(salt);
    final digest = sha256.convert([...salt, ...utf8.encode(pin)]).toString();
    bigScreenExitPinVerifier = '${pin.length}:$saltText:$digest';
    await _save();
    notifyListeners();
  }

  bool verifyBigScreenExitPin(String pin) {
    final parts = bigScreenExitPinVerifier.split(':');
    if (parts.length != 3 || int.tryParse(parts[0]) != pin.length) return false;
    try {
      final salt = base64Url.decode(parts[1]);
      final expected = parts[2];
      final actual = sha256.convert([...salt, ...utf8.encode(pin)]).toString();
      if (actual.length != expected.length) return false;
      var difference = 0;
      for (var i = 0; i < actual.length; i++) {
        difference |= actual.codeUnitAt(i) ^ expected.codeUnitAt(i);
      }
      return difference == 0;
    } on FormatException {
      return false;
    }
  }

  List<ReminderData> reminders = [];
  List<SeatData> seats = [];
  List<String> diary = [];
  List<String> schedule = [];
  List<ScheduleEntry> scheduleEntries = [];
  List<DiaryEntry> diaryEntries = [];
  List<TimePeriod> timePeriods = [];
  /// 教師即時通知（null = 目前沒有通知）
  TeacherNotice? teacherNotice;
  /// 懲罰抽籤的籤（教師後台管理）
  List<String> punishments = [];
  /// 教材資料夾（下課後自動打開下一節的教材）
  List<MaterialFolder> materialFolders = MaterialFolder.defaults();
  /// 下課後幾分鐘自動打開下一節的教材
  int materialOpenDelay = 5;
  /// Chrome 使用者清單（教師後台設定）
  List<ChromeProfile> chromeProfiles = [];
  /// 蓋章政策全文（空白 = 用內建的修正版）。格式：第一行標題；「一、」開頭是段落標題；其他每行一條
  String policyText = '';
  /// 兌換獎勵的項目（教師後台管理）
  List<RewardItem> rewards = [];
  /// 自動大屏通知（教師後台設定：指定時間或指定課程自動跳出）
  List<AutoNotice> autoNotices = [];
  /// 這台大屏已經關掉的自動通知（每次出現一個 key，只存在本機）
  List<String> dismissedAutoNotices = [];
  /// 教師評分紀錄（每節課 1～5 顆星）：{id, date, lesson, subject, stars, at}
  List<Map<String, dynamic>> lessonRatings = [];
  /// 這台大屏已經關掉的通知 id（只存在本機，不同步）
  String dismissedNoticeId = '';
  /// 這台裝置最後一次看通知的時間（只存在本機）
  int notifSeenAt = 0;
  /// 聯絡簿文字大小（1.0 = 一頁 6 行；越大字越大、一頁行數越少）。只存在這台裝置
  double diaryTextScale = 1.0;
  bool darkMode = false;
  DateTime? testNow;
  List<AttendanceRecord> attendanceRecords = [];
  List<StudentRecord> studentRecords = [];
  List<CleanlinessRecord> cleanlinessRecords = [];
  List<ClassPhoto> classPhotos = [];
  List<WeeklySelection> weeklySelections = [];
  String lateThreshold = '07:30';
  /// 729 v2：測試時間不再定住——從設定的時刻開始照常往前走；設定後 1 小時自動關閉。
  /// testNow 是「測試開始的假時刻」（會同步）；這台裝置第一次看到這個值的真實時間記在 _testSeenAt。
  static const testTimeLimit = Duration(hours: 1);
  String? _testSeenValue;
  DateTime? _testSeenAt;
  bool _testExpiring = false;

  DateTime _testStartedAt(DateTime t) {
    final key = t.toIso8601String();
    if (_testSeenValue != key || _testSeenAt == null) {
      _testSeenValue = key;
      _testSeenAt = DateTime.now();
    }
    return _testSeenAt!;
  }

  /// 測試時間現在有沒有在用（給大屏角落的「測試時間中」標示）
  bool get testTimeActive {
    final t = testNow;
    return t != null && DateTime.now().difference(_testStartedAt(t)) <= testTimeLimit;
  }

  DateTime get reminderNow {
    final t = testNow;
    if (t == null) return DateTime.now();
    final elapsed = DateTime.now().difference(_testStartedAt(t));
    if (elapsed > testTimeLimit) {
      _expireTestNow();
      return DateTime.now();
    }
    return t.add(elapsed);
  }

  /// 超過 1 小時：自動恢復系統時間（教師後台會順便同步給大屏）
  void _expireTestNow() {
    if (_testExpiring) return;
    _testExpiring = true;
    scheduleMicrotask(() async {
      try {
        if (testNow != null) await setTestNow(null);
      } finally {
        _testExpiring = false;
      }
    });
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('teacherPassword');
    await prefs.remove('teacherSignedIn');
    cloudSyncEnabled = kFirebaseConfigured && firebaseRuntimeReady;
    final reminderRaw = prefs.getString(_remindersKey);
    final seatRaw = prefs.getString(_seatsKey);
    final diaryRaw = prefs.getString(_diaryKey);
    final noticeRaw = prefs.getString(_teacherNoticeKey);
    if (noticeRaw != null) {
      try {
        teacherNotice = TeacherNotice.tryParse(jsonDecode(noticeRaw));
      } catch (_) {}
    }
    dismissedNoticeId = prefs.getString(_dismissedNoticeKey) ?? '';
    notifSeenAt = prefs.getInt(_notifSeenKey) ?? 0;
    diaryTextScale = prefs.getDouble(_diaryTextScaleKey) ?? 1.0;
    try {
      final mf = prefs.getString(_materialFoldersKey);
      if (mf != null) {
        materialFolders = (jsonDecode(mf) as List)
            .whereType<Map>()
            .map((e) => MaterialFolder.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      materialOpenDelay = prefs.getInt(_materialOpenDelayKey) ?? 5;
      policyText = prefs.getString(_policyTextKey) ?? '';
      final cp = prefs.getString(_chromeProfilesKey);
      if (cp != null) {
        chromeProfiles = (jsonDecode(cp) as List)
            .whereType<Map>()
            .map((e) => ChromeProfile.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      _addMaterialKeyword('英語', '世界節慶萬花筒');
      _addMaterialKeyword('地理', '全球與鄉土');
      _addMaterialKeyword('美術', '視覺藝術');
      final p = prefs.getString(_punishmentsKey);
      if (p != null) punishments = (jsonDecode(p) as List).map((e) => e.toString()).toList();
      final lr = prefs.getString(_lessonRatingsKey);
      if (lr != null) {
        lessonRatings = (jsonDecode(lr) as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
      final r = prefs.getString(_rewardsKey);
      if (r != null) {
        rewards = (jsonDecode(r) as List)
            .whereType<Map>()
            .map((e) => RewardItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      final an = prefs.getString(_autoNoticesKey);
      if (an != null) {
        autoNotices = (jsonDecode(an) as List)
            .whereType<Map>()
            .map((e) => AutoNotice.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
      dismissedAutoNotices = prefs.getStringList(_dismissedAutoNoticesKey) ?? [];
    } catch (_) {}
    final timePeriodsRaw = prefs.getString(_timePeriodsKey);
    if (timePeriodsRaw != null) {
      try {
        timePeriods = (jsonDecode(timePeriodsRaw) as List)
            .whereType<Map>()
            .map((e) => TimePeriod.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } catch (_) {}
    }
    final scheduleRaw = prefs.getString(_scheduleKey);
    final attendanceRaw = prefs.getString(_attendanceKey);
    final studentRecordsRaw = prefs.getString(_studentRecordsKey);
    final cleanlinessRaw = prefs.getString(_cleanlinessKey);
    final photosRaw = prefs.getString(_photosKey);
    final weeklySelectionsRaw = prefs.getString(_weeklySelectionsKey);
    classId = _normalizeClassId(prefs.getString(_classIdKey) ?? '');
    deviceRole = prefs.getString(_deviceRoleKey) ?? '';
    bigScreenExitPinVerifier = prefs.getString(_bigScreenExitPinVerifierKey) ?? '';
    officerPinVerifier = prefs.getString(_officerPinVerifierKey) ?? '';
    lateThreshold = prefs.getString(_lateThresholdKey) ?? '07:30';
    darkMode = prefs.getBool(_darkModeKey) ?? false;
    _loadSyncBases(prefs);
    final testNowRaw = prefs.getString(_testNowKey);
    // 729 v2：重開軟體就關掉測試時間（忘記關也不會一直卡著）；教師後台會在下次同步時通知大屏
    testNow = null;
    if (testNowRaw != null) {
      await prefs.remove(_testNowKey);
      if (deviceRole == 'teacher') unawaited(_save());
    }

    if (reminderRaw != null) {
      reminders = (jsonDecode(reminderRaw) as List)
          .whereType<Map>()
          .map((e) => ReminderData.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } else {
      reminders = [];
    }

    if (seatRaw != null) {
      seats = (jsonDecode(seatRaw) as List)
          .whereType<Map>()
          .map((e) => SeatData.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (seats.length >= 30 && seats.every((seat) => seat.row == 0)) {
        for (var i = 0; i < seats.length; i++) {
          seats[i].row = i ~/ 5;
          seats[i].slot = i % 5;
          seats[i].number = '${seats[i].row + 1}-${i % 5 + 1}';
        }
      }
      for (final row in seats.map((seat) => seat.row).toSet()) {
        var nextSlot = 0;
        for (final seat in seats.where((seat) => seat.row == row)) {
          if (seat.slot < 0) seat.slot = nextSlot;
          nextSlot = seat.slot + 1;
        }
      }
    } else {
      seats = [
        for (var row = 0; row < 6; row++)
          for (var position = 0; position < 5; position++)
            SeatData(number: '${row + 1}-${position + 1}', name: '', row: row, slot: position),
      ];
    }

    if (diaryRaw != null) {
      final raw = jsonDecode(diaryRaw) as List;
      if (raw.every((item) => item is Map)) {
        diaryEntries = raw.whereType<Map>().map((e) => DiaryEntry.fromJson(Map<String, dynamic>.from(e))).toList();
      } else {
        diaryEntries = raw.whereType<String>().map((e) => DiaryEntry(date: _today(), tag: '一般', content: e)).toList();
      }
    }
    if (attendanceRaw != null) {
      final raw = jsonDecode(attendanceRaw) as List;
      attendanceRecords =
          raw.whereType<Map>().map((e) => AttendanceRecord.fromJson(Map<String, dynamic>.from(e))).toList();
    }
    if (studentRecordsRaw != null) {
      final raw = jsonDecode(studentRecordsRaw) as List;
      studentRecords = raw.whereType<Map>().map((e) => StudentRecord.fromJson(Map<String, dynamic>.from(e))).toList();
    }
    if (cleanlinessRaw != null) {
      final raw = jsonDecode(cleanlinessRaw) as List;
      cleanlinessRecords =
          raw.whereType<Map>().map((e) => CleanlinessRecord.fromJson(Map<String, dynamic>.from(e))).toList();
    }
    if (photosRaw != null) {
      final raw = jsonDecode(photosRaw) as List;
      classPhotos = raw.whereType<Map>().map((e) => ClassPhoto.fromJson(Map<String, dynamic>.from(e))).toList();
    }
    if (weeklySelectionsRaw != null) {
      final raw = jsonDecode(weeklySelectionsRaw) as List;
      weeklySelections =
          raw.whereType<Map>().map((e) => WeeklySelection.fromJson(Map<String, dynamic>.from(e))).toList();
    }

    if (scheduleRaw != null) {
      final raw = jsonDecode(scheduleRaw) as List;
      if (raw.every((item) => item is Map)) {
        scheduleEntries =
            raw.whereType<Map>().map((e) => ScheduleEntry.fromJson(Map<String, dynamic>.from(e))).toList();
      } else {
        final legacySchedule = raw.whereType<String>().toList();
        scheduleEntries = legacySchedule
            .asMap()
            .entries
            .map((entry) => ScheduleEntry(
                  weekday: entry.key % 5,
                  lesson: entry.key ~/ 5,
                  subject: entry.value,
                ))
            .toList();
      }
    }

    _syncPublicCloudListener();
    _syncTeacherCloudListener();
    _syncRegistrationListener();
    notifyListeners();
    // 上次關掉前還沒推上雲端的修改，開啟後補推（只推有變的欄位）
    if (cloudSyncEnabled && classId.isNotEmpty && (_pubBase != null || _privBase != null)) {
      unawaited(_save());
    }
  }

  void _syncPublicCloudListener() {
    final id = classId.trim();
    // 大屏：套用全部公開資料。教師後台：只拿章數（大屏蓋章只寫在公開資料裡，教師後台以前收不到）
    final shouldWatch = cloudSyncEnabled && id.isNotEmpty && (deviceRole == 'bigscreen' || deviceRole == 'teacher');
    if (!shouldWatch) {
      _publicCloudSubscription?.cancel();
      _publicCloudSubscription = null;
      _watchedPublicClassId = '';
      return;
    }
    if (_watchedPublicClassId == id && _publicCloudSubscription != null) return;
    _publicCloudSubscription?.cancel();
    _watchedPublicClassId = id;
    cloudSyncError = null;
    _publicCloudSubscription = cloud.watchPublicState(id).listen(
      (data) {
        if (data == null) return;
        if (_hasUnsyncedChanges) {
          // 自己的修改還在同步：先記著，同步完再套用最新的這份（不會丟掉）
          _skippedPublicData = data;
          return;
        }
        cloudSyncError = null;
        lastCloudSyncAt = DateTime.now();
        if (deviceRole == 'teacher') {
          unawaited(_applyPublicForTeacher(data));
        } else {
          unawaited(applyPublicCloudData(data));
        }
      },
      onError: (Object error, StackTrace stack) {
        cloudSyncError = error.toString();
        notifyListeners();
      },
    );
  }

  void _syncTeacherCloudListener() {
    final id = classId.trim();
    final shouldWatch = cloudSyncEnabled && id.isNotEmpty && deviceRole == 'teacher';
    if (!shouldWatch) {
      _teacherCloudSubscription?.cancel();
      _teacherCloudSubscription = null;
      _watchedTeacherClassId = '';
      return;
    }
    if (_watchedTeacherClassId == id && _teacherCloudSubscription != null) return;
    _teacherCloudSubscription?.cancel();
    _watchedTeacherClassId = id;
    cloudSyncError = null;
    _teacherCloudSubscription = cloud.watchState(id).listen(
      (data) {
        if (data == null) return;
        if (_hasUnsyncedChanges) {
          _skippedTeacherData = data;
          return;
        }
        cloudSyncError = null;
        lastCloudSyncAt = DateTime.now();
        unawaited(_applyPrivateForTeacher(data));
      },
      onError: (Object error, StackTrace stack) {
        cloudSyncError = error.toString();
        notifyListeners();
      },
    );
  }

  void _syncRegistrationListener() {
    final shouldWatch = cloudSyncEnabled && deviceRole == 'teacher' && classId.trim().isNotEmpty;
    if (!shouldWatch) {
      _registrationSubscription?.cancel();
      _registrationSubscription = null;
      return;
    }
    _registrationSubscription?.cancel();
    _registrationSubscription = cloud.watchRegistrations(classId).listen((items) {
      var changed = false;
      for (final item in items) {
        final id = item['id'] as String? ?? '';
        // 被「全部刪除」清掉的紀錄：雲端還沒刪完前不要又收回來
        if (id.isEmpty || _clearedRecordIds.contains(id) || studentRecords.any((record) => record.id == id)) continue;
        studentRecords.insert(0, StudentRecord.fromJson(item));
        changed = true;
      }
      if (changed) {
        // 大屏送來的登記／蓋章紀錄也存進教師的雲端資料
        unawaited(_save());
      }
    });
    // 729 v2：順便封存送件匣（超過 30 天、已經收進紀錄的送件刪掉，送件匣才不會越來越大）
    final keepIds = {for (final record in studentRecords) record.id};
    final archiveClassId = classId;
    unawaited(() async {
      try {
        await cloud.archiveOldRegistrations(archiveClassId, keepIds);
      } catch (error) {
        debugPrint('[AppState] archiveOldRegistrations failed: $error');
      }
    }());
  }

  @override
  void dispose() {
    _cloudRetryTimer?.cancel();
    _publicCloudSubscription?.cancel();
    _publicCloudSubscription = null;
    _teacherCloudSubscription?.cancel();
    _teacherCloudSubscription = null;
    _registrationSubscription?.cancel();
    _registrationSubscription = null;
    super.dispose();
  }

  // ── 先預覽再同步 ──
  // _save() 會先通知畫面更新，存檔和推上雲端改在背景做（0.2 秒內的多次修改會合併成一次），
  // 所以按下蓋章等按鈕時畫面馬上變，不用等網路。
  // 只推「這台裝置真的改過」的欄位（和上次同步的內容比對），不會用舊資料把別台的修改蓋掉。
  Timer? _saveTimer;
  bool _localDirty = false;
  bool _cloudDirty = false;
  Future<void>? _saveRun;
  Map<String, dynamic>? _skippedPublicData;
  Map<String, dynamic>? _skippedTeacherData;

  /// 還有修改沒存完／沒推上雲端：這段時間不要被雲端的舊資料蓋回去
  bool get _hasUnsyncedChanges => _localDirty || _saveRun != null || (_saveTimer?.isActive ?? false);

  Future<void> _save({bool syncCloud = true}) {
    _localDirty = true;
    if (syncCloud) _cloudDirty = true;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 200), () => unawaited(flushSave()));
    return Future<void>.value();
  }

  /// 立刻把還沒存的修改存完（關閉 App、更新前可以呼叫）
  Future<void> flushSave() {
    _saveTimer?.cancel();
    return _saveRun ??= _runSaveLoop().whenComplete(() {
      _saveRun = null;
      _replaySkippedCloudData();
    });
  }

  /// 同步期間收到但先跳過的雲端資料，同步完後再套用（裡面已包含自己剛推上去的修改）
  void _replaySkippedCloudData() {
    if (_hasUnsyncedChanges) return;
    final pub = _skippedPublicData;
    final teacher = _skippedTeacherData;
    _skippedPublicData = null;
    _skippedTeacherData = null;
    unawaited(() async {
      if (teacher != null && deviceRole == 'teacher') {
        await _applyPrivateForTeacher(teacher);
      }
      if (pub != null) {
        if (deviceRole == 'teacher') {
          await _applyPublicForTeacher(pub);
        } else if (deviceRole == 'bigscreen') {
          await applyPublicCloudData(pub);
        }
      }
    }());
  }

  Future<void> _runSaveLoop() async {
    while (_localDirty) {
      _localDirty = false;
      final pushCloud = _cloudDirty;
      _cloudDirty = false;
      try {
        await _writeLocalAndCloud(syncCloud: pushCloud);
      } catch (error) {
        cloudSyncError = error.toString();
        notifyListeners();
      }
    }
  }

  Future<void> _writeLocalAndCloud({required bool syncCloud}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_remindersKey, jsonEncode(reminders.map((e) => e.toJson()).toList()));
    await prefs.setString(_seatsKey, jsonEncode(seats.map((e) => e.toJson()).toList()));
    await prefs.setString(_diaryKey, jsonEncode(diary));
    await prefs.setString(_scheduleKey, jsonEncode(schedule));
    await prefs.setString(_diaryKey, jsonEncode(diaryEntries.map((e) => e.toJson()).toList()));
    await prefs.setString(_timePeriodsKey, jsonEncode(timePeriods.map((e) => e.toJson()).toList()));
    await prefs.setString(_teacherNoticeKey, jsonEncode(teacherNotice?.toJson()));
    await prefs.setString(_dismissedNoticeKey, dismissedNoticeId);
    await prefs.setString(_punishmentsKey, jsonEncode(punishments));
    await prefs.setString(_materialFoldersKey, jsonEncode(materialFolders.map((e) => e.toJson()).toList()));
    await prefs.setInt(_materialOpenDelayKey, materialOpenDelay);
    await prefs.setString(_chromeProfilesKey, jsonEncode(chromeProfiles.map((e) => e.toJson()).toList()));
    await prefs.setString(_policyTextKey, policyText);
    await prefs.setString(_rewardsKey, jsonEncode(rewards.map((e) => e.toJson()).toList()));
    await prefs.setString(_autoNoticesKey, jsonEncode(autoNotices.map((e) => e.toJson()).toList()));
    await prefs.setString(_lessonRatingsKey, jsonEncode(lessonRatings));
    await prefs.setString(_scheduleKey, jsonEncode(scheduleEntries.map((e) => e.toJson()).toList()));
    await prefs.setString(_attendanceKey, jsonEncode(attendanceRecords.map((e) => e.toJson()).toList()));
    await prefs.setString(_studentRecordsKey, jsonEncode(studentRecords.map((e) => e.toJson()).toList()));
    await prefs.setString(_cleanlinessKey, jsonEncode(cleanlinessRecords.map((e) => e.toJson()).toList()));
    await prefs.setString(_photosKey, jsonEncode(classPhotos.map((e) => e.toJson()).toList()));
    await prefs.setString(_weeklySelectionsKey, jsonEncode(weeklySelections.map((e) => e.toJson()).toList()));
    await prefs.setString(_bigScreenExitPinVerifierKey, bigScreenExitPinVerifier);
    await prefs.setString(_officerPinVerifierKey, officerPinVerifier);
    await prefs.setBool(_darkModeKey, darkMode);
    await prefs.setString(_lateThresholdKey, lateThreshold);
    if (testNow == null) {
      await prefs.remove(_testNowKey);
    } else {
      await prefs.setString(_testNowKey, testNow!.toIso8601String());
    }
    if (syncCloud && cloudSyncEnabled && classId.isNotEmpty) {
      if (deviceRole == 'teacher') {
        await _pushTeacherSnapshot();
      } else if (deviceRole == 'bigscreen') {
        await _pushBigScreenSnapshot();
      }
    }
  }

  Future<void> _ensureCloudSession(String who) async {
    final authError = await AuthService().ensureFirebaseSession();
    if (authError != null) throw Exception('$who雲端登入失敗：$authError');
    final normalizedId = _normalizeClassId(classId);
    if (normalizedId != classId) {
      classId = normalizedId;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_classIdKey, classId);
    }
  }

  /// 教師後台：只推自己改過的欄位。私有資料和上次同步的私有內容比；公開資料和上次看到的公開內容比。
  Future<void> _pushTeacherSnapshot() async {
    try {
      await _ensureCloudSession('教師');
      final raw = exportData();
      final privH = _privateHashesOf(raw);
      final privBase = _privBase;
      final privChangedKeys = <String>{
        for (final k in privH.keys)
          if (privBase == null || privBase[k] != privH[k]) k,
      };
      final pubRaw = _localPublicRaw(raw);
      final pubH = _publicHashesOf(pubRaw);
      final pubBase = _pubBase;
      final pubChanged = <String>[];
      for (final k in pubH.keys) {
        bool changed;
        if (k.startsWith(_attendancePrefix)) {
          // 今日簽到：大屏也會寫，教師只有自己改過簽到紀錄才推
          changed = privBase == null || privChangedKeys.contains('attendanceRecords');
        } else if (pubBase != null) {
          changed = pubBase[k] != pubH[k];
        } else if (privBase != null) {
          final privKey = k == 'seats' ? 'seatLayout' : k;
          changed = !privH.containsKey(privKey) || privChangedKeys.contains(privKey);
        } else {
          changed = true;
        }
        if (changed) pubChanged.add(k);
      }
      final pubPayload = _publicPayload(pubRaw, pubChanged, skipEmptyPins: pubBase == null);
      final privPayload = <String, dynamic>{
        for (final f in _privateFields)
          if (privChangedKeys.contains(f)) f: raw[f],
      };
      await Future.wait([
        if (pubPayload.isNotEmpty) cloud.pushPublicFields(classId, pubPayload),
        if (privPayload.isNotEmpty) cloud.pushPrivateFields(classId, privPayload),
      ]).timeout(_cloudPushTimeout);
      if (privBase == null) {
        _privBase = Map<String, String>.from(privH);
      } else {
        for (final k in privChangedKeys) {
          final v = privH[k];
          if (v == null) {
            privBase.remove(k);
          } else {
            privBase[k] = v;
          }
        }
      }
      if (pubBase != null) {
        for (final k in pubChanged) {
          pubBase[k] = pubH[k]!;
        }
      } else if (pubChanged.length == pubH.length) {
        _pubBase = Map<String, String>.from(pubH);
      }
      if (pubPayload.isNotEmpty || privPayload.isNotEmpty || privBase == null) {
        await _persistSyncBases();
      }
      cloudSyncError = null;
      lastCloudSyncAt = DateTime.now();
      notifyListeners();
    } catch (error) {
      cloudSyncError = error.toString();
      _scheduleCloudRetry();
      notifyListeners();
    }
  }

  /// 大屏：只推自己改過的公開欄位（章數、國文分數、聯絡簿、簽到…），沒改的不會用舊資料蓋掉教師的修改
  Future<void> _pushBigScreenSnapshot() async {
    try {
      await _ensureCloudSession('大屏');
      final raw = exportData();
      final pubRaw = _localPublicRaw(raw);
      final pubH = _publicHashesOf(pubRaw);
      final pubBase = _pubBase;
      final changed = <String>[
        for (final k in pubH.keys)
          // 測試時間由教師後台控制，大屏不上傳
          if (k != 'testNow' &&
              (pubBase == null ||
                  (pubBase[k] ?? (k.startsWith(_attendancePrefix) ? _emptyListHash : null)) != pubH[k]))
            k,
      ];
      final attendanceChanged = changed.any((k) => k.startsWith(_attendancePrefix));
      final payload = _publicPayload(
        pubRaw,
        [for (final k in changed) if (!k.startsWith(_attendancePrefix)) k],
        skipEmptyPins: true,
      );
      await Future.wait([
        if (payload.isNotEmpty) cloud.pushPublicFields(classId, payload),
        // 簽到另外合併進教師的完整紀錄
        if (attendanceChanged) cloud.pushAttendanceToday(classId, raw),
      ]).timeout(_cloudPushTimeout);
      if (pubBase == null) {
        _pubBase = Map<String, String>.from(pubH)..remove('testNow');
      } else {
        for (final k in changed) {
          pubBase[k] = pubH[k]!;
        }
      }
      if (changed.isNotEmpty) await _persistSyncBases();
      cloudSyncError = null;
      lastCloudSyncAt = DateTime.now();
      notifyListeners();
    } catch (error) {
      cloudSyncError = error.toString();
      _scheduleCloudRetry();
      notifyListeners();
    }
  }

  /// 推送失敗（沒網路、逾時）：5 秒後再試一次，直到成功為止
  static const _cloudPushTimeout = Duration(seconds: 15);
  Timer? _cloudRetryTimer;

  void _scheduleCloudRetry() {
    _cloudRetryTimer?.cancel();
    _cloudRetryTimer = Timer(const Duration(seconds: 5), () {
      if (cloudSyncEnabled && classId.isNotEmpty) unawaited(_save());
    });
  }

  /// 把要推的公開欄位組起來；章數放在 seatScores（只放有變的同學）
  Map<String, dynamic> _publicPayload(Map<String, dynamic> pubRaw, List<String> keys, {required bool skipEmptyPins}) {
    final payload = <String, dynamic>{};
    final scores = <String, dynamic>{};
    final allScores = pubRaw['seatScores'] as Map<String, dynamic>? ?? const {};
    for (final k in keys) {
      if (k.startsWith(_attendancePrefix)) {
        payload['attendanceToday'] = pubRaw['attendanceToday'];
        continue;
      }
      if (k.startsWith(_seatScorePrefix)) {
        final number = k.substring(_seatScorePrefix.length);
        if (allScores[number] != null) scores[number] = allScores[number];
        continue;
      }
      if (skipEmptyPins &&
          (k == 'bigScreenExitPinVerifier' || k == 'officerPinVerifier') &&
          ((pubRaw[k] as String?) ?? '').isEmpty) {
        continue;
      }
      payload[k] = pubRaw[k];
    }
    if (scores.isNotEmpty) payload['seatScores'] = scores;
    return payload;
  }

  Future<void> setClassId(String value) async {
    final next = _normalizeClassId(value);
    if (next != classId) _resetSyncBases();
    classId = next;
    cloudSyncEnabled = kFirebaseConfigured && firebaseRuntimeReady;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_classIdKey, classId);
    _syncPublicCloudListener();
    _syncTeacherCloudListener();
    _syncRegistrationListener();
    if (deviceRole == 'teacher' && cloudSyncEnabled && classId.isNotEmpty) {
      try {
        final remote = await cloud.fetchState(classId);
        if (remote != null) await _applyPrivateForTeacher(remote);
      } catch (error) {
        cloudSyncError = error.toString();
      }
    }
    notifyListeners();
  }

  Future<void> setDeviceRole(String value) async {
    if (value != deviceRole) _resetSyncBases();
    deviceRole = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_deviceRoleKey, value);
    _syncPublicCloudListener();
    _syncTeacherCloudListener();
    _syncRegistrationListener();
    notifyListeners();
  }

  Future<String?> pushToCloud() async {
    if (!cloudSyncEnabled) return 'Firebase 尚未初始化，無法同步';
    if (classId.trim().isEmpty) return '請先設定班級代碼';
    final authError = await AuthService().ensureFirebaseSession();
    if (authError != null) return '教師雲端登入失敗：$authError';
    try {
      final raw = exportData();
      await cloud.pushState(classId, raw);
      _privBase = _privateHashesOf(raw);
      _pubBase = _publicHashesOf(_localPublicRaw(raw));
      unawaited(_persistSyncBases());
      cloudSyncError = null;
      lastCloudSyncAt = DateTime.now();
      notifyListeners();
      return null;
    } catch (error) {
      cloudSyncError = error.toString();
      notifyListeners();
      return cloudSyncError;
    }
  }

  /// Pulls the latest cloud snapshot and overwrites local data (last-write-wins).
  /// 從雲端下載教師資料。
  /// overwriteLocal = true（「從雲端下載並覆蓋本機」按鈕）：整份以雲端為準。
  /// overwriteLocal = false（教師後台打開時）：只套用雲端真的變過的欄位；
  /// 這台還沒推上去的修改（例如換完座位馬上關軟體）保留下來並補推上去，不會被雲端的舊版本蓋掉。
  Future<String?> pullFromCloud({bool overwriteLocal = true}) async {
    if (classId.isEmpty) return '請先設定班級代碼';
    final authError = await AuthService().ensureFirebaseSession();
    if (authError != null) return '教師雲端登入失敗：$authError';
    final data = await cloud.fetchState(classId);
    if (data == null) return '雲端還沒有這個班級的資料';
    if (overwriteLocal || _privBase == null) {
      _privBase = null; // 整份以雲端為準
      await _applyPrivateForTeacher(data);
      return null;
    }
    await _applyPrivateForTeacher(data);
    // 上次沒推完的本機修改：現在補推（只推有變的欄位）
    await _save();
    return null;
  }

  /// 套用公開雲端資料給大屏，不會把公開資料再次上傳。
  Future<void> applyPublicCloudData(Map<String, dynamic> data) async {
    if (data['reminders'] is List ||
        data['seats'] is List ||
        data['seatScores'] is Map ||
        data['diaryEntries'] is List ||
        data['scheduleEntries'] is List ||
        data['timePeriods'] is List ||
        data.containsKey('teacherNotice') ||
        data['punishments'] is List ||
        data['materialFolders'] is List ||
        data['chromeProfiles'] is List ||
        data['policyText'] is String ||
        data['rewards'] is List ||
        data['autoNotices'] is List ||
        data['attendanceToday'] is List ||
        data['bigScreenExitPinVerifier'] is String ||
        data['officerPinVerifier'] is String ||
        data.containsKey('testNow')) {
      final publicData = <String, dynamic>{
        'reminders': data['reminders'] ?? reminders.map((e) => e.toJson()).toList(),
        'seats': _effectiveSeats(
          data['seats'] is List ? data['seats'] : seats.map((e) => e.toJson()).toList(),
          data['seatScores'],
        ).map((e) => e.toJson()).toList(),
        'diaryEntries': data['diaryEntries'] ?? diaryEntries.map((e) => e.toJson()).toList(),
        'scheduleEntries': data['scheduleEntries'] ?? scheduleEntries.map((e) => e.toJson()).toList(),
        'timePeriods': data['timePeriods'] ?? timePeriods.map((e) => e.toJson()).toList(),
        'teacherNotice': data.containsKey('teacherNotice') ? data['teacherNotice'] : teacherNotice?.toJson(),
        'punishments': data['punishments'] ?? punishments,
        'materialFolders': data['materialFolders'] ?? materialFolders.map((e) => e.toJson()).toList(),
        'materialOpenDelay': data['materialOpenDelay'] ?? materialOpenDelay,
        'chromeProfiles': data['chromeProfiles'] ?? chromeProfiles.map((e) => e.toJson()).toList(),
        'policyText': data['policyText'] ?? policyText,
        'rewards': data['rewards'] ?? rewards.map((e) => e.toJson()).toList(),
        'autoNotices': data['autoNotices'] ?? autoNotices.map((e) => e.toJson()).toList(),
        'attendanceRecords': data['attendanceToday'] ?? <dynamic>[],
        'studentRecords': <dynamic>[],
        'cleanlinessRecords': <dynamic>[],
        'classPhotos': <dynamic>[],
        'weeklySelections': <dynamic>[],
        'lateThreshold': data['lateThreshold'] ?? lateThreshold,
        'testNow': data['testNow'] is String ? data['testNow'] as String : null,
        'darkMode': darkMode,
        if (data['bigScreenExitPinVerifier'] is String) 'bigScreenExitPinVerifier': data['bigScreenExitPinVerifier'],
        if (data['officerPinVerifier'] is String) 'officerPinVerifier': data['officerPinVerifier'],
      };
      _applyPublicData(publicData);
      // 大屏：套用完雲端資料後，這份就是「上次同步的內容」，之後只推跟它不一樣的欄位
      _pubBase = _publicHashesOf(_localPublicRaw(exportData()));
      unawaited(_persistSyncBases());
      await _save(syncCloud: false);
    }
    notifyListeners();
  }

  void _applyPublicData(Map<String, dynamic> data) {
    reminders = ((data['reminders'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ReminderData.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    seats = ((data['seats'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => SeatData.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    diaryEntries = ((data['diaryEntries'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => DiaryEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    scheduleEntries = ((data['scheduleEntries'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ScheduleEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    if (data.containsKey('teacherNotice')) {
      teacherNotice = TeacherNotice.tryParse(data['teacherNotice']);
    }
    if (data['materialFolders'] is List) {
      materialFolders = (data['materialFolders'] as List)
          .whereType<Map>()
          .map((e) => MaterialFolder.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (data['materialOpenDelay'] is num) materialOpenDelay = (data['materialOpenDelay'] as num).toInt();
    if (data['chromeProfiles'] is List) {
      chromeProfiles = (data['chromeProfiles'] as List)
          .whereType<Map>()
          .map((e) => ChromeProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (data['policyText'] is String) policyText = data['policyText'] as String;
    if (data['punishments'] is List) {
      punishments = (data['punishments'] as List).map((e) => e.toString()).toList();
    }
    if (data['rewards'] is List) {
      rewards = (data['rewards'] as List)
          .whereType<Map>()
          .map((e) => RewardItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (data['autoNotices'] is List) {
      autoNotices = (data['autoNotices'] as List)
          .whereType<Map>()
          .map((e) => AutoNotice.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (data['timePeriods'] is List) {
      timePeriods = (data['timePeriods'] as List)
          .whereType<Map>()
          .map((e) => TimePeriod.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    lateThreshold = data['lateThreshold'] as String? ?? lateThreshold;
    if (data.containsKey('testNow')) {
      final value = data['testNow'];
      testNow = value is String ? DateTime.tryParse(value) : null;
    }
    cleanlinessRecords = ((data['cleanlinessRecords'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => CleanlinessRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    weeklySelections = ((data['weeklySelections'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => WeeklySelection.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    if (data['bigScreenExitPinVerifier'] is String) {
      bigScreenExitPinVerifier = data['bigScreenExitPinVerifier'] as String;
    }
    if (data['officerPinVerifier'] is String) {
      officerPinVerifier = data['officerPinVerifier'] as String;
    }
    final today = _dateKey(DateTime.now());
    attendanceRecords.removeWhere((e) => e.date == today);
    final publicAttendance = ((data['attendanceRecords'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => AttendanceRecord.fromJson(Map<String, dynamic>.from(e).map((key, value) => MapEntry(key, value))))
        .map((e) => AttendanceRecord(
              studentNumber: e.studentNumber,
              studentName: e.studentName,
              date: e.date,
              time: e.time,
              late: e.late,
            ))
        .toList();
    attendanceRecords.addAll(publicAttendance);
  }

  DateTime weekStartOf(DateTime value) =>
      DateTime(value.year, value.month, value.day).subtract(Duration(days: value.weekday - 1));

  WeeklySelection weeklySelectionFor(DateTime value) {
    final key = _dateKey(weekStartOf(value));
    return weeklySelections.firstWhere((e) => e.weekStart == key, orElse: () => WeeklySelection(weekStart: key));
  }

  Future<void> saveWeeklySelection(DateTime week,
      {required List<String> excellent, required List<String> needsWork}) async {
    final key = _dateKey(weekStartOf(week));
    weeklySelections.removeWhere((e) => e.weekStart == key);
    weeklySelections.add(WeeklySelection(
      weekStart: key,
      excellentNumbers: excellent.take(3).toList(),
      needsWorkNumbers: needsWork.take(3).toList(),
      locked: true,
    ));
    await _save();
    notifyListeners();
  }

  Future<String?> saveReminder(ReminderData item, {int? index}) async {
    if (item.timeRanges.isEmpty) {
      return '至少需要一段套用時間';
    }
    for (final range in item.timeRanges) {
      final newStart = _timeToMinutes(range.startTime);
      final newEnd = _timeToMinutes(range.endTime);
      if (newStart < 0 || newEnd < 0) {
        return '時間格式必須是 00:00 到 23:59';
      }
      if (newStart >= newEnd) {
        return '每段時間的結束時間必須晚於開始時間';
      }
    }
    if (index == null) {
      reminders.add(item);
    } else {
      reminders[index] = item;
    }
    await _save();
    notifyListeners();
    return null;
  }

  int _timeToMinutes(String value) {
    final parts = value.split(':');
    if (parts.length != 2) return -1;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null || hour < 0 || hour > 23 || minute < 0 || minute > 59) return -1;
    return hour * 60 + minute;
  }

  Future<void> deleteReminder(int index) async {
    reminders.removeAt(index);
    await _save();
    notifyListeners();
  }

  Future<void> duplicateReminder(int index) async {
    final source = reminders[index];
    final copy = ReminderData(
      title: '${source.title} 副本',
      content: source.content,
      date: source.date,
      startTime: source.startTime,
      endTime: source.endTime,
      lessonType: source.lessonType,
      autoEvaluationEnabled: source.autoEvaluationEnabled,
      evaluations: source.evaluations
          .map((evaluation) => LessonEvaluationRecord(
                id: '${evaluation.id}-copy',
                score: evaluation.score,
                note: evaluation.note,
                createdAt: DateTime.tryParse(evaluation.createdAt) ?? DateTime.now(),
                lessonType: evaluation.lessonType,
              ))
          .toList(),
      timeRanges: source.timeRanges.map((range) => range.copyWith()).toList(),
      repeatType: source.repeatType,
      repeatDates: List<String>.from(source.repeatDates),
      buttons: source.buttons.map((button) => ActionButtonData(text: button.text, url: button.url)).toList(),
      layout: List<String>.from(source.layout),
      blocks: {
        for (final entry in source.blocks.entries) entry.key: entry.value.copyWith(),
      },
      elements: source.elements.map((element) => element.copyWith()).toList(),
    );
    reminders.insert(index + 1, copy);
    await _save();
    notifyListeners();
  }

  Future<void> updateSeat(int index, String name) async {
    seats[index].name = name;
    await _save();
    notifyListeners();
  }

  Future<void> updateSeatDetails(int index,
      {required String number,
      required String name,
      required String gender,
      String label = '',
      String note = '',
      int? score}) async {
    seats[index].number = number;
    seats[index].name = name;
    seats[index].gender = gender;
    seats[index].label = label;
    seats[index].note = note;
    if (score != null) seats[index].score = score;
    await _save();
    notifyListeners();
  }

  Future<void> adjustSeatScore(int index, int delta) async {
    if (index < 0 || index >= seats.length) return;
    seats[index].score += delta;
    await _save();
  }

  Future<void> adjustSeatScoreByStudent(SeatData student, int delta) async {
    final index = seats.indexWhere((seat) => seat.number == student.number && seat.name == student.name);
    if (index < 0) {
      final fallback = seats.indexWhere((seat) => seat.number == student.number);
      if (fallback < 0) return;
      seats[fallback].score += delta;
    } else {
      seats[index].score += delta;
    }
    await _save();
  }

  Future<void> setDarkMode(bool value) async {
    darkMode = value;
    await _save();
  }

  Future<void> setTestNow(DateTime? value) async {
    // 重新套用測試時間（就算跟上次一樣）：1 小時重新計算
    if (value != null) _testSeenValue = null;
    testNow = value;
    // 只有教師後台的測試時間要推給大屏；大屏自己改的不上傳
    await _save(syncCloud: deviceRole == 'teacher');
  }

  Future<void> addRow() async {
    final nextRow = seats.isEmpty ? 0 : seats.map((seat) => seat.row).reduce((a, b) => a > b ? a : b) + 1;
    await addSeat(row: nextRow);
  }

  Future<void> addSeat({required int row}) async {
    final rowSeats = seats.where((seat) => seat.row == row).toList();
    final slot = rowSeats.isEmpty ? 0 : rowSeats.map((seat) => seat.slot).reduce((a, b) => a > b ? a : b) + 1;
    seats.add(SeatData(number: '${row + 1}-${slot + 1}', name: '', row: row, slot: slot));
    await _save();
    notifyListeners();
  }

  Future<void> deleteSeat(int index) async {
    final row = seats[index].row;
    seats.removeAt(index);
    _normalizeRowSlots(row);
    await _save();
    notifyListeners();
  }

  Future<void> deleteRow(int row) async {
    seats.removeWhere((seat) => seat.row == row);
    final remainingRows = seats.map((seat) => seat.row).toSet().toList()..sort();
    for (var newRow = 0; newRow < remainingRows.length; newRow++) {
      for (final seat in seats.where((seat) => seat.row == remainingRows[newRow])) {
        seat.row = newRow;
      }
    }
    for (var newRow = 0; newRow < remainingRows.length; newRow++) {
      _normalizeRowSlots(newRow);
    }
    await _save();
    notifyListeners();
  }

  void _normalizeRowSlots(int row) {
    final rowSeats = seats.where((seat) => seat.row == row).toList()..sort((a, b) => a.slot.compareTo(b.slot));
    for (var slot = 0; slot < rowSeats.length; slot++) {
      rowSeats[slot].slot = slot;
      rowSeats[slot].number = '${row + 1}-${slot + 1}';
    }
  }

  Future<void> rotateSeats(int direction) async {
    if (seats.isEmpty) return;
    final gridWidth = (seats.map((seat) => seat.row).reduce((a, b) => a > b ? a : b) + 1).clamp(6, 10000);
    for (final seat in seats) {
      seat.row = (seat.row + direction) % gridWidth;
      if (seat.row < 0) seat.row += gridWidth;
    }
    await _save();
    notifyListeners();
  }

  Future<void> swapSeats(int firstIndex, int secondIndex) async {
    if (firstIndex == secondIndex) return;
    final first = seats[firstIndex];
    final second = seats[secondIndex];
    final firstRow = first.row;
    final firstSlot = first.slot;
    final secondRow = second.row;
    final secondSlot = second.slot;
    first.row = secondRow;
    first.slot = secondSlot;
    second.row = firstRow;
    second.slot = firstSlot;
    await _save();
  }

  Future<void> moveSeatTo(int index, {required int row, required int slot}) async {
    final target = seats[index];
    final occupied = seats.any((seat) => seat.row == row && seat.slot == slot && seat != target);
    if (occupied) return;
    if (target.row == row && target.slot == slot) return;

    target.row = row;
    target.slot = slot;
    await _save();
  }

  Future<void> setDiary(List<String> value) async {
    diary = value;
    await _save();
    notifyListeners();
  }

  Future<void> setSchedule(List<String> value) async {
    schedule = value;
    await _save();
    notifyListeners();
  }

  String _today() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  Future<void> saveScheduleEntries(List<ScheduleEntry> value) async {
    scheduleEntries = value;
    await _save();
    notifyListeners();
  }

  /// 老師傳送即時通知（給新的 id，大屏就會重新跳出來）
  Future<void> sendTeacherNotice(TeacherNotice notice) async {
    teacherNotice = notice.copy()..id = DateTime.now().millisecondsSinceEpoch.toString();
    await _save();
    notifyListeners();
    unawaited(postEvent('bigscreen', '老師傳送了即時通知', teacherNotice!.text));
  }

  /// 老師收回通知（所有大屏都會關掉）
  Future<void> clearTeacherNotice() async {
    teacherNotice = null;
    await _save();
    notifyListeners();
  }

  /// 這台大屏關掉目前的通知（只影響本機）
  Future<void> dismissTeacherNotice() async {
    dismissedNoticeId = teacherNotice?.id ?? '';
    await _save(syncCloud: false);
    notifyListeners();
  }

  Future<void> savePolicyText(String value) async {
    policyText = value;
    await _save();
    notifyListeners();
  }

  Future<void> saveChromeProfiles(List<ChromeProfile> value) async {
    chromeProfiles = [for (final p in value) if (p.profileDir.trim().isNotEmpty) p];
    await _save();
    notifyListeners();
  }

  /// 依課表科目找要自動打開的 Chrome 使用者
  List<ChromeProfile> chromeFor(String subject) =>
      [for (final p in chromeProfiles) if (p.keywordList.isNotEmpty && p.matches(subject)) p];

  Future<void> saveMaterialFolders(List<MaterialFolder> value, int delay) async {
    materialFolders = [for (final m in value) if (m.path.trim().isNotEmpty) m];
    materialOpenDelay = delay.clamp(0, 30);
    await _save();
    notifyListeners();
  }

  /// 舊資料補上新的課表科目名稱（例如「世界節慶萬花筒」開英語）
  void _addMaterialKeyword(String name, String keyword) {
    for (final m in materialFolders) {
      if (m.name == name && !m.keywordList.contains(keyword)) {
        m.keywords = m.keywords.trim().isEmpty ? keyword : '${m.keywords},$keyword';
      }
    }
  }

  /// 依課表科目找教材資料夾（找不到回傳 null）
  MaterialFolder? materialFor(String subject) {
    for (final m in materialFolders) {
      if (m.keywordList.isNotEmpty && m.matches(subject)) return m;
    }
    return null;
  }

  Future<void> savePunishments(List<String> value) async {
    punishments = [for (final p in value) if (p.trim().isNotEmpty) p.trim()];
    await _save();
    notifyListeners();
  }

  Future<void> saveRewards(List<RewardItem> value) async {
    rewards = [for (final r in value) if (r.name.trim().isNotEmpty) RewardItem(name: r.name.trim(), cost: r.cost)];
    await _save();
    notifyListeners();
  }

  /// 同學兌換獎勵：扣章並留下紀錄。章不夠回傳 false。
  Future<bool> redeemReward(int seatIndex, RewardItem reward) async {
    if (seatIndex < 0 || seatIndex >= seats.length) return false;
    final seat = seats[seatIndex];
    if (seat.score < reward.cost) return false;
    final record = StudentRecord(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      studentNumber: seat.number,
      studentName: seat.name,
      date: _dateKey(DateTime.now()),
      time: _timeKey(DateTime.now()),
      type: '兌換',
      note: '${reward.name}（${reward.cost} 章）',
    );
    studentRecords.insert(0, record);
    _sendRecordToTeacher(record);
    await adjustSeatScore(seatIndex, -reward.cost);
    unawaited(postEvent('teacher', '兌換獎勵', '${seat.name} 用 ${reward.cost} 章兌換「${reward.name}」'));
    return true;
  }

  /// 發一則通知給另一邊（target：'teacher' 或 'bigscreen'）。失敗也不影響原本的動作。
  Future<void> postEvent(String target, String title, [String body = '']) async {
    if (!cloud.isConfigured || classId.trim().isEmpty) return;
    try {
      await cloud.pushEvent(classId, target: target, title: title, body: body);
    } catch (_) {}
  }

  Future<void> setDiaryTextScale(double value) async {
    diaryTextScale = value.clamp(0.5, 1.5);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_diaryTextScaleKey, diaryTextScale);
    notifyListeners();
  }

  Future<void> markNotificationsSeen() async {
    notifSeenAt = DateTime.now().millisecondsSinceEpoch;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_notifSeenKey, notifSeenAt);
    notifyListeners();
  }

  /// 這節課是否已經評過分（key = 日期_節次）
  bool isLessonRated(String key) => lessonRatings.any((e) => e['id'] == key);

  /// 送出教師評分：存在本機，也存到雲端 classes/{班級}/ratings，並通知教師後台
  Future<void> submitLessonRating({
    required String key,
    required String date,
    required int lesson,
    required String subject,
    required int stars,
  }) async {
    final rating = <String, dynamic>{
      'id': key,
      'date': date,
      'lesson': lesson,
      'subject': subject,
      'stars': stars,
      'at': DateTime.now().millisecondsSinceEpoch,
    };
    lessonRatings.removeWhere((e) => e['id'] == key);
    lessonRatings.add(rating);
    await _save(syncCloud: false);
    notifyListeners();
    if (cloud.isConfigured && classId.trim().isNotEmpty) {
      try {
        await cloud.pushRating(classId, rating);
      } catch (_) {}
    }
    unawaited(postEvent('teacher', '教師評分：第 ${lesson + 1} 節 $subject', '${'★' * stars}${'☆' * (5 - stars)}'));
  }

  /// 大屏現在要不要顯示通知
  bool get showTeacherNotice => teacherNotice != null && teacherNotice!.id != dismissedNoticeId;

  // ── 自動大屏通知 ──

  Future<void> saveAutoNotices(List<AutoNotice> value) async {
    autoNotices = [for (final n in value) n.copy()];
    await _save();
    notifyListeners();
  }

  static int _hmToMinutes(String v) {
    final p = v.split(':');
    if (p.length < 2) return -1;
    final h = int.tryParse(p[0].trim());
    final m = int.tryParse(p[1].trim());
    if (h == null || m == null) return -1;
    return h * 60 + m;
  }

  /// 現在（大屏時間，測試時間也算）該跳出的自動通知；id 是「這一次出現」的 key，關掉後同一次不會再跳
  TeacherNotice? get activeAutoNotice {
    final now = reminderNow;
    final minutes = now.hour * 60 + now.minute;
    final dateKey = _dateKey(now);
    for (final n in autoNotices) {
      if (!n.enabled || n.notice.text.trim().isEmpty) continue;
      if (n.weekdays.isNotEmpty && !n.weekdays.contains(now.weekday)) continue;
      final ranges = <List<int>>[];
      if (n.trigger == 'lesson') {
        final keyword = n.subject.trim();
        if (keyword.isEmpty) continue;
        for (final e in scheduleEntries.where((e) => e.weekday == now.weekday - 1)) {
          if (!e.subject.contains(keyword)) continue;
          final start = _hmToMinutes(e.startTime);
          final end = _hmToMinutes(e.endTime);
          if (start < 0 || end <= start) continue;
          ranges.add([start, n.duration > 0 ? min(start + n.duration, end) : end]);
        }
      } else {
        final start = _hmToMinutes(n.time);
        if (start < 0) continue;
        ranges.add([start, n.duration > 0 ? start + n.duration : 24 * 60]);
      }
      for (final r in ranges) {
        if (minutes < r[0] || minutes >= r[1]) continue;
        final key = 'auto_${n.id}_${dateKey}_${r[0]}';
        if (dismissedAutoNotices.contains(key)) continue;
        return n.notice.copy()..id = key;
      }
    }
    return null;
  }

  /// 這台大屏關掉這一次的自動通知（只影響本機）
  Future<void> dismissAutoNotice(String key) async {
    if (!dismissedAutoNotices.contains(key)) dismissedAutoNotices.add(key);
    if (dismissedAutoNotices.length > 100) {
      dismissedAutoNotices = dismissedAutoNotices.sublist(dismissedAutoNotices.length - 100);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_dismissedAutoNoticesKey, dismissedAutoNotices);
  }

  Future<void> saveTimePeriods(List<TimePeriod> value) async {
    timePeriods = [...value]..sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
    await _save();
    notifyListeners();
  }

  /// 現在所在的特殊顯示時段；[overrideOnly] 為 true 時只找「蓋過上課」的時段
  // ── 國文課分組競賽 ──

  /// 現在（大屏時間，測試時間也算）是不是國文課
  bool get isChineseLessonNow {
    final now = reminderNow;
    final m = now.hour * 60 + now.minute;
    int hm(String v) {
      final p = v.split(':');
      if (p.length < 2) return -1;
      return (int.tryParse(p[0].trim()) ?? -1) * 60 + (int.tryParse(p[1].trim()) ?? 0);
    }
    for (final e in scheduleEntries.where((e) => e.weekday == now.weekday - 1)) {
      final s = hm(e.startTime), en = hm(e.endTime);
      if (s >= 0 && en >= 0 && m >= s && m < en) return e.subject.contains('國文');
    }
    return false;
  }

  /// 現在（大屏時間，測試時間也算）正在上的課；下課、午休回傳 null
  ScheduleEntry? get currentLesson {
    final now = reminderNow;
    final m = now.hour * 60 + now.minute;
    for (final e in scheduleEntries.where((e) => e.weekday == now.weekday - 1)) {
      final s = _hmToMinutes(e.startTime), en = _hmToMinutes(e.endTime);
      if (s >= 0 && en > s && m >= s && m < en) return e;
    }
    return null;
  }

  /// 上課中不顯示蓋章政策相關的東西（政策、管理者專用按鈕、章數）；班導的家政、班會課除外
  bool get hideStampPolicyNow {
    final lesson = currentLesson;
    if (lesson == null) return false;
    final s = lesson.subject;
    return !(s.contains('家政') || s.contains('班會'));
  }

  /// 小組分數 = 這組所有同學加減分的總和（每位同學的 chineseScore 只是記錄這組被加減了幾分）
  int chineseGroupScore(int group) {
    if (group <= 0) return 0;
    var total = 0;
    for (final s in seats) {
      if (s.group == group) total += s.chineseScore;
    }
    return total;
  }

  /// 國文小組分數一次加減一分（不用 PIN）
  Future<void> adjustChineseScore(int index, int delta) async {
    if (index < 0 || index >= seats.length) return;
    seats[index].chineseScore += delta;
    await _save();
  }

  Future<void> setSeatGroup(int index, int group) async {
    if (index < 0 || index >= seats.length) return;
    seats[index].group = group;
    await _save();
  }

  Future<void> resetChineseScores() async {
    for (final s in seats) {
      s.chineseScore = 0;
    }
    await _save();
  }

  TimePeriod? periodAt(DateTime time, {bool overrideOnly = false}) {
    final minutes = time.hour * 60 + time.minute;
    for (final p in timePeriods) {
      if (overrideOnly && !p.overrideLesson) continue;
      if (p.startMinutes >= 0 && minutes >= p.startMinutes && minutes < p.endMinutes) return p;
    }
    return null;
  }

  Future<void> saveDiaryEntries(List<DiaryEntry> value) async {
    diaryEntries = value;
    await _save();
    notifyListeners();
  }

  List<SeatData> get students {
    final result = seats.where((seat) => seat.name.trim().isNotEmpty).toList();
    result.sort(_compareSeatNumbers);
    return result;
  }

  int _compareSeatNumbers(SeatData first, SeatData second) {
    final firstParts = RegExp(r'\d+').allMatches(first.number).map((match) => int.parse(match.group(0)!)).toList();
    final secondParts = RegExp(r'\d+').allMatches(second.number).map((match) => int.parse(match.group(0)!)).toList();
    for (var i = 0; i < firstParts.length && i < secondParts.length; i++) {
      final comparison = firstParts[i].compareTo(secondParts[i]);
      if (comparison != 0) return comparison;
    }
    if (firstParts.length != secondParts.length) return firstParts.length.compareTo(secondParts.length);
    return first.number.compareTo(second.number);
  }

  String _dateKey(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
  String _timeKey(DateTime value) =>
      '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}:${value.second.toString().padLeft(2, '0')}';

  bool isLateAt(DateTime value) {
    final parts = lateThreshold.split(':');
    final hour = parts.isNotEmpty ? int.tryParse(parts[0]) ?? 7 : 7;
    final minute = parts.length > 1 ? int.tryParse(parts[1]) ?? 30 : 30;
    final lateAfterMinutes = hour * 60 + minute;
    return value.hour * 60 + value.minute >= lateAfterMinutes;
  }

  Future<void> setLateThreshold(String value) async {
    lateThreshold = value;
    await _save();
  }

  static const int attendanceCutoffMinutes = 8 * 60;

  bool isAttendanceClosed(DateTime value) => value.hour * 60 + value.minute >= attendanceCutoffMinutes;

  Future<void> recordLate(SeatData student) async {
    final value = DateTime.now();
    final date = _dateKey(value);
    attendanceRecords.removeWhere((item) => item.studentNumber == student.number && item.date == date);
    attendanceRecords.add(AttendanceRecord(
      studentNumber: student.number,
      studentName: student.name,
      date: date,
      time: '遲到',
      late: true,
    ));
    await _save();
    notifyListeners();
  }

  Future<void> recordAttendance(SeatData student, {DateTime? at, bool? late}) async {
    final value = at ?? DateTime.now();
    final isLate = late ?? isLateAt(value);
    attendanceRecords.removeWhere((item) => item.studentNumber == student.number && item.date == _dateKey(value));
    attendanceRecords.add(AttendanceRecord(
      studentNumber: student.number,
      studentName: student.name,
      date: _dateKey(value),
      time: _timeKey(value),
      late: isLate,
    ));
    if (!isLate) {
      await adjustSeatScoreByStudent(student, 1);
      return;
    }
    await _save();
    notifyListeners();
  }

  Future<void> addStudentRecord({
    required SeatData student,
    required String type,
    String note = '',
    DateTime? at,
  }) async {
    final value = at ?? DateTime.now();
    final record = StudentRecord(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      studentNumber: student.number,
      studentName: student.name,
      date: _dateKey(value),
      time: _timeKey(value),
      type: type,
      note: note,
    );
    studentRecords.insert(0, record);
    _sendRecordToTeacher(record);
    final lowered = type.trim();
    final isPenalty =
        lowered.contains('秩序') || lowered.contains('晚進') || lowered.contains('缺交') || lowered.contains('被記');
    if (isPenalty) {
      await adjustSeatScoreByStudent(student, -1);
      return;
    }
    await _save();
    notifyListeners();
  }

  Future<bool> submitRegistration({
    required SeatData student,
    required String type,
    String note = '',
  }) async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final value = DateTime.now();
    final data = StudentRecord(
      id: id,
      studentNumber: student.number,
      studentName: student.name,
      date: _dateKey(value),
      time: _timeKey(value),
      type: type,
      note: note,
    ).toJson();
    try {
      if (!cloudSyncEnabled || classId.isEmpty) return false;
      await cloud.pushRegistration(classId, data);
      unawaited(postEvent('teacher', '新的登記：$type', '${student.number} ${student.name}${note.isEmpty ? '' : '・$note'}'));
      return true;
    } catch (error) {
      cloudSyncError = error.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> deleteStudentRecord(String id) async {
    studentRecords.removeWhere((record) => record.id == id);
    if (cloudSyncEnabled && classId.isNotEmpty) {
      await cloud.deleteRegistration(classId, id);
    }
    await _save();
    notifyListeners();
  }

  /// 被「全部刪除」清掉的紀錄 id（接收送件匣時跳過，避免刪了又被收回來）
  final Set<String> _clearedRecordIds = {};

  /// 729 v2：一鍵清空蓋章紀錄（蓋章／扣章／兌換）；[resetScores] = 同時把大家的章數歸零。回傳刪掉幾筆。
  /// 不乖、遲到等其他登記不會刪。
  Future<int> clearStampRecords({bool resetScores = false}) async {
    const types = {'蓋章', '扣章', '兌換'};
    final removed = [for (final r in studentRecords) if (types.contains(r.type)) r.id];
    _clearedRecordIds.addAll(removed);
    studentRecords.removeWhere((r) => types.contains(r.type));
    if (resetScores) {
      for (final seat in seats) {
        seat.score = 0;
      }
    }
    await _save();
    notifyListeners();
    // 送件匣裡的也刪掉，不然教師後台會再把它們收回來
    if (cloudSyncEnabled && classId.isNotEmpty) {
      for (var i = 0; i < removed.length; i += 20) {
        await Future.wait([
          for (final id in removed.skip(i).take(20))
            () async {
              try {
                await cloud.deleteRegistration(classId, id);
              } catch (_) {}
            }(),
        ]);
      }
    }
    return removed.length;
  }

  Future<void> updateStudentRecord(String id, {required String type, required String note}) async {
    final index = studentRecords.indexWhere((record) => record.id == id);
    if (index < 0) return;
    final record = studentRecords[index];
    studentRecords[index] = StudentRecord(
      id: record.id,
      studentNumber: record.studentNumber,
      studentName: record.studentName,
      date: record.date,
      time: record.time,
      type: type,
      note: note,
    );
    if (cloudSyncEnabled && classId.isNotEmpty) {
      await cloud.updateRegistration(classId, id, studentRecords[index].toJson());
    }
    await _save();
    notifyListeners();
  }

  Future<void> addCleanlinessRecord({
    required String area,
    required String evaluator,
    required int score,
    String studentNumber = '',
    String studentName = '',
    String result = '一般',
    String note = '',
    DateTime? at,
  }) async {
    final value = at ?? DateTime.now();
    cleanlinessRecords.insert(
        0,
        CleanlinessRecord(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          date: _dateKey(value),
          area: area,
          evaluator: evaluator,
          score: score,
          studentNumber: studentNumber,
          studentName: studentName,
          result: result,
          note: note,
        ));
    await _save();
    notifyListeners();
  }

  Future<void> deleteCleanlinessRecord(String id) async {
    cleanlinessRecords.removeWhere((record) => record.id == id);
    await _save();
    notifyListeners();
  }

  Future<void> addClassPhoto(ClassPhoto photo) async {
    classPhotos.insert(0, photo);
    await _save();
    notifyListeners();
  }

  Future<void> deleteClassPhoto(String id) async {
    classPhotos.removeWhere((photo) => photo.id == id);
    await _save();
    notifyListeners();
  }

  // ── 欄位層級同步 ──
  // 每台裝置記住「上次和雲端同步時」每個欄位的指紋（hash，存在本機）。
  // 推資料時只推指紋不一樣的欄位（＝這台真的改過的）；收到雲端資料時只套用雲端真的變過的欄位。

  static const _syncBaseKey = 'cloudSyncBase.v1';
  static const _seatScorePrefix = 'seatScores/';
  /// 今日簽到的指紋加上日期，換日後不會拿昨天的來比
  static const _attendancePrefix = 'attendanceToday@';
  static final String _emptyListHash = _hashOf(const <Object?>[]);

  static String _attendanceKeyNow() {
    final d = DateTime.now();
    return '$_attendancePrefix${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  /// 大屏看得到的公開欄位（seats、seatScores、attendanceToday 另外處理）
  static const _publicFields = <String>[
    'reminders',
    'diaryEntries',
    'scheduleEntries',
    'timePeriods',
    'teacherNotice',
    'punishments',
    'materialFolders',
    'materialOpenDelay',
    'chromeProfiles',
    'policyText',
    'rewards',
    'autoNotices',
    'lateThreshold',
    'testNow',
    'bigScreenExitPinVerifier',
    'officerPinVerifier',
  ];

  /// 教師私有的完整資料欄位
  static const _privateFields = <String>[
    'reminders',
    'seats',
    'diaryEntries',
    'scheduleEntries',
    'timePeriods',
    'teacherNotice',
    'punishments',
    'materialFolders',
    'materialOpenDelay',
    'chromeProfiles',
    'policyText',
    'rewards',
    'autoNotices',
    'darkMode',
    'attendanceRecords',
    'studentRecords',
    'cleanlinessRecords',
    'classPhotos',
    'weeklySelections',
    'lateThreshold',
    'bigScreenExitPinVerifier',
    'officerPinVerifier',
  ];

  /// 上次同步的公開資料指紋（null = 還沒同步過）
  Map<String, String>? _pubBase;

  /// 上次同步的教師私有資料指紋（只有教師後台用）
  Map<String, String>? _privBase;

  void _loadSyncBases(SharedPreferences prefs) {
    _pubBase = null;
    _privBase = null;
    final raw = prefs.getString(_syncBaseKey);
    if (raw == null) return;
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return;
      if (data['classId'] != classId || data['role'] != deviceRole) return;
      Map<String, String>? read(Object? v) =>
          v is Map ? v.map((key, value) => MapEntry('$key', '$value')) : null;
      _pubBase = read(data['pub']);
      _privBase = read(data['priv']);
    } catch (_) {}
  }

  Future<void> _persistSyncBases() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _syncBaseKey,
      jsonEncode({'classId': classId, 'role': deviceRole, 'pub': _pubBase, 'priv': _privBase}),
    );
  }

  void _resetSyncBases() {
    _pubBase = null;
    _privBase = null;
    _skippedPublicData = null;
    _skippedTeacherData = null;
    unawaited(SharedPreferences.getInstance().then((prefs) => prefs.remove(_syncBaseKey)));
  }

  static Object? _canonical(Object? v) {
    if (v is Map) {
      final sorted = SplayTreeMap<String, Object?>();
      v.forEach((key, value) => sorted['$key'] = _canonical(value));
      return sorted;
    }
    if (v is List) return v.map(_canonical).toList();
    if (v is num || v is String || v is bool || v == null) return v;
    return v.toString();
  }

  static String _hashOf(Object? v) => sha1.convert(utf8.encode(jsonEncode(_canonical(v)))).toString();

  /// 把欄位整理成固定格式（先轉成資料模型再轉回 JSON），這樣本機和雲端的同一份資料指紋一定一樣
  static Object? _normField(String f, Object? v) {
    List<Map<String, dynamic>> ml(Map<String, dynamic> Function(Map<String, dynamic>) conv) => v is List
        ? v.whereType<Map>().map((e) => conv(Map<String, dynamic>.from(e))).toList()
        : <Map<String, dynamic>>[];
    switch (f) {
      case 'reminders':
        return ml((m) => ReminderData.fromJson(m).toJson());
      case 'seats':
        return ml((m) => SeatData.fromJson(m).toJson());
      case 'diaryEntries':
        return ml((m) => DiaryEntry.fromJson(m).toJson());
      case 'scheduleEntries':
        return ml((m) => ScheduleEntry.fromJson(m).toJson());
      case 'timePeriods':
        return ml((m) => TimePeriod.fromJson(m).toJson());
      case 'teacherNotice':
        return TeacherNotice.tryParse(v)?.toJson();
      case 'punishments':
        return v is List ? v.map((e) => e.toString()).toList() : <String>[];
      case 'materialFolders':
        return ml((m) => MaterialFolder.fromJson(m).toJson());
      case 'materialOpenDelay':
        return v is num ? v.toInt() : null;
      case 'chromeProfiles':
        return ml((m) => ChromeProfile.fromJson(m).toJson());
      case 'rewards':
        return ml((m) => RewardItem.fromJson(m).toJson());
      case 'autoNotices':
        return ml((m) => AutoNotice.fromJson(m).toJson());
      case 'policyText':
      case 'lateThreshold':
      case 'bigScreenExitPinVerifier':
      case 'officerPinVerifier':
        return v is String ? v : '';
      case 'darkMode':
        return v is bool ? v : null;
      case 'testNow':
        return v is String ? DateTime.tryParse(v)?.toIso8601String() : null;
      case 'attendanceRecords':
        return ml((m) => AttendanceRecord.fromJson(m).toJson());
      case 'studentRecords':
        return ml((m) => StudentRecord.fromJson(m).toJson());
      case 'cleanlinessRecords':
        return ml((m) => CleanlinessRecord.fromJson(m).toJson());
      case 'classPhotos':
        return ml((m) => ClassPhoto.fromJson(m).toJson());
      case 'weeklySelections':
        return ml((m) => WeeklySelection.fromJson(m).toJson());
      default:
        return v;
    }
  }

  /// 座位：seats 陣列，再用 seatScores 的章數／國文分數蓋上去（seatScores 才是最新的分數）
  static List<SeatData> _effectiveSeats(Object? seatsRaw, Object? scoresRaw) {
    final list = seatsRaw is List
        ? seatsRaw.whereType<Map>().map((e) => SeatData.fromJson(Map<String, dynamic>.from(e))).toList()
        : <SeatData>[];
    if (scoresRaw is Map) {
      for (final seat in list) {
        final entry = scoresRaw[seat.number];
        if (entry is! Map) continue;
        final score = entry['score'];
        final chinese = entry['chineseScore'];
        if (score is num) seat.score = score.toInt();
        if (chinese is num) seat.chineseScore = chinese.toInt();
      }
    }
    return list;
  }

  static Map<String, dynamic> _seatLayoutJson(SeatData seat) => seat.toJson()
    ..remove('score')
    ..remove('chineseScore');

  /// 本機資料轉成「雲端公開資料」的樣子（多了 seatScores 和今日簽到）
  Map<String, dynamic> _localPublicRaw(Map<String, dynamic> raw) => {
        ...raw,
        'seatScores': CloudSyncService.seatScoresOf(raw['seats']),
        'attendanceToday': CloudSyncService.publicAttendanceToday(raw['attendanceRecords']),
      };

  static Map<String, String> _publicHashesOf(Map<String, dynamic> raw) {
    final h = <String, String>{
      for (final f in _publicFields) f: _hashOf(_normField(f, raw[f])),
    };
    final seatList = _effectiveSeats(raw['seats'], raw['seatScores']);
    h['seats'] = _hashOf([for (final s in seatList) _seatLayoutJson(s)]);
    for (final s in seatList) {
      final n = s.number.trim();
      if (n.isEmpty || n != s.number) continue;
      h['$_seatScorePrefix$n'] = _hashOf({'score': s.score, 'chineseScore': s.chineseScore});
    }
    h[_attendanceKeyNow()] = _hashOf(CloudSyncService.publicAttendanceToday(raw['attendanceToday'] ?? const []));
    return h;
  }

  static Map<String, String> _privateHashesOf(Map<String, dynamic> raw) {
    final h = <String, String>{
      for (final f in _privateFields) f: _hashOf(_normField(f, raw[f])),
    };
    final seatList = _effectiveSeats(raw['seats'], null);
    h['seatLayout'] = _hashOf([for (final s in seatList) _seatLayoutJson(s)]);
    for (final s in seatList) {
      final n = s.number.trim();
      if (n.isEmpty || n != s.number) continue;
      h['$_seatScorePrefix$n'] = _hashOf({'score': s.score, 'chineseScore': s.chineseScore});
    }
    return h;
  }

  /// 套用單一欄位（教師後台收到雲端資料時用）。雲端沒有這個欄位（null）就不動本機。
  void _applyField(String f, Object? v, {bool keepLocalScores = false}) {
    if (v == null && f != 'teacherNotice' && f != 'testNow') return;
    List<T> list<T>(T Function(Map<String, dynamic>) from) =>
        v is List ? v.whereType<Map>().map((e) => from(Map<String, dynamic>.from(e))).toList() : <T>[];
    switch (f) {
      case 'reminders':
        reminders = list(ReminderData.fromJson);
      case 'seats':
        final next = list(SeatData.fromJson);
        if (keepLocalScores) {
          final old = {for (final s in seats) s.number: s};
          for (final s in next) {
            final o = old[s.number];
            if (o == null) continue;
            s.score = o.score;
            s.chineseScore = o.chineseScore;
          }
        }
        seats = next;
      case 'diaryEntries':
        diaryEntries = list(DiaryEntry.fromJson);
      case 'scheduleEntries':
        scheduleEntries = list(ScheduleEntry.fromJson);
      case 'timePeriods':
        timePeriods = list(TimePeriod.fromJson);
      case 'teacherNotice':
        teacherNotice = TeacherNotice.tryParse(v);
      case 'punishments':
        if (v is List) punishments = v.map((e) => e.toString()).toList();
      case 'materialFolders':
        if (v is List) materialFolders = list(MaterialFolder.fromJson);
      case 'materialOpenDelay':
        if (v is num) materialOpenDelay = v.toInt();
      case 'chromeProfiles':
        if (v is List) chromeProfiles = list(ChromeProfile.fromJson);
      case 'policyText':
        if (v is String) policyText = v;
      case 'rewards':
        rewards = list(RewardItem.fromJson);
      case 'autoNotices':
        if (v is List) autoNotices = list(AutoNotice.fromJson);
      case 'darkMode':
        if (v is bool) darkMode = v;
      case 'testNow':
        testNow = v is String ? DateTime.tryParse(v) : null;
      case 'attendanceRecords':
        attendanceRecords = list(AttendanceRecord.fromJson);
      case 'studentRecords':
        studentRecords = list(StudentRecord.fromJson);
      case 'cleanlinessRecords':
        cleanlinessRecords = list(CleanlinessRecord.fromJson);
      case 'classPhotos':
        classPhotos = list(ClassPhoto.fromJson);
      case 'weeklySelections':
        weeklySelections = list(WeeklySelection.fromJson);
      case 'lateThreshold':
        if (v is String && v.isNotEmpty) lateThreshold = v;
      case 'bigScreenExitPinVerifier':
        if (v is String) bigScreenExitPinVerifier = v;
      case 'officerPinVerifier':
        if (v is String) officerPinVerifier = v;
    }
  }

  /// 教師後台收到公開資料（大屏改的章數、國文分數、聯絡簿…）：只套用雲端真的變過的欄位，再存進教師私有資料
  Future<void> _applyPublicForTeacher(Map<String, dynamic> data) async {
    final rH = _publicHashesOf(data);
    final base = _pubBase;
    final effective = _effectiveSeats(
      data['seats'] is List ? data['seats'] : seats.map((e) => e.toJson()).toList(),
      data['seatScores'],
    );
    final byNumber = {for (final s in effective) s.number: s};
    var changed = false;
    for (final k in rH.keys) {
      if (base != null && base[k] == rH[k]) continue;
      if (k.startsWith(_attendancePrefix)) continue; // 簽到走教師私有資料（大屏會合併進去）
      if (k.startsWith(_seatScorePrefix)) {
        final src = byNumber[k.substring(_seatScorePrefix.length)];
        if (src == null) continue;
        for (final s in seats.where((s) => s.number == src.number)) {
          if (s.score != src.score || s.chineseScore != src.chineseScore) {
            s.score = src.score;
            s.chineseScore = src.chineseScore;
            changed = true;
          }
        }
        continue;
      }
      if (base == null) {
        // 第一次同步：其他欄位以教師資料為準，只把大屏加的聯絡簿補進來
        if (k == 'diaryEntries' && data['diaryEntries'] is List) {
          final remote = (data['diaryEntries'] as List)
              .whereType<Map>()
              .map((e) => DiaryEntry.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          String key(DiaryEntry e) => '${e.date}|${e.tag}|${e.content}';
          final have = diaryEntries.map(key).toSet();
          final extra = remote.where((e) => !have.contains(key(e))).toList();
          if (extra.isNotEmpty) {
            diaryEntries = [...diaryEntries, ...extra];
            changed = true;
          }
        }
        continue;
      }
      if (k == 'seats') {
        if (data['seats'] is List) {
          seats = effective;
          changed = true;
        }
        continue;
      }
      if (data[k] == null && k != 'teacherNotice' && k != 'testNow') continue;
      _applyField(k, data[k]);
      changed = true;
    }
    _pubBase = rH;
    await _persistSyncBases();
    if (changed) {
      await _save();
    } else {
      notifyListeners();
    }
  }

  /// 教師後台收到私有資料（另一台教師裝置改的）：只套用雲端真的變過的欄位
  Future<void> _applyPrivateForTeacher(Map<String, dynamic> data) async {
    final rH = _privateHashesOf(data);
    final base = _privBase;
    // 章數以公開資料（大屏）為準；已經同步過公開資料時，私有資料裡的章數不要蓋掉本機
    final keepScores = _pubBase != null;
    var changed = false;
    if (base == null) {
      final scores = {for (final s in seats) s.number: [s.score, s.chineseScore]};
      _applyImportedData(data, preserveTestNow: true);
      if (keepScores) {
        for (final s in seats) {
          final old = scores[s.number];
          if (old == null) continue;
          s.score = old[0];
          s.chineseScore = old[1];
        }
      }
      changed = true;
    } else {
      for (final f in _privateFields) {
        if (base[f] == rH[f]) continue;
        _applyField(f, data[f], keepLocalScores: keepScores && f == 'seats');
        changed = true;
      }
    }
    if (!changed) return;
    _privBase = rH;
    await _persistSyncBases();
    // 存到本機；如果公開資料還沒跟上（例如另一台教師裝置改的），會順便推上去
    await _save();
  }

  /// 大屏新增的登記／蓋章／兌換紀錄送到教師後台（大屏本身不保存完整紀錄）
  void _sendRecordToTeacher(StudentRecord record) {
    if (deviceRole != 'bigscreen' || !cloudSyncEnabled || classId.trim().isEmpty) return;
    unawaited(() async {
      try {
        await cloud.pushRegistration(classId, record.toJson());
      } catch (error) {
        cloudSyncError = error.toString();
        notifyListeners();
      }
    }());
  }

  Map<String, dynamic> exportData() => {
        'version': 1,
        'reminders': reminders.map((e) => e.toJson()).toList(),
        'seats': seats.map((e) => e.toJson()).toList(),
        'diaryEntries': diaryEntries.map((e) => e.toJson()).toList(),
        'scheduleEntries': scheduleEntries.map((e) => e.toJson()).toList(),
        'timePeriods': timePeriods.map((e) => e.toJson()).toList(),
        'teacherNotice': teacherNotice?.toJson(),
        'punishments': punishments,
        'materialFolders': materialFolders.map((e) => e.toJson()).toList(),
        'materialOpenDelay': materialOpenDelay,
        'chromeProfiles': chromeProfiles.map((e) => e.toJson()).toList(),
        'policyText': policyText,
        'rewards': rewards.map((e) => e.toJson()).toList(),
        'autoNotices': autoNotices.map((e) => e.toJson()).toList(),
        'darkMode': darkMode,
        'testNow': testNow?.toIso8601String(),
        'attendanceRecords': attendanceRecords.map((e) => e.toJson()).toList(),
        'studentRecords': studentRecords.map((e) => e.toJson()).toList(),
        'cleanlinessRecords': cleanlinessRecords.map((e) => e.toJson()).toList(),
        'classPhotos': classPhotos.map((e) => e.toJson()).toList(),
        'weeklySelections': weeklySelections.map((e) => e.toJson()).toList(),
        'lateThreshold': lateThreshold,
        'bigScreenExitPinVerifier': bigScreenExitPinVerifier,
        'officerPinVerifier': officerPinVerifier,
      };

  Future<void> exportToFile(String path) async {
    await File(path).writeAsString(const JsonEncoder.withIndent('  ').convert(exportData()));
  }

  Future<String?> importFromFile(String path) async {
    try {
      final decoded = jsonDecode(await File(path).readAsString());
      if (decoded is! Map) return '資料檔格式錯誤';
      final data = Map<String, dynamic>.from(decoded);
      final hasValidCollections = data['reminders'] is List &&
          data['seats'] is List &&
          data['diaryEntries'] is List &&
          data['scheduleEntries'] is List;
      if (!hasValidCollections) return '資料檔內容格式錯誤';
      _applyImportedData(data);
      await _save();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_darkModeKey, darkMode);
      await prefs.setString(_lateThresholdKey, lateThreshold);
      if (testNow == null) {
        await prefs.remove(_testNowKey);
      } else {
        await prefs.setString(_testNowKey, testNow!.toIso8601String());
      }
      notifyListeners();
      return null;
    } on FormatException {
      return '資料檔不是有效的 JSON';
    } on FileSystemException {
      return '無法讀取資料檔';
    } on Object {
      return '資料檔內容格式錯誤';
    }
  }

  void _applyImportedData(Map<String, dynamic> data, {bool preserveTestNow = false}) {
    reminders = ((data['reminders'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ReminderData.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    seats = ((data['seats'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => SeatData.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    diaryEntries = ((data['diaryEntries'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => DiaryEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    scheduleEntries = ((data['scheduleEntries'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ScheduleEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    attendanceRecords = ((data['attendanceRecords'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => AttendanceRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    studentRecords = ((data['studentRecords'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => StudentRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    cleanlinessRecords = ((data['cleanlinessRecords'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => CleanlinessRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    timePeriods = ((data['timePeriods'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => TimePeriod.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    teacherNotice = TeacherNotice.tryParse(data['teacherNotice']);
    punishments = ((data['punishments'] as List?) ?? []).map((e) => e.toString()).toList();
    if (data['materialFolders'] is List) {
      materialFolders = (data['materialFolders'] as List)
          .whereType<Map>()
          .map((e) => MaterialFolder.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (data['materialOpenDelay'] is num) materialOpenDelay = (data['materialOpenDelay'] as num).toInt();
    if (data['chromeProfiles'] is List) {
      chromeProfiles = (data['chromeProfiles'] as List)
          .whereType<Map>()
          .map((e) => ChromeProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (data['policyText'] is String) policyText = data['policyText'] as String;
    rewards = ((data['rewards'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => RewardItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    if (data['autoNotices'] is List) {
      autoNotices = (data['autoNotices'] as List)
          .whereType<Map>()
          .map((e) => AutoNotice.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    lateThreshold = data['lateThreshold'] as String? ?? '07:30';
    classPhotos = ((data['classPhotos'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => ClassPhoto.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    weeklySelections = ((data['weeklySelections'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => WeeklySelection.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    if (data['bigScreenExitPinVerifier'] is String) {
      bigScreenExitPinVerifier = data['bigScreenExitPinVerifier'] as String;
    }
    if (data['officerPinVerifier'] is String) {
      officerPinVerifier = data['officerPinVerifier'] as String;
    }
    if (data['darkMode'] is bool) {
      darkMode = data['darkMode'] as bool;
    }
    if (!preserveTestNow) {
      testNow = data['testNow'] is String ? DateTime.tryParse(data['testNow'] as String) : null;
    }
  }
}
