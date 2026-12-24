// 把网页要用的东西凑齐到 web/ 下：量化模型、词表、onnxruntime-web 的 wasm 运行时。先 `npm install`。
// 用法：node prepare.mjs [run 目录，默认 ../runs/v1]
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const run = process.argv[2] || join(here, "../runs/v1");
const vocab = JSON.parse(readFileSync(join(run, "tokenizer.json"), "utf8")).model.vocab;
const list = [];
for (const [tok, id] of Object.entries(vocab)) list[id] = tok;
mkdirSync(join(here, "model"), { recursive: true });
writeFileSync(join(here, "model/vocab.json"), JSON.stringify(list));
for (const f of ["model.int8.onnx", "model.onnx"]) copyFileSync(join(run, f), join(here, "model", f));
mkdirSync(join(here, "ort"), { recursive: true });
for (const f of ["ort.wasm.min.mjs", "ort-wasm-simd-threaded.mjs", "ort-wasm-simd-threaded.wasm"])
  copyFileSync(join(here, "node_modules/onnxruntime-web/dist", f), join(here, "ort", f));
console.log("已准备好：model/ 和 ort/。启动：python3 -m http.server 8765 --bind 0.0.0.0");
