"""发布一个新模型：和上一版逐句对比，写成绩单，达标了才更新应用里的模型文件。在仓库根目录运行。

用法：python tools/release_model.py --old runs/v1 --new runs/v2 --version 1.2.0 --note "这版改了什么" [--force]

版本号：输出的结构（有哪些头、哪些选项）变了升主版本；只是重新训练升次版本。
只要权重变了就必须换版本号，应用靠它判断个人输出头和句向量要不要重算。

达标：两套考卷上每一项都不能明显变差（按逐句的对错做 McNemar 检验），而且盲测上至少有一项明显变好。
"""
import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, ".")
from common import ENT_TYPES, HEAD_NAMES, load_hand  # noqa: E402
from pipeline import load  # noqa: E402
from train import device, evaluate, predict  # noqa: E402

NAMES = dict(intent="意图", act="要做的事 / 资料 / 将来也许", single="一步能不能做完", two="两分钟内能不能做完", mine="该谁做", spec="有没有约定时间",
             ctx="情境", est="预估时长", domain="工作 / 生活", imp="重要度", TITLE="标题", TIME="时间片段", PER="人", LOC="地点", seg="切分（一件事）", segs="切分（多件事）")


def verdicts(preds, rows):
    """每一项 → {第几句: 对不对}。没有标注的句子不算。"""
    out = {k: {} for k in NAMES}
    for i, (p, r) in enumerate(zip(preds, rows)):
        multi = r["multi"]
        out["segs" if multi else "seg"][i] = p["seg"] == sorted(r["seg"])
        if multi:
            continue
        for h in HEAD_NAMES:
            if r["labels"][h] is not None:
                out[h][i] = p["labels"][h] == r["labels"][h]
        gold, got = {tuple(s) for s in r["spans"]}, set(p["spans"])
        for t in ENT_TYPES + (["TITLE"] if r["has_title"] else []):
            a, b = {s for s in gold if s[2] == t}, {s for s in got if s[2] == t}
            if a or b:
                out[t][i] = a == b
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", required=True)
    ap.add_argument("--new", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--note", required=True)
    ap.add_argument("--force", action="store_true", help="不达标也发布（成绩单里会写明）")
    a = ap.parse_args()
    assets = Path("app/assets/model")
    was = json.loads((assets / "model.json").read_text())["version"]
    if a.version == was:
        raise SystemExit(f"版本号和上一版一样：{was}")
    dev = device()
    exams = {"手写测试集": load_hand(), "盲测集": load_hand("data/llm/blind_test.txt")}
    results, tables, worse, better = {}, [], [], []
    for run in (a.old, a.new):
        model, tok, _ = load(run)
        model.to(dev)
        results[run] = {k: (verdicts(predict(model, tok, [r["text"] for r in rows], dev), rows), evaluate(model, tok, rows, dev, with_due=False)[0]) for k, rows in exams.items()}
    for exam, rows in exams.items():
        old, new = results[a.old][exam][0], results[a.new][exam][0]
        lines = [f"### {exam}（{len(rows)} 句）", "", f"| 项目 | {was} | {a.version} | 修好 | 弄坏 |", "| --- | --- | --- | --- | --- |"]
        for k, name in NAMES.items():
            both = old[k].keys() & new[k].keys()  # 片段类：两版都没圈、答案也没有的句子不在内
            if not both:
                continue
            fixed, broken = sum(new[k][i] and not old[k][i] for i in both), sum(old[k][i] and not new[k][i] for i in both)
            ok_old, ok_new = sum(old[k][i] for i in both), sum(new[k][i] for i in both)
            lines.append(f"| {name} | {ok_old} / {len(both)} | {ok_new} / {len(both)} | {fixed} | {broken} |")
            if (fixed - broken) ** 2 > 3 * (fixed + broken):
                (better if fixed > broken else worse).append((exam, name))
        tables.append("\n".join(lines))
    passed = not worse and any(e == "盲测集" for e, _ in better)
    say = lambda xs: "、".join(f"{n}（{e}）" for e, n in xs) or "无"  # noqa: E731
    data = "\n".join(f"- `{p}`：{sum(1 for x in p.open() if x.strip())} 行" for p in sorted(Path("data/llm").glob("*.txt")) if p.name != "blind_test.txt")
    card = f"""# 模型 {a.version}

{a.note}

- 上一版：{was}
- 明显变好：{say(better)}
- 明显变差：{say(worse)}
- 结论：{"达标" if passed else "**不达标，强行发布**"}

「明显」指逐句比对后，修好和弄坏的差距大到不像碰运气（McNemar 检验，约 93% 把握）。

{chr(10).join(t + chr(10) for t in tables)}
## 训练数据

- `data/train.jsonl`：模板句 45000 条（`gen_data.py` 生成）
{data}

盲测集和手写测试集只用来考试，不参与训练。
"""
    print(card)
    if not passed and not a.force:
        raise SystemExit("不达标，没有更新应用里的模型")
    for cmd in (["export_onnx.py", "--run", a.new, "--only-export"], ["tools/dump_fixture.py", a.new], ["tools/dump_training.py", a.new]):
        subprocess.run([sys.executable, *cmd], check=True, stderr=subprocess.DEVNULL)
    sha = hashlib.sha256((assets / "intake.onnx").read_bytes()).hexdigest()
    (assets / "model.json").write_text(json.dumps(dict(version=a.version, file="intake.onnx", sha256=sha)) + "\n")
    out = Path("docs/models")
    out.mkdir(parents=True, exist_ok=True)
    (out / f"{a.version}.md").write_text(card)
    print("已更新应用里的模型，成绩单在", out / f"{a.version}.md")


if __name__ == "__main__":
    main()
