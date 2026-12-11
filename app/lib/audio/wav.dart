import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const sampleRate = 16000;

/// float32 [-1, 1] → PCM16 小端字节。
Uint8List floatToPcm16(Float32List x) {
  final out = ByteData(x.length * 2);
  for (var i = 0; i < x.length; i++) {
    final v = (x[i].clamp(-1.0, 1.0) * 32767).round();
    out.setInt16(i * 2, v, Endian.little);
  }
  return out.buffer.asUint8List();
}

/// PCM16 小端字节 → float32。
Float32List pcm16ToFloat(Uint8List bytes) {
  final n = bytes.length ~/ 2;
  final bd = ByteData.sublistView(bytes);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

Uint8List wavHeader(int dataBytes, {int rate = sampleRate, int channels = 1}) {
  final h = ByteData(44);
  void str(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      h.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  h.setUint32(4, 36 + dataBytes, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, channels, Endian.little);
  h.setUint32(24, rate, Endian.little);
  h.setUint32(28, rate * channels * 2, Endian.little);
  h.setUint16(32, channels * 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  str(36, 'data');
  h.setUint32(40, dataBytes, Endian.little);
  return h.buffer.asUint8List();
}

/// 整段音频 → WAV 文件字节（上传云端识别用）。
Uint8List wavBytes(Float32List x, {int rate = sampleRate}) {
  final pcm = floatToPcm16(x);
  return Uint8List.fromList([...wavHeader(pcm.length, rate: rate), ...pcm]);
}

/// 边录边写的 WAV（16 kHz 单声道 16 位）。关闭时补写文件头里的长度。
class WavWriter {
  WavWriter(this.path) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    _raf = f.openSync(mode: FileMode.write);
    _raf!.writeFromSync(wavHeader(0));
  }

  final String path;
  RandomAccessFile? _raf;
  int _bytes = 0;

  double get seconds => _bytes / 2 / sampleRate;

  void write(Float32List x) {
    final raf = _raf;
    if (raf == null || x.isEmpty) return;
    final b = floatToPcm16(x);
    raf.writeFromSync(b);
    _bytes += b.length;
  }

  void close() {
    final raf = _raf;
    if (raf == null) return;
    _raf = null;
    try {
      raf.setPositionSync(0);
      raf.writeFromSync(wavHeader(_bytes));
    } finally {
      raf.closeSync();
    }
  }
}

/// 读 WAV（PCM16 或 float32，任意声道取第一声道，任意采样率线性重采样到 16 kHz）。
Float32List readWav(String path) => decodeWav(File(path).readAsBytesSync());

Float32List decodeWav(Uint8List bytes) {
  final bd = ByteData.sublistView(bytes);
  if (bytes.length < 44 || String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF') {
    throw const FormatException('不是 WAV 文件');
  }
  var off = 12;
  int fmt = 1, ch = 1, rate = sampleRate, bits = 16;
  Float32List? out;
  while (off + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(off, off + 4));
    var size = bd.getUint32(off + 4, Endian.little);
    final body = off + 8;
    if (id == 'fmt ') {
      fmt = bd.getUint16(body, Endian.little);
      ch = bd.getUint16(body + 2, Endian.little);
      rate = bd.getUint32(body + 4, Endian.little);
      bits = bd.getUint16(body + 14, Endian.little);
      if (fmt == 0xFFFE && size >= 26) fmt = bd.getUint16(body + 24, Endian.little);
    } else if (id == 'data') {
      if (size == 0 || body + size > bytes.length) size = bytes.length - body;
      final bytesPer = bits ~/ 8;
      final frames = size ~/ (bytesPer * ch);
      final x = Float32List(frames);
      for (var i = 0; i < frames; i++) {
        final pos = body + i * bytesPer * ch;
        if (fmt == 3 && bits == 32) {
          x[i] = bd.getFloat32(pos, Endian.little);
        } else if (bits == 16) {
          x[i] = bd.getInt16(pos, Endian.little) / 32768.0;
        } else if (bits == 32) {
          x[i] = bd.getInt32(pos, Endian.little) / 2147483648.0;
        } else if (bits == 8) {
          x[i] = (bd.getUint8(pos) - 128) / 128.0;
        } else if (bits == 24) {
          final v = bd.getUint8(pos) | (bd.getUint8(pos + 1) << 8) | (bd.getInt8(pos + 2) << 16);
          x[i] = v / 8388608.0;
        }
      }
      out = rate == sampleRate ? x : resample(x, rate, sampleRate);
      break;
    }
    off = body + size + (size & 1);
  }
  if (out == null) throw const FormatException('WAV 文件没有音频数据');
  return out;
}

/// 线性插值重采样（够用于语音识别）。
Float32List resample(Float32List x, int from, int to) {
  if (from == to || x.isEmpty) return x;
  final n = (x.length * to / from).floor();
  final out = Float32List(n);
  final step = from / to;
  for (var i = 0; i < n; i++) {
    final pos = i * step;
    final j = pos.floor();
    final f = pos - j;
    final a = x[min(j, x.length - 1)], b = x[min(j + 1, x.length - 1)];
    out[i] = a + (b - a) * f;
  }
  return out;
}

/// 两路单声道 WAV 合成一个双声道 WAV（左：对方，右：我）。
void mergeStereo(String leftPath, String rightPath, String outPath) {
  final l = readWav(leftPath), r = readWav(rightPath);
  final n = max(l.length, r.length);
  final out = ByteData(n * 4);
  for (var i = 0; i < n; i++) {
    final a = i < l.length ? l[i] : 0.0, b = i < r.length ? r[i] : 0.0;
    out.setInt16(i * 4, (a.clamp(-1.0, 1.0) * 32767).round(), Endian.little);
    out.setInt16(i * 4 + 2, (b.clamp(-1.0, 1.0) * 32767).round(), Endian.little);
  }
  final f = File(outPath).openSync(mode: FileMode.write);
  try {
    f.writeFromSync(wavHeader(n * 4, channels: 2));
    f.writeFromSync(out.buffer.asUint8List());
  } finally {
    f.closeSync();
  }
}

/// 一段音频的音量（dBFS）。
double levelDb(Float32List x) {
  if (x.isEmpty) return -100;
  var s = 0.0;
  for (final v in x) {
    s += v * v;
  }
  final rms = sqrt(s / x.length) + 1e-10;
  return max(20 * log(rms) / ln10, -100);
}
