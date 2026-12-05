import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../firebase_config_flag.dart';
import 'auth_service.dart';

/// 公開版 v1.0：沒有雲端權限時丟出的錯誤（toString 就是中文說明）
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

  // ── 公開版 v1.0：權限錯誤翻成看得懂的中文 ──

  static Object _friendly(Object error) {
    if (error is FirebaseException && error.code == 'permission-denied') {
      return const CloudAccessError('沒有雲端權限：這台裝置還沒加入班級，或班級方案（Pro／VIP）已到期');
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

  // ── 公開版 v1.0：加入班級（成員登記）和方案 ──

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
      if (error.code == 'permission-denied') {
        return '加入失敗：加入碼錯誤，或班級「$id」沒有有效的 Pro／VIP 方案';
      }
      return '加入失敗：${error.message ?? error.code}';
    } catch (error) {
      return '加入失敗：$error';
    }
  }

  /// 讀取班級方案：plans/{classId}（plan、expiresAt）。沒有權限或沒有資料回傳 null。
  Future<Map<String, dynamic>?> fetchPlan(String classId) async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null || id.isEmpty) return null;
    try {
      await _ensureAuthenticatedUser();
      final snapshot = await db.collection('plans').doc(id).get();
      return snapshot.data();
    } catch (error) {
      debugPrint('[CloudSyncService] fetchPlan failed: $error');
      return null;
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
    final privateData = Map<String, dynamic>.from(data)..remove('testNow');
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
    await _classes(db).doc(id).collection('private').doc('state').set({
      ...fields,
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
    final existing = (await privateRef.get()).data() ?? <String, dynamic>{};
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
    await privateRef.set({
      'attendanceRecords': mergedRecords.values.toList(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  });

  Future<Map<String, dynamic>?> fetchState(String classId) => _guard(() async {
    final db = _db;
    final id = _normalizeClassId(classId);
    if (db == null) throw StateError('Firebase 尚未初始化');
    if (id.isEmpty) throw StateError('請先設定班級代碼');

    await _ensureAuthenticatedUser();
    final privateSnapshot =
        await _classes(db).doc(id).collection('private').doc('state').get();
    if (privateSnapshot.exists) return privateSnapshot.data();

    // 相容舊版：如果以前只有 classes/{classId}，仍可讀取舊的整包資料。
    final publicSnapshot = await _classes(db).doc(id).get();
    return publicSnapshot.data();
  });

  Stream<Map<String, dynamic>?> watchPrivateState(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      return _classes(db)
          .doc(id)
          .collection('private')
          .doc('state')
          .snapshots(includeMetadataChanges: true)
          .map((doc) => doc.data());
    }));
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
    await _classes(db)
        .doc(classKey)
        .collection('submissions')
        .doc(id)
        .set(data, SetOptions(merge: true));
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

  Stream<List<Map<String, dynamic>>> watchRegistrations(String classId) {
    final db = _db;
    final id = classId.trim();
    if (db == null || id.isEmpty) return const Stream.empty();
    return _guardStream(Stream.fromFuture(_ensureAuthenticatedUser()).asyncExpand((_) {
      return _classes(db).doc(id).collection('submissions').snapshots().map(
            (snapshot) => snapshot.docs.map((doc) => doc.data()).toList(),
          );
    }));
  }
}
