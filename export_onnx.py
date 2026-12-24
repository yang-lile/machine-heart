"""导出 ONNX、做 int8 量化，并比较量化前后的效果、体积、单句耗时。

用法：python export_onnx.py [--run runs/v0]
"""
import argparse
import json
import os
import time
from pathlib import Path

import torch
from onnxruntime.quantization import QuantType, quantize_dynamic

from common import load_hand, read_jsonl
from pipeline import OnnxModel, load
from train import evaluate


def bench(model, tok, texts, rounds=3):
    """逐句推理的耗时（毫秒）：含分词，不含切分后的第二遍。"""
    times = []
    for _ in range(rounds):
        for t in texts:
            enc = tok(t, return_tensors="pt")
            t0 = time.perf_counter()
            with torch.no_grad():
                model(enc["input_ids"], enc["attention_mask"])
            times.append((time.perf_counter() - t0) * 1000)
    times.sort()
    return round(times[len(times) // 2], 2), round(times[int(len(times) * 0.95)], 2)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", default="runs/v1")
    a = ap.parse_args()
    run = Path(a.run)
    model, tok, _ = load(a.run)
    fp32, int8 = str(run / "model.onnx"), str(run / "model.int8.onnx")
    enc = tok("明天下午三点开会", return_tensors="pt")
    torch.onnx.export(model, (enc["input_ids"], enc["attention_mask"]), fp32, input_names=["input_ids", "attention_mask"],
                      output_names=["cls", "tok"], opset_version=17, dynamo=False,
                      dynamic_axes={k: {0: "batch", 1: "seq"} for k in ("input_ids", "attention_mask", "tok")} | {"cls": {0: "batch"}})
    quantize_dynamic(fp32, int8, weight_type=QuantType.QInt8)
    hand, dev_rows = load_hand(), read_jsonl("data/dev.jsonl")
    texts = [r["text"] for r in hand]
    report = {}
    for name, m in [("torch fp32", model), ("onnx fp32", OnnxModel(fp32)), ("onnx int8", OnnxModel(int8)), ("onnx int8 单线程", OnnxModel(int8, threads=1))]:
        mh, _ = evaluate(m, tok, hand, "cpu")
        md, _ = evaluate(m, tok, dev_rows, "cpu")
        p50, p95 = bench(m, tok, texts)
        report[name] = dict(手写测试集=mh, 验证集=md, 单句耗时ms=dict(p50=p50, p95=p95))
        print(name, "单句 p50/p95 ms:", p50, p95)
    report["体积MB"] = {"onnx fp32": round(os.path.getsize(fp32) / 1e6, 1), "onnx int8": round(os.path.getsize(int8) / 1e6, 1)}
    print(report["体积MB"])
    (run / "onnx_report.json").write_text(json.dumps(report, ensure_ascii=False, indent=1))
