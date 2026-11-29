import { daysBetween, isValidISO, renewalInfo, todayISO } from './dates.js';
import { annualizedValue, endedOn } from './store.js';

export function contractReport(contracts, locations, scope = '*', now = new Date()) {
  const groups = new Map([
    ['', { id: '', name: 'Browser calendar', timeZone: null, today: todayISO(null, now) }],
    ...locations.map((location) => [location.id, { ...location, today: todayISO(location.timeZone, now) }]),
  ]);
  const rows = [];
  for (const contract of contracts) {
    const group = groups.get(contract.locationId || '') ?? groups.get('');
    if (scope !== '*' && group.id !== scope) continue;
    const info = renewalInfo(contract, group.today);
    const status = info.phase === 'expired' ? 'expired' : contract.status;
    const open = contract.status === 'active' ? (contract.obligations || []).filter(({done}) => !done) : [];
    rows.push({
      contract, group, status,
      endDate: status === 'terminated' ? endedOn(contract) : info.date,
      noticeDate: info.noticeDate,
      decision: info.decision?.kind ?? '',
      annual: status === 'active' ? annualizedValue(contract) : 0,
      open: open.length,
      overdue: open.filter(({due}) => isValidISO(due) && daysBetween(group.today, due) < 0).length,
    });
  }
  const totals = new Map();
  const summaries = new Map();
  for (const {group, contract, status, annual, open, overdue} of rows) {
    if (!summaries.has(group.id)) summaries.set(group.id, {group, active: 0, open: 0, overdue: 0, value: new Map()});
    const summary = summaries.get(group.id);
    summary.active += Number(status === 'active');
    summary.open += open;
    summary.overdue += overdue;
    if (annual) {
      const code = contract.currency;
      summary.value.set(code, (summary.value.get(code) || 0) + annual);
      totals.set(code, (totals.get(code) || 0) + annual);
    }
  }
  return { rows, summaries: [...summaries.values()], totals };
}

export function reportCSV(rows) {
  const header = ['Agreement', 'Location', 'Time zone', 'Local date', 'Status', 'Currency', 'Annual recurring value',
    'Term end', 'Notice date', 'Decision', 'Open obligations', 'Overdue obligations'];
  const cells = rows.map(({contract, group, status, annual, endDate, noticeDate, decision, open, overdue}) => [
    contract.title, group.name, group.timeZone, group.today, status, contract.currency, annual,
    endDate, noticeDate, decision, open, overdue,
  ]);
  // Quoting alone does not stop spreadsheet applications evaluating a title as a formula.
  const cell = (value) => {
    const text = String(value ?? '');
    const safe = typeof value === 'string' && /^[\s]*[=+\-@]/.test(text) ? `'${text}` : text;
    return `"${safe.replaceAll('"', '""')}"`;
  };
  return [header, ...cells].map((row) => row.map(cell).join(',')).join('\r\n') + '\r\n';
}
