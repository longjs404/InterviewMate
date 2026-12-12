// 卡壳提示、中译英的“编号句子 + 下一行译文”：小模型把译文写在前时对调回来，要说的那句排在编号后面。
import 'package:flutter_test/flutter_test.dart';
import 'package:interviewmate/core/prompts.dart';

void main() {
  // Windows 上 Qwen3.5 2B 真实输出过的样子：中文在前、英文在后
  const swapped = '【接着说】\n'
      '1. 我们主要依赖雨量计观测数据。\n'
      '   We mainly rely on rain gauge observations.\n'
      '2. 针对高山流域，我们采用模型校正。\n'
      '   For high mountain basins, we use model correction.\n'
      '3. 结合物理机制进行参数调整。\n'
      '   Adjust parameters based on physical mechanisms.\n'
      '\n'
      '【术语】\n'
      '1. 雨量计（rain gauge）; rain gauge\n'
      '2. 模型校正（model calibration）; model calibration';

  test('英文要说的话排到编号后面，术语表不动', () {
    final t = tidyNumberedPairs(swapped);
    final lines = t.split('\n');
    expect(lines[1], '1. We mainly rely on rain gauge observations.');
    expect(lines[2], '   我们主要依赖雨量计观测数据。');
    expect(lines[3], '2. For high mountain basins, we use model correction.');
    expect(lines[6], '   结合物理机制进行参数调整。');
    expect(t, contains('1. 雨量计（rain gauge）; rain gauge\n2. 模型校正'), reason: '术语表一行一条，不对调');
    expect(firstNumbered(t), 'We mainly rely on rain gauge observations.');
  });

  test('格式本来就对时不改；要说中文时反过来', () {
    const ok = '【接着说】\n1. deepens the active layer.\n   使活动层加深。\n2. In other words, more meltwater.\n   也就是说，更多融水。';
    expect(tidyNumberedPairs(ok), ok);
    expect(tidyNumberedPairs('1. We use gauges.\n   我们用雨量计。', sentenceIsCjk: true), '1. 我们用雨量计。\n   We use gauges.');
    expect(tidyNumberedPairs('1. 我们用雨量计。\n   We use gauges.', sentenceIsCjk: true), '1. 我们用雨量计。\n   We use gauges.');
    // 中英混在一行的不动
    const mixed = '1. 用 gauge 观测\n   We use gauges.';
    expect(tidyNumberedPairs(mixed), mixed);
    expect(firstNumbered('没有编号'), '');
  });
}
