/** Download contract deadlines as local calendar files. */
import { store } from './store.js';
import { buildCalendar, bookEvents, contractEvents } from './ical.js';
import { todayISO } from './dates.js';

/** Where the app is served from, so an event can link back to a contract. */
export function appBaseUrl() {
  if (typeof location === 'undefined') return '';
  return `${location.origin}${location.pathname}`;
}

const contactNameFor = (contract) => {
  const contact = store.contactById(contract.contactId);
  if (!contact) return '';
  return contact.company ? `${contact.name}, ${contact.company}` : contact.name;
};

/** The whole book as one calendar. */
export function bookCalendar({ today = todayISO(), name = 'Contract deadlines' } = {}) {
  const events = bookEvents(store.contracts, {
    today,
    baseUrl: appBaseUrl(),
    contactName: contactNameFor,
  });
  return { text: buildCalendar(events, { name }), count: events.length };
}

/** One contract as its own small calendar. */
export function singleContractCalendar(contract, { today = todayISO() } = {}) {
  const events = contractEvents(contract, {
    today,
    baseUrl: appBaseUrl(),
    contactName: contactNameFor(contract),
  });
  return {
    text: buildCalendar(events, { name: `${contract.title} deadlines` }),
    count: events.length,
  };
}

/** A filename that says what it is and when it was taken. */
export function calendarFilename(title = null) {
  const slug = String(title || 'contract-deadlines')
    .toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40) || 'deadlines';
  return `${slug}-${todayISO()}.ics`;
}

