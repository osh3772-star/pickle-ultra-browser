// skill-schema-cases.mjs — what a skill.json may say (na9 21차 P-83, 2026-12-02)
//
//   node tests/skill-schema-cases.mjs
//
// Pure: bin/skill-schema.mjs takes a skill object and answers with errors. No
// browser, no filesystem, no daemon. The end-to-end half (a folder through
// plan-replay --compile) is tests/test-skill-schema.sh.
//
// What is proven:
//   1. the shape this tree's fixtures and a recorded skill write has no errors —
//      the rule refuses what the runner cannot read, not what it writes itself;
//   2. top-level keys: an unknown key is an error, `notes` is documentation;
//   3. origins: an array of bare http(s) origins — a string, a non-URL value and
//      a value with a path are each named;
//   4. scope: `writes` is a boolean (the "true" string used to be read as
//      read-only), `methods` is a list (a string used to fall back to GET),
//      paths start with `/` (the others can never match a pathname), and
//      `interactions` is refused as a capability this build does not have;
//   5. `plan`/`extractors` name a file in the folder — `../`, a subdirectory and
//      an absolute path are refused (the runner used to open them);
//   6. auth: its keys are the ones the runner reads, and its selectors are names;
//   7. the sets themselves are the documented ones, so a key added to the runner
//      without this file (or the reverse) is visible here;
//   8. the module is pure (no node imports).
import { checkSkillSchema, SKILL_KEYS, SCOPE_KEYS, AUTH_KEYS, isFolderFile, isOrigin, skillSummary } from '../bin/skill-schema.mjs';

let NP = 0; let NF = 0;
const ok = (n, d) => { NP++; console.log('PASS  ' + n.padEnd(38) + ' ' + (d || '')); };
const no = (n, d) => { NF++; console.log('FAIL  ' + n.padEnd(38) + ' ' + (d || '')); };
const check = (c, n, d) => (c ? ok(n, d) : no(n, d));
const errs = (s) => checkSkillSchema(s).errors;
const has = (s, token) => errs(s).some((e) => e.includes(token));

const O = 'https://example.test';
// The exact shape this tree's fixtures write (tests/plan-guards.sh, tests/test-plan-schema.sh).
const recorded = (extra = {}) => ({
  schemaVersion: 1, skillId: 'example.test', version: '1.0.0',
  origins: [O], riskClass: 'READ_ONLY',
  scope: { paths: ['/', '/about'], methods: ['GET'], writes: false },
  notes: 'hand written for ' + O,
  ...extra,
});

// ---- 1. what the tree writes passes ---------------------------------------
check(errs(recorded()).length === 0, 'recorded-shape-clean', errs(recorded()).join(' ') || 'no errors');
check(errs({ ...recorded(), plan: 'plan.json', extractors: 'extractors.mjs' }).length === 0,
  'named-files-in-folder', 'plan.json / extractors.mjs are fine');
check(errs({ ...recorded(), auth: { loginUrl: O + '/login', selectors: { username: '#u', password: '#p', submit: '#go' }, vaultSite: 'example.test', sessionSignal: 'a[href*=logout]' } }).length === 0,
  'auth-shape-clean', 'the auth block the runner reads');

// ---- 2. top-level keys ----------------------------------------------------
check(has(recorded({ write: true }), 'skill_unknown_key:write'), 'unknown-write', 'write is the typo of writes');
check(has(recorded({ verified: 'yes' }), 'skill_unknown_key:verified'), 'unknown-verified', 'verified is not a skill.json field');
check(has(recorded({ target_host: 'example.test' }), 'skill_unknown_key:target_host'), 'unknown-target-host', 'not a field of this format');
check(errs(recorded({ notes: 'x' })).length === 0, 'notes-allowed', 'notes is documentation');
check(has(recorded({ schemaVersion: 2 }), 'skill_schema_version_unsupported'), 'schema-version', 'schemaVersion 2');
check(has(recorded({ skillId: 7 }), 'skill_id_not_a_string:number'), 'skill-id-type', 'a number is not an id');
check((() => { const s = recorded(); delete s.skillId; return errs(s).some((e) => e === 'skill_id_missing'); })(), 'skill-id-missing', 'skillId is required');
check(has(recorded({ version: 3 }), 'skill_version_not_a_string:number'), 'version-type', 'a number is not a version');
check(has(recorded({ riskClass: 1 }), 'skill_risk_class_not_a_string:number'), 'risk-class-type', 'a number is not a class');
check(errs(recorded({ riskClass: 'WRITE' })).length === 0, 'risk-class-value-elsewhere', 'the value itself is validatePlan’s refusal');

// ---- 3. origins -----------------------------------------------------------
check(has(recorded({ origins: O }), 'skill_origins_not_an_array:string'), 'origins-string', 'a string is not a list');
check(has(recorded({ origins: [] }), 'skill_origins_empty'), 'origins-empty', 'nothing to compare plan.origin to');
check(has(recorded({ origins: ['example.test'] }), 'skill_origin_not_an_origin:example.test'), 'origin-not-url', 'no scheme');
check(has(recorded({ origins: ['ftp://example.test'] }), 'skill_origin_not_an_origin:'), 'origin-not-http', 'ftp is not a browser origin');
check(has(recorded({ origins: [O + '/shop'] }), 'skill_origin_not_an_origin:'), 'origin-with-path', 'plan.origin can never equal this');
check(errs(recorded({ origins: ['https://example.test/'] })).length === 0, 'origin-trailing-slash', 'a bare origin with / is the same origin');
check(isOrigin('http://127.0.0.1:8765') && !isOrigin('http://127.0.0.1:8765/x'), 'is-origin', 'host:port yes, path no');

// ---- 4. scope -------------------------------------------------------------
check(has(recorded({ scope: { paths: ['/'], methods: ['GET'], writes: 'true' } }), 'scope_writes_not_a_boolean:string'),
  'writes-string', 'the measured hole: "true" used to read as read-only');
check(has(recorded({ scope: { paths: ['/'], methods: ['GET'], writes: 0 } }), 'scope_writes_not_a_boolean:number'),
  'writes-number', '0 is not false here');
check(errs(recorded({ scope: { paths: ['/'], methods: ['GET'], writes: true } })).length === 0,
  'writes-true-ok', 'declaring writes is legal (the gate refuses it, not the schema)');
check(has(recorded({ scope: { paths: ['/'], methods: 'POST', writes: false } }), 'scope_methods_not_an_array:string'),
  'methods-string', 'the measured hole: "POST" fell back to GET');
check(has(recorded({ scope: { paths: ['/'], methods: ['GET', 1], writes: false } }), 'scope_method_not_a_string:number'),
  'method-entry', 'an entry is a string');
check(has(recorded({ scope: { paths: ['shop'], methods: ['GET'], writes: false } }), 'scope_path_not_absolute:shop'),
  'path-not-absolute', 'a pathname starts with /');
check(has(recorded({ scope: { paths: '/', methods: ['GET'], writes: false } }), 'scope_paths_not_an_array:string'),
  'paths-string', 'a string is not a list');
check(has(recorded({ scope: { paths: ['/'], methods: ['GET'], writes: false, max_steps: 3 } }), 'scope_unknown_key:max_steps'),
  'scope-unknown-key', 'a key inside scope nobody reads');
check(has(recorded({ scope: { paths: ['/'], methods: ['GET'], writes: false, interactions: true } }), 'scope_interactions_not_supported:boolean'),
  'interactions-refused', 'this build has no interaction ops to run it');
check(has(recorded({ scope: 'read' }), 'skill_scope_not_an_object:string'), 'scope-string', 'scope is a mapping');

// ---- 5. a file in this folder --------------------------------------------
for (const bad of ['../outside/plan.json', '/etc/plan.json', 'sub/plan.json', '.hidden.json', '..']) {
  check(has(recorded({ plan: bad }), 'skill_plan_not_a_file_name:'), 'plan-refused ' + bad, bad);
}
for (const bad of ['../x.mjs', 'lib/extractors.mjs']) {
  check(has(recorded({ extractors: bad }), 'skill_extractors_not_a_file_name:'), 'extractors-refused ' + bad, bad);
}
check(isFolderFile('plan.json') && isFolderFile('plan-2.json') && !isFolderFile('') && !isFolderFile(undefined),
  'is-folder-file', 'one segment, not empty');

// ---- 6. auth --------------------------------------------------------------
check(has(recorded({ auth: { loginUrl: O, user: '#u' } }), 'skill_auth_unknown_key:user'), 'auth-unknown-key', 'selectors hold user/password');
check(has(recorded({ auth: { loginUrl: 7 } }), 'auth_login_url_not_a_string:number'), 'auth-login-url-type', 'a number is not a URL');
check(has(recorded({ auth: { selectors: { user: '#u' } } }), 'auth_selectors_unknown_key:user'), 'auth-selector-unknown', 'username is the name');
check(has(recorded({ auth: { selectors: { username: 1 } } }), 'auth_selector_not_a_string:username:number'), 'auth-selector-type', 'a selector is a string');
check(has(recorded({ auth: 'vault' }), 'skill_auth_not_an_object:string'), 'auth-string', 'auth is a mapping');

// ---- 7. the sets are the documented ones ----------------------------------
const wantSkill = ['schemaVersion', 'skillId', 'version', 'origins', 'riskClass', 'scope', 'plan', 'extractors', 'auth', 'notes'];
check(wantSkill.every((k) => SKILL_KEYS.has(k)) && SKILL_KEYS.size === wantSkill.length, 'skill-key-lock', [...SKILL_KEYS].length + ' keys');
const wantScope = ['paths', 'methods', 'writes'];
check(wantScope.every((k) => SCOPE_KEYS.has(k)) && SCOPE_KEYS.size === wantScope.length, 'scope-key-lock', [...SCOPE_KEYS].length + ' keys');
const wantAuth = ['loginUrl', 'selectors', 'vaultSite', 'sessionSignal'];
check(wantAuth.every((k) => AUTH_KEYS.has(k)) && AUTH_KEYS.size === wantAuth.length, 'auth-key-lock', [...AUTH_KEYS].length + ' keys');
check(skillSummary().startsWith('skill: schemaVersion'), 'summary', skillSummary().slice(0, 50) + '…');

// ---- 8. the module is pure -----------------------------------------------
{
  const src = (await import('node:fs')).readFileSync(new URL('../bin/skill-schema.mjs', import.meta.url), 'utf8');
  check(!/from ['"]node:/.test(src) && !/require\(/.test(src), 'pure-module', 'no node imports');
}
check(errs(null)[0] === 'skill_not_an_object:null' && errs([])[0] === 'skill_not_an_object:array',
  'skill-not-an-object', 'null and array');

console.log('');
console.log('skill-schema-cases: ' + NP + ' PASS / ' + NF + ' FAIL');
process.exit(NF === 0 ? 0 : 1);
