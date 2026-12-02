// skill-schema.mjs — what a skill.json may say (na9 21차 P-83, 2026-12-02)
//
// P-77 asked plan.json this question and found the class: a key the runner does
// not read was ignored, and a value of the wrong type was coerced. The folder's
// other declaration — skill.json — had the same hole, and the consequences are
// worse because this file is what says the skill is allowed to touch a page at
// all. Measured on THIS tree before the rule (2026-12-02, plan-replay):
//
//   * `"writes": "true"` — the string, not the boolean — passed the gate. The
//     gate asks `skill.scope?.writes === true`, so a folder that declared writes
//     was read as read-only: the declaration was silently dropped, in the one
//     direction that matters.
//   * `"methods": "POST"` — an array expected — passed: the string failed
//     `Array.isArray`, the default `['GET']` replaced it, and the folder's own
//     statement about its methods disappeared.
//   * `"typo_key": 1` at the top level passed — a key nobody reads, which is
//     what a typo looks like from the inside.
//   * `"plan": "../outside/plan.json"` was read: the folder named a file outside
//     itself and the runner opened it (`plan-replay: ../outside/plan.json is not
//     valid JSON: /tmp/skt/outside/plan.json`). `skill.extractors` was the same door.
//
// The rule is the one P-77 wrote for plans, applied to this file: the runner
// reads the keys it defines and refuses the rest, and a value that is not the
// type it should be is named instead of replaced by a default. `notes` is
// documentation and is allowed, and `schemaVersion`/`version` are metadata a
// recorded skill carries (the same two this tree's fixtures already write);
// nothing else is.
//
// `scope.interactions` is refused with its own sentence: this build runs the
// read-only op set (goto / auth_check / fetch_extract), so a folder declaring
// page interaction is asking for something this runner cannot do. Naming that is
// better than an "unknown key" that reads like a typo.
//
// Two checks happen before the plan file is opened (loadFolder in
// plan-replay.mjs): `skill.plan` and `skill.extractors` must be a file name in
// the skill folder — one path segment, not `..`, not absolute. A folder that
// points outside itself is refused with a sentence, not read and then judged.
//
// Pure: no filesystem, no browser, no daemon. tests/skill-schema-cases.mjs runs
// the rule, tests/test-skill-schema.sh runs a folder through `--compile`.

export const SKILL_KEYS = new Set([
  'schemaVersion', 'skillId', 'version', 'origins', 'riskClass', 'scope',
  'plan', 'extractors', 'auth', 'notes',
]);

export const SCOPE_KEYS = new Set(['paths', 'methods', 'writes']);

// auth: what plan-replay reads (loginUrl, selectors.username/password/submit,
// vaultSite, sessionSignal). A key the runner does not read is refused here too.
export const AUTH_KEYS = new Set(['loginUrl', 'selectors', 'vaultSite', 'sessionSignal']);
export const AUTH_SELECTOR_KEYS = new Set(['username', 'password', 'submit']);

const typeName = (v) => (v === null ? 'null' : Array.isArray(v) ? 'array' : typeof v);
const isObject = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
const isNonEmptyString = (v) => typeof v === 'string' && v.trim() !== '';

// A file name inside the skill folder: one segment, no escape, no directory.
// `../x.json`, `sub/plan.json`, `/etc/plan.json` and `.` are all refused; the
// point is that the path the folder names is a file the folder carries.
export function isFolderFile(v) {
  if (typeof v !== 'string' || !v) return false;
  if (v.includes('/') || v.includes('\\')) return false;
  if (v === '.' || v === '..' || v.startsWith('.')) return false;
  return true;
}

// A site origin: an absolute http(s) URL with nothing after the host. The gate
// compares `plan.origin` to `origins[0]` byte for byte, so a value with a path,
// a query or a trailing `#` is not an origin the plan could ever equal.
export function isOrigin(v) {
  if (typeof v !== 'string') return false;
  let u;
  try { u = new URL(v); } catch { return false; }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') return false;
  if (u.pathname !== '/' && u.pathname !== '') return false;
  if (u.search || u.hash) return false;
  return !!u.host;
}

// checkSkillSchema(skill) -> { errors, warnings }. `errors` are refusals the
// gate reports beside its own; the first two names a caller sees for the
// file-name rule (skill_plan_not_a_file_name / skill_extractors_not_a_file_name)
// are also what loadFolder throws before it reads the file.
export function checkSkillSchema(skill) {
  const errors = [];
  const warnings = [];
  const err = (m) => errors.push(m);

  if (!isObject(skill)) return { errors: ['skill_not_an_object:' + typeName(skill)], warnings };

  for (const k of Object.keys(skill)) {
    if (!SKILL_KEYS.has(k)) err('skill_unknown_key:' + k);
  }
  if (skill.schemaVersion !== undefined && skill.schemaVersion !== 1) {
    err('skill_schema_version_unsupported:' + typeName(skill.schemaVersion) + ':' + String(skill.schemaVersion));
  }
  if (!('skillId' in skill)) err('skill_id_missing');
  else if (!isNonEmptyString(skill.skillId)) err('skill_id_not_a_string:' + typeName(skill.skillId));
  if (skill.version !== undefined && !isNonEmptyString(skill.version)) {
    err('skill_version_not_a_string:' + typeName(skill.version));
  }

  // origins: the gate refuses an empty list itself (skill_origins_missing); the
  // schema names the type and each value, which the gate cannot (it filters
  // non-strings out and then compares against what is left).
  if (!Array.isArray(skill.origins)) {
    err('skill_origins_not_an_array:' + typeName(skill.origins));
  } else if (skill.origins.length === 0) {
    err('skill_origins_empty');
  } else {
    skill.origins.forEach((o) => {
      if (!isOrigin(o)) err('skill_origin_not_an_origin:' + (typeof o === 'string' ? o.slice(0, 80) : typeName(o)));
    });
  }

  if (!('riskClass' in skill)) err('skill_risk_class_missing');
  else if (typeof skill.riskClass !== 'string') err('skill_risk_class_not_a_string:' + typeName(skill.riskClass));
  // The value itself (`!= 'READ_ONLY'`) is validatePlan's refusal
  // (risk_class_not_read_only); the schema says only what a value may be.

  if (skill.scope !== undefined && !isObject(skill.scope)) {
    err('skill_scope_not_an_object:' + typeName(skill.scope));
  } else if (isObject(skill.scope)) {
    checkScope(skill.scope, err);
  }

  if (skill.plan !== undefined && !isFolderFile(skill.plan)) {
    err('skill_plan_not_a_file_name:' + String(skill.plan).slice(0, 80));
  }
  if (skill.extractors !== undefined && !isFolderFile(skill.extractors)) {
    err('skill_extractors_not_a_file_name:' + String(skill.extractors).slice(0, 80));
  }
  if (skill.notes !== undefined && typeof skill.notes !== 'string') {
    err('skill_notes_not_a_string:' + typeName(skill.notes));
  }
  if (skill.auth !== undefined) checkAuth(skill.auth, err);

  return { errors: [...new Set(errors)], warnings };
}

function checkScope(scope, err) {
  // Not a typo: a capability this build does not have. Said in its own words.
  if (scope.interactions !== undefined) {
    err('scope_interactions_not_supported:' + typeName(scope.interactions));
  }
  for (const k of Object.keys(scope)) {
    if (k === 'interactions') continue;
    if (!SCOPE_KEYS.has(k)) err('scope_unknown_key:' + k);
  }
  if (scope.paths !== undefined) {
    if (!Array.isArray(scope.paths)) err('scope_paths_not_an_array:' + typeName(scope.paths));
    else scope.paths.forEach((p) => {
      if (typeof p !== 'string') err('scope_path_not_a_string:' + typeName(p));
      else if (!p.startsWith('/')) err('scope_path_not_absolute:' + p.slice(0, 80));
    });
  }
  if (scope.methods !== undefined) {
    if (!Array.isArray(scope.methods)) err('scope_methods_not_an_array:' + typeName(scope.methods));
    else scope.methods.forEach((m) => {
      if (typeof m !== 'string') err('scope_method_not_a_string:' + typeName(m));
    });
  }
  // `writes: false` is the declaration that makes a skill read-only; a string
  // "false" or "true" must not be read as either answer.
  if (scope.writes !== undefined && typeof scope.writes !== 'boolean') {
    err('scope_writes_not_a_boolean:' + typeName(scope.writes));
  }
}

function checkAuth(auth, err) {
  if (!isObject(auth)) { err('skill_auth_not_an_object:' + typeName(auth)); return; }
  for (const k of Object.keys(auth)) {
    if (!AUTH_KEYS.has(k)) err('skill_auth_unknown_key:' + k);
  }
  if (auth.loginUrl !== undefined && !isNonEmptyString(auth.loginUrl)) {
    err('auth_login_url_not_a_string:' + typeName(auth.loginUrl));
  }
  if (auth.vaultSite !== undefined && !isNonEmptyString(auth.vaultSite)) {
    err('auth_vault_site_not_a_string:' + typeName(auth.vaultSite));
  }
  if (auth.sessionSignal !== undefined && !isNonEmptyString(auth.sessionSignal)) {
    err('auth_session_signal_not_a_string:' + typeName(auth.sessionSignal));
  }
  if (auth.selectors !== undefined) {
    if (!isObject(auth.selectors)) { err('auth_selectors_not_an_object:' + typeName(auth.selectors)); return; }
    for (const [k, v] of Object.entries(auth.selectors)) {
      if (!AUTH_SELECTOR_KEYS.has(k)) err('auth_selectors_unknown_key:' + k);
      else if (!isNonEmptyString(v)) err('auth_selector_not_a_string:' + k + ':' + typeName(v));
    }
  }
}

// The one-line summary a caller can print: what the folder is allowed to say.
export function skillSummary() {
  return 'skill: ' + [...SKILL_KEYS].join(',')
    + ' | scope: ' + [...SCOPE_KEYS].join(',')
    + ' | auth: ' + [...AUTH_KEYS].join(',');
}
