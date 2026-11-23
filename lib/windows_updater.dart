// Windows 自動更新：從 GitHub Releases（littleban0305/class729-updater）抓最新版 729.zip，
// 下載後交給一個小 bat 等 app 關掉、解壓蓋過舊檔、再重新打開。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// 放更新檔的公開 repo（Releases 裡要有 729.zip）
const kUpdateRepo = 'littleban0305/class729-updater';

/// 畫面上方顯示的更新狀態（null = 不顯示）
final windowsUpdateStatus = ValueNotifier<String?>(null);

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

/// 檢查並自動更新。回傳給「檢查更新」按鈕顯示的訊息。
Future<String> checkWindowsUpdate({bool manual = false}) async {
  if (kIsWeb || !Platform.isWindows) return '只有 Windows 版支援自動更新';
  if (kDebugMode && !manual) return '除錯模式不自動更新';
  if (_running) return '正在更新中';
  _running = true;
  try {
    final info = await PackageInfo.fromPlatform();
    final current = '${info.version}+${info.buildNumber}';
    final res = await http
        .get(Uri.parse('https://api.github.com/repos/$kUpdateRepo/releases/latest'),
            headers: {'Accept': 'application/vnd.github+json'})
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) return '檢查更新失敗（HTTP ${res.statusCode}）';
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    final tag = (json['tag_name'] ?? '').toString();
    if (!isNewer(tag, current)) return '已經是最新版（$current）';
    final assets = (json['assets'] as List? ?? []).whereType<Map>();
    final asset = assets.firstWhere(
      (a) => (a['name'] ?? '').toString().toLowerCase().endsWith('.zip'),
      orElse: () => const {},
    );
    final url = (asset['browser_download_url'] ?? '').toString();
    if (url.isEmpty) return '最新版 $tag 沒有附上 zip 檔';

    windowsUpdateStatus.value = '發現新版本 $tag，正在下載…';
    final tmp = await Directory.systemTemp.createTemp('729_update_');
    final zip = File('${tmp.path}\\729.zip');
    final dl = await http.Client().send(http.Request('GET', Uri.parse(url)));
    if (dl.statusCode != 200) {
      windowsUpdateStatus.value = null;
      return '下載失敗（HTTP ${dl.statusCode}）';
    }
    final total = dl.contentLength ?? 0;
    var got = 0;
    final sink = zip.openWrite();
    await for (final chunk in dl.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) {
        windowsUpdateStatus.value = '正在下載新版本 $tag…${(got * 100 / total).floor()}%';
      }
    }
    await sink.close();
    // 下載不完整就不要更新（避免裝到壞掉的檔案）
    if ((total > 0 && got != total) || got < 1024 * 1024) {
      windowsUpdateStatus.value = null;
      return '下載不完整（$got / $total），這次先不更新';
    }

    windowsUpdateStatus.value = '下載完成，正在存檔，即將重新啟動並更新…';
    // 先把資料存完、推上雲端，再關掉 app
    final flush = beforeUpdateRestart;
    if (flush != null) {
      try {
        await flush().timeout(const Duration(seconds: 8));
      } catch (_) {}
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    final exe = Platform.resolvedExecutable;
    final appDir = File(exe).parent.path;
    // 用 PowerShell 腳本更新（比 bat 穩：中文路徑不會亂碼、解壓縮快、全程寫紀錄）
    // 紀錄檔：app 資料夾裡的 729_update_log.txt，更新卡住時看它就知道停在哪一步
    final log = '$appDir\\729_update_log.txt';
    String q(String s) => s.replaceAll("'", "''");
    final ps1 = File('${tmp.path}\\update.ps1');
    final script = [
      r"$ErrorActionPreference = 'Stop'",
      "\$log = '${q(log)}'",
      r"function Log($m) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m) -Encoding UTF8 }",
      "try {",
      "  Log '開始更新到 $tag'",
      "  \$exe = '${q(exe)}'",
      "  \$stage = '${q('${tmp.path}\\new')}'",
      // 1. 先解壓到暫存資料夾：zip 有問題就直接放棄，app 資料夾完全不會被動到
      r"  Add-Type -AssemblyName System.IO.Compression",
      r"  Add-Type -AssemblyName System.IO.Compression.FileSystem",
      "  \$zip = [System.IO.Compression.ZipFile]::OpenRead('${q(zip.path)}')",
      r"  $n = 0",
      r"  try {",
      r"    foreach ($e in $zip.Entries) {",
      r"      $rel = $e.FullName -replace '/', '\'",
      r"      if ($rel.EndsWith('\')) { continue }",
      r"      $target = Join-Path $stage $rel",
      r"      $dir = Split-Path $target -Parent",
      r"      if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }",
      r"      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true)",
      r"      $n++",
      r"    }",
      r"  } finally { $zip.Dispose() }",
      r"  if (-not (Test-Path -LiteralPath (Join-Path $stage 'class_729.exe'))) { throw '新版 zip 裡沒有 class_729.exe' }",
      "  Log (\"解壓到暫存資料夾完成，共 \" + \$n + \" 個檔案\")",
      // 2. 等舊的 app 關掉（這個視窗，還有同一個資料夾開著的其他 729，最多 30 秒）
      "  try { Wait-Process -Id $pid -Timeout 30 -ErrorAction SilentlyContinue } catch {}",
      r"  for ($i = 0; $i -lt 30; $i++) {",
      r"    $others = @(Get-Process -Name 'class_729' -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })",
      r"    if ($others.Count -eq 0) { break }",
      r"    Start-Sleep -Seconds 1",
      r"  }",
      "  Start-Sleep -Milliseconds 800",
      "  Log '舊版已關閉，開始覆蓋檔案'",
      // 3. 蓋過舊檔（同一個資料夾、同一個 class_729.exe，所以桌面捷徑和工作列釘選都不用改）
      "  \$dest = '${q(appDir)}'",
      r"  $m = 0",
      r"  $base = (Get-Item -LiteralPath $stage).FullName.TrimEnd('\')",
      r"  foreach ($f in (Get-ChildItem -LiteralPath $base -Recurse -File)) {",
      r"    $rel = $f.FullName.Substring($base.Length).TrimStart('\')",
      r"    $target = Join-Path $dest $rel",
      r"    $dir = Split-Path $target -Parent",
      r"    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }",
      // 檔案被占用時重試幾次
      r"    for ($i = 0; $i -lt 20; $i++) { try { Copy-Item -LiteralPath $f.FullName -Destination $target -Force; break } catch { if ($i -eq 19) { throw }; Start-Sleep -Milliseconds 500 } }",
      r"    $m++",
      r"  }",
      "  Log (\"覆蓋完成，共 \" + \$m + \" 個檔案\")",
      "  Start-Process -FilePath '${q(exe)}' -WorkingDirectory '${q(appDir)}'",
      "  Log '已重新打開 app'",
      "} catch {",
      r"  Log ('更新失敗：' + $_.Exception.Message)",
      "  Start-Process -FilePath '${q(exe)}' -WorkingDirectory '${q(appDir)}'",
      "}",
    ].join('\r\n');
    // 加 BOM，PowerShell 才會用 UTF-8 讀中文
    await ps1.writeAsString('﻿$script\r\n');
    await Process.start(
      'powershell',
      ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ps1.path],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  } catch (e) {
    windowsUpdateStatus.value = null;
    return '檢查更新失敗：$e';
  } finally {
    _running = false;
  }
}
