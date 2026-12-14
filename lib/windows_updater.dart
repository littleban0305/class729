// Windows 自動更新（729 v2.1，不用 PowerShell）：
// 1. 讀 GitHub Releases 的 version.txt，有新版就把 729.zip 下載到「下載\729更新」（舊的 zip 先刪掉）
// 2. 軟體自己在背景解壓到「下載\729更新\新版」，確認裡面有 class_729.exe（這時候還可以繼續用）
// 3. 畫面右下角出現「重新啟動並更新」，按了才更新：
//    打開「新版」資料夾裡的 class_729.exe --apply-update，自己關掉；
//    新版等舊版關掉後，把自己複製到原本的資料夾，再從原本的位置打開 729
// 4. 失敗的話下次打開會顯示原因，可以手動把「下載\729更新」裡的 zip 解壓縮蓋過去
// 紀錄檔：729 資料夾裡的 729_update_log.txt
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// 放更新檔的公開 repo（Releases 裡要有 729.zip）
const kUpdateRepo = 'littleban0305/class729-updater';

/// Releases 裡的檔名（pack.bat 會一起上傳）
const kUpdateZip = '729.zip';
const kUpdateVersionFile = 'version.txt';

/// 程式檔名
const kExeName = 'class_729.exe';

/// 729 v2：用 github.com 的「latest/download」網址抓檔案，不走 GitHub API，
/// 所以不會有「同一個網路每小時只能 60 次」的限制（學校大家共用網路也沒關係）
String _latestDownloadUrl(String file) => 'https://github.com/$kUpdateRepo/releases/latest/download/$file';

/// 讀最新版的版本號：先讀 version.txt；舊的 Release 沒有 version.txt 才退回 GitHub API
Future<({String tag, String zipUrl})?> _latestRelease() async {
  try {
    final res = await http.get(Uri.parse(_latestDownloadUrl(kUpdateVersionFile))).timeout(const Duration(seconds: 15));
    if (res.statusCode == 200) {
      final tag = res.body.trim();
      if (tag.isNotEmpty && tag.length < 40) return (tag: tag, zipUrl: _latestDownloadUrl(kUpdateZip));
    }
  } catch (_) {}
  final res = await http
      .get(Uri.parse('https://api.github.com/repos/$kUpdateRepo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'})
      .timeout(const Duration(seconds: 15));
  if (res.statusCode != 200) return null;
  final json = jsonDecode(res.body) as Map<String, dynamic>;
  final tag = (json['tag_name'] ?? '').toString();
  final assets = (json['assets'] as List? ?? []).whereType<Map>();
  final asset = assets.firstWhere(
    (a) => (a['name'] ?? '').toString().toLowerCase().endsWith('.zip'),
    orElse: () => const {},
  );
  return (tag: tag, zipUrl: (asset['browser_download_url'] ?? '').toString());
}

/// 畫面下方顯示的更新狀態（null = 不顯示）
final windowsUpdateStatus = ValueNotifier<String?>(null);

/// 新版已經下載、解壓好（值 = 版本號）：畫面右下角顯示「重新啟動並更新」
final windowsUpdateReady = ValueNotifier<String?>(null);

bool _running = false;

/// 更新前要先做的事（main.dart 設成「把還沒存完／還沒推上雲端的修改存完」），最多等 8 秒
Future<void> Function()? beforeUpdateRestart;

/// 版本比較：1.0.1+3 → [1, 0, 1, 3]
List<int> _parse(String v) {
  final clean = v.trim().replaceFirst(RegExp(r'^[vV]'), '');
  final main = clean.split('+');
  final nums = main.first.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  while (nums.length < 3) {
    nums.add(0);
  }
  nums.add(main.length > 1 ? int.tryParse(main[1]) ?? 0 : 0);
  return nums;
}

bool isNewer(String latest, String current) {
  final a = _parse(latest), b = _parse(current);
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

/// 「下載\729更新」資料夾
String get updateFolder {
  final home = Platform.environment['USERPROFILE'] ?? Directory.systemTemp.path;
  return '$home\\Downloads\\729更新';
}

String get _stageDir => '$updateFolder\\新版';
File get _readyFile => File('$updateFolder\\ready.txt');
File get _failFile => File('$updateFolder\\更新失敗.txt');
String _zipPathFor(String tag) => '$updateFolder\\729-${tag.replaceAll(RegExp(r'[^0-9A-Za-z.+_-]'), '_')}.zip';

/// 在背景解壓（不卡畫面）
Future<void> _extractZip(List<String> p) => extractFileToDisk(p[0], p[1]);

/// 已經解壓好的新版是哪一版（沒有就 null）
Future<String?> _stagedTag() async {
  try {
    if (!await _readyFile.exists()) return null;
    if (!await File('$_stageDir\\$kExeName').exists()) return null;
    final t = (await _readyFile.readAsString()).trim();
    return t.isEmpty ? null : t;
  } catch (_) {
    return null;
  }
}

/// 清掉解壓好的新版（zip 留著，自動更新失敗時可以手動解壓）
Future<void> _cleanupStage() async {
  try {
    if (await _readyFile.exists()) await _readyFile.delete();
  } catch (_) {}
  try {
    final d = Directory(_stageDir);
    if (await d.exists()) await d.delete(recursive: true);
  } catch (_) {}
}

/// 上次更新失敗：在畫面下方顯示原因（20 秒）
Future<void> _reportLastFailure() async {
  try {
    final f = _failFile;
    if (!await f.exists()) return;
    final text = (await f.readAsString()).trim();
    await f.delete();
    final msg = '上次更新失敗：$text\n可以把「下載\\729更新」裡的 zip 解壓縮，蓋過 729 的資料夾';
    windowsUpdateStatus.value = msg;
    Future<void>.delayed(const Duration(seconds: 20), () {
      if (windowsUpdateStatus.value == msg) windowsUpdateStatus.value = null;
    });
  } catch (_) {}
}

/// 檢查更新：有新版就下載、解壓好，畫面右下角出現「重新啟動並更新」（不會自己關掉）。
/// 回傳給「檢查更新」按鈕顯示的訊息。
Future<String> checkWindowsUpdate({bool manual = false}) async {
  if (kIsWeb || !Platform.isWindows) return '只有 Windows 版支援自動更新';
  if (kDebugMode && !manual) return '除錯模式不自動更新';
  if (_running) return '正在更新中';
  _running = true;
  try {
    final info = await PackageInfo.fromPlatform();
    final current = '${info.version}+${info.buildNumber}';
    await _reportLastFailure();

    // 之前已經下載、解壓好的新版
    final staged = await _stagedTag();
    if (staged != null && isNewer(staged, current)) {
      windowsUpdateReady.value = staged;
      return '新版 $staged 已準備好，按右下角「重新啟動並更新」';
    }
    // 已經更新完（或是舊的），清掉
    if (staged != null || await Directory(_stageDir).exists()) await _cleanupStage();

    final latest = await _latestRelease();
    if (latest == null) return '檢查更新失敗（連不到 GitHub）';
    final tag = latest.tag;
    if (!isNewer(tag, current)) return '已經是最新版（$current）';
    final url = latest.zipUrl;
    if (url.isEmpty) return '最新版 $tag 沒有附上 zip 檔';

    // 1. 下載到「下載\729更新」，舊的 zip 先刪掉
    final root = Directory(updateFolder);
    await root.create(recursive: true);
    await for (final e in root.list()) {
      if (e is File && e.path.toLowerCase().endsWith('.zip')) {
        try {
          await e.delete();
        } catch (_) {}
      }
    }
    windowsUpdateStatus.value = '發現新版本 $tag，正在下載…';
    final zip = File(_zipPathFor(tag));
    final client = http.Client();
    try {
      final dl = await client.send(http.Request('GET', Uri.parse(url)));
      if (dl.statusCode != 200) {
        windowsUpdateStatus.value = null;
        return '下載失敗（HTTP ${dl.statusCode}）';
      }
      final total = dl.contentLength ?? 0;
      var got = 0;
      final sink = zip.openWrite();
      try {
        await for (final chunk in dl.stream) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) {
            windowsUpdateStatus.value = '正在下載新版本 $tag…${(got * 100 / total).floor()}%';
          }
        }
      } finally {
        await sink.close();
      }
      // 下載不完整就不要更新（避免裝到壞掉的檔案）
      if ((total > 0 && got != total) || got < 1024 * 1024) {
        windowsUpdateStatus.value = null;
        return '下載不完整（$got / $total），這次先不更新';
      }
    } finally {
      client.close();
    }

    // 2. 在背景解壓到「新版」資料夾，確認有 exe
    windowsUpdateStatus.value = '下載完成，正在解壓縮…';
    await _cleanupStage();
    await compute(_extractZip, [zip.path, _stageDir]);
    if (!await File('$_stageDir\\$kExeName').exists()) {
      windowsUpdateStatus.value = null;
      return '新版 zip 裡沒有 $kExeName，這次先不更新';
    }
    await _readyFile.writeAsString(tag);

    // 3. 等使用者按「重新啟動並更新」
    windowsUpdateStatus.value = null;
    windowsUpdateReady.value = tag;
    return '新版 $tag 已準備好，按右下角「重新啟動並更新」';
  } catch (e) {
    windowsUpdateStatus.value = null;
    return '檢查更新失敗：$e';
  } finally {
    _running = false;
  }
}

/// 按「重新啟動並更新」：存檔 → 打開新版的 exe 來換檔案 → 自己關掉
Future<void> applyWindowsUpdate() async {
  final tag = windowsUpdateReady.value;
  if (tag == null) return;
  final newExe = '$_stageDir\\$kExeName';
  if (!File(newExe).existsSync()) {
    windowsUpdateReady.value = null;
    windowsUpdateStatus.value = '找不到解壓好的新版，請重新檢查更新';
    return;
  }
  windowsUpdateStatus.value = '正在存檔，即將重新啟動並更新到 $tag…';
  final flush = beforeUpdateRestart;
  if (flush != null) {
    try {
      await flush().timeout(const Duration(seconds: 8));
    } catch (_) {}
  }
  final appDir = File(Platform.resolvedExecutable).parent.path;
  try {
    await Process.start(
      newExe,
      ['--apply-update', '--target=$appDir', '--wait-pid=$pid', '--tag=$tag'],
      workingDirectory: _stageDir,
      mode: ProcessStartMode.detached,
    );
  } catch (e) {
    windowsUpdateStatus.value = '更新程式開不起來：$e\n可以手動把「下載\\729更新」裡的 zip 解壓縮，蓋過 729 的資料夾';
    return;
  }
  exit(0);
}

/// 新版的 exe 用 --apply-update 打開時跑這個（不開視窗）：
/// 等舊版關掉 → 把自己這個資料夾的檔案複製到原本的資料夾 → 從原本的位置打開 729
Future<void> runApplyUpdate(List<String> args) async {
  String arg(String name) {
    final prefix = '--$name=';
    for (final a in args) {
      if (a.startsWith(prefix)) return a.substring(prefix.length);
    }
    return '';
  }

  final target = arg('target');
  final waitPid = int.tryParse(arg('wait-pid')) ?? 0;
  final tag = arg('tag');
  final logFile = File('$target\\729_update_log.txt');
  void log(String m) {
    try {
      logFile.writeAsStringSync('${DateTime.now().toString().substring(0, 19)}  $m\r\n',
          mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  try {
    if (target.isEmpty || !Directory(target).existsSync()) throw '找不到原本的資料夾：$target';
    log('開始更新到 $tag');
    // 1. 等舊版關掉（最多 30 秒）
    for (var i = 0; i < 60 && waitPid > 0 && await _isRunning(waitPid); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    await Future<void>.delayed(const Duration(milliseconds: 800));
    log('舊版已關閉，開始覆蓋檔案');
    // 2. 把新版資料夾的檔案全部複製過去（被占用就重試，最多 10 秒）
    final src = File(Platform.resolvedExecutable).parent;
    final base = src.path;
    var count = 0;
    for (final e in src.listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = e.path.substring(base.length + 1);
      final dest = File('$target\\$rel');
      dest.parent.createSync(recursive: true);
      for (var i = 0;; i++) {
        try {
          e.copySync(dest.path);
          break;
        } catch (err) {
          if (i >= 20) throw '複製 $rel 失敗：$err';
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
      count++;
    }
    log('覆蓋完成，共 $count 個檔案');
  } catch (e) {
    log('更新失敗：$e');
    try {
      Directory(updateFolder).createSync(recursive: true);
      _failFile.writeAsStringSync('$e');
    } catch (_) {}
  }
  // 3. 從原本的位置打開 729（更新失敗也會打開舊版，不會整個不見）
  try {
    await Process.start('$target\\$kExeName', [], workingDirectory: target, mode: ProcessStartMode.detached);
    log('已重新打開 729');
  } catch (e) {
    log('重新打開失敗：$e');
  }
  exit(0);
}

/// 某個 pid 的程式還在不在
Future<bool> _isRunning(int id) async {
  try {
    final r = await Process.run('tasklist', ['/FI', 'PID eq $id', '/NH']);
    return r.stdout.toString().contains(' $id ');
  } catch (_) {
    return false;
  }
}
