# intake_core

录入模型的推理外壳（纯 Dart）：分词、解码、时间换算、分区。应用和服务端共用。

`dart test` 会拿 Python 版在同一批句子上的输出逐字段对拍，夹具由仓库根目录的 `python tools/dump_fixture.py` 生成。
