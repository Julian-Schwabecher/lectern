// Runs the suites at the same time, each against a server of its own that is made for it and
// removed afterwards. With names after "test", only those suites run.
import { run } from "node:test";
import { spec } from "node:test/reporters";
import { readdirSync } from "node:fs";

const wanted = process.argv.slice(2);
const files = readdirSync(import.meta.dirname)
  .filter((file) => file.endsWith(".test.mjs") && (!wanted.length || wanted.includes(file.split(".")[0])))
  .map((file) => `${import.meta.dirname}/${file}`);
if (!files.length) {
  console.error("No such suite.");
  process.exit(1);
}
run({ files, concurrency: files.length, timeout: 240_000 })
  .on("test:fail", () => (process.exitCode = 1))
  .compose(new spec())
  .pipe(process.stdout);
