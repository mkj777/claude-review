// Tests what connect.mjs tells GitHub, with a stub instead of `gh`: a program that answers from a file and writes down what it is asked.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test } from "node:test";

const dir = mkdtempSync(join(tmpdir(), "connect-"));
after(() => rmSync(dir, { recursive: true, force: true }));
const connect = join(import.meta.dirname, "..", "connect.mjs");
// Loaded before connect.mjs, so that no real `gh` or keychain is ever asked.
writeFileSync(join(dir, "stub.mjs"), `
import child from "node:child_process";
import { appendFileSync, readFileSync } from "node:fs";
import { syncBuiltinESMExports } from "node:module";
const answers = JSON.parse(readFileSync(process.env.STUB + "/answers.json", "utf8"));
child.spawnSync = (command, args, { input } = {}) => {
  const line = args.join(" ");
  if (command !== "gh") return { status: 1, stdout: "", stderr: "" };
  appendFileSync(process.env.STUB + "/calls", JSON.stringify({ line, input }) + "\\n");
  const found = answers.find(([part]) => line.includes(part));
  if (found?.[1]?.err) return { status: 1, stdout: "", stderr: found[1].err };
  return found?.[1] === null ? { status: 1, stdout: "", stderr: "gh: Not Found (HTTP 404)" } : { status: 0, stdout: found?.[1] ?? "", stderr: "" };
};
syncBuiltinESMExports();
`);

const print = (...more) => spawnSync(process.execPath, [connect, "print", ...more], { encoding: "utf8" }).stdout;
const file = (text) => JSON.stringify({ sha: "f", content: Buffer.from(text).toString("base64") });
const lines = (...values) => values.map((value) => JSON.stringify(value)).join("\n");
function run(args, answers) {
  writeFileSync(join(dir, "answers.json"), JSON.stringify([...answers,
    ["secret list", "CLAUDE_CODE_OAUTH_TOKEN\nFIXER_TOKEN"], ["git/ref/heads", "abc"]]));
  writeFileSync(join(dir, "calls"), "");
  const { status, stdout, stderr } = spawnSync(process.execPath, ["--import", `file://${join(dir, "stub.mjs").replaceAll("\\", "/")}`, connect, ...args],
    { encoding: "utf8", env: { ...process.env, STUB: dir } });
  assert.equal(status, 0, stderr);
  const calls = readFileSync(join(dir, "calls"), "utf8").trim().split("\n").filter(Boolean).map((line) => JSON.parse(line));
  return { out: stdout, calls, call: (part) => calls.find(({ line }) => line.includes(part)) };
}
const repo = ["api repos/o/r", JSON.stringify({ default_branch: "main" })];
// The first answer whose text is part of the call counts, so the general one comes last.
const on = (text, ...answers) => run(["on", "o/r"], [...answers, ["contents/.github/workflows/claude-review.yml", text && file(text)], ["rulesets?", ""], ["pulls?", ""], ["pr list", ""], repo]);
const old = print().replace("statuses: write", "statuses: read").replace("opened, ready_for_review, labeled, synchronize", "ready_for_review, labeled");

test("a connected repository gets a ruleset of its own, and the protection of the branch is not touched", () => {
  const { calls, call } = on(print());
  const rules = JSON.parse(call("-X POST repos/o/r/rulesets").input);
  assert.deepEqual(rules.rules[0].parameters.required_status_checks, [{ context: "review / settled" }]);
  assert.deepEqual(rules.conditions.ref_name.include, ["~DEFAULT_BRANCH"]);
  assert.equal(rules.enforcement, "active");
  assert(!calls.some(({ line }) => line.includes("/protection")));
});

test("the ruleset is there already: it is updated, not added again", () => {
  const { call } = on(print(), ["rulesets?", lines({ id: 1, name: "other" }, { id: 5, name: "claude-review" })]);
  assert(call("-X PUT repos/o/r/rulesets/5"));
  assert(!call("-X POST repos/o/r/rulesets"));
});

test("a file from before the lock is changed in a pull request first, and nothing is locked", () => {
  const { call, out } = on(old);
  assert(!call("-X POST repos/o/r/rulesets"));
  const text = Buffer.from(JSON.parse(call("-X PUT repos/o/r/contents").input).content, "base64").toString();
  assert.equal(text, old.replace("statuses: read", "statuses: write").replace("[ready_for_review, labeled]", "[ready_for_review, labeled, opened, synchronize]"));
  assert(call("pr create").line.includes("--draft"));
  assert.match(out, /run the same command again/);
});

test("that pull request is open already: no second one", () => {
  const { call } = on(old, ["pr list", "https://example.com/1"]);
  assert(!call("pr create") && !call("git/refs"));
});

test("a file that cannot be changed like that is left alone", () => {
  const { call, out } = on(old.replace("[ready_for_review, labeled]", "\n      - ready_for_review\n      - labeled"));
  assert(!call("pr create") && !call("-X POST repos/o/r/rulesets"));
  assert.match(out, /not locked\. Its/);
});

test("reviews only by label: no lock, and one from before goes", () => {
  const { call } = on(print("--by-label"), ["rulesets?", lines({ id: 5, name: "claude-review" })]);
  assert(call("-X DELETE repos/o/r/rulesets/5"));
  assert(!call("-X POST repos/o/r/rulesets"));
});

test("without the token no review can run: no lock", () => {
  assert(!on(print(), ["secret list", "FIXER_TOKEN"]).call("-X POST repos/o/r/rulesets"));
});

test("a repository without the review gets the file, and nothing is locked", () => {
  const { call } = on(null, ["-X PUT repos/o/r/contents", ""]);
  assert(call("pr create") && !call("-X POST repos/o/r/rulesets"));
});

test("open pull requests that are done already are let through, others are named", () => {
  const { calls, out } = on(print(),
    ["pulls?", lines(...[1, 2, 3, 4, 5, 6].map((number) => ({ number, draft: number === 6, sha: `s${number}`, exempt: number === 3 })))],
    ["commits/s5/status", lines({ context: "review / settled" })],
    ["head_sha=s4", lines({ status: "in_progress" })],
    ["pulls/1/reviews", lines({ id: 1 })], ["pulls/4/reviews", lines({ id: 1 })]);
  assert.deepEqual(calls.filter(({ line }) => line.includes("state=success")).map(({ line }) => line.match(/statuses\/(\w+)/)[1]), ["s1", "s3"]);
  // Also the draft, or its next run would use the claude-review.yml from before the lock.
  assert.equal(calls.filter(({ line }) => /pulls\/\d --jq/.test(line)).length, 6);
  assert.doesNotMatch(out, /#6/);
  assert.match(out, /#2: has no review yet/);
  assert.match(out, /#4: its review runs/);
});

test("off takes the lock away before the review is off", () => {
  const { calls } = run(["off", "o/r"], [["rulesets?", lines({ id: 5, name: "claude-review" })]]);
  assert(calls.findIndex(({ line }) => line.includes("-X DELETE repos/o/r/rulesets/5")) < calls.findIndex(({ line }) => line.startsWith("workflow disable")));
});

const noRulesets = ["rulesets?", { err: "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" }];

test("a plan without rulesets: on says that nothing is locked, off switches the review off", () => {
  const locking = on(print(), noRulesets);
  assert.match(locking.out, /not locked, as its plan/);
  assert(!locking.call("-X POST repos/o/r/rulesets") && !locking.call("pulls?"));
  assert(run(["off", "o/r"], [noRulesets]).call("workflow disable"));
});

test("pass lets the newest commit through", () => {
  const { call } = run(["pass", "o/r", "7"], [["pulls/7", "abcdef0123"]]);
  assert(call("statuses/abcdef0123").line.includes("context=review / settled"));
});
