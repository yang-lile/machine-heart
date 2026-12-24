/// 录入模型的推理外壳：分词、解码、时间换算、分区。纯 Dart，不依赖任何推理库——
/// 调用方提供 [Infer]（本地 ONNX、远程服务都行）。
library;

export 'src/analyzer.dart' show Analyzer, Infer, ModelOutput, clarify, clsWidth, tokWidth, lowConfidence;
export 'src/timeparse.dart' show parseTime;
export 'src/tokenizer.dart' show Encoded, tokenize, maxLen;
