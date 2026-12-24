"""检查标注文件每一行的格式（规范见 data/GUIDE.md）。用法：python check_lines.py 文件 [文件...]"""
import sys
from collections import Counter
from pathlib import Path

from common import INTENTS, parse_line

bad = 0
for path in sys.argv[1:]:
    seen, kinds = set(), Counter()
    for n, line in enumerate(Path(path).read_text().splitlines(), 1):
        if not line.strip() or line.startswith(("#", "```")):
            continue
        try:
            r = parse_line(line)
            if r["text"] in seen:
                raise ValueError("和前面的句子重复")
            seen.add(r["text"])
            kinds["multi" if r["multi"] else INTENTS[r["labels"]["intent"]]] += 1
        except Exception as e:  # noqa: BLE001
            bad += 1
            print(f"{path}:{n}: {type(e).__name__}: {e}\n    {line}")
    print(path, "有效", sum(kinds.values()), dict(kinds))
print("全部通过" if not bad else f"有 {bad} 行要改")
sys.exit(1 if bad else 0)
