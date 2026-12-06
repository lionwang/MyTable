#!/usr/bin/env node
// Fetch, verify and pack the prebuilt vendor binaries.
//
// The build needs binaries that are not committed to the repository:
//
//   vendor/skia-binaries   Skia static libraries + ICU data (rust-skia 0.81.0)
//   vendor/duckdb          DuckDB v2.0.1 built with MyTable's extension set
//
// `vendor/vendor.lock.json` pins the exact versions, download locations and
// SHA-256 checksums. This script downloads the pinned archives, verifies both
// the archive and every extracted file, and only then copies the files into
// place, so a fresh clone gets byte-identical binaries.
//
//   node scripts/vendor.mjs fetch    download + verify (default)
//   node scripts/vendor.mjs check    verify the worktree against the lock
//   node scripts/vendor.mjs pack     rebuild the DuckDB release archive
//
// Offline use: pass an already downloaded archive instead of hitting the
// network:
//
//   node scripts/vendor.mjs fetch \
//     --skia-archive /path/to/skia-binaries-....tar.gz \
//     --duckdb-archive /path/to/duckdb-2.0.1-win64-mytable.tar.gz
//
// Environment overrides: MYTABLE_SKIA_ARCHIVE, MYTABLE_DUCKDB_ARCHIVE,
// MYTABLE_DUCKDB_VENDOR_URL (the DuckDB archive URL; default derives it from
// the git `origin` remote so a release attached to the repo is used).

import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync, copyFileSync } from "node:fs";
import { basename, dirname, join, relative, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { gunzipSync } from "node:zlib";
import { argv, exit } from "node:process";
import { fileURLToPath } from "node:url";

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const lockPath = join(repoRoot, "vendor", "vendor.lock.json");
const cacheDir = join(repoRoot, ".zig-cache", "vendor");

const groups = ["skia", "duckdb"];
const platform = process.platform === "linux" ? "linux" : "win32";

/** The per-platform section of a lock group. */
function platformGroup(name, group) {
  const platform_group = group[platform];
  if (!platform_group) {
    throw new Error(`vendor.lock.json has no '${platform}' entry for ${name}`);
  }
  return { ...group, ...platform_group };
}

function loadLock() {
  return JSON.parse(readFileSync(lockPath, "utf8"));
}

function sha256(file) {
  if (!existsSync(file)) return null;
  return createHash("sha256").update(readFileSync(file)).digest("hex");
}

function groupDir(group, rel) {
  return join(repoRoot, ...group.root.split("/"), ...rel.split("/"));
}

// Returns a list of "missing" / "modified" problems; empty means the worktree
// matches the lock exactly.
function verifyGroup(group) {
  const problems = [];
  for (const [rel, want] of Object.entries(group.files)) {
    const file = groupDir(group, rel);
    const got = sha256(file);
    if (got === null) problems.push(`${rel}: missing`);
    else if (got !== want) problems.push(`${rel}: sha256 ${got} (expected ${want})`);
  }
  return problems;
}

function reportGroup(name, group) {
  const problems = verifyGroup(group);
  if (problems.length === 0) {
    console.log(`[ok] ${name} (${platform}) ${group.version}: ${Object.keys(group.files).length} files match the lock`);
    return true;
  }
  console.log(`[!!] ${name} (${platform}) ${group.version}: ${problems.length} file(s) missing or modified`);
  for (const p of problems) console.log(`     ${p}`);
  return false;
}

function gitOrigin() {
  const res = spawnSync("git", ["remote", "get-url", "origin"], { cwd: repoRoot, encoding: "utf8" });
  if (res.status !== 0) return null;
  let url = res.stdout.trim();
  if (!url) return null;
  // git@github.com:owner/repo.git -> https://github.com/owner/repo
  const scp = /^git@([^:]+):(.+)$/.exec(url);
  if (scp) url = `https://${scp[1]}/${scp[2]}`;
  url = url.replace(/^ssh:\/\/git@/, "https://").replace(/^git:\/\//, "https://");
  url = url.replace(/\.git$/, "").replace(/\/+$/, "");
  return url;
}

function resolveUrl(name, group, urlOverride) {
  if (urlOverride) return urlOverride;
  if (!group.url.includes("{origin}")) return group.url;
  const origin = gitOrigin();
  if (!origin) {
    throw new Error(
      `the ${name} archive URL is relative to the repository, but no git 'origin' remote is configured.\n` +
      `  Set the remote (git remote add origin <url>) or pass the archive explicitly ` +
      `(--${name}-archive <file>) / set MYTABLE_${name.toUpperCase()}_VENDOR_URL.`
    );
  }
  return group.url.replaceAll("{origin}", origin);
}

async function download(url, dest) {
  console.log(`[..] downloading ${url}`);
  mkdirSync(dirname(dest), { recursive: true });
  const proxy = process.env.HTTPS_PROXY || process.env.https_proxy || process.env.HTTP_PROXY || process.env.http_proxy;
  if (proxy) {
    // Node's fetch does not honour the proxy environment variables. Use curl
    // when one is configured (the vendor network in restricted setups).
    const res = spawnSync("curl", ["-sSL", "--fail", "-x", proxy, "-o", dest, url], {
      stdio: ["ignore", "ignore", "inherit"],
    });
    if (res.error) throw res.error;
    if (res.status !== 0) throw new Error(`download failed: curl exited ${res.status}\n  ${url}`);
  } else {
    let response;
    try {
      response = await fetch(url, {
        redirect: "follow",
        headers: { "user-agent": "mytable-vendor-fetch" },
        signal: AbortSignal.timeout(300_000),
      });
    } catch (err) {
      throw new Error(`download failed: ${err.message}\n  ${url}`);
    }
    if (!response.ok) {
      throw new Error(`download failed: HTTP ${response.status} ${response.statusText}\n  ${url}`);
    }
    writeFileSync(dest, Buffer.from(await response.arrayBuffer()));
  }
  const bytes = statSync(dest).size;
  console.log(`[ok] downloaded ${(bytes / 1048576).toFixed(1)} MB -> ${dest}`);
}

function runTar(args, options = {}) {
  const res = spawnSync("tar", args, { stdio: ["ignore", "ignore", "inherit"], ...options });
  if (res.error) throw res.error;
  if (res.status !== 0) throw new Error(`tar ${args.join(" ")} exited with ${res.status}`);
}

function toPosix(file) {
  return file.split("\\").join("/");
}

async function fetchGroup(name, group, archiveOverride, urlOverride) {
  if (verifyGroup(group).length === 0) {
    console.log(`[ok] ${name} ${group.version}: already present and verified`);
    return;
  }

  let archive;
  if (archiveOverride) {
    archive = resolve(archiveOverride);
    if (!existsSync(archive)) throw new Error(`${name} archive not found: ${archive}`);
  } else {
    const url = resolveUrl(name, group, urlOverride);
    archive = join(cacheDir, group.asset || basename(new URL(url).pathname));
    if (!existsSync(archive)) await download(url, archive);
    else console.log(`[..] using cached archive ${archive}`);
  }

  const archiveSum = sha256(archive);
  if (archiveSum !== group.sha256) {
    throw new Error(
      `archive checksum mismatch for ${archive}\n` +
      `  expected ${group.sha256}\n  got      ${archiveSum}`
    );
  }
  console.log(`[ok] archive sha256 ${archiveSum}`);

  // GNU tar on Windows treats "D:\..." as a remote host, so run it inside the
  // cache directory and use relative file names only. Archives from outside
  // the cache (--*-archive) are copied in first.
  mkdirSync(cacheDir, { recursive: true });
  const localArchive = join(cacheDir, basename(archive));
  if (resolve(archive) !== resolve(localArchive)) {
    copyFileSync(archive, localArchive);
  }

  // Extract everything into a staging directory first: a partial or corrupt
  // archive must never leave the worktree half updated. (The Skia archive
  // also contains a Rust binding library we do not use; the per-file
  // checksums decide what is copied.)
  const staging = mkdtempSync(join(cacheDir, `${name}-`));
  try {
    runTar(["-xzf", basename(localArchive), "-C", basename(staging)], { cwd: cacheDir });
    for (const [rel, want] of Object.entries(group.files)) {
      const src = join(staging, ...group.archiveRoot.split("/"), ...rel.split("/"));
      if (!existsSync(src)) {
        throw new Error(`${basename(archive)} does not contain ${group.archiveRoot}/${rel}`);
      }
      const got = sha256(src);
      if (got !== want) {
        throw new Error(`extracted ${rel} has sha256 ${got}, expected ${want}`);
      }
      const dst = groupDir(group, rel);
      mkdirSync(dirname(dst), { recursive: true });
      copyFileSync(src, dst);
      console.log(`     ${group.root}/${rel}`);
    }
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }

  const problems = verifyGroup(group);
  if (problems.length !== 0) {
    throw new Error(`verification failed after extraction:\n  ${problems.join("\n  ")}`);
  }
  console.log(`[ok] ${name} ${group.version} fetched and verified`);
}

async function fetchDuckdbLinux(name, group) {
  if (verifyGroup(group).length === 0) {
    console.log(`[ok] ${name} (${platform}) ${group.version}: already present and verified`);
    return;
  }
  const cacheDirLinux = join(cacheDir, "duckdb-linux");
  mkdirSync(cacheDirLinux, { recursive: true });

  // Official DuckDB 2.0.1 shared library.
  const archive = join(cacheDirLinux, "duckdb-shared-libs-linux-amd64.tar.gz");
  if (!existsSync(archive) || sha256(archive) !== group.libArchiveSha256) {
    await download(group.libArchive, archive);
  }
  if (sha256(archive) !== group.libArchiveSha256) {
    throw new Error(`DuckDB archive checksum mismatch: ${archive}`);
  }
  const staging = mkdtempSync(join(cacheDirLinux, "extract-"));
  try {
    runTar(["-xzf", archive, "-C", staging]);
    const libSrc = join(staging, "libduckdb.so");
    const libDst = groupDir(group, "libduckdb.so");
    mkdirSync(dirname(libDst), { recursive: true });
    copyFileSync(libSrc, libDst);
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }

  // Pinned, loadable core extensions for the same DuckDB version.
  for (const ext of group.extensions) {
    const gz = join(cacheDirLinux, `${ext}.duckdb_extension.gz`);
    const url = `${group.extensionBase}${ext}.duckdb_extension.gz`;
    if (!existsSync(gz)) await download(url, gz);
    const raw = gunzipSync(readFileSync(gz));
    const dst = groupDir(group, `extensions/${group.extensionVersion}/${group.extensionPlatform}/${ext}.duckdb_extension`);
    mkdirSync(dirname(dst), { recursive: true });
    writeFileSync(dst, raw);
  }

  const problems = verifyGroup(group);
  if (problems.length !== 0) {
    throw new Error(`verification failed after extraction:\n  ${problems.join("\n  ")}`);
  }
  console.log(`[ok] ${name} (${platform}) ${group.version} fetched and verified`);
}

function check() {
  const lock = loadLock();
  let ok = true;
  for (const name of groups) ok = reportGroup(name, platformGroup(name, lock[name])) && ok;
  if (!ok) {
    console.error("\nrun `node scripts/vendor.mjs fetch` to restore the pinned binaries");
    exit(1);
  }
}

function pack() {
  const lock = loadLock();
  const group = platformGroup("duckdb", lock.duckdb);
  const problems = verifyGroup(group);
  if (problems.length !== 0) {
    throw new Error(`cannot pack: the DuckDB files do not match the lock:\n  ${problems.join("\n  ")}`);
  }

  const outDir = join(repoRoot, ".zig-cache", "vendor-pack");
  mkdirSync(outDir, { recursive: true });
  const out = join(outDir, group.asset);
  const members = Object.keys(group.files).map((rel) =>
    [...group.archiveRoot.split("/"), ...rel.split("/")].join("/")
  );
  const vendorDir = join(repoRoot, "vendor");
  runTar(["-czf", toPosix(relative(vendorDir, out)), ...members], { cwd: vendorDir });
  const size = statSync(out).size;
  const sum = sha256(out);
  const changed = sum !== group.sha256;
  group.sha256 = sum;
  writeFileSync(lockPath, JSON.stringify(lock, null, 2) + "\n");
  console.log(`[ok] packed ${out} (${(size / 1048576).toFixed(1)} MB)`);
  console.log(`     sha256 ${sum}${changed ? " (vendor.lock.json updated)" : ""}`);
  console.log("");
  console.log("publish it as a release asset so `fetch` can use it:");
  console.log(`  gh release create ${group.release} "${out}" --title "Vendored DuckDB ${group.version}" \\`);
  console.log(`    --notes "DuckDB v${group.version} + MyTable extension set; see vendor/vendor.lock.json"`);
  console.log("or, if the release already exists:");
  console.log(`  gh release upload ${group.release} "${out}" --clobber`);
}

function parseArgs(args) {
  const command = args[0] && !args[0].startsWith("--") ? args.shift() : "fetch";
  const options = {};
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (!arg.startsWith("--")) throw new Error(`unexpected argument: ${arg}`);
    const eq = arg.indexOf("=");
    if (eq !== -1) {
      options[arg.slice(2, eq)] = arg.slice(eq + 1);
    } else {
      const value = args[++i];
      if (value === undefined) throw new Error(`missing value for ${arg}`);
      options[arg.slice(2)] = value;
    }
  }
  return { command, options };
}

async function main() {
  const { command, options } = parseArgs(argv.slice(2));
  switch (command) {
    case "fetch": {
      const lock = loadLock();
      for (const name of groups) {
        const group = platformGroup(name, lock[name]);
        if (platform === "linux" && name === "duckdb" && !options["duckdb-archive"]) {
          await fetchDuckdbLinux(name, group);
          continue;
        }
        const archiveOverride =
          options[`${name}-archive`] ||
          process.env[`MYTABLE_${name.toUpperCase()}_ARCHIVE`] ||
          null;
        const urlOverride =
          name === "duckdb" ? process.env.MYTABLE_DUCKDB_VENDOR_URL || null : null;
        await fetchGroup(name, group, archiveOverride, urlOverride);
      }
      check();
      break;
    }
    case "check":
      check();
      break;
    case "pack":
      pack();
      break;
    default:
      throw new Error(`unknown command '${command}' (use fetch, check or pack)`);
  }
}

main().catch((err) => {
  console.error(`\nerror: ${err.message}`);
  process.exit(1);
});
