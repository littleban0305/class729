import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../firebase_config_flag.dart';
import 'auth_service.dart';

/// 729 v2：沒有雲端權限時丟出的錯誤（toString 就是中文說明）
class CloudAccessError implements Exception {
  final String message;
  const CloudAccessError(this.message);

  @override
  String toString() => message;
}

/// 雲端同步服務：
/// - classes/{classId}：大屏可公開讀取的資料（提醒、座位、課表、聯絡簿、今日簽到狀態）
/// - classes/{classId}/private/state：教師私有完整資料，需要 Firebase Auth
///
/// 這樣可以避免把秩序不佳、缺交作業、整潔評分、照片與完整簽到時間直接公開給大屏。
class CloudSyncService {
  FirebaseFirestore? get _db => kFirebaseConfigured && firebaseRuntimeReady
      ? FirebaseFirestore.instance
      : null;

  bool get isConfigured => kFirebaseConfigured;

  static Map<String, dynamic> mergePrivateState({
    required Map<String, dynamic> existing,
    required Map<String, dynamic> incoming,
  }) {
    final merged = Map<String, dynamic>.from(existing);
    merged.remove('teacherPassword');
    for (final entry in incoming.entries) {
      merged[entry.key] = entry.value;
    }
    return merged;
  }

  CollectionReference<Map<String, dynamic>> _classes(FirebaseFirestore db) =>
      db.collection('classes');

  // ── 729 v2：會一直累積的紀錄按「月」拆到 classes/{班級}/records ──
  // private/state 一份文件上限 1 MiB，簽到／登記紀錄放一學年就會爆，所以這些欄位改存成
  // records/{欄位}__{yyyy-MM}：{field, month, items:[...], pos:[...]}（pos = 在完整清單裡的位置，讀回來照原順序排）
  // 對 app_state 來說完全透明：讀出來、推上去的還是一整個清單。

  /// 拆成每月一份的欄位
  static const shardedFields = <String>[
    'attendanceRecords',
    'studentRecords',
    'cleanlinessRecords',
    'classPhotos',
    'weeklySelections',
  ];

  /// 每班已知的雲端月份文件內容（docId → 內容 JSON），只寫有變的月份
  final Map<String, Map<String, String>> _shardCache = {};

  /// 每班已經從 private/state 清掉的舊欄位
  final Map<String, Set<String>> _legacyCleared = {};

  CollectionReference<Map<String, dynamic>> _records(FirebaseFirestore db, String id) =>
      _classes(db).doc(id).collection('records');

  static String _monthOf(Object? item) {
    if (item is Map) {
      for (final key in const ['date', 'weekStart']) {
        final v = item[key];
        if (v is String && RegExp(r'^\d{4}-\d{2}').hasMatch(v)) return v.substring(0, 7);
      }
    }
    return 'misc';
  }

  static String _shardDocId(String field, String month) => '${field}__$month';

  /// 比較用的固定格式（Map 的 key 排序），本機寫的和雲端讀回來的才會一模一樣
  static Object? _canon(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: _canon(v[k])};
    }
    if (v is List) return v.map(_canon).toList();
    if (v is num || v is String || v is bool || v == null) return v;
    return v.toString();
  }

  static String _shardContent(Map<String, dynamic> data) =>
      jsonEncode(_canon({'items': data['items'], 'pos': data['pos']}));

  /// 讀雲端所有月份文件（同時更新快取）
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _loadShards(
      FirebaseFirestore db, String id) async {
    final snap = await _records(db, id).get();
    _rememberShards(id, snap.docs);
    return snap.docs;
  }

  void _rememberShards(String id, List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    _shardCache[id] = {for (final d in docs) d.id: _shardContent(d.data())};
  }

  /// private/state ＋ 月份文件 → 完整資料（月份文件沒有的欄位就用 private/state 裡的舊資料）
  static Map<String, dynamic> _assemble(
      Map<String, dynamic> state, List<QueryDocumentSnapshot<Map<String, dynamic>>> shards) {
    final result = Map<String, dynamic>.from(state);
    final byField = <String, List<MapEntry<int, dynamic>>>{};
    for (final d in shards) {
      final data = d.data();
      final field = data['field'];
      if (field is! String) continue;
      final items = data['items'] is List ? data['items'] as List : const [];
      final pos = data['pos'] is List ? data['pos'] as List : const [];
      final list = byField.putIfAbsent(field, () => []);
      for (var i = 0; i < items.length; i++) {
        final p = i < pos.length && pos[i] is num ? (pos[i] as num).toInt() : 1 << 30;
        list.add(MapEntry(p, items[i]));
      }
    }
    for (final entry in byField.entries) {
      entry.value.sort((a, b) => a.key.compareTo(b.key));
      result[entry.key] = entry.value.map((e) => e.value).toList();
    }
    // 月份文件和舊資料都沒有 = 清單是空的（別台清空時，這台才會跟著清空）
    for (final f in shardedFields) {
      result.putIfAbsent(f, () => <dynamic>[]);
    }
    return result;
  }

  /// 把一個欄位的完整清單寫成月份文件：只寫有變的月份，清單裡沒有的月份刪掉，
  /// 第一次寫的時候順便把 private/state 裡的舊欄位刪掉（釋放空間）
  Future<void> _writeShardedField(
      FirebaseFirestore db, String id, String field, Object? value) async {
    if (!_shardCache.containsKey(id)) await _loadShards(db, id);
    final cache = _shardCache[id]!;
    final list = value is List ? value : const [];
    final months = <String, Map<String, dynamic>>{};
    for (var i = 0; i < list.length; i++) {
      final month = _monthOf(list[i]);
      final doc = months.putIfAbsent(
          month, () => <String, dynamic>{'field': field, 'month': month, 'items': [], 'pos': []});
      (doc['items'] as List).add(list[i]);
      (doc['pos'] as List).add(i);
    }
    final batch = db.batch();
    var ops = 0;
    final nextIds = <String>{};
    for (final entry in months.entries) {
      final docId = _shardDocId(field, entry.key);
      nextIds.add(docId);
      final content = _shardContent(entry.value);
      if (cache[docId] == content) continue;
      batch.set(_records(db, id).doc(docId), {
        ...entry.value,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      ops++;
    }
    final stale = cache.keys.where((k) => k.startsWith('${field}__') && !nextIds.contains(k)).toList();
    for (final docId in stale) {
      batch.delete(_records(db, id).doc(docId));
      ops++;
    }
    final cleared = _legacyCleared.putIfAbsent(id, () => <String>{});
    if (!cleared.contains(field)) {
      batch.set(_classes(db).doc(id).collection('private').doc('state'), {field: FieldValue.delete()},
          SetOptions(merge: true));
      ops++;
    }
    if (ops == 0) return;
    await batch.commit();
    cleared.add(field);
    for (final entry in months.entries) {
      cache[_shardDocId(field, entry.key)] = _shardContent(entry.value);
    }
    for (final docId in stale) {
      cache.remove(docId);
    }
  }

  /// 私有資料要推上去之前：拆欄位的寫成月份文件，剩下的回傳給 private/state
  Future<Map<String, dynamic>> _splitAndWriteShards(
      FirebaseFirestore db, String id, Map<String, dynamic> fields) async {
    final rest = Map<String, dynamic>.from(fields);
    for (final f in shardedFields) {
      if (!rest.containsKey(f)) continue;
      await _writeShardedField(db, id, f, rest.remove(f));
    }
    return rest;
  }

  Future<User> _ensureAuthenticatedUser() async {
    if (!kFirebaseConfigured || !firebaseRuntimeReady) {
      throw StateError('Firebase 尚未初始化');
    }
    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser != null) return currentUser;
    try {
      return await AuthService.ensureAnonymouslyAuthenticated();
    } catch (error) {
      debugPrint('[CloudSyncService] Auth before access failed: $error');
      rethrow;
    }
  }

  Future<void> _ensureWriteUser() async {
    await _ensureAuthenticatedUser();
  }

  // ── 729 v2：權限錯誤翻成看得懂的中文 ──

  static Object _friendly(Object error) {
    if (error is FirebaseException && error.code == 'permission-denied') {
      return const CloudAccessError('沒有雲端權限：這台裝置還沒加入班級，請到設定輸入班級代碼和加入碼');
    }
    return error;
  }

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } catch (error) {
      final friendly = _friendly(error);
      if (identical(friendly, error)) rethrow;
      throw friendly;
    }
  }

  Stream<T> _guardStream<T>(Stream<T> stream) =>
      stream.handleError((Object error) => throw _friendly(error));

  // ── 729 v2：加入班級（成員登記）──

  /// 這台裝置加入班級：classes/{classId}/members/{uid}。
  /// 已經加入過就直接成功（加入碼可以不填）。成功回傳 null，失敗回傳錯誤文字。
  Future<String?> joinClass(String classId, String joinKey) async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) return 'Firebase 尚未初始化';
    if (id.isEmpty) return '請先輸入班級代碼';
    try {
      final user = await _ensureAuthenticatedUser();
      final ref = _classes(db).doc(id).collection('members').doc(user.uid);
      final existing = await ref.get();
      if (existing.exists) return null;
      final key = joinKey.trim();
      if (key.isEmpty) return '這台裝置還沒加入班級「$id」，請輸入加入碼';
      await ref.set({
        'joinKey': key,
        'joinedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } on FirebaseException catch (error) {
      if (error.code == 'permission-denied') return '加入失敗：加入碼錯誤';
      return '加入失敗：${error.message ?? error.code}';
    } catch (error) {
      return '加入失敗：$error';
    }
  }

  Map<String, dynamic> _publicData(Map<String, dynamic> data) {
    final publicData = <String, dynamic>{
      'version': data['version'] ?? 1,
      'reminders': data['reminders'] ?? <dynamic>[],
      'seats': data['seats'] ?? <dynamic>[],
      'diaryEntries': data['diaryEntries'] ?? <dynamic>[],
      'scheduleEntries': data['scheduleEntries'] ?? <dynamic>[],
      'timePeriods': data['timePeriods'] ?? <dynamic>[],
      'teacherNotice': data['teacherNotice'],
      'punishments': data['punishments'] ?? <dynamic>[],
      if (data['materialFolders'] is List) 'materialFolders': data['materialFolders'],
      if (data['materialOpenDelay'] is num) 'materialOpenDelay': data['materialOpenDelay'],
      if (data['chromeProfiles'] is List) 'chromeProfiles': data['chromeProfiles'],
      if (data['policyText'] is String) 'policyText': data['policyText'],
      'seatScores': seatScoresOf(data['seats']),
      'rewards': data['rewards'] ?? <dynamic>[],
      'autoNotices': data['autoNotices'] ?? <dynamic>[],
      'lateThreshold': data['lateThreshold'] ?? '07:30',
      'testNow': data['testNow'],
      if (data['bigScreenExitPinVerifier'] is String &&
          (data['bigScreenExitPinVerifier'] as String).isNotEmpty)
        'bigScreenExitPinVerifier': data['bigScreenExitPinVerifier'],
      if (data['officerPinVerifier'] is String && (data['officerPinVerifier'] as String).isNotEmpty)
        'officerPinVerifier': data['officerPinVerifier'],
      // 教師端/後台需要知道精確簽到時間；公開資料仍保留今日簽到狀態，並維持實際打卡時間。
      'attendanceToday': _publicAttendanceToday(data['attendanceRecords']),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    return publicData;
  }

  /// 章數／國文分數另外存成 seatScores：{座號: {score, chineseScore}}。
  /// 用 merge 寫入時只會改到有變的那幾位同學，大屏和教師後台同時改也不會互相蓋掉。
  static Map<String, dynamic> seatScoresOf(dynamic seats) {
    final result = <String, dynamic>{};
    if (seats is! List) return result;
    for (final e in seats.whereType<Map>()) {
      final number = '${e['number'] ?? ''}'.trim();
      if (number.isEmpty) continue;
      result[number] = <String, dynamic>{
        'score': (e['score'] as num?)?.toInt() ?? 0,
        'chineseScore': (e['chineseScore'] as num?)?.toInt() ?? 0,
      };
    }
    return result;
  }

  static List<Map<String, dynamic>> publicAttendanceToday(dynamic raw) => _publicAttendanceTodayOf(raw);

  List<Map<String, dynamic>> _publicAttendanceToday(dynamic raw) => _publicAttendanceTodayOf(raw);

  static List<Map<String, dynamic>> _publicAttendanceTodayOf(dynamic raw) {
    final today = DateTime.now();
    final dateKey =
        '${today.year.toString().padLeft(4, '0')}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    if (raw is! List) return <Map<String, dynamic>>[];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((e) => (e['date'] as String? ?? '') == dateKey)
        .map((e) => <String, dynamic>{
              'studentNumber': e['studentNumber'] as String? ?? '',
              'studentName': e['studentName'] as String? ?? '',
              'date': e['date'] as String? ?? dateKey,
              'time': e['time'] as String? ?? '',
              'late': e['late'] as bool? ?? false,
            })
        .toList();
  }

  Future<void> pushPublicState(
      String classId, Map<String, dynamic> data) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    await _ensureWriteUser();
    await _classes(db).doc(id).set(_publicData(data), SetOptions(merge: true));
  });

  String _normalizeClassId(String value) {
    final trimmed = value.trim();
    return trimmed;
  }

  Future<void> pushPublicDiary(
      String classId, Map<String, dynamic> data) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    await _ensureWriteUser();
    await _classes(db).doc(id).set({
      'diaryEntries': data['diaryEntries'] ?? <dynamic>[],
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  });

  Future<void> pushState(String classId, Map<String, dynamic> data) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    await _ensureWriteUser();

    // 公開資料使用 merge，避免大屏簽到更新把其他欄位覆蓋掉。
    await _classes(db).doc(id).set(_publicData(data), SetOptions(merge: true));
    final privateData = await _splitAndWriteShards(
        db, id, Map<String, dynamic>.from(data)..remove('testNow'));
    final existingPrivate =
        (await _classes(db).doc(id).collection('private').doc('state').get())
                .data() ??
            {};
    final mergedPrivate = mergePrivateState(
      existing: existingPrivate,
      incoming: {
        ...privateData,
        'updatedAt': FieldValue.serverTimestamp(),
      },
    );
    // 舊版留在 private/state 的大欄位已經搬到 records，這裡不要再寫回去
    for (final f in shardedFields) {
      mergedPrivate[f] = FieldValue.delete();
    }
    await _classes(db)
        .doc(id)
        .collection('private')
        .doc('state')
        .set(mergedPrivate, SetOptions(merge: true));
  });

  /// 只寫入有變的公開欄位（merge），沒改到的欄位不會被這台裝置的舊資料蓋掉
  Future<void> pushPublicFields(String classId, Map<String, dynamic> fields) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    if (fields.isEmpty) return;
    await _ensureWriteUser();
    await _classes(db).doc(id).set({
      ...fields,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  });

  /// 只寫入有變的教師私有欄位（merge）
  Future<void> pushPrivateFields(String classId, Map<String, dynamic> fields) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    if (fields.isEmpty) return;
    await _ensureWriteUser();
    final rest = await _splitAndWriteShards(db, id, fields);
    if (rest.isEmpty) return;
    await _classes(db).doc(id).collection('private').doc('state').set({
      ...rest,
      'teacherPassword': FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  });

  Future<void> pushAttendanceToday(
      String classId, Map<String, dynamic> data) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    await _ensureWriteUser();
    final classRef = _classes(db).doc(id);
    await classRef.set({
      'attendanceToday': _publicAttendanceToday(data['attendanceRecords']),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    final privateRef = classRef.collection('private').doc('state');
    final existing = _assemble(
        (await privateRef.get()).data() ?? <String, dynamic>{}, await _loadShards(db, id));
    final mergedRecords = <String, Map<String, dynamic>>{};
    for (final record in (existing['attendanceRecords'] as List? ?? [])) {
      if (record is! Map) continue;
      final value = Map<String, dynamic>.from(record);
      final key = '${value['studentNumber'] ?? ''}|${value['date'] ?? ''}';
      if (key != '|') mergedRecords[key] = value;
    }
    for (final record in (data['attendanceRecords'] as List? ?? [])) {
      if (record is! Map) continue;
      final value = Map<String, dynamic>.from(record);
      final key = '${value['studentNumber'] ?? ''}|${value['date'] ?? ''}';
      if (key != '|') mergedRecords[key] = value;
    }
    await _writeShardedField(db, id, 'attendanceRecords', mergedRecords.values.toList());
  });

  Future<Map<String, dynamic>?> fetchState(String classId) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');

    await _ensureAuthenticatedUser();
    final privateSnapshot =
        await _classes(db).doc(id).collection('private').doc('state').get();
    final shards = await _loadShards(db, id);
    if (privateSnapshot.exists || shards.isNotEmpty) {
      return _assemble(privateSnapshot.data() ?? <String, dynamic>{}, shards);
    }

    // 相容舊版：如果以前只有 classes/{classId}，仍可讀取舊的整包資料。
    final publicSnapshot = await _classes(db).doc(id).get();
    return publicSnapshot.data();
  });

  Stream<Map<String, dynamic>?> watchPrivateState(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser())
        .asyncExpand((_) => _watchPrivateAssembled(db, id)));
  }

  /// 同時監聽 private/state 和 records（月份文件），兩邊都到齊才組成完整資料送出
  Stream<Map<String, dynamic>?> _watchPrivateAssembled(FirebaseFirestore db, String id) {
    late final StreamController<Map<String, dynamic>?> controller;
    StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? stateSub;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? shardSub;
    var gotState = false;
    Map<String, dynamic>? state;
    List<QueryDocumentSnapshot<Map<String, dynamic>>>? shards;
    void emit() {
      if (!gotState || shards == null || controller.isClosed) return;
      if (state == null && shards!.isEmpty) {
        controller.add(null);
      } else {
        controller.add(_assemble(state ?? <String, dynamic>{}, shards!));
      }
    }

    controller = StreamController<Map<String, dynamic>?>(
      onListen: () {
        stateSub = _classes(db)
            .doc(id)
            .collection('private')
            .doc('state')
            .snapshots(includeMetadataChanges: true)
            .listen((doc) {
          gotState = true;
          state = doc.data();
          emit();
        }, onError: controller.addError);
        shardSub = _records(db, id).snapshots(includeMetadataChanges: true).listen((snap) {
          // 離線時第一次可能只拿到空的快取，等伺服器回來再說，免得誤以為紀錄被清空
          if (shards == null && snap.metadata.isFromCache && snap.docs.isEmpty) return;
          shards = snap.docs;
          _rememberShards(id, snap.docs);
          emit();
        }, onError: controller.addError);
      },
      onCancel: () async {
        await stateSub?.cancel();
        await shardSub?.cancel();
      },
    );
    return controller.stream;
  }

  Stream<Map<String, dynamic>?> watchState(String classId) =>
      watchPrivateState(classId);

  /// BigScreen 專用的公開即時資料監聽。
  Stream<Map<String, dynamic>?> watchPublicState(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();

    return Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      return _classes(db)
          .doc(id)
          .snapshots(includeMetadataChanges: true)
          .map((doc) => doc.data())
          .handleError((error) {
        debugPrint('[CloudSyncService] watchPublicState error: $error');
        return null;
      });
    });
  }

  Future<void> pushRegistration(
      String classId, Map<String, dynamic> data) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    await _ensureWriteUser();
    final submissionId = data['id'] as String? ??
        DateTime.now().microsecondsSinceEpoch.toString();
    await _classes(db).doc(id).collection('submissions').doc(submissionId).set({
      ...data,
      'source': 'bigscreen',
      'submittedAt': FieldValue.serverTimestamp(),
    });
  });

  Future<void> updateRegistration(
      String classId, String id, Map<String, dynamic> data) => _guard(() async {
    final db = _db;
    final classKey = classId.trim();
    if (db == null || classKey.isEmpty || id.isEmpty) return;
    await _ensureWriteUser();
    try {
      // 用 update：送件匣裡的舊件已經封存（刪掉）的話就不用管，不要再建一份新的
      await _classes(db).doc(classKey).collection('submissions').doc(id).update(data);
    } on FirebaseException catch (error) {
      if (error.code != 'not-found') rethrow;
    }
  });

  Future<void> deleteRegistration(String classId, String id) => _guard(() async {
    final db = _db;
    final classKey = classId.trim();
    if (db == null || classKey.isEmpty || id.isEmpty) return;
    await _ensureWriteUser();
    await _classes(db).doc(classKey).collection('submissions').doc(id).delete();
  });

  // ── 通知：classes/{classId}/events（target = 'teacher' 或 'bigscreen'）──

  Future<void> pushEvent(String classId, {required String target, required String title, String body = ''}) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return;
    await _ensureWriteUser();
    final now = DateTime.now().millisecondsSinceEpoch;
    await _classes(db).doc(id).collection('events').doc('${now}_$target').set({
      'target': target,
      'title': title,
      'body': body,
      'at': now,
    });
  });

  Stream<List<Map<String, dynamic>>> watchEvents(String classId, String target) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      return _classes(db)
          .doc(id)
          .collection('events')
          .orderBy('at')
          .limitToLast(200)
          .snapshots()
          .map((s) => s.docs.map((d) => d.data()).where((e) => e['target'] == target).toList().reversed.toList());
    }));
  }

  // ── 教師評分：classes/{classId}/ratings ──

  Future<void> pushRating(String classId, Map<String, dynamic> rating) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return;
    await _ensureWriteUser();
    await _classes(db).doc(id).collection('ratings').doc(rating['id'] as String).set(rating);
  });

  Stream<List<Map<String, dynamic>>> watchRatings(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      return _classes(db)
          .doc(id)
          .collection('ratings')
          .orderBy('at', descending: true)
          .limit(500)
          .snapshots()
          .map((s) => s.docs.map((d) => d.data()).toList());
    }));
  }

  Future<void> deleteRating(String classId, String ratingId) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return;
    await _ensureWriteUser();
    await _classes(db).doc(id).collection('ratings').doc(ratingId).delete();
  });

  // ── 詢問（大屏 ↔ 教師聊天）：classes/{classId}/chat ──

  Future<void> pushChatMessage(String classId, {required String from, required String text}) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');
    await _ensureWriteUser();
    final now = DateTime.now().millisecondsSinceEpoch;
    final msgId = '${now}_$from';
    await _classes(db).doc(id).collection('chat').doc(msgId).set({
      'id': msgId,
      'from': from,
      'text': text,
      'at': now,
    });
  });

  Stream<List<Map<String, dynamic>>> watchChat(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      return _classes(db)
          .doc(id)
          .collection('chat')
          .orderBy('at')
          .limitToLast(300)
          .snapshots()
          .map((snapshot) => snapshot.docs.map((doc) => doc.data()).toList());
    }));
  }

  Future<void> clearChat(String classId) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return;
    await _ensureWriteUser();
    final docs = await _classes(db).doc(id).collection('chat').get();
    final batch = db.batch();
    for (final d in docs.docs) {
      batch.delete(d.reference);
    }
    await batch.commit();
  });

  /// 送件匣只看最近幾天
  static const registrationWindow = Duration(days: 30);

  /// 729 v2：封存送件匣。超過 30 天、而且已經收進教師紀錄（keepIds）的送件刪掉，
  /// 一次最多處理 300 件。回傳刪掉幾件。
  Future<int> archiveOldRegistrations(String classId, Set<String> keepIds) => _guard(() async {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty || keepIds.isEmpty) return 0;
    await _ensureWriteUser();
    final before = Timestamp.fromDate(DateTime.now().subtract(registrationWindow));
    final snap = await _classes(db)
        .doc(id)
        .collection('submissions')
        .where('submittedAt', isLessThan: before)
        .limit(300)
        .get();
    final batch = db.batch();
    var count = 0;
    for (final doc in snap.docs) {
      final recordId = doc.data()['id'] as String? ?? doc.id;
      if (!keepIds.contains(recordId)) continue;
      batch.delete(doc.reference);
      count++;
    }
    if (count > 0) await batch.commit();
    return count;
  });

  Stream<List<Map<String, dynamic>>> watchRegistrations(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      // 729 v2：只看最近 30 天的送件（更早的早就收進教師的紀錄了），不要每次讀全部
      final since = Timestamp.fromDate(DateTime.now().subtract(registrationWindow));
      return _classes(db)
          .doc(id)
          .collection('submissions')
          .where('submittedAt', isGreaterThan: since)
          .snapshots()
          .map((snapshot) => snapshot.docs.map((doc) => doc.data()).toList());
    }));
  }
}
