const name = 'jf-shell-{{version}}';
const files = /* manifest */ [];
self.addEventListener('install', event => event.waitUntil((async () => {
  const cache = await caches.open(name);
  await cache.addAll(files.map(path => new Request(path, { cache: 'reload' })));
  await self.skipWaiting();
})()));
self.addEventListener('activate', event => event.waitUntil((async () => {
  for (const key of await caches.keys()) if (key.startsWith('jf-shell-') && key !== name) await caches.delete(key);
  await self.clients.claim();
})()));
self.addEventListener('fetch', event => {
  const request = event.request, url = new URL(request.url);
  if (url.origin !== location.origin || request.method !== 'GET' || !files.includes(url.pathname)) return;
  // The installed worker can outlive the server build. Revalidate the shell
  // against the running server before using the last complete offline copy.
  event.respondWith(fetch(request).catch(async error => {
    const file = await caches.match(url.pathname, { cacheName: name });
    if (!file) throw error;
    return file;
  }));
});
