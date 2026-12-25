"""在冻结的录入模型上蒸馏一个句向量头：让「讲的是同一类事」的句子向量相近，应用里用来记住用户的纠正、认自定义分类。

录入模型本身的输出（cls、tok）完全不变，只多一个 emb 输出。
老师是 BAAI/bge-small-zh-v1.5（MIT），语料是 Tatoeba 的中文句子（CC-BY 2.0）加 data/train.jsonl 里的合成句。

用法：
  curl -sL https://downloads.tatoeba.org/exports/per_language/cmn/cmn_sentences.tsv.bz2 | bunzip2 | cut -f3 > tatoeba.txt
  python distill_emb.py --corpus tatoeba.txt [--run runs/v1]      # 生成 runs/v1/emb.pt
"""
import argparse
import random
import time

import torch
import torch.nn.functional as F
from transformers import AutoModel, AutoTokenizer

from common import EmbHead, read_jsonl
from pipeline import load
from train import device

TEACHER = "BAAI/bge-small-zh-v1.5"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", default="runs/v1")
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--steps", type=int, default=3000)
    ap.add_argument("--bs", type=int, default=256)
    a = ap.parse_args()
    random.seed(0)
    torch.manual_seed(0)
    dev = device()
    texts = [t.strip() for t in open(a.corpus) if 3 <= len(t.strip()) <= 40]
    texts += [r["text"] for r in random.sample(read_jsonl("data/train.jsonl"), 15000) if len(r["text"]) <= 40]
    texts = list(dict.fromkeys(texts))
    random.shuffle(texts)
    model, tok, _ = load(a.run)
    model.to(dev).eval()
    ttok, teacher = AutoTokenizer.from_pretrained(TEACHER), AutoModel.from_pretrained(TEACHER).to(dev).eval()
    order = sorted(range(len(texts)), key=lambda i: len(texts[i]))
    target = torch.zeros(len(texts), 512)
    with torch.no_grad():
        for i in range(0, len(order), 512):
            ix = order[i:i + 512]
            target[ix] = teacher(**ttok([texts[j] for j in ix], padding=True, truncation=True, max_length=64, return_tensors="pt").to(dev)).last_hidden_state[:, 0].float().cpu()
    target = F.normalize(target - target.mean(0), dim=-1)  # 去掉所有句子共有的方向，相似度才拉得开
    head = EmbHead(model.enc.config.hidden_size).to(dev)
    opt = torch.optim.AdamW(head.parameters(), lr=2e-3, weight_decay=0.01)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, 2e-3, a.steps, pct_start=0.05)
    t0 = time.time()
    n_val = 512
    for step in range(a.steps + 1):
        val = step % 500 == 0
        ix = range(n_val) if val else random.sample(range(n_val, len(texts)), a.bs)
        enc = tok([texts[i] for i in ix], padding=True, truncation=True, max_length=64, return_tensors="pt").to(dev)
        with torch.no_grad():
            hs = model.enc(input_ids=enc["input_ids"], attention_mask=enc["attention_mask"], output_hidden_states=True).hidden_states
        want = target[list(ix)].to(dev)
        with torch.set_grad_enabled(not val):
            got = head(hs, enc["attention_mask"])
            off = ~torch.eye(len(got), dtype=torch.bool, device=dev)
            s, w = (got @ got.T)[off], (want @ want.T)[off]
            loss = F.mse_loss(s, w)
        if val:
            print(f"第 {step} 步，验证相似度相关系数 {torch.corrcoef(torch.stack([s, w]))[0, 1]:.3f}，用时 {time.time() - t0:.0f}s", flush=True)
            continue
        # 大多数句子互不相干，单看均方差会被它们淹没，再加一项：谁和谁最近，排序要像老师
        loss = loss * 20 + F.kl_div(F.log_softmax((got @ got.T - 9 * ~off) / 0.05, -1), F.softmax((want @ want.T - 9 * ~off) / 0.05, -1), reduction="batchmean")
        opt.zero_grad()
        loss.backward()
        opt.step()
        sched.step()
    torch.save({k: v.cpu() for k, v in head.state_dict().items()}, f"{a.run}/emb.pt")


if __name__ == "__main__":
    main()
