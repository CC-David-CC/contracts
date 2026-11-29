import { el, clear } from '../ui/dom.js';
import { field, select, textInput } from '../ui/bits.js';
import { toast } from '../ui/toast.js';
import { contractReport, reportCSV } from '../lib/report.js';
import { store } from '../lib/store.js';
import { downloadBlob, formatMoney } from '../lib/util.js';

export function reportsView() {
  const root = el('div.view');
  const filters = el('div');
  const summary = el('div');
  let scope = '*';
  const locationName = textInput({ name: 'location-name', required: true, maxLength: 80, placeholder: 'e.g. Los Angeles' });
  const locationZone = textInput({ name: 'location-zone', required: true, placeholder: 'e.g. America/Los_Angeles',
    list: 'contract-zones', autocomplete: 'off', spellcheck: false });
  const locations = Intl.supportedValuesOf?.('timeZone') || ['America/Los_Angeles', 'Europe/London', 'Asia/Tokyo'];
  const add = el('button.btn.btn-primary', { type: 'submit' }, 'Add location');
  const error = el('p.field-hint', { role: 'status' });
  const form = el('form', { onsubmit: async (event) => {
    event.preventDefault();
    error.textContent = '';
    add.disabled = true;
    try {
      await store.addLocation(locationName.value, locationZone.value.trim());
      form.reset();
      toast('Location added');
    } catch (failure) {
      error.textContent = failure.message;
    } finally {
      add.disabled = false;
    }
  } },
  el('div.field-row', {}, field('Location name', locationName, { grow: true }),
    field('IANA time zone', locationZone, { grow: true })),
  el('datalist', { id: 'contract-zones' }, locations.map((zone) => el('option', { value: zone }))),
  add, error);

  const amounts = (totals) => [...totals].sort(([a], [b]) => a.localeCompare(b)).map(([code, value]) =>
    `${code} ${formatMoney(value, code)}`).join(' · ') || 'No recurring value';
  function renderSummary() {
    clear(summary);
    const report = contractReport(store.contracts, store.settings.locations, scope);
    const download = el('button.btn.btn-ghost', { disabled: !report.rows.length, onclick: () => {
      downloadBlob(new Blob([reportCSV(report.rows)], { type: 'text/csv;charset=utf-8' }), 'contract-report.csv');
    } }, 'Download CSV');
    summary.append(el('section.card', {},
      el('div.card-head', {}, el('h2.card-title', {}, 'Annual recurring value'), download),
      el('div.list-row', {}, el('strong', {}, amounts(report.totals))),
      ...report.summaries.map(({group, active, open, overdue, value}) => el('div.list-row.report-location', {},
        el('div.grow', {}, el('strong', {}, group.name),
          el('p.card-sub', {}, `${group.today}${group.timeZone ? ` · ${group.timeZone}` : ''}`),
          el('p.card-sub', {}, `${active} active · ${open} open obligations · ${overdue} overdue`),
          el('p.card-sub', {}, amounts(value))))),
      !report.rows.length && el('div.list-row', {}, 'No agreements in this location.')));
  }

  function render() {
    clear(filters);
    const filter = select([{ value: '*', label: 'All locations' }, { value: '', label: 'Browser calendar' },
      ...store.settings.locations.map(({id, name}) => ({ value: id, label: name }))], scope);
    filter.name = 'report-location';
    filter.onchange = () => { scope = filter.value; renderSummary(); };
    filters.append(field('Location', filter));
    renderSummary();
  }

  root.append(el('div.page-head', {}, el('h1.page-title', {}, 'Reports')), filters, summary,
    el('section.card', {}, el('div.card-head', {}, el('h2.card-title', {}, 'Locations')),
      el('div.list-row', {}, el('div.grow', {}, form))));
  render();
  store.addEventListener('change', render);
  root.destroy = () => store.removeEventListener('change', render);
  return root;
}
