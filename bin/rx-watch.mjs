#!/usr/bin/env node
// rx-watch <checkout>: each time files in the checkout settle after a change
// (100 ms without another), prints the paths that changed, one a line, then an
// empty line, for rx --stack's live sync to add just those. Uses
// macOS FSEvents through fs.watch, so it costs nothing while nothing changes.
// Paths git never tracks here (dependencies, build output, the launcher's
// state) are ignored before they cost a snapshot.
import { watch } from "node:fs";

const root = process.argv[2];
if (!root) {
  process.stderr.write("usage: rx-watch <checkout>\n");
  process.exit(2);
}

const IGNORED =
  /(^|\/)(\.git|node_modules|\.turbo|dist|\.output|\.state|\.vite|coverage|playwright-report|test-results)(\/|$)/;

let timer = null;
const pending = new Set();
watch(root, { recursive: true }, (_event, file) => {
  if (!file || IGNORED.test(String(file))) return;
  pending.add(String(file));
  clearTimeout(timer);
  timer = setTimeout(() => {
    const paths = [...pending].filter(path => !path.includes("\n"));
    pending.clear();
    process.stdout.write(`${paths.join("\n")}\n\n`);
  }, 100);
});
// rx closes the pipe when it stops; exit then instead of watching forever.
process.stdout.on("error", () => process.exit(0));
// A closed pipe shows only on the next write, and an rx killed outright
// (SIGKILL, a task runner's stop) leaves nothing to close it: exit as soon as
// the parent is gone, or a quiet checkout keeps this watcher alive for good.
const parent = process.ppid;
setInterval(() => {
  if (process.ppid !== parent) process.exit(0);
}, 2000).unref();
