import {mountBinaryStudio} from './binary-studio.mjs';
import manifest from './app.json' with {type:'json'};

export function mount(host) {
  const studio = mountBinaryStudio(host, {
    name:manifest.name, extension:manifest.extension, openExtensions:[manifest.extension],
    browserSession:true, scopedStorage:true,
  });
  if (host.session().public.kind === 'registered') {
    const controller = new AbortController();
    const dispose = studio.dispose;
    studio.dispose = () => { controller.abort(); dispose(); };
    studio.ready.then(async () => {
      const context = await host.storage.workspaceFileContext();
      if (!context.valid() || controller.signal.aborted) return;
      const features = [
        import('./native/lease-reviews.mjs').then(m=>m.installLeaseReviews(studio, context, controller.signal)),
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
