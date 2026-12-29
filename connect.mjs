#!/usr/bin/env node
// Switches the shared review on in a repository, and keeps its two tokens the same in all of them.
const usage = `node connect.mjs on OWNER/REPO [options]   opens a draft pull request that adds the review
    --by-label            a review runs only when the label review-again is set, never by itself
    --check "COMMAND"     what must pass before the fixer pushes (default: bash scripts/check.sh)
    --tests-on RUNNER     where that runs (default: ubuntu-latest)
    --size SIZE           normal, large or deep: how thorough a review is (default: normal)
node connect.mjs tokens                    asks for the two tokens and sets them in every connected repository
node connect.mjs print [options]           prints the file that "on" adds`;

import { spawnSync } from "node:child_process";
import { createInterface } from "node:readline";
import { Writable } from "node:stream";
import { parseArgs } from "node:util";

const SHARED = "mkj777/claude-review";
const FILE = ".github/workflows/claude-review.yml";
const BRANCH = "chore/claude-review";
const TOKENS = {
  CLAUDE_CODE_OAUTH_TOKEN: { prefix: "sk-ant-", from: "`claude setup-token` in a terminal" },
  FIXER_TOKEN: {
    prefix: "github_pat_",
    from: "https://github.com/settings/personal-access-tokens/new?name=claude-review+fixer&expires_in=366&contents=write (All repositories)",
  },
};

const LABELS = {
  "review-again": ["5319e7", "Starts another review of this pull request"],
  "auto-merge": ["0e8a16", "Merges this pull request once the review is settled and all checks are green"],
  "review-normal": ["c5def5", "Review with up to 3 agents on Sonnet"],
  "review-large": ["c5def5", "Review with up to 5 agents on Opus"],
  "review-deep": ["c5def5", "Review with up to 10 agents on Opus at high effort"],
};

const die = (text) => { console.error(text); process.exit(1); };

function run(command, args, input) {
  const r = spawnSync(command, args, { input, encoding: "utf8", env: { ...process.env, GCM_INTERACTIVE: "never", GIT_TERMINAL_PROMPT: "0" } });
  if (r.error) die(`${command} did not start: ${r.error.message}`);
  return { ok: r.status === 0, out: r.stdout.trim(), err: r.stderr.trim() };
}
const gh = (args, input) => {
  const r = run("gh", args, input);
  if (!r.ok) die(`gh ${args.slice(0, 3).join(" ")} failed: ${r.err}`);
  return r.out;
};

// The tokens lie in the keychain of the system, through git's credential helper.
const credential = (action, name, more = "") =>
  run("git", ["-c", "credential.provider=generic", "credential", action], `protocol=https\nhost=claude-review.invalid\nusername=${name}\n${more}\n`);
const kept = (name) => credential("fill", name).out.match(/^password=(.+)$/m)?.[1];

const caller = ({ "by-label": byLabel, check, "tests-on": testsOn, size }) => `name: Claude Review

# When a review starts is decided here; the review itself, its model and its rules are in ${SHARED}.
on:
  pull_request:
    types: [${byLabel ? "" : "ready_for_review, "}labeled, synchronize]

jobs:
  review:
    uses: ${SHARED}/.github/workflows/review.yml@main
    permissions:
      contents: read
      pull-requests: write
      checks: read
      statuses: read
${check || testsOn || size ? "    with:\n" : ""}${check ? `      check: ${JSON.stringify(check)}\n` : ""}${testsOn ? `      tests-on: ${testsOn}\n` : ""}${size ? `      size: ${size}\n` : ""}    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: \${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      FIXER_TOKEN: \${{ secrets.FIXER_TOKEN }}
`;

const fileOf = (repo, path) => {
  const r = run("gh", ["api", `repos/${repo}/contents/${path}`]);
  if (r.ok) return JSON.parse(r.out);
  if (/HTTP 404/.test(r.err)) return null;
  die(`${repo}/${path} could not be read: ${r.err}`);
};
const textOf = (file) => Buffer.from(file.content, "base64").toString();
const connected = (file) => file !== null && textOf(file).includes(`${SHARED}/`);

// Sets the tokens from the keychain and says which are missing.
function setTokens(repo) {
  const there = gh(["secret", "list", "-R", repo, "--json", "name", "--jq", ".[].name"]).split("\n");
  for (const name of Object.keys(TOKENS)) {
    const value = kept(name);
    if (value) gh(["secret", "set", name, "-R", repo], value);
    console.log(`${repo}: ${name} ${value ? "set" : there.includes(name) ? "kept as it was" : "MISSING, run: node connect.mjs tokens"}`);
  }
}

function on(repo, options) {
  const { default_branch: base } = JSON.parse(gh(["api", `repos/${repo}`]));
  const file = fileOf(repo, FILE);
  setTokens(repo);
  for (const [label, [color, description]] of Object.entries(LABELS)) gh(["label", "create", label, "-R", repo, "--force", "--color", color, "--description", description]);
  if (connected(file)) {
    run("gh", ["workflow", "enable", "claude-review.yml", "-R", repo]);
    console.log(`${repo} uses the shared review already.`);
    if (!textOf(file).includes("checks: read")) console.log(`The label auto-merge needs "checks: read" and "statuses: read" under "permissions" in its ${FILE}.`);
    if (!/\bsynchronize\b/.test(textOf(file))) console.log(`auto-merge goes on by itself after a fix only with "synchronize" under "types" in its ${FILE}.`);
    return;
  }
  if (!options.check && !fileOf(repo, "scripts/check.sh")) {
    console.log(`${repo} has no scripts/check.sh and no --check is given: the review works, but the fixer cannot push.`);
  }
  const head = gh(["api", `repos/${repo}/git/ref/heads/${base}`, "--jq", ".object.sha"]);
  gh(["api", `repos/${repo}/git/refs`, "-f", `ref=refs/heads/${BRANCH}`, "-f", `sha=${head}`]);
  gh(["api", "-X", "PUT", `repos/${repo}/contents/${FILE}`, "--input", "-"], JSON.stringify({
    message: "ci: use the shared review",
    branch: BRANCH,
    content: Buffer.from(caller(options)).toString("base64"),
    ...(file && { sha: file.sha }),
  }));
  const when = options["by-label"] ? "nur, wenn du das Label `review-again` setzt" : "einmal, wenn ein PR auf „ready for review“ geht";
  console.log(gh(["pr", "create", "-R", repo, "--draft", "--base", base, "--head", BRANCH, "--title", "Gemeinsames Review einschalten",
    "--body", `Schaltet das gemeinsame Review aus [${SHARED}](https://github.com/${SHARED}) ein. Es läuft ${when}. Mit dem Label \`auto-merge\` wird der PR danach von selbst gemerged. Der Ablauf selbst liegt dort, hier steht nur, wann er startet.`]));
}

async function ask(question) {
  const silent = new Writable({ write: (_chunk, _encoding, done) => done() });
  const input = createInterface({ input: process.stdin, output: silent, terminal: process.stdin.isTTY });
  process.stdout.write(question);
  const answer = await new Promise((resolve) => { input.once("line", resolve); input.once("close", () => resolve("")); });
  input.close();
  console.log();
  return answer.trim();
}

async function tokens() {
  if (!process.stdin.isTTY) die("Run this in a terminal: it asks for the tokens.");
  for (const [name, { prefix, from }] of Object.entries(TOKENS)) {
    const old = kept(name);
    const value = await ask(`${name}\n  from: ${from}\n  paste it (not shown)${old ? ", or Enter to keep the one in the keychain" : ""}: `);
    if (!value && old) continue;
    if (!value.startsWith(prefix)) die(`That is no ${name}: it starts with ${prefix}`);
    if (!credential("approve", name, `password=${value}\n`).ok || kept(name) !== value) die("The keychain did not take it.");
  }
  const repos = gh(["repo", "list", "--no-archived", "--limit", "500", "--json", "nameWithOwner", "--jq", ".[].nameWithOwner"]).split("\n");
  for (const repo of repos) if (repo === SHARED || connected(fileOf(repo, FILE))) setTokens(repo);
}

const { values, positionals: [command, repo, ...rest] } = parseArgs({
  allowPositionals: true,
  options: { "by-label": { type: "boolean" }, check: { type: "string" }, "tests-on": { type: "string" }, size: { type: "string" } },
});
if (![undefined, "normal", "large", "deep"].includes(values.size)) die(usage);
if (command === "on" && /^[\w.-]+\/[\w.-]+$/.test(repo ?? "") && !rest.length) on(repo, values);
else if (command === "tokens" && !repo) await tokens();
else if (command === "print" && !repo) process.stdout.write(caller(values));
else die(usage);
