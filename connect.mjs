#!/usr/bin/env node
// Switches the shared review on in a repository, and keeps its two tokens the same in all of them.
const usage = `node connect.mjs on OWNER/REPO [options]   opens a draft pull request that adds the review; once that is merged, run it again:
                                           then GitHub merges nothing before the review and the fixer are done
    --by-label            a review runs only when the label review-again is set, never by itself
    --check "COMMAND"     what must pass before the fixer pushes (default: bash scripts/check.sh)
    --tests-on RUNNER     where that runs (default: ubuntu-latest)
    --size SIZE           normal, large or deep: how thorough a review is (default: normal)
node connect.mjs on --all                  the same for every connected repository
node connect.mjs off OWNER/REPO            takes that lock away and switches the review off
node connect.mjs pass OWNER/REPO NUMBER    in an emergency: lets the newest commit of a pull request through without a review
node connect.mjs tokens                    asks for the two tokens and sets them in every connected repository
node connect.mjs print [options]           prints the file that "on" adds`;

import { spawnSync } from "node:child_process";
import { createInterface } from "node:readline";
import { Writable } from "node:stream";
import { parseArgs } from "node:util";

const SHARED = "mkj777/claude-review";
const FILE = ".github/workflows/claude-review.yml";
const BRANCH = "chore/claude-review";
// The status that gate.sh sets, and the ruleset that requires it. A ruleset of its own leaves the protection of the branch as it is.
const GATE = "review / settled";
const RULESET = "claude-review";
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
    types: [${byLabel ? "" : "opened, ready_for_review, "}labeled, synchronize]

jobs:
  review:
    uses: ${SHARED}/.github/workflows/review.yml@main
    permissions:
      contents: read
      pull-requests: write
      checks: read
      statuses: write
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
  const missing = [];
  for (const name of Object.keys(TOKENS)) {
    const value = kept(name);
    if (value) gh(["secret", "set", name, "-R", repo], value);
    else if (!there.includes(name)) missing.push(name);
    console.log(`${repo}: ${name} ${value ? "set" : there.includes(name) ? "kept as it was" : "MISSING, run: node connect.mjs tokens"}`);
  }
  return missing;
}

const parsed = (out) => out.split("\n").filter(Boolean).map((line) => JSON.parse(line));
const list = (path, jq) => parsed(gh(["api", "--paginate", path, "--jq", jq]));
// The id of the ruleset, undefined if there is none, null if the plan of the repository has no rulesets. Any other 403 ends the program: the lock may be there.
function ruleset(repo) {
  const r = run("gh", ["api", "--paginate", `repos/${repo}/rulesets?includes_parents=false`, "--jq", ".[] | {id, name}"]);
  if (r.ok) return parsed(r.out).find(({ name }) => name === RULESET)?.id;
  if (/Upgrade to GitHub .*\(HTTP 403\)/.test(r.err)) return null;
  die(`The rulesets of ${repo} could not be read: ${r.err}`);
}

// What the lock needs of a claude-review.yml: runs for pull requests that open and for pushes, and the right to set the status.
const lockable = (text) => text
  .replace(/^( *statuses: )read\b/m, "$1write")
  .replace(/^( *types: \[)([^\]]*)\]/m, (_all, start, types) => {
    const old = types.split(",").map((type) => type.trim()).filter(Boolean);
    return `${start}${[...new Set([...old, "opened", "synchronize"])].join(", ")}]`;
  });
const ready = (text) => /^ *statuses: write\b/m.test(text) && /^ *types: \[.*\bopened\b.*\]/m.test(text) && /^ *types: \[.*\bsynchronize\b.*\]/m.test(text);

function pass(repo, sha, description) {
  gh(["api", `repos/${repo}/statuses/${sha}`, "-f", "state=success", "-f", `context=${GATE}`, "-f", `description=${description}`]);
}

function lock(repo, base) {
  const rules = JSON.stringify({
    name: RULESET, target: "branch", enforcement: "active",
    conditions: { ref_name: { include: ["~DEFAULT_BRANCH"], exclude: [] } },
    // Not bound to GitHub Actions, so that `pass` works.
    rules: [{ type: "required_status_checks", parameters: { strict_required_status_checks_policy: false, required_status_checks: [{ context: GATE }] } }],
  });
  const id = ruleset(repo);
  if (id === null) return console.log(`${repo}: not locked, as its plan on GitHub has no rulesets for it.`);
  gh(["api", "-X", id ? "PUT" : "POST", `repos/${repo}/rulesets${id ? `/${id}` : ""}`, "--input", "-"], rules);
  console.log(`${repo}: locked, GitHub merges into ${base} only what has "${GATE}".`);
  // Pull requests that were done before this have no status, and nothing would start for them any more.
  const pulls = list(`repos/${repo}/pulls?state=open&base=${encodeURIComponent(base)}&per_page=100`,
    ".[] | {number, draft, sha: .head.sha, exempt: (.user.type == \"Bot\" or .head.repo.full_name != .base.repo.full_name)}");
  for (const { number, draft, sha, exempt } of pulls) {
    // GitHub takes claude-review.yml from the merge it prepared for the pull request, and prepares it anew only when somebody asks. An older one may not set the status.
    gh(["api", `repos/${repo}/pulls/${number}`, "--jq", ".mergeable"]);
    if (draft) continue;
    if (list(`repos/${repo}/commits/${sha}/status?per_page=100`, ".statuses[] | {context}").some(({ context }) => context === GATE)) continue;
    const runs = list(`repos/${repo}/actions/workflows/claude-review.yml/runs?head_sha=${sha}`, ".workflow_runs[] | {status}");
    const reviews = list(`repos/${repo}/pulls/${number}/reviews?per_page=100`,
      ".[] | select(.user.login == \"github-actions[bot]\" and ((.body // \"\") | contains(\"<!-- claude-review -->\"))) | {id}");
    if (runs.some(({ status }) => status !== "completed")) console.log(`  #${number}: its review runs. If it stays locked after that: node connect.mjs pass ${repo} ${number}`);
    else if (exempt || reviews.length) {
      pass(repo, sha, exempt ? "Gets no review" : "Reviewed before the lock");
      console.log(`  #${number}: ${exempt ? "gets no review" : "was reviewed already"}, so it may be merged.`);
    } else console.log(`  #${number}: has no review yet, the label review-again starts one.`);
  }
}

function unlock(repo) {
  const id = ruleset(repo);
  if (id) gh(["api", "-X", "DELETE", `repos/${repo}/rulesets/${id}`]);
  return Boolean(id);
}

// Opens a draft pull request with FILE and prints its address.
function propose(repo, base, file, content, { branch, message, title, body }) {
  const open = gh(["pr", "list", "-R", repo, "--head", branch, "--json", "url", "--jq", ".[].url"]);
  if (open) return console.log(`${repo}: ${open} is open already.`);
  const head = gh(["api", `repos/${repo}/git/ref/heads/${base}`, "--jq", ".object.sha"]);
  gh(["api", `repos/${repo}/git/refs`, "-f", `ref=refs/heads/${branch}`, "-f", `sha=${head}`]);
  gh(["api", "-X", "PUT", `repos/${repo}/contents/${FILE}`, "--input", "-"], JSON.stringify({
    message, branch, content: Buffer.from(content).toString("base64"), ...(file && { sha: file.sha }),
  }));
  console.log(gh(["pr", "create", "-R", repo, "--draft", "--base", base, "--head", branch, "--title", title, "--body", body]));
}

function on(repo, options) {
  const { default_branch: base } = JSON.parse(gh(["api", `repos/${repo}`]));
  const file = fileOf(repo, FILE);
  const missing = setTokens(repo);
  for (const [label, [color, description]] of Object.entries(LABELS)) gh(["label", "create", label, "-R", repo, "--force", "--color", color, "--description", description]);
  if (repo === SHARED || connected(file)) {
    const text = textOf(file);
    run("gh", ["workflow", "enable", "claude-review.yml", "-R", repo]);
    if (!/\bready_for_review\b/.test(text)) {
      unlock(repo);
      console.log(`${repo}: reviews start only by label here, so the merge is not locked.`);
    } else if (missing.includes("CLAUDE_CODE_OAUTH_TOKEN")) {
      console.log(`${repo}: not locked, as no review can run without CLAUDE_CODE_OAUTH_TOKEN.`);
    } else if (ready(text)) {
      lock(repo, base);
    } else if (!ready(lockable(text))) {
      console.log(`${repo}: not locked. Its ${FILE} needs "statuses: write" under "permissions" and "opened" and "synchronize" under "types". Then run this again.`);
    } else {
      propose(repo, base, file, lockable(text), {
        branch: `${BRANCH}-lock`,
        message: "ci: let the shared review lock the merge",
        title: "Mergen erst nach Review und Fixer: Vorbereitung",
        body: `Der gemeinsame Ablauf aus [${SHARED}](https://github.com/${SHARED}#mergen-erst-wenn-alles-fertig-ist) darf damit melden, wann Review und Fixer fertig sind, und läuft auch bei Pushes. Gesperrt wird erst danach: Nach dem Merge \`node connect.mjs on ${repo}\` noch einmal ausführen.`,
      });
      console.log(`${repo}: not locked yet. Merge this, then run the same command again.`);
    }
    return;
  }
  if (!options.check && !fileOf(repo, "scripts/check.sh")) {
    console.log(`${repo} has no scripts/check.sh and no --check is given: the review works, but the fixer cannot push.`);
  }
  const when = options["by-label"] ? "nur, wenn du das Label `review-again` setzt" : "einmal, wenn ein PR auf „ready for review“ geht";
  propose(repo, base, file, caller(options), {
    branch: BRANCH,
    message: "ci: use the shared review",
    title: "Gemeinsames Review einschalten",
    body: `Schaltet das gemeinsame Review aus [${SHARED}](https://github.com/${SHARED}) ein. Es läuft ${when}. Mit dem Label \`auto-merge\` wird der PR danach von selbst gemerged. Der Ablauf selbst liegt dort, hier steht nur, wann er startet.`,
  });
  if (!options["by-label"]) console.log(`${repo}: after merging this, run the same command again. It then locks the merge until review and fixer are done.`);
}

function off(repo) {
  console.log(`${repo}: ${unlock(repo) ? "the lock is gone" : "there was no lock"}.`);
  gh(["workflow", "disable", "claude-review.yml", "-R", repo]);
  console.log(`${repo}: the review is off. "on" switches both on again.`);
}

// Every connected repository.
const all = () => gh(["repo", "list", "--no-archived", "--limit", "500", "--json", "nameWithOwner", "--jq", ".[].nameWithOwner"]).split("\n")
  .filter((repo) => repo === SHARED || connected(fileOf(repo, FILE)));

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
  for (const repo of all()) setTokens(repo);
}

const { values, positionals: [command, repo, ...rest] } = parseArgs({
  allowPositionals: true,
  options: { all: { type: "boolean" }, "by-label": { type: "boolean" }, check: { type: "string" }, "tests-on": { type: "string" }, size: { type: "string" } },
});
if (![undefined, "normal", "large", "deep"].includes(values.size)) die(usage);
const named = /^[\w.-]+\/[\w.-]+$/.test(repo ?? "");
if (command === "on" && values.all && !repo) for (const each of all()) on(each, values);
else if (command === "on" && named && !values.all && !rest.length) on(repo, values);
else if (command === "off" && named && !rest.length) off(repo);
else if (command === "pass" && named && /^\d+$/.test(rest[0] ?? "") && rest.length === 1) {
  const sha = gh(["api", `repos/${repo}/pulls/${rest[0]}`, "--jq", ".head.sha"]);
  pass(repo, sha, "Let through by hand");
  console.log(`${repo}#${rest[0]} may be merged at ${sha.slice(0, 7)}. A new commit is locked again.`);
}
else if (command === "tokens" && !repo) await tokens();
else if (command === "print" && !repo) process.stdout.write(caller(values));
else die(usage);
