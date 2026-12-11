import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/core/util.dart';
import 'package:interviewmate/models/catalog.dart';
import 'package:interviewmate/win/native_log.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('im_check_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  const spec = ModelSpec(
    id: 'sv',
    kind: 'asr',
    label: 'test',
    repo: 'x/y',
    files: [ModelFile('model.int8.onnx', 0.002, bytes: 2000), ModelFile('tokens.txt', 0.0001)],
    note: '',
    asrType: 'sensevoice',
  );

  void write(String name, List<int> bytes) {
    final f = File(p.join(tmp.path, 'sv', name))..createSync(recursive: true);
    f.writeAsBytesSync(bytes);
  }

  test('完整的模型文件通过检查', () {
    write('model.int8.onnx', [0x08, 0x07, 0x12, ...List.filled(1997, 1)]);
    write('tokens.txt', '<unk> 0\n<s> 1\n</s> 2\n'.codeUnits);
    final store = ModelStore(tmp.path);
    expect(store.problems(spec), isEmpty);
    expect(store.installed(spec), isTrue);
  });

  test('没下完、错误网页、缺文件都能发现，坏文件可以删掉重下', () {
    write('model.int8.onnx', [0x08, 0x07, ...List.filled(100, 1)]);
    write('tokens.txt', '<!DOCTYPE html><html><head><title>429</title></head></html>'.codeUnits);
    final store = ModelStore(tmp.path);
    final bad = store.problems(spec);
    expect(bad.length, 2);
    expect(bad[0], contains('不完整'));
    expect(bad[1], contains('网页'));
    expect(store.removeBad(spec), ['model.int8.onnx', 'tokens.txt']);
    expect(store.problems(spec), ['缺少 model.int8.onnx', '缺少 tokens.txt']);
  });

  test('长度对但内容不是 ONNX、下载时记下的长度优先', () {
    write('model.int8.onnx', List.filled(2000, 0x41));
    write('tokens.txt', '<unk> 0\n'.codeUnits);
    final store = ModelStore(tmp.path);
    expect(store.problems(spec).single, contains('不是有效的 ONNX'));
    write('model.int8.onnx', [0x08, ...List.filled(2999, 1)]);
    expect(store.problems(spec).single, contains('大小不对'));
    store.recordSize(spec, 'model.int8.onnx', 3000);
    expect(store.problems(spec), isEmpty);
  });

  test('GGUF 文件头', () {
    final f = File(p.join(tmp.path, 'a.gguf'))..writeAsBytesSync([...'GGUF'.codeUnits, 3, 0, 0, 0]);
    expect(checkModelFile(f.path, 8, 0, 0), '');
    f.writeAsBytesSync('{"error":"Repository not found"}'.codeUnits);
    expect(checkModelFile(f.path, f.lengthSync(), 0, 0), contains('网页或错误信息'));
  });

  test('异常文字去掉 Exception 前缀，原生日志去掉源码位置', () {
    expect(errText(Exception('Exception: Failed to create offline recognizer')), 'Failed to create offline recognizer');
    expect(
      cleanNativeLog(
        'D:\\a\\sherpa-onnx\\sherpa-onnx\\csrc\\offline-model-config.cc:Validate:123 tokens: \'C:\\x\\tokens.txt\' does not exist\n'
        '/home/x/c-api.cc:SherpaOnnxCreateOfflineRecognizer:750 Errors in config\n',
      ),
      'tokens: \'C:\\x\\tokens.txt\' does not exist；Errors in config',
    );
  });
}
