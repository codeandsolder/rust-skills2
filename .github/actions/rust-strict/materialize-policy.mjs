import { createHash } from 'node:crypto';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, lstatSync, writeFileSync } from 'node:fs';

// The provider owns this one-file configuration. Preserve the actual path
// observed by opaque macros, independently of the provider checkout path.
// This is configuration, not a compiler artifact or a compilation cache.
export function materializePolicy(source, home = homedir()) {
    const bytes = readFileSync(source);
    const digest = createHash('sha256').update(bytes).digest('hex');
    const base = join(home, '.config', 'rust-skills2', 'clippy-policies', 'v1');
    mkdirSync(base, { recursive: true, mode: 0o700 });
    const root = realpathSync(base);
    const directory = join(root, digest);
    const staging = mkdtempSync(join(root, '.publish-'));
    try {
        writeFileSync(join(staging, 'clippy.toml'), bytes, { mode: 0o444, flag: 'wx' });
        try {
            renameSync(staging, directory);
        } catch (error) {
            if (!['EEXIST', 'ENOTEMPTY'].includes(error.code)) throw error;
        }
    } finally {
        rmSync(staging, { recursive: true, force: true });
    }
    const names = readdirSync(directory);
    const config = join(directory, 'clippy.toml');
    if (!lstatSync(directory).isDirectory() || names.length !== 1 || names[0] !== 'clippy.toml' ||
        !lstatSync(config).isFile() || !readFileSync(config).equals(bytes)) {
        throw new Error(`Invalid materialized Clippy policy: ${directory}`);
    }
    return directory;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    if (process.argv.length !== 3) throw new Error('Expected one provider-owned Clippy configuration path');
    console.log(materializePolicy(process.argv[2]));
}
