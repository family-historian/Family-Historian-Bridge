import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPT = join(dirname(fileURLToPath(import.meta.url)), "build-release-branch.sh");
const GIT_ENV = {
  ...process.env,
  GIT_AUTHOR_NAME: "Test",
  GIT_AUTHOR_EMAIL: "test@example.invalid",
  GIT_COMMITTER_NAME: "Test",
  GIT_COMMITTER_EMAIL: "test@example.invalid",
};

/** Throwaway repo holding `files`, committed and tagged v1.0.0. */
function makeRepo(files) {
  const dir = mkdtempSync(join(tmpdir(), "release-branch-test-"));
  const git = (...args) => execFileSync("git", args, { cwd: dir, env: GIT_ENV, encoding: "utf8" });
  git("init", "-q", "-b", "main");
  for (const file of files) {
    mkdirSync(dirname(join(dir, file)), { recursive: true });
    writeFileSync(join(dir, file), `${file}\n`);
  }
  git("add", "-A");
  git("commit", "-q", "-m", "fixture");
  git("tag", "v1.0.0");
  return { dir, git };
}

function releaseFiles({ dir, git }, cwd = dir) {
  execFileSync("bash", [SCRIPT, "1.0.0"], { cwd, env: GIT_ENV, encoding: "utf8" });
  return git("ls-tree", "-r", "--name-only", "release").trim().split("\n").sort();
}

test("release branch drops Teaching/, .claude/ and .serena/ and the internal files, keeps the rest", (t) => {
  const repo = makeRepo([
    "README.md",
    "server/src/index.ts",
    "docs/user-guide.md",
    "docs/release.md",
    "docs/agents/issue-tracker.md",
    "docs/agents/domain.md",
    "Teaching/lesson-1.md",
    "Teaching/notes/deep.md",
    ".claude/settings.json",
    ".serena/project.yml",
    ".serena/memories/issue_tracker.md",
    ".serena/memories/core.md",
  ]);
  t.after(() => rmSync(repo.dir, { recursive: true, force: true }));

  assert.deepEqual(releaseFiles(repo), [
    "README.md",
    "docs/agents/domain.md",
    "docs/user-guide.md",
    "server/src/index.ts",
  ]);
});

test("release branch still builds when none of the internal paths exist at the tag", (t) => {
  const repo = makeRepo(["README.md", "server/src/index.ts"]);
  t.after(() => rmSync(repo.dir, { recursive: true, force: true }));

  assert.deepEqual(releaseFiles(repo), ["README.md", "server/src/index.ts"]);
});

test("release branch is stripped the same when the script runs from a subfolder", (t) => {
  const repo = makeRepo(["README.md", "scripts/x.sh", "Teaching/lesson-1.md", "docs/release.md"]);
  t.after(() => rmSync(repo.dir, { recursive: true, force: true }));

  assert.deepEqual(releaseFiles(repo, join(repo.dir, "scripts")), ["README.md", "scripts/x.sh"]);
});
