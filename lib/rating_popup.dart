// 教師評分小視窗（另外開一個程式視窗，不動到大屏主視窗）
//
// 大屏主程式在下課時用「同一個 exe ＋ --rating」再開一個小視窗：
//   class_app.exe --rating --out=<結果檔> --subject=<科目>
// 小視窗出現在螢幕右下角：先浮出圓形 App 圖示，再從圓形左邊滑出圓角卡片，上面有五顆星。
// 老師先按星星選分數（可以重選），LOGO 變成勾勾；按勾勾才送出：圓形填滿綠色、把星數寫進結果檔、卡片收回、視窗關掉。
// 主程式等小視窗結束後讀結果檔，再自己把評分送上雲端（小視窗不用登入雲端）。
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

/// 主程式用：打開評分小視窗，等老師按完。回傳 1～5 顆星；沒評分或開不起來回傳 null。
/// [started] 會在小視窗成功開起來時呼叫（開不起來就不會呼叫，主程式可以改用舊的畫面）。
Future<int?> openRatingPopup({required String subject, void Function()? started}) async {
  final dir = await Directory.systemTemp.createTemp('class_app_rating_');
  final out = File('${dir.path}${Platform.pathSeparator}result.txt');
  try {
    final process = await Process.start(
      Platform.resolvedExecutable,
      ['--rating', '--out=${out.path}', '--subject=$subject'],
    );
    started?.call();
    // 小視窗不會輸出東西，但還是要把輸出讀掉，免得卡住
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    await process.exitCode;
    if (!await out.exists()) return null;
    final stars = int.tryParse((await out.readAsString()).trim());
    return stars != null && stars >= 1 && stars <= 5 ? stars : null;
  } finally {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }
}

/// 小視窗的進入點（main() 看到 --rating 就跑這個，不初始化 Firebase、不讀資料）
Future<void> runRatingPopup(List<String> args) async {
  String arg(String name) {
    final prefix = '--$name=';
    final hit = args.where((a) => a.startsWith(prefix));
    return hit.isEmpty ? '' : hit.first.substring(prefix.length);
  }

  final outPath = arg('out');
  final subject = arg('subject');
  await windowManager.ensureInitialized();
  const size = Size(_RatingPopupState.windowWidth, _RatingPopupState.windowHeight);
  const options = WindowOptions(
    size: size,
    minimumSize: size,
    maximumSize: size,
    title: '課堂評分',
    backgroundColor: Colors.transparent,
    skipTaskbar: true,
    alwaysOnTop: true,
    titleBarStyle: TitleBarStyle.hidden,
  );
  await windowManager.waitUntilReadyToShow(options, () async {
    await windowManager.setAsFrameless();
    await windowManager.setBackgroundColor(Colors.transparent);
    await windowManager.setResizable(false);
    await windowManager.setAlignment(Alignment.bottomRight);
    await windowManager.show();
    await windowManager.setAlwaysOnTop(true);
  });

  Future<void> finish(int stars) async {
    if (outPath.isNotEmpty) {
      try {
        await File(outPath).writeAsString('$stars');
      } catch (_) {}
    }
    exit(0);
  }

  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    color: Colors.transparent,
    theme: ThemeData(fontFamily: 'Class729Rounded', useMaterial3: true),
    home: Scaffold(
      backgroundColor: Colors.transparent,
      body: _RatingPopup(subject: subject, onDone: finish),
    ),
  ));
}

class _RatingPopup extends StatefulWidget {
  final String subject;
  final Future<void> Function(int stars) onDone;
  const _RatingPopup({required this.subject, required this.onDone});

  @override
  State<_RatingPopup> createState() => _RatingPopupState();
}

class _RatingPopupState extends State<_RatingPopup> with TickerProviderStateMixin {
  static const windowWidth = 600.0;
  static const windowHeight = 150.0;
  static const _circle = 92.0;
  static const _cardHeight = 84.0;
  static const _margin = 20.0;

  /// 圓形圖示浮出（由下往上＋放大）
  late final AnimationController _iconIn =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 420));

  /// 卡片從圓形左邊滑出
  late final AnimationController _cardOut =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 380));

  /// 按勾勾送出：圓形從中間填滿綠色
  late final AnimationController _fill =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 450));

  static const _green = Color(0xFF2BB673);

  int _stars = 0;
  int _hover = 0;
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    unawaited(_show());
  }

  @override
  void dispose() {
    _iconIn.dispose();
    _cardOut.dispose();
    _fill.dispose();
    super.dispose();
  }

  Future<void> _show() async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await _iconIn.forward();
    await _cardOut.forward();
  }

  /// 按星星：只選分數，不會馬上送出（可以重選）；選了之後 LOGO 變成勾勾
  void _select(int stars) {
    if (_sent) return;
    setState(() {
      _stars = stars;
      _hover = 0;
    });
  }

  /// 按勾勾：送出 → 圓形填滿綠色 → 收回去
  Future<void> _confirm() async {
    if (_sent || _stars == 0) return;
    setState(() {
      _sent = true;
      _hover = 0;
    });
    await _fill.forward();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await _cardOut.reverse();
    await _iconIn.reverse();
    await widget.onDone(_stars);
  }

  @override
  Widget build(BuildContext context) {
    final shown = _hover > 0 && !_sent ? _hover : _stars;
    return GestureDetector(
      // 拖空白處可以移動小視窗
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      child: Stack(
        children: [
          // 卡片：在圓形後面，從圓形的中心往左滑出
          Positioned(
            right: _margin + _circle / 2,
            bottom: _margin + (_circle - _cardHeight) / 2,
            child: AnimatedBuilder(
              animation: _cardOut,
              builder: (context, child) {
                final t = Curves.easeOutCubic.transform(_cardOut.value);
                return ClipRect(
                  child: Align(
                    alignment: Alignment.centerRight,
                    widthFactor: t,
                    child: Opacity(opacity: t.clamp(0.0, 1.0), child: child),
                  ),
                );
              },
              child: _card(shown),
            ),
          ),
          // 圓形 App 圖示
          Positioned(
            right: _margin,
            bottom: _margin,
            child: AnimatedBuilder(
              animation: _iconIn,
              builder: (context, child) {
                final t = Curves.easeOutBack.transform(_iconIn.value);
                return Opacity(
                  opacity: _iconIn.value.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, (1 - _iconIn.value) * 40),
                    child: Transform.scale(scale: 0.6 + 0.4 * t, child: child),
                  ),
                );
              },
              child: GestureDetector(
                onTap: _confirm,
                child: MouseRegion(
                  cursor: _stars > 0 && !_sent ? SystemMouseCursors.click : SystemMouseCursors.basic,
                  child: _circleButton(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 圓形：還沒選星星 = LOGO；選了 = 白底綠勾勾；按下去 = 綠色從中間填滿、勾勾變白
  Widget _circleButton() {
    final picked = _stars > 0;
    return Container(
                width: _circle,
                height: _circle,
                // LOGO 占滿整個圓形，外框畫在圖片上面
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 4))],
                ),
                foregroundDecoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF272343), width: 2),
                ),
                child: ClipOval(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.asset('assets/app_icon_729.png', fit: BoxFit.cover),
                      AnimatedOpacity(
                        opacity: picked ? 1 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: const ColoredBox(color: Colors.white),
                      ),
                      AnimatedBuilder(
                        animation: _fill,
                        builder: (context, _) => Transform.scale(
                          scale: Curves.easeOutCubic.transform(_fill.value),
                          child: const DecoratedBox(
                            decoration: BoxDecoration(shape: BoxShape.circle, color: _green),
                          ),
                        ),
                      ),
                      Center(
                        child: AnimatedScale(
                          scale: picked ? 1 : 0,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutBack,
                          child: AnimatedBuilder(
                            animation: _fill,
                            builder: (context, _) => Icon(
                              Icons.check_rounded,
                              size: 60,
                              color: Color.lerp(_green, Colors.white, _fill.value),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _card(int shown) {
    // 寬度跟著星星走（左右不留太多空白）；右邊接在圓形後面，不要圓角
    return Container(
      height: _cardHeight,
      padding: const EdgeInsets.only(left: 18, right: _circle / 2 + 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(_cardHeight / 2)),
        border: Border.all(color: const Color(0xFF272343), width: 2),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 4))],
      ),
      // 只顯示五顆星（不顯示文字）
      alignment: Alignment.center,
      child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 1; i <= 5; i++)
                MouseRegion(
                  cursor: _sent ? SystemMouseCursors.basic : SystemMouseCursors.click,
                  // 只有滑鼠才有預覽；觸控直接按
                  onEnter: (e) {
                    if (e.kind == PointerDeviceKind.mouse && !_sent) setState(() => _hover = i);
                  },
                  onExit: (_) {
                    if (_hover != 0) setState(() => _hover = 0);
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _select(i),
                    child: AnimatedScale(
                      scale: i <= shown ? 1.12 : 1,
                      duration: const Duration(milliseconds: 140),
                      child: Icon(
                        i <= shown ? Icons.star_rounded : Icons.star_outline_rounded,
                        size: 50,
                        color: i <= shown ? const Color(0xFFFFC400) : const Color(0xFFB8B5C8),
                      ),
                    ),
                  ),
                ),
            ],
          ),
    );
  }
}
