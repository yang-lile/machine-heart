// 对拍：网页版（intake.js）和 Python 版（pipeline.py）在同一批句子上输出是否一致。
// 先在上级目录运行 `python web/dump_ref.py` 生成 ref.json，再 `node check.mjs`。
import { readFileSync } from "node:fs";
import * as ort from "onnxruntime-web";
import { analyze, makeRunner } from "./intake.js";

const ref = JSON.parse(readFileSync(new URL("./ref.json", import.meta.url), "utf8"));
const vocab = new Map(JSON.parse(readFileSync(new URL("./model/vocab.json", import.meta.url), "utf8")).map((t, i) => [t, i]));
ort.env.wasm.numThreads = 1;
const session = await ort.InferenceSession.create(process.env.MODEL || new URL("./model/model.onnx", import.meta.url).pathname);
const run = makeRunner(ort, session);
const strip = (items) => JSON.stringify(items.map(({ 置信度, 提示, ...rest }) => rest));
let bad = 0, confGap = 0, ms = [];
for (const { text, items } of ref.rows) {
  const t0 = performance.now();
  const got = await analyze(text, vocab, run, ref.now);
  ms.push(performance.now() - t0);
  if (strip(got) !== strip(items)) {
    bad++;
    if (bad <= 15) console.log(`✗ ${JSON.stringify(text)}\n  py: ${strip(items)}\n  js: ${strip(got)}`);
  } else got.forEach((g, i) => { confGap = Math.max(confGap, Math.abs(g.置信度 - items[i].置信度)); });
}
ms.sort((a, b) => a - b);
console.log(`${ref.rows.length} 句，不一致 ${bad} 句；置信度最大差 ${confGap.toFixed(3)}；node wasm 单句中位 ${ms[ms.length >> 1].toFixed(1)} ms`);
process.exit(bad ? 1 : 0);
