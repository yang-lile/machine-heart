/// 录入模型的推理外壳：分词、解码、时间换算、分区。纯 Dart，不依赖任何推理库——
/// 调用方提供 [Infer]（本地 ONNX、远程服务都行）。
library;

export 'src/analyzer.dart' show Analyzer, Infer, ModelOutput, SentenceFeatures, clarify, clsWidth, tokWidth, embWidth, hiddenWidth, modelOutputs, lowConfidence, intents, acts, contexts, estimates, domains, importances;
export 'src/few_shot.dart' show FewShot, similarity, nearEnough;
export 'src/heads.dart' show Head, PersonalHeads, allHeads, clsHeads, titleHead, entHead, segHead;
export 'src/softmax.dart' show SoftmaxData, fitSoftmax, softmaxLoss;
export 'src/train.dart' show TrainRow, HeadReport, TrainResult, trainHeads, readBaseHeads;
export 'src/timeparse.dart' show parseTime;
export 'src/tokenizer.dart' show Encoded, tokenize, maxLen;
