import {mountBinaryStudio} from './binary-studio.mjs';
import manifest from './app.json' with {type:'json'};

const projectId = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const sha256 = /^[0-9a-f]{64}$/;
const maxProjectBytes = 128 * 1024 * 1024;

function confirmedProject(record, id = record?.id) {
  if (typeof id !== 'string' || !projectId.test(id) || record?.id !== id ||
      typeof record.title !== 'string' || !record.title || typeof record.acceptedRevision !== 'string' ||
      !record.acceptedRevision.startsWith(id + '.') ||
      !/^[1-9][0-9]{0,18}$/.test(record.acceptedRevision.slice(id.length + 1)) ||
      typeof record.sha256 !== 'string' || !sha256.test(record.sha256) ||
      !Number.isSafeInteger(record.bytes) || record.bytes <= 0 || record.bytes > maxProjectBytes) {
    throw Error('Contracts could not confirm this project revision.');
  }
  const {title, acceptedRevision, bytes} = record;
  return {id, title, acceptedRevision, sha256:record.sha256, bytes};
}

const command = (files, operation, fields) => files.request(operation, {resource:manifest.id, ...fields});
const projectStore = {
  async list(files, after) {
    const {projects, next} = await command(files, 'project-list', {after});
    if (!Array.isArray(projects) || projects.length > 64 ||
        (next !== null && (typeof next !== 'string' || !projectId.test(next) ||
          next === after || next !== projects.at(-1)?.id))) {
      throw Error('Contracts could not verify the project list.');
    }
    return {projects:projects.map(record => confirmedProject(record)), next};
  },
  async open(files, project, expectedRevision) {
    const result = await command(files, 'project-open', {project, expectedRevision});
    const receipt = confirmedProject(result, project);
    if ((expectedRevision && receipt.acceptedRevision !== expectedRevision) ||
        typeof result.data !== 'string' || result.data.length !== 4 * Math.ceil(receipt.bytes / 3)) {
      throw Error('Contracts received a different project revision.');
    }
    const data = Uint8Array.from(atob(result.data), char => char.charCodeAt(0));
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', data));
    const hex = Array.from(hash, byte => byte.toString(16).padStart(2, '0')).join('');
    if (data.length !== receipt.bytes || hex !== receipt.sha256) throw Error('Contracts project bytes did not match the saved revision.');
    return {...receipt, data};
  },
  async save(files, {id:project, title, expectedRevision, data}) {
    const bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    if (bytes.length > maxProjectBytes) throw Error('This Contracts project is too large to save.');
    let raw = '';
    for (let index = 0; index < bytes.length; index += 8192) {
      raw += String.fromCharCode(...bytes.subarray(index, index + 8192));
    }
    try {
      return confirmedProject(await command(files, 'project-save', {
        project, title, expectedRevision, data:btoa(raw),
      }), project);
    } catch (error) {
      if (error?.status == null || error.status >= 500) {
        throw Error('Contracts could not confirm the save. Your edits are still open.', {cause:error});
      }
      throw error;
    }
  },
};

export function mount(host) {
  const studio = mountBinaryStudio(host, {
    name:manifest.name, extension:manifest.extension, openExtensions:[manifest.extension],
    browserSession:true, scopedStorage:true, projectStore,
  });
  if (host.session().public.kind === 'registered') {
    const controller = new AbortController();
    const dispose = studio.dispose;
    studio.dispose = () => { controller.abort(); dispose(); };
    studio.ready.then(async () => {
      const context = await host.storage.workspaceFileContext();
      if (!context.valid() || controller.signal.aborted) return;
      const features = [
        import('./consignments.mjs').then(m=>m.installConsignments(studio,context,controller.signal,manifest.id)),
        import('./procurement-tenders.mjs').then(m=>m.installProcurementTenders(studio,context,controller.signal,manifest.id)),
        import('./shared-services.mjs').then(m=>m.installSharedServices(studio,context,controller.signal,manifest.id)),
        import('./market-trades.mjs').then(m=>m.installMarketTrades(studio,context,controller.signal,manifest.id)),
        import('./in-kind-settlements.mjs').then(m=>m.installInKindSettlements(studio,context,controller.signal,manifest.id)),
        import('./purchasing-agents.mjs').then(m=>m.installPurchasingAgents(studio,context,controller.signal,manifest.id)),
        import('./concession-royalties.mjs').then(m=>m.installConcessionRoyalties(studio,context,controller.signal,manifest.id)),
        import('./joint-ventures.mjs').then(m=>m.installJointVentures(studio,context,controller.signal,manifest.id)),
        import('./cargo-claims.mjs').then(m=>m.installCargoClaims(studio,context,controller.signal,manifest.id)),
        import('./restricted-grants.mjs').then(m=>m.installRestrictedGrants(studio,context,controller.signal,manifest.id)),
        import('./vendor-bill-review.mjs').then(m=>m.installVendorBillReview(studio,context,controller.signal,manifest.id)),
        import('./beneficiary-custody.mjs').then(m=>m.installBeneficiaryCustody(studio,context,controller.signal,manifest.id)),
        import('./commercial-loans.mjs').then(m=>m.installCommercialLoans(studio,context,controller.signal,manifest.id)),
        import('./regional-shipments.mjs').then(m=>m.installRegionalShipments(studio,context,controller.signal,manifest.id)),
        Promise.all([import('./staff-placement.mjs'),import('./native/employment-pdf.mjs')])
          .then(([staff,pdf])=>staff.installStaffPlacement(studio,context,controller.signal,'contracts',pdf)),
        import('./native/lease-reviews.mjs').then(m=>m.installLeaseReviews(studio, context, controller.signal, projectStore.open)),
        import('./native/team-books.mjs').then(m=>m.installTeamBooks(studio, context, controller.signal)),
      ];
      for (const result of await Promise.allSettled(features)) {
        if (result.status==='rejected' && !controller.signal.aborted && ![403,404].includes(result.reason.status)) {
          console.warn('Contracts account feature unavailable.',result.reason.message);
        }
      }
    }).catch(error => {
      if (!controller.signal.aborted && ![403,404].includes(error.status)) console.warn('Lease reviews unavailable.',error.message);
    });
  }
  return studio;
}
