# Spark 研究选型｜Apple Silicon 上的中英文检索

**Qwen3-Embedding-0.6B 负责找新候选，Qwen3-Reranker-0.6B 负责替已有候选排序。** 用同一批问题分别比较基础检索、基础检索加重排、混合检索、混合检索加重排。重点检查中文提问能否找到英文原文，以及型号、人名、数字能否精确命中。候选集里缺失的证据，重排无法补回。

## 模型和输入约定

| 模型卡与许可 | 标称上限与输出 | 输入和计分 | 单份原始权重 |
|---|---|---|---|
| [Qwen3-Embedding-0.6B](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B) · Apache-2.0 | 32K tokens，32–1024 维 | 查询用 `Instruct: {英文任务说明}\nQuery:{原问题}`，原文无需指令。取最后一个有效 token 的向量，再做 L2 归一化 | [1.19 GB](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B/blob/main/model.safetensors) |
| [multilingual-e5-small](https://huggingface.co/intfloat/multilingual-e5-small) · MIT | 512 tokens，384 维 | 中文也要分别加 `query: ` 和 `passage: `。对有效 token 取均值后归一化。适合短段对照 | [471 MB](https://huggingface.co/intfloat/multilingual-e5-small/blob/main/model.safetensors) |
| [BGE-M3](https://huggingface.co/BAAI/bge-m3) · MIT | 8192 tokens，稠密向量 1024 维 | 无需查询指令。稠密模式取 [CLS](https://huggingface.co/BAAI/bge-m3/blob/main/1_Pooling/config.json)。稀疏与多向量模式需另接索引和计分逻辑 | [2.27 GB](https://huggingface.co/BAAI/bge-m3/blob/3c54f5a41ea5ec7b438a0e7db3a48325494d8694/pytorch_model.bin) |
| [Qwen3-Reranker-0.6B](https://huggingface.co/Qwen/Qwen3-Reranker-0.6B) · Apache-2.0 | 32K tokens，含模板、指令、问题与单个候选 | 每对问题与片段按专用模板计算 `yes` 与 `no` 的 logit 差。可用 sigmoid 转到 0–1，不能直接当作事实可信度 | [1.19 GB](https://huggingface.co/Qwen/Qwen3-Reranker-0.6B/blob/main/model.safetensors) |

## Mac 上的两条路径

- **原生 Swift**　[mlx-swift-lm 3.33.0](https://github.com/ml-explore/mlx-swift-lm/blob/3.33.0/Package.swift) 采用 [MIT 许可](https://github.com/ml-explore/mlx-swift-lm/blob/3.33.0/LICENSE)，要求 Swift 工具链 6.2、macOS 14 起，依赖 mlx-swift 0.33.x。其[嵌入模型注册表](https://github.com/ml-explore/mlx-swift-lm/blob/3.33.0/Libraries/MLXEmbedders/ModelFactory.swift)包含上述三个系列，Qwen 预设指向 [335 MB 的社区 4 位版](https://huggingface.co/mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ/blob/main/model.safetensors)。[本地加载](https://github.com/ml-explore/mlx-swift-lm/blob/3.33.0/Libraries/MLXLMCommon/Documentation.docc/using.md)仍需分词器、配置和兼容的权重。包内有 MLXRerankers，依赖 MLXLLM 和 MLXEmbedders。[主分支示例](https://github.com/ml-explore/mlx-swift-lm#reranking)直接调用 Qwen3 重排，需在锁定版本验证模板、分数和断网加载。
- **快速对照**　[Ollama 支持 M 系列 Mac](https://docs.ollama.com/macos)，[0.6b 的 Q8_0 版](https://ollama.com/library/qwen3-embedding:0.6b)为 639 MB，另需运行本地服务。[嵌入接口](https://docs.ollama.com/api/embed)支持批量输入，返回单位向量，默认截断。验证时用 `truncate=false` 暴露超长输入。重排仍需单独接入。

## 索引与验证

把单位向量逐行存放，用 [Accelerate 的 cblas_sgemv](https://developer.apple.com/documentation/accelerate/cblas_sgemv%28_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A%29?language=objc) 一次算出查询与全部片段的余弦相似度，再选前 K 条。10 万段 × 维数 × 4 字节，Float32 矩阵在 1024、512、384 维分别占 409.6、204.8、153.6 MB。每次全扫都要读这批数据。权重量化不会自动缩小向量库。Qwen 可从同一份全维结果取前 512 维再归一化，对比召回损失。

以上为公开资料和容量估算。未安装、运行模型或读取真实资料库。验证时固定分段、模型版本、量化格式、分词器和提示模板，分开记录证据 Recall@20、前五条排序质量、首次建库时间、冷启动与热查询 p95、峰值统一内存。模型文件大小无法预测这些结果。
