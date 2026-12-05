import catalog from '../../macos/Sources/FocusCore/Resources/scene-modes.json';

export type Candidate = {
  name: string; focus_surface: 'screen' | 'offscreen' | 'mixed'; allowed_apps: string[]; allowed_sites: string[];
  input_cadence: 'low' | 'intermittent' | 'high'; head_down_ok: boolean; staring_ok: boolean;
};
export type Profile = { theme: string; confidence: number; scenarios: Candidate[] };
export const minimumConfidence = 0.65;
export type Correction = { action: 'select' | 'remove'; name: string } | { action: 'automatic' };
export type Preference = { selection?: Candidate[]; removed: string[] };
export const nameKey = (title: string) => title.normalize('NFC').trim().replace(/\s+/gu, ' ').toLowerCase();
export const presets = catalog.presets.map(p => p.scenario as Candidate);

export function localProfile(title: string, subtasks: string[] = []): Profile {
  const matches = new Set<Candidate>();
  let explicit = false;
  for (const term of [title, ...subtasks].map(nameKey)) {
    const actions = catalog.presets.filter(p => p.actions.some(word => term.includes(word)));
    const found = actions.length ? actions : catalog.presets.filter(p => p.keywords.some(word => term.includes(word)));
    if (found.length) {
      explicit = true;
      for (const rule of found) matches.add(rule.scenario as Candidate);
    } else if (catalog.studyActions.some(w => term.includes(w)) && catalog.technicalTopics.some(w => term.includes(w))) {
      for (const mode of ['video', 'reading', 'coding']) matches.add(catalog.presets.find(p => p.mode === mode)!.scenario as Candidate);
    }
  }
  return { theme: title, confidence: explicit ? 0.7 : 0.3, scenarios: [...matches].slice(0, 4) };
}

const text = (v: unknown, limit: number): v is string => typeof v === 'string' && !!v.trim() &&
  [...v].length <= limit && !/[\u0000-\u001f\u007f-\u009f]/u.test(v);
const domain = (s: string) => s.length <= 253 && s.split('.').every(part => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(part));
function isCandidate(value: unknown): value is Candidate {
  if (!value || typeof value !== 'object') return false;
  const c = value as Candidate;
  return Object.keys(c).length === 7 && text(c.name, 80) && ['screen','offscreen','mixed'].includes(c.focus_surface)
    && ['low','intermittent','high'].includes(c.input_cadence) && typeof c.head_down_ok === 'boolean' && typeof c.staring_ok === 'boolean'
    && Array.isArray(c.allowed_apps) && c.allowed_apps.length <= 16 && c.allowed_apps.every(s => text(s, 120) && !/[/:]/.test(s))
    && Array.isArray(c.allowed_sites) && c.allowed_sites.length <= 16 && c.allowed_sites.every(s => typeof s === 'string' && domain(s));
}
export function isProfile(value: unknown, model = false): value is Profile {
  if (!value || typeof value !== 'object') return false;
  const p = value as Profile;
  return Object.keys(p).length === 3 && text(p.theme, 160) && Number.isFinite(p.confidence) && p.confidence >= 0 && p.confidence <= 1
    && Array.isArray(p.scenarios) && p.scenarios.length >= (model ? 2 : 0) && p.scenarios.length <= 4
    && p.scenarios.every(isCandidate) && new Set(p.scenarios.map(c => nameKey(c.name))).size === p.scenarios.length;
}
export function isPreference(value: unknown): value is Preference {
  if (!value || typeof value !== 'object') return false;
  const p = value as Preference;
  return Array.isArray(p.removed) && p.removed.every(s => text(s, 80)) &&
    (p.selection === undefined || (Array.isArray(p.selection) && p.selection.length <= 1 && p.selection.every(isCandidate)));
}

export function corrected(profile: Profile, pref?: Preference): Profile {
  if (!pref) return profile;
  const scenarios = pref.selection ?? profile.scenarios.filter(s => !pref.removed.includes(nameKey(s.name)));
  return { ...profile, scenarios, confidence: !scenarios.length ? 0 : pref.selection ? 1 : profile.confidence };
}

export function changePreference(previous: Preference | undefined, change: Correction, choices: Candidate[]): Preference {
  const preference = previous ?? { removed: [] };
  if (change.action === 'automatic') return { removed: preference.removed };
  const key = nameKey(change.name);
  if (change.action === 'select') {
    const candidate = choices.find(c => nameKey(c.name) === key);
    return candidate ? { selection: [candidate], removed: preference.removed.filter(n => n !== key) } : preference;
  }
  return { ...preference, ...(preference.selection ? { selection: [] } : {}), removed: [...new Set([...preference.removed, key])] };
}
