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
  event.respondWith(caches.open(name).then(async cache => await cache.match(url.pathname) ?? fetch(request)));
});
