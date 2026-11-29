#!/usr/bin/env node
// intake-all.mjs — move the rows the user filled in into the vault.
//
// Two sources, same rules:
//
//   sheet  the private Google Sheet from `vault-sheet-init` (agent reads it
//          itself; needs a connected Google account)
//   file   the local form from `vault-form` (the user fills it on their own
//          phone and sends it back; no Google account needed)
//
// Values are never printed, never logged, and never written to a temp file.
// Once a row is handled, only its password cell is cleared (sheet) or the
// row is rewritten with site + username only (file) and read back to confirm — a row
// that failed to store is cleared the same way, so no password is left waiting on
// disk. The form file and its copies under attachments/ are then shredded and
// deleted, and a failed row is reported so it can be filled in again.
//
// Source choice: --source auto (default) uses the sheet when the config holds a
// sheet id and the sheet is readable, and otherwise the local form. A sheet that
// cannot be read falls back to the form once — no retry loop.
//
// Output (one line per row):
//   ok site=<name> row=<n> cleared=yes|no
//   skip empty
//   note fallback=file reason=<read|config|gog>
//   shredded file=<path> removed=<yes|no> attachments=<n> home=<n>
//   fail code=<incomplete|site|chars|store|clear|read|range|config> row=<n> cleared=<yes|no>
//   sheet deleted=yes id_masked=<first 6 chars…>      (only with --delete-sheet / --drop-sheet)
//   sheet deleted=no reason=<rows-remaining|cleared-no|user-sheet|no-sheet-configured|delete-failed> [id_masked=]
//
// The sheet file (P-29): clearing a cell leaves the value in the sheet's VERSION
// HISTORY. Only deleting the file removes it. So `--delete-sheet` deletes the
// configured sheet after a clean intake, and `--drop-sheet` deletes it without
// an intake. Both are opt-in, both refuse a sheet this tool did not create (the
// config's `sheet_created` must be "yes"), and both refuse while any value is
// still in the sheet (rows-remaining / cleared-no): deleting then would destroy
// a password the caller never stored.
//
// Exit codes: 0 all rows handled · 1 any row failed
// (a failed delete is a warning line, not an exit code: the values are already in
//  the vault, and this CLI's exit code means "were the rows stored".)

import fs from "node:fs";
import path from "node:path";
import {
  REPO,
  attachmentCopies,
  driveDelete,
  formatOf,
  inboxPath,
  loadConfig,
  maskId,
  normalizeSite,
  parseArgs,
  pythonBin,
  readFormRows,
  readSheet3,
  runGog,
  runProcess,
  saveConfig,
  shredFile,
  writeFormRows,
} from "./lib.mjs";

const USAGE =
  "intake-all.mjs [--source auto|sheet|file] [--file PATH] [--sheet-id ID] " +
  "[--range RANGE] [--gog gog] [--attachments-dir DIR] " +
  "[--delete-sheet] [--drop-sheet] [--dry-run]";

const VAULT = process.env.PICKLE_ULTRA_VAULT || path.join(REPO, "agent-vault", "vault.py");

// ---------------------------------------------------------------- rows
async function storeValue(name, user, password) {
  const payload = Buffer.from(user + "\t" + password, "utf8");
  try {
    const p = await runProcess(
      pythonBin(),
      [VAULT, "store", name, "--purpose", "pickle-ultra login: " + name, "--force"],
      { input: payload }
    );
    return !p.error && p.code === 0;
  } catch {
    return false;
  } finally {
    payload.fill(0);
  }
}

async function clearSheetRow(sheetId, rowNo, gogBin, tab) {
  const rng = `${tab}!C${rowNo}`;
  const cleared = await runGog(["sheets", "clear", sheetId, rng], gogBin);
  if (cleared.code) return false;
  const got = await readSheet3(sheetId, rng, gogBin);
  if (got.code) return false;
  if (!got.rows.length) return true; // an empty range yields no values row: that is cleared
  return got.rows[0].every((c) => !String(c).trim());
}

async function handleSheet(sheetId, rng, gogBin, tab) {
  const got = await readSheet3(sheetId, rng, gogBin);
  if (got.code) return { rc: 0, code: got.code };
  let acted = 0;
  let rc = 0;
  // Counters for the delete decision: `waiting` is a row the user has not filled
  // yet (a site or username with no password), `failed` a stored row that did not
  // land, `clearedNo` a row whose password could not be cleared from the sheet.
  let stored = 0;
  let waiting = 0;
  let failed = 0;
  let clearedNo = 0;
  for (let idx = 0; idx < got.rows.length; idx++) {
    const [siteRaw, userRaw, pwRaw] = got.rows[idx];
    const rowNo = idx + 2;
    const user = (userRaw || "").trim();
    const password = (pwRaw || "").trim();
    if (!password) {
      // The username is pre-filled by the form itself, so an empty password
      // cell means "not filled in yet", not an error.
      if ((siteRaw || "").trim() || user) waiting += 1;
      continue;
    }
    acted += 1;
    const name = normalizeSite(siteRaw);
    let failure = null;
    if (!(siteRaw || "").trim() || !user) failure = "incomplete";
    else if (!name) failure = "site";
    else if (/[\t\r\n]/.test(user) || /[\t\r\n]/.test(password)) failure = "chars";
    else if (!(await storeValue(name, user, password))) failure = "store";
    // A value that could not be stored must not stay in the sheet either:
    // clear the cells first, then report.
    const cleared = (await clearSheetRow(sheetId, rowNo, gogBin, tab)) ? "yes" : "no";
    if (failure) {
      failed += 1;
      if (cleared !== "yes") clearedNo += 1;
      console.log(`fail code=${failure} row=${rowNo} cleared=${cleared}`);
      rc = 1;
      continue;
    }
    stored += 1;
    console.log(`ok site=${name} row=${rowNo} cleared=${cleared}`);
    if (cleared !== "yes") { clearedNo += 1; rc = 1; }
  }
  if (acted === 0) console.log("skip empty");
  return { rc, code: null, stored, waiting, failed, clearedNo };
}

// Delete the configured spreadsheet file itself and forget it in the config, so
// the next status line honestly says "source=file". Guarded by the caller.
async function deleteSheetFile(cfg, sheetId, gogBin) {
  const code = await driveDelete(sheetId, gogBin);
  if (code) {
    console.log(`sheet deleted=no reason=delete-failed id_masked=${maskId(sheetId)}`);
    return false;
  }
  const fresh = loadConfig();
  for (const k of ["sheet_id", "sheet_url", "sheet_range", "sheet_title", "sheet_created"]) {
    if (k in fresh) delete fresh[k];
  }
  saveConfig(fresh);
  console.log(`sheet deleted=yes id_masked=${maskId(sheetId)}`);
  return true;
}

// Who may be deleted: only a file this tool created. An adopted sheet
// (--sheet-id), or a config written before `sheet_created` existed, is the
// user's own file — the safe default is "we do not know, so we do not delete".
function deleteGuard(cfg, sheetId, namedId) {
  if (!sheetId) return "no-sheet-configured";
  if (namedId && cfg.sheet_id && namedId !== cfg.sheet_id) return "user-sheet";
  if (cfg.sheet_created !== "yes") return "user-sheet";
  return "";
}

async function handleFile(file, attachmentsDir) {
  if (!fs.existsSync(file)) {
    console.log("skip empty");
    return { rc: 0, shredded: false };
  }
  let rows;
  let kind;
  try {
    kind = formatOf(file);
    rows = await readFormRows(file);
  } catch (err) {
    console.log(`fail code=read reason=${err.reason || "unreadable"}`);
    return { rc: 1, shredded: false };
  }
  let rc = 0;
  let acted = 0;
  for (let idx = 0; idx < rows.length; idx++) {
    const [siteRaw, userRaw, pwRaw] = rows[idx];
    const rowNo = idx + 2;
    const user = (userRaw || "").trim();
    const password = (pwRaw || "").trim();
    if (!password) continue; // not filled in yet (column B is pre-filled by design)
    acted += 1;
    const name = normalizeSite(siteRaw);
    let failure = null;
    if (!(siteRaw || "").trim() || !user) failure = "incomplete";
    else if (!name) failure = "site";
    else if (/[\t\r\n]/.test(user) || /[\t\r\n]/.test(password)) failure = "chars";
    else if (!(await storeValue(name, user, password))) failure = "store";
    // Clear the row in the file whatever happened: a value that could not be
    // stored must not stay on disk waiting for a retry.
    rows[idx] = [siteRaw, userRaw, ""];
    try {
      await writeFormRows(file, rows, kind);
    } catch {
      console.log(`fail code=clear row=${rowNo}`);
      rc = 1;
      continue;
    }
    let back;
    try {
      back = await readFormRows(file);
    } catch {
      back = [];
    }
    const probe = idx < back.length ? back[idx] : ["", "", ""];
    let cleared = "yes";
    if (
      (probe[2] || "").trim() ||
      (probe[0] || "").trim() !== (siteRaw || "").trim()
    ) {
      cleared = "no";
    }
    if (failure) {
      console.log(`fail code=${failure} row=${rowNo} cleared=${cleared}`);
      rc = 1;
      continue;
    }
    console.log(`ok site=${name} row=${rowNo} cleared=${cleared}`);
    if (cleared !== "yes") rc = 1;
  }

  if (acted === 0) {
    console.log("skip empty");
    return { rc: 0, shredded: false };
  }

  const copies = attachmentCopies(file, attachmentsDir);
  const base = path.basename(file);
  const homes = [];
  for (const fmt of ["tsv", "csv", "xlsx"]) {
    const cand = inboxPath(fmt);
    if (
      path.basename(cand) === base &&
      fs.existsSync(cand) &&
      path.resolve(cand) !== path.resolve(file)
    ) {
      homes.push(cand);
    }
  }
  const removed = shredFile(file);
  let n = 0;
  for (const c of copies) {
    if (path.resolve(c) === path.resolve(file)) continue;
    if (shredFile(c)) n += 1;
  }
  let h = 0;
  for (const c of homes) {
    if (shredFile(c)) h += 1;
  }
  console.log(
    `shredded file=${file} removed=${removed ? "yes" : "no"} attachments=${n} home=${h}`
  );
  if (rc) console.log("refill rows that failed, then send the file again");
  return { rc, shredded: rc === 0 };
}

async function main(argv) {
  const opts = parseArgs(
    argv,
    {
      source: "value",
      file: "value",
      "sheet-id": "value",
      range: "value",
      gog: "value",
      "attachments-dir": "value",
      "delete-sheet": "flag",
      "drop-sheet": "flag",
      "dry-run": "flag",
    },
    USAGE
  );
  if (opts._.length) {
    process.stderr.write(`usage: ${USAGE}\nerror: unrecognized arguments: ${opts._.join(" ")}\n`);
    return 2;
  }
  const sourceArg = opts.source || "auto";
  if (!["auto", "sheet", "file"].includes(sourceArg)) {
    process.stderr.write(`usage: ${USAGE}\nerror: argument --source: invalid choice: '${sourceArg}'\n`);
    return 2;
  }
  const gogBin = opts.gog || process.env.PU_GOG || "gog";
  const attachmentsDir = opts.attachments_dir || process.env.PICKLE_ULTRA_ATTACH_DIR || "";

  const cfg = loadConfig();
  const sheetId = opts.sheet_id || cfg.sheet_id || "";
  const guard = deleteGuard(cfg, sheetId, opts.sheet_id || "");
  const wantsDelete = Boolean(opts.delete_sheet || opts.drop_sheet);

  if (wantsDelete && opts.dry_run) {
    // A dry run cannot know whether the rows will store, so it reports the
    // guard it can know and nothing else.
    console.log(
      `dry-run would=delete-sheet id_masked=${maskId(sheetId)} guard=${guard || "ok"}`
    );
    return 0;
  }

  if (opts.drop_sheet) {
    if (guard) {
      console.log(`sheet deleted=no reason=${guard}${sheetId ? " id_masked=" + maskId(sheetId) : ""}`);
      return 1;
    }
    return (await deleteSheetFile(cfg, sheetId, gogBin)) ? 0 : 1;
  }

  let source = sourceArg;
  if (source === "auto") source = sheetId ? "sheet" : "file";
  if (wantsDelete && source === "file") {
    console.log(`sheet deleted=no reason=no-sheet-configured`);
  }

  if (source === "sheet") {
    if (!sheetId) {
      if (sourceArg === "auto") {
        console.log("note fallback=file reason=config");
        source = "file";
      } else {
        console.log("fail code=config row=0");
        return 1;
      }
    } else {
      const tab = cfg.sheet_tab || "in";
      const rng = opts.range || cfg.sheet_range || tab + "!A2:C200";
      const got = await handleSheet(sheetId, rng, gogBin, tab);
      if (got.code === null) {
        if (wantsDelete) {
          // The file may go only when every value that was in it is either in
          // the vault or still readable by its owner (nothing waiting, nothing
          // failed, nothing left uncleared).
          if (guard) {
            console.log(`sheet deleted=no reason=${guard} id_masked=${maskId(sheetId)}`);
          } else if (!got.stored) {
            console.log(`sheet deleted=no reason=rows-remaining id_masked=${maskId(sheetId)}`);
          } else if (got.waiting || got.failed) {
            console.log(`sheet deleted=no reason=rows-remaining id_masked=${maskId(sheetId)}`);
          } else if (got.clearedNo) {
            console.log(`sheet deleted=no reason=cleared-no id_masked=${maskId(sheetId)}`);
          } else {
            await deleteSheetFile(cfg, sheetId, gogBin);
          }
        }
        return got.rc;
      }
      if (sourceArg !== "auto") {
        console.log("fail code=" + got.code);
        return 1;
      }
      console.log("note fallback=file reason=" + got.code);
      source = "file";
    }
  }

  if (source === "file") {
    let file = opts.file;
    if (!file) {
      for (const cand of [inboxPath("tsv"), inboxPath("csv")]) {
        if (fs.existsSync(cand)) {
          file = cand;
          break;
        }
      }
      file = file || inboxPath("tsv");
    }
    const got = await handleFile(file, attachmentsDir);
    return got.rc;
  }

  return 0;
}

process.exitCode = await main(process.argv.slice(2));
