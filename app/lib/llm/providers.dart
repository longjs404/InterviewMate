/// 大模型服务商目录（与 ResearchNote 相同）。地址和默认模型核对于 2026 年 12 月；模型名常变，设置页有“获取模型列表”按钮。
enum LlmProtocol { openai, anthropic }

class ProviderSpec {
  const ProviderSpec({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.model = '',
    this.protocol = LlmProtocol.openai,
    this.needsKey = true,
    this.keyHint = 'API Key',
    this.note = '',
    this.extra = const {},
    this.tokenParam = 'max_tokens',
    this.sendTemperature = true,
    this.maxTemperature = 2.0,
    this.group = '国内',
    this.custom = false,
  });

  final String id;
  final String label;
  final String baseUrl;

  /// 默认模型；空表示需要用户选择（点“获取模型列表”）。
  final String model;
  final LlmProtocol protocol;
  final bool needsKey;
  final String keyHint;
  final String note;

  /// 每次请求额外带的参数（例如关闭思考模式，总结更快）。
  final Map<String, dynamic> extra;

  /// 最大输出长度的参数名（OpenAI 新模型用 max_completion_tokens）。
  final String tokenParam;
  final bool sendTemperature;
  final double maxTemperature;
  final String group;
  final bool custom;
}

const llmProviders = <ProviderSpec>[
  ProviderSpec(
    id: 'deepseek',
    label: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com',
    model: 'deepseek-flash',
    note: '模型 deepseek-flash（V4.1 Flash），已关闭思考模式；需要更强推理可改 deepseek-v4-pro',
    extra: {
      'thinking': {'type': 'disabled'},
    },
  ),
  ProviderSpec(
    id: 'dashscope',
    label: '阿里云百炼（通义千问）',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen-plus',
    note:
        '也可以用业务空间专属地址 https://{WorkspaceId}.cn-beijing.maas.aliyuncs.com/compatible-mode/v1；'
        '模型可选 qwen3.7-plus、qwen3.7-max、qwen3.6-flash 等',
    extra: {'enable_thinking': false},
  ),
  ProviderSpec(
    id: 'zhipu',
    label: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    model: 'glm-4.7-flash',
    note: 'glm-4.7-flash 免费；旗舰 glm-5.3',
    extra: {
      'thinking': {'type': 'disabled'},
    },
  ),
  ProviderSpec(
    id: 'moonshot',
    label: '月之暗面 Kimi',
    baseUrl: 'https://api.moonshot.cn/v1',
    model: 'kimi-k2.6',
    note: '国际版地址 https://api.moonshot.ai/v1；新模型 kimi-k3',
  ),
  ProviderSpec(
    id: 'doubao',
    label: '火山方舟（豆包）',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    model: 'doubao-seed-2-0-lite-260215',
    note: '模型处也可填接入点 ID（ep-…）',
    extra: {
      'thinking': {'type': 'disabled'},
    },
  ),
  ProviderSpec(
    id: 'qianfan',
    label: '百度千帆（文心）',
    baseUrl: 'https://qianfan.baidubce.com/v2',
    model: 'ernie-5.1',
    keyHint: 'API Key（bce-v3/…）',
  ),
  ProviderSpec(
    id: 'hunyuan',
    label: '腾讯混元（TokenHub）',
    baseUrl: 'https://tokenhub.tencentmaas.com/v1',
    model: 'hy3',
    note: '老平台地址 https://api.hunyuan.cloud.tencent.com/v1，模型 hunyuan-turbos-latest',
  ),
  ProviderSpec(
    id: 'spark',
    label: '讯飞星火',
    baseUrl: 'https://spark-api-open.xf-yun.com/v1',
    model: '4.0Ultra',
    keyHint: 'APIPassword（控制台 HTTP 服务接口认证信息）',
    note: '模型可选 4.0Ultra、generalv3.5、lite 等',
  ),
  ProviderSpec(
    id: 'xfmaas',
    label: '讯飞星辰 MaaS',
    baseUrl: 'https://maas-api.cn-huabei-1.xf-yun.com/v1',
    keyHint: '服务管控页面的 APIKey',
    note: '模型填服务管控里的 serviceID（如星火 X2.5）',
  ),
  ProviderSpec(
    id: 'minimax',
    label: 'MiniMax',
    baseUrl: 'https://api.minimaxi.com/v1',
    model: 'MiniMax-M3',
    maxTemperature: 1.0,
    note: '国际版地址 https://api.minimax.io/v1',
  ),
  ProviderSpec(
    id: 'siliconflow',
    label: '硅基流动 SiliconFlow',
    baseUrl: 'https://api.siliconflow.cn/v1',
    note: '一个 Key 调用 DeepSeek、Qwen、Kimi、GLM 等开源模型；点“获取模型列表”选择',
  ),
  ProviderSpec(
    id: 'openrouter',
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    model: 'openrouter/auto',
    group: '国际',
    note: '聚合各家模型，openrouter/auto 自动选择',
  ),
  ProviderSpec(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-6.2-sol',
    tokenParam: 'max_completion_tokens',
    sendTemperature: false,
    group: '国际',
    note: '日常用 gpt-6.2-sol，复杂推理用 gpt-6.2-astra',
  ),
  ProviderSpec(
    id: 'anthropic',
    label: 'Anthropic Claude',
    baseUrl: 'https://api.anthropic.com',
    model: 'claude-sonnet-5-5',
    protocol: LlmProtocol.anthropic,
    maxTemperature: 1.0,
    group: '国际',
    note: '也可用 claude-opus-5-5、claude-haiku-5-5',
  ),
  ProviderSpec(
    id: 'gemini',
    label: 'Google Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    model: 'gemini-3.8-flash',
    group: '国际',
    extra: {'reasoning_effort': 'low'},
  ),
  ProviderSpec(id: 'mistral', label: 'Mistral', baseUrl: 'https://api.mistral.ai/v1', group: '国际'),
  ProviderSpec(id: 'xai', label: 'xAI Grok', baseUrl: 'https://api.x.ai/v1', group: '国际'),
  ProviderSpec(id: 'groq', label: 'Groq', baseUrl: 'https://api.groq.com/openai/v1', group: '国际'),
  ProviderSpec(
    id: 'ollama',
    label: 'Ollama（本机模型）',
    baseUrl: 'http://127.0.0.1:11434/v1',
    model: 'qwen3:8b',
    needsKey: false,
    group: '本地',
    note: '在电脑上运行 Ollama；数据不出本机',
  ),
  ProviderSpec(
    id: 'lmstudio',
    label: 'LM Studio（本机模型）',
    baseUrl: 'http://127.0.0.1:1234/v1',
    needsKey: false,
    group: '本地',
  ),
  ProviderSpec(id: 'custom1', label: '自定义接口 1', baseUrl: '', group: '自定义', custom: true, note: '任何 OpenAI 兼容接口'),
  ProviderSpec(id: 'custom2', label: '自定义接口 2', baseUrl: '', group: '自定义', custom: true),
  ProviderSpec(id: 'custom3', label: '自定义接口 3', baseUrl: '', group: '自定义', custom: true),
];

ProviderSpec? providerById(String id) {
  for (final p in llmProviders) {
    if (p.id == id) return p;
  }
  return null;
}
