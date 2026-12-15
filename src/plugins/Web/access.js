export const remote = document.body.dataset.remote === 'true';

let ticket = remote ? new URLSearchParams(location.hash.slice(1)).get('access') : null;
if (ticket !== null) history.replaceState(history.state, '', location.pathname + location.search);
if (remote) window.addEventListener('hashchange', () => {
  if (new URLSearchParams(location.hash.slice(1)).has('access')) location.reload();
});

export async function claim() {
  if (ticket === null) return;
  const response = await fetch('/access', { method: 'POST', body: ticket });
  if (response.ok && 'caches' in window) await caches.delete('jf-conversations');
  if (!response.ok && response.status !== 401) throw new Error(`Sign-in failed (${response.status}).`);
  ticket = null;
}

export function showLocked(text) {
  delete document.body.dataset.authorized;
  document.querySelector('#access-message').textContent = text;
  document.querySelector('#access-required').hidden = false;
}

export function showAuthorized() {
  if (!remote) return;
  document.body.dataset.authorized = '';
  document.querySelector('#access-required').hidden = true;
}
