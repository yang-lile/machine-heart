"""训练多任务小模型，并在验证集（模板生成）和手写测试集上评估。

用法：python train.py [--base 模型名] [--epochs 4] [--out runs/v0] [--extra data/xxx.jsonl ...]
"""
import argparse
import json
import random
import time
from datetime import datetime
from pathlib import Path

import torch
import torch.nn.functional as F
from transformers import AutoTokenizer, get_linear_schedule_with_warmup

from common import (BASE, ENT_TYPES, HEAD_NAMES, IntakeModel, collate, encode, load_hand, read_jsonl, spans_from_bio, split_cls, split_tok)
from timeparse import parse_time

NOW = datetime(2026, 12, 24, 10, 0)


def device():
    return "mps" if torch.backends.mps.is_available() else "cuda" if torch.cuda.is_available() else "cpu"


@torch.no_grad()
def predict(model, tok, texts, dev, bs=128):
    """返回每句：句级预测、片段、每件事的起点。"""
    model.eval()
    out = []
    for i in range(0, len(texts), bs):
        chunk = texts[i:i + bs]
        enc = tok(chunk, truncation=True, max_length=128, padding=True, return_offsets_mapping=True, return_tensors="pt")
        cls, tk = model(enc["input_ids"].to(dev), enc["attention_mask"].to(dev))
        heads = {k: v.softmax(-1).cpu() for k, v in split_cls(cls).items()}
        title, ent, seg = (x.argmax(-1).cpu().tolist() for x in split_tok(tk))
        for j, text in enumerate(chunk):
            off = enc["offset_mapping"][j].tolist()
            ts = spans_from_bio(title[j], off, ["TITLE"])
            if len(ts) > 1:  # 标题被打断成几截时，取首尾合成一段
                ts = [(min(a for a, _, _ in ts), max(b for _, b, _ in ts), "TITLE")]
            spans = ts + spans_from_bio(ent[j], off, ENT_TYPES)
            starts = sorted({0} | {a for (a, b), s in zip(off, seg[j]) if a != b and s == 1})
            out.append(dict(text=text, labels={k: int(heads[k][j].argmax()) for k in HEAD_NAMES},
                            conf={k: float(heads[k][j].max()) for k in HEAD_NAMES}, spans=spans, seg=starts))
    return out


def evaluate(model, tok, rows, dev, show_errors=0, with_due=True):
    preds = predict(model, tok, [r["text"] for r in rows], dev)
    hit, tot = {h: 0 for h in HEAD_NAMES}, {h: 0 for h in HEAD_NAMES}
    est_near = 0
    tp = {t: 0 for t in ENT_TYPES}
    npred = {t: 0 for t in ENT_TYPES}
    ngold = {t: 0 for t in ENT_TYPES}
    title_ok = title_n = seg_ok = seg_multi_ok = seg_multi_n = 0
    due_ok = due_n = due_oracle = 0
    errors = []
    for r, p in zip(rows, preds):
        multi = r.get("multi") or len(r["seg"]) > 1
        seg_good = p["seg"] == sorted(r["seg"])
        seg_ok += seg_good
        if multi:
            seg_multi_n += 1
            seg_multi_ok += seg_good
            if not seg_good:
                errors.append(f"[切分] {r['text']!r} 期望 {r['seg']} 得到 {p['seg']}")
            if r.get("multi"):
                continue
        wrong = []
        for h in HEAD_NAMES:
            g = r["labels"].get(h)
            if g is None:
                continue
            tot[h] += 1
            hit[h] += g == p["labels"][h]
            if h == "est":
                est_near += abs(g - p["labels"][h]) <= 1
            if g != p["labels"][h]:
                wrong.append(f"{h}:{g}→{p['labels'][h]}")
        gold = {(a, b, t) for a, b, t in r["spans"]}
        pred = set(p["spans"])
        for t in ENT_TYPES:
            g_t, p_t = {s for s in gold if s[2] == t}, {s for s in pred if s[2] == t}
            tp[t] += len(g_t & p_t)
            npred[t] += len(p_t)
            ngold[t] += len(g_t)
            if g_t != p_t:
                wrong.append(f"{t}:{[r['text'][a:b] for a, b, _ in sorted(g_t)]}→{[r['text'][a:b] for a, b, _ in sorted(p_t)]}")
        if r.get("has_title", True) and not multi:
            g_title = [s for s in gold if s[2] == "TITLE"]
            p_title = [s for s in pred if s[2] == "TITLE"]
            if g_title:
                title_n += 1
                ok = g_title == p_title
                title_ok += ok
                if not ok:
                    wrong.append(f"标题:{r['text'][g_title[0][0]:g_title[0][1]]}→{[r['text'][a:b] for a, b, _ in p_title]}")
        if with_due and "due" in r and any(s[2] == "TIME" for s in gold):
            due_n += 1
            g_time = sorted(s for s in gold if s[2] == "TIME")[0]
            due_oracle += parse_time(r["text"][g_time[0]:g_time[1]], NOW) == r["due"]
            p_time = sorted(s for s in pred if s[2] == "TIME")
            got = parse_time(r["text"][p_time[0][0]:p_time[0][1]], NOW) if p_time else None
            due_ok += got == r["due"]
            if got != r["due"]:
                wrong.append(f"时间:{r['due']}→{got}")
        if wrong:
            errors.append(f"{r['text']}  ✗ " + "  ".join(wrong))
    m = {h: round(hit[h] / tot[h], 4) for h in HEAD_NAMES if tot[h]}
    m["est±1档"] = round(est_near / tot["est"], 4) if tot["est"] else None
    for t in ENT_TYPES:
        pr = tp[t] / npred[t] if npred[t] else 0
        rc = tp[t] / ngold[t] if ngold[t] else 0
        m[f"{t}_f1"] = round(2 * pr * rc / (pr + rc), 4) if pr + rc else 0.0
    m["标题完全一致"] = round(title_ok / title_n, 4) if title_n else None
    m["切分(全部)"] = round(seg_ok / len(rows), 4)
    m["切分(多件事)"] = round(seg_multi_ok / seg_multi_n, 4) if seg_multi_n else None
    if due_n:
        m["时间换算(端到端)"] = round(due_ok / due_n, 4)
        m["时间换算(给定正确片段)"] = round(due_oracle / due_n, 4)
    m["n"] = len(rows)
    return m, errors[:show_errors] if show_errors else errors


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default=BASE)
    ap.add_argument("--epochs", type=int, default=4)
    ap.add_argument("--bs", type=int, default=64)
    ap.add_argument("--lr", type=float, default=2e-4)
    ap.add_argument("--out", default="runs/v0")
    ap.add_argument("--train", nargs="+", default=["data/train.jsonl"])
    ap.add_argument("--extra", nargs="*", default=[], help="额外的训练数据（比如更贴近真实说法的那批），每轮重复 --extra-repeat 次")
    ap.add_argument("--extra-repeat", type=int, default=1)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--blind", default="data/llm/blind_test.txt")
    a = ap.parse_args()
    torch.manual_seed(0)
    random.seed(0)
    dev = device()
    tok = AutoTokenizer.from_pretrained(a.base)
    rows = [r for p in a.train for r in read_jsonl(p)]
    if a.limit:
        rows = rows[:a.limit]
    for p in a.extra:
        rows += (load_hand(p) if p.endswith(".txt") else read_jsonl(p)) * a.extra_repeat
    train = [encode(tok, r) for r in rows]
    dev_rows, hand = read_jsonl("data/dev.jsonl"), load_hand()
    blind = load_hand(a.blind) if Path(a.blind).exists() else None  # 盲测集：别人写的，只看总分，不看错例
    model = IntakeModel(a.base).to(dev)
    n_param = sum(p.numel() for p in model.parameters())
    print(f"设备 {dev}，训练 {len(train)} 条，参数 {n_param / 1e6:.1f}M")
    enc_params = list(model.enc.parameters())
    head_params = [p for n, p in model.named_parameters() if not n.startswith("enc.")]
    opt = torch.optim.AdamW([dict(params=enc_params, lr=a.lr), dict(params=head_params, lr=a.lr * 5)], weight_decay=0.01)
    steps = a.epochs * (len(train) // a.bs + 1)
    sched = get_linear_schedule_with_warmup(opt, int(0.06 * steps), steps)
    t0 = time.time()
    for ep in range(a.epochs):
        model.train()
        random.shuffle(train)
        total = 0.0
        for i in range(0, len(train), a.bs):
            b = {k: v.to(dev) for k, v in collate(train[i:i + a.bs], tok.pad_token_id).items()}
            cls, tk = model(b["input_ids"], b["attention_mask"])
            loss = 0
            for j, (name, logit) in enumerate(split_cls(cls).items()):
                tgt = b["cls"][:, j]
                if (tgt != -100).any():
                    loss = loss + F.cross_entropy(logit, tgt, ignore_index=-100, label_smoothing=0.05)
            for logit, key in zip(split_tok(tk), ("title", "ent", "seg")):
                loss = loss + F.cross_entropy(logit.flatten(0, 1), b[key].flatten(), ignore_index=-100)
            opt.zero_grad()
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            total += float(loss)
        md, _ = evaluate(model, tok, dev_rows, dev)
        mh, _ = evaluate(model, tok, hand, dev)
        mb = evaluate(model, tok, blind, dev, with_due=False)[0] if blind else None
        print(f"第 {ep + 1} 轮 loss {total / (len(train) // a.bs + 1):.3f} 用时 {time.time() - t0:.0f}s")
        print("  验证集(模板):", json.dumps(md, ensure_ascii=False))
        print("  手写测试集:  ", json.dumps(mh, ensure_ascii=False))
        if blind:
            print("  盲测集:      ", json.dumps(mb, ensure_ascii=False))
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    torch.save(model.state_dict(), out / "model.pt")
    tok.save_pretrained(out)
    mh, errs = evaluate(model, tok, hand, dev)
    (out / "meta.json").write_text(json.dumps(dict(base=a.base, params=n_param, dev=md, hand=mh, blind=mb), ensure_ascii=False, indent=1))
    (out / "hand_errors.txt").write_text("\n".join(errs) + "\n")
    print(f"已保存到 {out}，手写测试集错例 {len(errs)} 条见 hand_errors.txt")


if __name__ == "__main__":
    main()
