# 机心 · 一句话录入

> 有机械者必有机事，有机事者必有机心。——《庄子·天地》

「机心」是取巧的心思，本来是个贬义词：用了省力的机械，就会想走捷径。这个项目就是那条捷径本身——我们也需要一点贬义词，来加速处理这些琐事。英文名 machine heart 取自华兹生（Burton Watson）对这个词的译法。

随手写一句话，比如「明天下午三点跟张总过预算，顺便把周报交了」，几毫秒内拆成几条待办：每条是什么、什么时候、跟谁、在哪、要多久、该放进哪个清单。

做这件事的不是大语言模型，而是一个 880 万参数的小编码器（35 MB，量化后 9 MB），可以直接打进安装包在手机上跑。这个仓库包含从造数据、训练，到 Flutter 应用和服务端的全部代码，以及训练好的模型。

这是一个概念验证：意图、时间这些已经比较稳，标题和多件事切分还不够好，详见[效果](#效果)。

## 结构

```
一句话 ──► 分词 ──► 小模型（ONNX）──► 解码 ──► 时间换算、分区（规则）──► 若干条待办
          └────────── packages/intake_core（纯 Dart）──────────┘
```

| 目录 | 内容 |
| --- | --- |
| `app/` | Flutter 应用。原生平台把模型打进安装包，在本机的后台线程里跑；网页端不带模型，把文本发给服务器 |
| `server/` | Dart 服务：托管网页，并在服务器上跑同一个模型 |
| `packages/intake_core/` | 分词、解码、时间换算、分区。纯 Dart，应用和服务端共用，不依赖任何推理库 |
| 根目录的 `*.py`、`data/` | 造数据、训练、导出 ONNX、Python 版的端到端流程 |
| `tools/dump_fixture.py` | 从 Python 版导出对拍夹具和应用里的模型文件 |
| `web/` | 早期实验：纯静态网页，浏览器下载模型后用 wasm 运行。和 `app/` 的网页端是两回事 |

模型只负责分类和圈出片段，不生成文字，所以不会编内容。「明天」「周五」换算成日期、按 GTD 五问决定放进哪个清单，都是确定的规则。

## 各平台情况

应用里右上角有「自检」：用内置的 242 句跑一遍，和 Python 版的参考输出逐字段比对。下表的「通过」指的是这个自检在该平台上零差异。

| 平台 | 模型在哪跑 | 验证情况 |
| --- | --- | --- |
| macOS | 本机 | 通过（Apple M2，平均每句 18 毫秒）；发布包 79 MB |
| iOS | 本机 | 模拟器上通过（平均每句 27 毫秒）；发布构建能出包（52 MB）；真机没测 |
| Android | 本机 | 真机上通过（arm64，Android 17；发布包在 REDMI K90 Max 上平均每句 38 毫秒，调试构建在 Redmi K40 上 50 毫秒）；arm64 发布包 50 MB |
| Web | 服务器 | 通过：网页产物里没有模型，页面经接口拿结果（服务器上平均每句 16 毫秒） |
| Windows | 本机 | CI 上通过（GitHub 的 windows-latest 机器上构建并跑完自检）；没有在实体机上手动试过 |
| Linux | 本机 | CI 上通过（ubuntu-latest，虚拟显示下构建并跑完自检）；没有在实体机上手动试过 |

安装包里 35 MB 是模型本身。

应用和服务端跑模型用的都是纯 Dart 写的 ONNX 运行时（[onnx_runtime_dart](https://pub.dev/packages/onnx_runtime_dart)），没有任何原生库，所以六个平台是同一份代码、同一种构建方式。换成 ONNX Runtime 原生库能再快 3–5 倍，代价是每种 CPU 架构多 20–35 MB、系统版本要求更高，实测数据和做法见 [docs/native-onnxruntime.md](docs/native-onnxruntime.md)。

## 运行

用 [fvm](https://fvm.app) 固定了 Flutter 版本（见 `.fvmrc`）；不用 fvm 的话把下面的 `fvm flutter` 换成 `flutter` 即可。

### 原生应用

```bash
cd app
fvm flutter run -d macos          # 或 -d <设备>，windows、linux 同理
fvm flutter test integration_test -d macos   # 在该平台上跑自检
```

### 网页端

```bash
cd app && fvm flutter build web --release
cd ../server && fvm dart run bin/server.dart --port 8080
# 打开 http://localhost:8080 ，也可以带上句子：http://localhost:8080/?q=买牛奶，取快递
```

服务端的参数：`--port`、`--host`、`--model`（模型目录，默认 `../app/assets/model`）、`--web`（网页目录，默认 `../app/build/web`）。接口只有一个：

```bash
curl -X POST http://localhost:8080/api/analyze -H 'content-type: application/json' \
  -d '{"text": "周会改到明天上午十点", "now": "2026-12-24T10:00"}'
```

`now` 是用户那边的本地时间，用来换算相对时间；不传就用服务器的时间。

### 测试

```bash
cd packages/intake_core && fvm dart test   # 和 Python 版逐字段对拍（不加载模型）
cd server && fvm dart test                 # 服务器上真跑模型，再对拍
cd app && fvm flutter test                 # 界面
```

## 模型

- 基座 [`uer/chinese_roberta_L-4_H-256`](https://huggingface.co/uer/chinese_roberta_L-4_H-256)（4 层、256 维），上面接两个头：
  - 句级：意图（新增 / 完成 / 取消 / 改期 / 提问 / 收藏）、可行动与否、GTD 五问里的四个判断、情境、预估时长、领域、重要度。
  - 字级：标题、时间、人、地点的片段，以及「这里是不是另一件事的开头」。
- 一句话里有几件事时，先整句跑一遍找出每件事的起点，切开后每段再跑一遍。
- 在 Apple M2 上从头训练一次约 5 分钟。

应用和服务端用的是未量化的模型（`app/assets/model/intake-v1.onnx`，35 MB）。量化到 9 MB 也能跑，但**量化不是无损的**：约四分之一的句子有某个字段和未量化版不同，集中在模型本来就拿不准的句子上，而且不同运行时上的量化结果彼此也有出入，没法逐字段对拍。

## 数据

全部是合成的，没有任何真实用户数据。

| 文件 | 条数 | 来源 | 用途 |
| --- | --- | --- | --- |
| `gen_data.py` 生成的 `data/train.jsonl` | 45000 | 任务库 + 模板拼出来的 | 训练 |
| `data/llm/info_mark.txt`、`ops_query.txt`、`multi.txt` | 1110 | 大模型按 `data/GUIDE.md` 写的自然句子 | 训练（重复 4 次） |
| `data/test_hand.txt` | 150 | 手写 | 测试；调模型时看过它的错例，分数偏乐观 |
| `data/llm/blind_test.txt` | 300 | 另一位标注者独立写的 | 盲测；只看总分，没看过错例 |

「新增」这一大类目前只有模板数据，没有自然句子，这是盲测分数偏低的主要原因之一。

## 效果

v0 只用模板数据，v1 加了自然句子（仓库里的模型是 v1）。

| 指标 | v0 手写 | v1 手写 | v0 盲测 | v1 盲测 |
| --- | --- | --- | --- | --- |
| 意图 | 0.956 | 0.993 | 0.860 | 0.903 |
| 可行动 / 资料 / 将来也许 | 0.980 | 1.000 | 0.942 | 0.867 |
| 一步能搞定 | 0.961 | 0.947 | – | 0.939 |
| 2 分钟内 | 0.947 | 0.947 | – | 0.872 |
| 该我做 | 0.974 | 0.974 | – | 0.922 |
| 有特定时间 | 0.987 | 1.000 | – | 0.972 |
| 情境 | 0.882 | 0.921 | 0.728 | 0.739 |
| 预估时长（差一档以内） | 0.763（0.908） | 0.829（0.921） | 0.567 | 0.617（0.850） |
| 领域 | 0.974 | 0.974 | – | 0.828 |
| 重要度 | 0.974 | 0.974 | – | 0.939 |
| 时间片段 F1 | 0.919 | 0.954 | – | 0.850 |
| 人 F1 | 0.897 | 0.943 | 0.644 | 0.709 |
| 地点 F1 | 0.375 | 0.692 | 0.490 | 0.610 |
| 标题完全一致 | 0.729 | 0.871 | 0.586 | 0.610 |
| 多件事切分全对 | 0.533 | 0.800 | 0.476 | 0.667 |
| 时间换算（端到端） | 0.981 | 0.963 | – | – |

「–」表示没有单独记录，或该集没有这项标注。时间规则本身在手写测试集上给定正确片段时全对。

- 意图、五问里的大部分、时间，在两套测试集上都比较稳。
- 标题、情境、预估时长、多件事切分，离开模板以后掉得明显。两位标注者的口径也不完全一致，真实水平大概在两列之间。
- 加 1110 条自然句子就把盲测的切分从 0.48 拉到 0.67，说明瓶颈在数据。把基座换成 512 维（体积约三倍）只让抽取类涨几个点，分类类基本不动。

### 已知问题

- 「设计稿已经催过小周了，她说周五给」这类「已经做过某事、现在在等」的句子，分区能判成等待，但标题抽不干净。
- 长句里用「对了」「另外」转折、宾语又放在前面时，切分点偶尔切错。
- 「回邮件」「打电话问一句」算不算 2 分钟内，模型和标注都拿不稳。
- 地点边界（「健身房」只标出「房」）。
- 时间规则不认「明年」这类说法，认不出时只保留原文、不给日期。
- 网页端的中文字体由 Flutter 在运行时从 Google Fonts 拉取，网络不通时可能显示成方块。

## 重新训练

Python 部分用 [uv](https://docs.astral.sh/uv/) 管理依赖。

```bash
uv sync
uv run python gen_data.py                       # 造训练数据
uv run python train.py --out runs/v1 --epochs 5 \
  --extra data/llm/info_mark.txt data/llm/ops_query.txt data/llm/multi.txt --extra-repeat 4
uv run python export_onnx.py --run runs/v1      # 导出 ONNX，顺带量化并出对比报告
uv run python pipeline.py --run runs/v1 "明天下午三点跟张总过预算"
uv run python tools/dump_fixture.py runs/v1     # 更新应用里的模型、词表和对拍夹具
```

换了模型之后，Dart 侧的测试和各平台的自检都会拿新夹具重新对拍。

## 许可

代码和仓库里的模型权重以 [GPL-2.0](LICENSE) 发布。

模型是在 `uer/chinese_roberta_L-4_H-256` 上微调得到的，这个基座模型的页面和 UER-py 仓库都没有写明许可条款；要把权重用到别处，请自行向原作者确认。训练数据全部是合成的。

## 致谢

- 基座模型：[UER-py](https://github.com/dbiir/UER-py) 的 `chinese_roberta_L-4_H-256`。
- 推理：[onnx_runtime_dart](https://pub.dev/packages/onnx_runtime_dart)。训练和导出用 PyTorch、Transformers、ONNX Runtime。
