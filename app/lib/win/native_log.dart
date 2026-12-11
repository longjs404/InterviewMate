import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Windows：识别库（sherpa-onnx）等原生组件把出错原因写到 stderr，而双击打开的图形界面程序没有 stderr，
/// 原因就丢了。启动时把 stderr 接到 logs/native.log，出错时从里面取出原因显示给用户。
/// 必须在第一次加载这些 DLL 之前调用（DLL 自带的 C 运行库在加载时记下 stderr 指向哪里）。
class NativeLog {
  NativeLog._();

  /// 日志文件路径；没有接上时为 null。
  static String? path;

  static void start(String logsDir, {bool force = false}) {
    if (!Platform.isWindows || path != null) return;
    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final getStd = k32.lookupFunction<IntPtr Function(Uint32), int Function(int)>('GetStdHandle');
      final setStd = k32.lookupFunction<Int32 Function(Uint32, IntPtr), int Function(int, int)>('SetStdHandle');
      final createFile = k32.lookupFunction<
        IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
      const stdErr = 0xFFFFFFF4; // STD_ERROR_HANDLE = (DWORD)-12
      final cur = getStd(stdErr);
      // 从命令行启动时已经有控制台，不改
      if (!force && cur != 0 && cur != -1) return;
      final p = '$logsDir${Platform.pathSeparator}native.log';
      final f = File(p);
      if (f.existsSync() && f.lengthSync() > 1024 * 1024) f.deleteSync();
      final w = p.toNativeUtf16();
      // FILE_APPEND_DATA，允许别人同时读写（出错时自己要读）；OPEN_ALWAYS
      final h = createFile(w, 0x0004, 0x0001 | 0x0002 | 0x0004, nullptr, 4, 0x80, 0);
      calloc.free(w);
      if (h == 0 || h == -1) return;
      if (setStd(stdErr, h) == 0) return;
      path = p;
    } catch (_) {}
  }

  /// 当前长度（出错前记下，出错后取这之后新写的内容）。
  static int mark([String? file]) {
    final p = file ?? path;
    if (p == null) return 0;
    try {
      return File(p).lengthSync();
    } catch (_) {
      return 0;
    }
  }

  /// 从 offset 开始新写进来的内容（最多 4 KB），去掉源码位置前缀，给用户看。
  static String since(String? file, int offset) {
    if (file == null) return '';
    try {
      final f = File(file);
      final len = f.lengthSync();
      if (len <= offset) return '';
      final raf = f.openSync();
      try {
        final start = len - offset > 4096 ? len - 4096 : offset;
        raf.setPositionSync(start);
        final text = utf8.decode(raf.readSync(len - start), allowMalformed: true);
        return cleanNativeLog(text);
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return '';
    }
  }
}

/// sherpa-onnx 的日志行形如 `D:\a\...\offline-recognizer.cc:SomeFunc:123 原因`，只留原因。
String cleanNativeLog(String text) {
  final lines = <String>[];
  for (var l in const LineSplitter().convert(text)) {
    l = l.trim();
    if (l.isEmpty) continue;
    l = l.replaceFirst(RegExp(r'^\S+\.(cc|cpp|h|c):\S*?:\d+\s*'), '');
    if (l.isEmpty || lines.contains(l)) continue;
    lines.add(l);
  }
  final out = lines.join('；');
  return out.length > 600 ? '${out.substring(0, 600)}…' : out;
}
