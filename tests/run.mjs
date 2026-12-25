// Run with Bun. The Luau VM is test-only; the plugin runs inside Tern.
import { LuauState } from 'luau-web@1.5.1';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const root = join(import.meta.dirname, '..');
const dir = mkdtempSync(join(tmpdir(), 'omp-sessions-test-'));
try {
  const folder = join(dir, "demo's 測試");
  mkdirSync(folder);
  function session(id, time, title = 'Shared title') {
    const path = join(folder, `time_${id}.jsonl`);
    const lines = [{ type: 'title', title }, { type: 'session', id, cwd: folder }];
    writeFileSync(path, lines.map(line => JSON.stringify(line)).join('\n') + '\n');
    utimesSync(path, time, time);
    return path;
  }
  const live = session('alpha', 10);
  const overflow = session('overflow', 110);
  session('expired', 11);
  session('saved', 12);
  session('beta', 999);
  session('empty', 999, '');
  writeFileSync(join(folder, 'time_bad.jsonl'), 'broken\n{');
  for (let i = 0; i < 305; i++) session(`entry-${i}`, 200 + i);
  const panes = [live, overflow, join(folder, 'missing.jsonl'), null].map((omp_session_file, i) => ({ pane: 11 + i, omp_session_file }));
  writeFileSync(join(dir, 'window'), JSON.stringify({ panes }));
  writeFileSync(join(dir, 'tern'), '#!/bin/sh\n/bin/cat "$TEST_WINDOW"\n', { mode: 0o700 });
  const output = execFileSync('/usr/bin/perl', ['sessions.pl', dir, '100'], {
    cwd: root, input: JSON.stringify({ saved: true }), env: { PATH: dir, TEST_WINDOW: join(dir, 'window') },
  });
  const result = JSON.parse(output);
  assert.deepEqual(result.panes, { 11: 'alpha', 12: 'overflow' });
  assert.equal(result.history.find(e => e.id === 'alpha').path, live);
  assert.equal(result.history[0].id, 'beta');
  assert.equal(result.history.length, 303);
  for (const id of ['saved', 'alpha', 'overflow']) assert(result.history.some(e => e.id === id));
  for (const id of ['expired', 'empty', 'bad']) assert(!result.history.some(e => e.id === id));
  console.log('PASS metadata: duplicate titles, Unicode, invalid files, saved, expired and overflow sessions');
  const all = JSON.parse(execFileSync('/usr/bin/perl', ['sessions.pl', dir, '--all'], {
    cwd: root, input: '{}', env: { PATH: dir, TEST_WINDOW: join(dir, 'window') },
  }));
  assert.deepEqual(all.panes, result.panes);
  assert.equal(all.history.length, 310);
  for (const id of ['expired', 'entry-0', 'entry-304']) assert(all.history.some(e => e.id === id));
  for (const id of ['empty', 'bad']) assert(!all.history.some(e => e.id === id));
  console.log('PASS search: older headers and sessions beyond the recent limit');
} finally {
  rmSync(dir, { recursive: true, force: true });
}

const vm = await LuauState.createAsync({ report: console.log });
try {
  const source = ['tests/tern.luau', 'window.luau', 'tests/cases.luau']
    .map(file => readFileSync(join(root, file), 'utf8')).join('\n');
  await vm.loadstring(source, 'omp-sessions', true)();
  const search = readFileSync(join(root, 'search.luau'), 'utf8');
  const searchCases = readFileSync(join(root, 'tests/search.luau'), 'utf8');
  await vm.loadstring(`local program = (function()\n${search}\nend)()\n${searchCases}`, 'search', true)();
} finally {
  vm.destroy();
}
