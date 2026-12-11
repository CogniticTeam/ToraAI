import assert from 'node:assert/strict';
import { mkdtempSync, renameSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { buildRepoMap, repoMapTool } from '../src/tools/repomap.js';

test('RepoMap immediately reflects edits, new files and deletions across turns', async t => {
  const cwd = mkdtempSync(join(tmpdir(), 'tora-map-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const src = join(cwd, 'src.js'), draft = join(cwd, 'draft.tmp');
  const stamp = new Date(2000, 0, 1);
  const write = (path, name) => {
    writeFileSync(path, 'export function ' + name + '() {}');
    utimesSync(path, stamp, stamp);
  };
  write(src, 'before');
  assert.match(await repoMapTool.execute({}, { cwd }), /fn: before/);
  write(draft, 'edited');
  renameSync(draft, src);
  write(join(cwd, 'next.js'), 'added');
  const edited = await repoMapTool.execute({}, { cwd });
  assert.match(edited, /fn: edited/);
  assert.match(edited, /fn: added/);
  assert.doesNotMatch(edited, /fn: before/);
  rmSync(src);
  assert.doesNotMatch(await repoMapTool.execute({}, { cwd }), /src\.js/);
});

test('RepoMap can still list small modules when its highest-ranked module exceeds its budget', t => {
  const cwd = mkdtempSync(join(tmpdir(), 'tora-map-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const names = Array.from({ length: 35 }, (_, i) => 'large_' + i + '_publicEntryPoint');
  writeFileSync(join(cwd, 'large.js'), names.map(name => 'export function ' + name + '() {}').join('\n'));
  writeFileSync(join(cwd, 'tiny.js'), 'export function findMe() {}');
  const map = buildRepoMap(cwd, { maxChars: 400 });
  assert.ok(map.text.length <= 400);
  assert.equal(map.truncated, true);
  assert.match(map.text, /fn: findMe/);
});

test('RepoMap reserves space for symbols when top-level names or every module are large', t => {
  const cwd = mkdtempSync(join(tmpdir(), 'tora-map-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  for (let i = 0; i < 12; i++) {
    const text = Array.from({ length: 35 }, (_, n) => 'export function sample_' + n + '_publicEntryPoint() {}').join('\n');
    writeFileSync(join(cwd, 'x'.repeat(80) + i + '.js'), text);
  }
  const map = buildRepoMap(cwd, { maxChars: 600 });
  assert.ok(map.text.length <= 600);
  assert.equal(map.truncated, true);
  assert.match(map.text, /fn: sample_0_publicEntryPoint/);
});

test('project instructions refresh after atomic replacement with the original mtime and respect the context budget', async t => {
  const { loadProjectInstructions } = await import('../src/prompt.js');
  const cwd = mkdtempSync(join(tmpdir(), 'tora-instructions-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const path = join(cwd, 'AGENTS.md'), draft = join(cwd, 'draft.tmp');
  const stamp = new Date(2000, 0, 1);
  for (const [file, content] of [[path, 'one'], [draft, 'two']]) {
    writeFileSync(file, content + '写'.repeat(20_000));
    utimesSync(file, stamp, stamp);
  }
  const read = limit => loadProjectInstructions(cwd, { maxChars: limit, maxTotalChars: 12 }).sources[0];
  assert.equal(read(3).text, 'one');
  renameSync(draft, path);
  assert.equal(read(3).text, 'two');
  assert.equal(read(9).text, 'two' + '写'.repeat(6));
  assert.equal(read(100_000).text, 'two' + '写'.repeat(9));
  assert.ok(read(100_000).truncated);
});
