import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { materializePolicy } from '../.github/actions/rust-strict/materialize-policy.mjs';

test('policy identity follows exact bytes rather than checkout paths', (t) => {
    const root = mkdtempSync(join(tmpdir(), 'clippy-policy-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const first = join(root, 'first.toml');
    const second = join(root, 'second.toml');
    writeFileSync(first, 'allow-panic-in-tests = false\n');
    writeFileSync(second, readFileSync(first));
    const a = materializePolicy(first, root);
    assert.equal(materializePolicy(second, root), a);
    writeFileSync(second, 'allow-panic-in-tests = true\n');
    const b = materializePolicy(second, root);
    assert.notEqual(a, b);
    assert.equal(readFileSync(join(a, 'clippy.toml'), 'utf8'), 'allow-panic-in-tests = false\n');
    assert.equal(readFileSync(join(b, 'clippy.toml'), 'utf8'), 'allow-panic-in-tests = true\n');
    writeFileSync(join(a, '.clippy.toml'), 'allow-panic-in-tests = true\n');
    assert.throws(() => materializePolicy(first, root), /Invalid materialized Clippy policy/);
});

test('concurrent providers publish exactly one complete configuration', async (t) => {
    const root = mkdtempSync(join(tmpdir(), 'clippy-policy-'));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const home = join(root, 'home');
    mkdirSync(home);
    const policy = join(root, 'policy.toml');
    writeFileSync(policy, 'allow-panic-in-tests = false\n');
    const script = fileURLToPath(new URL('../.github/actions/rust-strict/materialize-policy.mjs', import.meta.url));
    const run = promisify(execFile);
    const paths = await Promise.all(Array.from({ length: 8 }, async () =>
        (await run(process.execPath, [script, policy], { env: { ...process.env, HOME: home } })).stdout.trim()));
    assert.equal(new Set(paths).size, 1);
    assert.deepEqual(readdirSync(dirname(paths[0])), [paths[0].split('/').at(-1)]);
    assert.deepEqual(readFileSync(join(paths[0], 'clippy.toml')), readFileSync(policy));
});
